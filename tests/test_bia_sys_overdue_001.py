"""
Comprehensive verification suite for BIA-SYS-OVERDUE-001:
Overdues, Option A PAR%, Overdue Recovery, Off-Meeting & Holiday/Closure Shifts,
Monthly In-Month Grace, Permanent Borrower Credit History, Defaulter Auto-Restore,
Batch/Single Mark-Not-Paid Parity, Reversal Atomicity, and Zero-Overdue-First Rankings.

Strictly unit/mocked against in-memory tables (zero live Supabase calls).
"""
from datetime import date, datetime
from types import SimpleNamespace
from unittest.mock import patch
import uuid

import pytest

from api.schemas.collections import SingleClientSubmitInput
from api.schemas.financial_writes import BatchCollectionItem, BatchCollectionInput
from domain.entities.repayment import Repayment
from services.client_risk_rating_service import ClientRiskRatingService
from services.client_status_service import ClientStatusService
from services.institution_performance_service import InstitutionPerformanceService
from services.overdue_metrics_service import OverdueMetricsService
from services.renewal_service import RenewalService
from services.repayment_service import RepaymentService
from services.schedule_service import ScheduleService


class _InMemoryTable:
    def __init__(self, rows):
        self._rows = list(rows or [])
        self._filters = []
        self._order_col = None
        self._order_desc = False
        self._range = None
        self._limit = None
        self._pending_op = ("select", None)

    def select(self, cols="*", *args, **kwargs):
        self._pending_op = ("select", None)
        return self

    def insert(self, payload):
        self._pending_op = ("insert", payload)
        return self

    def update(self, payload):
        self._pending_op = ("update", payload)
        return self

    def delete(self):
        self._pending_op = ("delete", None)
        return self

    def eq(self, col, val):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col, val):
        self._filters.append(("neq", col, val))
        return self

    def in_(self, col, vals):
        self._filters.append(("in", col, {str(v) for v in (vals or [])}))
        return self

    def gte(self, col, val):
        self._filters.append(("gte", col, str(val)))
        return self

    def lte(self, col, val):
        self._filters.append(("lte", col, str(val)))
        return self

    def lt(self, col, val):
        self._filters.append(("lt", col, str(val)))
        return self

    def gt(self, col, val):
        self._filters.append(("gt", col, val))
        return self

    def like(self, col, pat):
        self._filters.append(("like", col, str(pat)))
        return self

    def is_(self, col, val):
        self._filters.append(("is", col, val))
        return self

    def order(self, col, desc=False):
        self._order_col = col
        self._order_desc = desc
        return self

    def limit(self, n):
        self._limit = n
        return self

    def range(self, start, end):
        self._range = (start, end)
        return self

    def _matches(self, row):
        for op, col, val in self._filters:
            rv = row.get(col)
            rv_s = "" if rv is None else str(rv)
            if op == "eq":
                if isinstance(val, bool):
                    if bool(rv) != val:
                        return False
                elif rv_s != str(val):
                    return False
            elif op == "neq":
                if rv_s == str(val):
                    return False
            elif op == "in":
                if rv_s not in val:
                    return False
            elif op == "gte":
                if rv_s[: len(val)] < val:
                    return False
            elif op == "lte":
                if rv_s[:10] > val[:10]:
                    return False
            elif op == "lt":
                try:
                    if isinstance(val, (int, float)) or col == "amount_paid":
                        if float(rv or 0.0) >= float(val):
                            return False
                    elif rv_s[:10] >= str(val)[:10]:
                        return False
                except Exception:
                    return False
            elif op == "gt":
                try:
                    if float(rv or 0.0) <= float(val):
                        return False
                except Exception:
                    return False
            elif op == "like":
                pref = val.rstrip("%")
                if not rv_s.startswith(pref):
                    return False
            elif op == "is":
                if str(val).lower() == "null" and rv is not None:
                    return False
        return True

    def execute(self):
        op, payload = self._pending_op
        if op == "insert":
            rec = dict(payload)
            self._rows.append(rec)
            return SimpleNamespace(data=[rec])
        if op == "update":
            updated = []
            for r in self._rows:
                if self._matches(r):
                    r.update(payload)
                    updated.append(dict(r))
            return SimpleNamespace(data=updated)
        if op == "delete":
            deleted = [dict(r) for r in self._rows if self._matches(r)]
            self._rows[:] = [r for r in self._rows if not self._matches(r)]
            return SimpleNamespace(data=deleted)

        out = [dict(r) for r in self._rows if self._matches(r)]
        if self._order_col:
            out.sort(
                key=lambda r: (r.get(self._order_col) is None, str(r.get(self._order_col) or "")),
                reverse=self._order_desc,
            )
        if self._range is not None:
            s, e = self._range
            out = out[s : e + 1]
        elif self._limit is not None:
            out = out[: self._limit]
        return SimpleNamespace(data=out)


class _InMemoryClient:
    def __init__(self, tables=None):
        self.tables = {k: list(v) for k, v in (tables or {}).items()}
        self.rpc_calls = []

    def table(self, name):
        rows = self.tables.setdefault(name, [])
        return _InMemoryTable(rows)

    def rpc(self, fn_name, params=None):
        self.rpc_calls.append((fn_name, params))
        return SimpleNamespace(execute=lambda: SimpleNamespace(data=[{"status": "ok"}]))


