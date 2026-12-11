"""
Verification suite for BIA-SYS-OFFMEETING-001:
1. Defaulter Loan inclusion in Individual & Group Savings-to-Loan Offset options and validation.
2. Single Client Quick Entry atomic commit bundling Personal Savings + Group Savings + Loan Repayment
   in ONE atomic_execute_operations RPC call (and rollback integrity).
3. Strict Weekly off-meeting blocking (including 100% early payoff attempts & no-loan group members),
   holiday/closure-shifted meeting day handling, Daily/Monthly/Ungrouped openness.
4. Overdue recovery + flexible savings (0 or any amount) on off-meeting days with clean
   'Off-Meeting Overdue Recovery' audit tagging across Single Client, Group Sheet, and History.
"""
from datetime import date
from types import SimpleNamespace
from unittest.mock import MagicMock, patch
import uuid

from fastapi import HTTPException
import pytest

from api.routes.co.collections import (
    get_collection_sheet,
    get_collections_history,
    get_single_client_options,
    submit_batch_collections,
    submit_single_client,
)
from api.routes.co.withdrawals import (
    _validate_offset_loan,
    get_group_options,
    get_individual_options,
)
from api.schemas.collections import SingleClientSubmitInput
from api.schemas.financial_writes import BatchCollectionInput, BatchCollectionItem
from models.user import CurrentUser
from services.business_date_service import BusinessDateService


BRANCH_UUID = "997d504e-7f5c-4772-887d-fdd5a4c1183b"
OFFICER_UUID = "c32125e1-c7e5-4a85-8948-12d05b40eaa9"
GROUP_MONDAY_UUID = "11111111-1111-1111-1111-111111111111"
CLIENT_CLEAN_UUID = "22222222-2222-2222-2222-222222222222"
CLIENT_OVD_UUID = "33333333-3333-3333-3333-333333333333"
CLIENT_NOLOAN_UUID = "44444444-4444-4444-4444-444444444444"
CLIENT_DAILY_UUID = "55555555-5555-5555-5555-555555555555"
CLIENT_MONTHLY_UUID = "66666666-6666-6666-6666-666666666666"
CLIENT_UNGROUPED_UUID = "77777777-7777-7777-7777-777777777777"

LOAN_CLEAN_WEEKLY_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1"
LOAN_OVD_WEEKLY_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2"
LOAN_DAILY_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa3"
LOAN_MONTHLY_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa4"
LOAN_DEFAULTER_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa5"
LOAN_DELETED_DEFAULTER_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa6"
LOAN_PENDING_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa7"


class _InMemoryTable:
    def __init__(self, rows):
        self._rows = list(rows or [])
        self._filters = []
        self._order_col = None
        self._order_desc = False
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

    def like(self, col, pat):
        self._filters.append(("like", col, str(pat)))
        return self

    def ilike(self, col, pat):
        self._filters.append(("ilike", col, str(pat)))
        return self

    def is_(self, col, val):
        self._filters.append(("is", col, val))
        return self

    def or_(self, *args, **kwargs):
        return self

    def order(self, col, desc=False):
        self._order_col = col
        self._order_desc = desc
        return self

    def limit(self, n):
        self._limit = n
        return self

    def range(self, start, end):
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
                if rv_s[: len(val)] > val:
                    return False
            elif op == "like":
                prefix = val.rstrip("%")
                if not rv_s.startswith(prefix):
                    return False
            elif op == "ilike":
                if rv_s.lower() != val.replace("%", "").lower():
                    return False
            elif op == "is":
                if str(val).lower() == "null" and rv is not None:
                    return False
        return True

    def execute(self):
        kind, payload = self._pending_op
        if kind == "select":
            matched = [dict(r) for r in self._rows if self._matches(r)]
            if self._order_col:
                matched.sort(key=lambda r: str(r.get(self._order_col) or ""), reverse=self._order_desc)
            if self._limit is not None:
                matched = matched[: self._limit]
            return SimpleNamespace(data=matched)
        if kind == "insert":
            items = payload if isinstance(payload, list) else [payload]
            self._rows.extend(dict(i) for i in items)
            return SimpleNamespace(data=list(items))
        if kind == "update":
            updated = []
            for r in self._rows:
                if self._matches(r):
                    r.update(payload)
                    updated.append(dict(r))
            return SimpleNamespace(data=updated)
        return SimpleNamespace(data=[])


