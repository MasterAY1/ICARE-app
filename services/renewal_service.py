from typing import Tuple, List
from database.repositories.unit_of_work import SupabaseUnitOfWork

class RenewalService:
    @staticmethod
    def check_eligibility(uow: SupabaseUnitOfWork, client_id: str, requested_amount: float, product_type: str, product_category: str = "Finance") -> Tuple[bool, List[str], List[str]]:
        """
        Evaluates a client's eligibility for a loan.
        Returns (is_eligible: bool, reasons: List[str], warnings: List[str]).
        """
        reasons = []
        warnings = []
        is_eligible = True
        
        is_requested_asset = (product_category == "Asset")

        # 1. Fetch all loans and client status
        res_loans = uow.client.table("loans").select("*").eq("client_id", client_id).execute()
        all_loans = [L for L in (res_loans.data or []) if isinstance(L, dict) and not L.get("is_deleted")]

        # Check dynamic remaining balance for open (Active & Defaulter) loans (BR-CLI-005)
        active_loans = []
        for L in all_loans:
            if L.get("status") in ["Active", "ACTIVE", "Approved", "Disbursed", "Defaulter", "DEFAULTER"]:
                lid = str(L.get("loan_id") or L.get("id") or "")
                act_c = float(L.get("active_credit") or L.get("loan_amount") or 0.0)
                tot_due = float(L.get("total_due") if L.get("total_due") is not None else act_c)
                rep_res = uow.client.table("repayments").select("amount_paid").eq("loan_id", lid).execute()
                tot_p = sum(float(r.get("amount_paid") or 0.0) for r in (rep_res.data or []))
                if max(0.0, tot_due - tot_p) > 0:
                    active_loans.append(L)

        past_loans = [L for L in all_loans if L not in active_loans and L.get("status") != "Pending"]
        pending_loans = [L for L in all_loans if L.get("status") == "Pending" and float(L.get("loan_amount") or 0.0) > 0]

        # Check client lifecycle status for Defaulter warning (BR-CLI-009)
        try:
            c_status_res = uow.client.table("clients").select("status_id, client_statuses(name)").eq("client_id", client_id).execute()
            if c_status_res.data:
                cs_obj = c_status_res.data[0].get("client_statuses") or {}
                cs_name = cs_obj.get("name") if isinstance(cs_obj, dict) else ""
                if cs_name == "Defaulter":
                    warnings.append("[DEFAULTER WARNING] Client has past default history. BM must make final approval decision.")
        except Exception:
            pass

        has_any_loan = len(all_loans) > 0

        # NEW CLIENT CHECK
        if not has_any_loan:
            if requested_amount > 100000:
                warnings.append("[NEW CLIENT] Requested amount is above the ₦100,000 standard limit for new clients. Proceed only if authorized.")
        
        # EXISTING CLIENT CHECK
        else:
            # Active Loan Check (same category)
            for loan in active_loans:
                loan_cat = str(loan.get("product_category") or "").strip().lower()
                loan_is_asset = (loan_cat == "asset") or (loan.get("is_asset") is True) or (str(loan.get("is_asset", "")).lower() == "true")
                
                if loan_is_asset == is_requested_asset:
                    is_eligible = False
                    reasons.append(f"Client currently has an active {product_category} loan with outstanding balance.")
                    break
            
            for loan in pending_loans:
                loan_cat = str(loan.get("product_category") or "").strip().lower()
                loan_is_asset = (loan_cat == "asset") or (loan.get("is_asset") is True) or (str(loan.get("is_asset", "")).lower() == "true")
                if loan_is_asset == is_requested_asset:
                    is_eligible = False
                    reasons.append(f"Client already has a pending {product_category} loan application awaiting BM approval.")
                    break
            
            # Check past loans for bad standing (Warning only per BR-CLI-009)
            for loan in past_loans:
                loan_status = loan.get("status", "")
                if loan_status in ["Defaulter", "Written Off"]:
                    warnings.append(f"[PAST LOAN WARNING] Client has a previous loan with status '{loan_status}'.")
                        
        # 2. Fetch client savings balance (to ensure they meet required percentage)
        res_dep = uow.client.table("individual_savings").select("deposit_amount").eq("client_id", client_id).execute()
        res_wd = uow.client.table("individual_savings").select("withdrawal_amount").eq("client_id", client_id).execute()

        total_savings = sum(float(d.get("deposit_amount") or 0) for d in res_dep.data) - sum(float(w.get("withdrawal_amount") or 0) for w in res_wd.data)

        # Fetch product savings requirement
        res_prod = uow.client.table("loan_products").select("savings_requirement").eq("name", product_type).execute()
        req_percentage = 0.0
        if res_prod.data:
            req_percentage = float(res_prod.data[0].get("savings_requirement") or 0)

        required_savings = req_percentage * requested_amount
        if total_savings < required_savings:
            is_eligible = False
            reasons.append(f"Insufficient savings balance (₦{total_savings:,.2f}). Required is ₦{required_savings:,.2f} ({req_percentage*100:.1f}% of requested loan).")

        # 3. Check permanent borrower credit & overdue history (when prior loans exist)
        if has_any_loan:
            from services.client_risk_rating_service import ClientRiskRatingService
            hist = ClientRiskRatingService.compute_permanent_credit_history(
                uow=uow,
                client_id=client_id,
                preloaded_loans=all_loans,
            )
            last_amt = float(hist.get("last_loan_amount") or 0.0)
            q_act = str(hist.get("qualification_action") or "UPGRADE")
            misses = int(hist.get("historical_missed_count") or 0)
            def_flags = int(hist.get("past_defaulter_flags") or 0)
            cur_ovd = float(hist.get("current_overdue_amount") or 0.0)

            if cur_ovd > 0.01:
                is_eligible = False
                reasons.append(f"Client currently has ₦{cur_ovd:,.2f} in unpaid overdue arrears.")
            elif q_act == "NOT_QUALIFIED":
                is_eligible = False
                reasons.append(
                    f"Not Qualified for new loan ({misses} historical missed payments, {def_flags} past Defaulter flags)."
                )
            elif q_act == "DOWNGRADE":
                max_allowed = round(last_amt * 0.75, 2) if last_amt > 0 else 0.0
                if max_allowed > 0 and requested_amount > max_allowed:
                    is_eligible = False
                    reasons.append(
                        f"Downgrade Tier (-25% max ₦{max_allowed:,.0f}) enforced due to {misses} historical missed payments / {def_flags} Defaulter flag(s)."
                    )
                else:
                    warnings.append(
                        f"[DOWNGRADE TIER] Client had {misses} historical missed payments (₦{hist.get('historical_recovered_amount', 0):,.0f} recovered). Recommended max: ₦{max_allowed:,.0f}."
                    )
            elif q_act == "REPEAT":
                max_allowed = round(last_amt * 1.0, 2) if last_amt > 0 else 0.0
                if max_allowed > 0 and requested_amount > max_allowed:
                    is_eligible = False
                    reasons.append(
                        f"Upgrade blocked: Repeat Same Amount Tier (max ₦{max_allowed:,.0f}) enforced due to {misses} historical missed payment(s)."
                    )
                else:
                    warnings.append(
                        f"[REPEAT TIER] Client had {misses} recovered missed payment(s); loan upgrades are locked (max ₦{max_allowed:,.0f})."
                    )
            elif q_act == "UPGRADE" and last_amt > 0 and requested_amount > (last_amt * 1.5):
                warnings.append(
                    f"[UPGRADE LIMIT NOTICE] Requested ₦{requested_amount:,.0f} exceeds standard +50% upgrade cap of ₦{last_amt * 1.5:,.0f}."
                )

            if misses > 3:
                warnings.append(f"[REPAYMENT WARNING] Permanent repayment history records {misses} late/missed installments.")

        if is_eligible:
            reasons.append("Eligible to apply for this loan.")

        return is_eligible, reasons, warnings

    @staticmethod
    def evaluate_eligibility_with_history(
        uow: SupabaseUnitOfWork,
        client_id: str,
        requested_amount: float,
        product_type: str,
        product_category: str = "Finance",
    ) -> dict:
        """
        Full eligibility evaluation including permanent credit-history underwriting metadata
        for Origination and Approval workflows without changing check_eligibility's 3-tuple return.
        """
        is_eligible, reasons, warnings = RenewalService.check_eligibility(
            uow, client_id, requested_amount, product_type, product_category
        )
        from services.client_risk_rating_service import ClientRiskRatingService
        credit_history = ClientRiskRatingService.compute_permanent_credit_history(uow, client_id)
        return {
            "is_eligible": is_eligible,
            "reasons": reasons,
            "warnings": warnings,
            "qualification_action": credit_history.get("qualification_action"),
            "recommended_multiplier": credit_history.get("eligibility_multiplier"),
            "max_recommended_amount": credit_history.get("max_recommended_amount"),
            "risk_grade": credit_history.get("risk_grade"),
            "historical_missed_count": credit_history.get("historical_missed_count", 0),
            "past_defaulter_flags": credit_history.get("past_defaulter_flags", 0),
            "credit_history": credit_history,
        }