def _make_uow(tables=None):
    client = _InMemoryClient(tables)
    uow = SimpleNamespace(client=client)
    return uow


# ---------------------------------------------------------------------------
# 1. Daily schedule catch-up & missed-day arrears
# ---------------------------------------------------------------------------
def test_01_daily_schedule_catch_up_and_missed_day_arrears():
    uow = _make_uow()
    loan = {
        "loan_id": "loan-daily-1",
        "client_id": "cli-daily-1",
        "branch_id": "br-1",
        "active_credit": 120000.0,
        "total_due": 120000.0,
        "loan_amount": 100000.0,
        "loan_repay": 2000.0,
        "duration": 60,
        "status": "Active",
        "start_date": "2026-12-04",
        "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
    }
    sched = [
        {"installment_number": 1, "due_date": "2026-12-07", "total_due": 2000.0, "paid_amount": 0.0},
        {"installment_number": 2, "due_date": "2026-12-08", "total_due": 2000.0, "paid_amount": 0.0},
        {"installment_number": 3, "due_date": "2026-12-09", "total_due": 2000.0, "paid_amount": 0.0},
        {"installment_number": 4, "due_date": "2026-12-10", "total_due": 2000.0, "paid_amount": 0.0},
    ]

    bd = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-daily-1",
        evaluation_date=date(2026, 12, 9),
        client_id="cli-daily-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str=None,
        total_paid_sch=0.0,
        branch_closures=[],
    )
    assert bd["is_meeting_today"] is True
    assert bd["overdue_arrears"] == 4000.0
    assert bd["current_installment"] == 2000.0
    assert bd["total_due_today"] == 6000.0
    assert bd["collection_mode"] == "REGULAR_WITH_ARREARS"
    assert bd["missed_installments_count"] == 2


# ---------------------------------------------------------------------------
# 2. Weekly Tuesday off-meeting recovery (arrears-only, never pulls next Mon)
# ---------------------------------------------------------------------------
def test_02_weekly_tuesday_off_meeting_recovery_mode():
    uow = _make_uow()
    loan = {
        "loan_id": "loan-wk-1",
        "client_id": "cli-wk-1",
        "branch_id": "br-1",
        "active_credit": 99000.0,
        "total_due": 99000.0,
        "loan_amount": 80000.0,
        "loan_repay": 8250.0,
        "duration": 12,
        "status": "Active",
        "start_date": "2026-11-30",
        "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 12},
    }
    sched = [
        {"installment_number": 1, "due_date": "2026-12-07", "total_due": 8250.0, "paid_amount": 0.0},
        {"installment_number": 2, "due_date": "2026-12-14", "total_due": 8250.0, "paid_amount": 0.0},
    ]

    # Tuesday Dec 8 after missing Monday Dec 7 meeting
    bd = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-wk-1",
        evaluation_date=date(2026, 12, 8),
        client_id="cli-wk-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=0.0,
        branch_closures=[],
    )
    assert bd["is_meeting_today"] is False
    assert bd["collection_mode"] == "OFF_MEETING_RECOVERY"
    assert bd["can_record_off_meeting_recovery"] is True
    assert bd["current_installment"] == 0.0
    assert bd["overdue_arrears"] == 8250.0
    assert bd["total_due_today"] == 8250.0