class _InMemoryUOW:
    def __init__(self, tables, rpc_raise=None):
        self.tables = {k: list(v) for k, v in tables.items()}
        self.rpc_calls = []
        self.rpc_raise = rpc_raise
        self.client = self
        self.loans = MagicMock()
        self.loans._resolve_officer_id.return_value = OFFICER_UUID
        self.loans._resolve_branch_id.return_value = BRANCH_UUID
        self.cashbook = MagicMock()
        self.cashbook._resolve_branch_id.return_value = BRANCH_UUID
        self.cashbook.rebuild_projection.return_value = None
        self.repayments = MagicMock()
        self.repayments._resolve_loan_id.return_value = None

        def _fake_prepare_rep_data(rep_obj, **kwargs):
            return {
                "id": getattr(rep_obj, "id", None),
                "loan_id": getattr(rep_obj, "loan_id", None),
                "client_id": getattr(rep_obj, "client_id", None),
                "amount_paid": float(getattr(rep_obj, "amount_paid", 0.0) or 0.0),
                "payment_status": getattr(rep_obj, "payment_status", "PAID"),
                "note": getattr(rep_obj, "note", None),
                "date": str(getattr(rep_obj, "payment_date", "")),
            }

        self.repayments._prepare_db_data.side_effect = _fake_prepare_rep_data
        self.individual_savings = MagicMock()
        self.individual_savings.get_total_balance.return_value = 0.0
        self.group_savings = MagicMock()
        self.group_savings.get_total_balance.return_value = 0.0
        self.group_savings._resolve_group_id.return_value = GROUP_MONDAY_UUID

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        return False

    def table(self, name):
        return _InMemoryTable(self.tables.setdefault(name, []))

    def rpc(self, fn_name, params):
        self.rpc_calls.append((fn_name, params))
        if fn_name == "atomic_execute_operations" and self.rpc_raise is not None:
            raise self.rpc_raise

        def _exec():
            if fn_name == "get_loan_repaid_totals_batch":
                return SimpleNamespace(data=None)
            if fn_name == "get_individual_savings_balances_batch":
                return SimpleNamespace(data=None)
            if fn_name == "atomic_execute_operations":
                for op in (params.get("p_operations") or []):
                    tbl = op.get("table")
                    otype = op.get("type")
                    if otype == "insert" and tbl:
                        self.tables.setdefault(tbl, []).append(dict(op["record"]))
                    elif otype == "update" and tbl:
                        match = op.get("match") or {}
                        for row in self.tables.setdefault(tbl, []):
                            if all(str(row.get(k)) == str(v) for k, v in match.items()):
                                row.update(op.get("record") or {})
                return SimpleNamespace(data={"status": "OK"})
            return SimpleNamespace(data={"action": "PROCEED", "status": "NEW"})

        return SimpleNamespace(execute=_exec)


@pytest.fixture(autouse=True)
def _clear_caches():
    BusinessDateService._operational_cache.clear()
    yield
    BusinessDateService._operational_cache.clear()


def _co_user() -> CurrentUser:
    return CurrentUser(
        id=OFFICER_UUID,
        username="OGI_CO1",
        role="Credit Officer",
        branch="Ogijo",
        branch_id=BRANCH_UUID,
        full_name="Test Officer",
    )


