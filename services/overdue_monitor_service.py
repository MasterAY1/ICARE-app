"""
services/overdue_monitor_service.py
Hierarchical 4-Tier Overdue & Recovery Monitor Engine.

Strict Role Granularity & Privacy Contract:
- CO (`CLIENT`): Own assigned clients & loans carrying overdues, past defaults, or period recoveries,
  with one-tap recovery metadata (next due date, missed installments, days overdue, historical default count).
- Branch Manager (`BRANCH_OFFICER_CLIENT`): Assigned branch totals -> officers -> nested clients.
- Area Manager (`BRANCH_OFFICER`): Assigned supervisory branches -> officers ONLY. Zero client rows or PII.
- Admin / Director / Auditor / Account Manager (`INSTITUTION_BRANCH_OFFICER`): All 25+ operational branches ->
  officers carrying overdues/recoveries ONLY. Zero client rows or PII.
"""
from collections import defaultdict
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Tuple

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import UnitOfWork
from models.user import CurrentUser
from services.institution_performance_service import InstitutionPerformanceService
from services.overdue_metrics_service import OverdueMetricsService
from services.rbac_scope_service import RBACScopeService, UnknownRoleError
from services.schedule_service import ScheduleService


class OverdueMonitorService:
    """Computes strictly scoped 4-tier Overdue & Recovery Monitor projections."""

    DEFAULTER_STATUS_ID = "11111111-1111-1111-1111-111111110009"

    @classmethod
    def _resolve_scope_for_user(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        all_branches_by_id: Dict[str, dict],
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        try:
            norm_role = RBACScopeService.normalize_role(getattr(current_user, "role", None))
        except UnknownRoleError as exc:
            raise PermissionError(f"Unrecognized role: {exc}")

        req_bid = branch_id.strip() if branch_id and branch_id.strip() not in ("", "all", "null", "None") else None
        req_oid = officer_id.strip() if officer_id and officer_id.strip() not in ("", "all", "null", "None") else None

        if norm_role == "CO":
            own_bid = str(getattr(current_user, "branch_id", "") or "").strip()
            own_oid = str(getattr(current_user, "id", "") or "").strip()
            if not own_bid or not own_oid:
                raise PermissionError("Credit Officer profile lacks assigned branch or officer scope.")
            if req_bid and req_bid != own_bid:
                raise PermissionError("Forbidden: Credit Officers cannot view another branch's overdue monitor.")
            if req_oid and req_oid != own_oid:
                raise PermissionError("Forbidden: Credit Officers cannot view another officer's overdue clients.")
            return {
                "role": norm_role,
                "granularity": "CLIENT",
                "client_details_included": True,
                "scoped_branch_ids": [own_bid],
                "scoped_officer_id": own_oid,
            }

        if norm_role == "Branch Manager":
            own_bid = str(getattr(current_user, "branch_id", "") or "").strip()
            if not own_bid:
                raise PermissionError("Branch Manager profile lacks assigned branch scope.")
            if req_bid and req_bid != own_bid:
                raise PermissionError("Forbidden: Branch Managers cannot view another branch's overdue monitor.")
            return {
                "role": norm_role,
                "granularity": "BRANCH_OFFICER_CLIENT",
                "client_details_included": True,
                "scoped_branch_ids": [own_bid],
                "scoped_officer_id": req_oid,
            }

        if norm_role == "Area Manager":
            assigned_ids = [
                str(b).strip()
                for b in (getattr(current_user, "assigned_branch_ids", None) or [])
                if str(b).strip()
            ]
            if not assigned_ids and getattr(current_user, "org_scope", "") == "BRANCH":
                fallback_bid = str(getattr(current_user, "branch_id", "") or "").strip()
                if fallback_bid:
                    assigned_ids = [fallback_bid]
            if all_branches_by_id:
                assigned_ids = [bid for bid in assigned_ids if bid in all_branches_by_id]
            if not assigned_ids:
                raise PermissionError("Area Manager has no assigned operational branches.")
            if req_bid:
                if req_bid not in assigned_ids:
                    raise PermissionError("Forbidden: Requested branch is outside your supervisory area.")
                scoped_bids = [req_bid]
            else:
                scoped_bids = assigned_ids
            return {
                "role": norm_role,
                "granularity": "BRANCH_OFFICER",
                "client_details_included": False,
                "scoped_branch_ids": scoped_bids,
                "scoped_officer_id": req_oid,
            }

        if norm_role in ("Admin", "Director", "Auditor", "Account Manager"):
            all_ids = list(all_branches_by_id.keys())
            if req_bid:
                if all_branches_by_id and req_bid not in all_branches_by_id:
                    raise PermissionError("Requested branch is inactive or non-operational.")
                scoped_bids = [req_bid]
            else:
                scoped_bids = all_ids
            return {
                "role": norm_role,
                "granularity": "INSTITUTION_BRANCH_OFFICER",
                "client_details_included": False,
                "scoped_branch_ids": scoped_bids,
                "scoped_officer_id": req_oid,
            }

        raise PermissionError(f"Role '{current_user.role}' is not authorized to access the Overdue Monitor.")

    @staticmethod
    def _matches_filter(item: dict, filter_status: str, is_client: bool = False) -> bool:
        ov_amt = float(item.get("overdue_amount") or 0.0)
        rec_amt = float(item.get("period_recovered_amount" if is_client else "overdue_recovered") or 0.0)
        rec_cnt = int(item.get("recovery_events_count") or 0)
        def_cnt = 1 if (item.get("is_defaulter") or str(item.get("loan_status") or "").upper() == "DEFAULTER") else int(item.get("defaulters_count") or 0)
        hist_cnt = int(item.get("historical_default_count") or 0)

        if filter_status == "overdue_only":
            return ov_amt > 0.01 or def_cnt > 0
        if filter_status == "recovered":
            return rec_amt > 0.01 or rec_cnt > 0
        if filter_status == "defaulters":
            return def_cnt > 0
        if is_client:
            return ov_amt > 0.01 or def_cnt > 0 or rec_amt > 0.01 or hist_cnt > 0
        return True

    @classmethod
    def _load_scoped_officers(
        cls,
        uow: UnitOfWork,
        scoped_branch_ids: List[str],
    ) -> Tuple[Dict[str, dict], Dict[str, str]]:
        """Resolves active Credit Officers via user_roles -> roles!inner(name) and user display names."""
        officers_by_id: Dict[str, dict] = {}
        user_name_by_id: Dict[str, str] = {}
        scoped_set = set(scoped_branch_ids)

        try:
            q_roles = (
                uow.client.table("user_roles")
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)")
            )
            co_roles_set = {"CO", "CREDIT OFFICER", "OFFICER"}

            for r in fetch_all_paginated(q_roles):
                if not isinstance(r, dict):
                    continue
                role_obj = r.get("roles") or {}
                rname = str(role_obj.get("name") or "").strip().upper()
                if rname and rname not in co_roles_set:
                    continue
                u = r.get("app_users") or {}
                if not isinstance(u, dict) or u.get("is_active", True) is False:
                    continue
                uid = str(u.get("id") or "").strip()
                ubid = str(u.get("branch_id") or "").strip()
                if scoped_set and ubid and ubid not in scoped_set:
                    continue
                if uid and uid not in officers_by_id:
                    display_name = str(u.get("full_name") or u.get("username") or "Credit Officer").strip()
                    officers_by_id[uid] = {
                        "officer_id": uid,
                        "officer_name": display_name,
                        "officer_username": str(u.get("username") or "").strip(),
                        "branch_id": ubid,
                    }
                    user_name_by_id[uid] = display_name
        except Exception:
            pass

        # Ensure any historical officer referenced on open loans also resolves a readable name
        try:
            q_users = uow.client.table("app_users").select("id, username, full_name, branch_id")
            if len(scoped_branch_ids) == 1:
                q_users = q_users.eq("branch_id", scoped_branch_ids[0])
            elif scoped_branch_ids:
                q_users = q_users.in_("branch_id", scoped_branch_ids)
            for u in fetch_all_paginated(q_users):
                if not isinstance(u, dict):
                    continue
                uid = str(u.get("id") or "").strip()
                if uid and uid not in user_name_by_id:
                    user_name_by_id[uid] = str(u.get("full_name") or u.get("username") or "Officer").strip()
        except Exception:
            pass

        return officers_by_id, user_name_by_id

    @classmethod
    def get_monitor_overview(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        period: str = "month",
        year: Optional[int] = None,
        month: Optional[int] = None,
        business_date: Optional[str] = None,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        filter_status: str = "all",
    ) -> Dict[str, Any]:
        """
        Builds hierarchical Overdue & Recovery analytics tailored strictly to caller RBAC role.
        Never includes client PII for Area Managers or Head Office Admin/Director/Auditor roles.
        """
        norm_filter = (filter_status or "all").strip().lower()
        if norm_filter not in ("all", "overdue_only", "recovered", "defaulters"):
            norm_filter = "all"

        p_win = InstitutionPerformanceService.resolve_period_window(
            period=period,
            year=year,
            month=month,
            business_date=business_date,
        )
        s_date = p_win["start_str"]
        e_date = p_win["end_str"]
        eval_date: date = p_win["eval_cutoff"]
        eval_str = p_win["eval_cutoff_str"]
        end_next = (p_win["end_date"] + timedelta(days=1)).isoformat()

        # 1. Operational Branches
        branches_by_id: Dict[str, dict] = {}
        try:
            res_b = uow.client.table("branches").select("branch_id, name, code, is_operational, is_active").execute()
            for b in (res_b.data or []):
                if not isinstance(b, dict):
                    continue
                if is_operational_branch_row(b) and b.get("is_active", True) is not False:
                    bid = str(b.get("branch_id") or b.get("id") or "").strip()
                    if bid:
                        branches_by_id[bid] = b
        except Exception:
            branches_by_id = {}

        scope = cls._resolve_scope_for_user(
            uow,
            current_user,
            branches_by_id,
            branch_id=branch_id,
            officer_id=officer_id,
        )
        granularity = scope["granularity"]
        client_details_included = bool(scope["client_details_included"])
        scoped_branch_ids: List[str] = scope["scoped_branch_ids"]
        scoped_officer_id: Optional[str] = scope["scoped_officer_id"]
        scoped_bset = set(scoped_branch_ids)

        ScheduleService.maybe_sync_overdue_states(
            uow,
            branch_id=scoped_branch_ids[0] if len(scoped_branch_ids) == 1 else None,
            evaluation_date=eval_date,
        )

        area_map = InstitutionPerformanceService._load_branch_area_map(
            uow,
            [branches_by_id[b] for b in scoped_branch_ids if b in branches_by_id],
        )

        # 2. Scoped Officers
        officers_by_id, user_name_by_id = cls._load_scoped_officers(uow, scoped_branch_ids)

        # 3. Scoped Loans, Lifetime Repayments & Period Recoveries
        scoped_loans: List[dict] = []
        try:
            q_loans = uow.client.table("loans").select(
                "loan_id, branch_id, client_id, officer_id, loan_amount, active_credit, total_due, "
                "loan_repay, status, disbursement_date, start_date, expected_end_date, extra_fields, "
                "is_deleted, loan_products(name, repayment_cycle, installments)"
            )
            if len(scoped_branch_ids) == 1:
                q_loans = q_loans.eq("branch_id", scoped_branch_ids[0])
            elif scoped_branch_ids:
                q_loans = q_loans.in_("branch_id", scoped_branch_ids)
            if scoped_officer_id:
                q_loans = q_loans.eq("officer_id", scoped_officer_id)
            scoped_loans = [
                l for l in fetch_all_paginated(q_loans)
                if isinstance(l, dict)
                and l.get("loan_id")
                and not l.get("is_deleted")
                and (not scoped_bset or str(l.get("branch_id") or "").strip() in scoped_bset)
                and (not scoped_officer_id or str(l.get("officer_id") or "").strip() == scoped_officer_id)
            ]
        except Exception:
            scoped_loans = []

        lifetime_paid_by_loan: Dict[str, float] = defaultdict(float)
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("loan_id, branch_id, amount_paid, date")
                .lt("date", end_next)
            )
            if len(scoped_branch_ids) == 1:
                q_rep = q_rep.eq("branch_id", scoped_branch_ids[0])
            elif scoped_branch_ids:
                q_rep = q_rep.in_("branch_id", scoped_branch_ids)
            for r in fetch_all_paginated(q_rep):
                if not isinstance(r, dict):
                    continue
                lid = str(r.get("loan_id") or "").strip()
                rbid = str(r.get("branch_id") or "").strip()
                if lid and (not scoped_bset or not rbid or rbid in scoped_bset):
                    lifetime_paid_by_loan[lid] += float(r.get("amount_paid") or 0.0)
        except Exception:
            pass

        period_recoveries: List[dict] = []
        try:
            q_rec = (
                uow.client.table("loan_overdue_recovery_records")
                .select(
                    "id, loan_id, client_id, officer_id, branch_id, recovery_date, "
                    "recovered_amount, overdue_before, overdue_after, recovery_type"
                )
                .gte("recovery_date", s_date)
                .lte("recovery_date", e_date)
            )
            if len(scoped_branch_ids) == 1:
                q_rec = q_rec.eq("branch_id", scoped_branch_ids[0])
            elif scoped_branch_ids:
                q_rec = q_rec.in_("branch_id", scoped_branch_ids)
            if scoped_officer_id:
                q_rec = q_rec.eq("officer_id", scoped_officer_id)
            period_recoveries = [
                r for r in fetch_all_paginated(q_rec)
                if isinstance(r, dict)
                and (not scoped_bset or str(r.get("branch_id") or "").strip() in scoped_bset)
                and (not scoped_officer_id or str(r.get("officer_id") or "").strip() == scoped_officer_id)
            ]
        except Exception:
            period_recoveries = []

        # 4. Option A Overdue & PAR Engine
        snap: Dict[str, Any] = {}
        try:
            snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=scoped_branch_ids[0] if len(scoped_branch_ids) == 1 else None,
                branch_ids=scoped_branch_ids if len(scoped_branch_ids) > 1 else None,
                officer_id=scoped_officer_id,
                evaluation_date=eval_date,
                recovery_start_date=p_win["start_date"],
                recovery_end_date=p_win["end_date"],
                include_loan_details=True,
                preloaded_loans=scoped_loans,
                preloaded_repayments=dict(lifetime_paid_by_loan),
                preloaded_recoveries=period_recoveries,
            )
        except Exception:
            snap = {}

        snap_by_branch: Dict[str, Dict[str, Any]] = snap.get("by_branch") or {}
        snap_by_officer: Dict[str, Dict[str, Any]] = snap.get("by_officer") or {}
        snap_by_loan: Dict[str, Dict[str, Any]] = snap.get("by_loan") or {}

        # Recovery aggregation per loan & officer
        rec_by_loan: Dict[str, List[dict]] = defaultdict(list)
        last_rec_date_by_officer: Dict[str, str] = {}
        for r in period_recoveries:
            lid = str(r.get("loan_id") or "").strip()
            oid = str(r.get("officer_id") or "").strip()
            rdate = str(r.get("recovery_date") or "")[:10]
            if lid:
                rec_by_loan[lid].append(r)
            if oid and rdate and rdate > last_rec_date_by_officer.get(oid, ""):
                last_rec_date_by_officer[oid] = rdate

        # Ensure loan-referenced officers exist in officer roster (e.g., officer holding historical defaults)
        loan_by_id: Dict[str, dict] = {str(l.get("loan_id") or ""): l for l in scoped_loans if l.get("loan_id")}
        for oid, o_metrics in snap_by_officer.items():
            if oid and oid not in officers_by_id:
                obid = str(o_metrics.get("branch_id") or "")
                if not obid:
                    for l in scoped_loans:
                        if str(l.get("officer_id") or "") == oid:
                            obid = str(l.get("branch_id") or "")
                            break
                if not scoped_bset or obid in scoped_bset:
                    officers_by_id[oid] = {
                        "officer_id": oid,
                        "officer_name": user_name_by_id.get(oid, "Officer"),
                        "officer_username": "",
                        "branch_id": obid,
                    }

        # 5. Client-Level Detail Rows (STRICTLY FOR CO & BM ONLY)
        client_rows: List[dict] = []
        clients_by_officer: Dict[str, List[dict]] = defaultdict(list)

        if client_details_included:
            # Determine relevant loans (open loans or loans with period recovery)
            open_or_rec_lids = set()
            for l in scoped_loans:
                lid = str(l.get("loan_id") or "")
                st_u = str(l.get("status") or "").upper()
                if st_u in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER") or lid in rec_by_loan or lid in snap_by_loan:
                    open_or_rec_lids.add(lid)

            client_map: Dict[str, dict] = {}
            group_map: Dict[str, dict] = {}
            try:
                q_c = uow.client.table("clients").select(
                    "client_id, name, client_code, phone, group_id, officer_id, status_id, is_deleted"
                )
                if len(scoped_branch_ids) == 1:
                    q_c = q_c.eq("branch_id", scoped_branch_ids[0])
                elif scoped_branch_ids:
                    q_c = q_c.in_("branch_id", scoped_branch_ids)
                for c in fetch_all_paginated(q_c):
                    if isinstance(c, dict) and c.get("client_id") and not c.get("is_deleted"):
                        client_map[str(c["client_id"])] = c
            except Exception:
                pass

            try:
                q_g = uow.client.table("groups").select("group_id, name")
                if len(scoped_branch_ids) == 1:
                    q_g = q_g.eq("branch_id", scoped_branch_ids[0])
                elif scoped_branch_ids:
                    q_g = q_g.in_("branch_id", scoped_branch_ids)
                for g in fetch_all_paginated(q_g):
                    if isinstance(g, dict) and g.get("group_id"):
                        group_map[str(g["group_id"])] = g
            except Exception:
                pass

            # Schedule analysis for exact missed_installments, days_overdue, next_due_date
            missed_by_lid: Dict[str, int] = defaultdict(int)
            oldest_unpaid_by_lid: Dict[str, str] = {}
            oldest_deadline_by_lid: Dict[str, str] = {}
            next_due_by_lid: Dict[str, str] = {}
            lids_list = sorted(open_or_rec_lids)
            if lids_list:
                sched_by_lid_mon: Dict[str, List[dict]] = defaultdict(list)
                try:
                    for i in range(0, len(lids_list), 50):
                        chunk = lids_list[i:i + 50]
                        q_sch = (
                            uow.client.table("loan_schedule")
                            .select("id, loan_id, installment_number, due_date, total_due, paid_amount, status")
                            .in_("loan_id", chunk)
                            .order("installment_number")
                            .order("id")
                        )
                        for s in fetch_all_paginated(q_sch):
                            if not isinstance(s, dict):
                                continue
                            s_lid = str(s.get("loan_id") or "")
                            if s_lid:
                                sched_by_lid_mon[s_lid].append(s)
                    for lid_s, s_rows in sched_by_lid_mon.items():
                        s_rows_sorted = sorted(
                            s_rows,
                            key=lambda r: (
                                int(r.get("installment_number") or r.get("installment_no") or 0),
                                str(r.get("due_date") or ""),
                                str(r.get("id") or ""),
                            ),
                        )
                        cycle_s = ScheduleService.resolve_loan_cycle(loan_by_id.get(lid_s))
                        sch_paid_s = sum(float(r.get("paid_amount") or 0.0) for r in s_rows_sorted)
                        rem_cash_s = max(sch_paid_s, float(lifetime_paid_by_loan.get(lid_s, 0.0)))
                        for s in s_rows_sorted:
                            due_v = float(s.get("total_due") or s.get("expected_amount") or 0.0)
                            covered = min(rem_cash_s, due_v)
                            rem_cash_s = max(0.0, rem_cash_s - covered)
                            unpaid = max(0.0, due_v - covered)
                            if unpaid <= 0.01:
                                continue
                            d_due = ScheduleService._parse_date(s.get("due_date"))
                            if not d_due:
                                continue
                            d_str = d_due.isoformat()
                            if ScheduleService.is_installment_overdue(d_due, eval_date, cycle_s):
                                missed_by_lid[lid_s] += 1
                                dl_str = ScheduleService.overdue_deadline(d_due, cycle_s).isoformat()
                                prev_d = oldest_unpaid_by_lid.get(lid_s)
                                if prev_d is None or d_str < prev_d:
                                    oldest_unpaid_by_lid[lid_s] = d_str
                                prev_dl = oldest_deadline_by_lid.get(lid_s)
                                if prev_dl is None or dl_str < prev_dl:
                                    oldest_deadline_by_lid[lid_s] = dl_str
                            else:
                                prev_next = next_due_by_lid.get(lid_s)
                                if prev_next is None or d_str < prev_next:
                                    next_due_by_lid[lid_s] = d_str
                except Exception:
                    pass

            # Permanent Historical Default Count from client_status_history + lifetime recovery records
            relevant_cids = sorted({
                str(loan_by_id[lid].get("client_id") or "")
                for lid in lids_list
                if lid in loan_by_id and loan_by_id[lid].get("client_id")
            })
            hist_default_events_by_cid: Dict[str, int] = defaultdict(int)
            if relevant_cids:
                try:
                    for i in range(0, len(relevant_cids), 50):
                        chunk = relevant_cids[i:i + 50]
                        q_sh = (
                            uow.client.table("client_status_history")
                            .select("client_id, new_status_id")
                            .in_("client_id", chunk)
                            .eq("new_status_id", cls.DEFAULTER_STATUS_ID)
                        )
                        for h in fetch_all_paginated(q_sh):
                            cid_h = str(h.get("client_id") or "")
                            if cid_h:
                                hist_default_events_by_cid[cid_h] += 1
                except Exception:
                    pass

                # Lifetime recovery events also witness historical missed-payment episodes
                rec_episodes_by_cid: Dict[str, int] = defaultdict(int)
                try:
                    for i in range(0, len(relevant_cids), 50):
                        chunk = relevant_cids[i:i + 50]
                        q_rall = (
                            uow.client.table("loan_overdue_recovery_records")
                            .select("client_id")
                            .in_("client_id", chunk)
                        )
                        for rec_e in fetch_all_paginated(q_rall):
                            cid_r = str(rec_e.get("client_id") or "")
                            if cid_r:
                                rec_episodes_by_cid[cid_r] += 1
                except Exception:
                    pass
                for cid_r, r_cnt in rec_episodes_by_cid.items():
                    hist_default_events_by_cid[cid_r] = max(hist_default_events_by_cid[cid_r], r_cnt)

            for lid in lids_list:
                l = loan_by_id.get(lid) or {}
                lm = snap_by_loan.get(lid) or {}
                cid = str(l.get("client_id") or lm.get("client_id") or "")
                oid = str(l.get("officer_id") or lm.get("officer_id") or "")
                bid = str(l.get("branch_id") or lm.get("branch_id") or "")
                c = client_map.get(cid) or {}
                gid = str(c.get("group_id") or "")
                grp = group_map.get(gid) or {}

                prod = l.get("loan_products") if isinstance(l.get("loan_products"), dict) else {}
                total_due_loan = float(l.get("total_due") or l.get("active_credit") or l.get("loan_amount") or 0.0)
                lifetime_paid = float(lifetime_paid_by_loan.get(lid, 0.0))
                remaining_balance = round(float(lm.get("remaining_balance") if lm.get("remaining_balance") is not None else max(0.0, total_due_loan - lifetime_paid)), 2)

                overdue_amount = round(float(lm.get("overdue_amount") or 0.0), 2)
                loan_status_str = str(l.get("status") or lm.get("status") or "ACTIVE")
                is_defaulter = bool(lm.get("is_defaulter") or loan_status_str.upper() == "DEFAULTER")

                l_recs = rec_by_loan.get(lid, [])
                period_recovered_amount = round(sum(float(r.get("recovered_amount") or 0.0) for r in l_recs), 2)
                last_rec = max(l_recs, key=lambda x: str(x.get("recovery_date") or "")) if l_recs else None
                last_recovery_date = str(last_rec.get("recovery_date") or "")[:10] if last_rec else None
                last_recovery_type = str(last_rec.get("recovery_type") or "") if last_rec else None

                oldest_due = oldest_deadline_by_lid.get(lid) or oldest_unpaid_by_lid.get(lid)
                days_overdue = 0
                if overdue_amount > 0.01 and oldest_due:
                    try:
                        days_overdue = max(1, (eval_date - date.fromisoformat(oldest_due)).days)
                    except Exception:
                        days_overdue = 0
                elif overdue_amount > 0.01 and lm.get("days_overdue"):
                    days_overdue = int(lm.get("days_overdue") or 0)

                missed_installments = int(
                    missed_by_lid.get(lid)
                    or lm.get("missed_installments_count")
                    or lm.get("missed_installments")
                    or 0
                )
                if overdue_amount > 0.01 and missed_installments == 0:
                    missed_installments = 1

                hist_count = int(hist_default_events_by_cid.get(cid, 0))
                if is_defaulter and hist_count == 0:
                    hist_count = 1

                if is_defaulter:
                    status_badge = "DEFAULTER"
                elif overdue_amount > 0.01:
                    status_badge = "OVERDUE"
                elif period_recovered_amount > 0.01:
                    status_badge = "RECOVERED"
                else:
                    status_badge = "WATCH"

                row_item = {
                    "client_id": cid,
                    "client_code": str(c.get("client_code") or ""),
                    "client_name": str(c.get("name") or "Client"),
                    "phone": str(c.get("phone") or ""),
                    "group_id": gid,
                    "group_name": str(grp.get("name") or "Individual / Unassigned"),
                    "branch_id": bid,
                    "branch_name": str((branches_by_id.get(bid) or {}).get("name") or "Branch"),
                    "officer_id": oid,
                    "officer_name": user_name_by_id.get(oid, "Officer"),
                    "loan_id": lid,
                    "product_name": str(prod.get("name") or "Loan"),
                    "repayment_cycle": str(prod.get("repayment_cycle") or "Weekly"),
                    "loan_status": loan_status_str,
                    "status_badge": status_badge,
                    "is_defaulter": is_defaulter,
                    "active_credit": round(float(l.get("active_credit") or l.get("loan_amount") or 0.0), 2),
                    "remaining_balance": remaining_balance,
                    "overdue_amount": overdue_amount,
                    "missed_installments": missed_installments,
                    "days_overdue": days_overdue,
                    "historical_default_count": hist_count,
                    "period_recovered_amount": period_recovered_amount,
                    "recovery_events_count": len(l_recs),
                    "last_recovery_date": last_recovery_date,
                    "last_recovery_type": last_recovery_type,
                    "next_due_date": next_due_by_lid.get(lid),
                    "can_record_recovery": bool(norm_filter != "recovered" and (overdue_amount > 0.01 or is_defaulter)),
                }
                if cls._matches_filter(row_item, norm_filter, is_client=True):
                    client_rows.append(row_item)
                    clients_by_officer[oid].append(row_item)

            client_rows.sort(
                key=lambda x: (
                    1 if x["is_defaulter"] else 0,
                    x["overdue_amount"],
                    x["days_overdue"],
                    x["period_recovered_amount"],
                ),
                reverse=True,
            )
            for oid in clients_by_officer:
                clients_by_officer[oid].sort(
                    key=lambda x: (1 if x["is_defaulter"] else 0, x["overdue_amount"], x["days_overdue"]),
                    reverse=True,
                )

        # 6. Build Officer Summaries (nested under Branches, or top-level for BM)
        officer_items: List[dict] = []
        officers_by_branch: Dict[str, List[dict]] = defaultdict(list)

        for oid, o_meta in officers_by_id.items():
            obid = str(o_meta.get("branch_id") or "")
            if scoped_bset and obid and obid not in scoped_bset:
                continue
            if scoped_officer_id and oid != scoped_officer_id:
                continue

            o_m = snap_by_officer.get(oid) or {}
            ov_amt = round(float(o_m.get("overdue_amount") or 0.0), 2)
            ov_rec = round(float(o_m.get("overdue_recovered") or 0.0), 2)
            def_cnt = int(o_m.get("defaulters_count") or 0)
            rec_cnt = int(o_m.get("recovery_events_count") or 0)
            full_rec_cnt = int(o_m.get("full_recoveries_count") or 0)
            part_rec_cnt = int(o_m.get("partial_recoveries_count") or max(0, rec_cnt - full_rec_cnt))
            open_cnt = int(o_m.get("open_loans_count") or 0)
            act_cr = round(float(o_m.get("active_credit") if o_m.get("active_credit") is not None else (o_m.get("total_active_credit") or 0.0)), 2)
            out_bal = round(float(o_m.get("outstanding_balance") if o_m.get("outstanding_balance") is not None else (o_m.get("total_outstanding_balance") or 0.0)), 2)
            par_pct = round(float(o_m.get("par_pct") or 0.0), 2)
            par_band = o_m.get("par_band") or OverdueMetricsService.classify_par_band(par_pct)
            rec_rate = round(float(o_m.get("recovery_rate_pct") or 0.0), 1)
            zero_overdue = bool(open_cnt > 0 and ov_amt <= 0.01 and def_cnt == 0)

            o_dict: Dict[str, Any] = {
                "officer_id": oid,
                "officer_name": o_meta.get("officer_name") or user_name_by_id.get(oid, "Officer"),
                "officer_username": o_meta.get("officer_username") or "",
                "branch_id": obid,
                "branch_name": str((branches_by_id.get(obid) or {}).get("name") or "Branch"),
                "open_loans_count": open_cnt,
                "active_credit": act_cr,
                "outstanding_balance": out_bal,
                "overdue_amount": ov_amt,
                "overdue_loans_count": int(o_m.get("overdue_loans_count") or 0),
                "overdue_clients_count": int(o_m.get("overdue_clients_count") or 0),
                "defaulters_count": def_cnt,
                "par_pct": par_pct,
                "par_band": par_band,
                "zero_overdue": zero_overdue,
                "overdue_recovered": ov_rec,
                "recovery_events_count": rec_cnt,
                "full_recoveries_count": full_rec_cnt,
                "partial_recoveries_count": part_rec_cnt,
                "recovery_rate_pct": rec_rate,
                "last_recovery_date": last_rec_date_by_officer.get(oid),
            }

            if client_details_included:
                o_dict["clients"] = clients_by_officer.get(oid, [])

            # For Admin & AM, keep officer drilldown concise on the default view by surfacing officers
            # who carry overdues, defaulters, recoveries, or active exposure matching filter_status
            if not cls._matches_filter(o_dict, norm_filter, is_client=False):
                continue
            if norm_filter == "all" and not client_details_included:
                if ov_amt <= 0.01 and def_cnt == 0 and ov_rec <= 0.01 and rec_cnt == 0:
                    continue

            officer_items.append(o_dict)
            if obid:
                officers_by_branch[obid].append(o_dict)

        officer_items.sort(key=lambda x: (x["overdue_amount"], x["defaulters_count"], x["overdue_recovered"]), reverse=True)
        for bid in officers_by_branch:
            officers_by_branch[bid].sort(
                key=lambda x: (x["overdue_amount"], x["defaulters_count"], x["overdue_recovered"]),
                reverse=True,
            )

        # 7. Build Branch Rollups (for BM, AM, Admin/Director/Auditor/Account Manager)
        branch_items: List[dict] = []
        if granularity != "CLIENT":
            for bid in scoped_branch_ids:
                b_row = branches_by_id.get(bid) or {}
                b_m = snap_by_branch.get(bid) or {}
                b_ov = round(float(b_m.get("overdue_amount") or 0.0), 2)
                b_rec = round(float(b_m.get("overdue_recovered") or 0.0), 2)
                b_def = int(b_m.get("defaulters_count") or 0)
                b_open = int(b_m.get("open_loans_count") or 0)
                b_par = round(float(b_m.get("par_pct") or 0.0), 2)
                b_rec_cnt = int(b_m.get("recovery_events_count") or 0)
                b_full_rec = int(b_m.get("full_recoveries_count") or 0)
                b_part_rec = int(b_m.get("partial_recoveries_count") or max(0, b_rec_cnt - b_full_rec))
                b_zero_ov = bool(b_ov <= 0.01 and b_def == 0)

                b_officers = officers_by_branch.get(bid, [])
                officers_with_ov_cnt = sum(
                    1 for o in b_officers
                    if float(o.get("overdue_amount") or 0.0) > 0.01 or int(o.get("defaulters_count") or 0) > 0
                )

                b_dict: Dict[str, Any] = {
                    "branch_id": bid,
                    "branch_name": str(b_row.get("name") or "Branch"),
                    "branch_code": str(b_row.get("code") or ""),
                    "area_name": area_map.get(bid, "Assigned Region"),
                    "open_loans_count": b_open,
                    "active_credit": round(float(b_m.get("active_credit") if b_m.get("active_credit") is not None else (b_m.get("total_active_credit") or 0.0)), 2),
                    "outstanding_balance": round(float(b_m.get("outstanding_balance") if b_m.get("outstanding_balance") is not None else (b_m.get("total_outstanding_balance") or 0.0)), 2),
                    "overdue_amount": b_ov,
                    "overdue_loans_count": int(b_m.get("overdue_loans_count") or 0),
                    "overdue_clients_count": int(b_m.get("overdue_clients_count") or 0),
                    "defaulters_count": b_def,
                    "par_pct": b_par,
                    "par_band": b_m.get("par_band") or OverdueMetricsService.classify_par_band(b_par),
                    "zero_overdue": b_zero_ov,
                    "overdue_recovered": b_rec,
                    "recovery_events_count": b_rec_cnt,
                    "full_recoveries_count": b_full_rec,
                    "partial_recoveries_count": b_part_rec,
                    "recovery_rate_pct": round(float(b_m.get("recovery_rate_pct") or 0.0), 1),
                    "officers_with_overdue_count": officers_with_ov_cnt,
                    "officers": b_officers,
                }
                if cls._matches_filter(b_dict, norm_filter, is_client=False):
                    branch_items.append(b_dict)

            # Sort highest overdue exposure first; zero-overdue branches follow alphabetically
            branch_items.sort(
                key=lambda x: (
                    1 if (x["overdue_amount"] > 0.01 or x["defaulters_count"] > 0) else 0,
                    x["overdue_amount"],
                    x["par_pct"],
                    x["overdue_recovered"],
                ),
                reverse=True,
            )

        # 8. Consolidated Scope Summary
        zero_ov_branch_cnt = sum(
            1 for bid in scoped_branch_ids
            if float((snap_by_branch.get(bid) or {}).get("overdue_amount") or 0.0) <= 0.01
            and int((snap_by_branch.get(bid) or {}).get("defaulters_count") or 0) == 0
        )
        officers_carrying_ov_total = sum(
            1 for o in snap_by_officer.values()
            if float(o.get("overdue_amount") or 0.0) > 0.01 or int(o.get("defaulters_count") or 0) > 0
        )
        summary = {
            "open_loans_count": int(snap.get("open_loans_count") or 0),
            "total_active_credit": round(float(snap.get("total_active_credit") or 0.0), 2),
            "total_outstanding_balance": round(float(snap.get("total_outstanding_balance") or 0.0), 2),
            "total_overdue_amount": round(float(snap.get("total_overdue_amount") or 0.0), 2),
            "overdue_loans_count": int(snap.get("overdue_loans_count") or 0),
            "overdue_clients_count": int(snap.get("overdue_clients_count") or 0),
            "defaulters_count": int(snap.get("defaulters_count") or 0),
            "par_pct": round(float(snap.get("par_pct") or 0.0), 2),
            "par_band": snap.get("par_band") or OverdueMetricsService.classify_par_band(float(snap.get("par_pct") or 0.0)),
            "total_overdue_recovered": round(float(snap.get("total_overdue_recovered") or 0.0), 2),
            "recovery_events_count": int(snap.get("recovery_events_count") or 0),
            "full_recoveries_count": int(snap.get("full_recoveries_count") or 0),
            "partial_recoveries_count": int(snap.get("partial_recoveries_count") or 0),
            "recovery_rate_pct": round(float(snap.get("recovery_rate_pct") or 0.0), 1),
            "zero_overdue_branches_count": zero_ov_branch_cnt,
            "branches_count": len(scoped_branch_ids),
            "officers_carrying_overdue_count": officers_carrying_ov_total,
        }

        return {
            "granularity": granularity,
            "client_details_included": client_details_included,
            "role": scope["role"],
            "period": p_win["period"],
            "filter_status": norm_filter,
            "period_meta": {
                "period": p_win["period"],
                "start_date": s_date,
                "end_date": e_date,
                "eval_cutoff": eval_str,
                "label": p_win["label"],
            },
            "summary": summary,
            "branches": branch_items if granularity != "CLIENT" else [],
            "officers": officer_items if granularity != "CLIENT" else [],
            "clients": client_rows if client_details_included else [],
        }
