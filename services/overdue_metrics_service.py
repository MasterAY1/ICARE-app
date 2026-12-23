"""
OverdueMetricsService — Canonical Option A Overdue, PAR%, & Recovery Metrics Engine.

Authoritative Single Source of Truth (BR-DASH-004, BR-DASH-005, BR-DASH-007):
- Open Loan Portfolio: Active, ACTIVE, Disbursed, Approved, Defaulter, DEFAULTER
  (soft-deleted rows where is_deleted == True are always excluded in Python).
- Canonical Option A PAR% Formula:
      PAR% = (Total Unpaid Overdue Installments / Total Open Active Credit) * 100
  where BOTH Active and Defaulter loans contribute their unpaid overdue installments
  to the numerator (per ScheduleService, including Monthly month-end grace) and their
  full active_credit (or loan_amount fallback) to the denominator.
- Recovery Metrics: Derived permanently from public.loan_overdue_recovery_records.
- Unified 3-Tier PAR Health Scale:
      0.0% - 5.0%   -> HEALTHY  (green)
      5.01% - 10.0% -> WATCH    (amber)
      > 10.0%       -> CRITICAL (red)
"""
from datetime import date, datetime
from typing import Any, Dict, List, Optional, Union

from database.query_utils import fetch_all_paginated
from interfaces.unit_of_work import UnitOfWork
from services.schedule_service import ScheduleService