def _base_tables():
    # Calendar anchors:
    # Monday = 2026-12-07, Tuesday = 2026-12-08 (non-holiday open working day)
    # Monday schedule due dates: 2026-11-30 (past), 2026-12-07 (past on Dec 8), 2026-12-14 (future)
    peace_grp = {"group_id": GROUP_MONDAY_UUID, "name": "Peace Group", "meeting_day": "Monday", "group_number": "01", "branch_id": BRANCH_UUID, "officer_id": OFFICER_UUID}
    return {
        "branches": [{"branch_id": BRANCH_UUID, "name": "Ogijo"}],
        "app_users": [{"id": OFFICER_UUID, "username": "OGI_CO1", "full_name": "Test Officer", "branch_id": BRANCH_UUID, "is_active": True}],
        "groups": [peace_grp],
        "branch_closures": [],
        "client_statuses": [{"status_id": "st-onloan", "name": "On Loan"}, {"status_id": "st-def", "name": "Defaulter"}],
        "clients": [
            {
                "client_id": CLIENT_CLEAN_UUID,
                "client_code": "OGI-01-001",
                "name": "Clean Weekly Client",
                "status": "On Loan",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": GROUP_MONDAY_UUID,
                "groups": peace_grp,
                "client_memberships": [{"group_id": GROUP_MONDAY_UUID, "groups": peace_grp}],
                "client_statuses": {"name": "On Loan"},
            },
            {
                "client_id": CLIENT_OVD_UUID,
                "client_code": "OGI-01-002",
                "name": "Overdue Weekly Client",
                "status": "Defaulter",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": GROUP_MONDAY_UUID,
                "groups": peace_grp,
                "client_memberships": [{"group_id": GROUP_MONDAY_UUID, "groups": peace_grp}],
                "client_statuses": {"name": "Defaulter"},
            },
            {
                "client_id": CLIENT_NOLOAN_UUID,
                "client_code": "OGI-01-003",
                "name": "No Loan Weekly Member",
                "status": "Registered",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": GROUP_MONDAY_UUID,
                "groups": peace_grp,
                "client_memberships": [{"group_id": GROUP_MONDAY_UUID, "groups": peace_grp}],
                "client_statuses": {"name": "Registered"},
            },
            {
                "client_id": CLIENT_DAILY_UUID,
                "client_code": "OGI-02-001",
                "name": "Daily Loan Client",
                "status": "On Loan",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": None,
                "groups": None,
                "client_memberships": [],
                "client_statuses": {"name": "On Loan"},
            },
            {
                "client_id": CLIENT_MONTHLY_UUID,
                "client_code": "OGI-02-002",
                "name": "Monthly Loan Client",
                "status": "On Loan",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": None,
                "groups": None,
                "client_memberships": [],
                "client_statuses": {"name": "On Loan"},
            },
            {
                "client_id": CLIENT_UNGROUPED_UUID,
                "client_code": "OGI-02-003",
                "name": "Ungrouped Savings Client",
                "status": "Registered",
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "group_id": None,
                "groups": None,
                "client_memberships": [],
                "client_statuses": {"name": "Registered"},
            },
        ],
        "client_memberships": [
            {"group_id": GROUP_MONDAY_UUID, "client_id": CLIENT_CLEAN_UUID, "clients": {"client_id": CLIENT_CLEAN_UUID, "client_code": "OGI-01-001", "name": "Clean Weekly Client"}},
            {"group_id": GROUP_MONDAY_UUID, "client_id": CLIENT_OVD_UUID, "clients": {"client_id": CLIENT_OVD_UUID, "client_code": "OGI-01-002", "name": "Overdue Weekly Client"}},
            {"group_id": GROUP_MONDAY_UUID, "client_id": CLIENT_NOLOAN_UUID, "clients": {"client_id": CLIENT_NOLOAN_UUID, "client_code": "OGI-01-003", "name": "No Loan Weekly Member"}},
        ],
        "loans": [
            {
                "loan_id": LOAN_CLEAN_WEEKLY_ID,
                "client_id": CLIENT_CLEAN_UUID,
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "loan_amount": 80000.0,
                "active_credit": 80000.0,
                "total_due": 80000.0,
                "loan_repay": 8250.0,
                "status": "Active",
                "is_deleted": False,
                "start_date": "2026-11-30",
                "product_category": "Finance",
                "extra_fields": {"duration": 10},
                "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 10},
            },
            {
                "loan_id": LOAN_OVD_WEEKLY_ID,
                "client_id": CLIENT_OVD_UUID,
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "loan_amount": 80000.0,
                "active_credit": 80000.0,
                "total_due": 80000.0,
                "loan_repay": 8250.0,
                "status": "Defaulter",
                "is_deleted": False,
                "start_date": "2026-11-30",
                "product_category": "Finance",
                "extra_fields": {"duration": 10},
                "loan_products": {"name": "Weekly 12 Weeks", "repayment_cycle": "Weekly", "installments": 10},
            },
            {
                "loan_id": LOAN_DAILY_ID,
                "client_id": CLIENT_DAILY_UUID,
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "loan_amount": 30000.0,
                "active_credit": 30000.0,
                "total_due": 30000.0,
                "loan_repay": 1000.0,
                "status": "Active",
                "is_deleted": False,
                "start_date": "2026-12-07",
                "product_category": "Finance",
                "extra_fields": {"duration": 30},
                "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 30},
            },
            {
                "loan_id": LOAN_MONTHLY_ID,
                "client_id": CLIENT_MONTHLY_UUID,
                "branch_id": BRANCH_UUID,
                "officer_id": OFFICER_UUID,
                "loan_amount": 120000.0,
                "active_credit": 120000.0,
                "total_due": 120000.0,
                "loan_repay": 20000.0,
                "status": "Active",
                "is_deleted": False,
                "start_date": "2026-12-01",
                "product_category": "Finance",
                "extra_fields": {"duration": 6},
                "loan_products": {"name": "Monthly 6 Months", "repayment_cycle": "Monthly", "installments": 6},
            },
        ],
        "loan_schedule": [
            # Clean weekly: installment 1 (2026-11-30) and installment 2 (2026-12-07) are both paid => 0 arrears on Dec 8!
            {"id": "sch-c-1", "loan_id": LOAN_CLEAN_WEEKLY_ID, "installment_number": 1, "due_date": "2026-11-30", "total_due": 8250.0, "paid_amount": 8250.0, "status": "Paid"},
            {"id": "sch-c-2", "loan_id": LOAN_CLEAN_WEEKLY_ID, "installment_number": 2, "due_date": "2026-12-07", "total_due": 8250.0, "paid_amount": 8250.0, "status": "Paid"},
            {"id": "sch-c-3", "loan_id": LOAN_CLEAN_WEEKLY_ID, "installment_number": 3, "due_date": "2026-12-14", "total_due": 8250.0, "paid_amount": 0.0, "status": "Pending"},
            # Overdue weekly: inst 1 paid, inst 2 (2026-12-07) UNPAID => 8250 arrears on Tuesday Dec 8!
            {"id": "sch-o-1", "loan_id": LOAN_OVD_WEEKLY_ID, "installment_number": 1, "due_date": "2026-11-30", "total_due": 8250.0, "paid_amount": 8250.0, "status": "Paid"},
            {"id": "sch-o-2", "loan_id": LOAN_OVD_WEEKLY_ID, "installment_number": 2, "due_date": "2026-12-07", "total_due": 8250.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "sch-o-3", "loan_id": LOAN_OVD_WEEKLY_ID, "installment_number": 3, "due_date": "2026-12-14", "total_due": 8250.0, "paid_amount": 0.0, "status": "Pending"},
            # Daily loan due on Tuesday Dec 8
            {"id": "sch-d-1", "loan_id": LOAN_DAILY_ID, "installment_number": 1, "due_date": "2026-12-08", "total_due": 1000.0, "paid_amount": 0.0, "status": "Pending"},
            # Monthly loan due window Dec 15 - Dec 31 (so on Dec 8 it's outside due window, on Dec 16 it's in window)
            {"id": "sch-m-1", "loan_id": LOAN_MONTHLY_ID, "installment_number": 1, "due_date": "2026-12-15", "total_due": 20000.0, "paid_amount": 0.0, "status": "Pending"},
        ],
        "repayments": [
            {"id": "rep-init-c1", "loan_id": LOAN_CLEAN_WEEKLY_ID, "client_id": CLIENT_CLEAN_UUID, "amount_paid": 16500.0, "date": "2026-12-07", "officer_id": OFFICER_UUID},
            {"id": "rep-init-o1", "loan_id": LOAN_OVD_WEEKLY_ID, "client_id": CLIENT_OVD_UUID, "amount_paid": 8250.0, "date": "2026-11-30", "officer_id": OFFICER_UUID},
        ],
        "individual_savings": [
            {"id": "sav-init-1", "client_id": CLIENT_OVD_UUID, "deposit_amount": 25000.0, "withdrawal_amount": 0.0, "posting_date": "2026-11-20", "officer_id": OFFICER_UUID},
        ],
        "group_savings": [
            {"id": "gsav-init-1", "group_id": GROUP_MONDAY_UUID, "deposit_amount": 40000.0, "withdrawal_amount": 0.0, "posting_date": "2026-11-20", "officer_id": OFFICER_UUID},
        ],
        "withdrawal_requests": [],
        "loan_overdue_recovery_records": [],
        "loan_payoff_excess_records": [],
        "fees": [],
        "audit_logs": [],
        "user_audit_logs": [],
        "event_store": [],
        "financial_transactions": [],
        "collection_performance": [],
    }