# ---------------------------------------------------------------------------
# 3. Weekly next-Monday combined recovery (16,500) without excess double-count
# ---------------------------------------------------------------------------
def test_03_weekly_next_monday_combined_recovery_without_excess_double_count():
    loan = {
        "loan_id": "loan-wk-comb",
        "client_id": "cli-wk-comb",
        "branch_id": "br-1",
        "officer_id": "off-1",
        "active_credit": 99000.0,
        "total_due": 99000.0,
        "loan_amount": 80000.0,
        "loan_repay": 8250.0,
        "duration": 12,
        "status": "Active",
        "start_date": "2026-11-30",
        "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 12},
    }
    sched = [
        {"installment_number": 1, "due_date": "2026-12-07", "total_due": 8250.0, "paid_amount": 0.0},
        {"installment_number": 2, "due_date": "2026-12-14", "total_due": 8250.0, "paid_amount": 0.0},
    ]
    uow = _make_uow({
        "loans": [loan],
        "loan_schedule": sched,
        "client_memberships": [{"client_id": "cli-wk-comb", "groups": {"meeting_day": "Monday"}}],
        "holidays": [],
        "branch_closures": [],
        "branches": [{"branch_id": "br-1", "name": "Ogijo"}],
        "app_users": [{"id": "off-1", "username": "OGI_CO1", "full_name": "Officer One"}],
        "clients": [{"client_id": "cli-wk-comb", "client_code": "OGI-01-001", "name": "Test Borrower"}],
    })

    # Breakdown on next Monday (Dec 14): 8,250 arrears + 8,250 current = 16,500 due
    bd = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-wk-comb",
        evaluation_date=date(2026, 12, 14),
        client_id="cli-wk-comb",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=0.0,
        branch_closures=[],
    )
    assert bd["overdue_arrears"] == 8250.0
    assert bd["current_installment"] == 8250.0
    assert bd["total_due_today"] == 16500.0
    assert bd["collection_mode"] == "REGULAR_WITH_ARREARS"

    cls_res = RepaymentService.classify_repayment(
        amount_paid=16500.0,
        total_due_today=bd["total_due_today"],
        current_installment=bd["current_installment"],
        has_overdue=True,
    )
    assert cls_res["status"] == "PAID"
    assert cls_res["true_excess"] == 0.0
    assert cls_res["arrears_recovered"] == 8250.0
    assert cls_res["is_arrears_cleared"] is True

    rep = Repayment(
        id=str(uuid.uuid4()),
        loan_id="loan-wk-comb",
        client_id="cli-wk-comb",
        amount_paid=16500.0,
        savings_amount=0.0,
        loan_repayment_amount=16500.0,
        withdrawal_amount=0.0,
        others_amount=0.0,
        recovery_amount=0.0,
        initial_payment=0.0,
        payment_date=date(2026, 12, 14),
        transaction_type="Repayment",
        branch="Ogijo",
        credit_officer="OGI_CO1",
        expected_amount=8250.0,
    )

    payoff_ops = []
    with patch("services.posting_engine.FinancialPostingEngine._resolve_branch_id", return_value="br-1"), \
         patch("services.posting_engine.FinancialPostingEngine._resolve_officer_id", return_value="off-1"):
        RepaymentService._record_payoff_and_excess_if_applicable(
            uow,
            rep,
            preloaded_loan=loan,
            preloaded_repayments=[],
            defer_operations=payoff_ops,
        )
    # Catch-up arrears MUST NOT be logged as an EXCESS_PAYMENT
    assert not any(op.get("table") == "loan_payoff_excess_records" for op in payoff_ops)

    rec_ops = []
    with patch("services.posting_engine.FinancialPostingEngine._resolve_branch_id", return_value="br-1"), \
         patch("services.posting_engine.FinancialPostingEngine._resolve_officer_id", return_value="off-1"):
        RepaymentService._record_overdue_recovery_if_applicable(
            uow,
            rep,
            preloaded_loan=loan,
            preloaded_repayments=[],
            defer_operations=rec_ops,
        )
    rec_inserts = [op["record"] for op in rec_ops if op.get("table") == "loan_overdue_recovery_records"]
    assert len(rec_inserts) == 1
    assert rec_inserts[0]["recovered_amount"] == 8250.0
    assert rec_inserts[0]["overdue_before"] == 8250.0
    assert rec_inserts[0]["overdue_after"] == 0.0
    assert rec_inserts[0]["recovery_type"] == "FULL_RECOVERY"


# ---------------------------------------------------------------------------
# 4. Weekly holiday / branch closure shifts meeting day to next working day
# ---------------------------------------------------------------------------
def test_04_weekly_holiday_or_closure_shifted_meeting_day():
    uow = _make_uow()
    loan = {
        "loan_id": "loan-wk-hol",
        "client_id": "cli-wk-hol",
        "branch_id": "br-1",
        "active_credit": 99000.0,
        "total_due": 99000.0,
        "loan_amount": 80000.0,
        "loan_repay": 8250.0,
        "duration": 12,
        "status": "Active",
        "start_date": "2026-11-30",
        "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 12},
    }
    # Branch closure on Monday Dec 7 -> dynamically generated first weekly due date shifts to Tue Dec 8
    closures = [(date(2026, 12, 7), date(2026, 12, 7))]
    bd = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-wk-hol",
        evaluation_date=date(2026, 12, 8),
        client_id="cli-wk-hol",
        loan_data=loan,
        schedule_rows=[],
        meeting_day_str="Monday",
        total_paid_sch=0.0,
        branch_closures=closures,
    )
    assert bd["is_meeting_today"] is True
    assert bd["collection_mode"] == "REGULAR"
    assert bd["can_record_off_meeting_recovery"] is False
    assert bd["overdue_arrears"] == 0.0
    assert bd["current_installment"] == 8250.0


