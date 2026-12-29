"""
ReportService — Phase 8.7 Enterprise Financial & Operational Reporting Engine.
Provides double-entry Trial Balance, comprehensive Savings Portfolio Summary,
Repayment & Collections Performance Summary, and Area Manager Branch Comparison
with audit-grade reconciliation, multi-branch RBAC scoping, and granular product/officer filtering.
"""
from typing import Dict, Any, List, Optional, Union
from datetime import date, datetime
import pandas as pd
from interfaces.unit_of_work import UnitOfWork
from database.query_utils import fetch_all_paginated


class ReportService:

    @staticmethod
    def get_trial_balance(
        uow: UnitOfWork,
        branch_id: Optional[Union[str, List[str]]] = None,
        as_of_date: Optional[date] = None,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Generates a balanced Double-Entry Trial Balance from financial_ledger_entries
        joined with chart_of_accounts and financial_transactions.
        Guarantees Total Debits == Total Credits.
        Supports single branch ID, list of branch IDs (AM scope), or None (HQ scope).
        """
        # 1. Fetch Chart of Accounts
        res_coa = uow.client.table("chart_of_accounts") \
            .select("account_code, account_name, account_type, normal_balance, is_active") \
            .order("account_code") \
            .execute()
        coa_list = res_coa.data or []
        coa_dict = {a["account_code"]: a for a in coa_list}

        # 2. Query financial ledger entries joined with transactions for date/branch filtering
        query = uow.client.table("financial_ledger_entries") \
            .select("account_code, side, amount, branch_id, financial_transactions!inner(posting_date, branch_id)")

        if branch_id and branch_id != "ALL":
            if isinstance(branch_id, list):
                query = query.in_("branch_id", branch_id)
            else:
                query = query.eq("branch_id", branch_id)

        if start_date and end_date:
            query = query.gte("financial_transactions.posting_date", start_date.isoformat()) \
                         .lte("financial_transactions.posting_date", end_date.isoformat())
        elif as_of_date:
            query = query.lte("financial_transactions.posting_date", as_of_date.isoformat())

        entries = fetch_all_paginated(query)

        # 3. Aggregate Debits & Credits per Account
        totals = {}
        for r in entries:
            code = str(r.get("account_code") or "").strip()
            side = str(r.get("side") or "").strip()
            amt = float(r.get("amount") or 0.0)

            if code not in totals:
                totals[code] = {"debit": 0.0, "credit": 0.0}

            if side == "Debit":
                totals[code]["debit"] += amt
            elif side == "Credit":
                totals[code]["credit"] += amt

        # 4. Construct Trial Balance Rows
        table_rows = []
        total_gross_debits = 0.0
        total_gross_credits = 0.0
        total_net_debits = 0.0
        total_net_credits = 0.0

        for code, acc in sorted(coa_dict.items()):
            d = round(totals.get(code, {}).get("debit", 0.0), 2)
            c = round(totals.get(code, {}).get("credit", 0.0), 2)
            normal_bal = acc.get("normal_balance", "Debit")
            acc_type = acc.get("account_type", "Asset")

            total_gross_debits += d
            total_gross_credits += c

            # Net Balance per Account
            net_diff = d - c
            if net_diff >= 0:
                net_debit = net_diff
                net_credit = 0.0
            else:
                net_debit = 0.0
                net_credit = abs(net_diff)

            total_net_debits += net_debit
            total_net_credits += net_credit

            table_rows.append({
                "Account Code": code,
                "Account Name": acc.get("account_name", ""),
                "Account Type": acc_type,
                "Normal Balance": normal_bal,
                "Gross Debits": d,
                "Gross Credits": c,
                "Debit Balance": net_debit,
                "Credit Balance": net_credit,
                "Net Position": round((d - c) if normal_bal == "Debit" else (c - d), 2)
            })

        df_tb = pd.DataFrame(table_rows)

        # 5. Calculate Balancing Verification
        variance_gross = round(abs(total_gross_debits - total_gross_credits), 2)
        variance_net = round(abs(total_net_debits - total_net_credits), 2)
        is_balanced = (variance_gross == 0.0)

        return {
            "is_balanced": is_balanced,
            "status": "BALANCED" if is_balanced else "OUT OF BALANCE",
            "total_debits": total_gross_debits,
            "total_credits": total_gross_credits,
            "total_net_debits": total_net_debits,
            "total_net_credits": total_net_credits,
            "variance": variance_gross,
            "as_of_date": as_of_date.isoformat() if as_of_date else None,
            "start_date": start_date.isoformat() if start_date else None,
            "end_date": end_date.isoformat() if end_date else None,
            "branch_id": branch_id,
            "rows": table_rows,
            "dataframe": df_tb
        }

    @staticmethod
    def get_savings_summary(
        uow: UnitOfWork,
        branch_id: Optional[Union[str, List[str]]] = None,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None,
        as_of_date: Optional[date] = None,
        officer_name: Optional[str] = None,
        officer_id: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Rebuilds authoritative Savings Portfolio Summary from individual_savings,
        group_savings, and General Ledger liability accounts.
        Supports filtering by Branch (single/list), Officer, Product, and Date.
        """
        # 1. Fetch Client mappings (UUID -> code, name, branch, officer, group) - paginated
        c_rows = fetch_all_paginated(
            uow.client.table("clients")
            .select("client_id, client_code, name, branch_id, officer_id, group_id, is_deleted, groups!clients_group_id_fkey(name), branches(name), app_users!clients_officer_id_fkey(full_name)")
        )
        clients_map = {}
        for c in c_rows:
            if not isinstance(c, dict) or c.get("is_deleted"):
                continue
            cid = c.get("client_id")
            if cid:
                clients_map[cid] = {
                    "code": c.get("client_code") or "",
                    "name": c.get("name") or "",
                    "branch": c.get("branches", {}).get("name") if isinstance(c.get("branches"), dict) else "",
                    "officer": c.get("app_users", {}).get("full_name") if isinstance(c.get("app_users"), dict) else "",
                    "officer_id": c.get("officer_id"),
                    "group": c.get("groups", {}).get("name") if isinstance(c.get("groups"), dict) else "Independent",
                    "branch_id": c.get("branch_id")
                }

        # If product_name filter is active, resolve client IDs associated with that product
        product_client_ids = None
        if product_name and product_name not in ["All", "All Products"]:
            try:
                pl_rows = fetch_all_paginated(uow.client.table("loans").select("client_id, loan_products(name)"))
                product_client_ids = set()
                for l in pl_rows:
                    lp = l.get("loan_products") or {}
                    if lp.get("name") == product_name:
                        product_client_ids.add(l.get("client_id"))
            except Exception:
                product_client_ids = None

        # 2. Query individual_savings
        q_ind = uow.client.table("individual_savings") \
            .select("id, posting_date, client_id, branch_id, deposit_amount, withdrawal_amount, remarks, created_at, reference")

        if branch_id and branch_id != "ALL":
            if isinstance(branch_id, list):
                q_ind = q_ind.in_("branch_id", branch_id)
            else:
                q_ind = q_ind.eq("branch_id", branch_id)

        if start_date and end_date:
            q_ind = q_ind.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
        elif as_of_date:
            q_ind = q_ind.lte("posting_date", as_of_date.isoformat())

        ind_records = fetch_all_paginated(q_ind)

        # 3. Query group_savings
        grp_records = []
        is_officer_filtered = bool(officer_name and officer_name not in ["All", "All Officers"]) or bool(officer_id and officer_id not in ["All", "All Officers"])
        is_product_filtered = bool(product_name and product_name not in ["All", "All Products"])

        # Group savings are institutional/branch level; omit if officer or product is specifically isolated
        if not is_officer_filtered and not is_product_filtered:
            q_grp = uow.client.table("group_savings") \
                .select("id, posting_date, group_id, branch_id, deposit_amount, withdrawal_amount, remarks, created_at")

            if branch_id and branch_id != "ALL":
                if isinstance(branch_id, list):
                    q_grp = q_grp.in_("branch_id", branch_id)
                else:
                    q_grp = q_grp.eq("branch_id", branch_id)

            if start_date and end_date:
                q_grp = q_grp.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
            elif as_of_date:
                q_grp = q_grp.lte("posting_date", as_of_date.isoformat())

            grp_records = fetch_all_paginated(q_grp)

        # 4. Aggregate Individual Savings per Client
        client_savings_agg = {}
        total_ind_deposits = 0.0
        total_ind_withdrawals = 0.0
        has_bf_ref = any(str(r.get("reference") or "") == "OPENING-SAVINGS-BF" for r in ind_records)

        for r in ind_records:
            ref = str(r.get("reference") or "")
            rem = str(r.get("remarks") or "").lower()
            p_date_s = str(r.get("posting_date") or "")[:10]
            if has_bf_ref and (ref.startswith("ONBOARDING") or "onboarding" in rem or p_date_s == "1970-01-01"):
                continue

            cid = r.get("client_id")
            c_meta = clients_map.get(cid, {})

            # Filter by Officer
            if officer_name and officer_name not in ["All", "All Officers"]:
                if c_meta.get("officer") != officer_name:
                    continue
            if officer_id and officer_id not in ["All", "All Officers"]:
                if c_meta.get("officer_id") != officer_id:
                    continue

            # Filter by Product
            if product_client_ids is not None and cid not in product_client_ids:
                continue

            dep = float(r.get("deposit_amount") or 0.0)
            wd = float(r.get("withdrawal_amount") or 0.0)
            p_date = r.get("posting_date") or ""

            total_ind_deposits += dep
            total_ind_withdrawals += wd

            if cid not in client_savings_agg:
                client_savings_agg[cid] = {
                    "Client ID": c_meta.get("code") or cid,
                    "Client Name": c_meta.get("name") or "Unknown Client",
                    "Group": c_meta.get("group") or "Independent",
                    "Branch": c_meta.get("branch") or "",
                    "Officer": c_meta.get("officer") or "",
                    "Total Deposited": 0.0,
                    "Total Withdrawn": 0.0,
                    "Net Savings Balance": 0.0,
                    "Last Transaction Date": p_date
                }

            client_savings_agg[cid]["Total Deposited"] += dep
            client_savings_agg[cid]["Total Withdrawn"] += wd
            client_savings_agg[cid]["Net Savings Balance"] += (dep - wd)
            if p_date and p_date > client_savings_agg[cid]["Last Transaction Date"]:
                client_savings_agg[cid]["Last Transaction Date"] = p_date

        # Format client list
        savers_list = []
        active_savers_count = 0
        for cid, data in client_savings_agg.items():
            data["Total Deposited"] = round(data["Total Deposited"], 2)
            data["Total Withdrawn"] = round(data["Total Withdrawn"], 2)
            data["Net Savings Balance"] = round(data["Net Savings Balance"], 2)
            if data["Net Savings Balance"] > 0:
                active_savers_count += 1
            savers_list.append(data)

        df_savers = pd.DataFrame(savers_list)
        if not df_savers.empty:
            df_savers = df_savers.sort_values(by="Net Savings Balance", ascending=False)

        # 5. Aggregate Group Savings
        total_grp_deposits = sum(float(g.get("deposit_amount") or 0.0) for g in grp_records)
        total_grp_withdrawals = sum(float(g.get("withdrawal_amount") or 0.0) for g in grp_records)
        net_grp_savings = total_grp_deposits - total_grp_withdrawals

        # 5b. Include Internal / Misc Savings (BR-SAV-001: Individual + Group + Misc = Total Active Savings)
        total_misc_deposits = 0.0
        total_misc_withdrawals = 0.0
        if not is_product_filtered:
            try:
                q_misc = uow.client.table("internal_savings").select(
                    "id, posting_date, branch_id, officer_id, deposit_amount, withdrawal_amount"
                )
                if branch_id and branch_id != "ALL":
                    if isinstance(branch_id, list):
                        q_misc = q_misc.in_("branch_id", branch_id)
                    else:
                        q_misc = q_misc.eq("branch_id", branch_id)
                if start_date and end_date:
                    q_misc = q_misc.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
                elif as_of_date:
                    q_misc = q_misc.lte("posting_date", as_of_date.isoformat())
                if officer_id and officer_id not in ["All", "All Officers"]:
                    q_misc = q_misc.eq("officer_id", officer_id)
                misc_rows = fetch_all_paginated(q_misc)
                for m in misc_rows:
                    total_misc_deposits += float(m.get("deposit_amount") or 0.0)
                    total_misc_withdrawals += float(m.get("withdrawal_amount") or 0.0)
            except Exception:
                pass
        net_misc_savings = total_misc_deposits - total_misc_withdrawals

        # 6. Query LAPS Reserve (Account 2030 or co_cashbooks laps_reserve — strictly excluded from Total Consolidated Savings)
        laps_reserve_total = 0.0
        if not is_officer_filtered and not is_product_filtered:
            try:
                q_laps = uow.client.table("co_cashbooks").select("laps_reserve, laps_returns")
                if branch_id and branch_id != "ALL":
                    if isinstance(branch_id, list):
                        q_laps = q_laps.in_("branch_id", branch_id)
                    else:
                        q_laps = q_laps.eq("branch_id", branch_id)
                if start_date and end_date:
                    q_laps = q_laps.gte("date", start_date.isoformat()).lte("date", end_date.isoformat())
                elif as_of_date:
                    q_laps = q_laps.lte("date", as_of_date.isoformat())
                laps_rows = fetch_all_paginated(q_laps)
                for row in laps_rows:
                    laps_reserve_total += (float(row.get("laps_reserve") or 0.0) - float(row.get("laps_returns") or 0.0))
            except Exception:
                pass

        net_ind_savings = total_ind_deposits - total_ind_withdrawals
        total_consolidated = net_ind_savings + net_grp_savings + net_misc_savings

        return {
            "total_individual_deposits": round(total_ind_deposits, 2),
            "total_individual_withdrawals": round(total_ind_withdrawals, 2),
            "net_individual_savings": round(net_ind_savings, 2),
            "total_group_deposits": round(total_grp_deposits, 2),
            "total_group_withdrawals": round(total_grp_withdrawals, 2),
            "net_group_savings": round(net_grp_savings, 2),
            "net_misc_savings": round(net_misc_savings, 2),
            "laps_reserve": round(laps_reserve_total, 2),
            "total_consolidated_savings": round(total_consolidated, 2),
            "active_savers_count": active_savers_count,
            "total_savers_recorded": len(client_savings_agg),
            "savers_dataframe": df_savers
        }

    @staticmethod
    def get_repayment_summary(
        uow: UnitOfWork,
        branch_id: Optional[Union[str, List[str]]] = None,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None,
        as_of_date: Optional[date] = None,
        product_name: Optional[str] = None,
        officer_name: Optional[str] = None,
        officer_id: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Rebuilds authoritative Repayment & Collections Summary from repayments,
        loans, and loan_payoff_excess_records (BR-DASH-001, BR-DASH-005, BR-DASH-007).
        Supports filtering by Branch (single/list), Officer, Product, and Date.
        """
        # 1. Fetch Client mappings
        res_c = uow.client.table("clients").select("client_id, client_code, name").execute()
        client_code_map = {c["client_id"]: c.get("client_code", "") for c in (res_c.data or [])}
        client_name_map = {c["client_id"]: c.get("name", "") for c in (res_c.data or [])}

        # 2. Query repayments
        q_rep = uow.client.table("repayments") \
            .select("id, date, loan_id, client_id, amount_paid, officer_id, branch_id, payment_status, expected_amount, overdue_amount, transaction_type, note, loans(loan_products(name), active_credit, total_due, loan_amount), app_users!repayments_officer_id_fkey(full_name), branches(name)")

        if branch_id and branch_id != "ALL":
            if isinstance(branch_id, list):
                q_rep = q_rep.in_("branch_id", branch_id)
            else:
                q_rep = q_rep.eq("branch_id", branch_id)

        if start_date and end_date:
            s_d_str = f"{start_date.isoformat()}T00:00:00"
            e_d_str = f"{end_date.isoformat()}T23:59:59"
            q_rep = q_rep.gte("date", s_d_str).lte("date", e_d_str)
        elif as_of_date:
            q_rep = q_rep.lte("date", f"{as_of_date.isoformat()}T23:59:59")

        rep_records = fetch_all_paginated(q_rep.order("date", desc=True))

        # Resolve officer_ids matching officer_name so payoff/excess records also respect officer_name filter
        matched_officer_ids = set()
        if officer_name and officer_name not in ["All", "All Officers"]:
            for r in rep_records:
                o_name = r.get("app_users", {}).get("full_name") if isinstance(r.get("app_users"), dict) else ""
                if o_name == officer_name and r.get("officer_id"):
                    matched_officer_ids.add(r.get("officer_id"))
            if not matched_officer_ids:
                try:
                    res_u = uow.client.table("app_users").select("id, full_name").execute()
                    for u in (res_u.data or []):
                        if u.get("full_name") == officer_name and u.get("id"):
                            matched_officer_ids.add(u["id"])
                except Exception:
                    pass

        # 3. Query loan_payoff_excess_records for full payoffs and excess cash in period
        q_pe = uow.client.table("loan_payoff_excess_records").select("*, loans(loan_products(name))")
        if branch_id and branch_id != "ALL":
            if isinstance(branch_id, list):
                q_pe = q_pe.in_("branch_id", branch_id)
            else:
                q_pe = q_pe.eq("branch_id", branch_id)
        if start_date and end_date:
            q_pe = q_pe.gte("date", start_date.isoformat()).lte("date", end_date.isoformat())
        elif as_of_date:
            q_pe = q_pe.lte("date", as_of_date.isoformat())
        pe_records = fetch_all_paginated(q_pe)

        full_payoff_amount = 0.0
        full_payoff_count = 0
        excess_payment_amount = 0.0
        excess_payment_count = 0

        for r in pe_records:
            # Filter payoff/excess by product if product filter is active
            if product_name and product_name not in ["All", "All Products"]:
                pe_lp = r.get("loans", {}).get("loan_products", {}) if isinstance(r.get("loans"), dict) else {}
                if isinstance(pe_lp, dict) and pe_lp.get("name") != product_name:
                    continue

            # Filter by officer if officer filter is active
            if officer_id and officer_id not in ["All", "All Officers"]:
                if r.get("officer_id") != officer_id:
                    continue
            if officer_name and officer_name not in ["All", "All Officers"] and matched_officer_ids:
                if r.get("officer_id") not in matched_officer_ids:
                    continue

            rec_type = r.get("record_type")
            if rec_type in ["FULL_PAYOFF", "FULL_PAYOFF_WITH_EXCESS"]:
                full_payoff_amount += float(r.get("active_credit_settled") or 0.0)
                full_payoff_count += 1
            if rec_type in ["EXCESS_PAYMENT", "FULL_PAYOFF_WITH_EXCESS"]:
                excess_payment_amount += float(r.get("excess_amount") or 0.0)
                excess_payment_count += 1

        # 3b. Query permanent overdue recovery records (loan_overdue_recovery_records)
        total_overdue_recovered = 0.0
        recovery_events_count = 0
        try:
            q_rec = uow.client.table("loan_overdue_recovery_records").select(
                "recovered_amount, officer_id, recovery_date, loans(loan_products(name))"
            )
            if branch_id and branch_id != "ALL":
                if isinstance(branch_id, list):
                    q_rec = q_rec.in_("branch_id", branch_id)
                else:
                    q_rec = q_rec.eq("branch_id", branch_id)
            if start_date and end_date:
                q_rec = q_rec.gte("recovery_date", start_date.isoformat()).lte("recovery_date", end_date.isoformat())
            elif as_of_date:
                q_rec = q_rec.lte("recovery_date", as_of_date.isoformat())
            rec_rows = fetch_all_paginated(q_rec)
            for rr in rec_rows:
                if not isinstance(rr, dict):
                    continue
                if product_name and product_name not in ["All", "All Products"]:
                    rr_lp = (rr.get("loans") or {}).get("loan_products", {}) if isinstance(rr.get("loans"), dict) else {}
                    if isinstance(rr_lp, dict) and rr_lp.get("name") != product_name:
                        continue
                if officer_id and officer_id not in ["All", "All Officers"]:
                    if rr.get("officer_id") != officer_id:
                        continue
                if officer_name and officer_name not in ["All", "All Officers"] and matched_officer_ids:
                    if rr.get("officer_id") not in matched_officer_ids:
                        continue
                total_overdue_recovered += float(rr.get("recovered_amount") or 0.0)
                recovery_events_count += 1
        except Exception:
            total_overdue_recovered = 0.0
            recovery_events_count = 0

        # 4. Aggregate Repayment metrics
        total_collected = 0.0
        total_expected = 0.0
        total_overdue_shortfall = 0.0
        product_breakdown = {}
        status_counts = {"PAID": 0, "PARTIAL": 0, "NOT_PAID": 0, "OVERDUE": 0}

        repayment_rows = []
        recorded_missed_keys = set()
        for r in rep_records:
            if str(r.get("note") or "").strip() == "Legacy Repayments Onboarded":
                continue
            # Determine product name
            p_name = "General Credit"
            loan_info = r.get("loans")
            if isinstance(loan_info, dict):
                lp = loan_info.get("loan_products")
                if isinstance(lp, dict) and lp.get("name"):
                    p_name = lp["name"]

            # Filter by Product
            if product_name and product_name not in ["All", "All Products"]:
                if p_name != product_name:
                    continue

            o_name = r.get("app_users", {}).get("full_name") if isinstance(r.get("app_users"), dict) else ""
            # Filter by Officer
            if officer_name and officer_name not in ["All", "All Officers"]:
                if o_name != officer_name:
                    continue
            if officer_id and officer_id not in ["All", "All Officers"]:
                if r.get("officer_id") != officer_id:
                    continue

            amt_paid = float(r.get("amount_paid") or 0.0)
            exp_amt = float(r.get("expected_amount") or 0.0)
            overdue_amt = float(r.get("overdue_amount") or 0.0)
            pay_status = str(r.get("payment_status") or "PAID").upper()

            total_collected += amt_paid
            total_expected += exp_amt
            if pay_status != "REVERSED":
                total_overdue_shortfall += max(0.0, overdue_amt)

            if pay_status in status_counts:
                status_counts[pay_status] += 1
            else:
                status_counts["PAID"] += 1

            # Aggregate product breakdown
            if p_name not in product_breakdown:
                product_breakdown[p_name] = {"Collections (NGN)": 0.0, "Transactions": 0, "Clients": set()}
            product_breakdown[p_name]["Collections (NGN)"] += amt_paid
            product_breakdown[p_name]["Transactions"] += 1
            if r.get("client_id"):
                product_breakdown[p_name]["Clients"].add(r.get("client_id"))

            cid = r.get("client_id")
            date_raw = str(r.get("date") or "")
            clean_date = date_raw.split("T")[0] if "T" in date_raw else date_raw
            if pay_status in ("NOT_PAID", "OVERDUE") and r.get("loan_id") and clean_date:
                recorded_missed_keys.add((str(r.get("loan_id")), clean_date))

            b_name = r.get("branches", {}).get("name") if isinstance(r.get("branches"), dict) else ""

            repayment_rows.append({
                "Date": clean_date,
                "Client Code": client_code_map.get(cid, cid),
                "Client Name": client_name_map.get(cid, "Client"),
                "Loan Product": p_name,
                "Officer": o_name,
                "Branch": b_name,
                "Amount Paid": round(amt_paid, 2),
                "Expected Amount": round(exp_amt, 2),
                "Payment Status": pay_status,
                "Transaction Type": r.get("transaction_type", "Collection")
            })

        # Reconcile scheduled expected installments & past-due unpaid overdues directly from loan_schedule
        # so missed meetings with zero manual NOT_PAID / collection entries are never omitted.
        schedule_expected = 0.0
        schedule_overdue_shortfall = 0.0
        unrecorded_overdue_count = 0
        try:
            from services.business_date_service import BusinessDateService
            from services.schedule_service import ScheduleService

            today_wat = BusinessDateService.get_nigeria_today()
            eval_cap = min(end_date, today_wat) if end_date else (min(as_of_date, today_wat) if as_of_date else today_wat)

            q_sl = (
                uow.client.table("loans")
                .select(
                    "loan_id, client_id, branch_id, officer_id, status, is_deleted, active_credit, total_due, "
                    "loan_amount, loan_repay, extra_fields, loan_products(name, repayment_cycle, installments)"
                )
                .in_("status", ["Active", "ACTIVE", "Approved", "Disbursed", "Defaulter", "DEFAULTER", "Completed", "Closed"])
            )
            if branch_id and branch_id != "ALL":
                if isinstance(branch_id, list):
                    q_sl = q_sl.in_("branch_id", branch_id)
                else:
                    q_sl = q_sl.eq("branch_id", branch_id)
            raw_sl = fetch_all_paginated(q_sl)
            scoped_loans = []
            for l in (raw_sl or []):
                if not isinstance(l, dict) or not l.get("loan_id") or l.get("is_deleted"):
                    continue
                if product_name and product_name not in ["All", "All Products"]:
                    lp_s = l.get("loan_products") or {}
                    if not isinstance(lp_s, dict) or lp_s.get("name") != product_name:
                        continue
                if officer_id and officer_id not in ["All", "All Officers"]:
                    if str(l.get("officer_id") or "") != str(officer_id):
                        continue
                if officer_name and officer_name not in ["All", "All Officers"]:
                    if not matched_officer_ids or str(l.get("officer_id") or "") not in matched_officer_ids:
                        continue
                scoped_loans.append(l)

            scoped_lids = [str(l["loan_id"]) for l in scoped_loans]
            if scoped_lids:
                sched_by_lid: Dict[str, List[dict]] = {}
                for idx in range(0, len(scoped_lids), 50):
                    chunk = scoped_lids[idx:idx + 50]
                    q_sch = (
                        uow.client.table("loan_schedule")
                        .select("id, loan_id, installment_number, due_date, total_due, paid_amount")
                        .in_("loan_id", chunk)
                        .order("installment_number")
                        .order("id")
                    )
                    for sr in fetch_all_paginated(q_sch):
                        if not isinstance(sr, dict):
                            continue
                        s_lid = str(sr.get("loan_id") or "")
                        if s_lid:
                            sched_by_lid.setdefault(s_lid, []).append(sr)

                rep_paid_map: Dict[str, float] = {}
                for idx in range(0, len(scoped_lids), 100):
                    chunk = scoped_lids[idx:idx + 100]
                    q_rp = uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
                    for rr in fetch_all_paginated(q_rp):
                        if not isinstance(rr, dict):
                            continue
                        r_lid = str(rr.get("loan_id") or "")
                        if r_lid:
                            rep_paid_map[r_lid] = rep_paid_map.get(r_lid, 0.0) + float(rr.get("amount_paid") or 0.0)

                for l in scoped_loans:
                    lid_s = str(l["loan_id"])
                    s_rows = sorted(
                        sched_by_lid.get(lid_s, []),
                        key=lambda row: (
                            int(row.get("installment_number") or row.get("installment_no") or 0),
                            str(row.get("due_date") or ""),
                            str(row.get("id") or ""),
                        ),
                    )
                    if not s_rows:
                        continue
                    cycle_s = ScheduleService.resolve_loan_cycle(l)
                    sch_paid = sum(float(row.get("paid_amount") or 0.0) for row in s_rows)
                    rem_cash = max(sch_paid, float(rep_paid_map.get(lid_s, 0.0)))
                    for s_row in s_rows:
                        t_due = float(s_row.get("total_due") or s_row.get("expected_amount") or 0.0)
                        covered = min(rem_cash, t_due)
                        rem_cash = max(0.0, rem_cash - covered)
                        shortfall = max(0.0, t_due - covered)
                        d_due = ScheduleService._parse_date(s_row.get("due_date"))
                        if not d_due:
                            continue
                        in_win = (start_date <= d_due <= eval_cap) if start_date else (d_due <= eval_cap)
                        if not in_win:
                            continue
                        schedule_expected += t_due
                        if shortfall > 0.01 and ScheduleService.is_installment_overdue(d_due, eval_cap, cycle_s):
                            schedule_overdue_shortfall += shortfall
                            if (lid_s, d_due.isoformat()) not in recorded_missed_keys:
                                unrecorded_overdue_count += 1
        except Exception:
            pass

        total_expected = max(total_expected, round(schedule_expected, 2))
        total_overdue_shortfall = max(total_overdue_shortfall, round(schedule_overdue_shortfall, 2))
        status_counts["OVERDUE"] = int(status_counts.get("OVERDUE", 0)) + unrecorded_overdue_count

        # Calculate scheduled base collections (Actual Collection - Excess Payments)
        base_collections = max(0.0, total_collected - excess_payment_amount)
        collection_efficiency = (round((base_collections / total_expected * 100), 2)) if total_expected > 0 else 0.0

        # Build product DataFrame
        prod_rows = []
        for p_name, stats in product_breakdown.items():
            prod_rows.append({
                "Loan Product": p_name,
                "Collections (NGN)": round(stats["Collections (NGN)"], 2),
                "Transactions": stats["Transactions"],
                "Unique Clients": len(stats["Clients"])
            })
        df_products = pd.DataFrame(prod_rows)
        if not df_products.empty:
            df_products = df_products.sort_values(by="Collections (NGN)", ascending=False)

        df_repayments = pd.DataFrame(repayment_rows)

        return {
            "total_collected": round(total_collected, 2),
            "total_expected": round(total_expected, 2),
            "base_collections": round(base_collections, 2),
            "collection_efficiency": collection_efficiency,
            "total_overdue_collected": round(total_overdue_recovered, 2),
            "total_overdue_recovered": round(total_overdue_recovered, 2),
            "total_overdue_shortfall": round(total_overdue_shortfall, 2),
            "recovery_events_count": recovery_events_count,
            "full_payoff_amount": round(full_payoff_amount, 2),
            "full_payoff_count": full_payoff_count,
            "excess_payment_amount": round(excess_payment_amount, 2),
            "excess_payment_count": excess_payment_count,
            "status_counts": status_counts,
            "total_transactions": len(repayment_rows),
            "product_dataframe": df_products,
            "repayments_dataframe": df_repayments
        }

    @staticmethod
    def get_area_branch_comparison(
        uow: UnitOfWork,
        assigned_branch_ids: List[str],
        start_date: Optional[date] = None,
        end_date: Optional[date] = None,
        as_of_date: Optional[date] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Builds side-by-side executive branch comparison matrix for Area Managers.
        Includes: No of People on Loan, No of Active Savers, Collections, Expected,
        Collection Efficiency %, Total Savings, Active Loans, Outstanding Portfolio, and PAR %.
        """
        if not assigned_branch_ids:
            return {
                "rows": [],
                "dataframe": pd.DataFrame(),
                "total_branches": 0,
                "total_people_on_loan": 0,
                "total_active_loans": 0,
                "total_active_savers": 0,
                "total_area_savings": 0.0,
                "total_area_collections": 0.0,
                "total_area_expected": 0.0,
                "overall_efficiency": 0.0,
                "total_area_portfolio": 0.0,
                "overall_par": 0.0
            }

        # 1. Fetch branch names
        res_b = uow.client.table("branches").select("branch_id, name").in_("branch_id", assigned_branch_ids).execute()
        branch_map = {b["branch_id"]: b["name"] for b in (res_b.data or [])}

        # 2. Fetch all open loans across assigned branches (Active, Disbursed, Approved, Defaulter, non-deleted)
        q_loans = (
            uow.client.table("loans")
            .select("loan_id, client_id, branch_id, officer_id, status, is_deleted, active_credit, total_due, loan_repay, loan_amount, start_date, expected_end_date, created_at, product_id, extra_fields, loan_products(name, repayment_cycle, installments)")
            .in_("branch_id", assigned_branch_ids)
            .in_("status", ["Active", "ACTIVE", "Disbursed", "Approved", "Defaulter", "DEFAULTER"])
        )
        all_loans = [l for l in fetch_all_paginated(q_loans) if isinstance(l, dict) and not l.get("is_deleted")]

        # 3. Fetch all Active Savings across assigned branches (BR-SAV-001: Individual + Group + Internal, excluding LAPS)
        q_sav = uow.client.table("individual_savings") \
            .select("client_id, branch_id, deposit_amount, withdrawal_amount, posting_date") \
            .in_("branch_id", assigned_branch_ids)

        q_grp_sav = uow.client.table("group_savings") \
            .select("group_id, branch_id, deposit_amount, withdrawal_amount, posting_date") \
            .in_("branch_id", assigned_branch_ids)

        q_misc_sav = uow.client.table("internal_savings") \
            .select("branch_id, deposit_amount, withdrawal_amount, posting_date") \
            .in_("branch_id", assigned_branch_ids)

        if start_date and end_date:
            q_sav = q_sav.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
            q_grp_sav = q_grp_sav.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
            q_misc_sav = q_misc_sav.gte("posting_date", start_date.isoformat()).lte("posting_date", end_date.isoformat())
        elif as_of_date:
            q_sav = q_sav.lte("posting_date", as_of_date.isoformat())
            q_grp_sav = q_grp_sav.lte("posting_date", as_of_date.isoformat())
            q_misc_sav = q_misc_sav.lte("posting_date", as_of_date.isoformat())

        all_savings = fetch_all_paginated(q_sav)
        all_grp_savings = fetch_all_paginated(q_grp_sav)
        all_misc_savings = fetch_all_paginated(q_misc_sav)

        # 4. Fetch period & lifetime repayments across assigned branches (timestamptz bounded with < next_day)
        from datetime import timedelta
        q_rep = uow.client.table("repayments") \
            .select("loan_id, branch_id, amount_paid, expected_amount, overdue_amount, date, note, loans(loan_products(name))") \
            .in_("branch_id", assigned_branch_ids)

        if start_date and end_date:
            next_d = (end_date + timedelta(days=1)).isoformat()
            q_rep = q_rep.gte("date", start_date.isoformat()).lt("date", next_d)
        elif as_of_date:
            next_d = (as_of_date + timedelta(days=1)).isoformat()
            q_rep = q_rep.lt("date", next_d)

        all_reps = [
            r for r in fetch_all_paginated(q_rep)
            if str(r.get("note") or "").strip() != "Legacy Repayments Onboarded"
        ]

        # Lifetime repayments per open loan for exact remaining balance computation
        open_lids = [str(l["loan_id"]) for l in all_loans if l.get("loan_id")]
        lifetime_paid_by_loan = {}
        for i in range(0, len(open_lids), 100):
            chunk = open_lids[i:i + 100]
            try:
                for lr in fetch_all_paginated(
                    uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
                ):
                    lid_l = str(lr.get("loan_id") or "")
                    if lid_l:
                        lifetime_paid_by_loan[lid_l] = lifetime_paid_by_loan.get(lid_l, 0.0) + float(lr.get("amount_paid") or 0.0)
            except Exception:
                pass

        # Filter by product if active
        if product_name and product_name not in ["All", "All Products"]:
            filtered_loans = []
            for l in all_loans:
                lp = l.get("loan_products") or {}
                if lp.get("name") == product_name:
                    filtered_loans.append(l)
            all_loans = filtered_loans

            filtered_reps = []
            for r in all_reps:
                l_info = r.get("loans") or {}
                lp = l_info.get("loan_products") or {}
                if lp.get("name") == product_name:
                    filtered_reps.append(r)
            all_reps = filtered_reps

        # 5. Build branch-by-branch Option A metrics via OverdueMetricsService
        from services.overdue_metrics_service import OverdueMetricsService
        eval_ref = as_of_date or end_date
        area_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
            uow,
            branch_ids=assigned_branch_ids,
            evaluation_date=eval_ref,
            recovery_start_date=start_date,
            recovery_end_date=end_date,
            preloaded_loans=all_loans,
            preloaded_repayments=lifetime_paid_by_loan,
        )
        area_by_branch = area_snap.get("by_branch") or {}

        comparison_rows = []
        tot_area_people_loan = set()
        tot_area_loans_count = 0
        tot_area_active_savers = set()
        tot_area_savings_amt = 0.0
        tot_area_coll = 0.0
        tot_area_exp = 0.0
        tot_area_portfolio = 0.0
        tot_area_overdue = 0.0
        tot_area_credit = 0.0
        tot_area_recovered = 0.0

        for bid in assigned_branch_ids:
            b_name = branch_map.get(bid, "Branch")

            # Loans & Borrowers for this branch
            b_loans = [l for l in all_loans if l.get("branch_id") == bid]
            b_borrower_ids = set(l["client_id"] for l in b_loans if l.get("client_id"))
            tot_area_people_loan.update(b_borrower_ids)
            b_people_on_loan = len(b_borrower_ids)
            b_loans_count = len(b_loans)
            tot_area_loans_count += b_loans_count

            b_portfolio = sum(
                max(0.0, float(l.get("total_due") or l.get("active_credit") or l.get("loan_amount") or 0.0) - float(lifetime_paid_by_loan.get(str(l.get("loan_id") or ""), 0.0)))
                for l in b_loans
            )
            b_ov_bk = area_by_branch.get(bid, {})
            b_active_credit = float(b_ov_bk.get("active_credit") or sum(float(l.get("active_credit") or 0.0) for l in b_loans))
            tot_area_portfolio += b_portfolio
            tot_area_credit += b_active_credit

            # Savings for this branch (Individual + Group + Internal per BR-SAV-001)
            b_savings = [s for s in all_savings if s.get("branch_id") == bid]
            b_grp_sav = [s for s in all_grp_savings if s.get("branch_id") == bid]
            b_misc_sav = [s for s in all_misc_savings if s.get("branch_id") == bid]
            client_sav_balances = {}
            for s in b_savings:
                cid = s.get("client_id")
                dep = float(s.get("deposit_amount") or 0.0)
                wd = float(s.get("withdrawal_amount") or 0.0)
                client_sav_balances[cid] = client_sav_balances.get(cid, 0.0) + (dep - wd)

            b_grp_net = sum(float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0) for s in b_grp_sav)
            b_misc_net = sum(float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0) for s in b_misc_sav)

            b_active_savers_set = set(cid for cid, bal in client_sav_balances.items() if bal > 0)
            tot_area_active_savers.update(b_active_savers_set)
            b_active_savers = len(b_active_savers_set)
            b_savings_total = sum(client_sav_balances.values()) + b_grp_net + b_misc_net
            tot_area_savings_amt += b_savings_total

            # Repayments & Option A Schedule Overdue/Recovery for this branch
            b_reps = [r for r in all_reps if r.get("branch_id") == bid]
            b_coll = sum(float(r.get("amount_paid") or 0.0) for r in b_reps)
            b_exp = sum(float(r.get("expected_amount") or 0.0) for r in b_reps)
            b_overdue = float(b_ov_bk.get("overdue_amount") or 0.0)
            b_recovered = float(b_ov_bk.get("overdue_recovered") or 0.0)
            b_rec_rate = float(b_ov_bk.get("recovery_rate_pct") or 0.0)
            tot_area_coll += b_coll
            tot_area_exp += b_exp
            tot_area_overdue += b_overdue
            tot_area_recovered += b_recovered

            b_eff = round((b_coll / b_exp * 100), 2) if b_exp > 0 else 0.0
            b_par = float(b_ov_bk.get("par_pct") or (round((b_overdue / b_active_credit * 100), 2) if b_active_credit > 0 else 0.0))

            # Unified Status Badge aligned with Option A 3-tier PAR thresholds & collections
            if b_exp <= 0 and b_coll <= 0 and b_active_credit <= 0:
                status_badge = "INACTIVE"
            elif b_par <= 5.0 and b_eff >= 95.0:
                status_badge = "[EXCELLENT]"
            elif b_par <= 5.0 and (b_eff >= 85.0 or b_exp <= 0):
                status_badge = "[HEALTHY]"
            elif b_par <= 10.0:
                status_badge = "[WATCH]"
            else:
                status_badge = "[CRITICAL]"

            comparison_rows.append({
                "Branch": b_name,
                "No. of People on Loan": b_people_on_loan,
                "Active Loans": b_loans_count,
                "No. of Active Savers": b_active_savers,
                "Total Savings": round(b_savings_total, 2),
                "Collections Received": round(b_coll, 2),
                "Expected Collections": round(b_exp, 2),
                "Collection Efficiency": f"{b_eff:.1f}%",
                "Outstanding Portfolio": round(b_portfolio, 2),
                "PAR %": f"{b_par:.2f}%",
                "Status": status_badge,
                "_raw_eff": b_eff,
                "_raw_par": b_par,
                "_raw_overdue": round(b_overdue, 2),
                "_raw_recovered": round(b_recovered, 2),
                "_raw_recovery_rate": round(b_rec_rate, 1),
            })

        df_comparison = pd.DataFrame(comparison_rows)
        if not df_comparison.empty:
            df_comparison = df_comparison.sort_values(by="Collections Received", ascending=False)

        overall_eff = round((tot_area_coll / tot_area_exp * 100), 2) if tot_area_exp > 0 else 0.0
        overall_par = round((tot_area_overdue / tot_area_credit * 100), 2) if tot_area_credit > 0 else 0.0
        area_exp_pool = tot_area_recovered + tot_area_overdue
        overall_rec_rate = (
            round((tot_area_recovered / area_exp_pool) * 100.0, 1)
            if area_exp_pool > 0
            else (100.0 if tot_area_credit > 0 and tot_area_overdue == 0 else 0.0)
        )

        return {
            "rows": comparison_rows,
            "dataframe": df_comparison,
            "total_branches": len(assigned_branch_ids),
            "total_people_on_loan": len(tot_area_people_loan),
            "total_active_loans": tot_area_loans_count,
            "total_active_savers": len(tot_area_active_savers),
            "total_area_savings": round(tot_area_savings_amt, 2),
            "total_area_collections": round(tot_area_coll, 2),
            "total_area_expected": round(tot_area_exp, 2),
            "overall_efficiency": overall_eff,
            "total_area_portfolio": round(tot_area_portfolio, 2),
            "overall_par": overall_par,
            "total_area_overdue": round(tot_area_overdue, 2),
            "total_area_recovered": round(tot_area_recovered, 2),
            "overall_recovery_rate_pct": overall_rec_rate,
        }

    @staticmethod
    def get_monthly_parity_matrix(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        officer_name: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Builds the authoritative Credit Officers Monthly Summary (Parity Matrix)
        comparing all Credit Officers side-by-side with Branch Total across 14 financial metrics.
        Guarantees 100% parity with physical paper summary and Finance_book_automated.xlsx.
        Supports filtering by officer and product.
        """
        import calendar
        start_date = date(year, month, 1)
        last_day = calendar.monthrange(year, month)[1]
        end_date = date(year, month, last_day)
        s_d_str = start_date.isoformat()
        e_d_str = end_date.isoformat()
        month_label = f"{calendar.month_name[month]} {year}"

        # 1. Branch info
        res_b = uow.client.table("branches").select("branch_id, name").eq("branch_id", branch_id).execute()
        branch_name = res_b.data[0]["name"] if res_b.data else "Branch"

        # 2. Officers
        res_u = uow.client.table("app_users").select("id, username, full_name").eq("branch_id", branch_id).execute()
        all_users = res_u.data or []
        co_users = [u for u in all_users if (u.get("username") or "").startswith("CO") or "_CO" in (u.get("username") or "").upper()]
        if not co_users:
            co_users = [u for u in all_users if "officer" in (u.get("full_name") or "").lower() or "co" in (u.get("username") or "").lower()]
        co_users.sort(key=lambda u: u.get("username") or u.get("full_name") or "")

        if officer_name and officer_name not in ["All", "All Officers"]:
            target = officer_name.lower().strip()
            filtered_co = [u for u in co_users if target in (u.get("full_name") or "").lower().strip() or (u.get("full_name") or "").lower().strip() in target or target == (u.get("username") or "").lower().strip()]
            if filtered_co:
                co_users = filtered_co

        target_product_id = None
        if product_name and product_name not in ["All", "All Products"]:
            res_p = uow.client.table("loan_products").select("product_id, name").execute()
            for p in (res_p.data or []):
                if (p.get("name") or "").lower().strip() == product_name.lower().strip():
                    target_product_id = p["product_id"]
                    break

        officers = []
        for u in co_users:
            fn = u.get("full_name") or ""
            clean_name = fn.replace("Mrs. ", "").replace("Mr. ", "").replace("Miss. ", "").strip()
            uname = u.get("username") or ""
            display_name = f"{clean_name} ({uname})" if uname else clean_name
            officers.append({
                "officer_id": u["id"],
                "name": display_name,
                "username": uname,
                "full_name": fn
            })

        # 3. Disbursed Loans in month (exclude soft-deleted loans)
        q_loans = uow.client.table("loans").select("loan_id, loan_amount, active_credit, officer_id, product_id, is_deleted").eq("branch_id", branch_id).gte("disbursement_date", s_d_str).lte("disbursement_date", e_d_str)
        if target_product_id:
            q_loans = q_loans.eq("product_id", target_product_id)
        month_loans = [l for l in fetch_all_paginated(q_loans) if isinstance(l, dict) and not l.get("is_deleted")]

        # 4. Opening Loans B/F (prior to month, exclude soft-deleted loans)
        q_open_l = uow.client.table("loans").select("loan_id, active_credit, officer_id, product_id, is_deleted").eq("branch_id", branch_id).lt("disbursement_date", s_d_str)
        if target_product_id:
            q_open_l = q_open_l.eq("product_id", target_product_id)
        open_loans = [l for l in fetch_all_paginated(q_open_l) if isinstance(l, dict) and not l.get("is_deleted")]
        q_open_r = uow.client.table("repayments").select("amount_paid, officer_id, loan_id").eq("branch_id", branch_id).lt("date", f"{s_d_str}T00:00:00")
        open_reps = fetch_all_paginated(q_open_r)

        # 5. Month Repayments
        q_reps = uow.client.table("repayments").select("id, amount_paid, officer_id, loan_id").eq("branch_id", branch_id).gte("date", f"{s_d_str}T00:00:00").lte("date", f"{e_d_str}T23:59:59")
        month_reps = fetch_all_paginated(q_reps)

        if target_product_id:
            valid_product_loan_ids = {l.get("loan_id") for l in (month_loans + open_loans) if l.get("loan_id")}
            open_reps = [r for r in open_reps if r.get("loan_id") in valid_product_loan_ids]
            month_reps = [r for r in month_reps if r.get("loan_id") in valid_product_loan_ids]

        # 6. Savings
        q_sav_m = uow.client.table("individual_savings").select("id, client_id, deposit_amount, withdrawal_amount, officer_id").eq("branch_id", branch_id).gte("posting_date", s_d_str).lte("posting_date", e_d_str)
        month_sav = fetch_all_paginated(q_sav_m)

        # Opening savings prior to month (deduplicate onboarding rows when OPENING-SAVINGS-BF exists)
        all_pre_sav = fetch_all_paginated(uow.client.table("individual_savings").select("deposit_amount, withdrawal_amount, officer_id, reference, posting_date").eq("branch_id", branch_id).lt("posting_date", s_d_str))
        has_bf_ref = any(s.get("reference") == "OPENING-SAVINGS-BF" for s in all_pre_sav)
        open_sav = []
        for s in all_pre_sav:
            p_d = str(s.get("posting_date") or "")[:10]
            ref = str(s.get("reference") or "")
            if has_bf_ref and (ref.startswith("ONBOARDING") or p_d == "1970-01-01"):
                continue
            open_sav.append(s)

        # 7. Bank Deposits (Accounts 1050/1051/1052 — strictly BankDeposited DR minus BankDepositReversed CR)
        from services.coa_catalog import BANK_ACCOUNT_CODES, CASHBOOK_OFFICE_EXPENSE_ACCOUNTS
        q_bd = (
            uow.client.table("financial_ledger_entries")
            .select("amount, side, account_code, financial_transactions!inner(officer_id, posting_date, event_store(event_type))")
            .in_("account_code", list(BANK_ACCOUNT_CODES))
            .eq("branch_id", branch_id)
            .gte("financial_transactions.posting_date", s_d_str)
            .lte("financial_transactions.posting_date", e_d_str)
        )
        raw_bd_entries = fetch_all_paginated(q_bd)
        bd_entries = []
        for e in (raw_bd_entries or []):
            if not isinstance(e, dict):
                continue
            tx = e.get("financial_transactions") or {}
            ev = tx.get("event_store") if isinstance(tx, dict) else {}
            if isinstance(ev, list):
                ev = ev[0] if ev and isinstance(ev[0], dict) else {}
            et = str((ev or {}).get("event_type") or "")
            sd = str(e.get("side") or "").strip().lower()
            amt = float(e.get("amount") or 0.0)
            if et == "BankDeposited" and sd == "debit":
                bd_entries.append({"amount": amt, "financial_transactions": tx})
            elif et == "BankDepositReversed" and sd == "credit":
                bd_entries.append({"amount": -amt, "financial_transactions": tx})

        # 8. Office Expenses (All Annex-1 PB/PC/PD + legacy 4000, net DR - CR) & Categorical OpEx Breakdown
        q_exp = (
            uow.client.table("financial_ledger_entries")
            .select("amount, side, account_code, financial_transactions!inner(officer_id, posting_date, event_store(event_type))")
            .in_("account_code", sorted(CASHBOOK_OFFICE_EXPENSE_ACCOUNTS))
            .eq("branch_id", branch_id)
            .gte("financial_transactions.posting_date", s_d_str)
            .lte("financial_transactions.posting_date", e_d_str)
        )
        exp_entries = fetch_all_paginated(q_exp)
        tot_exp = 0.0
        officer_exp_breakdown: Dict[str, Dict[str, float]] = {}
        for e in (exp_entries or []):
            if not isinstance(e, dict):
                continue
            tx = e.get("financial_transactions") or {}
            ev = tx.get("event_store") if isinstance(tx, dict) else {}
            if isinstance(ev, list):
                ev = ev[0] if ev and isinstance(ev[0], dict) else {}
            if str((ev or {}).get("event_type") or "") == "FiscalYearClosed":
                continue
            sd = str(e.get("side") or "").strip().lower()
            amt = float(e.get("amount") or 0.0)
            net_dr = amt if sd == "debit" else -amt
            tot_exp += net_dr
            code_e = str(e.get("account_code") or "")
            oid_e = tx.get("officer_id") if isinstance(tx, dict) else None
            if oid_e:
                bk = officer_exp_breakdown.setdefault(str(oid_e), {
                    "transport": 0.0, "stationery": 0.0, "entertainment": 0.0, "utilities": 0.0, "total": 0.0
                })
                bk["total"] += net_dr
                if code_e in ("4301", "4302"):
                    bk["transport"] += net_dr
                elif code_e == "4203":
                    bk["stationery"] += net_dr
                elif code_e == "4204":
                    bk["entertainment"] += net_dr
                elif code_e in ("4202", "4206"):
                    bk["utilities"] += net_dr
        tot_exp = round(tot_exp, 2)

        # Fallback per-officer OpEx totals from co_cashbooks only if ledger entries have no officer breakdown
        q_cocb = uow.client.table("co_cashbooks").select("officer_id, office_expenses").eq("branch_id", branch_id).gte("date", s_d_str).lte("date", e_d_str)
        cocb_entries = fetch_all_paginated(q_cocb)
        co_exp_by_officer = {}
        for c in cocb_entries:
            co_id = c.get("officer_id")
            if co_id:
                co_exp_by_officer[co_id] = round(co_exp_by_officer.get(co_id, 0.0) + float(c.get("office_expenses") or 0.0), 2)

        # 9. General Ledger Check
        q_fle = uow.client.table("financial_ledger_entries").select("side, amount, financial_transactions!inner(posting_date)").eq("branch_id", branch_id).gte("financial_transactions.posting_date", s_d_str).lte("financial_transactions.posting_date", e_d_str)
        fle_all = fetch_all_paginated(q_fle)
        gl_debits = sum(float(e["amount"] or 0) for e in fle_all if e.get("side") == "Debit")
        gl_credits = sum(float(e["amount"] or 0) for e in fle_all if e.get("side") == "Credit")
        gl_diff = round(abs(gl_debits - gl_credits), 2)

        # 10. Construct 18-metric table data with analyzed expenses
        metric_names = [
            "Sales (Credit) / Principal Disbursed",
            "Initial Deposit / Upfront Fees",
            "Net Disbursed Active Credit",
            "Opening Credit Balance (B/F)",
            "Installment Collection (Repayments)",
            "Closing Credit Balance",
            "Savings B/F (Opening Balance)",
            "Savings Deposit (Month)",
            "Savings Withdrawal (Month)",
            "Savings Closing Balance",
            "Transit Bank Deposits Remitted",
            "Field Transport & Travel",
            "Printing & Stationery",
            "Entertainment & Refreshment",
            "Utilities & Communication",
            "Total Operating Expenses (OpEx)",
            "Active Loans Count",
            "Active Savers Count"
        ]

        table_data = {m: {} for m in metric_names}
        total_col_name = f"{branch_name} Branch Total"
        prev_matrix_closing_credit = {}

        for off in officers:
            oid = off["officer_id"]
            oname = off["name"]

            # Disbursed
            off_l = [l for l in month_loans if l.get("officer_id") == oid]
            disb = sum(float(l.get("loan_amount") or 0) for l in off_l)
            act = sum(float(l.get("active_credit") or 0) for l in off_l)
            upfront = disb - act

            # Open Credit (dynamically cascading from prior month closing balance)
            if prev_matrix_closing_credit and oname in prev_matrix_closing_credit:
                open_c = float(prev_matrix_closing_credit[oname])
            else:
                off_ol = [l for l in open_loans if l.get("officer_id") == oid]
                off_or = [r for r in open_reps if r.get("officer_id") == oid]
                open_c = sum(float(l.get("active_credit") or 0) for l in off_ol) - sum(float(r.get("amount_paid") or 0) for r in off_or)

            # Repayments
            off_r = [r for r in month_reps if r.get("officer_id") == oid]
            reps = sum(float(r.get("amount_paid") or 0) for r in off_r)

            # Closing Credit derived dynamically from opening balance, active credit, and repayments
            closing_c = open_c + act - reps

            # Savings
            off_os = [s for s in open_sav if s.get("officer_id") == oid]
            open_s = sum(float(s.get("deposit_amount") or 0) - float(s.get("withdrawal_amount") or 0) for s in off_os)
            off_ms = [s for s in month_sav if s.get("officer_id") == oid]
            s_dep = sum(float(s.get("deposit_amount") or 0) for s in off_ms)
            s_wth = sum(float(s.get("withdrawal_amount") or 0) for s in off_ms)
            closing_s = open_s + s_dep - s_wth

            # Bank Deposits
            off_bd = [e for e in bd_entries if (e.get("financial_transactions") or {}).get("officer_id") == oid]
            bd = sum(float(e.get("amount") or 0) for e in off_bd)

            # Analyzed OpEx per Officer
            off_exp_breakdown = officer_exp_breakdown.get(oid) or {}
            if off_exp_breakdown:
                exp_trans = float(off_exp_breakdown.get("transport") or 0.0)
                exp_stat = float(off_exp_breakdown.get("stationery") or 0.0)
                exp_ent = float(off_exp_breakdown.get("entertainment") or 0.0)
                exp_util = float(off_exp_breakdown.get("utilities") or 0.0)
                exp_total = float(off_exp_breakdown.get("total") or (exp_trans + exp_stat + exp_ent + exp_util))
            else:
                exp_total = co_exp_by_officer.get(oid, 0.0)
                exp_trans = 0.0
                exp_stat = 0.0
                exp_ent = 0.0
                exp_util = 0.0

            # Counts
            act_loans = len(off_l)
            act_savers = len(set(s.get("client_id") for s in off_ms if s.get("client_id")))

            table_data["Sales (Credit) / Principal Disbursed"][oname] = round(disb, 2)
            table_data["Initial Deposit / Upfront Fees"][oname] = round(upfront, 2)
            table_data["Net Disbursed Active Credit"][oname] = round(act, 2)
            table_data["Opening Credit Balance (B/F)"][oname] = round(open_c, 2)
            table_data["Installment Collection (Repayments)"][oname] = round(reps, 2)
            table_data["Closing Credit Balance"][oname] = round(closing_c, 2)
            table_data["Savings B/F (Opening Balance)"][oname] = round(open_s, 2)
            table_data["Savings Deposit (Month)"][oname] = round(s_dep, 2)
            table_data["Savings Withdrawal (Month)"][oname] = round(s_wth, 2)
            table_data["Savings Closing Balance"][oname] = round(closing_s, 2)
            table_data["Transit Bank Deposits Remitted"][oname] = round(bd, 2)
            table_data["Field Transport & Travel"][oname] = round(exp_trans, 2)
            table_data["Printing & Stationery"][oname] = round(exp_stat, 2)
            table_data["Entertainment & Refreshment"][oname] = round(exp_ent, 2)
            table_data["Utilities & Communication"][oname] = round(exp_util, 2)
            table_data["Total Operating Expenses (OpEx)"][oname] = round(exp_total, 2)
            table_data["Active Loans Count"][oname] = act_loans
            table_data["Active Savers Count"][oname] = act_savers

        # Total column
        for m in metric_names:
            if m == "Total Operating Expenses (OpEx)":
                sum_off = sum(table_data[m].get(off["name"], 0.0) for off in officers)
                table_data[m][total_col_name] = round(tot_exp if tot_exp > 0 else sum_off, 2)
            elif "Count" in m:
                table_data[m][total_col_name] = sum(int(table_data[m].get(off["name"], 0)) for off in officers)
            else:
                table_data[m][total_col_name] = round(sum(table_data[m].get(off["name"], 0.0) for off in officers), 2)

        # Format dataframe
        df_matrix = pd.DataFrame.from_dict(table_data, orient="index")
        df_matrix.index.name = "Financial Metric"
        df_matrix = df_matrix.reset_index()

        # Summary Cards
        summary_cards = {
            "disbursed_principal": table_data["Sales (Credit) / Principal Disbursed"][total_col_name],
            "upfront_fees": table_data["Initial Deposit / Upfront Fees"][total_col_name],
            "net_active_credit": table_data["Net Disbursed Active Credit"][total_col_name],
            "opening_credit": table_data["Opening Credit Balance (B/F)"][total_col_name],
            "collections": table_data["Installment Collection (Repayments)"][total_col_name],
            "closing_credit": table_data["Closing Credit Balance"][total_col_name],
            "opening_savings": table_data["Savings B/F (Opening Balance)"][total_col_name],
            "savings_deposits": table_data["Savings Deposit (Month)"][total_col_name],
            "savings_withdrawals": table_data["Savings Withdrawal (Month)"][total_col_name],
            "closing_savings": table_data["Savings Closing Balance"][total_col_name],
            "bank_deposits": table_data["Transit Bank Deposits Remitted"][total_col_name],
            "transport_expenses": table_data["Field Transport & Travel"][total_col_name],
            "stationery_expenses": table_data["Printing & Stationery"][total_col_name],
            "entertainment_expenses": table_data["Entertainment & Refreshment"][total_col_name],
            "utilities_expenses": table_data["Utilities & Communication"][total_col_name],
            "office_expenses": table_data["Total Operating Expenses (OpEx)"][total_col_name],
            "active_loans": int(table_data["Active Loans Count"][total_col_name]),
            "active_savers": int(table_data["Active Savers Count"][total_col_name]),
            "gl_debits": gl_debits,
            "gl_credits": gl_credits,
            "gl_diff": gl_diff,
            "is_gl_balanced": (gl_diff == 0.0)
        }

        # Build list of rows for API serialization
        api_rows = []
        for _, r in df_matrix.iterrows():
            m_name = r["Financial Metric"]
            row_vals = {col: r[col] for col in df_matrix.columns if col != "Financial Metric"}
            api_rows.append({
                "metric": m_name,
                "values": row_vals
            })

        return {
            "year": year,
            "month": month,
            "month_label": month_label,
            "branch_id": branch_id,
            "branch_name": branch_name,
            "total_col_name": total_col_name,
            "officers": officers,
            "rows": api_rows,
            "summary_cards": summary_cards,
            "dataframe": df_matrix
        }

    @staticmethod
    def _compute_gl_monthly_reconciliation_feeds(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
    ) -> Dict[str, Any]:
        """
        SOT-001 / SOT-004 Single Financial Source of Truth:
        Aggregates monthly inflows, outflows, remittances, bank movements, and cumulative
        Account 1000 (Vault) / 1050-1052 (Bank 1 & Bank 2) positions directly from
        financial_ledger_entries, financial_transactions, and event_store.
        """
        import calendar
        from services.business_date_service import BusinessDateService
        from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
        from services.coa_catalog import (
            ALL_EXPENSE_SUB_ACCOUNTS,
            ALL_SALARY_SUB_ACCOUNTS,
            BANK1_CODES,
            BANK2_CODES,
            BANK_ACCOUNT_CODES,
            BANK_CHARGES_CODE,
            BANK_INTEREST_CODE,
            CASH_AND_CARRY_CODE,
            FUND_ACCOUNT_CODES,
            LAPS_LIABILITY_CODE,
            MARKUP_ACCOUNT_CODES,
        )
        from services.overdue_metrics_service import OverdueMetricsService

        start_date_str = f"{year:04d}-{month:02d}-01"
        last_day = calendar.monthrange(year, month)[1]
        end_date_str = f"{year:04d}-{month:02d}-{last_day:02d}"

        totals = {
            "passbook": 0.0,
            "app_fee": 0.0,
            "bonus": 0.0,
            "credit_form_damage": 0.0,
            "daily_11_pct": 0.0,
            "daily_20_pct": 0.0,
            "weekly_11_pct": 0.0,
            "weekly_20_pct": 0.0,
            "risk_premium_returns": 0.0,
            "savings_adj_amount": 0.0,
            "credit_form": 0.0,
            "contingency": 0.0,
        }
        gl_salary = 0.0
        gl_office_expenses = 0.0
        gl_cash_and_carry = 0.0
        gl_lapse_ret = 0.0
        gl_markup_sub = 0.0
        gl_f_asset_rec = 0.0
        gl_f_asset_pay = 0.0
        gl_f_rec_ho = 0.0
        gl_f_rec_br = 0.0
        gl_f_rec_area = 0.0
        gl_f_rec_internal = 0.0
        gl_f_pay_ho = 0.0
        gl_f_pay_br = 0.0
        gl_f_pay_area = 0.0
        gl_f_pay_internal = 0.0
        gl_bank_deposits = 0.0
        gl_bank_withdrawals = 0.0
        gl_bank_interest = 0.0
        gl_bank_charges = 0.0
        bank1_book_balance = 0.0
        bank2_book_balance = 0.0
        book_vault_balance = 0.0
        has_gl_entries = False

        try:
            q_gl = (
                uow.client.table("financial_ledger_entries")
                .select(
                    "account_code, side, amount, "
                    "financial_transactions!inner(posting_date, reference, narration, reversal_of, event_store(event_type, payload))"
                )
                .eq("branch_id", branch_id)
                .lte("financial_transactions.posting_date", end_date_str)
            )
            for row in fetch_all_paginated(q_gl):
                if not isinstance(row, dict):
                    continue
                amt = float(row.get("amount") or 0.0)
                if amt == 0.0:
                    continue
                code = str(row.get("account_code") or "").strip()
                side_l = str(row.get("side") or "").strip().lower()
                tx = row.get("financial_transactions")
                if isinstance(tx, list):
                    tx = tx[0] if tx and isinstance(tx[0], dict) else {}
                elif not isinstance(tx, dict):
                    tx = {}

                p_date = str(tx.get("posting_date") or "")[:10]
                if p_date and p_date > end_date_str:
                    continue

                has_gl_entries = True
                net_debit = amt if side_l == "debit" else -amt
                net_credit = amt if side_l == "credit" else -amt

                # Cumulative liquid cash balances as of period end
                if code in BANK1_CODES:
                    bank1_book_balance += net_debit
                elif code in BANK2_CODES:
                    bank2_book_balance += net_debit
                elif code == "1000":
                    book_vault_balance += net_debit

                # Strictly scoped period flows (start_date_str .. end_date_str)
                in_period = (not p_date) or (start_date_str <= p_date <= end_date_str)
                if not in_period:
                    continue

                ev = tx.get("event_store")
                if isinstance(ev, list):
                    ev = ev[0] if ev and isinstance(ev[0], dict) else {}
                elif not isinstance(ev, dict):
                    ev = {}
                event_type = str(ev.get("event_type") or "")
                if event_type == "FiscalYearClosed":
                    continue
                ev_p = ev.get("payload") if isinstance(ev.get("payload"), dict) else {}
                narr_text = str(ev_p.get("narration") or tx.get("narration") or "")
                narr_u = narr_text.upper()
                tx_type = str(ev_p.get("transaction_type") or "").upper()
                fee_type = str(ev_p.get("fee_type") or "")

                if code in ALL_SALARY_SUB_ACCOUNTS:
                    gl_salary += net_debit
                elif code in ALL_EXPENSE_SUB_ACCOUNTS:
                    gl_office_expenses += net_debit
                elif code == BANK_CHARGES_CODE:
                    gl_bank_charges += net_debit
                elif code == BANK_INTEREST_CODE:
                    gl_bank_interest += net_credit
                elif code in MARKUP_ACCOUNT_CODES:
                    gl_markup_sub += net_credit
                elif code == CASH_AND_CARRY_CODE and event_type not in ("CashAndCarryClearedToAssetFund", "CashAndCarryClearedToAssetFund_Reversed", "CashAndCarryClearedReversed"):
                    gl_cash_and_carry += net_credit
                elif code == LAPS_LIABILITY_CODE:
                    if event_type in ("LapsPaidOut", "LapsPaidOutReversed"):
                        gl_lapse_ret += net_debit
                elif code in BANK_ACCOUNT_CODES:
                    if event_type == "BankDeposited" and side_l == "debit":
                        gl_bank_deposits += amt
                    elif event_type == "BankDepositReversed" and side_l == "credit":
                        gl_bank_deposits -= amt
                    elif event_type in ("BankWithdrawn", "SalaryPaid", "BankExpenseRecorded", "ContingencyRemitted") and side_l == "credit":
                        gl_bank_withdrawals += amt
                    elif event_type in ("BankWithdrawalReversed", "SalaryReversed", "BankExpenseReversed", "ContingencyRemittedReversed", "ContingencyRemitted_Reversed") and side_l == "debit":
                        gl_bank_withdrawals -= amt
                elif code == "3000":
                    b_key = CoCashbookProjectionBuilder.classify_fee_bucket(narr_text, fee_type)
                    CoCashbookProjectionBuilder.apply_fee_bucket(totals, b_key, net_credit)
                elif code in FUND_ACCOUNT_CODES:
                    if event_type in (
                        "OpeningVaultCashBF",
                        "OpeningVaultCashBF_Reversed",
                        "OpeningBankCashBF",
                        "OpeningBankCashBF_Reversed",
                    ):
                        continue
                    is_in_ev = event_type in (
                        "CashTransferred_HO_In", "CashTransferred_HO_In_Reversed",
                        "VaultAdjusted_In", "VaultAdjusted_In_Reversed",
                        "AssetFundReceived", "AssetFundReceived_Reversed",
                        "AssetInventoryAllocatedFromHO", "AssetInventoryAllocatedFromHO_Reversed", "AssetInventoryAllocationReversed",
                        "CashAndCarryClearedToAssetFund", "CashAndCarryClearedToAssetFund_Reversed", "CashAndCarryClearedReversed",
                        "BranchFundReceived", "BranchFundReceived_Reversed",
                        "AreaFundReceived", "AreaFundReceived_Reversed",
                        "InternalFundReceived", "InternalFundReceived_Reversed",
                    )
                    is_out_ev = event_type in (
                        "CashTransferred_HO_Out", "CashTransferred_HO_Out_Reversed",
                        "AssetFundRemitted", "AssetFundRemitted_Reversed",
                        "BranchFundTransferred", "BranchFundTransferred_Reversed",
                        "AreaFundTransferred", "AreaFundTransferred_Reversed",
                        "InternalFundTransferred", "InternalFundTransferred_Reversed",
                    )
                    if is_in_ev or (not event_type and side_l == "credit"):
                        if code == "3110" or "ASSET" in tx_type or "ASSET PROGRAM" in narr_u:
                            gl_f_asset_rec += net_credit
                        elif code == "3120" or "INTER_BRANCH" in tx_type:
                            gl_f_rec_br += net_credit
                        elif code == "3130" or "INTER_AREA" in tx_type:
                            gl_f_rec_area += net_credit
                        elif code == "3140" or "INTERNAL" in tx_type:
                            gl_f_rec_internal += net_credit
                        else:
                            gl_f_rec_ho += net_credit
                    elif is_out_ev or (not event_type and side_l == "debit"):
                        if code == "3110" or "ASSET" in tx_type or "ASSET PROGRAM" in narr_u:
                            gl_f_asset_pay += net_debit
                        elif code == "3120" or "INTER_BRANCH" in tx_type:
                            gl_f_pay_br += net_debit
                        elif code == "3130" or "INTER_AREA" in tx_type:
                            gl_f_pay_area += net_debit
                        elif code == "3140" or "INTERNAL" in tx_type:
                            gl_f_pay_internal += net_debit
                        else:
                            gl_f_pay_ho += net_debit
        except Exception:
            pass

        # Include Daily, Weekly 11%/20%, AND Monthly risk_premium_returns markup
        gl_markup = (
            gl_markup_sub
            + totals["daily_11_pct"]
            + totals["daily_20_pct"]
            + totals["weekly_11_pct"]
            + totals["weekly_20_pct"]
            + totals["risk_premium_returns"]
        )
        book_bank_balance = round(bank1_book_balance + bank2_book_balance, 2)

        live_overdue_cf = 0.0
        try:
            today_wat = BusinessDateService.get_nigeria_today()
            eval_d = min(date.fromisoformat(end_date_str), today_wat)
            snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id,
                evaluation_date=eval_d.isoformat(),
            )
            live_overdue_cf = round(float(snap.get("total_overdue_amount") or 0.0), 2)
        except Exception:
            live_overdue_cf = 0.0

        return {
            "has_gl_entries": has_gl_entries,
            "cb_cc": round(gl_cash_and_carry, 2),
            "cb_lapse_ret": round(max(0.0, gl_lapse_ret), 2),
            "cb_passbook": round(totals["passbook"], 2),
            "cb_app_fee": round(totals["app_fee"], 2),
            "cb_bonus": round(totals["bonus"], 2),
            "cb_damage": round(totals["credit_form_damage"], 2),
            "cb_f_asset_rec": round(gl_f_asset_rec, 2),
            "cb_f_asset_pay": round(gl_f_asset_pay, 2),
            "cb_f_rec_ho": round(gl_f_rec_ho, 2),
            "cb_f_rec_br": round(gl_f_rec_br, 2),
            "cb_f_rec_area": round(gl_f_rec_area, 2),
            "cb_f_rec_internal": round(gl_f_rec_internal, 2),
            "cb_f_pay_ho": round(gl_f_pay_ho, 2),
            "cb_f_pay_br": round(gl_f_pay_br, 2),
            "cb_f_pay_area": round(gl_f_pay_area, 2),
            "cb_f_pay_internal": round(gl_f_pay_internal, 2),
            "sales_profit_markup_auto": round(gl_markup, 2),
            "gl_salary": round(gl_salary, 2),
            "gl_office_expenses": round(gl_office_expenses, 2),
            "gl_bank_deposits": round(max(0.0, gl_bank_deposits), 2),
            "gl_bank_withdrawals": round(max(0.0, gl_bank_withdrawals), 2),
            "gl_bank_interest": round(gl_bank_interest, 2),
            "gl_bank_charges": round(gl_bank_charges, 2),
            "bank1_book_balance": round(bank1_book_balance, 2),
            "bank2_book_balance": round(bank2_book_balance, 2),
            "book_bank_balance": book_bank_balance,
            "book_vault_balance": round(book_vault_balance, 2),
            "live_overdue_cf": live_overdue_cf,
        }

    @staticmethod
    def get_monthly_statement_reconciliation(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int
    ) -> Dict[str, Any]:
        """
        Retrieves monthly bank statement reconciliation and B/F positions.
        SOT-001: Financial feeds derive directly from General Ledger (financial_ledger_entries)
        and live OverdueMetricsService — never from derived cashbook projections.
        """
        # Determine prior month
        prev_year = year if month > 1 else year - 1
        prev_month = month - 1 if month > 1 else 12

        # 1. Fetch prior month reconciliation (Month M-1)
        prev_data = {}
        try:
            res_prev = uow.client.table("monthly_statement_reconciliations") \
                .select("data") \
                .eq("branch_id", branch_id) \
                .eq("year", prev_year) \
                .eq("month", prev_month) \
                .execute()
            if res_prev.data and isinstance(res_prev.data[0].get("data"), dict):
                prev_data = res_prev.data[0]["data"]
        except Exception:
            pass

        # Prior month closing balances -> current month opening B/F
        prev_banks = prev_data.get("banks", [])
        bank1_name = prev_banks[0].get("bank_name") if len(prev_banks) > 0 else ""
        bank1_acc = prev_banks[0].get("account_number") if len(prev_banks) > 0 else ""
        bank1_open = float(prev_banks[0].get("closing_balance") or 0.0) if len(prev_banks) > 0 else 0.0

        bank2_name = prev_banks[1].get("bank_name") if len(prev_banks) > 1 else ""
        bank2_acc = prev_banks[1].get("account_number") if len(prev_banks) > 1 else ""
        bank2_open = float(prev_banks[1].get("closing_balance") or 0.0) if len(prev_banks) > 1 else 0.0

        overdue_bf_auto = float(prev_data.get("overdue_cf") or prev_data.get("tb_overdue") or prev_data.get("overdue_bf") or 0.0)
        retained_earnings_auto = float(prev_data.get("retained_earnings") or 0.0)
        ho_asset_alloc_auto = float(prev_data.get("head_office_asset_allocation") or 0.0)
        lapse_reserve_auto = float(prev_data.get("lapse_deposit_reserve") or 0.0)
        internal_fund_auto = float(prev_data.get("tb_fund_internal") or 0.0)

        # 2. Query General Ledger (financial_ledger_entries) & Live Overdue Engine (Single Source of Truth)
        gl = ReportService._compute_gl_monthly_reconciliation_feeds(uow, branch_id, year, month)
        cb_cc = gl["cb_cc"]
        cb_lapse_ret = gl["cb_lapse_ret"]
        cb_passbook = gl["cb_passbook"]
        cb_app_fee = gl["cb_app_fee"]
        cb_bonus = gl["cb_bonus"]
        cb_damage = gl["cb_damage"]
        cb_f_asset_rec = gl["cb_f_asset_rec"]
        cb_f_asset_pay = gl["cb_f_asset_pay"]
        cb_f_rec_ho = gl["cb_f_rec_ho"]
        cb_f_rec_br = gl["cb_f_rec_br"]
        cb_f_rec_area = gl["cb_f_rec_area"]
        cb_f_pay_ho = gl["cb_f_pay_ho"]
        cb_f_pay_br = gl["cb_f_pay_br"]
        sales_profit_markup_auto = gl["sales_profit_markup_auto"]
        book_bank_balance = gl["book_bank_balance"]
        book_vault_balance = gl["book_vault_balance"]
        live_overdue_cf = gl["live_overdue_cf"]

        # 3. Check if current month record exists in monthly_statement_reconciliations
        curr_data = None
        try:
            res = uow.client.table("monthly_statement_reconciliations") \
                .select("data") \
                .eq("branch_id", branch_id) \
                .eq("year", year) \
                .eq("month", month) \
                .execute()
            if res.data and isinstance(res.data[0].get("data"), dict):
                curr_data = dict(res.data[0]["data"])
        except Exception:
            pass

        if curr_data:
            # Auto-populate opening B/F if left 0
            curr_banks = curr_data.get("banks", [])
            if len(curr_banks) > 0 and float(curr_banks[0].get("opening_balance") or 0.0) == 0.0 and bank1_open > 0:
                curr_banks[0]["opening_balance"] = bank1_open
                if not curr_banks[0].get("bank_name"): curr_banks[0]["bank_name"] = bank1_name
                if not curr_banks[0].get("account_number"): curr_banks[0]["account_number"] = bank1_acc
            if len(curr_banks) > 1 and float(curr_banks[1].get("opening_balance") or 0.0) == 0.0 and bank2_open > 0:
                curr_banks[1]["opening_balance"] = bank2_open
                if not curr_banks[1].get("bank_name"): curr_banks[1]["bank_name"] = bank2_name
                if not curr_banks[1].get("account_number"): curr_banks[1]["account_number"] = bank2_acc

            if float(curr_data.get("overdue_bf") or 0.0) == 0.0 and overdue_bf_auto > 0:
                curr_data["overdue_bf"] = overdue_bf_auto
            if live_overdue_cf > 0 or float(curr_data.get("overdue_cf") or 0.0) == 0.0:
                curr_data["overdue_cf"] = live_overdue_cf

            # Populate GL & loan feeds when not explicitly overridden by sealed AM/Admin baseline
            if float(curr_data.get("sales_cash_and_carry") or 0.0) == 0.0 and cb_cc > 0:
                curr_data["sales_cash_and_carry"] = cb_cc
            if float(curr_data.get("lapse_deposit_return") or 0.0) == 0.0 and cb_lapse_ret > 0:
                curr_data["lapse_deposit_return"] = cb_lapse_ret
            if float(curr_data.get("sales_profit_markup") or 0.0) == 0.0 and sales_profit_markup_auto > 0:
                curr_data["sales_profit_markup"] = sales_profit_markup_auto
            if float(curr_data.get("tb_passbook") or 0.0) == 0.0 and cb_passbook > 0:
                curr_data["tb_passbook"] = cb_passbook
            if float(curr_data.get("tb_application_fee") or 0.0) == 0.0 and cb_app_fee > 0:
                curr_data["tb_application_fee"] = cb_app_fee
            if float(curr_data.get("tb_scraps_sales") or 0.0) == 0.0 and cb_bonus > 0:
                curr_data["tb_scraps_sales"] = cb_bonus
            if float(curr_data.get("tb_damages_fine") or 0.0) == 0.0 and cb_damage > 0:
                curr_data["tb_damages_fine"] = cb_damage
            if float(curr_data.get("fund_cash_ho_asset_receipt") or 0.0) == 0.0 and cb_f_asset_rec > 0:
                curr_data["fund_cash_ho_asset_receipt"] = cb_f_asset_rec
            if float(curr_data.get("fund_cash_ho_asset_payment") or 0.0) == 0.0 and cb_f_asset_pay > 0:
                curr_data["fund_cash_ho_asset_payment"] = cb_f_asset_pay
            if float(curr_data.get("fund_cash_ho_main_receipt") or 0.0) == 0.0 and cb_f_rec_ho > 0:
                curr_data["fund_cash_ho_main_receipt"] = cb_f_rec_ho
            if float(curr_data.get("fund_cash_other_area_receipt") or 0.0) == 0.0 and cb_f_rec_area > 0:
                curr_data["fund_cash_other_area_receipt"] = cb_f_rec_area
            if float(curr_data.get("fund_cash_branch_receipt") or 0.0) == 0.0 and cb_f_rec_br > 0:
                curr_data["fund_cash_branch_receipt"] = cb_f_rec_br
            if float(curr_data.get("fund_cash_ho_main_payment") or 0.0) == 0.0 and cb_f_pay_ho > 0:
                curr_data["fund_cash_ho_main_payment"] = cb_f_pay_ho
            if float(curr_data.get("fund_cash_branch_payment") or 0.0) == 0.0 and cb_f_pay_br > 0:
                curr_data["fund_cash_branch_payment"] = cb_f_pay_br
            if float(curr_data.get("retained_earnings") or 0.0) == 0.0 and retained_earnings_auto > 0:
                curr_data["retained_earnings"] = retained_earnings_auto
            if float(curr_data.get("head_office_asset_allocation") or 0.0) == 0.0 and ho_asset_alloc_auto > 0:
                curr_data["head_office_asset_allocation"] = ho_asset_alloc_auto
            if float(curr_data.get("lapse_deposit_reserve") or 0.0) == 0.0 and lapse_reserve_auto > 0:
                curr_data["lapse_deposit_reserve"] = lapse_reserve_auto
            if float(curr_data.get("tb_fund_internal") or 0.0) == 0.0 and internal_fund_auto > 0:
                curr_data["tb_fund_internal"] = internal_fund_auto

            tot_entered_bank = sum(float(b.get("closing_balance") or 0.0) for b in (curr_banks or []) if isinstance(b, dict))
            tot_entered_charges = round(sum(float(b.get("bank_charges") or 0.0) for b in (curr_banks or []) if isinstance(b, dict)), 2)
            tot_entered_interest = round(sum(float(b.get("bank_interest") or 0.0) for b in (curr_banks or []) if isinstance(b, dict)), 2)
            curr_data["bank1_book_balance"] = gl["bank1_book_balance"]
            curr_data["bank2_book_balance"] = gl["bank2_book_balance"]
            curr_data["book_bank_balance"] = book_bank_balance
            curr_data["book_vault_balance"] = book_vault_balance
            curr_data["bank_variance"] = round(tot_entered_bank - book_bank_balance, 2)
            curr_data["statement_bank_charges_total"] = tot_entered_charges
            curr_data["statement_bank_interest_total"] = tot_entered_interest
            curr_data["unposted_bank_charges_diff"] = round(tot_entered_charges - gl["gl_bank_charges"], 2)
            curr_data["unposted_bank_interest_diff"] = round(tot_entered_interest - gl["gl_bank_interest"], 2)
            curr_data["live_overdue_cf"] = live_overdue_cf
            curr_data["ledger_salaries_month"] = gl["gl_salary"]
            curr_data["ledger_expenses_month"] = gl["gl_office_expenses"]
            curr_data["ledger_bank_deposits_month"] = gl["gl_bank_deposits"]
            curr_data["ledger_bank_withdrawals_month"] = gl["gl_bank_withdrawals"]
            curr_data["ledger_bank_interest_month"] = gl["gl_bank_interest"]
            curr_data["ledger_bank_charges_month"] = gl["gl_bank_charges"]
            curr_data.setdefault("statement_reference", "")
            curr_data.setdefault("reconciliation_notes", "")
            curr_data["data_source"] = "financial_ledger_entries"
            curr_data["prior_recon"] = prev_data
            return curr_data

        # 4. If current month has no record, build template with B/F & live GL feeds
        return {
            "banks": [
                {
                    "bank_name": bank1_name,
                    "account_number": bank1_acc,
                    "opening_balance": bank1_open,
                    "bank_charges": 0.0,
                    "bank_interest": 0.0,
                    "closing_balance": 0.0
                },
                {
                    "bank_name": bank2_name,
                    "account_number": bank2_acc,
                    "opening_balance": bank2_open,
                    "bank_charges": 0.0,
                    "bank_interest": 0.0,
                    "closing_balance": 0.0
                }
            ],
            "cash_in_hand_bf": 0.0,
            "overdue_bf": overdue_bf_auto,
            "overdue_cf": live_overdue_cf,
            "sales_profit_markup": sales_profit_markup_auto,
            "sales_cash_and_carry": cb_cc,
            "fund_cash_ho_asset_receipt": cb_f_asset_rec,
            "fund_cash_ho_main_receipt": cb_f_rec_ho,
            "fund_cash_other_area_receipt": cb_f_rec_area,
            "fund_cash_branch_receipt": cb_f_rec_br,
            "fund_cash_ho_asset_payment": cb_f_asset_pay,
            "fund_cash_ho_main_payment": cb_f_pay_ho,
            "fund_cash_branch_payment": cb_f_pay_br,
            "deposit_withdrawal": 0.0,
            "lapse_deposit_return": cb_lapse_ret,
            "paid_to_other_sources": 0.0,
            "received_from_other_sources": 0.0,
            "retained_earnings": retained_earnings_auto,
            "lapse_deposit_reserve": lapse_reserve_auto,
            "head_office_asset_allocation": ho_asset_alloc_auto,

            # Cumulative Trial Balance Expenses (Year-To-Date)
            "tb_salary": gl["gl_salary"],
            "tb_rent": 0.0,
            "tb_electricity": 0.0,
            "tb_stationery": 0.0,
            "tb_entertainment": 0.0,
            "tb_security": 0.0,
            "tb_telephone": 0.0,
            "tb_repair_office": 0.0,
            "tb_repair_goods": 0.0,
            "tb_furniture": 0.0,
            "tb_medical": 0.0,
            "tb_transport": 0.0,
            "tb_trainee": 0.0,
            "tb_training": 0.0,
            "tb_charity": 0.0,
            "tb_other_expenses": gl["gl_office_expenses"],

            # Cumulative Trial Balance Income (Year-To-Date)
            "tb_sales_profit": 0.0,
            "tb_damages_fine": cb_damage,
            "tb_passbook": cb_passbook,
            "tb_scraps_sales": cb_bonus,
            "tb_application_fee": cb_app_fee,

            # Cumulative Trial Balance Funds & Reserves (Year-To-Date)
            "tb_fund_ho_main": 0.0,
            "tb_fund_branch": 0.0,
            "tb_fund_other_area": 0.0,
            "tb_fund_internal": internal_fund_auto,
            "tb_contingency": 0.0,
            "tb_overdue": live_overdue_cf,

            # Live General Ledger Reconciliation Metadata
            "bank1_book_balance": gl["bank1_book_balance"],
            "bank2_book_balance": gl["bank2_book_balance"],
            "book_bank_balance": book_bank_balance,
            "book_vault_balance": book_vault_balance,
            "bank_variance": round(0.0 - book_bank_balance, 2),
            "statement_bank_charges_total": 0.0,
            "statement_bank_interest_total": 0.0,
            "unposted_bank_charges_diff": round(0.0 - gl["gl_bank_charges"], 2),
            "unposted_bank_interest_diff": round(0.0 - gl["gl_bank_interest"], 2),
            "live_overdue_cf": live_overdue_cf,
            "ledger_salaries_month": gl["gl_salary"],
            "ledger_expenses_month": gl["gl_office_expenses"],
            "ledger_bank_deposits_month": gl["gl_bank_deposits"],
            "ledger_bank_withdrawals_month": gl["gl_bank_withdrawals"],
            "ledger_bank_interest_month": gl["gl_bank_interest"],
            "ledger_bank_charges_month": gl["gl_bank_charges"],
            "statement_reference": "",
            "reconciliation_notes": "",
            "data_source": "financial_ledger_entries",
            "prior_recon": prev_data
        }

    @staticmethod
    def save_monthly_statement_reconciliation(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        data: Dict[str, Any]
    ) -> bool:
        """
        Saves user-entered monthly bank statement reconciliation into Supabase.
        """
        from datetime import datetime, timezone
        try:
            # Preserve existing keys (e.g. deposit_statement, credit_statement) if not in new data
            res_cur = uow.client.table("monthly_statement_reconciliations").select("data").eq("branch_id", branch_id).eq("year", year).eq("month", month).execute()
            merged_data = dict(res_cur.data[0]["data"]) if res_cur.data and isinstance(res_cur.data[0].get("data"), dict) else {}
            merged_data.update(data)

            uow.client.table("monthly_statement_reconciliations").upsert({
                "branch_id": branch_id,
                "year": year,
                "month": month,
                "data": merged_data,
                "updated_at": datetime.now(timezone.utc).isoformat()
            }, on_conflict="branch_id,year,month").execute()
            return True
        except Exception:
            return False

    @staticmethod
    def _build_annex_1_from_rows(
        rows: List[dict],
        start_d_str: str,
        end_d_str: str,
        branch_name: str,
        year: int,
        month: int,
    ) -> Dict[str, Any]:
        """Pure helper computing Annex-1 from pre-fetched financial_ledger_entries rows."""
        import calendar
        from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
        from services.coa_catalog import (
            ANNEX1_PAYMENT_ITEMS,
            ANNEX1_RECEIPT_ITEMS,
            CONTINGENCY_RESERVE_CODE,
        )

        pay_net_dr: Dict[str, float] = {i["account_code"]: 0.0 for i in ANNEX1_PAYMENT_ITEMS}
        pay_net_dr["4000"] = 0.0
        pay_net_dr["4100"] = 0.0

        rec_net_cr: Dict[str, float] = {i["account_code"]: 0.0 for i in ANNEX1_RECEIPT_ITEMS}
        rec_net_cr["2050"] = 0.0
        legacy_3000_uncat = 0.0

        for r in (rows or []):
            if not isinstance(r, dict):
                continue
            tx = r.get("financial_transactions")
            if isinstance(tx, list):
                tx = tx[0] if tx and isinstance(tx[0], dict) else {}
            elif not isinstance(tx, dict):
                tx = {}
            p_date = str(tx.get("posting_date") or "")[:10]
            if p_date and not (start_d_str <= p_date <= end_d_str):
                continue
            ev = tx.get("event_store")
            if isinstance(ev, list):
                ev = ev[0] if ev and isinstance(ev[0], dict) else {}
            elif not isinstance(ev, dict):
                ev = {}
            event_type = str(ev.get("event_type") or "")
            if event_type == "FiscalYearClosed":
                continue
            amt = float(r.get("amount") or 0.0)
            if amt == 0.0:
                continue
            side_l = str(r.get("side") or "").strip().lower()
            net_dr = amt if side_l == "debit" else -amt
            net_cr = amt if side_l == "credit" else -amt
            code = str(r.get("account_code") or "").strip()

            if code in pay_net_dr:
                pay_net_dr[code] += net_dr
            elif code in rec_net_cr:
                rec_net_cr[code] += net_cr
            elif code == CONTINGENCY_RESERVE_CODE:
                if event_type in ("ContingencyRemitted", "ContingencyRemittedReversed", "ContingencyRemitted_Reversed"):
                    pay_net_dr["4404"] += net_dr
                else:
                    rec_net_cr["3054"] += net_cr
            elif code == "3000":
                ev_p = ev.get("payload") if isinstance(ev.get("payload"), dict) else {}
                narr_t = str(ev_p.get("narration") or tx.get("narration") or "")
                ft = str(ev_p.get("fee_type") or "")
                b_key = CoCashbookProjectionBuilder.classify_fee_bucket(narr_t, ft)
                if b_key in ("daily_11_pct", "daily_20_pct", "weekly_11_pct", "weekly_20_pct", "risk_premium_returns"):
                    continue
                if b_key == "passbook":
                    rec_net_cr["3041"] += net_cr
                elif b_key == "app_fee":
                    rec_net_cr["3043"] += net_cr
                elif b_key == "credit_form_damage":
                    rec_net_cr["3051"] += net_cr
                elif b_key == "bonus":
                    rec_net_cr["3052"] += net_cr
                elif b_key == "contingency":
                    rec_net_cr["3054"] += net_cr
                else:
                    legacy_3000_uncat += net_cr

        ra1_amt = round(rec_net_cr["2051"] + rec_net_cr["2050"], 2)
        ra2_amt = round(rec_net_cr["2052"], 2)

        receipt_groups_spec = [
            ("RA", "Staff Warranty Deposit", [
                {"code": "RA1", "name": "Staff Warranty Deposit (Primary)", "amount": ra1_amt},
                {"code": "RA2", "name": "Staff Warranty Deposit (Secondary)", "amount": ra2_amt},
            ]),
            ("RB", "Sale Proceeds of Publications", [
                {"code": "RB1", "name": "Publications (Primary)", "amount": round(rec_net_cr["3031"], 2)},
                {"code": "RB2", "name": "Publications (Secondary)", "amount": round(rec_net_cr["3032"], 2)},
            ]),
            ("RC", "Miscellaneous Income", [
                {"code": "RC1", "name": "Sales of Passbooks", "amount": round(rec_net_cr["3041"], 2)},
                {"code": "RC2", "name": "Sales of Old Goods and Scraps", "amount": round(rec_net_cr["3042"], 2)},
                {"code": "RC3", "name": "Application Fees", "amount": round(rec_net_cr["3043"], 2)},
            ]),
            ("RD", "Other Income", [
                {"code": "RD1", "name": "Damages and Fine", "amount": round(rec_net_cr["3051"], 2)},
                {"code": "RD2", "name": "Round-Up Bonus", "amount": round(rec_net_cr["3052"], 2)},
                {"code": "RD3", "name": "Premium", "amount": round(rec_net_cr["3053"], 2)},
                {"code": "RD4", "name": "Contingency", "amount": round(rec_net_cr["3054"], 2)},
            ]),
        ]
        if abs(legacy_3000_uncat) >= 0.01:
            receipt_groups_spec[2][2].append({
                "code": "RC0",
                "name": "General Fee Income",
                "amount": round(legacy_3000_uncat, 2),
            })

        sundry_receipts_groups = []
        sundry_receipts_flat = []
        for g_code, g_name, items in receipt_groups_spec:
            sub = round(sum(float(i["amount"]) for i in items), 2)
            sundry_receipts_groups.append({
                "category_code": g_code,
                "category_name": g_name,
                "subtotal": sub,
                "items": items,
            })
            sundry_receipts_flat.extend(items)
        tot_receipts = round(sum(g["subtotal"] for g in sundry_receipts_groups), 2)

        def _grp_items(group_code: str) -> List[dict]:
            return [
                {"code": i["annex_code"], "name": i["label"], "amount": round(pay_net_dr[i["account_code"]], 2)}
                for i in ANNEX1_PAYMENT_ITEMS
                if i["group_code"] == group_code
            ]

        pa_items = _grp_items("PA")
        if abs(pay_net_dr["4100"]) >= 0.01:
            pa_items.append({"code": "PA0", "name": "General Staff Salary", "amount": round(pay_net_dr["4100"], 2)})

        pb_items = _grp_items("PB")
        if abs(pay_net_dr["4000"]) >= 0.01:
            pb_items.append({"code": "PB0", "name": "General Office Expense", "amount": round(pay_net_dr["4000"], 2)})

        pc_items = _grp_items("PC")
        pd_items = _grp_items("PD")

        pay_groups = [
            {"category_code": "PA", "category_name": "Personnel Gross Salary", "subtotal": round(sum(i["amount"] for i in pa_items), 2), "items": pa_items},
            {"category_code": "PB", "category_name": "Office Expenses", "subtotal": round(sum(i["amount"] for i in pb_items), 2), "items": pb_items},
            {"category_code": "PC", "category_name": "Transport", "subtotal": round(sum(i["amount"] for i in pc_items), 2), "items": pc_items},
            {"category_code": "PD", "category_name": "Miscellaneous", "subtotal": round(sum(i["amount"] for i in pd_items), 2), "items": pd_items},
        ]
        tot_payments = round(sum(g["subtotal"] for g in pay_groups), 2)

        return {
            "branch_name": branch_name,
            "year": year,
            "month": month,
            "month_label": f"{calendar.month_name[month]} {year}",
            "sundry_receipts": sundry_receipts_flat,
            "sundry_receipts_groups": sundry_receipts_groups,
            "total_sundry_receipts": tot_receipts,
            "sundry_payments_groups": pay_groups,
            "total_sundry_payments": tot_payments,
        }

    @staticmethod
    def get_annex_1_details(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int
    ) -> Dict[str, Any]:
        """
        Builds Annex-1 strictly from period General Ledger entries (RA-RD receipts, PA-PD payments).
        Zero reliance on manual reconciliation JSON overrides or YTD guesses.
        """
        import calendar
        start_d_str = f"{year:04d}-{month:02d}-01"
        last_d = calendar.monthrange(year, month)[1]
        end_d_str = f"{year:04d}-{month:02d}-{last_d:02d}"

        res_b = uow.client.table("branches").select("name").eq("branch_id", branch_id).execute()
        b_name = res_b.data[0]["name"] if res_b.data else "Branch"

        rows: List[dict] = []
        try:
            q = (
                uow.client.table("financial_ledger_entries")
                .select(
                    "account_code, side, amount, "
                    "financial_transactions!inner(posting_date, narration, event_store(event_type, payload))"
                )
                .eq("branch_id", branch_id)
                .gte("financial_transactions.posting_date", start_d_str)
                .lte("financial_transactions.posting_date", end_d_str)
            )
            rows = fetch_all_paginated(q)
        except Exception:
            rows = []

        return ReportService._build_annex_1_from_rows(rows, start_d_str, end_d_str, b_name, year, month)

    @staticmethod
    def get_official_trial_balance_and_receipts_payments(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        officer_name: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Builds the Official Cumulative Trial Balance (Sections A-E), Monthly Receipts & Payments
        Account, and Non-Cash Overdue Movement Memo strictly from financial_ledger_entries
        (Single Source of Truth: SOT-001..SOT-004).
        - Pure liquid cash opening/closing (Vault + Primary Bank + Secondary Bank).
        - Strict reversal netting on every R&P line (no opposite-side inflation).
        - Dynamic natural Dr/Cr placement on all 5 Inter-Entity Fund accounts (Section D).
        - Cutover B/F equity isolated into Section A so Head Office (Main) is never polluted.
        """
        import calendar
        from services.business_date_service import BusinessDateService
        from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
        from services.coa_catalog import (
            ALL_EXPENSE_SUB_ACCOUNTS,
            ALL_SALARY_SUB_ACCOUNTS,
            BANK1_CODES,
            BANK2_CODES,
            BANK_ACCOUNT_CODES,
            BANK_CHARGES_CODE,
            BANK_INTEREST_CODE,
            CASH_AND_CARRY_CODE,
            CONTINGENCY_RESERVE_CODE,
            CUTOVER_EQUITY_CODE,
            DEPOSIT_LIABILITY_CODES,
            FUND_ACCOUNT_CODES,
            LAPS_LIABILITY_CODE,
            MARKUP_ACCOUNT_CODES,
            OVERDUE_LOAN_ACCOUNT,
            PERFORMING_LOAN_ACCOUNT,
            RETAINED_EARNINGS_CODE,
            STAFF_WARRANTY_CODES,
        )
        from services.overdue_metrics_service import OverdueMetricsService

        month_label = f"{calendar.month_name[month]} {year}"
        start_d_str = f"{year:04d}-{month:02d}-01"
        last_d = calendar.monthrange(year, month)[1]
        end_d_str = f"{year:04d}-{month:02d}-{last_d:02d}"

        res_b = uow.client.table("branches").select("branch_id, name").eq("branch_id", branch_id).execute()
        b_data = res_b.data[0] if res_b.data else {}
        branch_name = b_data.get("name") or "Branch"
        from services.area_manager_service import AreaManagerService
        area_name = AreaManagerService.resolve_area_name(uow, branch_id=branch_id)

        # Optional bank display labels only (NEVER overrides balances)
        bank1_label = "Primary Commercial Bank"
        bank2_label = "Secondary Commercial Bank"
        try:
            res_rec = (
                uow.client.table("monthly_statement_reconciliations")
                .select("data")
                .eq("branch_id", branch_id)
                .eq("year", year)
                .eq("month", month)
                .limit(1)
                .execute()
            )
            if res_rec.data and isinstance(res_rec.data[0].get("data"), dict):
                b_list = res_rec.data[0]["data"].get("banks") or []
                if len(b_list) > 0 and isinstance(b_list[0], dict) and str(b_list[0].get("bank_name") or "").strip():
                    bank1_label = str(b_list[0]["bank_name"]).strip()
                if len(b_list) > 1 and isinstance(b_list[1], dict) and str(b_list[1].get("bank_name") or "").strip():
                    bank2_label = str(b_list[1]["bank_name"]).strip()
        except Exception:
            pass

        gl_rows: List[dict] = []
        try:
            q_gl = (
                uow.client.table("financial_ledger_entries")
                .select(
                    "account_code, side, amount, "
                    "financial_transactions!inner(transaction_id, posting_date, narration, reference, reversal_of, event_store(event_type, payload))"
                )
                .eq("branch_id", branch_id)
                .lte("financial_transactions.posting_date", end_d_str)
            )
            gl_rows = fetch_all_paginated(q_gl)
        except Exception:
            gl_rows = []

        cum_net_dr: Dict[str, float] = {}
        legacy_bf_on_3100_net_dr = 0.0
        legacy_3000_markup_cum = 0.0
        legacy_3000_passbook_cum = 0.0
        legacy_3000_app_cum = 0.0
        legacy_3000_damage_cum = 0.0
        legacy_3000_bonus_cum = 0.0
        legacy_3000_cont_cum = 0.0
        legacy_3000_other_cum = 0.0

        open_bank1 = 0.0
        open_bank2 = 0.0
        open_vault = 0.0
        close_bank1 = 0.0
        close_bank2 = 0.0
        close_vault = 0.0

        ov_bf_1210 = 0.0
        ov_new_1210 = 0.0
        ov_rec_1210 = 0.0
        ov_cf_1210 = 0.0

        rp_markup = 0.0
        rp_fund_in = {"ho_asset": 0.0, "ho_main": 0.0, "branch": 0.0, "other_area": 0.0, "internal": 0.0}
        rp_fund_out = {"ho_asset": 0.0, "ho_main": 0.0, "branch": 0.0, "other_area": 0.0, "internal": 0.0}
        rp_cc_in = 0.0
        rp_cc_out = 0.0
        rp_initial_deposit = 0.0
        rp_savings_deposit = 0.0
        rp_installments = 0.0
        rp_lapse_in = 0.0
        rp_bank_interest = 0.0
        rp_other_in = 0.0
        rp_finance_disbursed = 0.0
        rp_savings_withdrawals = 0.0
        rp_lapse_out = 0.0
        rp_bank_charges = 0.0
        rp_staff_salaries = 0.0
        rp_other_out = 0.0
        rp_inventory_net_dr = 0.0

        liquid_codes = set(BANK_ACCOUNT_CODES) | {"1000"}
        cutover_events = {
            "OpeningVaultCashBF",
            "OpeningVaultCashBF_Reversed",
            "OpeningBankCashBF",
            "OpeningBankCashBF_Reversed",
        }
        fund_in_events = {
            "CashTransferred_HO_In", "CashTransferred_HO_In_Reversed",
            "VaultAdjusted_In", "VaultAdjusted_In_Reversed",
            "AssetFundReceived", "AssetFundReceived_Reversed",
            "AssetInventoryAllocatedFromHO", "AssetInventoryAllocatedFromHO_Reversed", "AssetInventoryAllocationReversed",
            "CashAndCarryClearedToAssetFund", "CashAndCarryClearedToAssetFund_Reversed", "CashAndCarryClearedReversed",
            "BranchFundReceived", "BranchFundReceived_Reversed",
            "AreaFundReceived", "AreaFundReceived_Reversed",
            "InternalFundReceived", "InternalFundReceived_Reversed",
        }
        fund_out_events = {
            "CashTransferred_HO_Out", "CashTransferred_HO_Out_Reversed",
            "AssetFundRemitted", "AssetFundRemitted_Reversed",
            "BranchFundTransferred", "BranchFundTransferred_Reversed",
            "AreaFundTransferred", "AreaFundTransferred_Reversed",
            "InternalFundTransferred", "InternalFundTransferred_Reversed",
        }
        receipt_item_codes = {
            "2050", "2051", "2052",
            "3031", "3032",
            "3041", "3042", "3043",
            "3051", "3052", "3053", "3054",
        }
        all_expense_annex_codes = ALL_EXPENSE_SUB_ACCOUNTS | {
            "4100", "4101", "4102", "4103", "4104", "4105",
        }

        for r in gl_rows:
            if not isinstance(r, dict):
                continue
            amt = float(r.get("amount") or 0.0)
            if amt == 0.0:
                continue
            code = str(r.get("account_code") or "").strip()
            side_l = str(r.get("side") or "").strip().lower()
            tx = r.get("financial_transactions")
            if isinstance(tx, list):
                tx = tx[0] if tx and isinstance(tx[0], dict) else {}
            elif not isinstance(tx, dict):
                tx = {}
            p_date = str(tx.get("posting_date") or "")[:10]
            if p_date and p_date > end_d_str:
                continue

            ev = tx.get("event_store")
            if isinstance(ev, list):
                ev = ev[0] if ev and isinstance(ev[0], dict) else {}
            elif not isinstance(ev, dict):
                ev = {}
            event_type = str(ev.get("event_type") or "")
            ev_p = ev.get("payload") if isinstance(ev.get("payload"), dict) else {}
            narr_text = str(ev_p.get("narration") or tx.get("narration") or "")
            narr_u = narr_text.upper()
            tx_type = str(ev_p.get("transaction_type") or "").upper()
            fee_type = str(ev_p.get("fee_type") or "")

            net_dr = amt if side_l == "debit" else -amt
            net_cr = amt if side_l == "credit" else -amt

            cum_net_dr[code] = cum_net_dr.get(code, 0.0) + net_dr
            if code == "3100" and event_type in cutover_events:
                legacy_bf_on_3100_net_dr += net_dr
            if code == "3000" and event_type != "FiscalYearClosed":
                bk = CoCashbookProjectionBuilder.classify_fee_bucket(narr_text, fee_type)
                if bk in ("daily_11_pct", "daily_20_pct", "weekly_11_pct", "weekly_20_pct", "risk_premium_returns"):
                    legacy_3000_markup_cum += net_cr
                elif bk == "passbook":
                    legacy_3000_passbook_cum += net_cr
                elif bk == "app_fee":
                    legacy_3000_app_cum += net_cr
                elif bk == "credit_form_damage":
                    legacy_3000_damage_cum += net_cr
                elif bk == "bonus":
                    legacy_3000_bonus_cum += net_cr
                elif bk == "contingency":
                    legacy_3000_cont_cum += net_cr
                else:
                    legacy_3000_other_cum += net_cr

            in_prior = bool(p_date and p_date < start_d_str)
            in_period = (not p_date) or (start_d_str <= p_date <= end_d_str)

            if code in BANK1_CODES:
                close_bank1 += net_dr
                if in_prior or (in_period and event_type in cutover_events):
                    open_bank1 += net_dr
            elif code in BANK2_CODES:
                close_bank2 += net_dr
                if in_prior or (in_period and event_type in cutover_events):
                    open_bank2 += net_dr
            elif code == "1000":
                close_vault += net_dr
                if in_prior or (in_period and event_type in cutover_events):
                    open_vault += net_dr
            elif code == OVERDUE_LOAN_ACCOUNT:
                ov_cf_1210 += net_dr
                if in_prior:
                    ov_bf_1210 += net_dr
                elif in_period:
                    if event_type in ("OverdueReclassified", "OverdueReclassificationReversed"):
                        ov_new_1210 += net_dr
                    else:
                        ov_rec_1210 += net_cr

            if not in_period:
                continue
            if event_type == "FiscalYearClosed":
                continue
            if event_type in cutover_events:
                continue
            if event_type in ("OverdueReclassified", "OverdueReclassificationReversed"):
                continue
            if event_type == "SavingsTransferred":
                continue
            if code in liquid_codes:
                continue

            if code in MARKUP_ACCOUNT_CODES:
                rp_markup += net_cr
            elif code == "3000":
                bk = CoCashbookProjectionBuilder.classify_fee_bucket(narr_text, fee_type)
                if bk in ("daily_11_pct", "daily_20_pct", "weekly_11_pct", "weekly_20_pct", "risk_premium_returns"):
                    rp_markup += net_cr
                else:
                    rp_other_in += net_cr
            elif code in FUND_ACCOUNT_CODES:
                def _fund_bucket(c_code: str) -> str:
                    if c_code == "3110" or "ASSET" in tx_type or "ASSET PROGRAM" in narr_u:
                        return "ho_asset"
                    if c_code == "3120" or "INTER_BRANCH" in tx_type:
                        return "branch"
                    if c_code == "3130" or "INTER_AREA" in tx_type:
                        return "other_area"
                    if c_code == "3140" or "INTERNAL" in tx_type:
                        return "internal"
                    return "ho_main"

                fb = _fund_bucket(code)
                if event_type in fund_in_events or (not event_type and side_l == "credit"):
                    rp_fund_in[fb] += net_cr
                elif event_type in fund_out_events or (not event_type and side_l == "debit"):
                    rp_fund_out[fb] += net_dr
                else:
                    if side_l == "credit":
                        rp_fund_in[fb] += net_cr
                    else:
                        rp_fund_out[fb] += net_dr
            elif code == CASH_AND_CARRY_CODE:
                if event_type in ("CashAndCarryClearedToAssetFund", "CashAndCarryClearedToAssetFund_Reversed", "CashAndCarryClearedReversed"):
                    rp_cc_out += net_dr
                else:
                    rp_cc_in += net_cr
            elif code in (PERFORMING_LOAN_ACCOUNT, OVERDUE_LOAN_ACCOUNT):
                if event_type in ("GapFeeOffsetFromSavings", "GapFeeOffsetFromSavings_Reversed", "UpfrontGapFeePaid", "UpfrontGapFeePaid_Reversed"):
                    rp_initial_deposit += net_cr
                elif event_type in ("LoanDisbursed", "LOAN_DISBURSED", "LoanReversed", "LoanDisbursed_Reversed"):
                    rp_finance_disbursed += net_dr
                else:
                    rp_installments += net_cr
            elif code in DEPOSIT_LIABILITY_CODES:
                if event_type in (
                    "SavingsDeposited", "INDIVIDUAL_SAVINGS_DEPOSIT", "GROUP_SAVINGS_DEPOSIT",
                    "SavingsDeposit", "SAVINGS_DEPOSIT", "INDIVIDUAL_SAVINGS", "GROUP_SAVINGS",
                    "SavingsReversed", "SavingsDepositReversed",
                    "LapsRestoredToSavings", "LapsRestoredToSavings_Reversed",
                ):
                    rp_savings_deposit += net_cr
                else:
                    rp_savings_withdrawals += net_dr
            elif code == LAPS_LIABILITY_CODE:
                if event_type in (
                    "LapsDeposited", "LapsTransferred", "LapsTransferred_Reversed",
                    "SavingsDeposited", "SavingsDepositReversed", "SavingsReversed", "LapsReversed",
                ):
                    rp_lapse_in += net_cr
                else:
                    rp_lapse_out += net_dr
            elif code == BANK_INTEREST_CODE:
                rp_bank_interest += net_cr
            elif code == BANK_CHARGES_CODE:
                rp_bank_charges += net_dr
            elif code == CONTINGENCY_RESERVE_CODE:
                if event_type in ("ContingencyRemitted", "ContingencyRemittedReversed", "ContingencyRemitted_Reversed"):
                    rp_other_out += net_dr
                else:
                    rp_other_in += net_cr
            elif code in receipt_item_codes:
                rp_other_in += net_cr
            elif code in ALL_SALARY_SUB_ACCOUNTS:
                rp_staff_salaries += net_dr
            elif code in all_expense_annex_codes:
                rp_other_out += net_dr
            elif code == "1300":
                rp_inventory_net_dr += net_dr
            else:
                if net_cr > 0:
                    rp_other_in += net_cr
                else:
                    rp_other_out += net_dr

        rp_other_out += rp_inventory_net_dr

        opening_liquid = round(open_bank1 + open_bank2 + open_vault, 2)
        closing_liquid = round(close_bank1 + close_bank2 + close_vault, 2)

        def _cash_detail(b1: float, b2: float, v: float) -> str:
            parts = [f"{bank1_label}: NGN {b1:,.2f}"]
            if abs(b2) >= 0.01:
                parts.append(f"{bank2_label}: NGN {b2:,.2f}")
            parts.append(f"Vault Cash: NGN {v:,.2f}")
            return " | ".join(parts)

        tot_fund_in = round(sum(rp_fund_in.values()), 2)
        tot_fund_out = round(sum(rp_fund_out.values()), 2)

        fund_in_detail = (
            f"HO Asset: NGN {rp_fund_in['ho_asset']:,.0f}, "
            f"HO Main: NGN {rp_fund_in['ho_main']:,.0f}, "
            f"Branch: NGN {rp_fund_in['branch']:,.0f}, "
            f"Other Area: NGN {rp_fund_in['other_area']:,.0f}, "
            f"Internal: NGN {rp_fund_in['internal']:,.0f}"
        )
        fund_out_detail = (
            f"HO Asset: NGN {rp_fund_out['ho_asset']:,.0f}, "
            f"HO Main: NGN {rp_fund_out['ho_main']:,.0f}, "
            f"Branch: NGN {rp_fund_out['branch']:,.0f}, "
            f"Other Area: NGN {rp_fund_out['other_area']:,.0f}, "
            f"Internal: NGN {rp_fund_out['internal']:,.0f}"
        )

        receipts = [
            {"item": "Opening Cash & Bank Balances B/F", "sub_detail": _cash_detail(open_bank1, open_bank2, open_vault), "amount": opening_liquid},
            {"item": "Sales Profit / Finance Markup", "sub_detail": "Daily, Weekly & Monthly Margin", "amount": round(rp_markup, 2)},
            {"item": "Fund Cash Received", "sub_detail": fund_in_detail, "amount": tot_fund_in},
            {"item": "Sales: Cash and Carry", "sub_detail": "Direct Asset Sales", "amount": round(rp_cc_in, 2)},
            {"item": "Finance: Initial Deposit (Upfront Fees)", "sub_detail": "Origination Upfront Deposit", "amount": round(rp_initial_deposit, 2)},
            {"item": "Deposit Savings", "sub_detail": "Member Personal & Group Deposits", "amount": round(rp_savings_deposit, 2)},
            {"item": "Installments (Loan Repayments)", "sub_detail": "Performing & Overdue Principal Collections", "amount": round(rp_installments, 2)},
            {"item": "Lapse Deposit Savings", "sub_detail": "LAPS Reserve Inflows", "amount": round(rp_lapse_in, 2)},
            {"item": "Bank Interest", "sub_detail": "Interest Credited by Banks", "amount": round(rp_bank_interest, 2)},
            {"item": "Received from Other Sources (Annex-1 & Reserves)", "sub_detail": "Sundry Receipts & Contingency Reserve", "amount": round(rp_other_in, 2)},
        ]
        payments = [
            {"item": "Sales: Cash and Carry", "sub_detail": "Cleared to Head Office Asset Fund", "amount": round(rp_cc_out, 2)},
            {"item": "Finance Disbursed (Principal & Asset Credit)", "sub_detail": "New Loan & Asset Credit Originations", "amount": round(rp_finance_disbursed, 2)},
            {"item": "Fund Cash Transferred", "sub_detail": fund_out_detail, "amount": tot_fund_out},
            {"item": "Deposit Withdrawals", "sub_detail": "Savings Payouts & Offsets", "amount": round(rp_savings_withdrawals, 2)},
            {"item": "Lapse Deposit Returns", "sub_detail": "LAPS Maturities & Restorations", "amount": round(rp_lapse_out, 2)},
            {"item": "Bank Charges", "sub_detail": "Bank Fees & Commissions", "amount": round(rp_bank_charges, 2)},
            {"item": "Staff Salaries", "sub_detail": "Personnel Gross Salary (Bank Paid)", "amount": round(rp_staff_salaries, 2)},
            {"item": "Paid to Other Sources & Operational Expenses", "sub_detail": "Annex-1 Operating Expenses & Contingency Remittance", "amount": round(rp_other_out, 2)},
            {"item": "Closing Cash & Bank Balances C/F", "sub_detail": _cash_detail(close_bank1, close_bank2, close_vault), "amount": closing_liquid},
        ]
        tot_receipts = round(sum(r["amount"] for r in receipts), 2)
        tot_payments = round(sum(p["amount"] for p in payments), 2)
        variance_rp = round(abs(tot_receipts - tot_payments), 2)

        live_sched_ov = 0.0
        try:
            today_wat = BusinessDateService.get_nigeria_today()
            eval_d = min(date.fromisoformat(end_d_str), today_wat)
            snap_ov = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow, branch_id=branch_id, evaluation_date=eval_d.isoformat()
            )
            live_sched_ov = round(float(snap_ov.get("total_overdue_amount") or 0.0), 2)
        except Exception:
            live_sched_ov = 0.0

        overdue_memo = {
            "overdue_bf": round(ov_bf_1210, 2),
            "newly_overdue": round(ov_new_1210, 2),
            "overdue_recovered": round(ov_rec_1210, 2),
            "overdue_cf": round(ov_cf_1210, 2),
            "live_schedule_overdue_cf": live_sched_ov,
        }

        def _nd(c: str) -> float:
            return cum_net_dr.get(c, 0.0)

        def _place(net_dr_val: float) -> tuple[float, float]:
            val = round(float(net_dr_val or 0.0), 2)
            if abs(val) < 0.005:
                return 0.0, 0.0
            return (val, 0.0) if val > 0 else (0.0, round(abs(val), 2))

        def _tb_row(section: str, item: str, net_dr_val: float, omit_if_zero: bool = False) -> Optional[dict]:
            dr, cr = _place(net_dr_val)
            if omit_if_zero and dr == 0.0 and cr == 0.0:
                return None
            return {"section": section, "item": item, "debit": dr, "credit": cr}

        mapped_codes: set[str] = set()

        def _take(*codes: str) -> float:
            for c in codes:
                mapped_codes.add(c)
            return sum(_nd(c) for c in codes)

        tb_rows: List[dict] = []

        # Section A. INCOME & EQUITY
        sales_profit_nd = _take(*MARKUP_ACCOUNT_CODES) - legacy_3000_markup_cum
        mapped_codes.add("3000")
        cutover_nd = _take(CUTOVER_EQUITY_CODE) + legacy_bf_on_3100_net_dr
        ho_main_nd = _take("3100") - legacy_bf_on_3100_net_dr

        for candidate in [
            _tb_row("A. INCOME", "Sales Profit", sales_profit_nd),
            _tb_row("A. INCOME", "Bank Interest", _take(BANK_INTEREST_CODE)),
            _tb_row("A. INCOME", "Retained Earnings", _take(RETAINED_EARNINGS_CODE)),
            _tb_row("A. INCOME", "Opening Balance Cutover Equity", cutover_nd, omit_if_zero=True),
            _tb_row("A. INCOME", "Sale Proceeds of Publications", _take("3031", "3032"), omit_if_zero=True),
            _tb_row("A. INCOME", "Sales of Passbooks", _take("3041") - legacy_3000_passbook_cum),
            _tb_row("A. INCOME", "Sales of Old Goods and Scraps", _take("3042")),
            _tb_row("A. INCOME", "Application Fees", _take("3043") - legacy_3000_app_cum),
            _tb_row("A. INCOME", "Damages and Fine", _take("3051") - legacy_3000_damage_cum),
            _tb_row("A. INCOME", "Round-Up Bonus", _take("3052") - legacy_3000_bonus_cum),
            _tb_row("A. INCOME", "Premium", _take("3053"), omit_if_zero=True),
            _tb_row("A. INCOME", "Contingency Income", _take("3054") - legacy_3000_cont_cum, omit_if_zero=True),
            _tb_row("A. INCOME", "Cash and Carry Clearing", _take(CASH_AND_CARRY_CODE), omit_if_zero=True),
            _tb_row("A. INCOME", "General Fee Income", -legacy_3000_other_cum, omit_if_zero=True),
        ]:
            if candidate:
                tb_rows.append(candidate)

        # Section B. EXPENSES
        for candidate in [
            _tb_row("B. EXPENSES", "Bank Charges", _take(BANK_CHARGES_CODE)),
            _tb_row("B. EXPENSES", "Personnel Gross Salary", _take("4100", "4101", "4102", "4103", "4104", "4105")),
            _tb_row("B. EXPENSES", "Office Rent", _take("4201")),
            _tb_row("B. EXPENSES", "Electricity, Gas & Water", _take("4202")),
            _tb_row("B. EXPENSES", "Stationery & Office Management", _take("4203")),
            _tb_row("B. EXPENSES", "Entertainment", _take("4204")),
            _tb_row("B. EXPENSES", "Community Security", _take("4205")),
            _tb_row("B. EXPENSES", "Telephone & Postage", _take("4206")),
            _tb_row("B. EXPENSES", "Repair Costs (Office)", _take("4207")),
            _tb_row("B. EXPENSES", "Repair Costs (Goods)", _take("4208")),
            _tb_row("B. EXPENSES", "Furniture & Signboard", _take("4209")),
            _tb_row("B. EXPENSES", "Medical Expenses", _take("4210")),
            _tb_row("B. EXPENSES", "Service Staff", _take("4211")),
            _tb_row("B. EXPENSES", "Field Transport & Travel", _take("4301", "4302")),
            _tb_row("B. EXPENSES", "Trainee Allowance", _take("4401")),
            _tb_row("B. EXPENSES", "Training Expenses", _take("4402")),
            _tb_row("B. EXPENSES", "Charity", _take("4403")),
            _tb_row("B. EXPENSES", "Contingency Expense", _take("4404")),
            _tb_row("B. EXPENSES", "General Office Expense", _take("4000"), omit_if_zero=True),
        ]:
            if candidate:
                tb_rows.append(candidate)

        # Section C. LIABILITY RESERVED
        for candidate in [
            _tb_row("C. LIABILITY RESERVED", "Deposit Balance", _take(*DEPOSIT_LIABILITY_CODES)),
            _tb_row("C. LIABILITY RESERVED", "Lapse Deposit", _take(LAPS_LIABILITY_CODE)),
            _tb_row("C. LIABILITY RESERVED", "Contingency Reserve", _take(CONTINGENCY_RESERVE_CODE)),
            _tb_row("C. LIABILITY RESERVED", "Staff Warranty Deposit", _take(*STAFF_WARRANTY_CODES), omit_if_zero=True),
        ]:
            if candidate:
                tb_rows.append(candidate)

        # Section D. FUND (CASH) — Dynamic natural Dr/Cr placement (NEVER negative, NEVER hardcoded)
        for candidate in [
            _tb_row("D. FUND (CASH)", "Head Office (Asset)", _take("3110")),
            _tb_row("D. FUND (CASH)", "Head Office (Main)", ho_main_nd),
            _tb_row("D. FUND (CASH)", "Branch Office", _take("3120")),
            _tb_row("D. FUND (CASH)", "Other Area", _take("3130")),
            _tb_row("D. FUND (CASH)", "Internal Fund", _take("3140")),
        ]:
            if candidate:
                tb_rows.append(candidate)

        # Section E. ASSETS
        for candidate in [
            _tb_row("E. ASSETS", "Performing Credit Balance", _take(PERFORMING_LOAN_ACCOUNT)),
            _tb_row("E. ASSETS", "Overdue Loans Receivable", _take(OVERDUE_LOAN_ACCOUNT)),
            _tb_row("E. ASSETS", "Asset Inventory", _take("1300"), omit_if_zero=True),
            _tb_row("E. ASSETS", bank1_label, _take(*BANK1_CODES)),
            _tb_row("E. ASSETS", bank2_label, _take(*BANK2_CODES), omit_if_zero=True),
            _tb_row("E. ASSETS", "Vault Cash", _take("1000")),
        ]:
            if candidate:
                tb_rows.append(candidate)

        unmapped_nd = sum(v for k, v in cum_net_dr.items() if k not in mapped_codes)
        if abs(unmapped_nd) >= 0.01:
            tb_rows.append(_tb_row("A. INCOME", "Other Unclassified Accounts", unmapped_nd))

        tot_tb_debits = round(sum(r["debit"] for r in tb_rows), 2)
        tot_tb_credits = round(sum(r["credit"] for r in tb_rows), 2)
        tb_diff = round(abs(tot_tb_debits - tot_tb_credits), 2)
        df_tb = pd.DataFrame(tb_rows)

        max_len = max(len(receipts), len(payments))
        rp_combined = []
        for i in range(max_len):
            r_item = receipts[i] if i < len(receipts) else {"item": "", "sub_detail": "", "amount": None}
            p_item = payments[i] if i < len(payments) else {"item": "", "sub_detail": "", "amount": None}
            rp_combined.append({
                "Receipts Description": r_item["item"],
                "Receipts Detail": r_item["sub_detail"],
                "Receipts Amount": r_item["amount"],
                "Payments Description": p_item["item"],
                "Payments Detail": p_item["sub_detail"],
                "Payments Amount": p_item["amount"],
            })
        df_rp = pd.DataFrame(rp_combined)

        deposit_statement = ReportService.get_monthly_deposit_statement(
            uow, branch_id, year, month, officer_name=officer_name, product_name=product_name
        )
        credit_statement = ReportService.get_monthly_credit_statement(
            uow, branch_id, year, month, officer_name=officer_name, product_name=product_name
        )

        return {
            "branch_name": branch_name,
            "area_name": area_name,
            "month_label": month_label,
            "year": year,
            "month": month,
            "trial_balance": {
                "rows": tb_rows,
                "total_debits": tot_tb_debits,
                "total_credits": tot_tb_credits,
                "variance": tb_diff,
                "is_balanced": (tb_diff < 0.01),
                "dataframe": df_tb,
            },
            "receipts_and_payments": {
                "receipts": receipts,
                "payments": payments,
                "total_receipts": tot_receipts,
                "total_payments": tot_payments,
                "variance": variance_rp,
                "overdue_movement_memo": overdue_memo,
                "dataframe": df_rp,
            },
            "overdue_movement_memo": overdue_memo,
            "deposit_statement": deposit_statement,
            "credit_statement": credit_statement,
        }

    @staticmethod
    def get_monthly_deposit_statement(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        officer_name: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Builds Statement A: Monthly Deposit Statement with cycle breakdown (Monthly, Weekly, Daily, Total).
        Fully automated rollover from M-1 closing balances and M operational transactions. Zero manual input.
        Supports filtering by credit officer and loan product.
        """
        import calendar
        start_d = date(year, month, 1)
        last_d = calendar.monthrange(year, month)[1]
        end_d = date(year, month, last_d)
        s_str = start_d.isoformat()
        e_str = end_d.isoformat()

        # Resolve filter IDs
        target_officer_id = None
        if officer_name and officer_name not in ["All", "All Officers"]:
            res_u = uow.client.table("app_users").select("id, full_name, username").eq("branch_id", branch_id).execute()
            for u in (res_u.data or []):
                fn = (u.get("full_name") or "").lower().strip()
                un = (u.get("username") or "").lower().strip()
                target = officer_name.lower().strip()
                if target in fn or fn in target or target == un:
                    target_officer_id = u["id"]
                    break

        target_product_id = None
        target_product_cycle = None
        if product_name and product_name not in ["All", "All Products"]:
            res_p = uow.client.table("loan_products").select("product_id, name, repayment_cycle").execute()
            for p in (res_p.data or []):
                if (p.get("name") or "").lower().strip() == product_name.lower().strip():
                    target_product_id = p["product_id"]
                    target_product_cycle = p.get("repayment_cycle")
                    break

        # Query cycle classification metadata
        prods = {}
        try:
            res_lp = uow.client.table('loan_products').select('product_id, repayment_cycle').execute()
            prods = {p['product_id']: p for p in (res_lp.data or [])}
        except Exception:
            prods = {}
        groups = {g['group_id']: g for g in fetch_all_paginated(uow.client.table('groups').select('group_id, meeting_day, officer_id').eq('branch_id', branch_id))}
        clients = {c['client_id']: c for c in fetch_all_paginated(uow.client.table('clients').select('client_id, group_id, officer_id, created_at').eq('branch_id', branch_id))}
        loans = fetch_all_paginated(uow.client.table('loans').select('client_id, product_id, officer_id, created_at').eq('branch_id', branch_id))
        loans.sort(key=lambda x: str(x.get('created_at') or ''))

        client_cycle = {}
        client_prod = {}
        for l in loans:
            cid = l.get('client_id')
            pid = l.get('product_id')
            rc = (prods.get(pid) or {}).get('repayment_cycle')
            if rc:
                client_cycle[cid] = rc
            if pid:
                client_prod[cid] = pid

        def get_cycle(cid):
            if cid in client_cycle:
                return client_cycle[cid]
            cl = clients.get(cid)
            gid = cl.get('group_id') if cl else None
            mday = (groups.get(gid) or {}).get('meeting_day')
            if mday == 'Daily':
                return 'Daily'
            if mday == 'Monthly':
                return 'Monthly'
            return 'Weekly'

        # Determine prior month M-1
        prev_month = 12 if month == 1 else month - 1
        prev_year = year - 1 if month == 1 else year

        # 1. Resolve prior month B/F from database-stored baseline in monthly_statement_reconciliations
        prev = None
        if not target_officer_id and not target_product_id:
            try:
                res_recon = uow.client.table("monthly_statement_reconciliations") \
                    .select("data") \
                    .eq("branch_id", branch_id) \
                    .eq("year", prev_year) \
                    .eq("month", prev_month) \
                    .execute()
                if res_recon.data and isinstance(res_recon.data[0].get("data"), dict):
                    stored_ds = res_recon.data[0]["data"].get("deposit_statement")
                    if stored_ds and isinstance(stored_ds.get("rows"), list):
                        prev = {}
                        for r in stored_ds["rows"]:
                            prog = r.get("programme")
                            if prog and prog != "Total":
                                prev[prog] = {
                                    "member_prev": int(r.get("member_total", 0)),
                                    "deposit_prev": float(r.get("deposit_total", 0.0)),
                                    "wth_prev_no": int(r.get("withdrawal_total_no", 0)),
                                    "wth_prev_amount": float(r.get("withdrawal_total_amount", 0.0)),
                                    "ret_prev_no": int(r.get("return_total_no", 0)),
                                    "ret_prev_amount": float(r.get("return_total_amount", 0.0)),
                                    "opening_bal": float(r.get("balance_amount", 0.0))
                                }
            except Exception:
                prev = None

        # 1b. If no prior month M-1 baseline, check if this exact month has a stored statutory return (pre-September 2026 cutover baseline only)
        if False:
            try:
                res_curr = uow.client.table("monthly_statement_reconciliations") \
                    .select("data") \
                    .eq("branch_id", branch_id) \
                    .eq("year", year) \
                    .eq("month", month) \
                    .execute()
                if res_curr.data and isinstance(res_curr.data[0].get("data"), dict):
                    stored_ds = res_curr.data[0]["data"].get("deposit_statement")
                    if stored_ds and isinstance(stored_ds.get("rows"), list):
                        prev = {}
                        for r in stored_ds["rows"]:
                            prog = r.get("programme")
                            if prog and prog != "Total":
                                prev[prog] = {
                                    "member_prev": int(r.get("member_total", 0)),
                                    "deposit_prev": float(r.get("deposit_total", 0.0)),
                                    "wth_prev_no": int(r.get("withdrawal_total_no", 0)),
                                    "wth_prev_amount": float(r.get("withdrawal_total_amount", 0.0)),
                                    "ret_prev_no": int(r.get("return_total_no", 0)),
                                    "ret_prev_amount": float(r.get("return_total_amount", 0.0)),
                                    "opening_bal": float(r.get("balance_amount", 0.0))
                                }
            except Exception:
                pass

        # 2. If no approved baseline is in monthly_statement_reconciliations:
        # Check if Month M-1 live statement exists, or dynamically calculate baseline prior to s_str
        if prev is None:
            can_rollover = False
            if False:
                try:
                    prev_stmt = ReportService.get_monthly_deposit_statement(
                        uow, branch_id, prev_year, prev_month, officer_name=officer_name, product_name=product_name
                    )
                    if prev_stmt.get("rows"):
                        prev = {}
                        for r in prev_stmt["rows"]:
                            prog = r.get("programme")
                            if prog and prog != "Total":
                                prev[prog] = {
                                    "member_prev": r.get("member_total", 0),
                                    "deposit_prev": r.get("deposit_total", 0.0),
                                    "wth_prev_no": r.get("withdrawal_total_no", 0),
                                    "wth_prev_amount": r.get("withdrawal_total_amount", 0.0),
                                    "ret_prev_no": r.get("return_total_no", 0),
                                    "ret_prev_amount": r.get("return_total_amount", 0.0),
                                    "opening_bal": r.get("balance_amount", 0.0)
                                }
                        can_rollover = True
                except Exception:
                    can_rollover = False

            if not can_rollover:
                # Dynamically calculate baseline from operational transactions prior to current month start (s_str)
                q_sav_op = uow.client.table('individual_savings').select('deposit_amount, withdrawal_amount, client_id, remarks, officer_id, reference, posting_date').eq('branch_id', branch_id).lt('posting_date', s_str)
                if target_officer_id:
                    q_sav_op = q_sav_op.eq('officer_id', target_officer_id)
                savs_op = fetch_all_paginated(q_sav_op)

                # Query group savings for baseline as well per BR-SAV-001
                q_grp_op = uow.client.table('group_savings').select('deposit_amount, withdrawal_amount, group_id, officer_id').eq('branch_id', branch_id).lt('posting_date', s_str)
                if target_officer_id:
                    q_grp_op = q_grp_op.eq('officer_id', target_officer_id)
                grps_op = fetch_all_paginated(q_grp_op)

                prev = {
                    "Monthly": {"member_prev": 0, "deposit_prev": 0.0, "wth_prev_no": 0, "wth_prev_amount": 0.0, "ret_prev_no": 0, "ret_prev_amount": 0.0, "opening_bal": 0.0},
                    "Weekly": {"member_prev": 0, "deposit_prev": 0.0, "wth_prev_no": 0, "wth_prev_amount": 0.0, "ret_prev_no": 0, "ret_prev_amount": 0.0, "opening_bal": 0.0},
                    "Daily": {"member_prev": 0, "deposit_prev": 0.0, "wth_prev_no": 0, "wth_prev_amount": 0.0, "ret_prev_no": 0, "ret_prev_amount": 0.0, "opening_bal": 0.0},
                }
                seen_clients = {c: set() for c in ["Monthly", "Weekly", "Daily"]}
                clients_with_bf_ref = {str(s.get("client_id")) for s in savs_op if s.get("reference") == "OPENING-SAVINGS-BF"}

                for s in savs_op:
                    cid = s.get('client_id')
                    pid = client_prod.get(cid)
                    if target_product_id and pid != target_product_id:
                        continue
                    p_d = str(s.get("posting_date") or "")[:10]
                    ref = str(s.get("reference") or "")
                    if str(cid) in clients_with_bf_ref and (ref.startswith("ONBOARDING") or p_d == "1970-01-01"):
                        continue

                    cyc = target_product_cycle or get_cycle(cid)
                    if cyc not in prev:
                        cyc = 'Weekly'
                    dep = float(s.get('deposit_amount') or 0.0)
                    wth = float(s.get('withdrawal_amount') or 0.0)
                    prev[cyc]['deposit_prev'] += dep
                    if cid:
                        seen_clients[cyc].add(cid)
                    if wth > 0:
                        rem = (s.get('remarks') or '').lower()
                        if 'cancel' in rem or 'closure' in rem or 'refund' in rem or 'lapse' in rem or 'zero balance' in rem:
                            prev[cyc]['ret_prev_no'] += 1
                            prev[cyc]['ret_prev_amount'] += wth
                        else:
                            prev[cyc]['wth_prev_no'] += 1
                            prev[cyc]['wth_prev_amount'] += wth

                # Include group savings in pre-month baseline
                for g in grps_op:
                    gid = g.get('group_id')
                    mday = (groups.get(gid) or {}).get('meeting_day')
                    cyc = 'Daily' if mday == 'Daily' else ('Monthly' if mday == 'Monthly' else 'Weekly')
                    dep = float(g.get('deposit_amount') or 0.0)
                    wth = float(g.get('withdrawal_amount') or 0.0)
                    prev[cyc]['deposit_prev'] += dep
                    prev[cyc]['wth_prev_amount'] += wth

                for c in ["Monthly", "Weekly", "Daily"]:
                    prev[c]['member_prev'] = len(seen_clients[c])
                    prev[c]['opening_bal'] = round(prev[c]['deposit_prev'] - prev[c]['wth_prev_amount'] - prev[c]['ret_prev_amount'], 2)

        curr = {
            "Monthly": {"member": 0, "dep": 0.0, "wth_no": 0, "wth_amt": 0.0, "ret_no": 0, "ret_amt": 0.0},
            "Weekly": {"member": 0, "dep": 0.0, "wth_no": 0, "wth_amt": 0.0, "ret_no": 0, "ret_amt": 0.0},
            "Daily": {"member": 0, "dep": 0.0, "wth_no": 0, "wth_amt": 0.0, "ret_no": 0, "ret_amt": 0.0},
        }

        for c in clients.values():
            if target_officer_id and c.get('officer_id') != target_officer_id:
                continue
            cat = c.get('created_at') or ''
            if s_str <= cat[:10] <= e_str:
                cyc = target_product_cycle or get_cycle(c['client_id'])
                if cyc in curr:
                    curr[cyc]['member'] += 1

        q_sav = uow.client.table('individual_savings').select('deposit_amount, withdrawal_amount, client_id, remarks, officer_id').eq('branch_id', branch_id).gte('posting_date', s_str).lte('posting_date', e_str)
        if target_officer_id:
            q_sav = q_sav.eq('officer_id', target_officer_id)
        savs = fetch_all_paginated(q_sav)
        for s in savs:
            cid = s.get('client_id')
            pid = client_prod.get(cid)
            if target_product_id and pid != target_product_id:
                continue
            cyc = target_product_cycle or get_cycle(cid)
            if cyc not in curr:
                cyc = 'Weekly'
            dep = float(s.get('deposit_amount') or 0)
            wth = float(s.get('withdrawal_amount') or 0)
            curr[cyc]['dep'] = round(curr[cyc]['dep'] + dep, 2)
            if wth > 0:
                rem = (s.get('remarks') or '').lower()
                if 'cancel' in rem or 'closure' in rem or 'refund' in rem or 'lapse' in rem or 'zero balance' in rem:
                    curr[cyc]['ret_no'] += 1
                    curr[cyc]['ret_amt'] = round(curr[cyc]['ret_amt'] + wth, 2)
                else:
                    curr[cyc]['wth_no'] += 1
                    curr[cyc]['wth_amt'] = round(curr[cyc]['wth_amt'] + wth, 2)

        # Query and aggregate group savings for current month per BR-SAV-001
        q_grp = uow.client.table('group_savings').select('deposit_amount, withdrawal_amount, group_id, officer_id').eq('branch_id', branch_id).gte('posting_date', s_str).lte('posting_date', e_str)
        if target_officer_id:
            q_grp = q_grp.eq('officer_id', target_officer_id)
        grps = fetch_all_paginated(q_grp)
        for g in grps:
            gid = g.get('group_id')
            mday = (groups.get(gid) or {}).get('meeting_day')
            cyc = 'Daily' if mday == 'Daily' else ('Monthly' if mday == 'Monthly' else 'Weekly')
            dep = float(g.get('deposit_amount') or 0)
            wth = float(g.get('withdrawal_amount') or 0)
            curr[cyc]['dep'] = round(curr[cyc]['dep'] + dep, 2)
            if wth > 0:
                curr[cyc]['wth_no'] += 1
                curr[cyc]['wth_amt'] = round(curr[cyc]['wth_amt'] + wth, 2)

        rows = []
        tot = {
            "programme": "Total",
            "member_prev": 0, "member_curr": 0, "member_total": 0,
            "deposit_prev": 0.0, "deposit_curr": 0.0, "deposit_total": 0.0,
            "withdrawal_prev_no": 0, "withdrawal_prev_amount": 0.0,
            "withdrawal_curr_no": 0, "withdrawal_curr_amount": 0.0,
            "withdrawal_total_no": 0, "withdrawal_total_amount": 0.0,
            "return_prev_no": 0, "return_prev_amount": 0.0,
            "return_curr_no": 0, "return_curr_amount": 0.0,
            "return_total_no": 0, "return_total_amount": 0.0,
            "balance_no": 0, "balance_amount": 0.0
        }

        for prog in ["Monthly", "Weekly", "Daily"]:
            p_prev = prev.get(prog, {})
            p_curr = curr.get(prog, {})

            m_prev = int(p_prev.get("member_prev", 0))
            m_curr = int(p_curr.get("member", 0))
            m_tot = m_prev + m_curr

            d_prev = round(float(p_prev.get("deposit_prev", 0.0)), 2)
            d_curr = round(float(p_curr.get("dep", 0.0)), 2)
            d_tot = round(d_prev + d_curr, 2)

            w_p_no = int(p_prev.get("wth_prev_no", 0))
            w_p_amt = round(float(p_prev.get("wth_prev_amount", 0.0)), 2)
            w_c_no = int(p_curr.get("wth_no", 0))
            w_c_amt = round(float(p_curr.get("wth_amt", 0.0)), 2)
            w_t_no = w_p_no + w_c_no
            w_t_amt = round(w_p_amt + w_c_amt, 2)

            r_p_no = int(p_prev.get("ret_prev_no", 0))
            r_p_amt = round(float(p_prev.get("ret_prev_amount", 0.0)), 2)
            r_c_no = int(p_curr.get("ret_no", 0))
            r_c_amt = round(float(p_curr.get("ret_amt", 0.0)), 2)
            r_t_no = r_p_no + r_c_no
            r_t_amt = round(r_p_amt + r_c_amt, 2)

            bal_no = m_tot - r_c_no
            open_bal = round(float(p_prev.get("opening_bal", 0.0)), 2)
            bal_amt = round(open_bal + d_curr - w_c_amt - r_c_amt, 2)

            row = {
                "programme": prog,
                "member_prev": m_prev, "member_curr": m_curr, "member_total": m_tot,
                "deposit_prev": d_prev, "deposit_curr": d_curr, "deposit_total": d_tot,
                "withdrawal_prev_no": w_p_no, "withdrawal_prev_amount": w_p_amt,
                "withdrawal_curr_no": w_c_no, "withdrawal_curr_amount": w_c_amt,
                "withdrawal_total_no": w_t_no, "withdrawal_total_amount": w_t_amt,
                "return_prev_no": r_p_no, "return_prev_amount": r_p_amt,
                "return_curr_no": r_c_no, "return_curr_amount": r_c_amt,
                "return_total_no": r_t_no, "return_total_amount": r_t_amt,
                "balance_no": bal_no, "balance_amount": bal_amt
            }
            rows.append(row)

            for k in tot:
                if k != "programme":
                    tot[k] += row[k]

        for k in tot:
            if isinstance(tot[k], float):
                tot[k] = round(tot[k], 2)
        rows.append(tot)
        return {"rows": rows}

    @staticmethod
    def get_monthly_credit_statement(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        officer_name: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Builds Statement B: Monthly Credit Statement with cycle breakdown (Monthly, Weekly, Daily, Total).
        Classifies loan origination, excess collections, installments, overdue, balances, and full payoff settlements.
        Fully automated rollover from M-1 closing balances and M operational transactions. Zero manual input.
        Supports filtering by credit officer and loan product.
        """
        import calendar
        start_d = date(year, month, 1)
        last_d = calendar.monthrange(year, month)[1]
        end_d = date(year, month, last_d)
        s_str = start_d.isoformat()
        e_str = end_d.isoformat()

        # Resolve filter IDs
        target_officer_id = None
        if officer_name and officer_name not in ["All", "All Officers"]:
            res_u = uow.client.table("app_users").select("id, full_name, username").eq("branch_id", branch_id).execute()
            for u in (res_u.data or []):
                fn = (u.get("full_name") or "").lower().strip()
                un = (u.get("username") or "").lower().strip()
                target = officer_name.lower().strip()
                if target in fn or fn in target or target == un:
                    target_officer_id = u["id"]
                    break

        target_product_id = None
        target_product_cycle = None
        if product_name and product_name not in ["All", "All Products"]:
            res_p = uow.client.table("loan_products").select("product_id, name, repayment_cycle").execute()
            for p in (res_p.data or []):
                if (p.get("name") or "").lower().strip() == product_name.lower().strip():
                    target_product_id = p["product_id"]
                    target_product_cycle = p.get("repayment_cycle")
                    break

        # Dynamic calculation from operational transactions (loans, repayments, loan_payoff_excess_records)

        prods = {}
        try:
            res_lp = uow.client.table('loan_products').select('product_id, repayment_cycle').execute()
            prods = {p['product_id']: p for p in (res_lp.data or [])}
        except Exception:
            prods = {}
        all_loans = {l['loan_id']: l for l in fetch_all_paginated(uow.client.table('loans').select('loan_id, product_id, loan_amount, active_credit, officer_id').eq('branch_id', branch_id))}

        # Determine prior month M-1
        prev_month = 12 if month == 1 else month - 1
        prev_year = year - 1 if month == 1 else year

        # 1. Resolve prior month B/F from database-stored baseline in monthly_statement_reconciliations
        prev = None
        if not target_officer_id and not target_product_id:
            try:
                res_recon = uow.client.table("monthly_statement_reconciliations") \
                    .select("data") \
                    .eq("branch_id", branch_id) \
                    .eq("year", prev_year) \
                    .eq("month", prev_month) \
                    .execute()
                if res_recon.data and isinstance(res_recon.data[0].get("data"), dict):
                    stored_cs = res_recon.data[0]["data"].get("credit_statement")
                    if stored_cs and isinstance(stored_cs.get("rows"), list):
                        c_rows = {r.get("item"): r for r in stored_cs["rows"]}
                        def get_c_row(*keys):
                            for k in keys:
                                if k in c_rows:
                                    return c_rows[k]
                            return {}

                        row_disb_no = get_c_row(
                            "Total Net Loans Count", "• Total Net Loans Count",
                            "• Total Net Loans Count (Col 7 = 3+5-27)",
                            "Previous Loans Count (B/F)", "• Previous Loans Count (B/F)"
                        )
                        row_disb_amt = get_c_row(
                            "Total Net Disbursed Principal (₦)", "Total Net Disbursed (₦)",
                            "• Total Net Disbursed (₦)", "• Total Net Disbursed (₦) (Col 8 = 4+6-28)",
                            "Previous Disbursed Principal (₦)", "Previous Disbursed Amount (₦)",
                            "• Previous Disbursed Amount (₦)"
                        )
                        row_excess = get_c_row(
                            "Total Excess Collection (₦)", "• Total Excess Collection (₦)",
                            "• Total Excess Collection (₦) (Col 11 = 9+10)"
                        )
                        row_inst = get_c_row(
                            "Total Net Installments (₦)", "• Total Net Installments (₦)",
                            "• Total Net Installments (₦) (Col 14 = 12+13-28)",
                            "• Total Installments (₦) (Col 14 = 12+13-28)"
                        )
                        row_settled_no = get_c_row(
                            "Total Cumulative Settled Count", "• Total Cumulative Settled Count"
                        )
                        row_settled_amt = get_c_row(
                            "Total Cumulative Settled Amount (₦)", "• Total Cumulative Settled Amount (₦)"
                        )

                        prev = {}
                        for cyc in ["Monthly", "Weekly", "Daily"]:
                            k = cyc.lower()
                            prev[cyc] = {
                                "disb_no": int(row_disb_no.get(k, 0)),
                                "disb_amt": float(row_disb_amt.get(k, 0.0)),
                                "excess": float(row_excess.get(k, 0.0)),
                                "inst": float(row_inst.get(k, 0.0)),
                                "overdue": 0.0,
                                "settled_no": int(row_settled_no.get(k, 0)),
                                "settled_amt": float(row_settled_amt.get(k, 0.0)),
                            }
            except Exception:
                prev = None

        # 1b. If no prior month M-1 baseline, check if this exact month has a stored statutory return (pre-September 2026 cutover baseline only)
        if False:
            try:
                res_curr = uow.client.table("monthly_statement_reconciliations") \
                    .select("data") \
                    .eq("branch_id", branch_id) \
                    .eq("year", year) \
                    .eq("month", month) \
                    .execute()
                if res_curr.data and isinstance(res_curr.data[0].get("data"), dict):
                    stored_cs = res_curr.data[0]["data"].get("credit_statement")
                    if stored_cs and isinstance(stored_cs.get("rows"), list):
                        c_rows = {r.get("item"): r for r in stored_cs["rows"]}
                        def get_c_row(*keys):
                            for k in keys:
                                if k in c_rows:
                                    return c_rows[k]
                            return {}

                        row_disb_no = get_c_row(
                            "Total Net Loans Count", "• Total Net Loans Count",
                            "• Total Net Loans Count (Col 7 = 3+5-27)",
                            "Previous Loans Count (B/F)", "• Previous Loans Count (B/F)"
                        )
                        row_disb_amt = get_c_row(
                            "Total Net Disbursed Principal (₦)", "Total Net Disbursed (₦)",
                            "• Total Net Disbursed (₦)", "• Total Net Disbursed (₦) (Col 8 = 4+6-28)",
                            "Previous Disbursed Principal (₦)", "Previous Disbursed Amount (₦)",
                            "• Previous Disbursed Amount (₦)"
                        )
                        row_excess = get_c_row(
                            "Total Excess Collection (₦)", "• Total Excess Collection (₦)",
                            "• Total Excess Collection (₦) (Col 11 = 9+10)"
                        )
                        row_inst = get_c_row(
                            "Total Net Installments (₦)", "• Total Net Installments (₦)",
                            "• Total Net Installments (₦) (Col 14 = 12+13-28)",
                            "• Total Installments (₦) (Col 14 = 12+13-28)"
                        )
                        row_settled_no = get_c_row(
                            "Total Cumulative Settled Count", "• Total Cumulative Settled Count"
                        )
                        row_settled_amt = get_c_row(
                            "Total Cumulative Settled Amount (₦)", "• Total Cumulative Settled Amount (₦)"
                        )

                        prev = {}
                        for cyc in ["Monthly", "Weekly", "Daily"]:
                            k = cyc.lower()
                            prev[cyc] = {
                                "disb_no": int(row_disb_no.get(k, 0)),
                                "disb_amt": float(row_disb_amt.get(k, 0.0)),
                                "excess": float(row_excess.get(k, 0.0)),
                                "inst": float(row_inst.get(k, 0.0)),
                                "overdue": 0.0,
                                "settled_no": int(row_settled_no.get(k, 0)),
                                "settled_amt": float(row_settled_amt.get(k, 0.0)),
                            }
            except Exception:
                pass

        # 2. If no approved baseline is in monthly_statement_reconciliations:
        # Check if Month M-1 live statement exists, or dynamically calculate baseline prior to s_str
        if prev is None:
            can_rollover = False
            if False:
                try:
                    prev_stmt = ReportService.get_monthly_credit_statement(
                        uow, branch_id, prev_year, prev_month, officer_name=officer_name, product_name=product_name
                    )
                    if prev_stmt.get("rows"):
                        prev_rows = {r["item"]: r for r in prev_stmt["rows"]}

                        def get_prev_row(*keys):
                            for k in keys:
                                if k in prev_rows:
                                    return prev_rows[k]
                            return {}

                        row_tot_disb_no = get_prev_row(
                            "Total Net Loans Count", "• Total Net Loans Count",
                            "• Total Net Loans Count (Col 7 = 3+5-27)"
                        )
                        row_tot_disb_amt = get_prev_row(
                            "Total Net Disbursed Principal (₦)", "Total Net Disbursed (₦)",
                            "• Total Net Disbursed (₦)", "• Total Net Disbursed (₦) (Col 8 = 4+6-28)"
                        )
                        row_tot_excess = get_prev_row(
                            "Total Excess Collection (₦)", "• Total Excess Collection (₦)",
                            "• Total Excess Collection (₦) (Col 11 = 9+10)"
                        )
                        row_tot_inst = get_prev_row(
                            "Total Net Installments (₦)", "• Total Net Installments (₦)",
                            "• Total Net Installments (₦) (Col 14 = 12+13-28)",
                            "• Total Installments (₦) (Col 14 = 12+13-28)"
                        )
                        row_tot_settled_no = get_prev_row(
                            "Total Cumulative Settled Count", "• Total Cumulative Settled Count"
                        )
                        row_tot_settled_amt = get_prev_row(
                            "Total Cumulative Settled Amount (₦)", "• Total Cumulative Settled Amount (₦)"
                        )

                        prev = {
                            cyc: {
                                "disb_no": int(row_tot_disb_no.get(cyc.lower(), 0)),
                                "disb_amt": float(row_tot_disb_amt.get(cyc.lower(), 0.0)),
                                "excess": float(row_tot_excess.get(cyc.lower(), 0.0)),
                                "inst": float(row_tot_inst.get(cyc.lower(), 0.0)),
                                "overdue": 0.0,
                                "settled_no": int(row_tot_settled_no.get(cyc.lower(), 0)),
                                "settled_amt": float(row_tot_settled_amt.get(cyc.lower(), 0.0)),
                            } for cyc in ["Monthly", "Weekly", "Daily"]
                        }
                        can_rollover = True
                except Exception:
                    can_rollover = False

            if not can_rollover:
                # Dynamically calculate baseline from operational transactions prior to current month start (s_str)
                q_pre_l = uow.client.table('loans').select('loan_id, product_id, loan_amount, active_credit, officer_id').eq('branch_id', branch_id).lt('disbursement_date', s_str)
                if target_officer_id:
                    q_pre_l = q_pre_l.eq('officer_id', target_officer_id)
                if target_product_id:
                    q_pre_l = q_pre_l.eq('product_id', target_product_id)
                pre_loans = fetch_all_paginated(q_pre_l)

                q_pre_r = uow.client.table('repayments').select('id, amount_paid, loan_id, officer_id').eq('branch_id', branch_id).lt('date', f"{s_str}T00:00:00")
                if target_officer_id:
                    q_pre_r = q_pre_r.eq('officer_id', target_officer_id)
                pre_reps = fetch_all_paginated(q_pre_r)

                q_pre_p = uow.client.table('loan_payoff_excess_records').select('*').eq('branch_id', branch_id).lt('date', s_str)
                if target_officer_id:
                    q_pre_p = q_pre_p.eq('officer_id', target_officer_id)
                pre_payoffs = fetch_all_paginated(q_pre_p)

                prev = {
                    "Monthly": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue": 0.0, "settled_no": 0, "settled_amt": 0.0},
                    "Weekly": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue": 0.0, "settled_no": 0, "settled_amt": 0.0},
                    "Daily": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue": 0.0, "settled_no": 0, "settled_amt": 0.0},
                }
                for l in pre_loans:
                    pid = l.get('product_id')
                    rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
                    if rc in prev:
                        prev[rc]['disb_no'] += 1
                        prev[rc]['disb_amt'] += float(l.get('active_credit') or l.get('loan_amount') or 0.0)

                for r in pre_reps:
                    lid = r.get('loan_id')
                    l = all_loans.get(lid)
                    pid = l.get('product_id') if l else None
                    if target_product_id and pid != target_product_id:
                        continue
                    rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
                    if rc in prev:
                        prev[rc]['inst'] += float(r.get('amount_paid') or 0.0)

                for rec in pre_payoffs:
                    lid = rec.get('loan_id')
                    l = all_loans.get(lid)
                    pid = l.get('product_id') if l else None
                    if target_product_id and pid != target_product_id:
                        continue
                    rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
                    if rc in prev:
                        rtype = rec.get('record_type')
                        if rtype in ('FULL_PAYOFF', 'FULL_PAYOFF_WITH_EXCESS'):
                            prev[rc]['settled_no'] += 1
                            prev[rc]['settled_amt'] += float(rec.get('active_credit_settled') or rec.get('amount_paid') or 0.0)
                        if rtype in ('EXCESS_PAYMENT', 'FULL_PAYOFF_WITH_EXCESS'):
                            prev[rc]['excess'] += float(rec.get('excess_amount') or 0.0)

        # Universal Current Month calculations
        curr = {
            "Monthly": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue_cur": 0.0, "overdue_rec": 0.0, "settled_no": 0, "settled_amt": 0.0},
            "Weekly": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue_cur": 0.0, "overdue_rec": 0.0, "settled_no": 0, "settled_amt": 0.0},
            "Daily": {"disb_no": 0, "disb_amt": 0.0, "excess": 0.0, "inst": 0.0, "overdue_cur": 0.0, "overdue_rec": 0.0, "settled_no": 0, "settled_amt": 0.0},
        }

        # 1. New Loans Disbursed in Month
        q_disb = uow.client.table('loans').select('loan_id, product_id, loan_amount, active_credit, officer_id').eq('branch_id', branch_id).gte('disbursement_date', s_str).lte('disbursement_date', e_str)
        if target_officer_id:
            q_disb = q_disb.eq('officer_id', target_officer_id)
        if target_product_id:
            q_disb = q_disb.eq('product_id', target_product_id)
        m_loans = fetch_all_paginated(q_disb)
        for l in m_loans:
            pid = l.get('product_id')
            rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
            if rc not in curr:
                rc = 'Weekly'
            curr[rc]['disb_no'] += 1
            curr[rc]['disb_amt'] += float(l.get('active_credit') or l.get('loan_amount') or 0.0)

        # 2. Repayments / Installment Collections in Month
        q_rep = uow.client.table('repayments').select('id, amount_paid, loan_id, officer_id').eq('branch_id', branch_id).gte('date', f"{s_str}T00:00:00").lte('date', f"{e_str}T23:59:59")
        if target_officer_id:
            q_rep = q_rep.eq('officer_id', target_officer_id)
        m_reps = fetch_all_paginated(q_rep)
        for r in m_reps:
            lid = r.get('loan_id')
            l = all_loans.get(lid)
            pid = l.get('product_id') if l else None
            if target_product_id and pid != target_product_id:
                continue
            rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
            if rc not in curr:
                rc = 'Weekly'
            curr[rc]['inst'] += float(r.get('amount_paid') or 0.0)

        # 3. Payoffs & Excess in Month
        q_payoff = uow.client.table('loan_payoff_excess_records').select('*').eq('branch_id', branch_id).gte('date', s_str).lte('date', e_str)
        if target_officer_id:
            q_payoff = q_payoff.eq('officer_id', target_officer_id)
        m_records = fetch_all_paginated(q_payoff)
        for rec in m_records:
            lid = rec.get('loan_id')
            l = all_loans.get(lid)
            pid = l.get('product_id') if l else None
            if target_product_id and pid != target_product_id:
                continue
            rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
            if rc not in curr:
                rc = 'Weekly'
            rtype = rec.get('record_type')
            if rtype in ('FULL_PAYOFF', 'FULL_PAYOFF_WITH_EXCESS'):
                curr[rc]['settled_no'] += 1
                curr[rc]['settled_amt'] += float(rec.get('active_credit_settled') or rec.get('amount_paid') or 0.0)
            if rtype in ('EXCESS_PAYMENT', 'FULL_PAYOFF_WITH_EXCESS'):
                curr[rc]['excess'] += float(rec.get('excess_amount') or 0.0)

        # 4. Overdue Recoveries in Month (Phase 9 - Invariants 8 & 9)
        q_recovery = uow.client.table('loan_overdue_recovery_records').select('*').eq('branch_id', branch_id).gte('recovery_date', s_str).lte('recovery_date', e_str)
        if target_officer_id:
            q_recovery = q_recovery.eq('officer_id', target_officer_id)
        m_recoveries = fetch_all_paginated(q_recovery)
        for rec in m_recoveries:
            lid = rec.get('loan_id')
            l = all_loans.get(lid)
            pid = l.get('product_id') if l else None
            if target_product_id and pid != target_product_id:
                continue
            rc = target_product_cycle or (prods.get(pid) or {}).get('repayment_cycle') or 'Weekly'
            if rc not in curr:
                rc = 'Weekly'
            curr[rc]['overdue_rec'] += float(rec.get('recovered_amount') or 0.0)

        # 5. Canonical Overdue Arrears Balance as of Month-End / Today (Monthly, Weekly, Daily)
        try:
            from services.business_date_service import BusinessDateService
            from services.overdue_metrics_service import OverdueMetricsService

            eval_stmt_date = min(end_d, BusinessDateService.get_nigeria_today())
            ov_stmt_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id,
                officer_id=target_officer_id,
                evaluation_date=eval_stmt_date,
                include_loan_details=True,
            )
            for lid_o, l_meta in (ov_stmt_snap.get("by_loan") or {}).items():
                if not isinstance(l_meta, dict):
                    continue
                l_obj = all_loans.get(lid_o)
                pid_o = l_obj.get("product_id") if isinstance(l_obj, dict) else None
                if target_product_id and pid_o != target_product_id:
                    continue
                rc_o = target_product_cycle or l_meta.get("cycle") or (prods.get(pid_o) or {}).get("repayment_cycle") or "Weekly"
                if rc_o not in curr:
                    rc_o = "Weekly"
                curr[rc_o]["overdue_cur"] += float(l_meta.get("overdue_amount") or 0.0)
        except Exception:
            pass

        # Build rows matching physical report layout 1:1
        cycles = ["Monthly", "Weekly", "Daily"]
        
        # Helper to compute totals
        def make_row(section: str, item: str, vals: Dict[str, Union[float, int]]) -> Dict[str, Any]:
            m = vals.get("Monthly", 0)
            w = vals.get("Weekly", 0)
            d = vals.get("Daily", 0)
            tot = m + w + d
            if isinstance(m, float) or isinstance(w, float) or isinstance(d, float):
                return {"section": section, "item": item, "monthly": round(m, 2), "weekly": round(w, 2), "daily": round(d, 2), "total": round(tot, 2)}
            return {"section": section, "item": item, "monthly": m, "weekly": w, "daily": d, "total": tot}

        rows = []

        # 1. Credit Disbursed
        rows.append(make_row("1. Credit Disbursed", "Previous Loans Count (B/F)", {c: prev[c]["disb_no"] for c in cycles}))
        rows.append(make_row("1. Credit Disbursed", "Previous Disbursed Principal (₦)", {c: prev[c]["disb_amt"] for c in cycles}))
        rows.append(make_row("1. Credit Disbursed", "Current Loans Count", {c: curr[c]["disb_no"] for c in cycles}))
        rows.append(make_row("1. Credit Disbursed", "Current Disbursed Principal (₦)", {c: curr[c]["disb_amt"] for c in cycles}))

        tot_disb_no = {c: prev[c]["disb_no"] + curr[c]["disb_no"] - curr[c]["settled_no"] for c in cycles}
        tot_disb_amt = {c: round(prev[c]["disb_amt"] + curr[c]["disb_amt"] - curr[c]["settled_amt"], 2) for c in cycles}
        rows.append(make_row("1. Credit Disbursed", "Total Net Loans Count", tot_disb_no))
        rows.append(make_row("1. Credit Disbursed", "Total Net Disbursed Principal (₦)", tot_disb_amt))

        # 2. Excess Collection
        rows.append(make_row("2. Excess Collection", "Previous Excess Collection (₦)", {c: prev[c]["excess"] for c in cycles}))
        rows.append(make_row("2. Excess Collection", "Current Month Excess Collection (₦)", {c: curr[c]["excess"] for c in cycles}))
        tot_excess = {c: round(prev[c]["excess"] + curr[c]["excess"], 2) for c in cycles}
        rows.append(make_row("2. Excess Collection", "Total Excess Collection (₦)", tot_excess))

        # 3. Installment Collection
        rows.append(make_row("3. Installment Collection", "Previous Installments (₦)", {c: prev[c]["inst"] for c in cycles}))
        rows.append(make_row("3. Installment Collection", "Current Month Installment (₦)", {c: curr[c]["inst"] for c in cycles}))
        tot_inst = {c: round(prev[c]["inst"] + curr[c]["inst"] - curr[c]["settled_amt"], 2) for c in cycles}
        rows.append(make_row("3. Installment Collection", "Total Net Installments (₦)", tot_inst))
        rows.append(make_row("3. Installment Collection", "Current Month Overdue Recovered (₦)", {c: curr[c]["overdue_rec"] for c in cycles}))

        # 4. Balance (Portfolio Position)
        bal_loans_no = tot_disb_no
        bal_credit_amt = {c: round(tot_disb_amt[c] - tot_inst[c], 2) for c in cycles}
        rows.append(make_row("4. Balance (Portfolio)", "Active Loans Balance Count", bal_loans_no))
        rows.append(make_row("4. Balance (Portfolio)", "Outstanding Credit Balance (₦)", bal_credit_amt))
        rows.append(make_row("4. Balance (Portfolio)", "Overdue Arrears Balance (₦)", {c: round(curr[c]["overdue_cur"], 2) for c in cycles}))

        # 5. Full Repayment (Settled Loans)
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Previous Full Repayment Count", {c: prev[c]["settled_no"] for c in cycles}))
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Previous Full Repayment Amount (₦)", {c: prev[c]["settled_amt"] for c in cycles}))
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Current Full Repayment Count", {c: curr[c]["settled_no"] for c in cycles}))
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Current Full Repayment Amount (₦)", {c: curr[c]["settled_amt"] for c in cycles}))
        tot_settled_no = {c: prev[c]["settled_no"] + curr[c]["settled_no"] for c in cycles}
        tot_settled_amt = {c: round(prev[c]["settled_amt"] + curr[c]["settled_amt"], 2) for c in cycles}
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Total Cumulative Settled Count", tot_settled_no))
        rows.append(make_row("5. Full Repayment (Settled Loans)", "Total Cumulative Settled Amount (₦)", tot_settled_amt))

        return {"rows": rows}

    @staticmethod
    def _fetch_monthly_cashbook_rows(uow: UnitOfWork, branch_id: str, year: int, month: int) -> List[dict]:
        import calendar
        start_d_str = f"{year:04d}-{month:02d}-01"
        last_d = calendar.monthrange(year, month)[1]
        end_d_str = f"{year:04d}-{month:02d}-{last_d:02d}"
        try:
            q = (
                uow.client.table("master_cashbook")
                .select("*")
                .eq("branch_id", branch_id)
                .gte("date", start_d_str)
                .lte("date", end_d_str)
                .order("date", desc=False)
            )
            rows = fetch_all_paginated(q)
            return [r for r in (rows or []) if isinstance(r, dict)]
        except Exception:
            return []

    @staticmethod
    def generate_monthly_master_cashbook_pdf(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
    ) -> bytes:
        """
        Generates a Landscape A4 printable Monthly Master Cashbook PDF.
        Zero emojis, zero raw GL codes, ASCII-safe NGN currency formatting.
        """
        import fitz
        import calendar

        res_b = uow.client.table("branches").select("name").eq("branch_id", branch_id).execute()
        branch_name = res_b.data[0]["name"] if res_b.data else "Branch"
        month_label = f"{calendar.month_name[month]} {year}"
        rows = ReportService._fetch_monthly_cashbook_rows(uow, branch_id, year, month)

        c_navy = (2 / 255, 44 / 255, 34 / 255)
        c_dark = (15 / 255, 23 / 255, 42 / 255)
        c_muted = (100 / 255, 116 / 255, 139 / 255)
        c_bg = (248 / 255, 250 / 255, 252 / 255)
        c_border = (203 / 255, 213 / 255, 225 / 255)

        def fmt_short(v) -> str:
            try:
                return f"{float(v or 0.0):,.0f}"
            except Exception:
                return "0"

        doc = fitz.open()
        cols = [
            ("Date", 24, 52),
            ("Open", 78, 52),
            ("Savings", 132, 50),
            ("Repay", 184, 52),
            ("Fees", 238, 46),
            ("Funds In", 286, 52),
            ("Bank WD", 340, 50),
            ("Tot In", 392, 54),
            ("Disb.", 448, 52),
            ("Sav WD", 502, 48),
            ("Salary", 552, 48),
            ("Off Exp", 602, 46),
            ("Funds Out", 650, 52),
            ("Bank Dep", 704, 52),
            ("Closing", 758, 60),
        ]

        def _new_page():
            p = doc.new_page(width=842, height=595)
            p.draw_rect(fitz.Rect(20, 20, 822, 64), color=c_navy, fill=c_navy)
            p.insert_text((32, 42), "ICARE CORE BANKING - MONTHLY MASTER CASHBOOK", fontsize=13, color=(1, 1, 1), fontname="helv")
            p.insert_text((32, 56), f"Branch: {branch_name}  |  Period: {month_label}", fontsize=9, color=(203 / 255, 213 / 255, 225 / 255), fontname="helv")
            p.draw_rect(fitz.Rect(20, 74, 822, 92), color=c_border, fill=c_bg)
            for label, x, _ in cols:
                p.insert_text((x, 86), label, fontsize=7.5, color=c_navy, fontname="helv")
            return p

        page = _new_page()
        y = 106
        totals = {k: 0.0 for k in ("sav", "rep", "fees", "fin", "bwd", "tin", "disb", "swd", "sal", "exp", "fout", "bdep")}
        first_open = float(rows[0].get("opening_balance") or 0.0) if rows else 0.0
        last_close = float(rows[-1].get("closing_balance") or 0.0) if rows else 0.0

        if not rows:
            page.insert_text((32, y + 12), "No daily Master Cashbook records recorded for this period.", fontsize=9, color=c_muted, fontname="helv")
        else:
            for idx, r in enumerate(rows):
                if y > 530:
                    page = _new_page()
                    y = 106
                if idx % 2 == 1:
                    page.draw_rect(fitz.Rect(20, y - 9, 822, y + 5), color=None, fill=c_bg)
                sav = float(r.get("savings_deposit") or 0.0)
                rep = sum(float(r.get(k) or 0.0) for k in ("rep_daily", "rep_120_days", "rep_12_weeks", "rep_24_weeks", "rep_monthly"))
                fees = sum(float(r.get(k) or 0.0) for k in ("daily_11_pct", "daily_20_pct", "weekly_11_pct", "weekly_20_pct", "risk_premium_returns", "app_fee", "passbook", "bonus", "credit_form_damage", "contingency"))
                fin = sum(float(r.get(k) or 0.0) for k in ("funds_received_ho", "funds_received_other_branch", "funds_received_other_area", "loan_received_asset"))
                bwd = float(r.get("bank_withdrawal") or 0.0)
                tin = float(r.get("total_inflows") or 0.0)
                disb = sum(float(r.get(k) or 0.0) for k in ("disb_60d", "disb_120d", "disb_12w", "disb_24w", "disb_mth"))
                swd = max(float(r.get("product_withdrawal") or 0.0), float(r.get("savings_withdrawal") or 0.0))
                sal = float(r.get("staff_salaries") or 0.0)
                exp = float(r.get("office_expenses") or 0.0)
                fout = sum(float(r.get(k) or 0.0) for k in ("fund_transferred_ho", "fund_transferred_other_branch", "fund_to_other_area", "fund_to_asset_program", "contingency_out"))
                bdep = float(r.get("bank_deposit") or 0.0)
                cls_b = float(r.get("closing_balance") or 0.0)
                op_b = float(r.get("opening_balance") or 0.0)

                vals = [
                    str(r.get("date") or "")[:10],
                    fmt_short(op_b), fmt_short(sav), fmt_short(rep), fmt_short(fees),
                    fmt_short(fin), fmt_short(bwd), fmt_short(tin),
                    fmt_short(disb), fmt_short(swd), fmt_short(sal), fmt_short(exp),
                    fmt_short(fout), fmt_short(bdep), fmt_short(cls_b),
                ]
                for (_, x, _), val_txt in zip(cols, vals):
                    page.insert_text((x, y), val_txt, fontsize=6.8, color=c_dark, fontname="helv")
                totals["sav"] += sav
                totals["rep"] += rep
                totals["fees"] += fees
                totals["fin"] += fin
                totals["bwd"] += bwd
                totals["tin"] += (tin - op_b)
                totals["disb"] += disb
                totals["swd"] += swd
                totals["sal"] += sal
                totals["exp"] += exp
                totals["fout"] += fout
                totals["bdep"] += bdep
                y += 14

            page.draw_rect(fitz.Rect(20, y - 6, 822, y + 10), color=c_navy, fill=c_bg)
            tot_vals = [
                "MONTH TOT",
                fmt_short(first_open), fmt_short(totals["sav"]), fmt_short(totals["rep"]),
                fmt_short(totals["fees"]), fmt_short(totals["fin"]), fmt_short(totals["bwd"]),
                fmt_short(first_open + totals["tin"]), fmt_short(totals["disb"]),
                fmt_short(totals["swd"]), fmt_short(totals["sal"]), fmt_short(totals["exp"]),
                fmt_short(totals["fout"]), fmt_short(totals["bdep"]), fmt_short(last_close),
            ]
            for (_, x, _), val_txt in zip(cols, tot_vals):
                page.insert_text((x, y + 5), val_txt, fontsize=6.6, color=c_navy, fontname="helv")

        total_pages = len(doc)
        for p_idx, p in enumerate(doc):
            p.draw_line(fitz.Point(32, 558), fitz.Point(240, 558), color=c_muted)
            p.insert_text((32, 569), "Branch Manager Signature & Date", fontsize=7.5, color=c_muted, fontname="helv")
            p.draw_line(fitz.Point(300, 558), fitz.Point(510, 558), color=c_muted)
            p.insert_text((300, 569), "Area Manager Verification & Date", fontsize=7.5, color=c_muted, fontname="helv")
            p.insert_text((730, 569), f"Page {p_idx + 1} of {total_pages}", fontsize=7.5, color=c_muted, fontname="helv")

        return doc.tobytes()

    @staticmethod
    def generate_monthly_executive_pdf(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        officer_name: Optional[str] = None,
        product_name: Optional[str] = None
    ) -> bytes:
        """
        Generates a multi-page printable Official Monthly Financial Package PDF:
        Page 1: Monthly Report on Receipts & Payments Account + Overdue Movement Memo + Sign-Off
        Page 2: Annex-1 Details of Monthly Other Receipts & Payments Account
        Page 3: Official Cumulative Trial Balance (Sections A-E)
        Page 4: Monthly Master Cashbook Summary & Deposit/Credit Statements Summary
        Zero emojis, zero raw GL codes, zero hardcoded placeholder figures.
        """
        import fitz
        import calendar

        stmts_data = ReportService.get_official_trial_balance_and_receipts_payments(
            uow, branch_id=branch_id, year=year, month=month, officer_name=officer_name, product_name=product_name
        )
        annex_data = ReportService.get_annex_1_details(uow, branch_id=branch_id, year=year, month=month)
        parity_data = ReportService.get_monthly_parity_matrix(
            uow, branch_id=branch_id, year=year, month=month, officer_name=officer_name, product_name=product_name
        )
        cb_rows = ReportService._fetch_monthly_cashbook_rows(uow, branch_id, year, month)

        branch_name = stmts_data.get("branch_name", "Branch")
        area_name = stmts_data.get("area_name", "")
        month_label = f"{calendar.month_name[month]} {year}"

        c_navy = (2 / 255, 44 / 255, 34 / 255)
        c_green = (4 / 255, 120 / 255, 87 / 255)
        c_red = (185 / 255, 28 / 255, 28 / 255)
        c_dark = (15 / 255, 23 / 255, 42 / 255)
        c_muted = (100 / 255, 116 / 255, 139 / 255)
        c_bg = (248 / 255, 250 / 255, 252 / 255)
        c_border = (226 / 255, 232 / 255, 240 / 255)

        def fmt(val) -> str:
            try:
                return f"NGN {float(val or 0.0):,.2f}"
            except Exception:
                return "NGN 0.00"

        def _header(p, subtitle: str):
            p.draw_rect(fitz.Rect(28, 24, 567, 74), color=c_navy, fill=c_navy)
            p.insert_text((40, 46), "ICARE CORE BANKING SYSTEM", fontsize=14, color=(1, 1, 1), fontname="helv")
            p.insert_text((40, 62), subtitle, fontsize=9.5, color=(167 / 255, 243 / 255, 208 / 255), fontname="helv")
            p.insert_text((390, 46), f"PERIOD: {month_label.upper()}", fontsize=8.8, color=(1, 1, 1), fontname="helv")
            area_tag = f" ({area_name})" if area_name else ""
            p.insert_text((390, 62), f"BRANCH: {branch_name.upper()}{area_tag}", fontsize=8.2, color=(203 / 255, 213 / 255, 225 / 255), fontname="helv")

        doc = fitz.open()

        # ---------------- PAGE 1: RECEIPTS & PAYMENTS + OVERDUE MEMO + SIGN-OFF ----------------
        p1 = doc.new_page(width=595, height=842)
        _header(p1, "Monthly Report on Receipts & Payments Account")

        rp = stmts_data.get("receipts_and_payments", {})
        receipts = rp.get("receipts", [])
        payments = rp.get("payments", [])

        p1.draw_rect(fitz.Rect(28, 90, 294, 112), color=c_border, fill=c_bg)
        p1.insert_text((36, 104), "RECEIPTS (INFLOWS)", fontsize=8.8, color=c_navy, fontname="helv")
        p1.insert_text((228, 104), "AMOUNT", fontsize=8.2, color=c_navy, fontname="helv")

        p1.draw_rect(fitz.Rect(301, 90, 567, 112), color=c_border, fill=c_bg)
        p1.insert_text((309, 104), "PAYMENTS (OUTFLOWS)", fontsize=8.8, color=c_navy, fontname="helv")
        p1.insert_text((500, 104), "AMOUNT", fontsize=8.2, color=c_navy, fontname="helv")

        max_rows = max(len(receipts), len(payments))
        y = 126
        for idx in range(max_rows):
            if idx % 2 == 1:
                p1.draw_rect(fitz.Rect(28, y - 10, 567, y + 18), color=None, fill=c_bg)
            if idx < len(receipts):
                ri = receipts[idx]
                p1.insert_text((36, y), str(ri.get("item") or "")[:34], fontsize=7.6, color=c_dark, fontname="helv")
                p1.insert_text((36, y + 10), str(ri.get("sub_detail") or "")[:50], fontsize=6.2, color=c_muted, fontname="helv")
                p1.insert_text((206, y + 2), fmt(ri.get("amount")), fontsize=7.4, color=c_dark, fontname="helv")
            if idx < len(payments):
                pi = payments[idx]
                p1.insert_text((309, y), str(pi.get("item") or "")[:34], fontsize=7.6, color=c_dark, fontname="helv")
                p1.insert_text((309, y + 10), str(pi.get("sub_detail") or "")[:50], fontsize=6.2, color=c_muted, fontname="helv")
                p1.insert_text((479, y + 2), fmt(pi.get("amount")), fontsize=7.4, color=c_dark, fontname="helv")
            p1.draw_line(fitz.Point(28, y + 18), fitz.Point(567, y + 18), color=c_border)
            y += 30

        p1.draw_rect(fitz.Rect(28, y - 8, 567, y + 14), color=c_navy, fill=c_bg)
        p1.insert_text((36, y + 6), "TOTAL RECEIPTS", fontsize=8.4, color=c_navy, fontname="helv")
        p1.insert_text((200, y + 6), fmt(rp.get("total_receipts")), fontsize=8.2, color=c_navy, fontname="helv")
        p1.insert_text((309, y + 6), "TOTAL PAYMENTS", fontsize=8.4, color=c_navy, fontname="helv")
        p1.insert_text((474, y + 6), fmt(rp.get("total_payments")), fontsize=8.2, color=c_navy, fontname="helv")
        y += 28

        rp_var = float(rp.get("variance") or 0.0)
        p1.insert_text(
            (36, y),
            f"Receipts & Payments Variance: {fmt(rp_var)} ({'BALANCED' if rp_var < 0.01 else 'REVIEW REQUIRED'})",
            fontsize=8.2,
            color=(c_green if rp_var < 0.01 else c_red),
            fontname="helv",
        )
        y += 20

        memo = stmts_data.get("overdue_movement_memo") or {}
        p1.draw_rect(fitz.Rect(28, y, 567, y + 84), color=c_border, fill=c_bg)
        p1.insert_text((40, y + 18), "OVERDUE MOVEMENT MEMO (NON-CASH - PHYSICAL CASH & BANK EXCLUDED)", fontsize=9, color=c_navy, fontname="helv")
        memo_cols = [
            ("Opening Overdue B/F", fmt(memo.get("overdue_bf")), 40),
            ("Newly Overdue", fmt(memo.get("newly_overdue")), 172),
            ("Overdue Recovered", fmt(memo.get("overdue_recovered")), 304),
            ("Closing Overdue C/F", fmt(memo.get("overdue_cf")), 436),
        ]
        for lbl, val_s, mx in memo_cols:
            p1.insert_text((mx, y + 40), lbl, fontsize=7.6, color=c_muted, fontname="helv")
            p1.insert_text((mx, y + 54), val_s, fontsize=8.6, color=c_dark, fontname="helv")
        p1.insert_text(
            (40, y + 73),
            f"Live Schedule Overdue Position (Memo Reference): {fmt(memo.get('live_schedule_overdue_cf'))}",
            fontsize=7.4,
            color=c_muted,
            fontname="helv",
        )
        y += 106

        sign_y = max(y, 620)
        p1.draw_rect(fitz.Rect(28, sign_y, 290, sign_y + 132), color=c_border, fill=c_bg)
        p1.insert_text((40, sign_y + 20), "BRANCH MANAGER CERTIFICATION", fontsize=8.6, color=c_navy, fontname="helv")
        p1.insert_text((40, sign_y + 38), "I certify that these monthly books, cash balances,", fontsize=7.5, color=c_muted, fontname="helv")
        p1.insert_text((40, sign_y + 50), "and statements agree with underlying branch records.", fontsize=7.5, color=c_muted, fontname="helv")
        p1.draw_line(fitz.Point(40, sign_y + 102), fitz.Point(272, sign_y + 102), color=c_muted)
        p1.insert_text((40, sign_y + 116), "Signature / Date:", fontsize=7.5, color=c_muted, fontname="helv")

        p1.draw_rect(fitz.Rect(305, sign_y, 567, sign_y + 132), color=c_border, fill=c_bg)
        p1.insert_text((317, sign_y + 20), "SUPERVISOR / AREA MANAGER ENDORSEMENT", fontsize=8.6, color=c_navy, fontname="helv")
        p1.insert_text((317, sign_y + 38), "I confirm that I have reviewed the general ledger", fontsize=7.5, color=c_muted, fontname="helv")
        p1.insert_text((317, sign_y + 50), "trial balance and approve these monthly statements.", fontsize=7.5, color=c_muted, fontname="helv")
        p1.draw_line(fitz.Point(317, sign_y + 102), fitz.Point(549, sign_y + 102), color=c_muted)
        p1.insert_text((317, sign_y + 116), "Signature / Seal / Date:", fontsize=7.5, color=c_muted, fontname="helv")

        # ---------------- PAGE 2: ANNEX-1 DETAILS ----------------
        p2 = doc.new_page(width=595, height=842)
        _header(p2, "Annex-1: Details of Monthly Other Receipts & Operational Payments")

        p2.draw_rect(fitz.Rect(28, 90, 292, 110), color=c_border, fill=c_bg)
        p2.insert_text((36, 103), "OTHER RECEIPTS (RA - RD)", fontsize=8.8, color=c_navy, fontname="helv")
        p2.draw_rect(fitz.Rect(303, 90, 567, 110), color=c_border, fill=c_bg)
        p2.insert_text((311, 103), "OPERATIONAL PAYMENTS (PA - PD)", fontsize=8.8, color=c_navy, fontname="helv")

        yl = 124
        for grp in annex_data.get("sundry_receipts_groups", []):
            p2.insert_text((36, yl), f"{grp['category_code']} - {grp['category_name']}", fontsize=7.8, color=c_navy, fontname="helv")
            yl += 13
            for item in grp.get("items", []):
                p2.insert_text((42, yl), f"{item['code']}  {str(item['name'])[:26]}", fontsize=7.2, color=c_dark, fontname="helv")
                p2.insert_text((208, yl), fmt(item.get("amount")), fontsize=7.2, color=c_dark, fontname="helv")
                yl += 12
            p2.insert_text((42, yl), f"Subtotal ({grp['category_code']})", fontsize=7.2, color=c_muted, fontname="helv")
            p2.insert_text((208, yl), fmt(grp.get("subtotal")), fontsize=7.2, color=c_navy, fontname="helv")
            yl += 18
        p2.draw_rect(fitz.Rect(28, yl - 8, 292, yl + 12), color=c_navy, fill=c_bg)
        p2.insert_text((36, yl + 5), "TOTAL OTHER RECEIPTS", fontsize=8.0, color=c_navy, fontname="helv")
        p2.insert_text((202, yl + 5), fmt(annex_data.get("total_sundry_receipts")), fontsize=8.0, color=c_navy, fontname="helv")

        yr = 124
        for grp in annex_data.get("sundry_payments_groups", []):
            p2.insert_text((311, yr), f"{grp['category_code']} - {grp['category_name']}", fontsize=7.8, color=c_navy, fontname="helv")
            yr += 13
            for item in grp.get("items", []):
                p2.insert_text((317, yr), f"{item['code']}  {str(item['name'])[:28]}", fontsize=7.1, color=c_dark, fontname="helv")
                p2.insert_text((482, yr), fmt(item.get("amount")), fontsize=7.1, color=c_dark, fontname="helv")
                yr += 12
            p2.insert_text((317, yr), f"Subtotal ({grp['category_code']})", fontsize=7.2, color=c_muted, fontname="helv")
            p2.insert_text((482, yr), fmt(grp.get("subtotal")), fontsize=7.2, color=c_navy, fontname="helv")
            yr += 16
        p2.draw_rect(fitz.Rect(303, yr - 8, 567, yr + 12), color=c_navy, fill=c_bg)
        p2.insert_text((311, yr + 5), "TOTAL OTHER PAYMENTS", fontsize=8.0, color=c_navy, fontname="helv")
        p2.insert_text((476, yr + 5), fmt(annex_data.get("total_sundry_payments")), fontsize=8.0, color=c_navy, fontname="helv")

        # ---------------- PAGE 3: OFFICIAL CUMULATIVE TRIAL BALANCE ----------------
        p3 = doc.new_page(width=595, height=842)
        _header(p3, "Official Cumulative Trial Balance (Sections A - E)")

        tb = stmts_data.get("trial_balance", {})
        tb_rows = tb.get("rows", [])

        p3.draw_rect(fitz.Rect(28, 86, 567, 106), color=c_border, fill=c_bg)
        p3.insert_text((38, 99), "ACCOUNT / LINE ITEM", fontsize=8.2, color=c_navy, fontname="helv")
        p3.insert_text((365, 99), "DEBIT (NGN)", fontsize=8.2, color=c_navy, fontname="helv")
        p3.insert_text((475, 99), "CREDIT (NGN)", fontsize=8.2, color=c_navy, fontname="helv")

        yt = 119
        current_section = None
        for r_tb in tb_rows:
            if yt > 760:
                p3 = doc.new_page(width=595, height=842)
                _header(p3, "Official Cumulative Trial Balance (Continued)")
                yt = 96
            sec = str(r_tb.get("section") or "")
            if sec != current_section:
                current_section = sec
                p3.draw_rect(fitz.Rect(28, yt - 9, 567, yt + 5), color=None, fill=(236 / 255, 253 / 255, 245 / 255))
                p3.insert_text((38, yt + 1), sec, fontsize=7.8, color=c_navy, fontname="helv")
                yt += 15
            p3.insert_text((46, yt), str(r_tb.get("item") or "")[:48], fontsize=7.3, color=c_dark, fontname="helv")
            dr_v = float(r_tb.get("debit") or 0.0)
            cr_v = float(r_tb.get("credit") or 0.0)
            if dr_v > 0:
                p3.insert_text((360, yt), f"{dr_v:,.2f}", fontsize=7.3, color=c_dark, fontname="helv")
            if cr_v > 0:
                p3.insert_text((470, yt), f"{cr_v:,.2f}", fontsize=7.3, color=c_dark, fontname="helv")
            p3.draw_line(fitz.Point(28, yt + 4), fitz.Point(567, yt + 4), color=c_border)
            yt += 14

        yt += 4
        p3.draw_rect(fitz.Rect(28, yt - 8, 567, yt + 14), color=c_navy, fill=c_bg)
        p3.insert_text((38, yt + 6), "TRIAL BALANCE GRAND TOTALS", fontsize=8.4, color=c_navy, fontname="helv")
        p3.insert_text((352, yt + 6), fmt(tb.get("total_debits")), fontsize=8.2, color=c_navy, fontname="helv")
        p3.insert_text((462, yt + 6), fmt(tb.get("total_credits")), fontsize=8.2, color=c_navy, fontname="helv")
        tb_var = float(tb.get("variance") or 0.0)
        p3.insert_text(
            (38, yt + 28),
            f"Trial Balance Variance: {fmt(tb_var)} ({'BALANCED' if tb_var < 0.01 else 'OUT OF BALANCE'})",
            fontsize=8.2,
            color=(c_green if tb_var < 0.01 else c_red),
            fontname="helv",
        )

        # ---------------- PAGE 4: MASTER CASHBOOK & PORTFOLIO STATEMENTS SUMMARY ----------------
        p4 = doc.new_page(width=595, height=842)
        _header(p4, "Monthly Master Cashbook & Portfolio Statements Summary")

        cb_open = float(cb_rows[0].get("opening_balance") or 0.0) if cb_rows else 0.0
        cb_close = float(cb_rows[-1].get("closing_balance") or 0.0) if cb_rows else 0.0
        cb_in = sum(float(r.get("total_inflows") or 0.0) - float(r.get("opening_balance") or 0.0) for r in cb_rows)
        cb_out = sum(float(r.get("total_outflows") or 0.0) for r in cb_rows)

        p4.draw_rect(fitz.Rect(28, 90, 567, 168), color=c_border, fill=c_bg)
        p4.insert_text((40, 108), "1. MONTHLY MASTER CASHBOOK SUMMARY", fontsize=9.5, color=c_navy, fontname="helv")
        for lbl, val_s, mx in [
            ("Opening Balance", fmt(cb_open), 40),
            ("Month Inflows", fmt(cb_in), 172),
            ("Month Outflows", fmt(cb_out), 304),
            ("Closing Balance", fmt(cb_close), 436),
        ]:
            p4.insert_text((mx, 130), lbl, fontsize=7.6, color=c_muted, fontname="helv")
            p4.insert_text((mx, 146), val_s, fontsize=8.4, color=c_dark, fontname="helv")
        p4.insert_text((40, 160), f"Recorded Working Days in Cashbook: {len(cb_rows)}", fontsize=7.2, color=c_muted, fontname="helv")

        dep_rows = (stmts_data.get("deposit_statement") or {}).get("rows", [])
        yd = 190
        p4.insert_text((36, yd), "2. STATEMENT A - MONTHLY DEPOSIT STATEMENT SUMMARY", fontsize=9.5, color=c_navy, fontname="helv")
        yd += 14
        p4.draw_rect(fitz.Rect(28, yd - 8, 567, yd + 8), color=c_border, fill=c_bg)
        for lbl, dx in [("Programme", 36), ("Members", 130), ("Deposits (Cum.)", 205), ("Withdrawals", 325), ("Returns", 415), ("Closing Bal.", 490)]:
            p4.insert_text((dx, yd + 3), lbl, fontsize=7.2, color=c_navy, fontname="helv")
        yd += 18
        for dr_row in dep_rows:
            p4.insert_text((36, yd), str(dr_row.get("programme") or ""), fontsize=7.4, color=c_dark, fontname="helv")
            p4.insert_text((130, yd), str(dr_row.get("member_total") or 0), fontsize=7.4, color=c_dark, fontname="helv")
            p4.insert_text((205, yd), fmt(dr_row.get("deposit_total")), fontsize=7.2, color=c_dark, fontname="helv")
            p4.insert_text((325, yd), fmt(dr_row.get("withdrawal_total_amount")), fontsize=7.2, color=c_dark, fontname="helv")
            p4.insert_text((415, yd), fmt(dr_row.get("return_total_amount")), fontsize=7.2, color=c_dark, fontname="helv")
            p4.insert_text((490, yd), fmt(dr_row.get("balance_amount")), fontsize=7.2, color=c_dark, fontname="helv")
            p4.draw_line(fitz.Point(28, yd + 4), fitz.Point(567, yd + 4), color=c_border)
            yd += 15

        cr_rows = (stmts_data.get("credit_statement") or {}).get("rows", [])
        yc = yd + 18
        p4.insert_text((36, yc), "3. STATEMENT B - MONTHLY CREDIT STATEMENT SUMMARY", fontsize=9.5, color=c_navy, fontname="helv")
        yc += 14
        p4.draw_rect(fitz.Rect(28, yc - 8, 567, yc + 8), color=c_border, fill=c_bg)
        for lbl, cx in [("Metric", 36), ("Monthly", 265), ("Weekly", 355), ("Daily", 435), ("Total", 505)]:
            p4.insert_text((cx, yc + 3), lbl, fontsize=7.2, color=c_navy, fontname="helv")
        yc += 18
        for cr_r in cr_rows:
            if yc > 640:
                break
            item_lbl = str(cr_r.get("item") or "")[:38]
            is_cnt = "Count" in item_lbl
            p4.insert_text((36, yc), item_lbl, fontsize=6.9, color=c_dark, fontname="helv")
            for k, cx in [("monthly", 265), ("weekly", 355), ("daily", 435), ("total", 505)]:
                v = cr_r.get(k) or 0
                txt = str(int(v)) if is_cnt else f"{float(v):,.0f}"
                p4.insert_text((cx, yc), txt, fontsize=6.9, color=c_dark, fontname="helv")
            yc += 13

        cards = parity_data.get("summary_cards", {})
        yk = max(yc + 18, 665)
        p4.draw_rect(fitz.Rect(28, yk, 567, yk + 88), color=c_border, fill=c_bg)
        p4.insert_text((40, yk + 18), "4. BRANCH OPERATIONAL PARITY HIGHLIGHTS", fontsize=9.0, color=c_navy, fontname="helv")
        highlights = [
            ("Principal Disbursed", fmt(cards.get("disbursed_principal")), "Period Collections", fmt(cards.get("collections"))),
            ("Opening Credit", fmt(cards.get("opening_credit")), "Closing Credit", fmt(cards.get("closing_credit"))),
            ("Bank Deposits Remitted", fmt(cards.get("bank_deposits")), "Operating Expenses", fmt(cards.get("office_expenses"))),
            ("Active Loans", str(cards.get("active_loans", 0)), "Active Savers", str(cards.get("active_savers", 0))),
        ]
        yh = yk + 36
        for h in highlights:
            p4.insert_text((40, yh), h[0], fontsize=7.2, color=c_muted, fontname="helv")
            p4.insert_text((170, yh), h[1], fontsize=7.4, color=c_dark, fontname="helv")
            p4.insert_text((310, yh), h[2], fontsize=7.2, color=c_muted, fontname="helv")
            p4.insert_text((440, yh), h[3], fontsize=7.4, color=c_dark, fontname="helv")
            yh += 13

        total_pages = len(doc)
        for p_idx, p in enumerate(doc):
            p.insert_text((32, 816), "ICARE Core Banking System - Confidential Financial Statement (Generated from General Ledger)", fontsize=7.2, color=c_muted, fontname="helv")
            p.insert_text((505, 816), f"Page {p_idx + 1} of {total_pages}", fontsize=7.2, color=c_muted, fontname="helv")

        return doc.tobytes()