def _patch_open_collections(uow, eval_date: date):
    return (
        patch("api.routes.co.collections._resolve_target_date", return_value=eval_date),
        patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=eval_date),
        patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")),
        patch("services.rate_limiter.get_financial_rate_limiter", return_value=SimpleNamespace(check_rate_limit=lambda *a, **kw: (False, 0))),
        patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "PROCEED", "status": "NEW"}),
        patch("services.idempotency_service.IdempotencyService.commit_result"),
        patch("services.idempotency_service.IdempotencyService.record_failure"),
    )


def test_01_defaulter_loan_included_in_individual_and_group_withdrawal_options_and_validation():
    tables = _base_tables()
    tables["loans"].extend([
        {
            "loan_id": LOAN_DEFAULTER_ID,
            "client_id": CLIENT_OVD_UUID,
            "branch_id": BRANCH_UUID,
            "loan_amount": 50000.0,
            "active_credit": 50000.0,
            "total_due": 50000.0,
            "product_category": "Finance",
            "status": "Defaulter",
            "is_deleted": False,
            "extra_fields": {},
            "loan_products": {"name": "Weekly 12 Weeks"},
        },
        {
            "loan_id": LOAN_DELETED_DEFAULTER_ID,
            "client_id": CLIENT_OVD_UUID,
            "branch_id": BRANCH_UUID,
            "loan_amount": 50000.0,
            "active_credit": 50000.0,
            "total_due": 50000.0,
            "product_category": "Finance",
            "status": "Defaulter",
            "is_deleted": True,
            "extra_fields": {},
            "loan_products": {"name": "Weekly 12 Weeks"},
        },
        {
            "loan_id": LOAN_PENDING_ID,
            "client_id": CLIENT_OVD_UUID,
            "branch_id": BRANCH_UUID,
            "loan_amount": 50000.0,
            "active_credit": 50000.0,
            "total_due": 50000.0,
            "product_category": "Finance",
            "status": "Pending",
            "is_deleted": False,
            "extra_fields": {},
            "loan_products": {"name": "Weekly 12 Weeks"},
        },
    ])
    uow = _InMemoryUOW(tables)

    ind_resp = get_individual_options(current_user=_co_user(), uow=uow)
    ovd_client = next(c for c in ind_resp.clients if c.client_id == CLIENT_OVD_UUID)
    ind_lids = {l.loan_id: l for l in ovd_client.eligible_loans}
    assert LOAN_OVD_WEEKLY_ID in ind_lids
    assert LOAN_DEFAULTER_ID in ind_lids
    assert LOAN_DELETED_DEFAULTER_ID not in ind_lids
    assert LOAN_PENDING_ID not in ind_lids
    assert ind_lids[LOAN_DEFAULTER_ID].loan_status == "Defaulter"
    assert "[Defaulter]" in ind_lids[LOAN_DEFAULTER_ID].label

    grp_resp = get_group_options(current_user=_co_user(), uow=uow)
    peace = next(g for g in grp_resp.groups if g.group_id == GROUP_MONDAY_UUID)
    grp_mem = next(m for m in peace.members if m.client_id == CLIENT_OVD_UUID)
    grp_lids = {l.loan_id: l for l in grp_mem.eligible_loans}
    assert LOAN_DEFAULTER_ID in grp_lids
    assert LOAN_DELETED_DEFAULTER_ID not in grp_lids
    assert "[Defaulter]" in grp_lids[LOAN_DEFAULTER_ID].label

    # Validation accepts Defaulter loan (both individual and group) and rejects deleted / pending loans
    _validate_offset_loan(uow, LOAN_DEFAULTER_ID, 8250.0, expected_client_id=CLIENT_OVD_UUID)
    _validate_offset_loan(uow, LOAN_DEFAULTER_ID, 8250.0, expected_group_id=GROUP_MONDAY_UUID)

    with pytest.raises(HTTPException) as del_exc:
        _validate_offset_loan(uow, LOAN_DELETED_DEFAULTER_ID, 5000.0, expected_client_id=CLIENT_OVD_UUID)
    assert del_exc.value.status_code == 400

    with pytest.raises(HTTPException) as pend_exc:
        _validate_offset_loan(uow, LOAN_PENDING_ID, 5000.0, expected_client_id=CLIENT_OVD_UUID)
    assert pend_exc.value.status_code == 400


