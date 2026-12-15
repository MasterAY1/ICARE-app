"""
PortfolioService — Phase 8.6.1
Hierarchical Portfolio Intelligence & 360° Drill-down Engine.
Consumes RBACScope for scope resolution across CO, BM, AM, Admin, and Director roles.
Enforces 100% financial metric reconciliation with DashboardService and AuditReportingService.
"""
from typing import Dict, Any, List, Optional
from datetime import date, datetime, timedelta
from concurrent.futures import ThreadPoolExecutor
import logging
import re
import uuid
import pandas as pd

logger = logging.getLogger(__name__)

from interfaces.unit_of_work import UnitOfWork
from services.rbac_scope_service import RBACScope, RBACScopeService
from services.savings_service import SavingsService
from services.schedule_service import ScheduleService
from services.business_date_service import BusinessDateService
from database.query_utils import fetch_all_paginated

STATUS_UUID_TO_NAME = {
    "11111111-1111-1111-1111-111111110001": "Registered",
    "11111111-1111-1111-1111-111111110002": "Pending Loan",
    "11111111-1111-1111-1111-111111110003": "On Loan",
    "11111111-1111-1111-1111-111111110004": "Completed",
    "11111111-1111-1111-1111-111111110005": "Dormant",
    "11111111-1111-1111-1111-111111110006": "Inactive (Savings Only)",
    "11111111-1111-1111-1111-111111110007": "Closed",
    "11111111-1111-1111-1111-111111110008": "Suspended",
    "11111111-1111-1111-1111-111111110009": "Defaulter",
}


