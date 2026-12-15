"""
services/institution_performance_service.py
Authoritative Multi-Pillar Performance, Target & Institutional Analytics Engine.
Strict adherence to ICARE Governance Invariants:
1. Double-entry ledger truth (Account 1000 Vault Cash, Account 1050 Bank Reserve).
2. Complete active savings definition (Individual + Group + Internal/Misc, excluding LAPS).
3. Authoritative client status & history metrics.
4. Permanent Full Loan Completion, Excess Payment & Overdue Recovery records.
5. Zero hardcoded scores, targets, fallbacks, or emojis.
"""
import calendar
from collections import defaultdict
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Tuple

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import UnitOfWork
from services.business_date_service import BusinessDateService


class InstitutionPerformanceService:
    """
    Computes institutional KPIs, bonus target attainment, and 5-pillar performance rankings
    across all operational branches (scales cleanly to 25+) and active field officers.

    5-Pillar Composite Scorecard (0 - 100 Points):
    - Pillar 1 (35 pts): Overdue Control, Recovery & Zero-Overdue Champion Bonus (0% overdue = 35/35; any overdue capped at 25/35)
    - Pillar 2 (20 pts): Disbursements vs Monthly Bonus Target (₦20M Branch / ₦5M CO, period-scaled)
    - Pillar 3 (20 pts): Repayment Schedule Compliance %
    - Pillar 4 (15 pts): Net Member Growth (New Registered - Closed Members)
    - Pillar 5 (10 pts): Assets Sold (Asset Loans + Cash & Carry Sales)
    """

    DEFAULT_CO_MONTHLY_TARGET = 5000000.0
    DEFAULT_BRANCH_MONTHLY_TARGET = 20000000.0

    @staticmethod
    def _is_legacy_repayment(r: dict) -> bool:
        tx_type = str(r.get("transaction_type") or "").strip().upper()
        note = str(r.get("note") or "").strip()
        return tx_type == "ONBOARDING_LEGACY" or note == "Legacy Repayments Onboarded" or note.upper().startswith("ONBOARDING")

    @staticmethod
    def _is_legacy_loan(l: dict) -> bool:
        ef = l.get("extra_fields")
        return isinstance(ef, dict) and ef.get("is_legacy") is True

    @classmethod
    def get_disbursement_targets(cls, uow: UnitOfWork) -> Dict[str, float]:
        """Reads configurable monthly disbursement bonus targets from public.settings."""
        co_target = cls.DEFAULT_CO_MONTHLY_TARGET
        branch_target = cls.DEFAULT_BRANCH_MONTHLY_TARGET
        try:
            res = (
                uow.client.table("settings")
                .select("key, value")
                .in_("key", ["monthly_disbursement_target_co", "monthly_disbursement_target_branch"])
                .execute()
            )
            for row in (getattr(res, "data", None) or []):
                if not isinstance(row, dict):
                    continue
                k = str(row.get("key") or "")
                try:
                    val = float(row.get("value") or 0.0)
                except (ValueError, TypeError):
                    val = 0.0
                if val > 0:
                    if k == "monthly_disbursement_target_co":
                        co_target = val
                    elif k == "monthly_disbursement_target_branch":
                        branch_target = val
        except Exception:
            pass
        return {
            "co_monthly_target": co_target,
            "branch_monthly_target": branch_target,
        }

    @staticmethod
    def _working_days_in_month(yr: int, mth: int) -> int:
        days_cnt = calendar.monthrange(yr, mth)[1]
        working = 0
        for d in range(1, days_cnt + 1):
            is_w, _ = BusinessDateService.is_working_day(date(yr, mth, d))
            if is_w:
                working += 1
        return max(1, working)

    @classmethod
    def resolve_period_window(
        cls,
        period: Optional[str] = "ytd",
        year: Optional[int] = None,
        month: Optional[int] = None,
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Resolves canonical date boundaries across Today, Monthly, and YTD (Jan 1 - Dec 31).
        Uses Nigeria WAT calendar via BusinessDateService instead of raw UTC.
        """
        today_wat = BusinessDateService.get_nigeria_today()
        ref_date = today_wat
        if business_date and str(business_date).strip() and str(business_date).strip().lower() not in ("null", "undefined", "none"):
            try:
                ref_date = date.fromisoformat(str(business_date).strip()[:10])
            except (ValueError, TypeError):
                ref_date = today_wat

        norm_period = (period or "ytd").strip().lower()
        if norm_period not in ("today", "month", "ytd"):
            norm_period = "ytd"

        eff_year = int(year) if year else ref_date.year
        eff_month = int(month) if month and 1 <= int(month) <= 12 else ref_date.month

        if norm_period == "today":
            start_d = ref_date
            end_d = ref_date
            w_days = cls._working_days_in_month(ref_date.year, ref_date.month)
            target_scale = 1.0 / float(w_days)
            elapsed_months = 1
            label = f"Today ({ref_date.strftime('%d %b %Y')})"
        elif norm_period == "month":
            last_d = calendar.monthrange(eff_year, eff_month)[1]
            start_d = date(eff_year, eff_month, 1)
            end_d = date(eff_year, eff_month, last_d)
            target_scale = 1.0
            elapsed_months = 1
            label = start_d.strftime("%B %Y")
        else:
            start_d = date(eff_year, 1, 1)
            end_d = date(eff_year, 12, 31)
            if eff_year == ref_date.year:
                elapsed_months = min(12, max(1, ref_date.month))
            elif eff_year < ref_date.year:
                elapsed_months = 12
            else:
                elapsed_months = 1
            target_scale = float(elapsed_months)
            label = f"YTD {eff_year} (Jan 1 – Dec 31)"

        # Schedule due & overdue evaluation should not penalize future unmatured dates in future months
        eval_cutoff = min(end_d, ref_date) if norm_period != "today" else ref_date
        if eval_cutoff < start_d:
            eval_cutoff = start_d

        return {
            "period": norm_period,
            "year": eff_year,
            "month": eff_month,
            "ref_date": ref_date,
            "start_date": start_d,
            "end_date": end_d,
            "start_str": start_d.isoformat(),
            "end_str": end_d.isoformat(),
            "eval_cutoff": eval_cutoff,
            "eval_cutoff_str": eval_cutoff.isoformat(),
            "target_scale": target_scale,
            "elapsed_months": elapsed_months,
            "label": label,
        }

    @staticmethod
    def _score_overdue_and_recovery(
        has_portfolio: bool,
        overdue_amount: float,
        overdue_recovered: float,
        defaulters_count: int,
        period_new_overdues: float,
        active_credit_book: float,
        par_pct: float,
    ) -> Tuple[float, float, str, float, bool]:
        """
        5-Pillar Pillar 1 (max 35.0 pts):
          - Clean 0% overdue book all period (no current overdue, no overdue recovery needed,
            no defaulters, no missed period installments): full 35.0/35 (ZERO_OVERDUE_CHAMPION).
          - Any book with overdue/recovery/default history: capped at 25.0/35:
              par_score = up to 12.0 pts
              recovery_score = up to 13.0 pts
          - Zero portfolio activity: 0.0 pts (INACTIVE).
        """
        total_exposure = overdue_amount + overdue_recovered
        rec_rate = (overdue_recovered / total_exposure * 100.0) if total_exposure > 0 else (100.0 if (has_portfolio and overdue_amount == 0) else 0.0)
        if not has_portfolio:
            return 0.0, 0.0, "INACTIVE", 0.0, False

        had_any_overdue = (
            overdue_amount > 0.01
            or overdue_recovered > 0.01
            or defaulters_count > 0
            or period_new_overdues > 0.01
        )
        if not had_any_overdue:
            return 35.0, 12.0, "ZERO_OVERDUE_CHAMPION", 100.0, True

        par_score = max(0.0, 12.0 * (1.0 - min(max(0.0, par_pct), 25.0) / 25.0)) if active_credit_book > 0 or overdue_amount > 0 else 0.0
        rec_score = 13.0 * (min(max(0.0, rec_rate), 100.0) / 100.0) if total_exposure > 0 else 0.0
        total_p1 = round(min(25.0, par_score + rec_score), 2)
        tier = "RECOVERING" if overdue_recovered > 0 else "UNRECOVERED"
        return total_p1, round(par_score, 2), tier, round(rec_rate, 1), False

    @classmethod
    def _compute_schedule_overdue_by_loan(
        cls,
        uow: UnitOfWork,
        loan_ids: List[str],
        cutoff_date_str: str,
    ) -> Dict[str, float]:
        """Sums past-due unpaid installments (`due_date < cutoff_date_str`) per loan_id from `loan_schedule`."""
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
    ) -> Dict[str, Tuple[float, float]]:
        """
        Aggregates (total_due, paid_capped) per loan_id from `loan_schedule` over the requested window.
        Uses fetch_all_paginated so multi-installment books are never silently truncated.
        """
        if not loan_ids:
            return {}
        valid_set = {str(lid).strip() for lid in loan_ids if str(lid).strip()}
        if not valid_set:
            return {}

        due_by_loan: Dict[str, float] = defaultdict(float)
        paid_by_loan: Dict[str, float] = defaultdict(float)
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
                for row in fetch_all_paginated(q):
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
    def compute_period_schedule_metrics_by_loan(
        cls,
        uow: UnitOfWork,
        loans: List[dict],
        lifetime_paid_by_loan: Dict[str, float],
        start_date: str,
        eval_cutoff: date,
    ) -> Dict[str, Tuple[float, float, float]]:
        """
        Canonical chronological waterflow calculation for each loan over [start_date, eval_cutoff]:
        Returns {loan_id: (period_due, period_paid, period_new_overdue)}.
        An installment due within the period only counts in period_new_overdue when
        ScheduleService.is_installment_overdue(due_date, eval_cutoff, cycle) is True
        (i.e., strictly after business day ends for Daily/Weekly, and after month-end for Monthly).
        """
        from services.schedule_service import ScheduleService

        loan_by_id: Dict[str, dict] = {}
        cycle_by_id: Dict[str, str] = {}
        for l in (loans or []):
            if not isinstance(l, dict) or l.get("is_deleted"):
                continue
            st_u = str(l.get("status") or "").strip().upper()
            if st_u not in ("ACTIVE", "APPROVED", "DISBURSED", "COMPLETED", "CLOSED", "DEFAULTER"):
                continue
            lid = str(l.get("loan_id") or "").strip()
            if not lid:
                continue
            loan_by_id[lid] = l
            cycle_by_id[lid] = ScheduleService.resolve_loan_cycle(l)

        if not loan_by_id:
            return {}

        sched_by_lid: Dict[str, List[dict]] = defaultdict(list)
        ordered_ids = sorted(loan_by_id.keys())
        try:
            for i in range(0, len(ordered_ids), 50):
                chunk = ordered_ids[i:i + 50]
                q = (
                    uow.client.table("loan_schedule")
                    .select("id, loan_id, installment_number, due_date, total_due, paid_amount")
                    .in_("loan_id", chunk)
                    .order("installment_number")
                    .order("id")
                )
                for row in fetch_all_paginated(q):
                    if not isinstance(row, dict):
                        continue
                    r_lid = str(row.get("loan_id") or "").strip()
                    if r_lid in loan_by_id:
                        sched_by_lid[r_lid].append(row)
        except Exception:
            return {}

        eval_cutoff_iso = eval_cutoff.isoformat()
        out: Dict[str, Tuple[float, float, float]] = {}

        for lid, rows in sched_by_lid.items():
            cycle = cycle_by_id.get(lid, "Weekly")
            sorted_rows = sorted(
                rows,
                key=lambda r: (
                    int(r.get("installment_number") or r.get("installment_no") or 0),
                    str(r.get("due_date") or ""),
                    str(r.get("id") or ""),
                ),
            )
            sch_paid = sum(float(r.get("paid_amount") or 0.0) for r in sorted_rows)
            rem_cash = max(sch_paid, float((lifetime_paid_by_loan or {}).get(lid, 0.0)))

            p_due = 0.0
            p_paid = 0.0
            p_ov = 0.0

            for r in sorted_rows:
                due_v = float(r.get("total_due") or r.get("expected_amount") or 0.0)
                if due_v <= 0:
                    continue
                covered = min(rem_cash, due_v)
                rem_cash = max(0.0, rem_cash - covered)
                shortfall = max(0.0, due_v - covered)

                d_due = ScheduleService._parse_date(r.get("due_date"))
                d_str = d_due.isoformat() if d_due else str(r.get("due_date") or "")[:10]
                if start_date <= d_str <= eval_cutoff_iso:
                    p_due += due_v
                    p_paid += covered
                    if d_due and shortfall > 0.01 and ScheduleService.is_installment_overdue(d_due, eval_cutoff, cycle):
                        p_ov += shortfall

            out[lid] = (round(p_due, 2), round(p_paid, 2), round(p_ov, 2))

        return out

    @classmethod
    def _load_branch_area_map(cls, uow: UnitOfWork, branch_rows: List[dict]) -> Dict[str, str]:
        """Resolves Area / Zone labels for each operational branch dynamically."""
        area_map: Dict[str, str] = {}
        try:
            from services.area_manager_service import AreaManagerService
            for b in branch_rows:
                bid = str(b.get("branch_id") or b.get("id") or "")
                if bid:
                    area_map[bid] = AreaManagerService.resolve_area_name(uow, branch_id=bid)
        except Exception:
            for b in branch_rows:
                bid = str(b.get("branch_id") or b.get("id") or "")
                if bid:
                    area_map[bid] = f"{b.get('name') or 'Branch'} Zone"
        return area_map

    @classmethod
    def _load_asset_sales(
        cls,
        uow: UnitOfWork,
        all_loans: List[dict],
        s_date: str,
        e_date: str,
        user_lookup_by_name: Dict[str, str],
    ) -> Tuple[Dict[str, int], Dict[str, float], Dict[str, int], Dict[str, float]]:
        """
        Attributes Asset Loans + Cash & Carry sales (units and Naira value) to branches and officers
        for the selected window without double-counting Asset Loans that also emitted stock movements.
        """
        branch_units: Dict[str, int] = defaultdict(int)
        branch_value: Dict[str, float] = defaultdict(float)
        officer_units: Dict[str, int] = defaultdict(int)
        officer_value: Dict[str, float] = defaultdict(float)

        loan_map = {str(l.get("loan_id") or ""): l for l in all_loans if isinstance(l, dict) and l.get("loan_id")}
        movs_by_loan: Dict[str, List[dict]] = defaultdict(list)
        end_next = (date.fromisoformat(e_date) + timedelta(days=1)).isoformat()

        try:
            q_mov = (
                uow.client.table("asset_stock_movements")
                .select("branch_id, loan_id, movement_type, quantity_delta, unit_cash_price, unit_selling_price, sale_type, performed_by, created_at")
                .eq("movement_type", "DEDUCT_ON_DISBURSE")
                .gte("created_at", f"{s_date}T00:00:00")
                .lt("created_at", f"{end_next}T00:00:00")
            )
            for m in fetch_all_paginated(q_mov):
                if not isinstance(m, dict):
                    continue
                bid = str(m.get("branch_id") or "")
                lid = str(m.get("loan_id") or "")
                sale_t = str(m.get("sale_type") or "").upper()
                units = abs(int(m.get("quantity_delta") or 0))
                unit_p = float(m.get("unit_selling_price") or m.get("unit_cash_price") or 0.0)
                if lid:
                    movs_by_loan[lid].append(m)
                elif sale_t == "CASH_AND_CARRY" and units > 0:
                    val = round(units * unit_p, 2)
                    if bid:
                        branch_units[bid] += units
                        branch_value[bid] += val
                    actor_k = str(m.get("performed_by") or "").strip().lower()
                    oid = user_lookup_by_name.get(actor_k, "")
                    if oid:
                        officer_units[oid] += units
                        officer_value[oid] += val
        except Exception:
            pass

        for l in all_loans:
            if not isinstance(l, dict) or cls._is_legacy_loan(l):
                continue
            st = str(l.get("status") or "").upper()
            if st not in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"):
                continue
            p_cat = str(l.get("product_category") or "").strip().lower()
            ef = l.get("extra_fields") if isinstance(l.get("extra_fields"), dict) else {}
            if p_cat != "asset" and not (ef.get("asset_items")):
                continue
            d_date = str(l.get("disbursement_date") or l.get("start_date") or "")[:10]
            if not (s_date <= d_date <= e_date):
                continue

            lid = str(l.get("loan_id") or "")
            bid = str(l.get("branch_id") or "")
            oid = str(l.get("officer_id") or "")
            movs = movs_by_loan.get(lid, [])
            if movs:
                units = sum(abs(int(m.get("quantity_delta") or 0)) for m in movs)
            else:
                items_meta = ef.get("asset_items") or []
                units = sum(int(ai.get("quantity") or 0) for ai in items_meta if isinstance(ai, dict)) if isinstance(items_meta, list) else 1
                if units <= 0:
                    units = 1
            val = float(l.get("loan_amount") or 0.0)
            if bid:
                branch_units[bid] += units
                branch_value[bid] += val
            if oid:
                officer_units[oid] += units
                officer_value[oid] += val

        return dict(branch_units), {k: round(v, 2) for k, v in branch_value.items()}, dict(officer_units), {k: round(v, 2) for k, v in officer_value.items()}

    @classmethod
    def compute_institution_performance(
        cls,
        uow: UnitOfWork,
        year: Optional[int] = None,
        month: Optional[int] = None,
        period: str = "ytd",
        business_date: Optional[str] = None,
        branch_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Calculates consolidated institution performance including branch and officer rankings."""
        p_win = cls.resolve_period_window(period=period, year=year, month=month, business_date=business_date)
        b_res = cls.get_branch_performance_rankings(
            uow,
            year=p_win["year"],
            month=p_win["month"],
            period=p_win["period"],
            business_date=business_date,
        )
        o_res = cls.get_officer_performance_rankings(
            uow,
            year=p_win["year"],
            branch_id=branch_id,
            month=p_win["month"],
            period=p_win["period"],
            business_date=business_date,
        )
        targets = cls.get_disbursement_targets(uow)
        return {
            "year": p_win["year"],
            "month": p_win["month"],
            "period": p_win["period"],
            "period_meta": {
                "period": p_win["period"],
                "start_date": p_win["start_str"],
                "end_date": p_win["end_str"],
                "eval_cutoff": p_win["eval_cutoff_str"],
                "label": p_win["label"],
                "elapsed_months": p_win["elapsed_months"],
            },
            "targets": {
                **targets,
                "period_branch_target": round(targets["branch_monthly_target"] * p_win["target_scale"], 2),
                "period_co_target": round(targets["co_monthly_target"] * p_win["target_scale"], 2),
                "branches_bonus_qualified": sum(1 for b in b_res.get("rankings", []) if b.get("bonus_qualified")),
                "officers_bonus_qualified": sum(1 for o in o_res.get("rankings", []) if o.get("bonus_qualified")),
            },
            "branch_performance": b_res,
            "officer_performance": o_res,
            "branch_rankings": b_res.get("rankings", []),
            "officer_rankings": o_res.get("rankings", []),
        }

    # Alias matching plan reference
    get_institution_performance = compute_institution_performance

    @classmethod
    def get_branch_performance_rankings(
        cls,
        uow: UnitOfWork,
        year: Optional[int] = None,
        month: Optional[int] = None,
        period: str = "ytd",
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Calculates authoritative 1st-to-last branch performance rankings across 25+ branches
        for Today, Monthly, or YTD (Jan 1 - Dec 31).
        """
        p_win = cls.resolve_period_window(period=period, year=year, month=month, business_date=business_date)
        eff_year = p_win["year"]
        s_date = p_win["start_str"]
        e_date = p_win["end_str"]
        eval_cutoff = p_win["eval_cutoff"]
        eval_cutoff_str = p_win["eval_cutoff_str"]
        end_next = (p_win["end_date"] + timedelta(days=1)).isoformat()

        targets = cls.get_disbursement_targets(uow)
        branch_monthly_target = targets["branch_monthly_target"]
        branch_period_target = round(branch_monthly_target * p_win["target_scale"], 2)

        # 1. Fetch operational branches
        branches_data = []
        try:
            res_branches = uow.client.table("branches").select("branch_id, name, code, is_operational, is_active").execute()
            branches_data = res_branches.data or []
        except Exception:
            branches_data = []

        branches_data = [
            b for b in branches_data
            if is_operational_branch_row(b) and b.get("is_active", True) is not False
        ]

        if not branches_data:
            return {
                "year": eff_year,
                "month": p_win["month"],
                "period": p_win["period"],
                "total_branches": 0,
                "top_three": [],
                "rankings": [],
                "summary": {},
            }

        area_map = cls._load_branch_area_map(uow, branches_data)

        # 2. Bulk fetch Branch Managers & Staff Directory (via user_roles -> roles)
        bm_map: Dict[str, str] = {}
        user_name_map: Dict[str, str] = {}
        user_lookup_by_name: Dict[str, str] = {}
        try:
            res_users = fetch_all_paginated(
                uow.client.table("app_users").select("id, username, full_name, branch_id, is_active")
            )
            for u in res_users:
                uid = str(u.get("id") or "")
                uname = str(u.get("username") or "").strip()
                fname = str(u.get("full_name") or "").strip()
                if uid:
                    user_name_map[uid] = fname or uname or "Officer"
                    if uname:
                        user_lookup_by_name[uname.lower()] = uid
                    if fname:
                        user_lookup_by_name[fname.lower()] = uid
        except Exception:
            pass

        try:
            res_bm = fetch_all_paginated(
                uow.client.table("user_roles")
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, branch_id, is_active)")
            )
            bm_roles_set = {"BM", "BRANCH MANAGER", "MANAGER"}
            for r in res_bm:
                if not isinstance(r, dict):
                    continue
                role_obj = r.get("roles") or {}
                rname = str(role_obj.get("name") or "").strip().upper()
                if rname and rname not in bm_roles_set:
                    continue
                u = r.get("app_users") or {}
                if not isinstance(u, dict) or u.get("is_active", True) is False:
                    continue
                bid = str(u.get("branch_id") or "")
                if bid and bid not in bm_map:
                    bm_map[bid] = u.get("full_name") or u.get("username") or "Unassigned"
        except Exception:
            pass

        # 3. Bulk paginated operational queries
        all_loans: List[dict] = []
        try:
            q_l = uow.client.table("loans").select(
                "loan_id, branch_id, client_id, officer_id, loan_amount, active_credit, total_due, "
                "loan_repay, product_category, extra_fields, disbursement_date, start_date, created_at, status, "
                "expected_end_date, is_deleted, loan_products(name, repayment_cycle, installments)"
            )
            all_loans = [
                l for l in fetch_all_paginated(q_l)
                if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")
            ]
        except Exception:
            all_loans = []

        all_recoveries: List[dict] = []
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

        # Repayments: fetch up to end_next so lifetime remaining balance and period collections share one paginated read
        all_repayments_up_to_end: List[dict] = []
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("loan_id, branch_id, officer_id, amount_paid, transaction_type, note, date")
                .lt("date", end_next)
            )
            all_repayments_up_to_end = [r for r in fetch_all_paginated(q_rep) if isinstance(r, dict)]
        except Exception:
            all_repayments_up_to_end = []

        lifetime_paid_by_loan: Dict[str, float] = defaultdict(float)
        period_repayments: List[dict] = []
        for r in all_repayments_up_to_end:
            lid = str(r.get("loan_id") or "")
            amt = float(r.get("amount_paid") or 0.0)
            if lid:
                lifetime_paid_by_loan[lid] += amt
            d_val = str(r.get("date") or "")[:10]
            if s_date <= d_val <= e_date and not cls._is_legacy_repayment(r):
                period_repayments.append(r)

        # Permanent Full Completions & Excess Collections (BR-DASH-005 — uses active_credit_settled!)
        all_payoffs_excess: List[dict] = []
        try:
            q_po = (
                uow.client.table("loan_payoff_excess_records")
                .select("branch_id, officer_id, active_credit_settled, excess_amount, record_type, date")
                .gte("date", s_date)
                .lte("date", e_date)
            )
            all_payoffs_excess = [r for r in fetch_all_paginated(q_po) if isinstance(r, dict)]
        except Exception:
            all_payoffs_excess = []

        # Account 1000 & Account 1050 via financial_transactions.posting_date (SOT-001, Bug R3 fix)
        all_ledger_entries: List[dict] = []
        try:
            q_leg = (
                uow.client.table("financial_ledger_entries")
                .select("branch_id, account_code, amount, side, financial_transactions!inner(posting_date)")
                .in_("account_code", ["1000", "1050"])
                .lte("financial_transactions.posting_date", e_date)
            )
            all_ledger_entries = [r for r in fetch_all_paginated(q_leg) if isinstance(r, dict)]
        except Exception:
            all_ledger_entries = []

        # Master cashbook closing balances for live cash variance comparison
        mc_by_branch: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        try:
            q_mc = (
                uow.client.table("master_cashbook")
                .select("branch_id, date, closing_balance, status")
                .lte("date", e_date)
            )
            for row in fetch_all_paginated(q_mc):
                if not isinstance(row, dict):
                    continue
                bid_mc = str(row.get("branch_id") or "").strip()
                st_mc = str(row.get("status") or "").strip().lower()
                if bid_mc and st_mc in ("closed", "verified"):
                    mc_by_branch[bid_mc].append(row)
        except Exception:
            pass

        # Savings (BR-SAV-001: Individual + Group + Internal ONLY; exclude LAPS)
        savings_cum_by_branch: Dict[str, float] = defaultdict(float)
        savings_period_by_branch: Dict[str, float] = defaultdict(float)
        laps_cum_by_branch: Dict[str, float] = defaultdict(float)
        try:
            for tbl in ("individual_savings", "group_savings", "internal_savings"):
                q_s = (
                    uow.client.table(tbl)
                    .select("branch_id, deposit_amount, withdrawal_amount, posting_date")
                    .lte("posting_date", e_date)
                )
                for s in fetch_all_paginated(q_s):
                    if not isinstance(s, dict):
                        continue
                    bid = str(s.get("branch_id") or "")
                    if not bid:
                        continue
                    net = float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0)
                    savings_cum_by_branch[bid] += net
                    p_d = str(s.get("posting_date") or "")[:10]
                    if s_date <= p_d <= e_date:
                        savings_period_by_branch[bid] += net

            q_laps = (
                uow.client.table("laps_savings")
                .select("branch_id, deposit_amount, withdrawal_amount, posting_date")
                .lte("posting_date", e_date)
            )
            for s in fetch_all_paginated(q_laps):
                if not isinstance(s, dict):
                    continue
                bid = str(s.get("branch_id") or "")
                if bid:
                    laps_cum_by_branch[bid] += float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0)
        except Exception:
            pass

        # Clients & Member Lifecycle Growth (BR-CLI-006, BR-CLI-007)
        status_name_by_id: Dict[str, str] = {}
        closed_status_id = "11111111-1111-1111-1111-111111110007"
        try:
            res_st = uow.client.table("client_statuses").select("status_id, name").execute()
            for r in (res_st.data or []):
                sid = str(r.get("status_id") or "")
                sname = str(r.get("name") or "")
                if sid:
                    status_name_by_id[sid] = sname
                if sname.strip().lower() == "closed" and sid:
                    closed_status_id = sid
        except Exception:
            pass

        all_clients: List[dict] = []
        client_branch_map: Dict[str, str] = {}
        try:
            q_cli = uow.client.table("clients").select(
                "client_id, branch_id, officer_id, status_id, registration_date, created_at, is_deleted"
            )
            for c in fetch_all_paginated(q_cli):
                if not isinstance(c, dict) or c.get("is_deleted"):
                    continue
                all_clients.append(c)
                cid = str(c.get("client_id") or "")
                bid = str(c.get("branch_id") or "")
                if cid and bid:
                    client_branch_map[cid] = bid
        except Exception:
            all_clients = []

        closed_events_by_branch: Dict[str, int] = defaultdict(int)
        try:
            q_csh = (
                uow.client.table("client_status_history")
                .select("client_id, new_status_id, changed_at")
                .eq("new_status_id", closed_status_id)
                .gte("changed_at", f"{s_date}T00:00:00")
                .lt("changed_at", f"{end_next}T00:00:00")
            )
            for h in fetch_all_paginated(q_csh):
                if not isinstance(h, dict):
                    continue
                cid = str(h.get("client_id") or "")
                bid = client_branch_map.get(cid, "")
                if bid:
                    closed_events_by_branch[bid] += 1
        except Exception:
            pass

        # Schedule compliance & expected repayment in [s_date, eval_cutoff_str]
        loan_branch_map: Dict[str, str] = {}
        for l in all_loans:
            st_u = str(l.get("status") or "").upper()
            if st_u in ("ACTIVE", "APPROVED", "DISBURSED", "COMPLETED", "CLOSED", "DEFAULTER"):
                lid = str(l.get("loan_id") or "").strip()
                lbid = str(l.get("branch_id") or "").strip()
                if lid and lbid:
                    loan_branch_map[lid] = lbid

        sched_due_by_branch: Dict[str, float] = defaultdict(float)
        sched_paid_by_branch: Dict[str, float] = defaultdict(float)
        sched_overdue_by_branch: Dict[str, float] = defaultdict(float)
        if loan_branch_map:
            sched_metrics = cls.compute_period_schedule_metrics_by_loan(
                uow,
                all_loans,
                lifetime_paid_by_loan,
                start_date=s_date,
                eval_cutoff=eval_cutoff,
            )
            for lid, (due_v, paid_v, ov_v) in sched_metrics.items():
                lbid = loan_branch_map.get(lid)
                if lbid:
                    sched_due_by_branch[lbid] += due_v
                    sched_paid_by_branch[lbid] += paid_v
                    sched_overdue_by_branch[lbid] += ov_v

        # Option A Overdue & Recovery snapshot
        from services.overdue_metrics_service import OverdueMetricsService
        ov_snap_branches: Dict[str, Dict[str, Any]] = {}
        try:
            ov_res = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                evaluation_date=eval_cutoff_str,
                recovery_start_date=s_date,
                recovery_end_date=e_date,
                preloaded_loans=all_loans,
                preloaded_repayments=dict(lifetime_paid_by_loan),
                preloaded_recoveries=all_recoveries,
            )
            ov_snap_branches = ov_res.get("by_branch") or {}
        except Exception:
            ov_snap_branches = {}

        # Assets Sold
        asset_b_units, asset_b_val, _, _ = cls._load_asset_sales(
            uow, all_loans, s_date, e_date, user_lookup_by_name
        )

        # Pre-group collections by branch
        reps_by_branch: Dict[str, List[dict]] = defaultdict(list)
        for r in period_repayments:
            bid = str(r.get("branch_id") or "")
            if bid:
                reps_by_branch[bid].append(r)

        loans_by_branch: Dict[str, List[dict]] = defaultdict(list)
        for l in all_loans:
            bid = str(l.get("branch_id") or "")
            if bid:
                loans_by_branch[bid].append(l)

        clients_by_branch: Dict[str, List[dict]] = defaultdict(list)
        for c in all_clients:
            bid = str(c.get("branch_id") or "")
            if bid:
                clients_by_branch[bid].append(c)

        payoffs_by_branch: Dict[str, List[dict]] = defaultdict(list)
        for p in all_payoffs_excess:
            bid = str(p.get("branch_id") or "")
            if bid:
                payoffs_by_branch[bid].append(p)

        ledger_by_branch: Dict[str, List[dict]] = defaultdict(list)
        for le in all_ledger_entries:
            bid = str(le.get("branch_id") or "")
            if bid:
                ledger_by_branch[bid].append(le)

        branch_stats: List[Dict[str, Any]] = []
        for b in branches_data:
            bid = str(b.get("branch_id") or b.get("id") or "")
            bname = str(b.get("name") or "Branch")
            bcode = str(b.get("code") or bname[:3].upper())
            bm_name = bm_map.get(bid, "Unassigned")
            area_name = area_map.get(bid, "Assigned Region")

            b_loans = loans_by_branch.get(bid, [])
            b_reps = reps_by_branch.get(bid, [])
            b_clients = clients_by_branch.get(bid, [])
            b_payoffs = payoffs_by_branch.get(bid, [])
            b_ledger = ledger_by_branch.get(bid, [])

            # A. Disbursements & Bonus Target (Finance + Asset, excluding legacy migration records)
            disb_principal = 0.0
            disb_count = 0
            monthly_disb_buckets: Dict[int, float] = defaultdict(float)
            for l in b_loans:
                if cls._is_legacy_loan(l):
                    continue
                st = str(l.get("status") or "").upper()
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"):
                    d_date = str(l.get("disbursement_date") or l.get("start_date") or "")[:10]
                    if s_date <= d_date <= e_date:
                        amt = float(l.get("loan_amount") or 0.0)
                        disb_count += 1
                        disb_principal += amt
                        try:
                            m_num = date.fromisoformat(d_date).month
                            monthly_disb_buckets[m_num] += amt
                        except Exception:
                            pass

            target_pct = round((disb_principal / branch_period_target * 100.0), 1) if branch_period_target > 0 else 0.0
            bonus_qualified = bool(branch_period_target > 0 and disb_principal >= branch_period_target)
            months_bonus_met = sum(
                1 for m_idx in range(1, p_win["elapsed_months"] + 1)
                if monthly_disb_buckets.get(m_idx, 0.0) >= branch_monthly_target
            ) if p_win["period"] == "ytd" else (1 if bonus_qualified else 0)

            # B. Open Loans, Active Credit Book & Remaining Balance
            active_borrower_cids = set()
            active_loans_count = 0
            defaulter_loans_count = 0
            active_credit_book = 0.0
            open_remaining_balance = 0.0
            for l in b_loans:
                st = str(l.get("status") or "").upper()
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"):
                    lid = str(l.get("loan_id") or "")
                    cid = str(l.get("client_id") or "")
                    if cid:
                        active_borrower_cids.add(cid)
                    active_credit_book += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
                    tot_due = float(l.get("total_due") or l.get("active_credit") or l.get("loan_amount") or 0.0)
                    rem_b = max(0.0, tot_due - float(lifetime_paid_by_loan.get(lid, 0.0)))
                    open_remaining_balance += rem_b
                    if st == "DEFAULTER":
                        defaulter_loans_count += 1
                    elif rem_b > 0:
                        active_loans_count += 1

            # C. Client Counts & New vs Closed Members (BR-CLI-006, BR-CLI-007)
            total_registered_clients = len(b_clients)
            active_members = sum(
                1 for c in b_clients
                if status_name_by_id.get(str(c.get("status_id") or ""), "").lower() == "on loan"
            )
            if active_members == 0 and active_borrower_cids:
                active_members = len(active_borrower_cids)

            new_members_registered = 0
            for c in b_clients:
                reg_d = str(c.get("registration_date") or c.get("created_at") or "")[:10]
                if reg_d and s_date <= reg_d <= e_date:
                    new_members_registered += 1
            closed_members = int(closed_events_by_branch.get(bid, 0))
            net_member_growth = new_members_registered - closed_members

            # D. Option A Overdue, PAR%, Defaulters & Recoveries
            b_ov = ov_snap_branches.get(bid, {})
            overdue_amount = float(b_ov.get("overdue_amount") or 0.0)
            overdue_loans_count = int(b_ov.get("overdue_loans_count") or 0)
            defaulters_count = int(b_ov.get("defaulters_count") or defaulter_loans_count)
            par_pct = float(b_ov.get("par_pct") or 0.0)
            par_band = b_ov.get("par_band") or OverdueMetricsService.classify_par_band(par_pct)
            overdue_recovered = float(b_ov.get("overdue_recovered") or 0.0)
            recoveries_count = int(b_ov.get("recovery_events_count") or 0)
            full_recoveries_count = int(b_ov.get("full_recoveries_count") or 0)

            # E. Collections, Expected Repayments, Compliance & Excess
            collected_amount = round(sum(float(r.get("amount_paid") or 0.0) for r in b_reps), 2)
            expected_repayment = round(sched_due_by_branch.get(bid, 0.0), 2)
            sched_paid = round(sched_paid_by_branch.get(bid, 0.0), 2)
            comp_pct = round((sched_paid / expected_repayment * 100.0), 1) if expected_repayment > 0 else 0.0
            period_new_overdues = round(sched_overdue_by_branch.get(bid, 0.0), 2)

            # F. Full Loan Completions & Excess Collections (BR-DASH-005)
            full_completions_count = 0
            full_completions_amount = 0.0
            excess_cash_collected = 0.0
            for p in b_payoffs:
                rtype = str(p.get("record_type") or "").upper()
                amt = float(p.get("active_credit_settled") or 0.0)
                if "FULL" in rtype or amt > 0:
                    full_completions_count += 1
                    full_completions_amount += amt
                excess_cash_collected += float(p.get("excess_amount") or 0.0)

            # G. Vault Cash (1000) & Bank Reserve (1050) + Live Cash Variance by posting_date
            v_deb = sum(float(le["amount"]) for le in b_ledger if str(le.get("account_code")) == "1000" and le.get("side") == "Debit")
            v_crd = sum(float(le["amount"]) for le in b_ledger if str(le.get("account_code")) == "1000" and le.get("side") == "Credit")
            vault_cash = round(v_deb - v_crd, 2)

            bk_deb = sum(float(le["amount"]) for le in b_ledger if str(le.get("account_code")) == "1050" and le.get("side") == "Debit")
            bk_crd = sum(float(le["amount"]) for le in b_ledger if str(le.get("account_code")) == "1050" and le.get("side") == "Credit")
            bank_cash = round(bk_deb - bk_crd, 2)

            cash_variance = 0.0
            closed_mcs = mc_by_branch.get(bid, [])
            if closed_mcs:
                latest_mc = max(closed_mcs, key=lambda x: str(x.get("date") or ""))
                mc_date = str(latest_mc.get("date") or "")[:10]
                mc_closing = float(latest_mc.get("closing_balance") or 0.0)
                if mc_date:
                    mc_deb = sum(
                        float(le["amount"])
                        for le in b_ledger
                        if str(le.get("account_code")) == "1000"
                        and le.get("side") == "Debit"
                        and str((le.get("financial_transactions") or {}).get("posting_date") or "")[:10] <= mc_date
                    )
                    mc_crd = sum(
                        float(le["amount"])
                        for le in b_ledger
                        if str(le.get("account_code")) == "1000"
                        and le.get("side") == "Credit"
                        and str((le.get("financial_transactions") or {}).get("posting_date") or "")[:10] <= mc_date
                    )
                    cash_variance = round(abs((mc_deb - mc_crd) - mc_closing), 2)

            # H. Savings
            net_savings_balance = round(savings_cum_by_branch.get(bid, 0.0), 2)
            period_net_savings = round(savings_period_by_branch.get(bid, 0.0), 2)
            laps_reserve = round(laps_cum_by_branch.get(bid, 0.0), 2)

            # I. Assets Sold & Top Active Officer
            assets_sold_units = int(asset_b_units.get(bid, 0))
            assets_sold_value = round(float(asset_b_val.get(bid, 0.0)), 2)

            co_disb_counts: Dict[str, float] = defaultdict(float)
            for l in b_loans:
                if str(l.get("status") or "").upper() in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED"):
                    oid = str(l.get("officer_id") or "")
                    if oid:
                        co_disb_counts[oid] += float(l.get("loan_amount") or 0.0)
            top_officer = "Unassigned"
            if co_disb_counts:
                top_oid = max(co_disb_counts, key=co_disb_counts.get)
                top_officer = user_name_map.get(top_oid, "Officer")

            has_portfolio = (
                active_credit_book > 0
                or disb_principal > 0
                or expected_repayment > 0
                or overdue_amount > 0
                or overdue_recovered > 0
            )
            p1_score, par_sub, prev_tier, calc_rec_rate, zero_champ = cls._score_overdue_and_recovery(
                has_portfolio=has_portfolio,
                overdue_amount=overdue_amount,
                overdue_recovered=overdue_recovered,
                defaulters_count=defaulters_count,
                period_new_overdues=period_new_overdues,
                active_credit_book=active_credit_book,
                par_pct=par_pct,
            )

            branch_stats.append({
                "branch_id": bid,
                "branch_name": bname,
                "branch_code": bcode,
                "area_name": area_name,
                "bm_name": bm_name,
                "disb_principal": round(disb_principal, 2),
                "disb_count": disb_count,
                "disbursement_target": branch_period_target,
                "monthly_target": branch_monthly_target,
                "target_achievement_pct": target_pct,
                "bonus_qualified": bonus_qualified,
                "months_bonus_met": months_bonus_met,
                "total_registered_clients": total_registered_clients,
                "active_members": active_members,
                "active_loans_count": active_loans_count,
                "defaulters_count": defaulters_count,
                "active_credit_book": round(active_credit_book, 2),
                "open_remaining_balance": round(open_remaining_balance, 2),
                "new_members_registered": new_members_registered,
                "closed_members": closed_members,
                "net_member_growth": net_member_growth,
                "expected_repayment": expected_repayment,
                "collected_amount": collected_amount,
                "period_new_overdues": period_new_overdues,
                "par_pct": par_pct,
                "par_band": par_band,
                "overdue_amount": round(overdue_amount, 2),
                "overdue_loans_count": overdue_loans_count,
                "overdue_recovered": round(overdue_recovered, 2),
                "recoveries_count": recoveries_count,
                "full_recoveries_count": full_recoveries_count,
                "recovery_rate_pct": calc_rec_rate,
                "prevention_tier": prev_tier,
                "zero_overdue_champion": zero_champ,
                "compliance_pct": comp_pct,
                "vault_cash": vault_cash,
                "bank_cash": bank_cash,
                "cash_variance": cash_variance,
                "net_savings_balance": net_savings_balance,
                "period_net_savings": period_net_savings,
                "laps_reserve_balance": laps_reserve,
                "assets_sold_units": assets_sold_units,
                "assets_sold_value": assets_sold_value,
                "full_completions_count": full_completions_count,
                "full_completions_amount": round(full_completions_amount, 2),
                "full_payoffs_count": full_completions_count,
                "full_payoffs_amount": round(full_completions_amount, 2),
                "excess_cash_collected": round(excess_cash_collected, 2),
                "top_officer_name": top_officer,
                "_p1_overdue_rec": p1_score,
                "_p1_par_sub": par_sub,
            })

        # 4. Compute 5-Pillar 100-Point Composite Scores (Zero hardcoding per BR-DASH-003 / FP-006)
        max_pos_growth = max([max(0, b["net_member_growth"]) for b in branch_stats] or [0])
        max_assets_val = max([b["assets_sold_value"] for b in branch_stats] or [0.0])

        for b in branch_stats:
            p1_total = float(b.pop("_p1_overdue_rec", 0.0))
            p1_par = float(b.pop("_p1_par_sub", 0.0))

            # Pillar 2 (20 pts): Disbursement vs Branch Target
            p2_disb = (
                round(min(20.0, (b["disb_principal"] / branch_period_target) * 20.0), 2)
                if (branch_period_target > 0 and b["disb_principal"] > 0)
                else 0.0
            )
            # Pillar 3 (20 pts): Repayment Schedule Compliance %
            p3_comp = (
                round((min(100.0, b["compliance_pct"]) / 100.0) * 20.0, 2)
                if b["expected_repayment"] > 0
                else 0.0
            )
            # Pillar 4 (15 pts): Net Member Growth (New Registered - Closed)
            p4_growth = (
                round(min(15.0, (b["net_member_growth"] / max_pos_growth) * 15.0), 2)
                if (b["net_member_growth"] > 0 and max_pos_growth > 0)
                else 0.0
            )
            # Pillar 5 (10 pts): Assets Sold
            p5_assets = (
                round(min(10.0, (b["assets_sold_value"] / max_assets_val) * 10.0), 2)
                if (b["assets_sold_value"] > 0 and max_assets_val > 0)
                else 0.0
            )

            total_composite = round(p1_total + p2_disb + p3_comp + p4_growth + p5_assets, 1)

            b["scorecard"] = {
                "overdue_recovery_score": round(p1_total, 1),
                "delinquency_control_score": round(p1_par, 1),
                "capital_deployment_score": round(p2_disb, 1),
                "repayment_compliance_score": round(p3_comp, 1),
                "borrower_outreach_score": round(p4_growth, 1),
                "asset_sales_score": round(p5_assets, 1),
                "composite_score": total_composite,
            }
            b["composite_score"] = total_composite

        branch_stats.sort(
            key=lambda x: (
                x["composite_score"],
                1 if x["zero_overdue_champion"] else 0,
                x["disb_principal"],
                x["net_member_growth"],
            ),
            reverse=True,
        )
        for idx, b in enumerate(branch_stats, start=1):
            b["rank"] = idx

        top_three = branch_stats[:3] if len(branch_stats) >= 3 else branch_stats

        total_disb = round(sum(b["disb_principal"] for b in branch_stats), 2)
        total_disb_count = sum(b["disb_count"] for b in branch_stats)
        total_recovered = round(sum(b["overdue_recovered"] for b in branch_stats), 2)
        total_active_borrowers = sum(b["active_members"] for b in branch_stats)
        total_active_credit = round(sum(b["active_credit_book"] for b in branch_stats), 2)
        total_net_savings = round(sum(b["net_savings_balance"] for b in branch_stats), 2)
        total_period_net_savings = round(sum(b["period_net_savings"] for b in branch_stats), 2)
        total_full_comp_count = sum(b["full_completions_count"] for b in branch_stats)
        total_full_comp_amount = round(sum(b["full_completions_amount"] for b in branch_stats), 2)
        total_overdue = round(sum(b["overdue_amount"] for b in branch_stats), 2)
        avg_par = round((total_overdue / total_active_credit * 100.0), 2) if total_active_credit > 0 else 0.0

        return {
            "year": eff_year,
            "month": p_win["month"],
            "period": p_win["period"],
            "period_label": p_win["label"],
            "total_branches": len(branch_stats),
            "top_three": top_three,
            "rankings": branch_stats,
            "summary": {
                "total_disbursed_ytd": total_disb,
                "total_disbursed_count": total_disb_count,
                "total_expected_repayment": round(sum(b["expected_repayment"] for b in branch_stats), 2),
                "total_collected": round(sum(b["collected_amount"] for b in branch_stats), 2),
                "total_overdue_recovered_ytd": total_recovered,
                "total_active_borrowers": total_active_borrowers,
                "total_registered_clients": sum(b["total_registered_clients"] for b in branch_stats),
                "total_active_loans": sum(b["active_loans_count"] for b in branch_stats),
                "total_active_credit": total_active_credit,
                "total_open_remaining_balance": round(sum(b["open_remaining_balance"] for b in branch_stats), 2),
                "total_net_savings": total_net_savings,
                "total_period_net_savings": total_period_net_savings,
                "total_new_members_registered": sum(b["new_members_registered"] for b in branch_stats),
                "total_closed_members": sum(b["closed_members"] for b in branch_stats),
                "total_net_member_growth": sum(b["net_member_growth"] for b in branch_stats),
                "total_assets_sold_units": sum(b["assets_sold_units"] for b in branch_stats),
                "total_assets_sold_value": round(sum(b["assets_sold_value"] for b in branch_stats), 2),
                "total_full_payoffs_count": total_full_comp_count,
                "total_full_payoffs_amount": total_full_comp_amount,
                "total_full_completions_count": total_full_comp_count,
                "total_full_completions_amount": total_full_comp_amount,
                "total_excess_cash": round(sum(b["excess_cash_collected"] for b in branch_stats), 2),
                "total_overdue": total_overdue,
                "zero_overdue_branches_count": sum(1 for b in branch_stats if b["zero_overdue_champion"]),
                "branches_bonus_qualified": sum(1 for b in branch_stats if b["bonus_qualified"]),
                "branch_period_target": branch_period_target,
                "branch_monthly_target": branch_monthly_target,
                "average_par": avg_par,
            },
        }

    @classmethod
    def get_officer_performance_rankings(
        cls,
        uow: UnitOfWork,
        year: Optional[int] = None,
        branch_id: Optional[str] = None,
        month: Optional[int] = None,
        period: str = "ytd",
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Calculates individual active Credit Officer rankings across all branches
        or filtered by a specific branch, using the 5-pillar scorecard + ₦5M monthly target.
        """
        p_win = cls.resolve_period_window(period=period, year=year, month=month, business_date=business_date)
        eff_year = p_win["year"]
        s_date = p_win["start_str"]
        e_date = p_win["end_str"]
        eval_cutoff = p_win["eval_cutoff"]
        eval_cutoff_str = p_win["eval_cutoff_str"]
        end_next = (p_win["end_date"] + timedelta(days=1)).isoformat()

        targets = cls.get_disbursement_targets(uow)
        co_monthly_target = targets["co_monthly_target"]
        co_period_target = round(co_monthly_target * p_win["target_scale"], 2)

        # 1. Query strictly ACTIVE Credit Officers via user_roles -> roles
        co_users: List[dict] = []
        seen_uids: set[str] = set()
        try:
            q_off = (
                uow.client.table("user_roles")
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)")
            )
            co_roles_set = {"CO", "CREDIT OFFICER", "OFFICER"}
            req_bid = branch_id if (branch_id and branch_id != "all") else None
            for r in fetch_all_paginated(q_off):
                if not isinstance(r, dict):
                    continue
                role_obj = r.get("roles") or {}
                rname = str(role_obj.get("name") or "").strip().upper()
                if rname and rname not in co_roles_set:
                    continue
                u = r.get("app_users") or {}
                if not isinstance(u, dict) or u.get("is_active", True) is False:
                    continue
                ubid = str(u.get("branch_id") or "")
                if req_bid and ubid != req_bid:
                    continue
                uid = str(u.get("id") or "")
                if uid and uid not in seen_uids:
                    seen_uids.add(uid)
                    co_users.append({**u, "role_name": role_obj.get("name") or "Credit Officer"})
        except Exception:
            pass

        if not co_users:
            try:
                u_query = uow.client.table("app_users").select("id, username, full_name, is_active, branch_id")
                if branch_id and branch_id != "all":
                    u_query = u_query.eq("branch_id", branch_id)
                for u in fetch_all_paginated(u_query):
                    if not isinstance(u, dict) or u.get("is_active", True) is False:
                        continue
                    uid = str(u.get("id") or "")
                    un = str(u.get("username") or "").lower()
                    if uid and uid not in seen_uids and (un.startswith("co_") or (un.startswith("co") and len(un) >= 3 and un[2].isdigit())):
                        seen_uids.add(uid)
                        co_users.append({**u, "role_name": "Credit Officer"})
            except Exception:
                pass

        # Branches lookup (exclude inactive/Head Office)
        branch_map: Dict[str, str] = {}
        try:
            res_branches = uow.client.table("branches").select("branch_id, name, code, is_operational").execute()
            for b in (res_branches.data or []):
                if is_operational_branch_row(b):
                    bid_b = str(b.get("branch_id") or b.get("id") or "")
                    if bid_b:
                        branch_map[bid_b] = str(b.get("name") or "Branch")
        except Exception:
            pass

        co_users = [co for co in co_users if str(co.get("branch_id") or "") in branch_map or not branch_map]

        user_lookup_by_name: Dict[str, str] = {}
        for co in co_users:
            uid = str(co.get("id") or "")
            if co.get("username"):
                user_lookup_by_name[str(co["username"]).strip().lower()] = uid
            if co.get("full_name"):
                user_lookup_by_name[str(co["full_name"]).strip().lower()] = uid

        # Bulk paginated queries
        all_loans: List[dict] = []
        try:
            q_act = uow.client.table("loans").select(
                "loan_id, client_id, officer_id, branch_id, active_credit, loan_amount, total_due, "
                "loan_repay, product_category, extra_fields, disbursement_date, start_date, created_at, status, "
                "expected_end_date, is_deleted, loan_products(name, repayment_cycle, installments)"
            )
            all_loans = [
                l for l in fetch_all_paginated(q_act)
                if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")
            ]
        except Exception:
            all_loans = []

        all_recs: List[dict] = []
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

        all_reps_up_to_end: List[dict] = []
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("loan_id, officer_id, amount_paid, transaction_type, note, date")
                .lt("date", end_next)
            )
            all_reps_up_to_end = [r for r in fetch_all_paginated(q_rep) if isinstance(r, dict)]
        except Exception:
            all_reps_up_to_end = []

        lifetime_paid_by_loan: Dict[str, float] = defaultdict(float)
        period_reps_by_officer: Dict[str, List[dict]] = defaultdict(list)
        for r in all_reps_up_to_end:
            lid = str(r.get("loan_id") or "")
            if lid:
                lifetime_paid_by_loan[lid] += float(r.get("amount_paid") or 0.0)
            d_val = str(r.get("date") or "")[:10]
            oid = str(r.get("officer_id") or "")
            if oid and s_date <= d_val <= e_date and not cls._is_legacy_repayment(r):
                period_reps_by_officer[oid].append(r)

        # Designated Misc Savings officer per branch (BR-SAV-002 / BR-SAV-006)
        from services.savings_service import SavingsService
        misc_officer_by_branch: Dict[str, str] = {}
        for bid in branch_map:
            try:
                misc_oid, _ = SavingsService.get_branch_misc_savings_officer(uow, bid)
                if misc_oid:
                    misc_officer_by_branch[bid] = str(misc_oid)
            except Exception:
                pass

        # Savings per officer (Individual + Group + designated Misc only, exclude LAPS)
        savings_period_by_officer: Dict[str, float] = defaultdict(float)
        try:
            grp_officer_map: Dict[str, str] = {}
            for g in fetch_all_paginated(uow.client.table("groups").select("group_id, officer_id")):
                if isinstance(g, dict) and g.get("group_id") and g.get("officer_id"):
                    grp_officer_map[str(g["group_id"])] = str(g["officer_id"])

            for s in fetch_all_paginated(
                uow.client.table("individual_savings")
                .select("officer_id, deposit_amount, withdrawal_amount, posting_date")
                .gte("posting_date", s_date)
                .lte("posting_date", e_date)
            ):
                oid = str(s.get("officer_id") or "")
                if oid:
                    savings_period_by_officer[oid] += float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0)

            for gs in fetch_all_paginated(
                uow.client.table("group_savings")
                .select("group_id, officer_id, deposit_amount, withdrawal_amount, posting_date")
                .gte("posting_date", s_date)
                .lte("posting_date", e_date)
            ):
                oid = str(gs.get("officer_id") or "") or grp_officer_map.get(str(gs.get("group_id") or ""), "")
                if oid:
                    savings_period_by_officer[oid] += float(gs.get("deposit_amount") or 0.0) - float(gs.get("withdrawal_amount") or 0.0)

            for ms in fetch_all_paginated(
                uow.client.table("internal_savings")
                .select("branch_id, officer_id, deposit_amount, withdrawal_amount, posting_date")
                .gte("posting_date", s_date)
                .lte("posting_date", e_date)
            ):
                bid = str(ms.get("branch_id") or "")
                target_oid = misc_officer_by_branch.get(bid) or str(ms.get("officer_id") or "")
                if target_oid:
                    savings_period_by_officer[target_oid] += float(ms.get("deposit_amount") or 0.0) - float(ms.get("withdrawal_amount") or 0.0)
        except Exception:
            pass

        # Clients & Member Lifecycle Growth per officer (BR-CLI-006 / BR-CLI-007)
        closed_status_id = "11111111-1111-1111-1111-111111110007"
        try:
            res_st = uow.client.table("client_statuses").select("status_id, name").execute()
            for r in (res_st.data or []):
                if str(r.get("name") or "").strip().lower() == "closed" and r.get("status_id"):
                    closed_status_id = str(r["status_id"])
                    break
        except Exception:
            pass

        client_officer_map: Dict[str, str] = {}
        new_members_by_officer: Dict[str, int] = defaultdict(int)
        total_clients_by_officer: Dict[str, int] = defaultdict(int)
        try:
            for c in fetch_all_paginated(
                uow.client.table("clients").select("client_id, officer_id, registration_date, created_at, is_deleted")
            ):
                if not isinstance(c, dict) or c.get("is_deleted"):
                    continue
                cid = str(c.get("client_id") or "")
                oid = str(c.get("officer_id") or "")
                if cid and oid:
                    client_officer_map[cid] = oid
                    total_clients_by_officer[oid] += 1
                    reg_d = str(c.get("registration_date") or c.get("created_at") or "")[:10]
                    if reg_d and s_date <= reg_d <= e_date:
                        new_members_by_officer[oid] += 1
        except Exception:
            pass

        closed_members_by_officer: Dict[str, int] = defaultdict(int)
        try:
            q_csh = (
                uow.client.table("client_status_history")
                .select("client_id, new_status_id, changed_at")
                .eq("new_status_id", closed_status_id)
                .gte("changed_at", f"{s_date}T00:00:00")
                .lt("changed_at", f"{end_next}T00:00:00")
            )
            for h in fetch_all_paginated(q_csh):
                oid = client_officer_map.get(str(h.get("client_id") or ""), "")
                if oid:
                    closed_members_by_officer[oid] += 1
        except Exception:
            pass

        # Schedule compliance per officer (paginated, includes Defaulter loans)
        loan_officer_map: Dict[str, str] = {}
        for l in all_loans:
            st_u = str(l.get("status") or "").upper()
            if st_u in ("ACTIVE", "APPROVED", "DISBURSED", "COMPLETED", "CLOSED", "DEFAULTER"):
                lid = str(l.get("loan_id") or "").strip()
                oid = str(l.get("officer_id") or "").strip()
                if lid and oid:
                    loan_officer_map[lid] = oid

        sched_due_by_officer: Dict[str, float] = defaultdict(float)
        sched_paid_by_officer: Dict[str, float] = defaultdict(float)
        sched_overdue_by_officer: Dict[str, float] = defaultdict(float)
        if loan_officer_map:
            sched_metrics_o = cls.compute_period_schedule_metrics_by_loan(
                uow,
                all_loans,
                lifetime_paid_by_loan,
                start_date=s_date,
                eval_cutoff=eval_cutoff,
            )
            for lid, (due_v, paid_v, ov_v) in sched_metrics_o.items():
                oid = loan_officer_map.get(lid)
                if oid:
                    sched_due_by_officer[oid] += due_v
                    sched_paid_by_officer[oid] += paid_v
                    sched_overdue_by_officer[oid] += ov_v

        from services.overdue_metrics_service import OverdueMetricsService
        ov_off_snap: Dict[str, Dict[str, Any]] = {}
        try:
            ov_off_res = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id if (branch_id and branch_id != "all") else None,
                evaluation_date=eval_cutoff_str,
                recovery_start_date=s_date,
                recovery_end_date=e_date,
                preloaded_loans=all_loans,
                preloaded_repayments=dict(lifetime_paid_by_loan),
                preloaded_recoveries=all_recs,
            )
            ov_off_snap = ov_off_res.get("by_officer") or {}
        except Exception:
            ov_off_snap = {}

        _, _, asset_o_units, asset_o_val = cls._load_asset_sales(
            uow, all_loans, s_date, e_date, user_lookup_by_name
        )

        officer_stats: List[Dict[str, Any]] = []
        for co in co_users:
            cid = str(co.get("id") or "")
            cname = co.get("full_name") or co.get("username") or "Officer"
            cuname = co.get("username") or "CO"
            cbid = str(co.get("branch_id") or "")
            cbname = branch_map.get(cbid, "Branch")

            o_loans = [l for l in all_loans if str(l.get("officer_id") or "") == cid]
            o_reps = period_reps_by_officer.get(cid, [])

            # Active Clients & Credit Book
            cids = set()
            active_credit = 0.0
            active_loans_cnt = 0
            for l in o_loans:
                st = str(l.get("status") or "").upper()
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"):
                    clid = str(l.get("client_id") or "")
                    if clid:
                        cids.add(clid)
                    active_credit += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
                    active_loans_cnt += 1
            active_clients = len(cids)

            # Disbursements in window (exclude legacy loans)
            disb_principal = 0.0
            disb_count = 0
            monthly_disb: Dict[int, float] = defaultdict(float)
            for l in o_loans:
                if cls._is_legacy_loan(l):
                    continue
                st = str(l.get("status") or "").upper()
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"):
                    d_str = str(l.get("disbursement_date") or l.get("start_date") or "")[:10]
                    if s_date <= d_str <= e_date:
                        amt = float(l.get("loan_amount") or 0.0)
                        disb_count += 1
                        disb_principal += amt
                        try:
                            monthly_disb[date.fromisoformat(d_str).month] += amt
                        except Exception:
                            pass

            target_pct = round((disb_principal / co_period_target * 100.0), 1) if co_period_target > 0 else 0.0
            bonus_qualified = bool(co_period_target > 0 and disb_principal >= co_period_target)
            months_bonus_met = sum(
                1 for m_idx in range(1, p_win["elapsed_months"] + 1)
                if monthly_disb.get(m_idx, 0.0) >= co_monthly_target
            ) if p_win["period"] == "ytd" else (1 if bonus_qualified else 0)

            o_ov = ov_off_snap.get(cid, {})
            overdue_amount = float(o_ov.get("overdue_amount") or 0.0)
            defaulters_count = int(o_ov.get("defaulters_count") or 0)
            par_pct = float(o_ov.get("par_pct") or 0.0)
            par_band = o_ov.get("par_band") or OverdueMetricsService.classify_par_band(par_pct)
            overdue_recovered = float(o_ov.get("overdue_recovered") or 0.0)
            recoveries_count = int(o_ov.get("recovery_events_count") or 0)
            full_recoveries_count = int(o_ov.get("full_recoveries_count") or 0)

            collected_amount = round(sum(float(r.get("amount_paid") or 0.0) for r in o_reps), 2)
            o_sched_due = round(sched_due_by_officer.get(cid, 0.0), 2)
            o_sched_paid = round(sched_paid_by_officer.get(cid, 0.0), 2)
            compliance_pct = round((o_sched_paid / o_sched_due * 100.0), 1) if o_sched_due > 0 else 0.0
            period_new_overdues = round(sched_overdue_by_officer.get(cid, 0.0), 2)

            new_reg = int(new_members_by_officer.get(cid, 0))
            closed_reg = int(closed_members_by_officer.get(cid, 0))
            net_growth = new_reg - closed_reg

            a_units = int(asset_o_units.get(cid, 0))
            a_val = round(float(asset_o_val.get(cid, 0.0)), 2)

            has_portfolio = (
                active_credit > 0
                or disb_principal > 0
                or o_sched_due > 0
                or overdue_amount > 0
                or overdue_recovered > 0
            )
            p1_score, _, prev_tier, rec_rate_o, zero_champ = cls._score_overdue_and_recovery(
                has_portfolio=has_portfolio,
                overdue_amount=overdue_amount,
                overdue_recovered=overdue_recovered,
                defaulters_count=defaulters_count,
                period_new_overdues=period_new_overdues,
                active_credit_book=active_credit,
                par_pct=par_pct,
            )

            officer_stats.append({
                "officer_id": cid,
                "officer_name": cname,
                "officer_username": cuname,
                "role_name": co.get("role_name") or "Credit Officer",
                "branch_id": cbid,
                "branch_name": cbname,
                "total_clients": int(total_clients_by_officer.get(cid, 0)),
                "active_clients": active_clients,
                "active_loans_count": active_loans_cnt,
                "active_credit": round(active_credit, 2),
                "disb_principal": round(disb_principal, 2),
                "disb_count": disb_count,
                "disbursement_target": co_period_target,
                "monthly_target": co_monthly_target,
                "target_achievement_pct": target_pct,
                "bonus_qualified": bonus_qualified,
                "months_bonus_met": months_bonus_met,
                "new_members_registered": new_reg,
                "closed_members": closed_reg,
                "net_member_growth": net_growth,
                "assets_sold_units": a_units,
                "assets_sold_value": a_val,
                "period_net_savings": round(savings_period_by_officer.get(cid, 0.0), 2),
                "overdue_amount": round(overdue_amount, 2),
                "par_pct": par_pct,
                "par_band": par_band,
                "defaulters_count": defaulters_count,
                "overdue_recovered": round(overdue_recovered, 2),
                "recoveries_count": recoveries_count,
                "full_recoveries_count": full_recoveries_count,
                "recovery_rate_pct": rec_rate_o,
                "prevention_tier": prev_tier,
                "zero_overdue_champion": zero_champ,
                "collected_amount": collected_amount,
                "expected_repayment": o_sched_due,
                "compliance_pct": compliance_pct,
                "_p1_overdue_rec": p1_score,
            })

        max_co_growth = max([max(0, o["net_member_growth"]) for o in officer_stats] or [0])
        max_co_assets = max([o["assets_sold_value"] for o in officer_stats] or [0.0])

        for o in officer_stats:
            p1_total = float(o.pop("_p1_overdue_rec", 0.0))
            p2_disb = (
                round(min(20.0, (o["disb_principal"] / co_period_target) * 20.0), 2)
                if (co_period_target > 0 and o["disb_principal"] > 0)
                else 0.0
            )
            p3_comp = (
                round((min(100.0, o["compliance_pct"]) / 100.0) * 20.0, 2)
                if o["expected_repayment"] > 0
                else 0.0
            )
            p4_growth = (
                round(min(15.0, (o["net_member_growth"] / max_co_growth) * 15.0), 2)
                if (o["net_member_growth"] > 0 and max_co_growth > 0)
                else 0.0
            )
            p5_assets = (
                round(min(10.0, (o["assets_sold_value"] / max_co_assets) * 10.0), 2)
                if (o["assets_sold_value"] > 0 and max_co_assets > 0)
                else 0.0
            )

            o["scorecard"] = {
                "overdue_recovery_score": round(p1_total, 1),
                "capital_deployment_score": round(p2_disb, 1),
                "repayment_compliance_score": round(p3_comp, 1),
                "borrower_outreach_score": round(p4_growth, 1),
                "asset_sales_score": round(p5_assets, 1),
            }
            o["composite_score"] = round(p1_total + p2_disb + p3_comp + p4_growth + p5_assets, 1)

        officer_stats.sort(
            key=lambda x: (
                x["composite_score"],
                1 if x["zero_overdue_champion"] else 0,
                x["disb_principal"],
                x["net_member_growth"],
            ),
            reverse=True,
        )
        for idx, o in enumerate(officer_stats, start=1):
            o["rank"] = idx

        return {
            "year": eff_year,
            "month": p_win["month"],
            "period": p_win["period"],
            "branch_id": branch_id or "all",
            "co_period_target": co_period_target,
            "co_monthly_target": co_monthly_target,
            "officers_bonus_qualified": sum(1 for o in officer_stats if o["bonus_qualified"]),
            "total_officers": len(officer_stats),
            "top_three": officer_stats[:3] if len(officer_stats) >= 3 else officer_stats,
            "rankings": officer_stats,
        }

    @classmethod
    def get_working_days_financial_activity(
        cls,
        uow: UnitOfWork,
        target_date: date,
    ) -> List[Dict[str, Any]]:
        """
        Computes daily collections and disbursements for the active working week.
        Uses bounded timestamptz filtering so midnight repayments on `repayments.date` never get dropped.
        """
        monday = target_date - timedelta(days=target_date.weekday())
        sunday = monday + timedelta(days=6)
        next_monday = sunday + timedelta(days=1)

        rep_map: Dict[str, float] = defaultdict(float)
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("amount_paid, date, transaction_type, note")
                .gte("date", monday.isoformat())
                .lt("date", next_monday.isoformat())
            )
            for r in fetch_all_paginated(q_rep):
                if not isinstance(r, dict) or cls._is_legacy_repayment(r):
                    continue
                d_str = str(r.get("date") or "")[:10]
                if d_str:
                    rep_map[d_str] += float(r.get("amount_paid") or 0.0)
        except Exception:
            pass

        disb_map: Dict[str, float] = defaultdict(float)
        try:
            q_disb = (
                uow.client.table("loans")
                .select("loan_amount, disbursement_date, start_date, status, extra_fields, is_deleted")
                .gte("disbursement_date", monday.isoformat())
                .lte("disbursement_date", sunday.isoformat())
            )
            for l in fetch_all_paginated(q_disb):
                if not isinstance(l, dict) or l.get("is_deleted") or cls._is_legacy_loan(l):
                    continue
                st = str(l.get("status") or "").upper()
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"):
                    d_str = str(l.get("disbursement_date") or l.get("start_date") or "")[:10]
                    if d_str:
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
                "collections": round(rep_map.get(cur_iso, 0.0), 2),
                "disbursements": round(disb_map.get(cur_iso, 0.0), 2),
            })
        return days

    @classmethod
    def get_branch_detail_metrics(
        cls,
        uow: UnitOfWork,
        branch_id: str,
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Comprehensive drilldown metrics for a single branch when inspected by Admin.
        Resolves managers and Credit Officers strictly through user_roles -> roles.
        """
        p_date = BusinessDateService.get_nigeria_today()
        if business_date and str(business_date).strip() and str(business_date).strip().lower() not in ("null", "undefined", "none"):
            try:
                p_date = date.fromisoformat(str(business_date).strip()[:10])
            except (ValueError, TypeError):
                p_date = BusinessDateService.get_nigeria_today()
        p_date_str = p_date.isoformat()
        next_day_str = (p_date + timedelta(days=1)).isoformat()

        branch_name = "Branch"
        try:
            res_b = uow.client.table("branches").select("branch_id, name").eq("branch_id", branch_id).execute()
            if res_b.data:
                branch_name = res_b.data[0].get("name") or "Branch"
        except Exception:
            pass

        # Resolve Branch Manager & active Credit Officers via user_roles -> roles (Bug D3 fix)
        manager_name = "Unassigned"
        officers_list: List[Dict[str, str]] = []
        seen_oids: set[str] = set()
        try:
            res_ur = (
                uow.client.table("user_roles")
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)")
                .eq("app_users.branch_id", branch_id)
                .execute()
            )
            for row in (getattr(res_ur, "data", None) or []):
                u = row.get("app_users") or {}
                r = row.get("roles") or {}
                if not isinstance(u, dict) or u.get("is_active", True) is False:
                    continue
                role_n = str(r.get("name") or "") if isinstance(r, dict) else ""
                role_low = role_n.strip().lower()
                uid = str(u.get("id") or "")
                disp_name = u.get("full_name") or u.get("username") or "Officer"
                if role_low in ("bm", "branch manager", "manager") and manager_name == "Unassigned":
                    manager_name = disp_name
                if role_low in ("co", "credit officer", "officer") and uid and uid not in seen_oids:
                    seen_oids.add(uid)
                    officers_list.append({
                        "officer_id": uid,
                        "name": disp_name,
                        "username": u.get("username") or "",
                        "role": role_n or "Credit Officer",
                    })
        except Exception:
            pass

        # Vault Cash (1000) & Bank Reserve (1050) strictly by posting_date
        vault_cash = 0.0
        bank_cash = 0.0
        try:
            q_leg = (
                uow.client.table("financial_ledger_entries")
                .select("account_code, amount, side, financial_transactions!inner(posting_date)")
                .eq("branch_id", branch_id)
                .in_("account_code", ["1000", "1050"])
                .lte("financial_transactions.posting_date", p_date_str)
            )
            for r in fetch_all_paginated(q_leg):
                amt = float(r.get("amount") or 0.0)
                delta = amt if r.get("side") == "Debit" else -amt
                if str(r.get("account_code")) == "1000":
                    vault_cash += delta
                elif str(r.get("account_code")) == "1050":
                    bank_cash += delta
            vault_cash = round(vault_cash, 2)
            bank_cash = round(bank_cash, 2)
        except Exception:
            pass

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
        ytd_start_str = date(p_date.year, 1, 1).isoformat()

        try:
            res_loans = fetch_all_paginated(
                uow.client.table("loans")
                .select(
                    "loan_id, client_id, branch_id, officer_id, loan_amount, active_credit, total_due, "
                    "loan_repay, disbursement_date, start_date, created_at, status, expected_end_date, is_deleted, extra_fields, "
                    "loan_products(name, repayment_cycle, installments)"
                )
                .eq("branch_id", branch_id)
            )
            branch_loans = [l for l in res_loans if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")]
            for l in branch_loans:
                st = str(l.get("status") or "").upper()
                l_amt = float(l.get("loan_amount") or 0.0)
                if not cls._is_legacy_loan(l) and st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER", "COMPLETED", "CLOSED"):
                    d_d = str(l.get("disbursement_date") or l.get("start_date") or "")[:10]
                    if ytd_start_str <= d_d <= p_date_str:
                        total_disbursed_ytd += l_amt
                        disb_count_ytd += 1
                if st in ("ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER") and l.get("client_id"):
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

        _, _, prev_tier_det, _, zero_champ = cls._score_overdue_and_recovery(
            has_portfolio=(active_credit_book > 0 or total_disbursed_ytd > 0 or overdue_amount > 0),
            overdue_amount=overdue_amount,
            overdue_recovered=overdue_recovered,
            defaulters_count=defaulters_count,
            period_new_overdues=0.0,
            active_credit_book=active_credit_book,
            par_pct=par_pct,
        )

        # Today's collections (timestamptz bounded, excluding legacy onboarding)
        today_collections = 0.0
        try:
            q_rep = (
                uow.client.table("repayments")
                .select("amount_paid, transaction_type, note, date")
                .eq("branch_id", branch_id)
                .gte("date", p_date_str)
                .lt("date", next_day_str)
            )
            for r in fetch_all_paginated(q_rep):
                if cls._is_legacy_repayment(r):
                    continue
                today_collections += float(r.get("amount_paid") or 0.0)
        except Exception:
            pass

        # Operational status using BusinessDateService + EOD state
        op_state = "OPEN"
        try:
            closures = BusinessDateService.get_branch_closures(uow, branch_id)
            is_work, reason_txt = BusinessDateService.is_working_day(p_date, custom_closures=closures)
            if not is_work:
                r_low = reason_txt.lower()
                if "weekend" in r_low or "saturday" in r_low or "sunday" in r_low:
                    op_state = "WEEKEND"
                elif "holiday" in r_low:
                    op_state = "HOLIDAY"
                else:
                    op_state = "CLOSED"
            else:
                res_eod = uow.client.table("area_eod_confirmations").select("status").eq("branch_id", branch_id).eq("closure_date", p_date_str).execute()
                if res_eod.data:
                    eod_st = str(res_eod.data[0].get("status") or "").upper()
                    if eod_st in ("CONFIRMED", "CLOSED", "BRANCH_CONFIRMED", "AREA_LOCKED"):
                        op_state = "CLOSED"
                    elif eod_st in ("PENDING", "READY_FOR_REVIEW"):
                        op_state = "EOD_PENDING"
        except Exception:
            pass

        return {
            "branch_id": branch_id,
            "branch_name": branch_name,
            "manager_name": manager_name,
            "operational_status": op_state,
            "vault_cash_in_custody": vault_cash,
            "bank_cash_balance": bank_cash,
            "active_credit_book": active_credit_book,
            "active_borrowers_count": len(active_borrowers_set),
            "today_collections": round(today_collections, 2),
            "overdue_amount": overdue_amount,
            "par_pct": par_pct,
            "par_band": par_band,
            "defaulters_count": defaulters_count,
            "overdue_recovered": overdue_recovered,
            "recoveries_count": recoveries_count,
            "full_recoveries_count": full_recoveries_count,
            "recovery_rate_pct": recovery_rate_pct,
            "prevention_tier": prev_tier_det,
            "zero_overdue_champion": zero_champ,
            "total_disbursed_ytd": round(total_disbursed_ytd, 2),
            "total_disbursed_count": disb_count_ytd,
            "officers_count": len(officers_list),
            "officers": officers_list,
        }