def test_02_single_client_atomic_commit_bundles_personal_group_and_repayment_in_one_rpc():
    tuesday = date(2026, 12, 8)
    tables = _base_tables()
    uow = _InMemoryUOW(tables)

    payload = SingleClientSubmitInput(
        client_id=CLIENT_OVD_UUID,
        client_name="Overdue Weekly Client",
        group_id=GROUP_MONDAY_UUID,
        group_name="Peace Group",
        loan_id=LOAN_OVD_WEEKLY_ID,
        loan_product="Weekly 12 Weeks",
        savings_deposit=1000.0,
        group_savings_deposit=200.0,
        loan_repayment=8250.0,
        date="2026-12-08",
        idempotency_key="SC-ATOMIC-MIXED-001",
    )

    p1, p2, p3, p4, p5, p6, p7 = _patch_open_collections(uow, tuesday)
    with p1, p2, p3, p4, p5, p6, p7, \
         patch("services.collection_batch_service.unit_of_work.SupabaseUnitOfWork", return_value=uow), \
         patch("services.posting_engine.FinancialPostingEngine.post_event", side_effect=lambda u, ev, **kw: (ev.event_id, {"type": "insert", "table": "financial_transactions", "record": {"transaction_id": ev.event_id, "event_type": ev.event_type}})), \
         patch("services.collection_performance_service.CollectionPerformanceService.record_meeting_collection"):
        resp = submit_single_client(payload=payload, current_user=_co_user(), uow=uow)

    assert resp.success is True
    assert resp.receipt["total_repayment"] == 8250.0
    assert resp.receipt["total_savings"] == 1200.0
    assert resp.receipt["total_cash"] == 9450.0

    # Verify ONE atomic_execute_operations RPC executed containing Personal Savings, Group Savings, Repayment & Recovery!
    atomic_calls = [c for c in uow.rpc_calls if c[0] == "atomic_execute_operations"]
    assert len(atomic_calls) == 1
    ops = atomic_calls[0][1]["p_operations"]
    tables_touched = [op.get("table") for op in ops]
    assert "repayments" in tables_touched
    assert "individual_savings" in tables_touched
    assert "group_savings" in tables_touched
    assert "loan_overdue_recovery_records" in tables_touched

    rep_rec = next(op["record"] for op in ops if op.get("table") == "repayments")
    assert rep_rec["amount_paid"] == 8250.0
    assert "Off-Meeting Overdue Recovery" in rep_rec["note"]

    ind_sav_rec = next(op["record"] for op in ops if op.get("table") == "individual_savings")
    assert ind_sav_rec["deposit_amount"] == 1000.0
    assert ind_sav_rec["remarks"] == "Off-Meeting Overdue Recovery — Personal Savings Deposit"

    grp_sav_rec = next(op["record"] for op in ops if op.get("table") == "group_savings")
    assert grp_sav_rec["deposit_amount"] == 200.0
    assert grp_sav_rec["remarks"].startswith("Off-Meeting Overdue Recovery — Group Savings Deposit from Overdue Weekly Client")

    ovd_rec = next(op["record"] for op in ops if op.get("table") == "loan_overdue_recovery_records")
    assert ovd_rec["recovered_amount"] == 8250.0


def test_03_single_client_atomic_rollback_on_rpc_failure_prevents_partial_commit():
    tuesday = date(2026, 12, 8)
    tables = _base_tables()
    uow = _InMemoryUOW(tables, rpc_raise=RuntimeError("Simulated DB atomic transaction failure"))

    payload = SingleClientSubmitInput(
        client_id=CLIENT_OVD_UUID,
        client_name="Overdue Weekly Client",
        group_id=GROUP_MONDAY_UUID,
        group_name="Peace Group",
        loan_id=LOAN_OVD_WEEKLY_ID,
        loan_product="Weekly 12 Weeks",
        savings_deposit=1000.0,
        group_savings_deposit=200.0,
        loan_repayment=8250.0,
        date="2026-12-08",
        idempotency_key="SC-ATOMIC-FAIL-001",
    )

    with patch("api.routes.co.collections._resolve_target_date", return_value=tuesday), \
         patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=tuesday), \
         patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.rate_limiter.get_financial_rate_limiter", return_value=SimpleNamespace(check_rate_limit=lambda *a, **kw: (False, 0))), \
         patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "PROCEED", "status": "NEW"}), \
         patch("services.idempotency_service.IdempotencyService.record_failure") as mock_fail, \
         patch("services.collection_batch_service.unit_of_work.SupabaseUnitOfWork", return_value=uow), \
         patch("services.posting_engine.FinancialPostingEngine.post_event", side_effect=lambda u, ev, **kw: (ev.event_id, {"type": "insert", "table": "financial_transactions", "record": {"transaction_id": ev.event_id}})):
        with pytest.raises(RuntimeError, match="Simulated DB atomic transaction failure"):
            submit_single_client(payload=payload, current_user=_co_user(), uow=uow)

    mock_fail.assert_called_once()
    # Neither group savings nor individual savings nor repayment rows committed cleanly on failure
    assert len(uow.tables["repayments"]) == 2
    assert len(uow.tables["individual_savings"]) == 1
    assert len(uow.tables["group_savings"]) == 1