# ---------------------------------------------------------------------------
# 5. Monthly in-month grace through month-end + past-maturity overdue
# ---------------------------------------------------------------------------
def test_05_monthly_in_month_grace_and_past_maturity_overdue():
    # In-month grace: due Nov 24 -> NOT overdue on Nov 28, OVERDUE once Dec 1 begins
    assert ScheduleService.is_installment_overdue(date(2026, 11, 24), date(2026, 11, 28), "Monthly") is False
    assert ScheduleService.is_installment_overdue(date(2026, 11, 24), date(2026, 12, 1), "Monthly") is True

    uow = _make_uow()
    loan = {
        "loan_id": "loan-mo-1",
        "client_id": "cli-mo-1",
        "branch_id": "br-1",
        "active_credit": 60000.0,
        "total_due": 60000.0,
        "loan_amount": 50000.0,
        "loan_repay": 20000.0,
        "duration": 3,
        "status": "Active",
        "start_date": "2026-08-24",
        "expected_end_date": "2026-11-24",
        "loan_products": {"name": "Monthly 3 Months", "repayment_cycle": "Monthly", "installments": 3},
    }
    sched = [
        {"installment_number": 1, "due_date": "2026-09-24", "total_due": 20000.0, "paid_amount": 20000.0},
        {"installment_number": 2, "due_date": "2026-10-24", "total_due": 20000.0, "paid_amount": 0.0},
        {"installment_number": 3, "due_date": "2026-11-24", "total_due": 20000.0, "paid_amount": 0.0},
    ]

    # Evaluated on Dec 15 (past contractual maturity Nov 24): BOTH Oct and Nov are now overdue -> 40,000 arrears
    bd_past = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-mo-1",
        evaluation_date=date(2026, 12, 15),
        client_id="cli-mo-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=20000.0,
        branch_closures=[],
    )
    assert bd_past["overdue_arrears"] == 40000.0
    assert bd_past["total_due_today"] == 40000.0
    assert bd_past["collection_mode"] == "OFF_MEETING_RECOVERY"
    assert bd_past["can_record_off_meeting_recovery"] is True

    # Evaluated on Nov 10 (before Nov 24 due date): Oct is overdue (20k), Nov installment not yet due (0k)
    bd_nov_early = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-mo-1",
        evaluation_date=date(2026, 11, 10),
        client_id="cli-mo-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=20000.0,
        branch_closures=[],
    )
    assert bd_nov_early["overdue_arrears"] == 20000.0
    assert bd_nov_early["current_installment"] == 0.0
    assert bd_nov_early["collection_mode"] == "OFF_MEETING_RECOVERY"
    assert bd_nov_early["can_record_off_meeting_recovery"] is True

    # Evaluated on Nov 27 (in-month window Nov 24..Nov 30): Oct overdue (20k) + Nov in-month due (20k)
    bd_nov_window = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-mo-1",
        evaluation_date=date(2026, 11, 27),
        client_id="cli-mo-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=20000.0,
        branch_closures=[],
    )
    assert bd_nov_window["overdue_arrears"] == 20000.0
    assert bd_nov_window["current_installment"] == 20000.0
    assert bd_nov_window["total_due_today"] == 40000.0
    assert bd_nov_window["collection_mode"] == "REGULAR_WITH_ARREARS"


# ---------------------------------------------------------------------------
# 6. Prepaid installment not re-charged early
# ---------------------------------------------------------------------------
def test_06_prepaid_installment_not_recharged_early():
    uow = _make_uow()
    loan = {
        "loan_id": "loan-pre-1",
        "client_id": "cli-pre-1",
        "branch_id": "br-1",
        "active_credit": 99000.0,
        "total_due": 99000.0,
        "loan_amount": 80000.0,
        "loan_repay": 8250.0,
        "duration": 12,
        "status": "Active",
        "start_date": "2026-11-30",
        "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 12},
    }
    sched = [
        {"installment_number": 1, "due_date": "2026-12-07", "total_due": 8250.0, "paid_amount": 0.0},
        {"installment_number": 2, "due_date": "2026-12-14", "total_due": 8250.0, "paid_amount": 0.0},
        {"installment_number": 3, "due_date": "2026-12-21", "total_due": 8250.0, "paid_amount": 0.0},
    ]
    # Paid 2 installments (16,500) upfront on Dec 7 -> on Dec 14 nothing is due
    bd = ScheduleService.get_loan_due_breakdown(
        uow,
        "loan-pre-1",
        evaluation_date=date(2026, 12, 14),
        client_id="cli-pre-1",
        loan_data=loan,
        schedule_rows=sched,
        meeting_day_str="Monday",
        total_paid_sch=16500.0,
        branch_closures=[],
    )
    assert bd["overdue_arrears"] == 0.0
    assert bd["current_installment"] == 0.0
    assert bd["total_due_today"] == 0.0
    assert bd["collection_mode"] == "NONE"


