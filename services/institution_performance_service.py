"""
services/institution_performance_service.py
Authoritative Multi-Pillar Performance Ranking Engine for Branches and Credit Officers.
Strict adherence to ICARE Governance Invariants:
1. Double-entry ledger truth (Account 1000 Vault Cash).
2. Permanent payoff and excess records (BR-DASH-005, public.loan_payoff_excess_records).
3. Overdue Recovery System (public.loan_overdue_recovery_records, Invariants 8 & 9).
4. Zero-Emoji corporate banking governance.
5. Abstracted technical rule identifiers.
"""
from datetime import date, timedelta
from typing import Dict, Any, List, Optional
from collections import defaultdict
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import UnitOfWork
from services.dashboard_service import DashboardService
from services.collection_performance_service import CollectionPerformanceService
from services.business_date_service import BusinessDateService


class InstitutionPerformanceService:
    """
    Computes institutional performance rankings across all branches and field officers.
    Uses a 6-Pillar Balanced Composite Scorecard (0–100 Points):
    - Pillar 1: Capital Deployment / Disbursement (20%)
    - Pillar 2: Delinquency & PAR Containment (25%)
    - Pillar 3: Zero-Overdue Prevention & Debt Recovery (20%)
    - Pillar 4: Active Borrower Outreach & Retention (15%)
    - Pillar 5: Repayment Compliance Rate (10%)
    - Pillar 6: Vault & Operational Discipline (10%)
    """

    @staticmethod
    def _score_zero_overdue_first(
        has_portfolio: bool,
        overdue_amount: float,
        overdue_recovered: float,
        defaulters_count: int,
        recoveries_count: int,
        full_recoveries_count: int,
    ) -> tuple[float, str, float]:
        """
        Fair Zero-Overdue-First Pillar 3 scoring (max 20.0 pts):
          - Clean 0% overdue active book all period: full 20.0/20 (ZERO_OVERDUE_EXCELLENCE)
          - Active book with prior/current overdue & full/partial recoveries: capped at 17.0/20
            via min(17.0, (rec_rate * 12.0) + (full_ratio * 5.0)) so prevention strictly beats
            late remediation.
          - Unrecovered overdue book: 0.0 (UNRECOVERED)
          - Inactive portfolio (zero active credit & zero disbursements): 0.0 (INACTIVE)
        """
        if not has_portfolio:
            return 0.0, "INACTIVE", 0.0
        had_any_overdue = (overdue_amount > 0.0) or (overdue_recovered > 0.0) or (defaulters_count > 0)
        if not had_any_overdue:
            return 20.0, "ZERO_OVERDUE_EXCELLENCE", 100.0
        total_overdue_exposure = overdue_amount + overdue_recovered
        rec_rate = (overdue_recovered / total_overdue_exposure) if total_overdue_exposure > 0 else 0.0
        full_ratio = (full_recoveries_count / recoveries_count) if recoveries_count > 0 else 0.0
        score_recovery = round(min(17.0, (rec_rate * 12.0) + (full_ratio * 5.0)), 2)
        prevention_tier = "RECOVERING" if overdue_recovered > 0 else "UNRECOVERED"
        return score_recovery, prevention_tier, round(rec_rate * 100.0, 1)

    @classmethod
    def _compute_schedule_overdue_by_loan(
        cls,
        uow: UnitOfWork,
        loan_ids: List[str],
        cutoff_date_str: str,
    ) -> Dict[str, float]:
        """
        Sums past-due unpaid installments (`due_date < cutoff_date_str`) per loan_id from `loan_schedule`.
        """
        valid_ids = list({str(lid).strip() for lid in (loan_ids or []) if str(lid).strip()})
        if not valid_ids:
            return {}

        overdue_by_loan: Dict[str, float] = defaultdict(float)
        try:
            for i in range(0, len(valid_ids), 50):
                chunk = valid_ids[i:i + 50]
                q = (
                    uow.client.table("loan_schedule")
                    .select("loan_id, due_date, total_due, paid_amount")
                    .in_("loan_id", chunk)
                    .lt("due_date", cutoff_date_str)
                )
                for row in fetch_all_paginated(q):
                    if not isinstance(row, dict):
                        continue
                    lid = str(row.get("loan_id") or "").strip()
                    if not lid:
                        continue
                    d_amt = float(row.get("total_due") or 0.0)
                    p_amt = float(row.get("paid_amount") or 0.0)
                    if d_amt > p_amt:
                        overdue_by_loan[lid] += (d_amt - p_amt)
        except Exception:
            return {}
        return dict(overdue_by_loan)

    @classmethod
    def compute_schedule_compliance_by_loan(
        cls,
        uow: UnitOfWork,
        loan_ids: List[str],
        start_date: Optional[str] = None,
        end_date: Optional[str] = None,
    ) -> Dict[str, tuple[float, float]]:
        """
        Aggregates (total_due, paid_capped) per loan_id from `loan_schedule` over the requested window.
        Ensures zero hardcoded compliance percentages across Admin and Performance routes.
        """
        if not loan_ids:
            return {}
        valid_set = {str(lid).strip() for lid in loan_ids if str(lid).strip()}
        if not valid_set:
            return {}

        due_by_loan = defaultdict(float)
        paid_by_loan = defaultdict(float)
        ordered_ids = list(valid_set)
        try:
            for i in range(0, len(ordered_ids), 50):
                chunk = ordered_ids[i:i + 50]
                q = (
                    uow.client.table("loan_schedule")
                    .select("loan_id, total_due, paid_amount, due_date")
                    .in_("loan_id", chunk)
                )
                if start_date:
                    q = q.gte("due_date", start_date)
                if end_date:
                    q = q.lte("due_date", end_date)
                res_sch = q.execute()
                for row in (res_sch.data or []):
                    if not isinstance(row, dict):
                        continue
                    lid = str(row.get("loan_id") or "").strip()
                    if lid not in valid_set:
                        continue
                    due_v = float(row.get("total_due") or 0.0)
                    if due_v <= 0:
                        continue
                    paid_v = min(due_v, max(0.0, float(row.get("paid_amount") or 0.0)))
                    due_by_loan[lid] += due_v
                    paid_by_loan[lid] += paid_v
        except Exception:
            return {}

        return {
            lid: (due_by_loan[lid], paid_by_loan.get(lid, 0.0))
            for lid in due_by_loan
        }

    @classmethod
    def compute_institution_performance(
        cls,
        uow: UnitOfWork,
        year: int
    ) -> Dict[str, Any]:
        """
        Calculates consolidated institution performance including both branch rankings
        and officer rankings for a target year.
        """
        b_res = cls.get_branch_performance_rankings(uow, year)
        o_res = cls.get_officer_performance_rankings(uow, year)
        return {
            "year": year,
            "branch_performance": b_res,
            "officer_performance": o_res,
            "branch_rankings": b_res.get("rankings", []),
            "officer_rankings": o_res.get("rankings", [])
        }

    @classmethod
    def get_branch_performance_rankings(
        cls,
        uow: UnitOfWork,
        year: int
    ) -> Dict[str, Any]:
        """
        Calculates authoritative 1st-to-last branch performance rankings for a target year.
        """
        s_date = date(year, 1, 1).isoformat()
        e_date = min(date.today(), date(year, 12, 31)).isoformat()

        # 1. Fetch all branches
        branches_data = []
        try:
            res_branches = uow.client.table("branches").select("branch_id, name").execute()
            branches_data = res_branches.data or []
        except Exception:
            branches_data = []

        if not branches_data:
            try:
                res_lb = uow.client.table("loans").select("branch_id").limit(200).execute()
                seen_bids = set(str(r["branch_id"]) for r in (res_lb.data or []) if r.get("branch_id"))
                branches_data = [{"branch_id": bid, "name": f"Branch {bid[:6]}"} for bid in seen_bids]
            except Exception:
                pass

        # Exclude Head Office: Head Office is a controlling unit, not an operational branch
        from config.roles import is_operational_branch_row
        branches_data = [b for b in branches_data if is_operational_branch_row(b)]

        if not branches_data:
            return {
                "year": year,
                "total_branches": 0,
                "top_three": [],
                "rankings": [],
                "summary": {}
            }

        # 2. Bulk fetch branch managers
        bm_map = {}
        try:
            q_bm = uow.client.table("user_roles") \
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, branch_id)") \
                .in_("roles.name", ["BM", "Branch Manager", "Manager"])
            res_bm = q_bm.execute()
            for r in (res_bm.data or []):
                u = r.get("app_users") or {}
                bid = str(u.get("branch_id") or "")
                if bid and bid not in bm_map:
                    bm_map[bid] = u.get("full_name") or u.get("username") or "Branch Manager"
        except Exception:
            pass

        if not bm_map:
            try:
                res_u = uow.client.table("app_users").select("id, username, full_name, branch_id").execute()
                for u in (res_u.data or []):
                    bid = str(u.get("branch_id") or "")
                    if bid and bid not in bm_map:
                        bm_map[bid] = u.get("full_name") or u.get("username") or "Branch Manager"
            except Exception:
                pass

        # Bulk query dataset in paginated single requests to avoid truncation & N-query latency
        all_loans = []
        try:
            q_l = uow.client.table("loans").select(
                "loan_id, branch_id, client_id, officer_id, loan_amount, active_credit, total_due, "
                "loan_repay, extra_fields, disbursement_date, start_date, created_at, status, "
                "expected_end_date, is_deleted, loan_products(name, repayment_cycle, installments)"
            )
            all_loans = [
                l for l in fetch_all_paginated(q_l)
                if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")
            ]
        except Exception:
            all_loans = []

        all_recoveries = []
        try:
            q_rec = (
                uow.client.table("loan_overdue_recovery_records")
                .select("branch_id, officer_id, recovered_amount, recovery_type, recovery_date")
                .gte("recovery_date", s_date)
                .lte("recovery_date", e_date)
            )
            all_recoveries = [r for r in fetch_all_paginated(q_rec) if isinstance(r, dict)]
        except Exception:
            all_recoveries = []

        all_repayments = []
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("branch_id, officer_id, amount_paid, transaction_type, note, date")
                .gte("date", s_date)
                .lte("date", e_date)
            )
            all_repayments = [r for r in fetch_all_paginated(q_rep) if isinstance(r, dict)]
        except Exception:
            all_repayments = []

        all_payoffs = []
        try:
            res_po = uow.client.table("loan_payoff_excess_records") \
                .select("branch_id, full_payoff_amount") \
                .execute()
            all_payoffs = res_po.data or []
        except Exception:
            all_payoffs = []

        all_ledger = []
        try:
            res_leg = uow.client.table("financial_ledger_entries") \
                .select("branch_id, amount, side, created_at") \
                .eq("account_code", "1000") \
                .lte("created_at", f"{e_date}T23:59:59") \
                .execute()
            all_ledger = res_leg.data or []
        except Exception:
            all_ledger = []

        # Bulk fetch loan schedules for live branch repayment compliance (BR-DASH-003)
        loan_branch_map: Dict[str, str] = {}
        for l in all_loans:
            if not isinstance(l, dict):
                continue
            ef = l.get("extra_fields")
            if isinstance(ef, dict) and ef.get("is_legacy") is True:
                continue
            st_u = str(l.get("status") or "").upper()
            if st_u in ["ACTIVE", "APPROVED", "COMPLETED", "CLOSED", "DEFAULTER"]:
                lid = str(l.get("loan_id") or "").strip()
                lbid = str(l.get("branch_id") or "").strip()
                if lid and lbid:
                    loan_branch_map[lid] = lbid

        sched_due_by_branch = defaultdict(float)
        sched_paid_by_branch = defaultdict(float)
        if loan_branch_map:
            sched_totals = cls.compute_schedule_compliance_by_loan(
                uow,
                list(loan_branch_map.keys()),
                start_date=s_date,
                end_date=e_date,
            )
            for lid, (due_v, paid_v) in sched_totals.items():
                lbid = loan_branch_map.get(lid)
                if lbid:
                    sched_due_by_branch[lbid] += due_v
                    sched_paid_by_branch[lbid] += paid_v

        # Bulk fetch closed/verified master cashbooks for live cash variance comparison
        mc_by_branch: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        try:
            res_mc = uow.client.table("master_cashbook") \
                .select("branch_id, date, closing_balance, status") \
                .lte("date", e_date) \
                .execute()
            for row in (res_mc.data or []):
                if not isinstance(row, dict):
                    continue
                bid_mc = str(row.get("branch_id") or "").strip()
                st_mc = str(row.get("status") or "").strip().lower()
                if bid_mc and st_mc in ["closed", "verified"]:
                    mc_by_branch[bid_mc].append(row)
        except Exception:
            pass

        savings_by_branch = defaultdict(float)
        try:
            for tbl in ["individual_savings", "group_savings", "internal_savings"]:
                res_s = uow.client.table(tbl).select("branch_id, deposit_amount, withdrawal_amount").execute()
                for s in (res_s.data or []):
                    bid = str(s.get("branch_id") or "")
                    if bid:
                        savings_by_branch[bid] += float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0)
        except Exception:
            pass

        user_name_map = {}
        try:
            res_users = uow.client.table("app_users").select("id, username, full_name").execute()
            for u in (res_users.data or []):
                uid = str(u.get("id") or "")
                if uid:
                    user_name_map[uid] = u.get("full_name") or u.get("username") or "Lead Officer"
        except Exception:
            pass

        ov_cutoff_str = min(e_date, date.today().isoformat())
        from services.overdue_metrics_service import OverdueMetricsService
        ov_snap_branches: Dict[str, Dict[str, Any]] = {}
        try:
            ov_res = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                evaluation_date=ov_cutoff_str,
                recovery_start_date=s_date,
                recovery_end_date=e_date,
                preloaded_loans=all_loans,
                preloaded_recoveries=all_recoveries,
            )
            ov_snap_branches = ov_res.get("by_branch") or {}
        except Exception:
            ov_snap_branches = {}
        branch_stats = []

        for b in branches_data:
            bid = str(b.get("branch_id") or b.get("id") or "")
            bname = str(b.get("name") or "Branch")
            bcode = str(b.get("code") or bname[:3].upper())
            bm_name = bm_map.get(bid, "Branch Manager")

            b_loans = [l for l in all_loans if str(l.get("branch_id") or "") == bid]
            b_recs = [r for r in all_recoveries if str(r.get("branch_id") or "") == bid]
            b_reps = [r for r in all_repayments if str(r.get("branch_id") or "") == bid]
            b_payoffs = [p for p in all_payoffs if str(p.get("branch_id") or "") == bid]
            b_ledger = [l for l in all_ledger if str(l.get("branch_id") or "") == bid]

            # A. Capital Deployment
            disb_principal = 0.0
            disb_count = 0
            for l in b_loans:
                st = str(l.get("status") or "").upper()
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"]:
                    ef = l.get("extra_fields")
                    if isinstance(ef, dict) and ef.get("is_legacy") is True:
                        continue
                    d_date = str(l.get("disbursement_date") or l.get("start_date") or "")
                    if s_date <= d_date <= e_date:
                        disb_count += 1
                        disb_principal += float(l.get("loan_amount") or 0.0)

            # B. Active & Defaulter Open Borrowers / Active Credit Book (Option A Denominator)
            active_cids = set()
            active_credit_book = 0.0
            for l in b_loans:
                st = str(l.get("status") or "").upper()
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                    cid = str(l.get("client_id") or "")
                    if cid:
                        active_cids.add(cid)
                    active_credit_book += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            active_members = len(active_cids)

            # C & D. Canonical Option A Overdue, PAR%, Defaulters & Recoveries
            b_ov = ov_snap_branches.get(bid, {})
            if b_ov:
                overdue_amount = float(b_ov.get("overdue_amount") or 0.0)
                defaulters_count = int(b_ov.get("defaulters_count") or 0)
                par_pct = float(b_ov.get("par_pct") or 0.0)
                par_band = b_ov.get("par_band") or OverdueMetricsService.classify_par_band(par_pct)
                overdue_recovered = float(b_ov.get("overdue_recovered") or 0.0)
                recoveries_count = int(b_ov.get("recovery_events_count") or 0)
                full_recoveries_count = int(b_ov.get("full_recoveries_count") or 0)
            else:
                overdue_amount = 0.0
                defaulters_count = sum(1 for l in b_loans if str(l.get("status") or "").upper() == "DEFAULTER")
                par_pct = 0.0
                par_band = OverdueMetricsService.classify_par_band(0.0)
                overdue_recovered = sum(float(r.get("recovered_amount") or 0.0) for r in b_recs)
                recoveries_count = len(b_recs)
                full_recoveries_count = sum(1 for r in b_recs if str(r.get("recovery_type") or "").upper() == "FULL_RECOVERY")

            # E. Collections & Live Schedule Compliance
            collected_amount = 0.0
            for r in b_reps:
                if str(r.get("transaction_type", "")).upper() == "ONBOARDING_LEGACY" or str(r.get("note", "")).strip() == "Legacy Repayments Onboarded":
                    continue
                collected_amount += float(r.get("amount_paid") or 0.0)

            b_sched_due = sched_due_by_branch.get(bid, 0.0)
            b_sched_paid = sched_paid_by_branch.get(bid, 0.0)
            comp_pct = round((b_sched_paid / b_sched_due * 100.0), 1) if b_sched_due > 0 else 0.0

            # F. Vault Cash (Account 1000) & Live Master Cashbook Variance
            deb = sum(float(l["amount"]) for l in b_ledger if l.get("side") == "Debit")
            crd = sum(float(l["amount"]) for l in b_ledger if l.get("side") == "Credit")
            vault_cash = max(0.0, deb - crd)

            cash_variance = 0.0
            closed_mcs = mc_by_branch.get(bid, [])
            if closed_mcs:
                latest_mc = max(closed_mcs, key=lambda x: str(x.get("date") or ""))
                mc_date = str(latest_mc.get("date") or "")[:10]
                mc_closing = float(latest_mc.get("closing_balance") or 0.0)
                if mc_date:
                    mc_deb = sum(
                        float(l["amount"])
                        for l in b_ledger
                        if l.get("side") == "Debit" and (not l.get("created_at") or str(l.get("created_at"))[:10] <= mc_date)
                    )
                    mc_crd = sum(
                        float(l["amount"])
                        for l in b_ledger
                        if l.get("side") == "Credit" and (not l.get("created_at") or str(l.get("created_at"))[:10] <= mc_date)
                    )
                    cash_variance = round(abs(max(0.0, mc_deb - mc_crd) - mc_closing), 2)

            # G. Net Savings
            net_savings = savings_by_branch.get(bid, 0.0)

            # H. Full Payoffs
            full_payoff_count = 0
            full_payoff_amount = 0.0
            for p in b_payoffs:
                amt = float(p.get("full_payoff_amount") or 0.0)
                if amt > 0:
                    full_payoff_count += 1
                    full_payoff_amount += amt

            # I. Top Performing Officer
            co_counts = {}
            for l in b_loans:
                if str(l.get("status") or "").upper() in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                    oid = str(l.get("officer_id") or "")
                    if oid:
                        co_counts[oid] = co_counts.get(oid, 0) + 1
            top_officer = "Lead Officer"
            if co_counts:
                top_oid = max(co_counts, key=co_counts.get)
                top_officer = user_name_map.get(top_oid, "Lead Officer")

            has_portfolio = active_credit_book > 0 or disb_principal > 0
            score_rec_val, prev_tier, calc_rec_rate = cls._score_zero_overdue_first(
                has_portfolio=has_portfolio,
                overdue_amount=overdue_amount,
                overdue_recovered=overdue_recovered,
                defaulters_count=defaulters_count,
                recoveries_count=recoveries_count,
                full_recoveries_count=full_recoveries_count,
            )

            branch_stats.append({
                "branch_id": bid,
                "branch_name": bname,
                "branch_code": bcode,
                "bm_name": bm_name,
                "disb_principal": disb_principal,
                "disb_count": disb_count,
                "active_members": active_members,
                "active_credit_book": active_credit_book,
                "par_pct": par_pct,
                "par_band": par_band,
                "overdue_amount": overdue_amount,
                "defaulters_count": defaulters_count,
                "overdue_recovered": overdue_recovered,
                "recoveries_count": recoveries_count,
                "full_recoveries_count": full_recoveries_count,
                "recovery_rate_pct": calc_rec_rate,
                "prevention_tier": prev_tier,
                "collected_amount": collected_amount,
                "compliance_pct": comp_pct,
                "vault_cash": vault_cash,
                "cash_variance": cash_variance,
                "net_savings_balance": net_savings,
                "full_payoffs_count": full_payoff_count,
                "full_payoffs_amount": full_payoff_amount,
                "top_officer_name": top_officer,
                "_score_recovery_pre": score_rec_val,
            })

        # 3. Calculate Normalized 6-Pillar Composite Scores (Fair Zero-Overdue-First)
        max_disb = max([b["disb_principal"] for b in branch_stats] or [0.0])
        max_active = max([b["active_members"] for b in branch_stats] or [0.0])

        for b in branch_stats:
            # Pillar 1: Capital Deployment (Weight: 20 pts)
            score_disb = min(20.0, (b["disb_principal"] / max_disb * 20.0)) if max_disb > 0 else 0.0

            # Pillar 2: Delinquency & PAR Containment (Weight: 25 pts)
            has_portfolio = b["active_credit_book"] > 0 or b["disb_principal"] > 0
            score_quality = max(0.0, 25.0 - (b["par_pct"] * 2.5) - (b["defaulters_count"] * 0.5)) if has_portfolio else 0.0

            # Pillar 3: Fair Zero-Overdue Prevention & Debt Recovery (Weight: 20 pts)
            score_recovery = float(b.pop("_score_recovery_pre", 0.0))

            # Pillar 4: Active Borrower Outreach & Retention (Weight: 15 pts)
            score_outreach = min(15.0, (b["active_members"] / max_active * 15.0)) if max_active > 0 else 0.0

            # Pillar 5: Repayment Compliance Rate (Weight: 10 pts)
            score_repay = (min(100.0, b["compliance_pct"]) / 100.0) * 10.0

            # Pillar 6: Vault & Operational Discipline (Weight: 10 pts)
            variance_penalty = min(6.0, (b["cash_variance"] / 50000.0) * 2.0) if b["cash_variance"] > 0 else 0.0
            has_vault_activity = b["vault_cash"] > 0 or b["collected_amount"] > 0 or has_portfolio
            score_vault = max(0.0, 10.0 - variance_penalty) if has_vault_activity else 0.0

            total_composite = round(score_disb + score_quality + score_recovery + score_outreach + score_repay + score_vault, 1)

            b["scorecard"] = {
                "capital_deployment_score": round(score_disb, 1),
                "delinquency_control_score": round(score_quality, 1),
                "overdue_recovery_score": round(score_recovery, 1),
                "borrower_outreach_score": round(score_outreach, 1),
                "repayment_compliance_score": round(score_repay, 1),
                "vault_discipline_score": round(score_vault, 1),
                "composite_score": total_composite
            }
            b["composite_score"] = total_composite

        # 4. Sort descending by composite score and assign 1st-to-last ranks
        branch_stats.sort(key=lambda x: x["composite_score"], reverse=True)

        for idx, b in enumerate(branch_stats, start=1):
            b["rank"] = idx

        top_three = branch_stats[:3] if len(branch_stats) >= 3 else branch_stats

        total_disb = sum(b["disb_principal"] for b in branch_stats)
        total_disb_count = sum(b["disb_count"] for b in branch_stats)
        total_recovered = sum(b["overdue_recovered"] for b in branch_stats)
        total_active_borrowers = sum(b["active_members"] for b in branch_stats)
        total_active_credit = sum(b["active_credit_book"] for b in branch_stats)
        total_net_savings = sum(b["net_savings_balance"] for b in branch_stats)
        total_full_payoffs_count = sum(b["full_payoffs_count"] for b in branch_stats)
        total_full_payoffs_amount = sum(b["full_payoffs_amount"] for b in branch_stats)
        total_overdue = sum(b["overdue_amount"] for b in branch_stats)
        avg_par = round((total_overdue / total_active_credit * 100.0), 2) if total_active_credit > 0 else 0.0

        return {
            "year": year,
            "total_branches": len(branch_stats),
            "top_three": top_three,
            "rankings": branch_stats,
            "summary": {
                "total_disbursed_ytd": total_disb,
                "total_disbursed_count": total_disb_count,
                "total_overdue_recovered_ytd": total_recovered,
                "total_active_borrowers": total_active_borrowers,
                "total_active_credit": total_active_credit,
                "total_net_savings": total_net_savings,
                "total_full_payoffs_count": total_full_payoffs_count,
                "total_full_payoffs_amount": total_full_payoffs_amount,
                "total_overdue": total_overdue,
                "average_par": avg_par
            }
        }

    @classmethod
    def get_officer_performance_rankings(
        cls,
        uow: UnitOfWork,
        year: int,
        branch_id: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Calculates individual Credit Officer performance rankings across the institution
        or filtered by a specific branch.
        """
        s_date = date(year, 1, 1).isoformat()
        e_date = min(date.today(), date(year, 12, 31)).isoformat()

        # Query all Credit Officers
        co_users = []
        try:
            q_off = uow.client.table("user_roles") \
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)") \
                .in_("roles.name", ["CO", "Credit Officer", "Officer"])
            if branch_id and branch_id != "all":
                q_off = q_off.eq("app_users.branch_id", branch_id)
            res_off = q_off.execute()
            for r in (res_off.data or []):
                u = r.get("app_users") or {}
                if u.get("id"):
                    co_users.append(u)
        except Exception:
            pass

        if not co_users:
            try:
                u_query = uow.client.table("app_users").select("id, username, full_name, branch_id")
                if branch_id and branch_id != "all":
                    u_query = u_query.eq("branch_id", branch_id)
                res_users = u_query.execute()
                co_users = res_users.data or []
            except Exception:
                pass

        # Resolve branch names
        branch_map = {}
        try:
            res_branches = uow.client.table("branches").select("branch_id, name").execute()
            branch_map = {str(b.get("branch_id") or b.get("id")): b["name"] for b in (res_branches.data or [])}
        except Exception:
            pass

        # Bulk load loans, recoveries, and repayments for officer aggregation (paginated, non-deleted)
        all_loans = []
        try:
            q_act = uow.client.table("loans").select(
                "loan_id, client_id, officer_id, branch_id, active_credit, loan_amount, total_due, "
                "loan_repay, extra_fields, disbursement_date, start_date, created_at, status, "
                "expected_end_date, is_deleted, loan_products(name, repayment_cycle, installments)"
            )
            all_loans = [
                l for l in fetch_all_paginated(q_act)
                if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")
            ]
        except Exception:
            all_loans = []

        if not co_users and all_loans:
            seen_oids = set()
            for l in all_loans:
                oid = str(l.get("officer_id") or "")
                bid = str(l.get("branch_id") or "")
                if oid and oid not in seen_oids and (not branch_id or branch_id == "all" or bid == branch_id):
                    seen_oids.add(oid)
                    co_users.append({
                        "id": oid,
                        "username": f"CO_{oid[:4]}",
                        "full_name": f"Credit Officer {oid[:6]}",
                        "branch_id": bid
                    })

        all_recs = []
        try:
            q_rec = (
                uow.client.table("loan_overdue_recovery_records")
                .select("officer_id, branch_id, recovered_amount, recovery_type, recovery_date")
                .gte("recovery_date", s_date)
                .lte("recovery_date", e_date)
            )
            all_recs = [r for r in fetch_all_paginated(q_rec) if isinstance(r, dict)]
        except Exception:
            all_recs = []

        all_reps = []
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("officer_id, amount_paid, transaction_type, note")
                .gte("date", s_date)
                .lte("date", e_date)
            )
            all_reps = [r for r in fetch_all_paginated(q_rep) if isinstance(r, dict)]
        except Exception:
            all_reps = []

        # Live officer schedule compliance from `loan_schedule` (BR-DASH-003)
        loan_officer_map: Dict[str, str] = {}
        for l in all_loans:
            if not isinstance(l, dict):
                continue
            st_u = str(l.get("status") or "").upper()
            if st_u in ["ACTIVE", "APPROVED", "COMPLETED", "CLOSED", "DEFAULTER"]:
                lid = str(l.get("loan_id") or "").strip()
                oid = str(l.get("officer_id") or "").strip()
                if lid and oid:
                    loan_officer_map[lid] = oid

        sched_due_by_officer = defaultdict(float)
        sched_paid_by_officer = defaultdict(float)
        if loan_officer_map:
            sched_totals = cls.compute_schedule_compliance_by_loan(
                uow,
                list(loan_officer_map.keys()),
                start_date=s_date,
                end_date=e_date,
            )
            for lid, (due_v, paid_v) in sched_totals.items():
                oid = loan_officer_map.get(lid)
                if oid:
                    sched_due_by_officer[oid] += due_v
                    sched_paid_by_officer[oid] += paid_v

        from services.overdue_metrics_service import OverdueMetricsService
        ov_off_snap: Dict[str, Dict[str, Any]] = {}
        try:
            ov_off_res = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id if (branch_id and branch_id != "all") else None,
                evaluation_date=min(e_date, date.today().isoformat()),
                recovery_start_date=s_date,
                recovery_end_date=e_date,
                preloaded_loans=all_loans,
                preloaded_recoveries=all_recs,
            )
            ov_off_snap = ov_off_res.get("by_officer") or {}
        except Exception:
            ov_off_snap = {}

        officer_stats = []

        for co in co_users:
            cid = str(co.get("id") or "")
            cname = co.get("full_name") or co.get("username") or "Officer"
            cuname = co.get("username") or "CO"
            cbid = str(co.get("branch_id") or "")
            cbname = branch_map.get(cbid, "Branch")

            o_loans = [l for l in all_loans if str(l.get("officer_id") or "") == cid]
            o_recs = [r for r in all_recs if str(r.get("officer_id") or "") == cid]
            o_reps = [r for r in all_reps if str(r.get("officer_id") or "") == cid]

            # Active Clients & Active Credit (Active + Defaulter open loans for Option A)
            cids = set()
            active_credit = 0.0
            for l in o_loans:
                st = str(l.get("status") or "").upper()
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                    clid = str(l.get("client_id") or "")
                    if clid:
                        cids.add(clid)
                    active_credit += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            active_clients = len(cids)

            # Disbursements in period
            disb_principal = 0.0
            disb_count = 0
            for l in o_loans:
                st = str(l.get("status") or "").upper()
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"]:
                    d_str = str(l.get("disbursement_date") or l.get("start_date") or "")
                    if s_date <= d_str <= e_date:
                        disb_count += 1
                        disb_principal += float(l.get("loan_amount") or 0.0)

            # Canonical Option A Overdue, Defaulters & Recoveries
            o_ov = ov_off_snap.get(cid, {})
            if o_ov:
                overdue_amount = float(o_ov.get("overdue_amount") or 0.0)
                defaulters_count = int(o_ov.get("defaulters_count") or 0)
                par_pct = float(o_ov.get("par_pct") or 0.0)
                par_band = o_ov.get("par_band") or OverdueMetricsService.classify_par_band(par_pct)
                overdue_recovered = float(o_ov.get("overdue_recovered") or 0.0)
                recoveries_count = int(o_ov.get("recovery_events_count") or 0)
                full_recoveries_count = int(o_ov.get("full_recoveries_count") or 0)
            else:
                overdue_amount = 0.0
                defaulters_count = sum(1 for l in o_loans if str(l.get("status") or "").upper() == "DEFAULTER")
                par_pct = 0.0
                par_band = OverdueMetricsService.classify_par_band(0.0)
                overdue_recovered = sum(float(r.get("recovered_amount") or 0.0) for r in o_recs)
                recoveries_count = len(o_recs)
                full_recoveries_count = sum(1 for r in o_recs if str(r.get("recovery_type") or "").upper() == "FULL_RECOVERY")

            # Collections & Live Compliance
            collected_amount = 0.0
            for r in o_reps:
                if str(r.get("transaction_type", "")).upper() == "ONBOARDING_LEGACY" or str(r.get("note", "")).strip() == "Legacy Repayments Onboarded":
                    continue
                collected_amount += float(r.get("amount_paid") or 0.0)

            o_sched_due = sched_due_by_officer.get(cid, 0.0)
            o_sched_paid = sched_paid_by_officer.get(cid, 0.0)
            compliance_pct = round((o_sched_paid / o_sched_due * 100.0), 1) if o_sched_due > 0 else 0.0

            has_portfolio = active_credit > 0 or disb_principal > 0
            score_rec_o, prev_tier_o, rec_rate_o = cls._score_zero_overdue_first(
                has_portfolio=has_portfolio,
                overdue_amount=overdue_amount,
                overdue_recovered=overdue_recovered,
                defaulters_count=defaulters_count,
                recoveries_count=recoveries_count,
                full_recoveries_count=full_recoveries_count,
            )

            officer_stats.append({
                "officer_id": cid,
                "officer_name": cname,
                "officer_username": cuname,
                "branch_id": cbid,
                "branch_name": cbname,
                "active_clients": active_clients,
                "active_credit": active_credit,
                "disb_principal": disb_principal,
                "disb_count": disb_count,
                "overdue_amount": overdue_amount,
                "par_pct": par_pct,
                "par_band": par_band,
                "defaulters_count": defaulters_count,
                "overdue_recovered": overdue_recovered,
                "recoveries_count": recoveries_count,
                "full_recoveries_count": full_recoveries_count,
                "recovery_rate_pct": rec_rate_o,
                "prevention_tier": prev_tier_o,
                "collected_amount": collected_amount,
                "compliance_pct": compliance_pct,
                "_score_recovery_pre": score_rec_o,
            })

        max_co_disb = max([o["disb_principal"] for o in officer_stats] or [0.0])
        max_co_clients = max([o["active_clients"] for o in officer_stats] or [0.0])

        for o in officer_stats:
            has_portfolio = o["active_credit"] > 0 or o["disb_principal"] > 0
            score_disb = (o["disb_principal"] / max_co_disb * 25.0) if max_co_disb > 0 else 0.0
            score_quality = max(0.0, 30.0 - (o["par_pct"] * 3.0) - (o["defaulters_count"] * 1.0)) if has_portfolio else 0.0
            score_rec = float(o.pop("_score_recovery_pre", 0.0))
            score_outreach = (o["active_clients"] / max_co_clients * 15.0) if max_co_clients > 0 else 0.0
            score_comp = (min(100.0, o["compliance_pct"]) / 100.0) * 10.0

            o["composite_score"] = round(score_disb + score_quality + score_rec + score_outreach + score_comp, 1)

        officer_stats.sort(key=lambda x: x["composite_score"], reverse=True)
        for idx, o in enumerate(officer_stats, start=1):
            o["rank"] = idx

        return {
            "year": year,
            "branch_id": branch_id or "all",
            "total_officers": len(officer_stats),
            "top_three": officer_stats[:3] if len(officer_stats) >= 3 else officer_stats,
            "rankings": officer_stats
        }

    @classmethod
    def get_working_days_financial_activity(
        cls,
        uow: UnitOfWork,
        target_date: date
    ) -> List[Dict[str, Any]]:
        """
        Computes daily collections and disbursements for the active working week,
        adhering strictly to BR-DATE-001 and BR-DATE-004. Weekends (Saturdays & Sundays)
        and Nigerian public holidays are flagged as non-working days.
        """
        monday = target_date - timedelta(days=target_date.weekday())
        sunday = monday + timedelta(days=6)

        rep_map = defaultdict(float)
        try:
            q_rep = uow.client.table("repayments") \
                .select("amount_paid, date, transaction_type, note") \
                .gte("date", monday.isoformat()) \
                .lte("date", sunday.isoformat()) \
                .execute()
            for r in (q_rep.data or []):
                if str(r.get("transaction_type", "")).upper() == "ONBOARDING_LEGACY" or str(r.get("note", "")).strip() == "Legacy Repayments Onboarded":
                    continue
                d_str = str(r.get("date") or "")
                rep_map[d_str] += float(r.get("amount_paid") or 0.0)
        except Exception:
            pass

        disb_map = defaultdict(float)
        try:
            q_disb = uow.client.table("loans") \
                .select("loan_amount, disbursement_date, start_date, status") \
                .gte("disbursement_date", monday.isoformat()) \
                .lte("disbursement_date", sunday.isoformat()) \
                .execute()
            for l in (q_disb.data or []):
                st = str(l.get("status") or "").upper()
                if st in ["ACTIVE", "APPROVED", "COMPLETED"]:
                    d_str = str(l.get("disbursement_date") or l.get("start_date") or "")
                    disb_map[d_str] += float(l.get("loan_amount") or 0.0)
        except Exception:
            pass

        days = []
        day_labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        for i in range(7):
            cur_d = monday + timedelta(days=i)
            cur_iso = cur_d.isoformat()
            is_work, reason = BusinessDateService.is_working_day(cur_d)
            days.append({
                "day": day_labels[i],
                "date": cur_iso,
                "is_working_day": is_work,
                "status_reason": reason,
                "collections": rep_map.get(cur_iso, 0.0),
                "disbursements": disb_map.get(cur_iso, 0.0)
            })
        return days

    @classmethod
    def get_branch_detail_metrics(
        cls,
        uow: UnitOfWork,
        branch_id: str,
        business_date: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Gathers comprehensive operational and portfolio performance metrics for a single
        branch when drilled down by Global Admin.
        Derived strictly from Account 1000 for vault cash and dedicated payoff/recovery records.
        """
        p_date = date.today()
        if business_date and str(business_date).strip() and str(business_date).strip().lower() not in ["null", "undefined", "none"]:
            try:
                p_date = date.fromisoformat(str(business_date).strip())
            except (ValueError, TypeError):
                p_date = date.today()
        p_date_str = p_date.isoformat()

        # 1. Resolve Branch Name & Manager
        branch_name = "Branch"
        manager_name = "Branch Manager"
        try:
            res_b = uow.client.table("branches").select("branch_id, name").eq("branch_id", branch_id).execute()
            if res_b.data:
                branch_name = res_b.data[0].get("name") or "Branch"
        except Exception:
            pass

        try:
            res_mgr = uow.client.table("app_users").select("full_name, username").in_("role", ["BM", "Branch Manager"]).eq("branch_id", branch_id).execute()
            if res_mgr.data:
                manager_name = res_mgr.data[0].get("full_name") or res_mgr.data[0].get("username") or "Branch Manager"
        except Exception:
            pass

        # 2. Vault Cash in Custody (Account 1000 Double-Entry Truth)
        vault_cash = 0.0
        try:
            res_leg = uow.client.table("financial_ledger_entries") \
                .select("amount, side") \
                .eq("branch_id", branch_id) \
                .eq("account_code", "1000") \
                .lte("created_at", f"{p_date_str}T23:59:59") \
                .execute()
            for r in (res_leg.data or []):
                amt = float(r.get("amount") or 0.0)
                vault_cash += amt if r.get("side") == "Debit" else -amt
            vault_cash = max(0.0, vault_cash)
        except Exception:
            pass

        # 3 & 5. Active Loans, Credit Book, Option A Overdue & Recoveries
        from services.overdue_metrics_service import OverdueMetricsService
        active_credit_book = 0.0
        active_borrowers_set = set()
        overdue_amount = 0.0
        defaulters_count = 0
        par_pct = 0.0
        par_band = OverdueMetricsService.classify_par_band(0.0)
        overdue_recovered = 0.0
        recoveries_count = 0
        full_recoveries_count = 0
        recovery_rate_pct = 0.0
        total_disbursed_ytd = 0.0
        disb_count_ytd = 0
        try:
            res_loans = fetch_all_paginated(
                uow.client.table("loans")
                .select(
                    "loan_id, client_id, branch_id, officer_id, loan_amount, active_credit, total_due, "
                    "loan_repay, start_date, created_at, status, expected_end_date, is_deleted, extra_fields, "
                    "loan_products(name, repayment_cycle, installments)"
                )
                .eq("branch_id", branch_id)
            )
            branch_loans = [l for l in res_loans if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")]
            for l in branch_loans:
                st = str(l.get("status") or "").upper()
                l_amt = float(l.get("loan_amount") or 0.0)
                ac_amt = float(l.get("active_credit") or l_amt)
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"]:
                    total_disbursed_ytd += l_amt
                    disb_count_ytd += 1
                if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"] and l.get("client_id"):
                    active_borrowers_set.add(str(l.get("client_id")))

            b_det_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id,
                evaluation_date=p_date,
                recovery_start_date=date(p_date.year, 1, 1),
                recovery_end_date=p_date,
                preloaded_loans=branch_loans,
            )
            active_credit_book = float(b_det_snap.get("total_active_credit") or 0.0)
            overdue_amount = float(b_det_snap.get("total_overdue_amount") or 0.0)
            par_pct = float(b_det_snap.get("par_pct") or 0.0)
            par_band = b_det_snap.get("par_band") or par_band
            defaulters_count = int(b_det_snap.get("defaulters_count") or 0)
            overdue_recovered = float(b_det_snap.get("total_overdue_recovered") or 0.0)
            recoveries_count = int(b_det_snap.get("recovery_events_count") or 0)
            full_recoveries_count = int(b_det_snap.get("full_recoveries_count") or 0)
            recovery_rate_pct = float(b_det_snap.get("recovery_rate_pct") or 0.0)
        except Exception:
            pass

        _, prev_tier_det, _ = cls._score_zero_overdue_first(
            has_portfolio=(active_credit_book > 0 or total_disbursed_ytd > 0),
            overdue_amount=overdue_amount,
            overdue_recovered=overdue_recovered,
            defaulters_count=defaulters_count,
            recoveries_count=recoveries_count,
            full_recoveries_count=full_recoveries_count,
        )

        # 4. Collections Today (Excluding legacy onboarding per BR-DASH-006)
        today_collections = 0.0
        try:
            res_rep = uow.client.table("repayments") \
                .select("amount_paid, transaction_type, note") \
                .eq("branch_id", branch_id) \
                .eq("date", p_date_str) \
                .execute()
            for r in (res_rep.data or []):
                if str(r.get("transaction_type", "")).upper() == "ONBOARDING_LEGACY" or str(r.get("note", "")).strip() == "Legacy Repayments Onboarded":
                    continue
                today_collections += float(r.get("amount_paid") or 0.0)
        except Exception:
            pass

        # 6. Branch Operating Status
        op_state = "OPEN"
        try:
            res_eod = uow.client.table("area_eod_confirmations").select("status").eq("branch_id", branch_id).eq("closure_date", p_date_str).execute()
            if res_eod.data:
                eod_st = str(res_eod.data[0].get("status") or "").upper()
                if eod_st in ["CONFIRMED", "CLOSED"]:
                    op_state = "CLOSED"
                elif eod_st in ["PENDING", "READY_FOR_REVIEW"]:
                    op_state = "EOD_PENDING"
        except Exception:
            pass

        # 7. Credit Officers Roster for this Branch
        officers_list = []
        try:
            res_co = uow.client.table("app_users").select("id, username, full_name").in_("role", ["CO", "Credit Officer"]).eq("branch_id", branch_id).execute()
            for co in (res_co.data or []):
                officers_list.append({
                    "officer_id": str(co.get("id")),
                    "name": co.get("full_name") or co.get("username") or "Officer",
                    "username": co.get("username") or ""
                })
        except Exception:
            pass

        return {
            "branch_id": branch_id,
            "branch_name": branch_name,
            "manager_name": manager_name,
            "operational_status": op_state,
            "vault_cash_in_custody": vault_cash,
            "active_credit_book": active_credit_book,
            "active_borrowers_count": len(active_borrowers_set),
            "today_collections": today_collections,
            "overdue_amount": overdue_amount,
            "par_pct": par_pct,
            "par_band": par_band,
            "defaulters_count": defaulters_count,
            "overdue_recovered": overdue_recovered,
            "recoveries_count": recoveries_count,
            "full_recoveries_count": full_recoveries_count,
            "recovery_rate_pct": recovery_rate_pct,
            "prevention_tier": prev_tier_det,
            "total_disbursed_ytd": total_disbursed_ytd,
            "total_disbursed_count": disb_count_ytd,
            "officers_count": len(officers_list),
            "officers": officers_list
        }