def test_04_strict_weekly_off_meeting_lock_in_read_endpoints_and_submit_single_client():
    tuesday = date(2026, 12, 8)
    tables = _base_tables()
    uow = _InMemoryUOW(tables)

    with patch("api.routes.co.collections._resolve_target_date", return_value=tuesday), \
         patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")):
        sheet = get_collection_sheet(group_name="Peace Group", date_str="2026-12-08", current_user=_co_user(), uow=uow)
        assert sheet.group_meeting_day == "Monday"
        assert sheet.is_group_meeting_today is False

        clean_member = next(m for m in sheet.members if m.client_id == CLIENT_CLEAN_UUID)
        assert clean_member.is_off_meeting_locked is True
        assert clean_member.expected_repayment == 0.0

        noloan_member = next(m for m in sheet.members if m.client_id == CLIENT_NOLOAN_UUID)
        assert noloan_member.is_off_meeting_locked is True

        sc_opts = get_single_client_options(date_str="2026-12-08", current_user=_co_user(), uow=uow)
        sc_clean = next(c for c in sc_opts.clients if c.client_id == CLIENT_CLEAN_UUID)
        assert sc_clean.is_off_meeting_locked is True
        assert sc_clean.loans[0].is_off_meeting_locked is True
        assert sc_clean.loans[0].expected_repayment == 0.0

        sc_noloan = next(c for c in sc_opts.clients if c.client_id == CLIENT_NOLOAN_UUID)
        assert sc_noloan.is_off_meeting_locked is True

    p1, p2, p3, p4, p5, p6, p7 = _patch_open_collections(uow, tuesday)
    with p1, p2, p3, p4, p5, p6, p7:
        # 1. Clean Weekly loan regular repayment -> 400
        for bad_kwargs, idx in [
            ({"loan_repayment": 8250.0}, 1),
            ({"loan_repayment": 63500.0}, 2),  # Strict zero-loophole: 100% payoff attempt on off-meeting day blocked!
            ({"savings_deposit": 1000.0}, 3),
            ({"group_savings_deposit": 200.0}, 4),
            ({"mark_not_paid": True}, 5),
        ]:
            payload = SingleClientSubmitInput(
                client_id=CLIENT_CLEAN_UUID,
                client_name="Clean Weekly Client",
                group_id=GROUP_MONDAY_UUID,
                group_name="Peace Group",
                loan_id=LOAN_CLEAN_WEEKLY_ID,
                loan_product="Weekly 12 Weeks",
                date="2026-12-08",
                idempotency_key=f"SC-LOCK-{idx}",
                **bad_kwargs,
            )
            with pytest.raises(HTTPException) as exc:
                submit_single_client(payload=payload, current_user=_co_user(), uow=uow)
            assert exc.value.status_code == 400

        # 2. No-loan Weekly member trying savings on off-meeting Tuesday -> 400
        with pytest.raises(HTTPException) as exc_nl:
            submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_NOLOAN_UUID,
                    client_name="No Loan Weekly Member",
                    group_id=GROUP_MONDAY_UUID,
                    group_name="Peace Group",
                    savings_deposit=500.0,
                    date="2026-12-08",
                    idempotency_key="SC-LOCK-NOLOAN",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert exc_nl.value.status_code == 400

        # 3. Standalone client fee on locked Weekly client -> ALLOWED
        with patch("services.collection_batch_service.save_repayments", return_value={"total_repayment": 0.0, "total_savings": 0.0, "total_fees": 500.0, "total_cash": 500.0}) as mock_save:
            fee_resp = submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_CLEAN_UUID,
                    client_name="Clean Weekly Client",
                    group_id=GROUP_MONDAY_UUID,
                    group_name="Peace Group",
                    app_fee=500.0,
                    date="2026-12-08",
                    idempotency_key="SC-FEE-ONLY-LOCKED",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert fee_resp.success is True
        mock_save.assert_called_once()


def test_05_weekly_off_meeting_recovery_constraints_and_flexible_savings():
    tuesday = date(2026, 12, 8)
    tables = _base_tables()
    uow = _InMemoryUOW(tables)

    p1, p2, p3, p4, p5, p6, p7 = _patch_open_collections(uow, tuesday)
    with p1, p2, p3, p4, p5, p6, p7:
        # Cannot mark NOT PAID on off-meeting day
        with pytest.raises(HTTPException) as exc_np:
            submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_OVD_UUID,
                    client_name="Overdue Weekly Client",
                    group_id=GROUP_MONDAY_UUID,
                    group_name="Peace Group",
                    loan_id=LOAN_OVD_WEEKLY_ID,
                    mark_not_paid=True,
                    date="2026-12-08",
                    idempotency_key="SC-OVD-NOTPAID",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert exc_np.value.status_code == 400

        # Cannot submit savings ONLY on off-meeting day without arrears repayment
        with pytest.raises(HTTPException) as exc_sav_only:
            submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_OVD_UUID,
                    client_name="Overdue Weekly Client",
                    group_id=GROUP_MONDAY_UUID,
                    group_name="Peace Group",
                    loan_id=LOAN_OVD_WEEKLY_ID,
                    savings_deposit=1000.0,
                    loan_repayment=0.0,
                    date="2026-12-08",
                    idempotency_key="SC-OVD-SAVONLY",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert exc_sav_only.value.status_code == 400

        # Arrears repayment with ₦0 savings (flexible savings) -> ALLOWED & tagged
        with patch("services.collection_batch_service.save_repayments", return_value={"total_repayment": 8250.0, "total_savings": 0.0, "total_fees": 0.0, "total_cash": 8250.0}) as mock_save:
            resp = submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_OVD_UUID,
                    client_name="Overdue Weekly Client",
                    group_id=GROUP_MONDAY_UUID,
                    group_name="Peace Group",
                    loan_id=LOAN_OVD_WEEKLY_ID,
                    loan_repayment=8250.0,
                    savings_deposit=0.0,
                    date="2026-12-08",
                    idempotency_key="SC-OVD-ZEROSAV",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert resp.success is True
        passed_row = mock_save.call_args.args[0][0]
        assert passed_row["Note"] == "Off-Meeting Overdue Recovery"