class PortfolioService:

    @staticmethod
    def _count_meeting_occurrences(s_date: date, e_date: date, m_day: str, is_daily: bool) -> int:
        """Counts scheduled collection days within [s_date, e_date] (BR-DASH-007)."""
        if s_date > e_date:
            return 0
        if is_daily:
            cur = s_date
            cnt = 0
            while cur <= e_date:
                if cur.weekday() < 5:  # Mon-Fri
                    cnt += 1
                cur += timedelta(days=1)
            return cnt
        else:
            mday_clean = str(m_day).strip().lower()
            day_map = {
                "monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3, "friday": 4, "saturday": 5, "sunday": 6
            }
            target_wd = day_map.get(mday_clean)
            if target_wd is None:
                return max(1, ((e_date - s_date).days + 1) // 7)
            cur = s_date
            cnt = 0
            while cur <= e_date:
                if cur.weekday() == target_wd:
                    cnt += 1
                cur += timedelta(days=1)
            return cnt

    @staticmethod
    def get_portfolio_data_for_scope(
        uow: UnitOfWork,
        scope: RBACScope,
        selected_am: Optional[str] = None,
        selected_branch: Optional[str] = None,
        selected_officer: Optional[str] = None,
        selected_group: Optional[str] = None,
        selected_product: Optional[str] = None,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Calculates hierarchical portfolio intelligence for CO, BM, AM, Admin, and Director views.
        """
        scope_branch_id = None
        if selected_branch and selected_branch != "All":
            try:
                scope_branch_id = uow.loans._resolve_branch_id(selected_branch) or selected_branch
            except Exception:
                scope_branch_id = selected_branch
        elif scope.branch_id:
            scope_branch_id = scope.branch_id

        branch_biz_date = date.today()
        if scope_branch_id:
            try:
                branch_biz_date = BusinessDateService.get_business_date(uow, scope_branch_id)
            except Exception:
                branch_biz_date = date.today()

        if not start_date or not end_date:
            if not start_date:
                start_date = branch_biz_date
            if not end_date:
                end_date = branch_biz_date


        # 1. Concurrently Fetch Loans, Clients & Groups based on scope
        def _fetch_loans():
            try:
                l_query = uow.client.table("loans").select("*, clients(name, client_code), loan_products(name, repayment_cycle), app_users(username), branches(name)")
                if scope.scope_level == "OFFICER" and scope.user_id:
                    l_query = l_query.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    l_query = l_query.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    l_query = l_query.in_("branch_id", scope.assigned_branch_ids)
                return fetch_all_paginated(l_query)
            except Exception:
                return []

        def _fetch_clients():
            try:
                c_query = uow.client.table("clients").select("*, client_statuses(name, color_code, icon)")
                if scope.scope_level == "OFFICER" and scope.user_id:
                    c_query = c_query.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    c_query = c_query.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    c_query = c_query.in_("branch_id", scope.assigned_branch_ids)
                return fetch_all_paginated(c_query)
            except Exception:
                return []

        def _fetch_groups():
            try:
                g_query = uow.client.table("groups").select("group_id, name, group_number, meeting_day")
                return fetch_all_paginated(g_query)
            except Exception:
                return []

        with ThreadPoolExecutor(max_workers=3) as init_exec:
            fut_l = init_exec.submit(_fetch_loans)
            fut_c = init_exec.submit(_fetch_clients)
            fut_g = init_exec.submit(_fetch_groups)

            loans_raw = fut_l.result()
            clients_raw = fut_c.result()
            _raw_groups = fut_g.result()

        repayments_today = []

        # 2.5 Filter by Loan Product
        is_asset_product = bool(selected_product and ("asset" in str(selected_product).lower()))
        if selected_product and selected_product != "All":
            filtered_loans = []
            for l in loans_raw:
                p_name = (l.get("loan_products") or {}).get("name")
                if p_name == selected_product:
                    filtered_loans.append(l)
            loans_raw = filtered_loans
            prod_client_ids = {str(l.get("client_id")) for l in loans_raw if l.get("client_id")}
            clients_raw = [
                c for c in clients_raw
                if str(c.get("client_id") or c.get("id") or "") in prod_client_ids
            ]

        # Authoritative group name lookup from clients.group_id -> groups.name
        group_map = {}
        group_name_by_id = {}
        _g_name_counts = {}
        for _g in _raw_groups:
            _gn = _g.get("name", "")
            _g_name_counts[_gn] = _g_name_counts.get(_gn, 0) + 1

        for _g in _raw_groups:
            gid = str(_g.get("group_id") or "")
            gn = _g.get("name", "Unknown")
            if _g_name_counts.get(gn, 1) > 1:
                group_name_by_id[gid] = f"{gn} (#{_g.get('group_number', '?')} - {_g.get('meeting_day', '?')})"
            else:
                group_name_by_id[gid] = gn

        for c in clients_raw:
            cid_str = str(c.get("client_id") or c.get("id"))
            gid_str = str(c.get("group_id") or "")
            group_map[cid_str] = group_name_by_id.get(gid_str, "Individual")

        # 2. Filter in memory by active dropdown selections (BM, AM, Admin)
        if selected_branch and selected_branch != "All":
            b_id = None
            try:
                b_id = uow.loans._resolve_branch_id(selected_branch)
            except Exception:
                pass
            loans_raw = [l for l in loans_raw if str(l.get("branch_id")).lower() == str(b_id).lower() or str(l.get("branch") or "").lower() == selected_branch.lower()]
            clients_raw = [c for c in clients_raw if str(c.get("branch_id")).lower() == str(b_id).lower() or str(c.get("branch") or "").lower() == selected_branch.lower()]

        if selected_officer and selected_officer != "All":
            o_id = None
            try:
                o_id = uow.loans._resolve_officer_id(selected_officer)
            except Exception:
                pass
            loans_raw = [l for l in loans_raw if str(l.get("officer_id")).lower() == str(o_id).lower() or str(l.get("officer") or "").lower() == selected_officer.lower()]
            clients_raw = [c for c in clients_raw if str(c.get("officer_id")).lower() == str(o_id).lower() or str(c.get("officer") or "").lower() == selected_officer.lower()]

        if selected_group and selected_group != "All":
            loans_raw = [l for l in loans_raw if group_map.get(str(l.get("client_id")), "Individual") == selected_group]
            clients_raw = [c for c in clients_raw if group_map.get(str(c.get("client_id") or c.get("id")), "Individual") == selected_group]

        # 1. Fetch Savings across All 3 Tiers (Individual, Group, Misc), Repayments & Payoffs Concurrently
        filtered_cids = [str(c.get("client_id") or c.get("id")) for c in clients_raw if (c.get("client_id") or c.get("id"))]
        all_portfolio_loan_ids = sorted({str(l.get("loan_id")) for l in loans_raw if l.get("loan_id")})
        active_loan_ids = list(set([
            str(l.get("loan_id")) for l in loans_raw
            if l.get("loan_id") and not l.get("is_deleted")
            and str(l.get("status") or "").upper() in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]
        ]))
        
        start_date_str = start_date.isoformat()
        end_date_str = end_date.isoformat()
        week_start_str = (end_date - timedelta(days=end_date.weekday())).isoformat()
        month_start_str = end_date.replace(day=1).isoformat()
        rep_fetch_start_str = min(start_date_str, week_start_str, month_start_str)

        def _fetch_ind_savings():
            if not filtered_cids:
                return []
            try:
                s_query = uow.client.table("individual_savings").select("client_id, deposit_amount, withdrawal_amount, posting_date, reference, remarks")
                if scope.scope_level == "OFFICER" and scope.user_id:
                    s_query = s_query.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    s_query = s_query.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    s_query = s_query.in_("branch_id", scope.assigned_branch_ids)
                s_query = s_query.lte("posting_date", end_date_str)
                rows = fetch_all_paginated(s_query)
                cid_set = set(filtered_cids)
                return [r for r in rows if str(r.get("client_id")) in cid_set]
            except Exception:
                return []

        def _fetch_grp_savings():
            if not filtered_cids:
                return {"map": {}, "rows": []}
            try:
                gm_query = uow.client.table("client_memberships").select("client_id, group_id, groups(name)").in_("client_id", filtered_cids).execute()
                g_id_name_map = {}
                for gm in (gm_query.data or []):
                    gid = str(gm.get("group_id"))
                    gname = (gm.get("groups") or {}).get("name") if isinstance(gm.get("groups"), dict) else None
                    if gid and gname:
                        if selected_group and selected_group != "All" and gname != selected_group:
                            continue
                        g_id_name_map[gid] = gname
                all_gids = list(g_id_name_map.keys())
                if all_gids:
                    gs_all = uow.client.table("group_savings").select("group_id, deposit_amount, withdrawal_amount, posting_date").in_("group_id", all_gids).lte("posting_date", end_date_str)
                    return {"map": g_id_name_map, "rows": fetch_all_paginated(gs_all)}
            except Exception:
                pass
            return {"map": {}, "rows": []}

        def _fetch_misc_savings():
            try:
                if (selected_group and selected_group != "All") or (selected_product and selected_product != "All"):
                    return []

                active_branch_name = selected_branch if (selected_branch and selected_branch != "All") else getattr(scope, "branch_name", None)
                active_branch_id = None
                if selected_branch and selected_branch != "All":
                    try:
                        active_branch_id = uow.loans._resolve_branch_id(selected_branch)
                    except Exception:
                        active_branch_id = None
                elif getattr(scope, "branch_id", None):
                    active_branch_id = scope.branch_id

                misc_scope_ref = active_branch_id or active_branch_name
                m_off_id, m_off_name = SavingsService.get_branch_misc_savings_officer(uow, misc_scope_ref) if misc_scope_ref else ("", "")

                should_include_misc = True
                if selected_officer and selected_officer != "All":
                    officer_sel_clean = str(selected_officer).strip().lower()
                    sel_oid = None
                    try:
                        sel_oid = uow.loans._resolve_officer_id(selected_officer)
                    except Exception:
                        sel_oid = None
                    should_include_misc = bool(
                        (m_off_id and sel_oid and str(sel_oid).lower() == str(m_off_id).lower())
                        or (m_off_name and officer_sel_clean == m_off_name.strip().lower())
                        or (m_off_id and officer_sel_clean == str(m_off_id).lower())
                    )
                elif scope.scope_level == "OFFICER" and scope.user_id:
                    should_include_misc = bool(
                        (m_off_id and str(scope.user_id).lower() == str(m_off_id).lower())
                        or (m_off_name and str(getattr(scope, "username", "") or "").strip().lower() == m_off_name.strip().lower())
                    )

                if should_include_misc:
                    misc_q = uow.client.table("internal_savings").select("id, branch_id, officer_id, deposit_amount, withdrawal_amount, posting_date, branch").lte("posting_date", end_date_str)
                    rows = fetch_all_paginated(misc_q)
                    if active_branch_id or active_branch_name:
                        b_id_low = str(active_branch_id or "").strip().lower()
                        b_name_low = str(active_branch_name or "").strip().lower()
                        rows = [
                            r for r in rows
                            if (b_id_low and str(r.get("branch_id") or "").strip().lower() == b_id_low)
                            or (not r.get("branch_id") and b_name_low and str(r.get("branch") or "").strip().lower() == b_name_low)
                        ]
                    elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                        allowed_bids = {str(b).strip().lower() for b in scope.assigned_branch_ids if b}
                        allowed_bnames = {str(bn).strip().lower() for bn in (getattr(scope, "assigned_branch_names", None) or []) if bn}
                        rows = [
                            r for r in rows
                            if (str(r.get("branch_id") or "").strip().lower() in allowed_bids)
                            or (not r.get("branch_id") and str(r.get("branch") or "").strip().lower() in allowed_bnames)
                        ]
                    return rows
            except Exception:
                pass
            return []

        def _fetch_repayments_period():
            try:
                e_d_str = end_date_str + "T23:59:59"
                r_query = uow.client.table("repayments").select("*").gte("date", rep_fetch_start_str).lte("date", e_d_str)
                if scope.scope_level == "OFFICER" and scope.user_id:
                    r_query = r_query.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    r_query = r_query.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    r_query = r_query.in_("branch_id", scope.assigned_branch_ids)
                raw_reps = fetch_all_paginated(r_query)
                reps = [
                    r for r in raw_reps 
                    if str(r.get("transaction_type", "")).upper() != "ONBOARDING_LEGACY" 
                    and str(r.get("note", "")).strip() != "Legacy Repayments Onboarded"
                ]
                if selected_branch and selected_branch != "All":
                    b_id = None
                    try: b_id = uow.loans._resolve_branch_id(selected_branch)
                    except: pass
                    reps = [r for r in reps if str(r.get("branch_id")).lower() == str(b_id).lower() or str(r.get("branch") or "").lower() == selected_branch.lower()]
                if selected_officer and selected_officer != "All":
                    o_id = None
                    try: o_id = uow.loans._resolve_officer_id(selected_officer)
                    except: pass
                    reps = [r for r in reps if str(r.get("officer_id")).lower() == str(o_id).lower() or str(r.get("officer") or "").lower() == selected_officer.lower()]
                if selected_product and selected_product != "All":
                    prod_loan_ids = set(str(l.get("loan_id")) for l in loans_raw if l.get("loan_id"))
                    reps = [r for r in reps if r.get("loan_id") and str(r.get("loan_id")) in prod_loan_ids]
                if selected_group and selected_group != "All":
                    reps = [r for r in reps if group_map.get(str(r.get("client_id")), "Individual") == selected_group]

                period_reps = []
                wtd_total = 0.0
                mtd_total = 0.0
                for r in reps:
                    r_date = str(r.get("date") or "")[:10]
                    amt = float(r.get("amount_paid") or 0.0)
                    if start_date_str <= r_date <= end_date_str:
                        period_reps.append(r)
                    if week_start_str <= r_date <= end_date_str:
                        wtd_total += amt
                    if month_start_str <= r_date <= end_date_str:
                        mtd_total += amt
                return {"period": period_reps, "wtd": wtd_total, "mtd": mtd_total}
            except Exception:
                return {"period": [], "wtd": 0.0, "mtd": 0.0}

        def _fetch_lifetime_repayments():
            lt_map = {}
            if not all_portfolio_loan_ids:
                return lt_map
            try:
                for idx in range(0, len(all_portfolio_loan_ids), 100):
                    chunk = all_portfolio_loan_ids[idx:idx + 100]
                    lt_query = uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
                    rows = fetch_all_paginated(lt_query)
                    for r in rows:
                        lid_s = str(r.get("loan_id"))
                        amt = float(r.get("amount_paid") or 0.0)
                        lt_map[lid_s] = lt_map.get(lid_s, 0.0) + amt
            except Exception:
                pass
            return lt_map

        def _fetch_payoffs():
            try:
                payoff_q = uow.client.table("loan_payoff_excess_records").select("*, loans(loan_products(name)), clients(name, client_code), app_users(username, full_name)").gte("date", start_date_str).lte("date", end_date_str)
                if scope.scope_level == "OFFICER" and scope.user_id:
                    payoff_q = payoff_q.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    payoff_q = payoff_q.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    payoff_q = payoff_q.in_("branch_id", scope.assigned_branch_ids)
                return fetch_all_paginated(payoff_q)
            except Exception:
                return []

        def _fetch_recoveries():
            try:
                rec_q = uow.client.table("loan_overdue_recovery_records").select("*, loans(loan_products(name)), clients(name, client_code), app_users(username, full_name)").gte("recovery_date", start_date_str).lte("recovery_date", end_date_str)
                if scope.scope_level == "OFFICER" and scope.user_id:
                    rec_q = rec_q.eq("officer_id", scope.user_id)
                elif scope.scope_level == "BRANCH" and scope.branch_id:
                    rec_q = rec_q.eq("branch_id", scope.branch_id)
                elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                    rec_q = rec_q.in_("branch_id", scope.assigned_branch_ids)
                return fetch_all_paginated(rec_q)
            except Exception:
                return []

        with ThreadPoolExecutor(max_workers=7) as stage2_exec:
            fut_ind = stage2_exec.submit(_fetch_ind_savings)
            fut_grp = stage2_exec.submit(_fetch_grp_savings)
            fut_misc = stage2_exec.submit(_fetch_misc_savings)
            fut_rep_p = stage2_exec.submit(_fetch_repayments_period)
            fut_lt_rep = stage2_exec.submit(_fetch_lifetime_repayments)
            fut_payoffs = stage2_exec.submit(_fetch_payoffs)
            fut_recoveries = stage2_exec.submit(_fetch_recoveries)

            ind_savings_rows = fut_ind.result()
            grp_savings_data = fut_grp.result()
            misc_savings_rows = fut_misc.result()
            rep_bundle = fut_rep_p.result()
            repayments_today = rep_bundle.get("period", [])
            wtd_collection_actual = float(rep_bundle.get("wtd", 0.0) or 0.0)
            mtd_collection_actual = float(rep_bundle.get("mtd", 0.0) or 0.0)
            lifetime_repayments_map = fut_lt_rep.result()
            prefetched_payoffs = fut_payoffs.result()
            prefetched_recoveries = fut_recoveries.result()

        savings_map = {}
        total_ind_dep = 0.0
        total_ind_wth = 0.0
        period_ind_dep = 0.0
        period_ind_wth = 0.0
        period_ind_dep_cids = set()
        period_ind_wd_cids = set()

        clients_with_bf = {str(s.get("client_id")) for s in ind_savings_rows if s.get("reference") == "OPENING-SAVINGS-BF"}

        # A. Process Individual Savings
        for s in ind_savings_rows:
            cid_str = str(s.get("client_id"))
            dep = float(s.get("deposit_amount") or 0.0)
            wth = float(s.get("withdrawal_amount") or 0.0)
            p_date = str(s.get("posting_date") or "")[:10]
            ref = str(s.get("reference") or "")
            rem = str(s.get("remarks") or "").lower()

            # If client has explicit OPENING-SAVINGS-BF, exclude superseded test/onboarding records
            if cid_str in clients_with_bf and (ref.startswith("ONBOARDING") or "onboarding" in rem or p_date == "1970-01-01" or (ref != "OPENING-SAVINGS-BF" and p_date < "2026-08-31")):
                continue
            
            total_ind_dep += dep
            total_ind_wth += wth
            
            if start_date_str <= p_date <= end_date_str:
                if dep > 0:
                    period_ind_dep += dep
                    period_ind_dep_cids.add(cid_str)
                if wth > 0:
                    period_ind_wth += wth
                    period_ind_wd_cids.add(cid_str)
            
            if cid_str not in savings_map:
                savings_map[cid_str] = {'dep': 0.0, 'wth': 0.0, 'bal': 0.0}
            savings_map[cid_str]['dep'] += dep
            savings_map[cid_str]['wth'] += wth
            savings_map[cid_str]['bal'] += (dep - wth)

        # B. Process Group Savings
        group_savings_bal_map = {}
        total_grp_dep = 0.0
        total_grp_wth = 0.0
        period_grp_dep = 0.0
        period_grp_wth = 0.0
        period_grp_dep_gids = set()
        period_grp_wd_gids = set()
        g_id_name_map = grp_savings_data.get("map", {})
        for gs in grp_savings_data.get("rows", []):
            gid = str(gs.get("group_id"))
            gname = g_id_name_map.get(gid, "Individual")
            dep = float(gs.get("deposit_amount") or 0.0)
            wth = float(gs.get("withdrawal_amount") or 0.0)
            p_date = str(gs.get("posting_date") or "")[:10]
            
            total_grp_dep += dep
            total_grp_wth += wth
            if start_date_str <= p_date <= end_date_str:
                if dep > 0:
                    period_grp_dep += dep
                    period_grp_dep_gids.add(gid)
                if wth > 0:
                    period_grp_wth += wth
                    period_grp_wd_gids.add(gid)
            group_savings_bal_map[gname] = group_savings_bal_map.get(gname, 0.0) + (dep - wth)

        # C. Process Misc Savings
        total_misc_dep = 0.0
        total_misc_wth = 0.0
        period_misc_dep = 0.0
        period_misc_wth = 0.0
        for ms in misc_savings_rows:
            dep = float(ms.get("deposit_amount") or 0.0)
            wth = float(ms.get("withdrawal_amount") or 0.0)
            p_date = str(ms.get("posting_date") or "")[:10]
            total_misc_dep += dep
            total_misc_wth += wth
            if start_date_str <= p_date <= end_date_str:
                period_misc_dep += dep
                period_misc_wth += wth

        total_savings_deposit = total_ind_dep + total_grp_dep + total_misc_dep
        total_savings_withdrawal = total_ind_wth + total_grp_wth + total_misc_wth
        total_savings_balance = total_savings_deposit - total_savings_withdrawal

        period_savings_deposit = period_ind_dep + period_grp_dep + period_misc_dep
        period_savings_withdrawal = period_ind_wth + period_grp_wth + period_misc_wth
        period_net_savings = period_savings_deposit - period_savings_withdrawal
        
        period_savings_dep_clients = len(period_ind_dep_cids) + len(period_grp_dep_gids) + (1 if period_misc_dep > 0 else 0)
        period_savings_wd_clients = len(period_ind_wd_cids) + len(period_grp_wd_gids) + (1 if period_misc_wth > 0 else 0)
        total_savings_clients = sum(1 for v in savings_map.values() if v.get("bal", 0.0) > 0)

        # Build client active loans map for dynamic lifecycle synchronization (BR-CLI-003, BR-CLI-005)
        clients_with_active_loans = set()
        for l in loans_raw:
            if l.get("is_deleted"):
                continue
            st_raw = str(l.get("status") or "").upper()
            if st_raw in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                lid_s = str(l.get("loan_id") or "")
                cid_s = str(l.get("client_id") or "")
                act_cred = float(l.get("active_credit") or 0.0)
                tot_due_base = float(l.get("total_due") if l.get("total_due") is not None else act_cred)
                tot_paid = lifetime_repayments_map.get(lid_s, 0.0)
                out_bal = max(0.0, tot_due_base - tot_paid)
                if out_bal > 0:
                    clients_with_active_loans.add(cid_s)
                elif out_bal <= 0 and act_cred > 0:
                    # Dynamic loan status reflection in memory
                    l["status"] = "Completed"

        # 5. Aggregations & Summary Calculations from Authoritative Client Statuses & Dynamic Balances (BR-CLI-006)
        total_clients_count = len(clients_raw)
        status_map = {}
        resolved_client_status = {}
        for c in clients_raw:
            cid_str = str(c.get("client_id") or c.get("id"))
            cs = c.get("client_statuses")
            raw_s = cs.get("name") if isinstance(cs, dict) else (c.get("status") or "Registered")
            s_name = STATUS_UUID_TO_NAME.get(raw_s, raw_s)
            
            # Dynamic lifecycle synchronization in memory without read-time DB mutations
            if (not selected_product or selected_product == "All") and (not selected_group or selected_group == "All"):
                if s_name == "On Loan" and cid_str not in clients_with_active_loans:
                    s_name = "Completed"
                elif s_name in ["Registered", "Pending Loan", "Completed"] and cid_str in clients_with_active_loans:
                    s_name = "On Loan"

            resolved_client_status[cid_str] = s_name
            status_map[s_name] = status_map.get(s_name, 0) + 1

        registered_clients_count = status_map.get("Registered", 0)
        active_clients_count = status_map.get("On Loan", 0)
        completed_clients_count = status_map.get("Completed", 0)
        pending_loan_clients_count = status_map.get("Pending Loan", 0)
        dormant_clients_count = status_map.get("Dormant", 0)
        closed_clients_count = status_map.get("Closed", 0)
        suspended_clients_count = status_map.get("Suspended", 0)
        savings_only_clients_count = status_map.get("Inactive (Savings Only)", 0)
        defaulters_count = status_map.get("Defaulter", 0)

        # Map group meeting days for period expected checking
        group_mday_map = {}
        for _g in _raw_groups:
            gid = str(_g.get("group_id"))
            g_lbl = group_name_by_id.get(gid)
            if g_lbl:
                group_mday_map[g_lbl] = _g.get("meeting_day") or "Daily"
            if _g.get("name") and _g.get("name") not in group_mday_map:
                group_mday_map[_g["name"]] = _g.get("meeting_day") or "Daily"

        # Calculate overall dynamic outstanding balance, active credit, and period expected repayment (BR-DASH-007)
        total_outstanding_balance = 0.0
        total_active_credit = 0.0
        total_expected_repayment = 0.0
        active_loans_count = 0

        for l in loans_raw:
            st_raw = str(l.get("status") or "").upper()
            lid_s = str(l.get("loan_id") or "")
            cid_s = str(l.get("client_id") or "")
            act_cred = float(l.get("active_credit") or 0.0)
            repay_fixed = float(l.get("loan_repay") or 0.0)
            
            c_reps_loan = [r for r in repayments_today if str(r.get("loan_id")) == lid_s]
            paid_in_period = sum(float(r.get("amount_paid") or 0.0) for r in c_reps_loan)
            
            lp = l.get("loan_products") or {}
            p_name = str(lp.get("name") or l.get("product_type") or "").lower()
            is_daily = "daily" in p_name or "60" in p_name or "120" in p_name
            g_name_s = group_map.get(cid_s, "Individual")
            m_day = group_mday_map.get(g_name_s) or l.get("meeting_day") or "Daily"
            
            loan_start_str = str(l.get("start_date") or "")[:10]
            loan_start_d = date.fromisoformat(loan_start_str) if loan_start_str else start_date
            eff_start = max(start_date, loan_start_d)
            eff_end = end_date
            
            occ = PortfolioService._count_meeting_occurrences(eff_start, eff_end, m_day, is_daily)
            exp_in_period = repay_fixed * occ

            if not l.get("is_deleted") and st_raw in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                tot_due_base = float(l.get("total_due") if l.get("total_due") is not None else act_cred)
                tot_paid = lifetime_repayments_map.get(lid_s, 0.0)
                out_bal = max(0.0, tot_due_base - tot_paid)
                if out_bal > 0:
                    active_loans_count += 1
                    total_active_credit += act_cred
                    total_outstanding_balance += out_bal
                    if exp_in_period > 0:
                        total_expected_repayment += exp_in_period
                
        # Calculate disbursement summary within the selected date range
        s_d_str_iso = start_date.isoformat()
        e_d_str_iso = end_date.isoformat()
        
        disbursed_in_period = []
        for l in loans_raw:
            # Option B: Exclude legacy onboarding loans from live period disbursement production
            if isinstance(l.get("extra_fields"), dict) and l["extra_fields"].get("is_legacy") is True:
                continue
            d_date = l.get("disbursement_date") or l.get("start_date")
            if d_date and s_d_str_iso <= str(d_date)[:10] <= e_d_str_iso:
                if str(l.get("status") or "").upper() in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"]:
                    disbursed_in_period.append(l)
        
        # Calculate total loan amount and active credit contract volume
        disb_tot_loan_amt = sum(float(l.get("loan_amount") or 0.0) for l in disbursed_in_period)
        disb_tot_act_cred = sum(float(l.get("active_credit") or 0.0) for l in disbursed_in_period)

        disbursement_summary = {
            "count": len(disbursed_in_period),
            "amount": disb_tot_loan_amt,
            "loan_amount": disb_tot_loan_amt,
            "active_credit": disb_tot_act_cred,
            "client_count": len(set(str(l.get("client_id")) for l in disbursed_in_period if l.get("client_id")))
        }

        today_collection = sum(float(r.get("amount_paid") or 0.0) for r in repayments_today)

        # Weekly & Monthly Collections derived from actual scoped repayments
        this_week_collection = wtd_collection_actual
        this_month_collection = mtd_collection_actual

        full_payments_count = 0
        full_payments_amt = 0.0
        excess_payments_count = 0
        excess_payments_amt = 0.0
        overdue_count = 0
        overdue_amt = 0.0

        # Authoritative Full Payoffs and Excess Payments from loan_payoff_excess_records (BR-DASH-005)
        has_authoritative_payoffs = False
        payoff_records = list(prefetched_payoffs)
        loans_by_id_map = {str(l.get("loan_id")): l for l in loans_raw if l.get("loan_id")}
        clients_by_id_map = {str(c.get("client_id") or c.get("id")): c for c in clients_raw if (c.get("client_id") or c.get("id"))}

        try:

            if selected_branch and selected_branch != "All":
                b_id = None
                try: b_id = uow.loans._resolve_branch_id(selected_branch)
                except: pass
                if b_id:
                    payoff_records = [r for r in payoff_records if str(r.get("branch_id")).lower() == str(b_id).lower()]

            if selected_officer and selected_officer != "All":
                o_id = None
                try: o_id = uow.loans._resolve_officer_id(selected_officer)
                except: pass
                if o_id:
                    payoff_records = [r for r in payoff_records if str(r.get("officer_id")).lower() == str(o_id).lower()]

            if selected_product and selected_product != "All":
                payoff_records = [
                    r for r in payoff_records 
                    if (r.get("loans", {}).get("loan_products", {}) or {}).get("name") == selected_product
                    or not r.get("loan_id")
                ]

            if selected_group and selected_group != "All":
                payoff_records = [
                    r for r in payoff_records 
                    if group_map.get(str(r.get("client_id") or ""), "Individual") == selected_group
                ]

            # Enrich authoritative records with client, group, and product details
            for r in payoff_records:
                cid_str = str(r.get("client_id") or "")
                c_obj = clients_by_id_map.get(cid_str, {})
                c_join = r.get("clients") or {}
                r["client_name"] = c_join.get("name") or c_obj.get("name") or r.get("client_name") or "Unknown"
                r["client_code"] = c_join.get("client_code") or c_obj.get("client_code") or r.get("client_code") or "Unknown"
                r["group_name"] = group_map.get(cid_str, "Individual")

                l_join = r.get("loans") or {}
                lp_join = (l_join.get("loan_products") or {}) if isinstance(l_join, dict) else {}
                prod_n = lp_join.get("name")
                if not prod_n:
                    l_obj = loans_by_id_map.get(str(r.get("loan_id") or ""), {})
                    prod_n = (l_obj.get("loan_products") or {}).get("name") or l_obj.get("product_category") or "General"
                r["loan_product"] = prod_n

                u_join = r.get("app_users") or {}
                off_n = u_join.get("full_name") or u_join.get("username")
                r["officer_name"] = off_n or "Credit Officer"

            has_authoritative_payoffs = True
        except Exception:
            payoff_records = []
            has_authoritative_payoffs = False

        # Hybrid reconciliation: merge period repayments exceeding expected installment not yet in payoff_records
        existing_rep_ids = {str(r.get("repayment_id")) for r in payoff_records if r.get("repayment_id")}
        for r in repayments_today:
            rep_id_s = str(r.get("id") or "")
            if rep_id_s and rep_id_s in existing_rep_ids:
                continue
            lid_s = str(r.get("loan_id") or "")
            amt = float(r.get("amount_paid") or 0.0)
            l = loans_by_id_map.get(lid_s)
            repay_target = float(r.get("expected_amount") or 0.0)
            if repay_target <= 0 and l:
                repay_target = float(l.get("loan_repay") or 0.0)
            if repay_target > 0 and amt > repay_target:
                surplus = amt - repay_target
                cid_s = str(r.get("client_id") or (l.get("client_id") if l else "") or "")
                c_obj = clients_by_id_map.get(cid_s, {})
                syn_rec = {
                    "id": f"syn-{rep_id_s}",
                    "repayment_id": rep_id_s,
                    "loan_id": lid_s,
                    "client_id": cid_s,
                    "client_name": c_obj.get("name") or "Unknown",
                    "client_code": c_obj.get("client_code") or "Unknown",
                    "group_name": group_map.get(cid_s, "Individual"),
                    "loan_product": (l.get("loan_products") or {}).get("name") or "General" if l else "General",
                    "officer_id": r.get("officer_id") or (l.get("officer_id") if l else None),
                    "branch_id": r.get("branch_id") or (l.get("branch_id") if l else None),
                    "date": str(r.get("date"))[:10],
                    "record_type": "EXCESS_PAYMENT",
                    "amount_paid": amt,
                    "expected_installment": repay_target,
                    "active_credit_settled": 0.0,
                    "excess_amount": surplus,
                    "remaining_balance_before": 0.0,
                    "remaining_balance_after": 0.0,
                    "notes": r.get("note") or "Dynamic in-period excess repayment"
                }
                payoff_records.append(syn_rec)

        # Dynamic capture of completed loans settled within the period (BR-DASH-005)
        existing_fp_loan_ids = {str(r.get("loan_id")) for r in payoff_records if str(r.get("record_type", "")).upper() in ["FULL_PAYOFF", "FULL_PAYOFF_WITH_EXCESS", "FULL_PAYOFF_AND_EXCESS"]}
        for l in loans_raw:
            st = str(l.get("status") or "").upper()
            lid_str = str(l.get("loan_id") or "")
            if st in ["COMPLETED", "CLOSED"] and lid_str and lid_str not in existing_fp_loan_ids:
                c_reps = [r for r in repayments_today if str(r.get("loan_id")) == lid_str]
                if c_reps:
                    cid_str = str(l.get("client_id") or "")
                    c_obj = clients_by_id_map.get(cid_str, {})
                    last_rep = sorted(c_reps, key=lambda x: str(x.get("date") or ""))[-1]
                    act_cred = float(l.get("active_credit") or l.get("loan_amount") or 0.0)
                    syn_fp = {
                        "id": f"syn-fp-{lid_str}",
                        "repayment_id": str(last_rep.get("id") or ""),
                        "loan_id": lid_str,
                        "client_id": cid_str,
                        "client_name": c_obj.get("name") or "Unknown",
                        "client_code": c_obj.get("client_code") or "Unknown",
                        "group_name": group_map.get(cid_str, "Individual"),
                        "loan_product": (l.get("loan_products") or {}).get("name") or "General",
                        "officer_id": l.get("officer_id"),
                        "branch_id": l.get("branch_id"),
                        "date": str(last_rep.get("date") or end_date_str)[:10],
                        "record_type": "FULL_PAYOFF",
                        "amount_paid": sum(float(r.get("amount_paid") or 0.0) for r in c_reps),
                        "expected_installment": float(l.get("loan_repay") or 0.0),
                        "active_credit_settled": act_cred,
                        "excess_amount": 0.0,
                        "remaining_balance_before": 0.0,
                        "remaining_balance_after": 0.0,
                        "notes": "Completed loan full settlement in period"
                    }
                    payoff_records.append(syn_fp)
                    existing_fp_loan_ids.add(lid_str)

        fp_recs = [r for r in payoff_records if str(r.get("record_type", "")).upper() in ["FULL_PAYOFF", "FULL_PAYOFF_WITH_EXCESS", "FULL_PAYOFF_AND_EXCESS"]]
        full_payments_count = len(fp_recs)
        full_payments_amt = sum(float(r.get("active_credit_settled") or r.get("amount_paid") or 0.0) for r in fp_recs)

        ep_recs = [r for r in payoff_records if float(r.get("excess_amount") or 0.0) > 0 or str(r.get("record_type", "")).upper() in ["EXCESS_PAYMENT", "FULL_PAYOFF_WITH_EXCESS", "FULL_PAYOFF_AND_EXCESS"]]
        excess_payments_count = len(ep_recs)
        excess_payments_amt = sum(float(r.get("excess_amount") or 0.0) for r in ep_recs)

        # Build Per-Loan and Per-Client Excess Payment Maps for the Detailed Client List
        ep_by_loan_id = {}
        ep_by_client_id = {}
        for r in ep_recs:
            lid_str = str(r.get("loan_id") or "")
            cid_str = str(r.get("client_id") or "")
            x_amt = float(r.get("excess_amount") or 0.0)
            if lid_str:
                ep_by_loan_id[lid_str] = ep_by_loan_id.get(lid_str, 0.0) + x_amt
            if cid_str:
                ep_by_client_id[cid_str] = ep_by_client_id.get(cid_str, 0.0) + x_amt

        # Build Itemized Payoff & Excess Audit DataFrame
        payoff_excess_rows = []
        for r in sorted(payoff_records, key=lambda x: str(x.get("date") or ""), reverse=True):
            r_type = str(r.get("record_type") or "").upper()
            if r_type == "FULL_PAYOFF_AND_EXCESS":
                type_lbl = "Full Payoff & Excess"
            elif r_type == "FULL_PAYOFF":
                type_lbl = "Full Payoff"
            elif r_type == "EXCESS_PAYMENT":
                type_lbl = "Excess Payment"
            else:
                type_lbl = r_type.title()

            p_dt = str(r.get("date") or "")[:10]
            payoff_excess_rows.append({
                "Date": p_dt,
                "Payment Date": p_dt,
                "Client Code": r.get("client_code") or "Unknown",
                "Client Name": r.get("client_name") or "Unknown",
                "Group": r.get("group_name") or "Individual",
                "Loan Product": r.get("loan_product") or "General",
                "Type": type_lbl,
                "Amount Paid": float(r.get("amount_paid") or 0.0),
                "Expected Installment": float(r.get("expected_installment") or 0.0),
                "Excess Amount": float(r.get("excess_amount") or 0.0),
                "Active Credit Settled": float(r.get("active_credit_settled") or 0.0),
                "Remaining Balance": float(r.get("remaining_balance_after") or 0.0),
                "Notes": r.get("notes") or "—"
            })
        payoff_excess_df = pd.DataFrame(payoff_excess_rows) if payoff_excess_rows else pd.DataFrame(
            columns=["Date", "Payment Date", "Client Code", "Client Name", "Group", "Loan Product", "Type", "Amount Paid", "Expected Installment", "Excess Amount", "Active Credit Settled", "Remaining Balance", "Notes"]
        )

        # Build Itemized Overdue Recovery Audit DataFrame (filtered symmetrically with active filters)
        overdue_recovery_rows = []
        recovery_records = list(prefetched_recoveries)
        if selected_branch and selected_branch != "All":
            b_id = None
            try: b_id = uow.loans._resolve_branch_id(selected_branch)
            except Exception: b_id = None
            if b_id:
                recovery_records = [r for r in recovery_records if str(r.get("branch_id") or "").lower() == str(b_id).lower()]
        if selected_officer and selected_officer != "All":
            o_id = None
            try: o_id = uow.loans._resolve_officer_id(selected_officer)
            except Exception: o_id = None
            if o_id:
                recovery_records = [r for r in recovery_records if str(r.get("officer_id") or "").lower() == str(o_id).lower()]
        if selected_product and selected_product != "All":
            recovery_records = [
                r for r in recovery_records
                if (r.get("loans", {}).get("loan_products", {}) or {}).get("name") == selected_product
            ]
        if selected_group and selected_group != "All":
            recovery_records = [
                r for r in recovery_records
                if group_map.get(str(r.get("client_id") or ""), "Individual") == selected_group
            ]

        for r in sorted(recovery_records, key=lambda x: str(x.get("recovery_timestamp") or x.get("recovery_date") or ""), reverse=True):
            r_type = str(r.get("recovery_type") or "").upper()
            type_lbl = "Full Recovery" if r_type == "FULL_RECOVERY" else "Partial Recovery"

            c_info = r.get("clients") or {}
            c_name = c_info.get("name") or "Unknown"
            c_code = c_info.get("client_code") or "Unknown"

            l_info = r.get("loans") or {}
            lp_info = l_info.get("loan_products") or {}
            prod_name = lp_info.get("name") or "General Loan"

            u_info = r.get("app_users") or {}
            officer_name = u_info.get("full_name") or u_info.get("username") or "Credit Officer"

            overdue_recovery_rows.append({
                "Date": str(r.get("recovery_date") or "")[:10],
                "Timestamp": str(r.get("recovery_timestamp") or "")[:19].replace("T", " "),
                "Client Code": c_code,
                "Client Name": c_name,
                "Loan Product": prod_name,
                "Type": type_lbl,
                "Overdue Before": float(r.get("overdue_before") or 0.0),
                "Recovered Amount": float(r.get("recovered_amount") or 0.0),
                "Overdue After": float(r.get("overdue_after") or 0.0),
                "Total Repayment": float(r.get("total_repayment_amount") or 0.0),
                "Officer": officer_name,
                "Notes": r.get("notes") or "—"
            })
        overdue_recovery_df = pd.DataFrame(overdue_recovery_rows) if overdue_recovery_rows else pd.DataFrame(
            columns=["Date", "Timestamp", "Client Code", "Client Name", "Loan Product", "Type", "Overdue Before", "Recovered Amount", "Overdue After", "Total Repayment", "Officer", "Notes"]
        )

        product_summary = {}
        client_rows = []

        active_loans_by_client = {}
        completed_loans_today_by_client = {}
        for l in loans_raw:
            if l.get("is_deleted"):
                continue
            st = str(l.get("status") or "").upper()
            cid_str = str(l.get("client_id") or "")
            lid_str = str(l.get("loan_id") or "")
            if st in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                active_loans_by_client.setdefault(cid_str, []).append(l)
            elif st in ["COMPLETED", "CLOSED"]:
                # Check if repayment was received for THIS specific loan in the selected period
                c_reps = [r for r in repayments_today if str(r.get("loan_id")) == lid_str]
                if c_reps:
                    completed_loans_today_by_client.setdefault(cid_str, []).append(l)

        # Pre-fetch loan schedules in chunked batches with full pagination so large portfolios do not truncate
        overdue_cutoff = min(end_date, branch_biz_date)
        from services.overdue_metrics_service import OverdueMetricsService
        from services.schedule_service import ScheduleService
        branch_closures = OverdueMetricsService._load_branch_closures(
            uow,
            branch_id=scope_branch_id,
            branch_ids=scope.assigned_branch_ids if scope.scope_level == "REGION" else None,
        )
        all_loan_ids = [str(l.get("loan_id")) for l in loans_raw if l.get("loan_id") and not l.get("is_deleted")]
        sched_paid_map = {}
        sched_has_map = set()
        sched_rows_by_lid: Dict[str, List[dict]] = {}
        if all_loan_ids:
            try:
                for idx in range(0, len(all_loan_ids), 50):
                    chunk = all_loan_ids[idx:idx + 50]
                    sched_q = (
                        uow.client.table("loan_schedule")
                        .select("id, loan_id, installment_number, due_date, total_due, paid_amount, status")
                        .in_("loan_id", chunk)
                        .order("installment_number")
                        .order("id")
                    )
                    for s_row in fetch_all_paginated(sched_q):
                        if not isinstance(s_row, dict):
                            continue
                        lid = str(s_row.get("loan_id"))
                        p_amt = float(s_row.get("paid_amount") or 0.0)
                        sched_has_map.add(lid)
                        sched_paid_map[lid] = sched_paid_map.get(lid, 0.0) + p_amt
                        sched_rows_by_lid.setdefault(lid, []).append(s_row)
            except Exception as ex_sched:
                logger.warning("Failed pre-fetching loan_schedule overdue arrears: %s", ex_sched)

        for c in clients_raw:
            cid = c.get("client_id") or c.get("id")
            cid_str = str(cid) if cid else ""
            c_name = c.get("name") or "N/A"
            c_code = c.get("client_code") or "N/A"
            cs_obj = c.get("client_statuses") or {}
            raw_c_status = cs_obj.get("name") if isinstance(cs_obj, dict) else (c.get("status") or "Registered")
            resolved_raw = resolved_client_status.get(cid_str, raw_c_status)
            c_lifecycle_status = STATUS_UUID_TO_NAME.get(resolved_raw, resolved_raw)
            
            group_name = group_map.get(cid_str, "Individual")
            c_savings = savings_map.get(cid_str, {}).get('bal', 0.0)

            loans_for_client = active_loans_by_client.get(cid_str, [])
            comp_loans_for_client = completed_loans_today_by_client.get(cid_str, [])
            
            if not loans_for_client and comp_loans_for_client:
                loans_for_client = comp_loans_for_client

            if not loans_for_client:
                client_rows.append({
                    "Client ID": cid_str,
                    "Client Code": c_code,
                    "Client Name": c_name,
                    "Group": group_name,
                    "Loan Product": "None",
                    "Loan Category": "None",
                    "Loan ID": None,
                    "Savings Balance": c_savings,
                    "Principal Loan": 0.0,
                    "Active Loan": 0.0,
                    "Outstanding Balance": 0.0,
                    "Fixed Repayment": 0.0,
                    "Total Paid": 0.0,
                    "Period Excess Paid": 0.0,
                    "Overdue Amount": 0.0,
                    "Missed Meetings": 0,
                    "Status": c_lifecycle_status,
                    "Lifecycle Status": c_lifecycle_status
                })
            else:
                sorted_loans = sorted(
                    loans_for_client,
                    key=lambda item: 1 if bool(item.get('is_asset') or 'asset' in str(item.get('product_category') or (item.get('loan_products') or {}).get('name') or '').lower()) else 0
                )
                for l_idx, l in enumerate(sorted_loans):
                    is_asset_l = bool(l.get('is_asset') or 'asset' in str(l.get('product_category') or (l.get('loan_products') or {}).get('name') or '').lower())
                    if l_idx == 0:
                        row_code = c_code
                        row_name = c_name
                        row_savings = c_savings
                    else:
                        suffix = "-ASSET" if is_asset_l else f"-L{l_idx+1}"
                        row_code = f"{c_code}{suffix}"
                        row_name = f"{c_name} ({'ASSET' if is_asset_l else f'LOAN {l_idx+1}'})"
                        row_savings = 0.0

                    act_cred = float(l.get("active_credit") or 0.0)
                    repay_fixed = float(l.get("loan_repay") or 0.0)
                    disbursed = float(l.get("loan_amount") or 0.0)
                    tot_due_base = float(l.get("total_due") if l.get("total_due") is not None else act_cred)
                    pre_paid = max(0.0, act_cred - tot_due_base)
                    
                    loan_id = str(l.get("loan_id")) if l.get("loan_id") else None
                    sch_paid_val = sched_paid_map.get(loan_id, 0.0) if loan_id else 0.0
                    rep_paid_val = lifetime_repayments_map.get(loan_id, 0.0) if loan_id else 0.0
                    tot_paid_loan = max(sch_paid_val, rep_paid_val)

                    outstanding_bal = max(0.0, tot_due_base - tot_paid_loan)
                    tot_paid_lifetime = pre_paid + tot_paid_loan

                    prod_info = l.get("loan_products") or {}
                    prod_name = prod_info.get("name") or l.get("product_category") or ("Asset Loan" if is_asset_l else "Unknown")

                    if str(l.get("status") or "").upper() in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                        if prod_name not in product_summary:
                            product_summary[prod_name] = {"active_credit": 0.0, "loan_balance": 0.0, "count": 0}
                        product_summary[prod_name]["active_credit"] += act_cred
                        product_summary[prod_name]["loan_balance"] += outstanding_bal
                        product_summary[prod_name]["count"] += 1

                    # Schedule & maturity due date check for canonical overdue arrears & PAR%
                    exp_end = l.get("expected_end_date") or l.get("end_date")
                    is_maturity_past_due = False
                    if exp_end:
                        try:
                            exp_date = date.fromisoformat(str(exp_end)[:10])
                            if exp_date < overdue_cutoff and outstanding_bal > 0:
                                is_maturity_past_due = True
                        except Exception:
                            pass

                    g_mday_l = group_mday_map.get(group_name) or l.get("meeting_day") or "Daily"
                    is_comp_loan_pre = str(l.get("status") or "").upper() in ["COMPLETED", "CLOSED"] or outstanding_bal <= 0.0
                    sched_arrears = 0.0
                    missed_meetings_cnt = 0
                    if not is_comp_loan_pre and loan_id:
                        bd_l = ScheduleService.get_loan_due_breakdown(
                            uow=uow,
                            loan_id=loan_id,
                            evaluation_date=overdue_cutoff,
                            client_id=cid_str,
                            loan_data=l,
                            schedule_rows=sched_rows_by_lid.get(loan_id, []),
                            meeting_day_str=g_mday_l,
                            total_paid_sch=tot_paid_loan,
                            branch_closures=branch_closures,
                        )
                        sched_arrears = min(outstanding_bal, float(bd_l.get("overdue_arrears") or 0.0))
                        missed_meetings_cnt = int(bd_l.get("missed_installments_count") or 0)
                    loan_overdue_amt = outstanding_bal if is_maturity_past_due else sched_arrears

                    # Check period expected for this loan
                    p_name_l = prod_name.lower()
                    is_daily_l = "daily" in p_name_l or "60" in p_name_l or "120" in p_name_l
                    l_start_str = str(l.get("start_date") or "")[:10]
                    l_start_d = date.fromisoformat(l_start_str) if l_start_str else start_date
                    eff_s = max(start_date, l_start_d)
                    occ_l = PortfolioService._count_meeting_occurrences(eff_s, end_date, g_mday_l, is_daily_l)
                    exp_in_period_l = repay_fixed * occ_l

                    # Repayments in period for this specific loan
                    c_reps_l = [r for r in repayments_today if str(r.get("loan_id")) == loan_id] if loan_id else []
                    paid_period_l = sum(float(r.get("amount_paid") or 0.0) for r in c_reps_l)

                    disb_dt_str = str(l.get("disbursement_date") or l.get("date") or "")[:10]
                    start_dt_str = str(l.get("start_date") or "")[:10]
                    target_dt_str = end_date.isoformat()
                    is_legacy = bool((l.get("extra_fields") or {}).get("is_legacy", False))
                    is_disbursed_today = (disb_dt_str == target_dt_str) and not is_legacy
                    is_future_start = bool(start_dt_str and start_dt_str > target_dt_str)

                    # Overdue arrears & PAR% accumulate independently of partial period payments
                    is_comp_loan = str(l.get("status") or "").upper() in ["COMPLETED", "CLOSED"] or outstanding_bal <= 0.0
                    is_past_due = (not is_comp_loan) and (loan_overdue_amt > 0.01)
                    if is_past_due:
                        overdue_count += 1
                        overdue_amt += loan_overdue_amt

                    # Status label assignment for UI
                    client_excess = ep_by_loan_id.get(loan_id, ep_by_client_id.get(cid_str, 0.0))
                    if is_comp_loan:
                        status_str = "Completed (Paid Off)" if paid_period_l > 0 else "Completed"
                    elif is_past_due:
                        status_str = "Overdue"
                    elif client_excess > 0:
                        status_str = "Excess Paid"
                    elif paid_period_l > 0:
                        if exp_in_period_l > 0 and paid_period_l > exp_in_period_l:
                            status_str = "Excess Paid"
                        else:
                            status_str = "Active Loan"
                    elif is_disbursed_today or is_future_start:
                        status_str = "Active Loan (New)"
                    else:
                        status_str = "Active Loan"

                    prod_cat_val = "None"
                    p_low = prod_name.lower()
                    if "12 week" in p_low or "12w" in p_low:
                        prod_cat_val = "12-Week Loans"
                    elif "24 week" in p_low or "24w" in p_low:
                        prod_cat_val = "24-Week Loans"
                    elif "daily" in p_low or "60" in p_low or "120" in p_low:
                        prod_cat_val = "Daily Loans"
                    elif "month" in p_low:
                        prod_cat_val = "Monthly Loans"
                    elif "asset" in p_low or is_asset_l:
                        prod_cat_val = "Asset Loans"
                    else:
                        prod_cat_val = "Other Loans"

                    eff_active_loan = 0.0 if (is_comp_loan or outstanding_bal <= 0) else act_cred
                    eff_fixed_repay = 0.0 if (is_comp_loan or outstanding_bal <= 0) else repay_fixed

                    client_rows.append({
                        "Client ID": cid_str,
                        "Client Code": row_code,
                        "Client Name": row_name,
                        "Group": group_name,
                        "Loan Product": prod_name,
                        "Loan Category": prod_cat_val,
                        "Loan ID": loan_id,
                        "Savings Balance": row_savings,
                        "Principal Loan": disbursed,
                        "Active Loan": eff_active_loan,
                        "Outstanding Balance": outstanding_bal,
                        "Fixed Repayment": eff_fixed_repay,
                        "Total Paid": tot_paid_lifetime,
                        "Period Excess Paid": client_excess,
                        "Overdue Amount": round(loan_overdue_amt, 2),
                        "Missed Meetings": int(missed_meetings_cnt if not is_comp_loan else 0),
                        "Status": status_str,
                        "Lifecycle Status": c_lifecycle_status
                    })

        client_rows.sort(key=lambda r: str(r.get("Client Code") or ""))
        detailed_client_df = pd.DataFrame(client_rows) if client_rows else pd.DataFrame(columns=["Client ID", "Client Code", "Client Name", "Group", "Loan Product", "Loan Category", "Loan ID", "Savings Balance", "Principal Loan", "Active Loan", "Outstanding Balance", "Fixed Repayment", "Total Paid", "Period Excess Paid", "Overdue Amount", "Missed Meetings", "Status", "Lifecycle Status"])
        raw_client_codes = sorted(list(set([r["Client Code"] for r in client_rows if r.get("Client Code") and str(r.get("Client Code")).strip() not in ["", "N/A", "None"]]))) if client_rows else []
        
        # 1. Build Group Summary DataFrame
        if not detailed_client_df.empty:
            group_df = detailed_client_df.groupby("Group").agg(
                Clients=("Client ID", "nunique"),
                Savings_Balance=("Savings Balance", "sum"),
                Active_Loan=("Active Loan", "sum"),
                Outstanding_Balance=("Outstanding Balance", "sum"),
                Fixed_Repayment=("Fixed Repayment", "sum"),
                Total_Paid=("Total Paid", "sum")
            ).reset_index()
            # BR-SAV-003: Include communal group savings in Total Savings Balance for each group
            group_df["Total Savings Balance"] = group_df.apply(
                lambda row: float(row["Savings_Balance"]) + float(group_savings_bal_map.get(str(row["Group"]), 0.0)),
                axis=1
            )
            group_df = group_df[["Group", "Clients", "Total Savings Balance", "Active_Loan", "Outstanding_Balance", "Fixed_Repayment", "Total_Paid"]]
            group_df.columns = ["Group Name", "Total Clients", "Total Savings Balance", "Total Active Loan", "Total Outstanding Balance", "Total Fixed Repayment", "Total Paid"]
        else:
            group_df = pd.DataFrame(columns=["Group Name", "Total Clients", "Total Savings Balance", "Total Active Loan", "Total Outstanding Balance", "Total Fixed Repayment", "Total Paid"])

        # 2. Build Category Intelligence Summary
        category_summary = {
            "12_week": {
                "title": "12-Week Loans",
                "badge": "Weekly 12W",
                "cash_count": 0,
                "asset_count": 0,
                "total_count": 0,
                "active_credit": 0.0,
                "outstanding_balance": 0.0,
                "total_paid": 0.0
            },
            "24_week": {
                "title": "24-Week Loans",
                "badge": "Weekly 24W",
                "cash_count": 0,
                "asset_count": 0,
                "total_count": 0,
                "active_credit": 0.0,
                "outstanding_balance": 0.0,
                "total_paid": 0.0
            },
            "daily": {
                "title": "Daily Loans (60D / 120D)",
                "badge": "Daily",
                "cash_count": 0,
                "asset_count": 0,
                "total_count": 0,
                "active_credit": 0.0,
                "outstanding_balance": 0.0,
                "total_paid": 0.0
            },
            "monthly": {
                "title": "Monthly Loans",
                "badge": "Monthly",
                "cash_count": 0,
                "asset_count": 0,
                "total_count": 0,
                "active_credit": 0.0,
                "outstanding_balance": 0.0,
                "total_paid": 0.0
            },
            "asset_all": {
                "title": "Asset Loans (All)",
                "badge": "Asset Loans",
                "total_count": 0,
                "active_credit": 0.0,
                "outstanding_balance": 0.0,
                "total_paid": 0.0
            }
        }

        # 3. Build Group-by-Product Matrix Breakdown
        group_matrix_map = {}
        all_known_groups = sorted(list(set([r["Group"] for r in client_rows if r.get("Group")]))) if client_rows else []
        for g_name in all_known_groups:
            group_matrix_map[g_name] = {
                "Group Name": g_name,
                "Meeting Day": group_mday_map.get(g_name, "N/A"),
                "12W Cash": 0,
                "12W Asset": 0,
                "24W Cash": 0,
                "24W Asset": 0,
                "Daily": 0,
                "Monthly": 0,
                "Total Active Loans": 0,
                "Total Active Credit": 0.0,
                "Total Outstanding Balance": 0.0,
            }

        for r in client_rows:
            p_val = str(r.get("Loan Product", "")).strip()
            p_low = p_val.lower()
            ac_val = float(r.get("Active Loan") or 0.0)
            ob_val = float(r.get("Outstanding Balance") or 0.0)
            tp_val = float(r.get("Total Paid") or 0.0)
            g_name = r.get("Group", "Individual")
            
            # Check if active loan
            is_active_loan = (ac_val > 0 and ob_val > 0)
            if is_active_loan:
                # Group matrix
                if g_name not in group_matrix_map:
                    group_matrix_map[g_name] = {
                        "Group Name": g_name,
                        "Meeting Day": group_mday_map.get(g_name, "N/A"),
                        "12W Cash": 0, "12W Asset": 0, "24W Cash": 0, "24W Asset": 0, "Daily": 0, "Monthly": 0,
                        "Total Active Loans": 0, "Total Active Credit": 0.0, "Total Outstanding Balance": 0.0,
                    }
                gm = group_matrix_map[g_name]
                gm["Total Active Loans"] += 1
                gm["Total Active Credit"] += ac_val
                gm["Total Outstanding Balance"] += ob_val

                # Category & Matrix Classification
                is_asset = "asset" in p_low
                if is_asset:
                    category_summary["asset_all"]["total_count"] += 1
                    category_summary["asset_all"]["active_credit"] += ac_val
                    category_summary["asset_all"]["outstanding_balance"] += ob_val
                    category_summary["asset_all"]["total_paid"] += tp_val

                if "12 week" in p_low or "12w" in p_low:
                    category_summary["12_week"]["total_count"] += 1
                    category_summary["12_week"]["active_credit"] += ac_val
                    category_summary["12_week"]["outstanding_balance"] += ob_val
                    category_summary["12_week"]["total_paid"] += tp_val
                    if is_asset:
                        category_summary["12_week"]["asset_count"] += 1
                        gm["12W Asset"] += 1
                    else:
                        category_summary["12_week"]["cash_count"] += 1
                        gm["12W Cash"] += 1
                elif "24 week" in p_low or "24w" in p_low:
                    category_summary["24_week"]["total_count"] += 1
                    category_summary["24_week"]["active_credit"] += ac_val
                    category_summary["24_week"]["outstanding_balance"] += ob_val
                    category_summary["24_week"]["total_paid"] += tp_val
                    if is_asset:
                        category_summary["24_week"]["asset_count"] += 1
                        gm["24W Asset"] += 1
                    else:
                        category_summary["24_week"]["cash_count"] += 1
                        gm["24W Cash"] += 1
                elif "daily" in p_low or "60" in p_low or "120" in p_low:
                    category_summary["daily"]["total_count"] += 1
                    category_summary["daily"]["active_credit"] += ac_val
                    category_summary["daily"]["outstanding_balance"] += ob_val
                    category_summary["daily"]["total_paid"] += tp_val
                    gm["Daily"] += 1
                    if is_asset:
                        category_summary["daily"]["asset_count"] += 1
                    else:
                        category_summary["daily"]["cash_count"] += 1
                elif "month" in p_low:
                    category_summary["monthly"]["total_count"] += 1
                    category_summary["monthly"]["active_credit"] += ac_val
                    category_summary["monthly"]["outstanding_balance"] += ob_val
                    category_summary["monthly"]["total_paid"] += tp_val
                    gm["Monthly"] += 1
                    if is_asset:
                        category_summary["monthly"]["asset_count"] += 1
                    else:
                        category_summary["monthly"]["cash_count"] += 1

        # Build group_matrix_df
        matrix_rows = list(group_matrix_map.values())
        matrix_rows.sort(key=lambda x: (x["Total Active Loans"], x["Total Active Credit"]), reverse=True)
        group_matrix_df = pd.DataFrame(matrix_rows) if matrix_rows else pd.DataFrame(columns=["Group Name", "Meeting Day", "12W Cash", "12W Asset", "24W Cash", "24W Asset", "Daily", "Monthly", "Total Active Loans", "Total Active Credit", "Total Outstanding Balance"])

        expected_repay_clients = sum(1 for loans in active_loans_by_client.values() if any(float(l.get("loan_repay") or 0.0) > 0 for l in loans))
        paying_clients_count = len(set(str(r.get("client_id")) for r in repayments_today if float(r.get("amount_paid") or 0.0) > 0))
        outstanding_clients_count = len(set(r["Client ID"] for r in client_rows if float(r.get("Outstanding Balance", 0.0)) > 0))
        par_pct = round((overdue_amt / total_active_credit * 100.0), 2) if total_active_credit > 0 else 0.0

        return {
            "summary": {
                "total_clients": total_clients_count,
                "total_registered_clients": total_clients_count,
                "registered_clients": registered_clients_count,
                "active_clients": active_clients_count,
                "completed_clients": completed_clients_count,
                "pending_loan_clients": pending_loan_clients_count,
                "dormant_clients": dormant_clients_count,
                "closed_clients": closed_clients_count,
                "suspended_clients": suspended_clients_count,
                "savings_only_clients": savings_only_clients_count,
                "defaulters": defaulters_count,
                "total_active_credit": total_active_credit,
                "total_expected_repayment": total_expected_repayment,
                "total_outstanding_balance": total_outstanding_balance,
                "total_savings_deposit": total_savings_deposit,
                "total_savings_withdrawal": total_savings_withdrawal,
                "total_savings_balance": total_savings_balance,
                "period_savings_deposit": period_savings_deposit,
                "period_savings_withdrawal": period_savings_withdrawal,
                "period_net_savings": period_net_savings,
                "period_savings_dep_clients": period_savings_dep_clients,
                "period_savings_wd_clients": period_savings_wd_clients,
                "total_savings_clients": total_savings_clients,
                "active_loans_count": active_loans_count,
                "expected_repay_clients": expected_repay_clients,
                "paying_clients_count": paying_clients_count,
                "outstanding_clients_count": outstanding_clients_count,
                "total_actual_collection": today_collection,
                "today_collection": today_collection,
                "this_week_collection": this_week_collection,
                "this_month_collection": this_month_collection,
                "full_payments": {"count": full_payments_count, "amount": full_payments_amt},
                "excess_payments": {"count": excess_payments_count, "amount": excess_payments_amt},
                "overdue": {"count": overdue_count, "amount": overdue_amt},
                "total_overdue_recovered": round(sum(float(r.get("recovered_amount") or 0.0) for r in recovery_records), 2),
                "overdue_recovery_count": len(recovery_records),
                "full_recoveries_count": sum(1 for r in recovery_records if str(r.get("recovery_type") or "").upper() == "FULL_RECOVERY"),
                "par": f"{par_pct}%",
                "product_summary": product_summary,
                "category_summary": category_summary,
                "disbursement_summary": disbursement_summary
            },
            "category_summary": category_summary,
            "group_matrix": group_matrix_df,
            "group_table": group_df,
            "client_table": detailed_client_df,
            "client_codes": raw_client_codes,
            "client_lookup": {r["Client Code"]: f"{r['Client Code']} — {r.get('Client Name', '')} ({r.get('Group', 'Individual')})" for r in client_rows if r.get("Client Code")},
            "payoff_excess_records": payoff_records,
            "payoff_excess_table": payoff_excess_df,
            "overdue_recovery_records": recovery_records,
            "overdue_recovery_table": overdue_recovery_df
        }

    @staticmethod
    def get_client_360_drilldown(
        uow: UnitOfWork,
        client_id: str,
        scope: RBACScope
    ) -> Dict[str, Any]:
        """
        Fetches 360° authorized client drill-down across 6 dimensions:
        Customer Info, Loan History, Repayment History, Savings History, Collection History, Audit History.
        """
        info = {}
        loans = []
        repayments = []
        savings = []
        collections = []
        audit_records = []

        # 1. Customer Info (supports client_code, -ASSET / -L<n> virtual row suffix, UUID, or nickname)
        raw_lookup = str(client_id or "").strip()
        client_select = "*, groups!clients_group_id_fkey(name)"
        try:
            base_lookup = re.sub(r"-(ASSET|L\d+)$", "", raw_lookup, flags=re.IGNORECASE)
            res = uow.client.table("clients").select(client_select).eq("client_code", raw_lookup).execute()
            if (not res or not res.data) and base_lookup and base_lookup != raw_lookup:
                res = uow.client.table("clients").select(client_select).eq("client_code", base_lookup).execute()
            if not res or not res.data:
                candidate = base_lookup or raw_lookup
                is_uuid = False
                try:
                    uuid.UUID(candidate)
                    is_uuid = True
                except ValueError:
                    is_uuid = False
                if is_uuid:
                    try:
                        res = uow.client.table("clients").select(client_select).eq("client_id", candidate).execute()
                    except Exception as exc:
                        logger.warning("Client 360 lookup by client_id failed for '%s': %s", raw_lookup, exc)
                        res = None
            if not res or not res.data:
                res = uow.client.table("clients").select(client_select).eq("nickname", base_lookup or raw_lookup).execute()

            info = res.data[0] if (res and res.data) else {}
        except Exception as exc:
            logger.warning("Client 360 lookup failed for '%s': %s", raw_lookup, exc)
            info = {}

        if not info:
            return {
                "customer_info": {},
                "loan_history": pd.DataFrame(),
                "repayment_history": pd.DataFrame(),
                "savings_history": pd.DataFrame(),
                "collection_history": pd.DataFrame(),
                "loan_schedule": pd.DataFrame(),
                "audit_history": pd.DataFrame(),
            }

        actual_cid = info.get("client_id") or info.get("id") or client_id

        # Resolve officer and branch names for client profile
        b_id = info.get("branch_id")
        o_id = info.get("officer_id")
        branch_name = "Unassigned"
        officer_name = "Unassigned"
        if b_id:
            try:
                b_res = uow.client.table("branches").select("name").eq("branch_id", b_id).execute()
                if b_res.data:
                    branch_name = b_res.data[0].get("name") or branch_name
            except Exception:
                pass
        if o_id:
            try:
                u_res = uow.client.table("app_users").select("full_name, username").eq("id", o_id).execute()
                if u_res.data:
                    officer_name = u_res.data[0].get("full_name") or u_res.data[0].get("username") or officer_name
            except Exception:
                pass
        info["branch_name"] = branch_name
        info["officer_name"] = officer_name

        # 2. Loan History
        try:
            res = uow.client.table("loans").select("*, loan_products(name)").eq("client_id", actual_cid).order("created_at", desc=True).execute()
            loans = res.data or []
        except Exception:
            loans = []

        # 3. Repayment History
        try:
            res = uow.client.table("repayments").select("*").eq("client_id", actual_cid).order("date", desc=True).execute()
            repayments = res.data or []
        except Exception:
            repayments = []

        # 4. Savings History
        try:
            res = uow.client.table("individual_savings").select("*").eq("client_id", actual_cid).order("posting_date", desc=True).execute()
            savings = res.data or []
        except Exception:
            savings = []

        # 5. Collection History
        try:
            collections = []
            cp = getattr(uow, 'collection_performance', None)
            if cp and hasattr(cp, 'find_by_client'):
                collections = cp.find_by_client(actual_cid)
            if not collections and hasattr(uow, 'audit_view') and hasattr(uow.audit_view, 'get_collection_performance'):
                collections = uow.audit_view.get_collection_performance(client_id=str(actual_cid), limit=500)
            if not collections and repayments:
                for r in repayments:
                    paid = float(r.get("amount_paid") or 0.0)
                    expected = float(r.get("expected_amount") or 0.0)
                    status = r.get("payment_status")
                    if not status or str(status).upper() not in ["PAID", "PART_PAYMENT", "NOT_PAID"]:
                        if expected > 0:
                            status = "PAID" if paid >= expected else ("PART_PAYMENT" if paid > 0 else "NOT_PAID")
                        else:
                            status = "PAID" if paid > 0 else "NOT_PAID"
                    m_date = str(r.get("date") or r.get("created_at") or "")[:10]
                    collections.append({
                        "id": r.get("id"),
                        "client_id": r.get("client_id"),
                        "loan_id": r.get("loan_id"),
                        "officer_id": r.get("officer_id") or o_id,
                        "branch_id": r.get("branch_id") or b_id,
                        "officer_name": officer_name,
                        "meeting_date": m_date,
                        "date": m_date,
                        "expected_amount": expected,
                        "amount_paid": paid,
                        "collected_amount": paid,
                        "status": status,
                        "remarks": r.get("note") or r.get("transaction_type") or "Meeting repayment",
                        "created_at": r.get("created_at")
                    })
        except Exception:
            collections = []

        # 6. Audit History (query audit_logs via record_id across client, loans, savings, and repayments)
        try:
            rec_id_pool = [str(actual_cid)]
            rec_id_pool.extend(str(l.get("loan_id")) for l in loans if l.get("loan_id"))
            rec_id_pool.extend(str(s.get("id")) for s in savings[:50] if s.get("id"))
            rec_id_pool.extend(str(r.get("id")) for r in repayments[:50] if r.get("id"))
            unique_rec_ids = list(dict.fromkeys(rid for rid in rec_id_pool if rid))

            raw_audit_map = {}
            for idx in range(0, len(unique_rec_ids), 50):
                chunk = unique_rec_ids[idx:idx + 50]
                res_aud = (
                    uow.client.table("audit_logs")
                    .select("*")
                    .in_("record_id", chunk)
                    .order("created_at", desc=True)
                    .limit(50)
                    .execute()
                )
                for row in (res_aud.data or []):
                    aid = str(row.get("id") or f"{row.get('created_at')}-{row.get('record_id')}")
                    raw_audit_map[aid] = row

            raw_audit_list = sorted(
                raw_audit_map.values(),
                key=lambda x: str(x.get("created_at") or ""),
                reverse=True,
            )[:50]

            actor_uids = sorted({str(r.get("user_id")) for r in raw_audit_list if r.get("user_id")})
            actor_name_map = {}
            if actor_uids:
                try:
                    u_aud_res = uow.client.table("app_users").select("id, full_name, username").in_("id", actor_uids).execute()
                    for au in (u_aud_res.data or []):
                        actor_name_map[str(au.get("id"))] = au.get("full_name") or au.get("username") or "System"
                except Exception:
                    pass

            audit_records = []
            for r in raw_audit_list:
                rec_copy = dict(r)
                uid_s = str(r.get("user_id") or "")
                if uid_s and uid_s in actor_name_map:
                    rec_copy["performed_by"] = actor_name_map[uid_s]
                if not rec_copy.get("details") and rec_copy.get("description"):
                    rec_copy["details"] = rec_copy.get("description")
                audit_records.append(rec_copy)
        except Exception:
            audit_records = []

        # 7. Loan Schedule History (installments for active and past loans)
        loan_schedule_rows = []
        try:
            client_loan_ids = list(dict.fromkeys(str(l.get("loan_id")) for l in loans if l.get("loan_id")))
            for idx in range(0, len(client_loan_ids), 50):
                chunk = client_loan_ids[idx:idx + 50]
                res_ls = (
                    uow.client.table("loan_schedule")
                    .select("*")
                    .in_("loan_id", chunk)
                    .order("due_date", desc=False)
                    .execute()
                )
                loan_schedule_rows.extend(res_ls.data or [])
        except Exception:
            loan_schedule_rows = []

        credit_history = {}
        overdue_recovery_history = []
        try:
            from services.client_risk_rating_service import ClientRiskRatingService
            credit_history = ClientRiskRatingService.compute_permanent_credit_history(uow, str(actual_cid))
        except Exception:
            credit_history = {}
        try:
            overdue_recovery_history = [
                r for r in fetch_all_paginated(
                    uow.client.table("loan_overdue_recovery_records")
                    .select("id, loan_id, repayment_id, recovery_date, recovery_timestamp, recovered_amount, overdue_before, overdue_after, total_repayment_amount, recovery_type, notes")
                    .eq("client_id", str(actual_cid))
                    .order("recovery_date", desc=True)
                )
                if isinstance(r, dict)
            ]
        except Exception:
            overdue_recovery_history = []

        return {
            "customer_info": info,
            "loan_history": pd.DataFrame(loans) if loans else pd.DataFrame(),
            "repayment_history": pd.DataFrame(repayments) if repayments else pd.DataFrame(),
            "savings_history": pd.DataFrame(savings) if savings else pd.DataFrame(),
            "collection_history": pd.DataFrame(collections) if collections else pd.DataFrame(),
            "loan_schedule": pd.DataFrame(loan_schedule_rows) if loan_schedule_rows else pd.DataFrame(),
            "audit_history": pd.DataFrame(audit_records) if audit_records else pd.DataFrame(),
            "credit_history": credit_history,
            "overdue_recovery_history": overdue_recovery_history,
        }