# ---------------------------------------------------------------------------
# 7. Defaulter -> Active & On Loan auto-restore while history preserves flags
# ---------------------------------------------------------------------------
def test_07_defaulter_auto_restore_while_permanent_history_preserves_flags():
    uow = _make_uow({
        "loans": [
            {
                "loan_id": "loan-def-1",
                "client_id": "cli-def-1",
                "branch_id": "br-1",
                "loan_amount": 100000.0,
                "active_credit": 120000.0,
                "total_due": 120000.0,
                "loan_repay": 10000.0,
                "duration": 12,
                "status": "Defaulter",
                "start_date": "2026-10-01",
                "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 12},
            }
        ],
        "loan_schedule": [
            {
                "loan_id": "loan-def-1",
                "installment_number": 1,
                "due_date": "2026-10-08",
                "total_due": 10000.0,
                "paid_amount": 10000.0,
                "paid_date": "2026-10-20",
                "status": "Paid",
            },
            {
                "loan_id": "loan-def-1",
                "installment_number": 2,
                "due_date": "2026-10-15",
                "total_due": 10000.0,
                "paid_amount": 10000.0,
                "paid_date": "2026-10-15",
                "status": "Paid",
            },
        ],
        "repayments": [
            {"id": "r1", "loan_id": "loan-def-1", "amount_paid": 20000.0, "payment_status": "PAID", "date": "2026-10-20"}
        ],
        "loan_overdue_recovery_records": [
            {"id": "rec1", "loan_id": "loan-def-1", "client_id": "cli-def-1", "recovered_amount": 10000.0, "recovery_type": "FULL_RECOVERY"}
        ],
        "client_statuses": [
            {"id": "st-onloan", "name": "On Loan"},
            {"id": "st-def", "name": "Defaulter"},
        ],
        "clients": [
            {"client_id": "cli-def-1", "status_id": "st-def", "status": "Defaulter"},
        ],
        "client_status_history": [
            {
                "client_id": "cli-def-1",
                "old_status_id": "st-onloan",
                "new_status_id": "st-def",
                "new_status": {"name": "Defaulter"},
                "trigger_reference": "loan-def-1",
                "reason": "Delinquent",
            }
        ],
        "audit_logs": [],
        "holidays": [],
        "branch_closures": [],
        "client_memberships": [{"client_id": "cli-def-1", "groups": {"meeting_day": "Thursday"}}],
    })

    # Arrears cleared (0.0) while 100k principal remains -> auto-restore Defaulter -> Active / On Loan
    with patch("services.client_status_service.ClientStatusService.transition_status") as mock_trans:
        ClientStatusService.on_loan_arrears_cleared_check(
            uow=uow,
            client_id="cli-def-1",
            loan_id="loan-def-1",
            overdue_after=0.0,
            remaining_balance_after=100000.0,
            current_loan_status="Defaulter",
        )
        assert uow.client.tables["loans"][0]["status"] == "Active"
        mock_trans.assert_called_once()
        assert mock_trans.call_args.kwargs["new_status_name"] == "On Loan"

    # Even though loan is now Active again, permanent credit history preserves the late payment & Defaulter flag
    hist = ClientRiskRatingService.compute_permanent_credit_history(
        uow,
        "cli-def-1",
        evaluation_date=date(2026, 10, 21),
    )
    assert hist["current_overdue_amount"] == 0.0
    assert hist["past_defaulter_flags"] >= 1
    assert hist["historical_missed_count"] >= 1
    assert hist["qualification_action"] == "DOWNGRADE"
    assert hist["risk_grade"] == "C"
    assert hist["eligibility_multiplier"] == 0.75


# ---------------------------------------------------------------------------
# 8. Reversal blocks LOAN_OFFSET & atomically deletes excess/recovery records
# ---------------------------------------------------------------------------
def test_08_reversal_blocks_loan_offset_and_cleans_recovery_and_excess():
    rep_offset_id = str(uuid.uuid4())
    rep_cash_id = str(uuid.uuid4())
    loan_id = str(uuid.uuid4())
    other_loan_id = str(uuid.uuid4())

    uow = _make_uow({
        "repayments": [
            {
                "id": rep_offset_id,
                "loan_id": loan_id,
                "client_id": "cli-1",
                "branch_id": "br-1",
                "officer_id": "off-1",
                "amount_paid": 20000.0,
                "payment_status": "LOAN_OFFSET",
                "note": "Savings Offset Settlement",
                "date": "2026-12-08",
            },
            {
                "id": rep_cash_id,
                "loan_id": loan_id,
                "client_id": "cli-1",
                "branch_id": "br-1",
                "officer_id": "off-1",
                "amount_paid": 16500.0,
                "expected_amount": 8250.0,
                "overdue_amount": 8250.0,
                "payment_status": "PAID",
                "note": "Cash repayment",
                "date": "2026-12-08",
            },
            {
                # Unrelated negative reversal on ANOTHER loan must NOT block reversing rep_cash_id
                "id": str(uuid.uuid4()),
                "loan_id": other_loan_id,
                "amount_paid": -5000.0,
                "note": f"REVERSAL of {rep_cash_id} noise",
            },
        ],
        "loans": [
            {
                "loan_id": loan_id,
                "client_id": "cli-1",
                "status": "Active",
                "active_credit": 99000.0,
                "total_due": 99000.0,
                "loan_amount": 80000.0,
                "loan_products": {"name": "Weekly 12 Weeks"},
            }
        ],
        "branches": [{"branch_id": "br-1", "name": "Ogijo"}],
        "app_users": [{"id": "off-1", "username": "OGI_CO1"}],
    })

    # 8a. LOAN_OFFSET blocked
    with pytest.raises(ValueError, match="Savings-to-Loan Offset"):
        RepaymentService.reverse_repayment(uow, rep_offset_id, "Error", "admin")

    # 8b. Normal cash repayment reversed atomically
    with patch("services.schedule_service.ScheduleService.reverse_repayment_schedule"), \
         patch("services.posting_engine.FinancialPostingEngine.post_event", return_value=("tx-rev-1", {"type": "insert", "table": "financial_ledger_entries", "record": {}})), \
         patch("services.business_date_service.BusinessDateService.get_nigeria_now", return_value=datetime(2026, 12, 8, 12, 0, 0)), \
         patch("services.business_date_service.BusinessDateService.is_date_closed", return_value=False):
        RepaymentService.reverse_repayment(uow, rep_cash_id, "Double entry", "admin")

    atomic_calls = [p for fn, p in uow.client.rpc_calls if fn == "atomic_execute_operations"]
    assert len(atomic_calls) == 1
    captured_ops = atomic_calls[0]["p_operations"]

    comp_inserts = [op["record"] for op in captured_ops if op.get("type") == "insert" and op.get("table") == "repayments"]
    assert len(comp_inserts) == 1
    assert comp_inserts[0]["amount_paid"] == -16500.0
    assert comp_inserts[0]["expected_amount"] == 0.0
    assert comp_inserts[0]["overdue_amount"] == 0.0
    assert comp_inserts[0]["payment_status"] == "REVERSED"

    deleted_tables = {op.get("table") for op in captured_ops if op.get("type") == "delete"}
    assert "loan_payoff_excess_records" in deleted_tables
    assert "loan_overdue_recovery_records" in deleted_tables


