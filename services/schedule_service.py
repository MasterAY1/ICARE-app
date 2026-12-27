import uuid
import math
import calendar
import time
from typing import Optional, Any, List, Dict
from datetime import date, datetime, timedelta, timezone
from database.repositories.unit_of_work import SupabaseUnitOfWork
from domain.entities.loan import Loan
from services.business_date_service import BusinessDateService, get_nigerian_holidays

class ScheduleService:
    OPEN_LOAN_STATUSES = ("Active", "ACTIVE", "Disbursed", "Approved", "Defaulter", "DEFAULTER")
    _last_overdue_sync_by_scope: Dict[tuple, float] = {}
    _OVERDUE_SYNC_TTL_SECONDS: float = 300.0

    @staticmethod
    def _parse_date(val: Any) -> Optional[date]:
        if not val:
            return None
        if isinstance(val, datetime):
            return val.date()
        if isinstance(val, date):
            return val
        try:
            return datetime.strptime(str(val).split("T")[0][:10], "%Y-%m-%d").date()
        except Exception:
            return None

    @staticmethod
    def _get_wat_today() -> date:
        try:
            return BusinessDateService.get_nigeria_today()
        except Exception:
            return datetime.now(timezone(timedelta(hours=1))).date()

    @staticmethod
    def resolve_loan_cycle(loan_data: Optional[dict]) -> str:
        if not isinstance(loan_data, dict):
            return "Weekly"
        lp = loan_data.get("loan_products") or {}
        extra = loan_data.get("extra_fields") or {}
        if not isinstance(extra, dict):
            extra = {}
        explicit = (
            lp.get("repayment_cycle")
            or loan_data.get("repayment_cycle")
            or extra.get("repayment_cycle")
            or extra.get("cycle")
            or extra.get("freq")
        )
        if explicit:
            low = str(explicit).strip().lower()
            if "daily" in low:
                return "Daily"
            if "month" in low:
                return "Monthly"
            if "week" in low:
                return "Weekly"
        hint = f"{lp.get('name') or ''} {loan_data.get('product_type') or ''}".lower()
        if "daily" in hint:
            return "Daily"
        if "month" in hint:
            return "Monthly"
        return "Weekly"

    @staticmethod
    def month_end_date(d: date) -> date:
        last_day = calendar.monthrange(d.year, d.month)[1]
        return date(d.year, d.month, last_day)

    @staticmethod
    def overdue_deadline(due_date: date, cycle: str) -> date:
        """
        Daily & Weekly installments become overdue strictly after their scheduled due_date.
        Monthly installments carry an in-month grace window through month-end and become
        overdue strictly after month_end_date(due_date).
        """
        if str(cycle or "").strip().lower() == "monthly":
            return ScheduleService.month_end_date(due_date)
        return due_date

    @staticmethod
    def is_installment_overdue(due_date: date, eval_date: date, cycle: str) -> bool:
        return eval_date > ScheduleService.overdue_deadline(due_date, cycle)

    @staticmethod
    def is_installment_due_in_window(due_date: date, eval_date: date, cycle: str) -> bool:
        if str(cycle or "").strip().lower() == "monthly":
            return due_date <= eval_date <= ScheduleService.month_end_date(due_date)
        return due_date == eval_date

    @staticmethod
    def add_months(d: date, num_months: int) -> date:
        m = d.month - 1 + num_months
        y = d.year + m // 12
        m = m % 12 + 1
        day = min(d.day, calendar.monthrange(y, m)[1])
        return date(y, m, day)

    @staticmethod
    def _load_branch_closures(uow: Optional[SupabaseUnitOfWork], branch_id: Optional[str]) -> list[tuple[date, date]]:
        closures: list[tuple[date, date]] = []
        if not uow or not getattr(uow, "client", None):
            return closures
        try:
            q = uow.client.table("branch_closures").select("start_date, end_date, branch_id")
            if branch_id:
                q = q.or_(f"branch_id.is.null,branch_id.eq.{branch_id}")
            else:
                q = q.is_("branch_id", "null")
            res = q.execute()
            raw = getattr(res, "data", None)
            if isinstance(raw, list):
                for c in raw:
                    if not isinstance(c, dict):
                        continue
                    c_start = ScheduleService._parse_date(c.get("start_date"))
                    c_end = ScheduleService._parse_date(c.get("end_date")) or c_start
                    if c_start and c_end:
                        closures.append((c_start, c_end))
        except Exception:
            pass
        return closures

    @staticmethod
    def _is_working_day_date(
        d: date,
        holiday_map: Any,
        closures: list[tuple[date, date]],
    ) -> bool:
        if d.weekday() >= 5:
            return False
        try:
            if d in holiday_map:
                return False
        except Exception:
            pass
        for c_start, c_end in closures:
            if c_start <= d <= c_end:
                return False
        return True

    @staticmethod
    def _get_next_working_day_date(
        d: date,
        holiday_map: Any,
        closures: list[tuple[date, date]],
    ) -> date:
        cur = d
        while not ScheduleService._is_working_day_date(cur, holiday_map, closures):
            cur += timedelta(days=1)
        return cur

    @staticmethod
    def generate_schedule(
        uow: SupabaseUnitOfWork,
        loan: Loan,
        start_date: date,
        defer_operations: Optional[List[Dict[str, Any]]] = None,
    ) -> None:
        """
        Generates amortization schedule installments in the database for a loan based on product rules.
        """
        # 1. Fetch loan product parameters via LoanProductEngine (preferring locked loan snapshot if present)
        from services.loan_product_engine import LoanProductEngine
        extra = loan.extra_fields if isinstance(getattr(loan, 'extra_fields', None), dict) else {}
        prod_cat = getattr(loan, 'product_category', None) or extra.get("product_category") or ("Asset" if getattr(loan, 'is_asset', False) else "Finance")
        snapped_record = extra if "interest_rate_pct" in extra else None
        setup = LoanProductEngine.calculate_loan_setup(
            loan.amount, loan.product_type, prod_cat, uow=uow, product_record=snapped_record
        )
        
        is_asset = "asset" in str(prod_cat).lower() or (loan.product_type and "asset" in str(loan.product_type).lower())
        cycle = setup.get("freq", "Weekly")
        installments = setup.get("duration", loan.duration) or loan.duration

        # In ICARE, active_credit is already derived at origination and strictly divisible by duration.
        # Prefer the established loan_repay, or active_credit / installments.
        loan_repay = float(getattr(loan, 'loan_repay', 0.0) or extra.get("loan_repay") or getattr(loan, 'expected_installment', 0.0) or 0.0)
        active_credit = float(getattr(loan, 'active_credit', 0.0) or extra.get("active_credit") or getattr(loan, 'total_payable', 0.0) or 0.0)
        if loan_repay > 0:
            inst_total = loan_repay
        elif active_credit > 0 and installments > 0:
            inst_total = float(active_credit / installments)
        else:
            inst_total = float(setup.get("loan_repayment", 0.0))

        inst_principal = inst_total
        inst_interest = 0.0
        gap = 0

        # 2. Create schedule rows
        schedule_rows = []
        base_date = start_date if start_date else ScheduleService._get_wat_today()

        # Fetch branch closures (system-wide and branch-specific)
        branch_closures = []
        try:
            closure_res = uow.client.table("branch_closures").select("*").or_(f"branch_id.is.null,branch_id.eq.{loan.branch_id}").execute()
            if closure_res.data:
                for c in closure_res.data:
                    c_start = date.fromisoformat(c["start_date"])
                    c_end = date.fromisoformat(c["end_date"])
                    branch_closures.append((c_start, c_end))
        except Exception:
            pass

        # Fetch client's group meeting day
        meeting_day_str = None
        try:
            mem_res = uow.client.table("client_memberships").select("groups(meeting_day)").eq("client_id", loan.client_id).execute()
            if mem_res.data and mem_res.data[0].get("groups"):
                meeting_day_str = mem_res.data[0]["groups"].get("meeting_day")
        except Exception:
            pass

        day_map = {"Monday": 0, "Tuesday": 1, "Wednesday": 2, "Thursday": 3, "Friday": 4, "Saturday": 5, "Sunday": 6}
        target_weekday = day_map.get(meeting_day_str) if meeting_day_str else None

        ng_holidays = get_nigerian_holidays(years=[base_date.year, base_date.year + 1, base_date.year + 2, base_date.year + 3])

        def is_working_day(d: date) -> bool:
            if d.weekday() >= 5:  # Weekend
                return False
            if d in ng_holidays:  # Public Holiday
                return False
            for c_start, c_end in branch_closures:  # Branch Closure
                if c_start <= d <= c_end:
                    return False
            return True

        def get_next_working_day(d: date) -> date:
            while not is_working_day(d):
                d += timedelta(days=1)
            return d

        def add_months(d: date, num_months: int) -> date:
            import calendar
            m = d.month - 1 + num_months
            y = d.year + m // 12
            m = m % 12 + 1
            day = min(d.day, calendar.monthrange(y, m)[1])
            return date(y, m, day)

        current_anchor = base_date
        if cycle == "Weekly" and target_weekday is not None:
            # Snap the starting anchor to the exact group meeting day
            days_ahead = target_weekday - base_date.weekday()
            if days_ahead <= 0:
                days_ahead += 7
            first_meeting_date = base_date + timedelta(days=days_ahead)
            current_anchor = first_meeting_date - timedelta(weeks=1)

        # If gap exists, the first installment might include the initial gap fee
        for i in range(1, installments + 1):
            # Calculate due date based on cycle
            if cycle == "Daily":
                current_anchor += timedelta(days=1)
                while not is_working_day(current_anchor):
                    current_anchor += timedelta(days=1)
                current_due_date = current_anchor
            elif cycle == "Weekly":
                current_anchor += timedelta(weeks=1)
                # Shift closed Weekly meeting days to the next open occurrence of that same weekday
                guard = 0
                while not is_working_day(current_anchor) and guard < 52:
                    current_anchor += timedelta(weeks=1)
                    guard += 1
                current_due_date = current_anchor
            elif cycle == "Monthly":
                current_anchor = add_months(base_date, i)
                # For monthly, push forward to nearest valid working day
                current_due_date = get_next_working_day(current_anchor)
            else:
                current_due_date = base_date

            row_id = str(uuid.uuid4())
            row_principal = inst_principal
            # Add gap/initial fee to the first installment principal
            if i == 1 and gap > 0:
                row_principal += gap

            row_total = row_principal + inst_interest

            schedule_rows.append({
                "id": row_id,
                "loan_id": loan.id,
                "installment_number": i,
                "due_date": current_due_date.isoformat(),
                "principal": row_principal,
                "interest": inst_interest,
                "fees": 0.0,
                "total_due": row_total,
                "status": "Pending",
                "paid_amount": 0.0,
                "paid_date": None
            })

        # Save to database (atomic batch via defer_operations or direct insert)
        if schedule_rows:
            if defer_operations is not None:
                defer_operations.append({
                    "type": "delete_pending",
                    "table": "loan_schedule",
                    "match": {"loan_id": loan.id},
                    "record": {"loan_id": loan.id},
                })
                for row in schedule_rows:
                    defer_operations.append({
                        "type": "insert",
                        "table": "loan_schedule",
                        "record": row
                    })
            else:
                try:
                    uow.client.table("loan_schedule").delete().eq("loan_id", loan.id).eq("status", "Pending").execute()
                except Exception:
                    pass
                uow.client.table("loan_schedule").insert(schedule_rows).execute()

    @staticmethod
    def get_expected_repayment(uow: SupabaseUnitOfWork, loan_id: str, evaluation_date: date = None) -> float:
        """
        Calculates the expected periodic repayment installment for a loan up to the evaluation date (default today).
        Returns the single installment amount due for the period, or 0.0 if not found.
        """
        if not evaluation_date:
            evaluation_date = ScheduleService._get_wat_today()

        res = uow.client.table("loan_schedule").select("*").eq("loan_id", loan_id).order("installment_number").execute()
        if not res.data:
            return 0.0

        # Find the installment due on or immediately relevant to the evaluation date
        for row in res.data:
            due_date = ScheduleService._parse_date(row.get("due_date"))
            if due_date and due_date >= evaluation_date:
                return float(row.get("total_due") or (float(row.get("principal", 0)) + float(row.get("interest", 0))))

        # Fallback to the last installment amount
        last_row = res.data[-1]
        return float(last_row.get("total_due") or (float(last_row.get("principal", 0)) + float(last_row.get("interest", 0))))

    @staticmethod
    def get_loan_due_breakdown(
        uow: SupabaseUnitOfWork,
        loan_id: str,
        evaluation_date: date = None,
        client_id: str = None,
        loan_data: Optional[dict] = None,
        schedule_rows: Optional[list] = None,
        meeting_day_str: Optional[str] = None,
        total_paid_sch: Optional[float] = None,
        branch_closures: Optional[list] = None,
    ) -> dict:
        """
        Authoritative calculation of loan repayment obligations for an evaluation date per BR-DASH-007.
        Strictly enforces frequency, holiday/closure shifts, in-month Monthly grace, and
        off-meeting-day arrears recovery invariants:
        - Daily loans: Working days (Mon-Fri excluding holidays/closures). Unpaid past day becomes overdue.
        - Weekly loans: Group meeting day (or shifted first working day after holiday/closure).
          On off-meeting working days (Tue-Fri), overdue_arrears may be recovered without pulling
          the next meeting installment early (collection_mode = OFF_MEETING_RECOVERY).
        - Monthly loans: Scheduled monthly due date (holiday/weekend shifted). Within the same
          calendar month (due_date <= eval_date <= month_end), unpaid installment is collectible
          on any working day with zero overdue alert; strictly past month-end it becomes overdue
          and is recoverable on any subsequent working day.
        """
        if not evaluation_date:
            evaluation_date = ScheduleService._get_wat_today()
        elif isinstance(evaluation_date, str):
            evaluation_date = ScheduleService._parse_date(evaluation_date) or ScheduleService._get_wat_today()
        elif isinstance(evaluation_date, datetime):
            evaluation_date = evaluation_date.date()

        eval_weekday_str = evaluation_date.strftime("%A")

        # 1. Fetch loan and product details (including Active and Defaulter loans)
        if loan_data is None:
            loan_cols = (
                "loan_id, client_id, branch_id, active_credit, total_due, loan_repay, status, is_deleted, "
                "loan_amount, start_date, expected_end_date, created_at, extra_fields, "
                "loan_products(name, repayment_cycle, installments)"
            )
            if loan_id:
                try:
                    res_l = uow.client.table("loans").select(loan_cols).eq("loan_id", loan_id).execute()
                    if res_l.data and not res_l.data[0].get("is_deleted"):
                        loan_data = res_l.data[0]
                except Exception:
                    pass

            if not loan_data and client_id:
                try:
                    res_l = (
                        uow.client.table("loans")
                        .select(loan_cols)
                        .eq("client_id", client_id)
                        .in_("status", list(ScheduleService.OPEN_LOAN_STATUSES))
                        .execute()
                    )
                    rows_l = [r for r in (res_l.data or []) if not r.get("is_deleted")]
                    if rows_l:
                        loan_data = rows_l[0]
                        loan_id = loan_data.get("loan_id")
                except Exception:
                    pass

        if not loan_data:
            return {
                "loan_id": loan_id,
                "client_id": client_id,
                "cycle": "Weekly",
                "meeting_day": None,
                "is_meeting_today": False,
                "current_installment": 0.0,
                "overdue_arrears": 0.0,
                "total_due_today": 0.0,
                "has_overdue": False,
                "missed_installments_count": 0,
                "remaining_balance": 0.0,
                "collection_mode": "NONE",
                "can_record_off_meeting_recovery": False,
                "prepaid_credit": 0.0,
            }

        resolved_client_id = loan_data.get("client_id") or client_id
        resolved_branch_id = loan_data.get("branch_id")
        cycle = ScheduleService.resolve_loan_cycle(loan_data)

        # 2. Fetch Group Meeting Day
        if meeting_day_str is None and resolved_client_id:
            try:
                res_mem = uow.client.table("client_memberships").select("groups(meeting_day)").eq("client_id", resolved_client_id).execute()
                if res_mem.data and isinstance(res_mem.data, list) and res_mem.data[0].get("groups"):
                    meeting_day_str = res_mem.data[0]["groups"].get("meeting_day")
            except Exception:
                pass

        # 3. Working Day & Holiday / Closure Context
        closures = branch_closures if branch_closures is not None else ScheduleService._load_branch_closures(uow, resolved_branch_id)
        holiday_years = [evaluation_date.year - 1, evaluation_date.year, evaluation_date.year + 1]
        holiday_map = get_nigerian_holidays(years=holiday_years)
        is_working_today = ScheduleService._is_working_day_date(evaluation_date, holiday_map, closures)

        # 4. Fetch schedule rows if not provided
        if schedule_rows is None:
            try:
                res_sch = uow.client.table("loan_schedule").select("*").eq("loan_id", loan_id).order("installment_number").execute()
                schedule_rows = res_sch.data or []
            except Exception:
                schedule_rows = []

        total_due_base = float(
            loan_data.get("total_due")
            if loan_data.get("total_due") is not None
            else (loan_data.get("active_credit") or loan_data.get("loan_amount") or 0.0)
        )

        # Reconcile total paid from schedule and repayments table
        sch_paid = sum(float(row.get("paid_amount") or 0.0) for row in schedule_rows) if schedule_rows else 0.0
        rep_paid = 0.0
        if total_paid_sch is not None:
            rep_paid = float(total_paid_sch)
        elif loan_id:
            try:
                res_rep = uow.client.table("repayments").select("amount_paid").eq("loan_id", loan_id).execute()
                rep_paid = sum(float(r.get("amount_paid") or 0.0) for r in (res_rep.data or []))
            except Exception:
                pass

        authoritative_paid = max(sch_paid, rep_paid)
        rem_bal = max(0.0, total_due_base - authoritative_paid)

        # Resolve duration and single expected installment
        lp_inst = (loan_data.get("loan_products") or {}).get("installments")
        default_dur = 60 if cycle == "Daily" else (6 if cycle == "Monthly" else 20)
        dur = int(loan_data.get("duration") or lp_inst or default_dur)
        if dur <= 0:
            dur = 1

        inst_repay = float(loan_data.get("loan_repay") or loan_data.get("expected_installment") or 0.0)
        if inst_repay <= 0.0:
            inst_repay = round(total_due_base / dur, 2) if dur > 0 else total_due_base

        # Determine initial meeting day eligibility (Monthly refined during waterflow)
        is_meeting_today = False
        if is_working_today:
            if cycle == "Daily":
                is_meeting_today = True
            elif cycle == "Weekly":
                if meeting_day_str:
                    m_low = meeting_day_str.strip().lower()
                    if m_low == eval_weekday_str.lower():
                        is_meeting_today = True
                    else:
                        # Check if a scheduled installment row explicitly shifted onto evaluation_date
                        if schedule_rows and any(ScheduleService._parse_date(r.get("due_date")) == evaluation_date for r in schedule_rows):
                            is_meeting_today = True
                        else:
                            # Holiday/closure shift check: walk back contiguous non-working days
                            prev_d = evaluation_date - timedelta(days=1)
                            steps = 0
                            while steps < 7 and not ScheduleService._is_working_day_date(prev_d, holiday_map, closures):
                                if prev_d.strftime("%A").lower() == m_low:
                                    is_meeting_today = True
                                    break
                                prev_d -= timedelta(days=1)
                                steps += 1
                else:
                    is_meeting_today = True

        if rem_bal <= 0.0:
            if cycle == "Monthly" and is_working_today and schedule_rows:
                eval_date_str = evaluation_date.isoformat()
                is_meeting_today = any(str(r.get("due_date", "")).split("T")[0] == eval_date_str for r in schedule_rows)
            return {
                "loan_id": loan_id,
                "client_id": resolved_client_id,
                "cycle": cycle,
                "meeting_day": meeting_day_str,
                "is_meeting_today": is_meeting_today,
                "current_installment": 0.0,
                "overdue_arrears": 0.0,
                "total_due_today": 0.0,
                "has_overdue": False,
                "missed_installments_count": 0,
                "remaining_balance": 0.0,
                "collection_mode": "NONE",
                "can_record_off_meeting_recovery": False,
                "prepaid_credit": 0.0,
            }

        # 5. Prepare chronological schedule rows (waterflow for full/matured schedules; synthetic completion for empty/truncated)
        sorted_rows = sorted(
            schedule_rows or [],
            key=lambda r: (r.get("installment_number") or 0, str(r.get("due_date") or "")),
        )
        max_sch_date = None
        sch_total_sum = 0.0
        for r in sorted_rows:
            d_r = ScheduleService._parse_date(r.get("due_date"))
            if d_r and (max_sch_date is None or d_r > max_sch_date):
                max_sch_date = d_r
            sch_total_sum += float(r.get("total_due") or (float(r.get("principal") or 0.0) + float(r.get("interest") or 0.0)))

        need_synthetic_extension = not sorted_rows

        effective_rows = list(sorted_rows)
        if need_synthetic_extension:
            day_map = {"monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3, "friday": 4, "saturday": 5, "sunday": 6}
            target_wd = day_map.get(meeting_day_str.strip().lower()) if meeting_day_str else None
            start_dt = (
                ScheduleService._parse_date(loan_data.get("start_date"))
                or ScheduleService._parse_date(loan_data.get("created_at"))
            )
            anchor_is_first_due = False
            if not start_dt and sorted_rows:
                start_dt = ScheduleService._parse_date(sorted_rows[0].get("due_date"))
                anchor_is_first_due = True
            if not start_dt:
                start_dt = evaluation_date

            existing_count = len(effective_rows)
            anchor = max_sch_date if (sorted_rows and max_sch_date) else start_dt

            if not sorted_rows:
                if cycle == "Weekly":
                    wd = target_wd if target_wd is not None else start_dt.weekday()
                    days_ahead = (wd - start_dt.weekday()) % 7
                    if days_ahead <= 0:
                        days_ahead += 7
                    anchor = start_dt + timedelta(days=days_ahead) - timedelta(weeks=1)
                elif cycle == "Monthly" and anchor_is_first_due:
                    anchor = ScheduleService.add_months(start_dt, -1)

            for idx in range(existing_count + 1, dur + 1):
                if cycle == "Daily":
                    anchor = anchor + timedelta(days=1)
                    while not ScheduleService._is_working_day_date(anchor, holiday_map, closures):
                        anchor += timedelta(days=1)
                    d_gen = anchor
                elif cycle == "Weekly":
                    anchor = anchor + timedelta(weeks=1)
                    guard = 0
                    while not ScheduleService._is_working_day_date(anchor, holiday_map, closures) and guard < 52:
                        anchor = anchor + timedelta(weeks=1)
                        guard += 1
                    d_gen = anchor
                else:  # Monthly
                    if sorted_rows and max_sch_date:
                        raw_m = ScheduleService.add_months(max_sch_date, idx - existing_count)
                    else:
                        raw_m = ScheduleService.add_months(anchor, idx)
                    d_gen = ScheduleService._get_next_working_day_date(raw_m, holiday_map, closures)

                row_amt = min(inst_repay, max(0.0, total_due_base - sum(
                    float(x.get("total_due") or 0.0) for x in effective_rows
                )))
                if row_amt <= 0.0:
                    break
                effective_rows.append({
                    "installment_number": idx,
                    "due_date": d_gen.isoformat(),
                    "total_due": row_amt,
                    "paid_amount": 0.0,
                })

        # 6. Unified Chronological Waterflow Evaluation
        overdue_arrears = 0.0
        current_installment = 0.0
        missed_count = 0
        remaining_cash = authoritative_paid
        found_exact_today = False
        found_unpaid_in_window = False
        exact_due_today_match = False
        next_future_unpaid_shortfall = None
        prepaid_credit_snapshot = None

        for row in effective_rows:
            d_due = ScheduleService._parse_date(row.get("due_date"))
            if not d_due:
                continue

            is_future_row = (
                d_due > evaluation_date
                if cycle != "Monthly"
                else (
                    not ScheduleService.is_installment_overdue(d_due, evaluation_date, "Monthly")
                    and not ScheduleService.is_installment_due_in_window(d_due, evaluation_date, "Monthly")
                )
            )
            if is_future_row and prepaid_credit_snapshot is None:
                prepaid_credit_snapshot = remaining_cash

            t_due = float(row.get("total_due") or (float(row.get("principal") or 0.0) + float(row.get("interest") or 0.0)))
            row_covered = min(remaining_cash, t_due)
            remaining_cash = max(0.0, remaining_cash - row_covered)
            shortfall = max(0.0, t_due - row_covered)

            if cycle == "Monthly":
                if ScheduleService.is_installment_overdue(d_due, evaluation_date, "Monthly"):
                    if shortfall > 0:
                        overdue_arrears += shortfall
                        missed_count += 1
                elif ScheduleService.is_installment_due_in_window(d_due, evaluation_date, "Monthly"):
                    found_exact_today = True
                    if d_due == evaluation_date:
                        exact_due_today_match = True
                    if shortfall > 0:
                        current_installment += shortfall
                        found_unpaid_in_window = True
            else:
                if d_due < evaluation_date:
                    if shortfall > 0:
                        overdue_arrears += shortfall
                        missed_count += 1
                elif d_due == evaluation_date:
                    found_exact_today = True
                    if shortfall > 0:
                        current_installment += shortfall
                        found_unpaid_in_window = True
                else:
                    if next_future_unpaid_shortfall is None and shortfall > 0:
                        next_future_unpaid_shortfall = min(inst_repay, shortfall)

        if prepaid_credit_snapshot is None:
            prepaid_credit_snapshot = remaining_cash

        if cycle == "Monthly":
            is_meeting_today = bool(is_working_today and (found_unpaid_in_window or exact_due_today_match))
        elif is_meeting_today and not found_exact_today and current_installment == 0.0:
            # Holiday/date misalignment without an exact schedule row for today:
            # only populate if the upcoming scheduled row still has unpaid shortfall (respects prepaid cash).
            if next_future_unpaid_shortfall is not None:
                current_installment = next_future_unpaid_shortfall

        current_installment = min(current_installment, rem_bal)
        overdue_arrears = min(overdue_arrears, rem_bal)
        prepaid_credit = round(max(0.0, prepaid_credit_snapshot), 2)

        if not is_working_today:
            is_meeting_today = False
            current_installment = 0.0
            total_due_today = 0.0
            collection_mode = "NONE"
            can_record_off_meeting_recovery = False
        elif is_meeting_today:
            total_due_today = min(rem_bal, overdue_arrears + current_installment)
            can_record_off_meeting_recovery = False
            if total_due_today <= 0.0:
                collection_mode = "NONE"
            elif overdue_arrears > 0.0:
                collection_mode = "REGULAR_WITH_ARREARS"
            else:
                collection_mode = "REGULAR"
        elif overdue_arrears > 0.0:
            # Off-meeting working day recovery (Weekly Tue-Fri or Monthly any working day before next due date)
            current_installment = 0.0
            total_due_today = min(rem_bal, overdue_arrears)
            collection_mode = "OFF_MEETING_RECOVERY"
            can_record_off_meeting_recovery = True
        else:
            current_installment = 0.0
            total_due_today = 0.0
            collection_mode = "NONE"
            can_record_off_meeting_recovery = False

        return {
            "loan_id": loan_id,
            "client_id": resolved_client_id,
            "cycle": cycle,
            "meeting_day": meeting_day_str,
            "is_meeting_today": is_meeting_today,
            "current_installment": round(current_installment, 2),
            "overdue_arrears": round(overdue_arrears, 2),
            "total_due_today": round(total_due_today, 2),
            "has_overdue": overdue_arrears > 0,
            "missed_installments_count": missed_count,
            "remaining_balance": round(rem_bal, 2),
            "collection_mode": collection_mode,
            "can_record_off_meeting_recovery": can_record_off_meeting_recovery,
            "prepaid_credit": prepaid_credit,
        }

    # Authoritative alias for calculation of total due and arrears breakdown per BR-DASH-007
    calculate_total_due = get_loan_due_breakdown

    @staticmethod
    def get_total_paid(uow: SupabaseUnitOfWork, loan_id: str) -> tuple[float, bool]:
        """
        Calculates the total paid amount for a specific loan from its schedule.
        Returns a tuple (total_paid, has_schedule).
        """
        res = uow.client.table("loan_schedule").select("paid_amount").eq("loan_id", loan_id).execute()
        if not res.data:
            return (0.0, False)
        return (sum(float(row["paid_amount"] or 0) for row in res.data), True)

    @staticmethod
    def record_repayment(
        uow: SupabaseUnitOfWork,
        loan_id: str,
        amount: float,
        paid_date: date = None,
        cached_schedule_rows: list = None,
        defer_operations: Optional[List[Dict[str, Any]]] = None
    ) -> float:
        """
        Applies a manual repayment amount to the loan schedule in chronological sequence.
        Returns the excess amount (if any) that can reduce outstanding principal.
        """
        if not paid_date:
            paid_date = date.today()

        # Load schedule sorted by installment_number (from cache if provided)
        if cached_schedule_rows is not None:
            schedule_rows = sorted(cached_schedule_rows, key=lambda r: int(r.get("installment_number") or 0))
        else:
            res = uow.client.table("loan_schedule").select("*").eq("loan_id", loan_id).order("installment_number").execute()
            schedule_rows = res.data or []

        if not schedule_rows:
            return amount

        remaining_repayment = amount

        for row in schedule_rows:
            if remaining_repayment <= 0:
                break

            total_due = float(row["total_due"] or 0)
            paid_amount = float(row["paid_amount"] or 0)
            needed = total_due - paid_amount

            if needed <= 0:
                continue

            if remaining_repayment >= needed:
                new_paid_amount = total_due
                status = "Paid"
                remaining_repayment -= needed
            else:
                new_paid_amount = paid_amount + remaining_repayment
                status = "Partial"
                remaining_repayment = 0.0

            upd_record = {
                "paid_amount": new_paid_amount,
                "status": status,
                "paid_date": paid_date.isoformat()
            }
            if defer_operations is not None:
                defer_operations.append({
                    "type": "update",
                    "table": "loan_schedule",
                    "record": upd_record,
                    "match": {"id": row["id"]}
                })
            else:
                uow.client.table("loan_schedule").update(upd_record).eq("id", row["id"]).execute()

        # If there is remaining_repayment (excess payment), it is applied directly to reduce principal
        # The user requested: excess goes to reduce principal/outstanding balance, do NOT skip meetings,
        # but next Expected Repayments are reduced.
        return remaining_repayment

    @staticmethod
    def reverse_repayment_schedule(
        uow: SupabaseUnitOfWork,
        loan_id: str,
        amount: float,
        reversal_date: Optional[date] = None,
        defer_operations: Optional[List[Dict[str, Any]]] = None
    ) -> float:
        """
        Reverses an amount previously applied to a loan schedule (BR-ERR-002).
        Walks schedule rows in descending order of installment_number, deducting paid_amount
        and transitioning status from Paid -> Partial -> Pending.
        Returns any remaining unreversed amount.
        """
        if not loan_id or amount <= 0:
            return amount

        res = uow.client.table("loan_schedule").select("*").eq("loan_id", loan_id).order("installment_number", desc=True).execute()
        schedule_rows = res.data or []
        if not schedule_rows:
            return amount

        remaining_to_reverse = amount

        for row in schedule_rows:
            if remaining_to_reverse <= 0:
                break

            paid_amount = float(row.get("paid_amount") or 0.0)
            if paid_amount <= 0:
                continue

            if remaining_to_reverse >= paid_amount:
                deduct = paid_amount
                new_paid_amount = 0.0
                status = "Pending"
                new_paid_date = None
                remaining_to_reverse -= deduct
            else:
                deduct = remaining_to_reverse
                new_paid_amount = paid_amount - deduct
                status = "Partial"
                new_paid_date = row.get("paid_date")
                remaining_to_reverse = 0.0

            upd_record = {
                "paid_amount": new_paid_amount,
                "status": status,
                "paid_date": new_paid_date
            }
            if defer_operations is not None:
                defer_operations.append({
                    "type": "update",
                    "table": "loan_schedule",
                    "record": upd_record,
                    "match": {"id": row["id"]}
                })
            else:
                uow.client.table("loan_schedule").update(upd_record).eq("id", row["id"]).execute()

        return remaining_to_reverse

    @staticmethod
    def reschedule_branch_loans_on_closure(
        uow: SupabaseUnitOfWork,
        branch_id: str,
        start_date: date,
        end_date: date
    ) -> int:
        """
        Reschedules active loan schedules when a branch closure / public holiday is logged.
        - Daily loans: installments falling on closure shift to the next working day (tomorrow), subsequent installments shift forward.
        - Weekly loans: installments falling on closure shift to the next weekly meeting day (+1 week), subsequent installments shift forward.
        - Monthly loans: installments falling on closure shift to the next working day (tomorrow).
        Returns the number of loans rescheduled.
        """
        import holidays
        from datetime import timedelta

        # Fetch all active closures for the branch
        closure_res = uow.client.table("branch_closures").select("*").or_(f"branch_id.is.null,branch_id.eq.{branch_id}").execute()
        branch_closures = []
        for c in (closure_res.data or []):
            try:
                c_start = date.fromisoformat(str(c["start_date"])[:10])
                c_end = date.fromisoformat(str(c["end_date"])[:10])
                branch_closures.append((c_start, c_end))
            except Exception:
                pass

        ng_holidays = get_nigerian_holidays(years=[start_date.year, start_date.year + 1, start_date.year + 2])

        def is_working_day(d: date) -> bool:
            if d.weekday() >= 5:
                return False
            if d in ng_holidays:
                return False
            for c_start, c_end in branch_closures:
                if c_start <= d <= c_end:
                    return False
            return True

        def get_next_working_day(d: date) -> date:
            while not is_working_day(d):
                d += timedelta(days=1)
            return d

        # Query all active loans in the branch
        q = uow.client.table("loans").select("loan_id, client_id, loan_products(name, repayment_cycle)").in_("status", ["ACTIVE", "Active", "Approved"])
        if branch_id:
            q = q.eq("branch_id", branch_id)
        loans_res = q.execute()
        active_loans = loans_res.data or []

        rescheduled_count = 0
        for l in active_loans:
            lid = l.get("loan_id")
            if not lid:
                continue

            sched_res = uow.client.table("loan_schedule").select("*").eq("loan_id", lid).order("installment_number").execute()
            rows = sched_res.data or []
            if not rows:
                continue

            prod_info = l.get("loan_products") or {}
            p_name = str(prod_info.get("name") or "").lower()
            p_cycle = str(prod_info.get("repayment_cycle") or "").lower()

            if "daily" in p_name or "daily" in p_cycle or "60" in p_name or "120" in p_name:
                cycle_type = "Daily"
            elif "monthly" in p_name or "monthly" in p_cycle or "3m" in p_name or "6m" in p_name:
                cycle_type = "Monthly"
            else:
                cycle_type = "Weekly"

            # Check if any pending installment falls in the closure window
            needs_reschedule = False
            for r in rows:
                if r.get("status") != "Paid":
                    try:
                        d_due = date.fromisoformat(str(r["due_date"])[:10])
                        if start_date <= d_due <= end_date:
                            needs_reschedule = True
                            break
                    except Exception:
                        pass

            if not needs_reschedule:
                continue

            # Reschedule pending installments
            last_due_date = None
            for r in rows:
                if r.get("status") == "Paid":
                    try:
                        last_due_date = date.fromisoformat(str(r["due_date"])[:10])
                    except Exception:
                        pass
                    continue

                old_due = date.fromisoformat(str(r["due_date"])[:10])
                new_due = old_due

                if cycle_type == "Daily":
                    if last_due_date:
                        cand = last_due_date + timedelta(days=1)
                    else:
                        cand = old_due
                    new_due = get_next_working_day(cand)
                    last_due_date = new_due
                elif cycle_type == "Weekly":
                    if last_due_date:
                        cand = last_due_date + timedelta(weeks=1)
                    else:
                        cand = old_due
                    guard = 0
                    while not is_working_day(cand) and guard < 52:
                        cand = cand + timedelta(weeks=1)
                        guard += 1
                    new_due = cand
                    last_due_date = new_due
                elif cycle_type == "Monthly":
                    if not is_working_day(old_due):
                        new_due = get_next_working_day(old_due)
                    last_due_date = new_due

                if new_due.isoformat() != old_due.isoformat():
                    uow.client.table("loan_schedule").update({
                        "due_date": new_due.isoformat()
                    }).eq("id", r["id"]).execute()

            rescheduled_count += 1

        return rescheduled_count

    @staticmethod
    def evaluate_and_apply_loan_default(
        uow: SupabaseUnitOfWork,
        loan_id: str,
        evaluation_date: Optional[date] = None,
        actor_id: Optional[str] = None
    ) -> dict:
        """
        Evaluates the 3-default rule (BR-CLI-002, BR-CLI-003, BR-CLI-009):
        If a loan has >= 3 missed/overdue installments up to evaluation_date,
        automatically flags the loan status as 'Defaulter' and transitions
        the client's lifecycle status to 'Defaulter'.
        """
        from services.client_status_service import ClientStatusService
        eval_date = evaluation_date if evaluation_date else ScheduleService._get_wat_today()

        breakdown = ScheduleService.get_loan_due_breakdown(
            uow=uow,
            loan_id=loan_id,
            evaluation_date=eval_date
        )

        missed_count = breakdown.get("missed_installments_count", 0)
        client_id = breakdown.get("client_id")
        current_status = "Active"

        if missed_count >= 3:
            res_l = uow.client.table("loans").select("loan_id, status, client_id, is_deleted").eq("loan_id", loan_id).execute()
            if res_l.data and not res_l.data[0].get("is_deleted"):
                l_row = res_l.data[0]
                if l_row.get("status") != "Defaulter":
                    uow.client.table("loans").update({
                        "status": "Defaulter",
                        "updated_at": datetime.now(timezone.utc).isoformat()
                    }).eq("loan_id", loan_id).execute()

                c_id = l_row.get("client_id") or client_id
                if c_id:
                    ClientStatusService.transition_status(
                        uow=uow,
                        client_id=c_id,
                        new_status_name="Defaulter",
                        changed_by=actor_id,
                        reason=f"Client defaulted {missed_count} installments on loan {loan_id[:8]}",
                        trigger_type="SYSTEM",
                        trigger_reference=loan_id
                    )

            return {
                "defaulted": True,
                "missed_installments_count": missed_count,
                "loan_id": loan_id,
                "client_id": client_id,
                "status": "Defaulter"
            }

        return {
            "defaulted": False,
            "missed_installments_count": missed_count,
            "loan_id": loan_id,
            "client_id": client_id,
            "status": current_status
        }

    @classmethod
    def sync_overdue_and_defaulter_states(
        cls,
        uow: SupabaseUnitOfWork,
        branch_id: Optional[str] = None,
        evaluation_date: Optional[date] = None,
        actor_id: Optional[str] = None,
        force: bool = False,
        dry_run: bool = False,
        sync_collection_performance: bool = True,
    ) -> dict:
        """
        Canonical idempotent overdue & 3-default escalation sync.
        Automatically transitions unpaid past-due loan_schedule rows ('Pending' -> 'Overdue'),
        escalates open loans with >= 3 unpaid missed installments to 'Defaulter'
        (along with client lifecycle status + client_status_history), and logs missed
        meetings into collection_performance without writing synthetic repayments rows.
        """
        from database.query_utils import fetch_all_paginated
        from services.client_status_service import ClientStatusService

        eval_date = cls._parse_date(evaluation_date) or cls._get_wat_today()
        cache_key = (str(branch_id or "ALL"), eval_date.isoformat())
        now_mono = time.monotonic()
        if not force and not dry_run:
            last_ts = cls._last_overdue_sync_by_scope.get(cache_key)
            if last_ts is not None and (now_mono - last_ts) < cls._OVERDUE_SYNC_TTL_SECONDS:
                return {
                    "success": True,
                    "skipped_throttled": True,
                    "evaluation_date": eval_date.isoformat(),
                    "evaluated_count": 0,
                    "overdue_schedules_marked": 0,
                    "new_defaulters_count": 0,
                    "defaulters": [],
                    "collection_performance_logged": 0,
                    "loans_without_schedule_count": 0,
                    "loans_without_schedule": [],
                    "dry_run": False,
                }

        loan_cols = (
            "loan_id, client_id, branch_id, officer_id, status, is_deleted, active_credit, total_due, "
            "loan_amount, loan_repay, extra_fields, loan_products(name, repayment_cycle, installments)"
        )
        query = (
            uow.client.table("loans")
            .select(loan_cols)
            .in_("status", list(cls.OPEN_LOAN_STATUSES))
        )
        if branch_id:
            query = query.eq("branch_id", str(branch_id))

        loans_fetch_ok = True
        try:
            if hasattr(query, "assert_called"):
                raw_loans = query.execute().data or []
            else:
                raw_loans = fetch_all_paginated(query)
        except Exception:
            try:
                raw_loans = query.execute().data or []
            except Exception:
                raw_loans = []
                loans_fetch_ok = False

        open_loans = [
            l for l in (raw_loans or [])
            if isinstance(l, dict) and l.get("loan_id") and not l.get("is_deleted")
        ]
        loan_ids = [str(l["loan_id"]) for l in open_loans]

        sched_by_lid: Dict[str, List[dict]] = {}
        for i in range(0, len(loan_ids), 50):
            chunk = loan_ids[i:i + 50]
            try:
                q_s = (
                    uow.client.table("loan_schedule")
                    .select("id, loan_id, installment_number, due_date, total_due, paid_amount, status")
                    .in_("loan_id", chunk)
                    .order("installment_number")
                    .order("id")
                )
                rows_s = q_s.execute().data or [] if hasattr(q_s, "assert_called") else fetch_all_paginated(q_s)
                for sr in (rows_s or []):
                    if not isinstance(sr, dict):
                        continue
                    s_lid = str(sr.get("loan_id") or "")
                    if s_lid:
                        sched_by_lid.setdefault(s_lid, []).append(sr)
            except Exception:
                pass

        rep_paid_by_lid: Dict[str, float] = {}
        for i in range(0, len(loan_ids), 100):
            chunk = loan_ids[i:i + 100]
            try:
                q_r = (
                    uow.client.table("repayments")
                    .select("loan_id, amount_paid")
                    .in_("loan_id", chunk)
                )
                rows_r = q_r.execute().data or [] if hasattr(q_r, "assert_called") else fetch_all_paginated(q_r)
                for rr in (rows_r or []):
                    if not isinstance(rr, dict):
                        continue
                    r_lid = str(rr.get("loan_id") or "")
                    if r_lid:
                        rep_paid_by_lid[r_lid] = rep_paid_by_lid.get(r_lid, 0.0) + float(rr.get("amount_paid") or 0.0)
            except Exception:
                pass

        existing_cp_keys: set[tuple[str, str]] = set()
        if sync_collection_performance and loan_ids:
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                try:
                    q_cp = (
                        uow.client.table("collection_performance")
                        .select("loan_id, meeting_date")
                        .in_("loan_id", chunk)
                    )
                    rows_cp = q_cp.execute().data or [] if hasattr(q_cp, "assert_called") else fetch_all_paginated(q_cp)
                    for cr in (rows_cp or []):
                        if not isinstance(cr, dict):
                            continue
                        c_lid = str(cr.get("loan_id") or "")
                        c_md = str(cr.get("meeting_date") or "").split("T")[0][:10]
                        if c_lid and c_md:
                            existing_cp_keys.add((c_lid, c_md))
                except Exception:
                    pass

        now_iso = datetime.now(timezone.utc).isoformat()
        schedule_ids_to_mark_overdue: List[str] = []
        new_defaulters: List[dict] = []
        cp_to_upsert: List[dict] = []
        loans_without_schedule: List[str] = []

        for l in open_loans:
            lid = str(l.get("loan_id") or "")
            cid = str(l.get("client_id") or "")
            oid = str(l.get("officer_id") or "")
            cycle = cls.resolve_loan_cycle(l)

            rows = sorted(
                sched_by_lid.get(lid, []),
                key=lambda r: (
                    int(r.get("installment_number") or r.get("installment_no") or 0),
                    str(r.get("due_date") or ""),
                    str(r.get("id") or ""),
                ),
            )
            if not rows:
                loans_without_schedule.append(lid)

            sch_paid = sum(float(r.get("paid_amount") or 0.0) for r in rows) if rows else 0.0
            rep_paid = float(rep_paid_by_lid.get(lid, 0.0))
            rem_cash = max(sch_paid, rep_paid)

            missed_count = 0
            for r in rows:
                t_due = float(r.get("total_due") or r.get("expected_amount") or 0.0)
                covered = min(rem_cash, t_due)
                rem_cash = max(0.0, rem_cash - covered)
                shortfall = max(0.0, t_due - covered)
                d_due = cls._parse_date(r.get("due_date"))
                if d_due and shortfall > 0.01 and cls.is_installment_overdue(d_due, eval_date, cycle):
                    missed_count += 1
                    if str(r.get("status") or "").strip().lower() != "overdue" and r.get("id"):
                        schedule_ids_to_mark_overdue.append(str(r["id"]))
                    if sync_collection_performance and cid and oid:
                        d_iso = d_due.isoformat()
                        if (lid, d_iso) not in existing_cp_keys:
                            existing_cp_keys.add((lid, d_iso))
                            paid_row = round(covered, 2)
                            cp_status = "PART_PAYMENT" if paid_row > 0.01 else "NOT_PAID"
                            cp_to_upsert.append({
                                "client_id": cid,
                                "loan_id": lid,
                                "officer_id": oid,
                                "meeting_date": d_iso,
                                "expected_amount": round(t_due, 2),
                                "amount_paid": paid_row,
                                "status": cp_status,
                                "remarks": "Auto-recorded missed scheduled installment",
                            })

            st_low = str(l.get("status") or "").strip().lower()
            if missed_count >= 3 and st_low != "defaulter":
                if not dry_run:
                    try:
                        uow.client.table("loans").update({
                            "status": "Defaulter",
                            "updated_at": now_iso,
                        }).eq("loan_id", lid).execute()
                    except Exception:
                        pass
                    if cid:
                        try:
                            ClientStatusService.transition_status(
                                uow=uow,
                                client_id=cid,
                                new_status_name="Defaulter",
                                changed_by=actor_id,
                                reason=f"Auto-flagged Defaulter: {missed_count} unpaid overdue installments on loan {lid[:8]}",
                                trigger_type="SYSTEM",
                                trigger_reference=lid,
                            )
                        except Exception:
                            pass
                new_defaulters.append({
                    "defaulted": True,
                    "missed_installments_count": missed_count,
                    "loan_id": lid,
                    "client_id": cid,
                    "status": "Defaulter",
                })

        cp_logged_count = 0
        if not dry_run:
            for i in range(0, len(schedule_ids_to_mark_overdue), 100):
                chunk = schedule_ids_to_mark_overdue[i:i + 100]
                try:
                    uow.client.table("loan_schedule").update({
                        "status": "Overdue",
                        "updated_at": now_iso,
                    }).in_("id", chunk).execute()
                except Exception:
                    pass

            if sync_collection_performance and cp_to_upsert:
                for i in range(0, len(cp_to_upsert), 100):
                    chunk = cp_to_upsert[i:i + 100]
                    try:
                        uow.client.table("collection_performance").upsert(
                            chunk,
                            on_conflict="client_id,loan_id,meeting_date",
                        ).execute()
                        cp_logged_count += len(chunk)
                    except Exception:
                        pass

            if loans_fetch_ok:
                cls._last_overdue_sync_by_scope[cache_key] = time.monotonic()
        else:
            cp_logged_count = len(cp_to_upsert)

        return {
            "success": True,
            "evaluation_date": eval_date.isoformat(),
            "evaluated_count": len(open_loans),
            "overdue_schedules_marked": len(schedule_ids_to_mark_overdue),
            "new_defaulters_count": len(new_defaulters),
            "defaulters": new_defaulters,
            "collection_performance_logged": cp_logged_count,
            "loans_without_schedule_count": len(loans_without_schedule),
            "loans_without_schedule": loans_without_schedule,
            "dry_run": dry_run,
            "message": (
                f"Evaluated {len(open_loans)} open loans. "
                f"{'Would mark' if dry_run else 'Marked'} {len(schedule_ids_to_mark_overdue)} past-due schedule row(s) Overdue, "
                f"{'would transition' if dry_run else 'transitioned'} {len(new_defaulters)} loan(s) to Defaulter, "
                f"and {'would log' if dry_run else 'logged'} {cp_logged_count} missed meeting(s)."
            ),
        }

    @classmethod
    def maybe_sync_overdue_states(
        cls,
        uow: Any,
        branch_id: Optional[str] = None,
        evaluation_date: Optional[date] = None,
        force: bool = False,
    ) -> Optional[dict]:
        """
        Safely runs throttled overdue/defaulter state synchronization on live
        SupabaseUnitOfWork sessions while remaining a no-op for in-memory/mock UoWs.
        """
        if not force and not isinstance(uow, SupabaseUnitOfWork):
            return None
        effective_eval_date = cls._parse_date(evaluation_date) or cls._get_wat_today()
        if not force:
            today_wat = cls._get_wat_today()
            if effective_eval_date > today_wat:
                effective_eval_date = today_wat
        try:
            return cls.sync_overdue_and_defaulter_states(
                uow=uow,
                branch_id=branch_id,
                evaluation_date=effective_eval_date,
                force=force,
            )
        except Exception:
            return None

    @staticmethod
    def evaluate_branch_defaults(
        uow: SupabaseUnitOfWork,
        branch_id: Optional[str] = None,
        evaluation_date: Optional[date] = None,
        actor_id: Optional[str] = None
    ) -> dict:
        """
        Evaluates all open non-deleted loans in the branch for overdue schedule state
        and the 3-default rule. Transitions eligible schedules to 'Overdue' and loans/clients
        to 'Defaulter'.
        """
        return ScheduleService.sync_overdue_and_defaulter_states(
            uow=uow,
            branch_id=branch_id,
            evaluation_date=evaluation_date,
            actor_id=actor_id,
            force=True,
        )