def test_06_holiday_shifted_meeting_day_and_daily_monthly_ungrouped_remain_unblocked():
    # Use a real Nigerian public holiday date (Dec 25 Christmas Day -> Friday; suppose group is Friday Weekly
    # and Monday Dec 28 was declared a branch closure so Tuesday Dec 29 inherits the Friday meeting shift, OR
    # simpler: group meets Monday 2026-12-28 with closure on Dec 28 -> shifted to Tuesday 2026-12-29)
    tuesday_shifted = date(2026, 12, 29)
    tables = _base_tables()
    tables["branch_closures"] = [{"branch_id": BRANCH_UUID, "start_date": "2026-12-28", "end_date": "2026-12-28"}]
    tables["loan_schedule"] = [
        {"id": "sch-c-1", "loan_id": LOAN_CLEAN_WEEKLY_ID, "installment_number": 1, "due_date": "2026-12-29", "total_due": 8250.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sch-d-1", "loan_id": LOAN_DAILY_ID, "installment_number": 1, "due_date": "2026-12-29", "total_due": 1000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sch-m-1", "loan_id": LOAN_MONTHLY_ID, "installment_number": 1, "due_date": "2026-12-15", "total_due": 20000.0, "paid_amount": 0.0, "status": "Pending"},
    ]
    tables["repayments"] = []
    uow = _InMemoryUOW(tables)

    with patch("api.routes.co.collections._resolve_target_date", return_value=tuesday_shifted), \
         patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")):
        sheet = get_collection_sheet(group_name="Peace Group", date_str="2026-12-29", current_user=_co_user(), uow=uow)
        assert sheet.is_group_meeting_today is True
        clean_m = next(m for m in sheet.members if m.client_id == CLIENT_CLEAN_UUID)
        assert clean_m.is_off_meeting_locked is False

        sc_opts = get_single_client_options(date_str="2026-12-29", current_user=_co_user(), uow=uow)
        assert next(c for c in sc_opts.clients if c.client_id == CLIENT_DAILY_UUID).is_off_meeting_locked is False
        assert next(c for c in sc_opts.clients if c.client_id == CLIENT_MONTHLY_UUID).is_off_meeting_locked is False
        assert next(c for c in sc_opts.clients if c.client_id == CLIENT_UNGROUPED_UUID).is_off_meeting_locked is False

    # Also test Tuesday Dec 8 for Daily, Monthly (non-due window), and Ungrouped
    tuesday = date(2026, 12, 8)
    uow_tue = _InMemoryUOW(_base_tables())
    p1, p2, p3, p4, p5, p6, p7 = _patch_open_collections(uow_tue, tuesday)
    with p1, p2, p3, p4, p5, p6, p7:
        # Monthly NOT_PAID outside due window -> 400
        with pytest.raises(HTTPException) as exc_m_np:
            submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_MONTHLY_UUID,
                    client_name="Monthly Loan Client",
                    loan_id=LOAN_MONTHLY_ID,
                    mark_not_paid=True,
                    date="2026-12-08",
                    idempotency_key="SC-MONTHLY-NP",
                ),
                current_user=_co_user(),
                uow=uow_tue,
            )
        assert exc_m_np.value.status_code == 400

        # Ungrouped savings-only -> ALLOWED
        with patch("services.collection_batch_service.save_repayments", return_value={"total_repayment": 0.0, "total_savings": 1500.0, "total_fees": 0.0, "total_cash": 1500.0}):
            resp_ug = submit_single_client(
                payload=SingleClientSubmitInput(
                    client_id=CLIENT_UNGROUPED_UUID,
                    client_name="Ungrouped Savings Client",
                    savings_deposit=1500.0,
                    date="2026-12-08",
                    idempotency_key="SC-UNGROUPED-SAV",
                ),
                current_user=_co_user(),
                uow=uow_tue,
            )
        assert resp_ug.success is True