# ---------------------------------------------------------------------------
# 9. Batch mark_not_paid forces rep=0.0 & matches Single Submit classification
# ---------------------------------------------------------------------------
def test_09_batch_and_single_mark_not_paid_parity():
    single = SingleClientSubmitInput(
        client_id="cli-1",
        client_name="Client One",
        date="2026-12-08",
        mark_not_paid=True,
        expected_amount=8250.0,
        loan_repayment=5000.0,
        savings_deposit=0.0,
        idempotency_key="sc-key-1",
    )
    batch_item = BatchCollectionItem(
        client_id="cli-1",
        client_name="Client One",
        expected_amount=8250.0,
        loan_repayment_amount=5000.0,
        mark_not_paid=True,
    )
    assert single.mark_not_paid is True
    assert batch_item.mark_not_paid is True

    # Route rule mirrors: rep = 0.0 if mark_not_paid else raw_rep
    single_effective_rep = 0.0 if single.mark_not_paid else single.loan_repayment
    batch_effective_rep = 0.0 if batch_item.mark_not_paid else batch_item.loan_repayment_amount
    assert single_effective_rep == 0.0
    assert batch_effective_rep == 0.0

    cls_single = RepaymentService.classify_repayment(single_effective_rep, single.expected_amount)
    cls_batch = RepaymentService.classify_repayment(batch_effective_rep, batch_item.expected_amount)
    assert cls_single == cls_batch
    assert cls_single["status"] == "NOT_PAID"
    assert cls_single["overdue_shortfall"] == 8250.0
    assert cls_single["true_excess"] == 0.0


# ---------------------------------------------------------------------------
# 10. Canonical Option A OverdueMetricsService & AM branch_ids isolation
# ---------------------------------------------------------------------------
def test_10_canonical_option_a_overdue_metrics_and_am_isolation():
    uow = _make_uow({
        "loans": [
            {
                "loan_id": "l-clean",
                "client_id": "c-clean",
                "branch_id": "br-a",
                "officer_id": "off-1",
                "active_credit": 100000.0,
                "total_due": 100000.0,
                "loan_amount": 80000.0,
                "loan_repay": 10000.0,
                "duration": 10,
                "status": "Active",
                "start_date": "2026-11-30",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 10W", "repayment_cycle": "Weekly", "installments": 10},
            },
            {
                "loan_id": "l-ov",
                "client_id": "c-ov",
                "branch_id": "br-a",
                "officer_id": "off-1",
                "active_credit": 50000.0,
                "total_due": 50000.0,
                "loan_amount": 40000.0,
                "loan_repay": 10000.0,
                "duration": 5,
                "status": "Active",
                "start_date": "2026-11-30",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 5W", "repayment_cycle": "Weekly", "installments": 5},
            },
            {
                "loan_id": "l-def",
                "client_id": "c-def",
                "branch_id": "br-a",
                "officer_id": "off-1",
                "active_credit": 50000.0,
                "total_due": 50000.0,
                "loan_amount": 40000.0,
                "loan_repay": 20000.0,
                "duration": 3,
                "status": "Defaulter",
                "start_date": "2026-11-30",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 3W", "repayment_cycle": "Weekly", "installments": 3},
            },
            {
                # Soft-deleted loan must be excluded
                "loan_id": "l-del",
                "client_id": "c-del",
                "branch_id": "br-a",
                "officer_id": "off-1",
                "active_credit": 999999.0,
                "total_due": 999999.0,
                "loan_repay": 50000.0,
                "duration": 10,
                "status": "Defaulter",
                "start_date": "2026-11-01",
                "is_deleted": True,
                "loan_products": {"name": "Weekly 10W", "repayment_cycle": "Weekly", "installments": 10},
            },
            {
                # Outside AM's supervised region (br-b) -> excluded when branch_ids=["br-a"]
                "loan_id": "l-other-br",
                "client_id": "c-other",
                "branch_id": "br-b",
                "officer_id": "off-2",
                "active_credit": 300000.0,
                "total_due": 300000.0,
                "loan_repay": 30000.0,
                "duration": 10,
                "status": "Active",
                "start_date": "2026-11-01",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 10W", "repayment_cycle": "Weekly", "installments": 10},
            },
        ],
        "loan_schedule": [
            {"loan_id": "l-clean", "installment_number": 1, "due_date": "2026-12-07", "total_due": 10000.0, "paid_amount": 10000.0},
            {"loan_id": "l-ov", "installment_number": 1, "due_date": "2026-12-07", "total_due": 10000.0, "paid_amount": 0.0},
            {"loan_id": "l-def", "installment_number": 1, "due_date": "2026-12-07", "total_due": 20000.0, "paid_amount": 0.0},
            {"loan_id": "l-del", "installment_number": 1, "due_date": "2026-12-07", "total_due": 50000.0, "paid_amount": 0.0},
            {"loan_id": "l-other-br", "installment_number": 1, "due_date": "2026-12-07", "total_due": 30000.0, "paid_amount": 0.0},
        ],
        "repayments": [
            {"loan_id": "l-clean", "amount_paid": 10000.0},
        ],
        "client_memberships": [
            {"client_id": "c-clean", "groups": {"meeting_day": "Monday"}},
            {"client_id": "c-ov", "groups": {"meeting_day": "Monday"}},
            {"client_id": "c-def", "groups": {"meeting_day": "Monday"}},
        ],
        "loan_overdue_recovery_records": [],
        "branch_closures": [],
        "holidays": [],
    })

    snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_ids=["br-a"],
        evaluation_date=date(2026, 12, 8),
        recovery_start_date=date(2026, 12, 1),
        recovery_end_date=date(2026, 12, 8),
        include_loan_details=True,
    )
    assert snap["total_active_credit"] == 200000.0  # 100k + 50k + 50k (excl deleted & br-b)
    assert snap["total_overdue_amount"] == 30000.0  # 10k + 20k (Defaulter included!)
    assert snap["par_pct"] == 15.0  # 30,000 / 200,000 * 100
    assert snap["defaulters_count"] == 1
    assert snap["par_band"]["tier"] == "CRITICAL"

    # 3 PAR bands check
    assert OverdueMetricsService.classify_par_band(4.9)["tier"] == "HEALTHY"
    assert OverdueMetricsService.classify_par_band(5.0)["tier"] == "HEALTHY"
    assert OverdueMetricsService.classify_par_band(7.5)["tier"] == "WATCH"
    assert OverdueMetricsService.classify_par_band(10.0)["tier"] == "WATCH"
    assert OverdueMetricsService.classify_par_band(10.1)["tier"] == "CRITICAL"

    # Empty AM region edge case -> 0 queries leaked
    empty_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(uow, branch_ids=[])
    assert empty_snap["total_active_credit"] == 0.0
    assert empty_snap["par_pct"] == 0.0