class OverdueMetricsService:
    OPEN_STATUSES = ("Active", "ACTIVE", "Disbursed", "Approved", "Defaulter", "DEFAULTER")
    _OPEN_STATUS_SET = {s.lower() for s in OPEN_STATUSES}

    @staticmethod
    def classify_par_band(par_pct: float) -> Dict[str, str]:
        """Unified 3-tier PAR threshold classification across all roles."""
        val = float(par_pct or 0.0)
        if val <= 5.0:
            return {"tier": "HEALTHY", "label": "Healthy", "color_key": "green"}
        if val <= 10.0:
            return {"tier": "WATCH", "label": "Watch", "color_key": "amber"}
        return {"tier": "CRITICAL", "label": "Critical", "color_key": "red"}

    @staticmethod
    def _to_iso_date(val: Optional[Union[date, datetime, str]]) -> Optional[str]:
        if val is None:
            return None
        if isinstance(val, datetime):
            return val.date().isoformat()
        if isinstance(val, date):
            return val.isoformat()
        return str(val).split("T")[0][:10]

    @classmethod
    def _load_branch_closures(
        cls,
        uow: UnitOfWork,
        branch_id: Optional[str] = None,
        branch_ids: Optional[List[str]] = None,
    ) -> list[tuple[date, date]]:
        closures: list[tuple[date, date]] = []
        if not uow or not getattr(uow, "client", None):
            return closures
        try:
            q = uow.client.table("branch_closures").select("start_date, end_date, branch_id")
            if branch_id:
                q = q.or_(f"branch_id.is.null,branch_id.eq.{branch_id}")
            res = q.execute()
            raw = getattr(res, "data", None)
            if isinstance(raw, list):
                scoped_set = {str(b) for b in branch_ids} if branch_ids else None
                for c in raw:
                    if not isinstance(c, dict):
                        continue
                    c_bid = c.get("branch_id")
                    if c_bid and scoped_set is not None and str(c_bid) not in scoped_set:
                        continue
                    c_s = ScheduleService._parse_date(c.get("start_date"))
                    c_e = ScheduleService._parse_date(c.get("end_date")) or c_s
                    if c_s and c_e:
                        closures.append((c_s, c_e))
        except Exception:
            pass
        return closures

    @classmethod
    def compute_overdue_and_par_snapshot(
        cls,
        uow: UnitOfWork,
        *,
        branch_id: Optional[str] = None,
        branch_ids: Optional[List[str]] = None,
        officer_id: Optional[str] = None,
        evaluation_date: Optional[Union[date, datetime, str]] = None,
        recovery_start_date: Optional[Union[date, datetime, str]] = None,
        recovery_end_date: Optional[Union[date, datetime, str]] = None,
        include_loan_details: bool = False,
        preloaded_loans: Optional[List[dict]] = None,
        preloaded_schedules: Optional[Dict[str, list]] = None,
        preloaded_repayments: Optional[Dict[str, float]] = None,
        preloaded_recoveries: Optional[List[dict]] = None,
    ) -> Dict[str, Any]:
        """
        Computes Option A Overdue, Active Credit, PAR%, Defaulter counts, and Overdue
        Recovery rollups for any institutional, regional, branch, or officer scope.
        """
        eval_date = ScheduleService._parse_date(evaluation_date) or ScheduleService._get_wat_today()
        today_wat = ScheduleService._get_wat_today()
        is_historical = eval_date < today_wat
        eval_date_iso = eval_date.isoformat()
        rec_start_iso = cls._to_iso_date(recovery_start_date)
        rec_end_iso = cls._to_iso_date(recovery_end_date)

        # Explicit empty branch_ids scope (e.g., AM with 0 assigned branches) must fail closed.
        empty_scope = (branch_ids is not None and len(branch_ids) == 0 and not branch_id)
        allowed_branch_set = {str(b) for b in branch_ids} if branch_ids is not None else None
        hist_statuses = list(cls.OPEN_STATUSES) + ["Completed", "COMPLETED", "Closed", "CLOSED"]
        hist_status_set = {s.lower() for s in hist_statuses}

        def _originated_by_eval(loan_row: dict) -> bool:
            if not is_historical:
                return True
            raw_s = loan_row.get("start_date") or loan_row.get("created_at")
            sd = ScheduleService._parse_date(raw_s)
            return (sd is None) or (sd <= eval_date)

        if empty_scope:
            open_loans: List[dict] = []
        elif preloaded_loans is not None:
            valid_status_set = hist_status_set if is_historical else cls._OPEN_STATUS_SET
            open_loans = [
                l for l in preloaded_loans
                if isinstance(l, dict)
                and not l.get("is_deleted")
                and str(l.get("status") or "").strip().lower() in valid_status_set
                and _originated_by_eval(l)
                and (not branch_id or str(l.get("branch_id") or "") == str(branch_id))
                and (allowed_branch_set is None or str(l.get("branch_id") or "") in allowed_branch_set)
                and (not officer_id or str(l.get("officer_id") or "") == str(officer_id))
            ]
        else:
            loan_cols = (
                "loan_id, client_id, branch_id, officer_id, active_credit, total_due, loan_repay, "
                "loan_amount, start_date, expected_end_date, created_at, status, is_deleted, extra_fields, "
                "loan_products(name, repayment_cycle, installments)"
            )
            statuses_to_query = hist_statuses if is_historical else list(cls.OPEN_STATUSES)
            q_loans = uow.client.table("loans").select(loan_cols).in_("status", statuses_to_query)
            if branch_id:
                q_loans = q_loans.eq("branch_id", str(branch_id))
            elif branch_ids:
                q_loans = q_loans.in_("branch_id", [str(b) for b in branch_ids])
            if officer_id:
                q_loans = q_loans.eq("officer_id", str(officer_id))
            raw_loans = fetch_all_paginated(q_loans)
            valid_status_set = hist_status_set if is_historical else cls._OPEN_STATUS_SET
            open_loans = [
                l for l in raw_loans
                if isinstance(l, dict)
                and not l.get("is_deleted")
                and str(l.get("status") or "").strip().lower() in valid_status_set
                and _originated_by_eval(l)
            ]

        loan_ids = [str(l["loan_id"]) for l in open_loans if l.get("loan_id")]
        client_ids = list({str(l["client_id"]) for l in open_loans if l.get("client_id")})

        # Bulk-fetch schedules
        if preloaded_schedules is not None:
            sched_by_lid = preloaded_schedules
        else:
            sched_by_lid = {}
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                try:
                    rows_s = fetch_all_paginated(
                        uow.client.table("loan_schedule")
                        .select("*")
                        .in_("loan_id", chunk)
                        .order("installment_number")
                        .order("id")
                    )
                    for r in rows_s:
                        lid = str(r.get("loan_id") or "")
                        if lid:
                            sched_by_lid.setdefault(lid, []).append(r)
                except Exception:
                    pass

        # Bulk-fetch cumulative paid repayments per loan (strictly <= eval_date for historical snapshots)
        if preloaded_repayments is not None:
            rep_paid_by_lid = preloaded_repayments
        else:
            rep_paid_by_lid = {}
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                try:
                    q_reps = (
                        uow.client.table("repayments")
                        .select("loan_id, amount_paid, date")
                        .in_("loan_id", chunk)
                    )
                    if is_historical:
                        q_reps = q_reps.lte("date", f"{eval_date_iso}T23:59:59+01:00")
                    rows_r = fetch_all_paginated(q_reps)
                    for r in rows_r:
                        if is_historical and r.get("date"):
                            r_d_iso = cls._to_iso_date(r.get("date"))
                            if r_d_iso and r_d_iso > eval_date_iso:
                                continue
                        lid = str(r.get("loan_id") or "")
                        if lid:
                            rep_paid_by_lid[lid] = rep_paid_by_lid.get(lid, 0.0) + float(r.get("amount_paid") or 0.0)
                except Exception:
                    pass

        # Bulk-fetch client group meeting days cleanly
        meeting_day_by_cid: Dict[str, Optional[str]] = {}
        if client_ids and getattr(uow, "client", None):
            for i in range(0, len(client_ids), 100):
                chunk = client_ids[i:i + 100]
                try:
                    res_m = (
                        uow.client.table("client_memberships")
                        .select("client_id, groups(meeting_day)")
                        .in_("client_id", chunk)
                        .execute()
                    )
                    m_rows = getattr(res_m, "data", None)
                    if isinstance(m_rows, list):
                        for m in m_rows:
                            cid = str(m.get("client_id") or "")
                            grp = m.get("groups") if isinstance(m.get("groups"), dict) else None
                            if cid and grp and grp.get("meeting_day"):
                                meeting_day_by_cid[cid] = grp.get("meeting_day")
                except Exception:
                    pass

        branch_closures = cls._load_branch_closures(uow, branch_id=branch_id, branch_ids=branch_ids)

        total_active_credit = 0.0
        total_outstanding_balance = 0.0
        total_overdue_amount = 0.0
        overdue_loans_count = 0
        overdue_client_ids = set()
        defaulters_count = 0
        by_branch: Dict[str, Dict[str, Any]] = {}
        by_officer: Dict[str, Dict[str, Any]] = {}
        by_loan: Dict[str, Dict[str, Any]] = {}
        branch_ov_cids: Dict[str, set] = {}
        officer_ov_cids: Dict[str, set] = {}

        def _ensure_bucket(container: Dict[str, Dict[str, Any]], key: str) -> Dict[str, Any]:
            if key not in container:
                container[key] = {
                    "active_credit": 0.0,
                    "outstanding_balance": 0.0,
                    "overdue_amount": 0.0,
                    "par_pct": 0.0,
                    "par_band": cls.classify_par_band(0.0),
                    "open_loans_count": 0,
                    "overdue_loans_count": 0,
                    "overdue_clients_count": 0,
                    "defaulters_count": 0,
                    "overdue_recovered": 0.0,
                    "recovery_events_count": 0,
                    "full_recoveries_count": 0,
                    "partial_recoveries_count": 0,
                    "recovery_rate_pct": 0.0,
                }
            return container[key]

        for l in open_loans:
            lid = str(l.get("loan_id") or "")
            cid = str(l.get("client_id") or "")
            bid = str(l.get("branch_id") or "")
            oid = str(l.get("officer_id") or "")
            st_low = str(l.get("status") or "").strip().lower()
            is_defaulter = (st_low == "defaulter")

            act_cred = float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            tot_due_base = float(l.get("total_due") if l.get("total_due") is not None else act_cred)
            sch_rows = sched_by_lid.get(lid, [])
            sch_paid = sum(float(r.get("paid_amount") or 0.0) for r in sch_rows) if sch_rows else 0.0
            rep_paid = float(rep_paid_by_lid.get(lid, 0.0))
            # Historical snapshots MUST use only repayments dated <= eval_date (never today's cumulative paid_amount on loan_schedule)
            paid_amt = rep_paid if is_historical else max(sch_paid, rep_paid)

            if is_historical and tot_due_base > 0.0 and paid_amt >= (tot_due_base - 0.01):
                continue

            bd = ScheduleService.get_loan_due_breakdown(
                uow=uow,
                loan_id=lid,
                evaluation_date=eval_date,
                client_id=cid,
                loan_data=l,
                schedule_rows=sch_rows,
                meeting_day_str=meeting_day_by_cid.get(cid),
                total_paid_sch=paid_amt,
                branch_closures=branch_closures,
            )

            ov_amt = round(float(bd.get("overdue_arrears") or 0.0), 2)
            rem_bal = round(float(bd.get("remaining_balance") or 0.0), 2)
            missed_cnt = int(bd.get("missed_installments_count") or 0)

            total_active_credit += act_cred
            total_outstanding_balance += rem_bal
            total_overdue_amount += ov_amt
            if ov_amt > 0.0:
                overdue_loans_count += 1
                if cid:
                    overdue_client_ids.add(cid)
            if is_defaulter:
                defaulters_count += 1

            for bucket_map, b_key in ((by_branch, bid), (by_officer, oid)):
                if not b_key:
                    continue
                bk = _ensure_bucket(bucket_map, b_key)
                bk["active_credit"] += act_cred
                bk["outstanding_balance"] += rem_bal
                bk["overdue_amount"] += ov_amt
                bk["open_loans_count"] += 1
                if ov_amt > 0.0:
                    bk["overdue_loans_count"] += 1
                    if cid:
                        if bucket_map is by_branch:
                            branch_ov_cids.setdefault(b_key, set()).add(cid)
                        else:
                            officer_ov_cids.setdefault(b_key, set()).add(cid)
                if is_defaulter:
                    bk["defaulters_count"] += 1

            if include_loan_details and lid:
                by_loan[lid] = {
                    "loan_id": lid,
                    "client_id": cid,
                    "branch_id": bid,
                    "officer_id": oid,
                    "status": l.get("status"),
                    "cycle": bd.get("cycle"),
                    "active_credit": round(act_cred, 2),
                    "remaining_balance": rem_bal,
                    "overdue_amount": ov_amt,
                    "has_overdue": ov_amt > 0.0,
                    "missed_installments_count": missed_cnt,
                    "current_installment": float(bd.get("current_installment") or 0.0),
                    "total_due_today": float(bd.get("total_due_today") or 0.0),
                    "collection_mode": bd.get("collection_mode", "NONE"),
                }

        # Permanent overdue recovery rollups from public.loan_overdue_recovery_records
        recovery_records: List[dict] = []
        if not empty_scope:
            if preloaded_recoveries is not None:
                for rec in preloaded_recoveries:
                    if not isinstance(rec, dict):
                        continue
                    if branch_id and str(rec.get("branch_id") or "") != str(branch_id):
                        continue
                    if allowed_branch_set is not None and str(rec.get("branch_id") or "") not in allowed_branch_set:
                        continue
                    if officer_id and str(rec.get("officer_id") or "") != str(officer_id):
                        continue
                    r_d = cls._to_iso_date(rec.get("recovery_date"))
                    if rec_start_iso and r_d and r_d < rec_start_iso:
                        continue
                    if rec_end_iso and r_d and r_d > rec_end_iso:
                        continue
                    recovery_records.append(rec)
            else:
                try:
                    q_rec = uow.client.table("loan_overdue_recovery_records").select(
                        "id, repayment_id, loan_id, client_id, officer_id, branch_id, "
                        "recovery_date, recovery_timestamp, recovered_amount, overdue_before, "
                        "overdue_after, total_repayment_amount, recovery_type, notes"
                    )
                    if branch_id:
                        q_rec = q_rec.eq("branch_id", str(branch_id))
                    elif branch_ids:
                        q_rec = q_rec.in_("branch_id", [str(b) for b in branch_ids])
                    if officer_id:
                        q_rec = q_rec.eq("officer_id", str(officer_id))
                    if rec_start_iso:
                        q_rec = q_rec.gte("recovery_date", rec_start_iso)
                    if rec_end_iso:
                        q_rec = q_rec.lte("recovery_date", rec_end_iso)
                    recovery_records = [r for r in fetch_all_paginated(q_rec) if isinstance(r, dict)]
                except Exception:
                    recovery_records = []

        total_overdue_recovered = 0.0
        full_recoveries_count = 0
        partial_recoveries_count = 0
        for rec in recovery_records:
            rec_amt = float(rec.get("recovered_amount") or 0.0)
            r_type = str(rec.get("recovery_type") or "").upper()
            total_overdue_recovered += rec_amt
            if r_type == "FULL_RECOVERY":
                full_recoveries_count += 1
            else:
                partial_recoveries_count += 1

            r_bid = str(rec.get("branch_id") or "")
            r_oid = str(rec.get("officer_id") or "")
            for bucket_map, b_key in ((by_branch, r_bid), (by_officer, r_oid)):
                if not b_key:
                    continue
                bk = _ensure_bucket(bucket_map, b_key)
                bk["overdue_recovered"] += rec_amt
                bk["recovery_events_count"] += 1
                if r_type == "FULL_RECOVERY":
                    bk["full_recoveries_count"] += 1
                else:
                    bk["partial_recoveries_count"] += 1

        # Finalize rounded rates for scope & buckets
        def _finalize(bk: Dict[str, Any]) -> Dict[str, Any]:
            ac = bk["active_credit"]
            ov = bk["overdue_amount"]
            rec = bk["overdue_recovered"]
            par_v = round((ov / ac * 100.0), 2) if ac > 0 else 0.0
            exp = ov + rec
            if exp > 0:
                rr_pct = round((rec / exp) * 100.0, 1)
            elif bk["open_loans_count"] > 0 and ov == 0:
                rr_pct = 100.0
            else:
                rr_pct = 0.0
            bk["active_credit"] = round(ac, 2)
            bk["outstanding_balance"] = round(bk["outstanding_balance"], 2)
            bk["overdue_amount"] = round(ov, 2)
            bk["overdue_recovered"] = round(rec, 2)
            bk["par_pct"] = par_v
            bk["par_str"] = f"{par_v}%"
            bk["par_band"] = cls.classify_par_band(par_v)
            bk["recovery_rate_pct"] = rr_pct
            return bk

        for b_key in list(by_branch.keys()):
            by_branch[b_key]["overdue_clients_count"] = len(branch_ov_cids.get(b_key, set()))
            _finalize(by_branch[b_key])
        for o_key in list(by_officer.keys()):
            by_officer[o_key]["overdue_clients_count"] = len(officer_ov_cids.get(o_key, set()))
            _finalize(by_officer[o_key])

        par_pct = round((total_overdue_amount / total_active_credit * 100.0), 2) if total_active_credit > 0 else 0.0
        exposure = total_overdue_recovered + total_overdue_amount
        if exposure > 0:
            recovery_rate_pct = round((total_overdue_recovered / exposure) * 100.0, 1)
        elif len(open_loans) > 0 and total_overdue_amount == 0:
            recovery_rate_pct = 100.0
        else:
            recovery_rate_pct = 0.0

        return {
            "evaluation_date": eval_date.isoformat(),
            "open_loans_count": len(open_loans),
            "total_active_credit": round(total_active_credit, 2),
            "total_outstanding_balance": round(total_outstanding_balance, 2),
            "total_overdue_amount": round(total_overdue_amount, 2),
            "par_pct": par_pct,
            "par_str": f"{par_pct}%",
            "par_band": cls.classify_par_band(par_pct),
            "overdue_loans_count": overdue_loans_count,
            "overdue_clients_count": len(overdue_client_ids),
            "defaulters_count": defaulters_count,
            "total_overdue_recovered": round(total_overdue_recovered, 2),
            "recovery_events_count": len(recovery_records),
            "full_recoveries_count": full_recoveries_count,
            "partial_recoveries_count": partial_recoveries_count,
            "recovery_rate_pct": recovery_rate_pct,
            "by_branch": by_branch,
            "by_officer": by_officer,
            "by_loan": by_loan if include_loan_details else {},
            "recovery_records": recovery_records,
        }