def test_07_group_batch_off_meeting_blocking_and_recovery_tagging():
    tuesday = date(2026, 12, 8)
    uow = _InMemoryUOW(_base_tables())
    p1, p2, p3, p4, p5, p6, p7 = _patch_open_collections(uow, tuesday)

    with p1, p2, p3, p4, p5, p6, p7:
        # 1. Group savings only on off-meeting day -> 400
        with pytest.raises(HTTPException) as exc_grp_only:
            submit_batch_collections(
                payload=BatchCollectionInput(
                    group_name="Peace Group",
                    date="2026-12-08",
                    group_savings_deposit=500.0,
                    collections=[],
                    idempotency_key="BATCH-OFF-GRP-ONLY",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert exc_grp_only.value.status_code == 400

        # 2. Clean Weekly member in batch on off-meeting day -> 400
        with pytest.raises(HTTPException) as exc_clean_b:
            submit_batch_collections(
                payload=BatchCollectionInput(
                    group_name="Peace Group",
                    date="2026-12-08",
                    collections=[
                        BatchCollectionItem(
                            client_id=CLIENT_CLEAN_UUID,
                            client_name="Clean Weekly Client",
                            loan_id=LOAN_CLEAN_WEEKLY_ID,
                            loan_repayment_amount=8250.0,
                        )
                    ],
                    idempotency_key="BATCH-OFF-CLEAN",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert exc_clean_b.value.status_code == 400

        # 3. Valid off-meeting arrears recovery + member savings + group savings -> ACCEPTED & tagged
        captured = []

        def fake_save_batch(records, **kwargs):
            captured.extend(records)
            return {
                "total_repayment": 8250.0,
                "total_savings": 800.0,
                "total_fees": 0.0,
                "total_cash": 9050.0,
                "items": [],
            }

        with patch("services.collection_batch_service.save_repayments", side_effect=fake_save_batch):
            resp = submit_batch_collections(
                payload=BatchCollectionInput(
                    group_name="Peace Group",
                    date="2026-12-08",
                    group_savings_deposit=300.0,
                    collections=[
                        BatchCollectionItem(
                            client_id=CLIENT_OVD_UUID,
                            client_name="Overdue Weekly Client",
                            loan_id=LOAN_OVD_WEEKLY_ID,
                            loan_product="Weekly 12 Weeks",
                            loan_repayment_amount=8250.0,
                            savings_deposit_amount=500.0,
                        )
                    ],
                    idempotency_key="BATCH-OFF-REC-OK",
                ),
                current_user=_co_user(),
                uow=uow,
            )
        assert resp.success is True
        assert len(captured) == 2
        assert captured[0]["Note"] == "Off-Meeting Overdue Recovery - Peace Group"
        assert captured[0]["savings_remarks"] == "Off-Meeting Overdue Recovery — Personal Savings Deposit"
        assert captured[1]["Note"] == "Off-Meeting Overdue Recovery — Group Savings for Peace Group"


def test_08_collections_history_includes_off_meeting_recovery_flag_in_group_details():
    tuesday = date(2026, 12, 8)
    tables = _base_tables()
    peace_grp = tables["groups"][0]
    tables["repayments"] = [
        {
            "id": "rep-off-hist-1",
            "client_id": CLIENT_OVD_UUID,
            "loan_id": LOAN_OVD_WEEKLY_ID,
            "officer_id": OFFICER_UUID,
            "branch_id": BRANCH_UUID,
            "amount_paid": 8250.0,
            "expected_amount": 8250.0,
            "payment_status": "PAID",
            "note": "Off-Meeting Overdue Recovery",
            "date": "2026-12-08T10:15:00",
            "created_at": "2026-12-08T10:15:00",
            "clients": {"name": "Overdue Weekly Client", "client_code": "OGI-01-002", "group_id": GROUP_MONDAY_UUID, "groups": peace_grp},
            "loans": {"loan_products": {"name": "Weekly 12 Weeks"}},
        }
    ]
    tables["individual_savings"] = [
        {
            "id": "sav-off-hist-1",
            "client_id": CLIENT_OVD_UUID,
            "officer_id": OFFICER_UUID,
            "branch_id": BRANCH_UUID,
            "deposit_amount": 500.0,
            "remarks": "Off-Meeting Overdue Recovery — Personal Savings Deposit",
            "posting_date": "2026-12-08",
            "created_at": "2026-12-08T10:15:00",
            "clients": {"name": "Overdue Weekly Client", "client_code": "OGI-01-002", "group_id": GROUP_MONDAY_UUID, "groups": peace_grp},
        }
    ]
    tables["group_savings"] = [
        {
            "id": "gsav-off-hist-1",
            "group_id": GROUP_MONDAY_UUID,
            "officer_id": OFFICER_UUID,
            "branch_id": BRANCH_UUID,
            "deposit_amount": 200.0,
            "remarks": "Off-Meeting Overdue Recovery — Group Savings Deposit from Overdue Weekly Client",
            "posting_date": "2026-12-08",
            "created_at": "2026-12-08T10:15:00",
            "groups": peace_grp,
        }
    ]
    tables["fees"] = []
    uow = _InMemoryUOW(tables)

    with patch("api.routes.co.collections._resolve_target_date", return_value=tuesday):
        hist = get_collections_history(date_str="2026-12-08", officer="All Officers", search=None, current_user=_co_user(), uow=uow)

    assert len(hist.groups) == 1
    details = hist.groups[0].details
    assert len(details) == 3
    assert all(d["is_off_meeting_recovery"] is True for d in details)
    assert any("Off-Meeting Overdue Recovery" in d["note"] for d in details)