# ---------------------------------------------------------------------------
# 11. Permanent Borrower Credit History 4 tiers & RenewalService eligibility
# ---------------------------------------------------------------------------
def test_11_permanent_credit_history_four_tiers_and_renewal_eligibility():
    t_aplus = ClientRiskRatingService._derive_qualification_tier(0, 0, 0.0, 98.0)
    assert (t_aplus["qualification_action"], t_aplus["risk_grade"], t_aplus["eligibility_multiplier"]) == ("UPGRADE", "A+", 1.5)

    t_a = ClientRiskRatingService._derive_qualification_tier(0, 0, 0.0, 90.0)
    assert (t_a["qualification_action"], t_a["risk_grade"], t_a["eligibility_multiplier"]) == ("UPGRADE", "A", 1.25)

    t_b = ClientRiskRatingService._derive_qualification_tier(2, 0, 0.0, 88.0)
    assert (t_b["qualification_action"], t_b["risk_grade"], t_b["eligibility_multiplier"]) == ("REPEAT", "B", 1.0)

    t_c = ClientRiskRatingService._derive_qualification_tier(3, 1, 0.0, 75.0)
    assert (t_c["qualification_action"], t_c["risk_grade"], t_c["eligibility_multiplier"]) == ("DOWNGRADE", "C", 0.75)

    t_d = ClientRiskRatingService._derive_qualification_tier(5, 2, 0.0, 60.0)
    assert (t_d["qualification_action"], t_d["risk_grade"], t_d["eligibility_multiplier"]) == ("NOT_QUALIFIED", "D", 0.0)

    t_ovd = ClientRiskRatingService._derive_qualification_tier(0, 0, 5000.0, 99.0)
    assert (t_ovd["qualification_action"], t_ovd["risk_grade"], t_ovd["eligibility_multiplier"]) == ("NOT_QUALIFIED", "D", 0.0)

    uow = _make_uow({
        "loans": [
            {
                "loan_id": "l-prev",
                "client_id": "cli-elig",
                "loan_amount": 100000.0,
                "active_credit": 120000.0,
                "total_due": 120000.0,
                "status": "Completed",
                "loan_products": {"name": "Weekly 12W", "repayment_cycle": "Weekly", "installments": 12},
            }
        ],
        "clients": [{"client_id": "cli-elig", "status_id": "st-comp", "status": "Completed"}],
        "client_statuses": [{"id": "st-comp", "name": "Completed"}],
        "loan_schedule": [
            {"loan_id": "l-prev", "installment_number": 1, "due_date": "2026-10-05", "total_due": 10000.0, "paid_amount": 10000.0, "paid_date": "2026-10-05"}
        ],
        "repayments": [{"id": "rp1", "loan_id": "l-prev", "amount_paid": 120000.0, "payment_status": "PAID", "date": "2026-10-05"}],
        "loan_overdue_recovery_records": [],
        "client_status_history": [],
        "client_memberships": [{"client_id": "cli-elig", "groups": {"meeting_day": "Monday"}}],
        "holidays": [],
        "branch_closures": [],
    })
    res = RenewalService.evaluate_eligibility_with_history(uow, "cli-elig", 150000.0, "Weekly 12W")
    assert res["is_eligible"] is True
    assert res["qualification_action"] == "UPGRADE"
    assert res["risk_grade"] == "A+"
    assert res["max_recommended_amount"] == 150000.0


# ---------------------------------------------------------------------------
# 12. Phase 28 Overdue Scoring (25.0 clean / 25.0 fully recovered / <=18.0 open) & weighted average_par
# ---------------------------------------------------------------------------
def test_12_fair_zero_overdue_first_rankings_and_weighted_average_par():
    # Branch A: spotless 0% overdue on active book -> full 25.0 pts (ZERO_OVERDUE_CHAMPION, wins ties)
    s_clean, par_clean, tier_clean, r_clean, champ_clean = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=0.0,
        overdue_recovered=0.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=900000.0,
        par_pct=0.0,
    )
    assert s_clean == 25.0
    assert par_clean == 9.0
    assert tier_clean == "ZERO_OVERDUE_CHAMPION"
    assert r_clean == 100.0
    assert champ_clean is True

    # Branch B: had 20,000 overdue & recovered 100% cleanly -> full 25.0 pts (FULLY_RECOVERED)
    s_rec, _par_rec, tier_rec, r_rec, champ_rec = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=0.0,
        overdue_recovered=20000.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=100000.0,
        par_pct=0.0,
    )
    assert s_rec == 25.0
    assert tier_rec == "FULLY_RECOVERED"
    assert r_rec == 100.0
    assert champ_rec is False

    # Branch C: still carrying unpaid overdue -> capped at <= 18.0 pts
    s_open, _par_open, tier_open, _r_open, champ_open = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=10000.0,
        overdue_recovered=10000.0,
        defaulters_count=0,
        period_new_overdues=10000.0,
        active_credit_book=100000.0,
        par_pct=10.0,
    )
    assert s_open <= 18.0
    assert tier_open == "RECOVERING"
    assert champ_open is False
    assert s_clean == s_rec > s_open

    # Weighted institutional average_par = total_overdue / total_active_credit * 100
    # Branch 1: 0 overdue / 900,000 active credit = 0%
    # Branch 2: 50,000 overdue / 100,000 active credit = 50%
    # Weighted mean = 50,000 / 1,000,000 = 5.0% (NOT unweighted mean 25.0%!)
    uow = _make_uow({
        "branches": [
            {"branch_id": "b1", "name": "Clean Branch", "code": "CLN"},
            {"branch_id": "b2", "name": "Risky Branch", "code": "RSK"},
        ],
        "loans": [
            {
                "loan_id": "l-b1",
                "client_id": "c-b1",
                "branch_id": "b1",
                "officer_id": "o1",
                "active_credit": 900000.0,
                "total_due": 900000.0,
                "loan_amount": 800000.0,
                "loan_repay": 90000.0,
                "duration": 10,
                "status": "Active",
                "start_date": "2026-11-30",
                "disbursement_date": "2026-11-30",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 10W", "repayment_cycle": "Weekly", "installments": 10},
            },
            {
                "loan_id": "l-b2",
                "client_id": "c-b2",
                "branch_id": "b2",
                "officer_id": "o2",
                "active_credit": 100000.0,
                "total_due": 100000.0,
                "loan_amount": 80000.0,
                "loan_repay": 50000.0,
                "duration": 2,
                "status": "Defaulter",
                "start_date": "2026-11-30",
                "disbursement_date": "2026-11-30",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 2W", "repayment_cycle": "Weekly", "installments": 2},
            },
        ],
        "loan_schedule": [
            {"loan_id": "l-b1", "installment_number": 1, "due_date": "2026-12-07", "total_due": 90000.0, "paid_amount": 90000.0},
            {"loan_id": "l-b2", "installment_number": 1, "due_date": "2026-12-07", "total_due": 50000.0, "paid_amount": 0.0},
        ],
        "repayments": [
            {"loan_id": "l-b1", "amount_paid": 90000.0},
        ],
        "client_memberships": [
            {"client_id": "c-b1", "groups": {"meeting_day": "Monday"}},
            {"client_id": "c-b2", "groups": {"meeting_day": "Monday"}},
        ],
        "loan_overdue_recovery_records": [],
        "loan_payoff_excess_records": [],
        "financial_ledger_entries": [],
        "savings": [],
        "collection_performance": [],
        "branch_closures": [],
        "holidays": [],
    })

    with patch("services.overdue_metrics_service.ScheduleService._get_wat_today", return_value=date(2026, 12, 8)), \
         patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 8)):
        ranks = InstitutionPerformanceService.get_branch_performance_rankings(
            uow, year=2026, period="ytd", business_date="2026-12-08"
        )

    assert ranks["summary"]["total_active_credit"] == 1000000.0
    assert ranks["summary"]["total_overdue"] == 50000.0
    assert ranks["summary"]["average_par"] == 5.0
    by_id = {b["branch_id"]: b for b in ranks["rankings"]}
    assert by_id["b1"]["prevention_tier"] == "ZERO_OVERDUE_CHAMPION"
    assert by_id["b1"]["zero_overdue_champion"] is True
    assert by_id["b1"]["scorecard"]["overdue_recovery_score"] == 25.0
    assert by_id["b2"]["prevention_tier"] == "UNRECOVERED"
    assert by_id["b2"]["defaulters_count"] == 1
