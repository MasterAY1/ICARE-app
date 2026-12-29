"""
Comprehensive regression tests for BIA-BM-OPS-004:
1. BIA-BM-LOAN-001: Pending loan rejection SYSTEM transition + BR-CLI-004 manual guard intact.
2. BIA-BM-CASHBOOK-002: CO-only physical cash custody vs BM-only bank ops + PD4 BANK-only restriction.
3. BIA-REP-SALARY-003: Receipts & Payments explicit Staff Salaries row (0.00 variance) + COA BANK-only channels.
4. BIA-CASH-IDEM-004: Strictly required 3-layer idempotency across all cashbook/treasury/AM/bank-rec endpoints.
"""
from datetime import date
from unittest.mock import MagicMock, patch

from fastapi import Header, HTTPException
from fastapi.testclient import TestClient
import pytest

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser
from services.client_status_service import ClientStatusService
from services.coa_catalog import list_expense_categories_for_ui, validate_sub_account_for_category
from services.idempotency_service import IdempotencyService
from services.loan_service import LoanService
from services.report_service import ReportService

BRANCH_ID = "11111111-1111-1111-1111-111111111111"
CO_ID = "22222222-2222-2222-2222-222222222222"
BM_ID = "33333333-3333-3333-3333-333333333333"
AM_ID = "44444444-4444-4444-4444-444444444444"
CLIENT_ID = "55555555-5555-5555-5555-555555555555"
LOAN_ID = "66666666-6666-6666-6666-666666666666"
POST_DATE_STR = "2026-12-29"


class _ChainMock:
    def __init__(self, data=None):
        self._data = list(data or [])

    def select(self, *a, **kw):
        return self

    def insert(self, *a, **kw):
        return self

    def update(self, *a, **kw):
        return self

    def eq(self, *a, **kw):
        return self

    def neq(self, *a, **kw):
        return self

    def in_(self, *a, **kw):
        return self

    def lte(self, *a, **kw):
        return self

    def gte(self, *a, **kw):
        return self

    def limit(self, *a, **kw):
        return self

    def order(self, *a, **kw):
        return self

    def execute(self):
        return MagicMock(data=self._data)


def _make_user(uid, username, role, branch="Ogijo", branch_id=BRANCH_ID, assigned_branch_ids=None):
    return CurrentUser(
        id=uid,
        username=username,
        full_name=username,
        role=role,
        branch=branch,
        branch_id=branch_id,
        assigned_branch_ids=assigned_branch_ids or ([branch_id] if branch_id else []),
    )


def _make_uow(table_map=None):
    uow = MagicMock()
    uow.cashbook._resolve_branch_id.return_value = BRANCH_ID
    uow.loans._resolve_officer_id.return_value = CO_ID
    tmap = table_map or {}
    uow.client.table.side_effect = lambda name: _ChainMock(tmap.get(name, []))
    return uow


# =============================================================================
# 1. BIA-BM-LOAN-001: Pending Loan Rejection Status Transitions
# =============================================================================

@pytest.mark.parametrize(
    "remaining_loans,expected_status",
    [
        ([], "Registered"),
        ([{"loan_id": "l-del", "status": "Active", "is_deleted": True}], "Registered"),
        ([{"loan_id": "l-comp", "status": "Completed", "is_deleted": False}], "Completed"),
        ([{"loan_id": "l-def", "status": "Defaulter", "is_deleted": False}, {"loan_id": "l-comp", "status": "Completed", "is_deleted": False}], "Defaulter"),
        ([{"loan_id": "l-act", "status": "Active", "is_deleted": False}, {"loan_id": "l-def", "status": "Defaulter", "is_deleted": False}], "On Loan"),
        ([{"loan_id": "l-pend", "status": "Pending", "is_deleted": False}, {"loan_id": "l-act", "status": "Active", "is_deleted": False}], "Pending Loan"),
    ],
)
def test_on_loan_rejected_priority_uses_system_trigger(remaining_loans, expected_status):
    uow = _make_uow({"loans": remaining_loans})
    ops = []
    with patch.object(ClientStatusService, "transition_status", return_value=True) as mock_tr:
        resolved = ClientStatusService.on_loan_rejected(
            uow=uow,
            client_id=CLIENT_ID,
            loan_id=LOAN_ID,
            rejected_by=BM_ID,
            reason="Failed eligibility review",
            defer_operations=ops,
        )
    assert resolved == expected_status
    mock_tr.assert_called_once()
    kwargs = mock_tr.call_args.kwargs
    assert kwargs["new_status_name"] == expected_status
    assert kwargs["trigger_type"] == "SYSTEM"
    assert kwargs["trigger_reference"] == LOAN_ID
    assert kwargs["defer_operations"] is ops


def test_loan_service_reject_loan_uses_on_loan_rejected_and_keeps_manual_guard():
    # BR-CLI-004 manual guard must remain strictly enforced for CO manual edits
    err = ClientStatusService.validate_manual_transition("Pending Loan", "Registered")
    assert err is not None and "Dormant" in err

    uow = _make_uow({"loans": [{"loan_id": LOAN_ID, "client_id": CLIENT_ID, "branch_id": BRANCH_ID, "status": "Pending", "extra_fields": {}}]})
    uow.client.rpc.return_value.execute.return_value = MagicMock(data=None)

    with patch.object(ClientStatusService, "on_loan_rejected", return_value="Registered") as mock_rej:
        LoanService.reject_loan(uow, LOAN_ID, rejected_by=BM_ID, reason="Declined")
    mock_rej.assert_called_once()
    assert mock_rej.call_args.kwargs["client_id"] == CLIENT_ID
    assert mock_rej.call_args.kwargs["loan_id"] == LOAN_ID
    uow.client.rpc.assert_called_once()
    assert uow.client.rpc.call_args.args[0] == "atomic_execute_operations"


# =============================================================================
# 2. BIA-BM-CASHBOOK-002: CO-Only Physical Cash Custody & PD4 BANK-Only
# =============================================================================

def test_pd4_contingency_remittance_is_bank_only():
    with pytest.raises(ValueError, match="Bank Transfer"):
        validate_sub_account_for_category("OFFICE_EXPENSE", "4404")
    with pytest.raises(ValueError, match="Bank Transfer"):
        validate_sub_account_for_category("OFFICE_EXPENSE", "PD4")

    assert validate_sub_account_for_category("CONTINGENCY_REMITTANCE", "4404") == "4404"
    assert validate_sub_account_for_category("BANK_OFFICE_EXPENSE", "4404") == "4404"
    assert validate_sub_account_for_category("OFFICE_EXPENSE", "4301") == "4301"

    ui_cat = list_expense_categories_for_ui()
    groups = {g["group_code"]: g["items"] for g in ui_cat["expense_groups"]}
    assert all(i["channels"] == ["BANK"] for i in groups["PA"])
    pd4 = next(i for i in groups["PD"] if i["annex_code"] == "PD4")
    assert pd4["channels"] == ["BANK"]


def test_bm_blocked_from_direct_bank_deposit_and_cash_expense_everywhere():
    client = TestClient(app)
    bm_user = _make_user(BM_ID, "bm_ogijo", "Branch Manager")
    co_user = _make_user(CO_ID, "co_ogijo", "Credit Officer")
    uow = _make_uow()
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        # BM blocked on Master Cashbook direct cash routes (403)
        app.dependency_overrides[get_current_user] = lambda: bm_user
        r1 = client.post(
            "/api/v1/bm/cashbook/treasury/bank-deposit",
            json={"date": POST_DATE_STR, "amount": 5000.0, "reason": "Cash sweep"},
        )
        r2 = client.post(
            "/api/v1/bm/cashbook/treasury/cash-expense",
            json={"date": POST_DATE_STR, "amount": 1000.0, "reason": "Office fuel"},
        )
        assert r1.status_code == 403
        assert r2.status_code == 403

        # BM also blocked on CO cashbook bank-deposit and cash-expense-request (403)
        r3 = client.post(
            "/api/v1/co/cashbook/bank-deposit",
            json={"amount": 5000.0, "reason": "Cash sweep", "idempotency_key": "bm-co-dep"},
        )
        r4 = client.post(
            "/api/v1/co/cashbook/cash-expense-request",
            json={"amount": 1000.0, "reason": "Office fuel", "idempotency_key": "bm-co-exp"},
        )
        assert r3.status_code == 403
        assert r4.status_code == 403

        # CO cash expense request routes strictly through submit_co_cash_expense (PENDING_BM)
        app.dependency_overrides[get_current_user] = lambda: co_user
        with patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "PROCEED"}), \
             patch("services.idempotency_service.IdempotencyService.commit_result"), \
             patch("services.branch_treasury_request_service.BranchTreasuryRequestService.submit_co_cash_expense", return_value={"success": True, "request_id": "req-1", "status": "PENDING_BM"}) as mock_sub, \
             patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_local_cash_expense") as mock_direct:
            r5 = client.post(
                "/api/v1/co/cashbook/cash-expense-request",
                json={"amount": 1500.0, "reason": "Field transport fare", "idempotency_key": "co-exp-1"},
            )
            assert r5.status_code == 200
            assert r5.json()["status"] == "PENDING_BM"
            mock_sub.assert_called_once()
            assert mock_sub.call_args.kwargs["idempotency_key"] == "co-exp-1"
            mock_direct.assert_not_called()
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 3. BIA-REP-SALARY-003: Receipts & Payments Explicit Staff Salaries Line Item
# =============================================================================

def test_receipts_and_payments_splits_staff_salaries_with_zero_variance():
    gl_rows = [
        # Bank funding in: DR 1051 100,000 / CR 3100 100,000
        {"account_code": "1051", "side": "debit", "amount": 100000.0, "financial_transactions": {"posting_date": "2026-12-05", "narration": "HO float", "event_id": "e1"}},
        {"account_code": "3100", "side": "credit", "amount": 100000.0, "financial_transactions": {"posting_date": "2026-12-05", "narration": "HO float", "event_id": "e1"}},
        # Staff Salary PA2 (4102) paid by bank: DR 4102 45,000 / CR 1051 45,000
        {"account_code": "4102", "side": "debit", "amount": 45000.0, "financial_transactions": {"posting_date": "2026-12-20", "narration": "BM Salary", "event_id": "e2"}},
        {"account_code": "1051", "side": "credit", "amount": 45000.0, "financial_transactions": {"posting_date": "2026-12-20", "narration": "BM Salary", "event_id": "e2"}},
        # Legacy Staff Salary (4100) paid by bank: DR 4100 5,000 / CR 1051 5,000
        {"account_code": "4100", "side": "debit", "amount": 5000.0, "financial_transactions": {"posting_date": "2026-12-21", "narration": "General Salary", "event_id": "e3"}},
        {"account_code": "1051", "side": "credit", "amount": 5000.0, "financial_transactions": {"posting_date": "2026-12-21", "narration": "General Salary", "event_id": "e3"}},
        # Office Expense PB2 (4202): DR 4202 12,000 / CR 1051 12,000
        {"account_code": "4202", "side": "debit", "amount": 12000.0, "financial_transactions": {"posting_date": "2026-12-22", "narration": "Electricity", "event_id": "e4"}},
        {"account_code": "1051", "side": "credit", "amount": 12000.0, "financial_transactions": {"posting_date": "2026-12-22", "narration": "Electricity", "event_id": "e4"}},
    ]
    events = [
        {"event_id": "e1", "event_type": "CashTransferred_HO_In", "payload": {"narration": "HO float"}},
        {"event_id": "e2", "event_type": "SalaryPaid", "payload": {"narration": "BM Salary"}},
        {"event_id": "e3", "event_type": "SalaryPaid", "payload": {"narration": "General Salary"}},
        {"event_id": "e4", "event_type": "BankExpenseRecorded", "payload": {"narration": "Electricity"}},
    ]
    uow = _make_uow({
        "branches": [{"branch_id": BRANCH_ID, "name": "Ogijo"}],
        "financial_ledger_entries": gl_rows,
        "event_store": events,
    })

    with patch("services.report_service.fetch_all_paginated", side_effect=[gl_rows, events]), \
         patch("services.area_manager_service.AreaManagerService.resolve_area_name", return_value="Area 1"), \
         patch("services.overdue_metrics_service.OverdueMetricsService.compute_overdue_and_par_snapshot", return_value={"total_overdue_amount": 0.0}), \
         patch("services.report_service.ReportService.get_monthly_deposit_statement", return_value={"rows": []}), \
         patch("services.report_service.ReportService.get_monthly_credit_statement", return_value={"rows": []}):
        out = ReportService.get_official_trial_balance_and_receipts_payments(uow, branch_id=BRANCH_ID, year=2026, month=12)

    rp = out["receipts_and_payments"]
    pay_map = {p["item"]: p["amount"] for p in rp["payments"]}
    assert pay_map["Staff Salaries"] == 50000.0
    assert pay_map["Paid to Other Sources & Operational Expenses"] == 12000.0
    assert rp["total_receipts"] == 100000.0
    assert rp["total_payments"] == 100000.0
    assert rp["variance"] == 0.0


# =============================================================================
# 4. BIA-CASH-IDEM-004: Strictly Required 3-Layer Idempotency
# =============================================================================

def test_resolve_key_guards_missing_and_fastapi_header_sentinel():
    with pytest.raises(HTTPException) as exc:
        IdempotencyService.resolve_key(None, None)
    assert exc.value.status_code == 422

    with pytest.raises(HTTPException) as exc2:
        IdempotencyService.resolve_key("   ", Header(default=None, alias="X-Idempotency-Key"))
    assert exc2.value.status_code == 422

    assert IdempotencyService.resolve_key(None, "hdr-key-1") == "hdr-key-1"
    assert IdempotencyService.resolve_key("body-key-1", "hdr-key-1") == "body-key-1"


@pytest.mark.parametrize(
    "role,path,payload",
    [
        ("Credit Officer", "/api/v1/co/cashbook/bank-deposit", {"amount": 5000.0, "reason": "Cash sweep"}),
        ("Credit Officer", "/api/v1/co/cashbook/cash-expense-request", {"amount": 1000.0, "reason": "Transport fare"}),
        ("Credit Officer", "/api/v1/co/cashbook/reversal-request", {"record_id": "tx-1", "record_type": "Cashbook", "reason": "Wrong amount"}),
        ("Credit Officer", "/api/v1/co/cashbook/eod-adjustments", {"date": POST_DATE_STR, "bank_deposit": 5000.0}),
        ("Branch Manager", "/api/v1/bm/cashbook/treasury/bank-funding-in", {"date": POST_DATE_STR, "source_type": "HO_TRANSFER_IN", "amount": 10000.0, "reason": "Float"}),
        ("Branch Manager", "/api/v1/bm/cashbook/treasury/withdrawal-request", {"date": POST_DATE_STR, "category": "STAFF_SALARY", "amount": 50000.0, "reason": "Monthly salary"}),
        ("Branch Manager", "/api/v1/bm/cashbook/treasury/co-expenses/approve", {"request_id": "req-1"}),
        ("Branch Manager", "/api/v1/bm/cashbook/treasury/co-expenses/reject", {"request_id": "req-1", "notes": "No receipt"}),
        ("Branch Manager", "/api/v1/bm/cashbook/eod-close", {"date": POST_DATE_STR}),
        ("Branch Manager", "/api/v1/bm/cashbook/reversals/approve", {"request_id": "rev-1"}),
        ("Branch Manager", "/api/v1/bm/cashbook/reversals/reject", {"request_id": "rev-1"}),
        ("Branch Manager", "/api/v1/bm/cashbook/reversals/flag-treasury", {"transaction_id": "tx-1", "reason": "Duplicate"}),
        ("Area Manager", "/api/v1/am/approve-branch-withdrawal", {"request_id": "bwd-1"}),
        ("Area Manager", "/api/v1/am/reject-branch-withdrawal", {"request_id": "bwd-1", "reason": "Unclear memo"}),
        ("Area Manager", "/api/v1/am/approve-branch-reversal", {"request_id": "rev-1"}),
        ("Area Manager", "/api/v1/am/reject-branch-reversal", {"request_id": "rev-1", "reason": "Not valid"}),
        ("Admin", "/api/v1/reports/bank-reconciliation/post-bank-item", {"branch_name": "Ogijo", "date": POST_DATE_STR, "entry_type": "BANK_CHARGES", "amount": 100.0, "reason": "SMS fee"}),
    ],
)
def test_all_cashbook_and_treasury_routes_require_idempotency_key(role, path, payload):
    client = TestClient(app)
    uid = CO_ID if role == "Credit Officer" else (BM_ID if role == "Branch Manager" else AM_ID)
    user = _make_user(uid, f"user_{role.lower().replace(' ', '_')}", role)
    uow = _make_uow({
        "correction_requests": [{"id": "rev-1", "branch_id": BRANCH_ID}],
        "branches": [{"branch_id": BRANCH_ID, "name": "Ogijo"}],
        "monthly_report_submissions": [],
    })
    app.dependency_overrides[get_current_user] = lambda: user
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
             patch("services.monthly_report_workflow_service.MonthlyReportWorkflowService.get_submission_status", return_value={"status": "DRAFT"}):
            res = client.post(path, json=payload)
        assert res.status_code == 422, f"{path} expected 422 got {res.status_code}: {res.text}"
        assert "idempotency_key" in res.json()["detail"].lower()
    finally:
        app.dependency_overrides.clear()


def test_client_fee_requires_idempotency_key_and_replays_cleanly():
    client = TestClient(app)
    co_user = _make_user(CO_ID, "co_ogijo", "Credit Officer")
    uow = _make_uow({
        "clients": [{"client_id": CLIENT_ID, "client_code": "CL-1", "name": "Ada", "branch_id": BRANCH_ID}],
    })
    app.dependency_overrides[get_current_user] = lambda: co_user
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")):
            missing = client.post(
                "/api/v1/co/cashbook/client-fee",
                json={"client_id": CLIENT_ID, "fee_type": "Passbook", "amount": 500.0, "date": POST_DATE_STR},
            )
            assert missing.status_code == 422

        cached_receipt = {
            "success": True,
            "message": "Recorded Passbook Fee",
            "fee_id": "fee-cached-1",
            "date": POST_DATE_STR,
            "client_name": "Ada",
            "fee_type": "PASSBOOK",
            "amount": 500.0,
        }
        with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
             patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "REPLAY", "response_body": cached_receipt}):
            replayed = client.post(
                "/api/v1/co/cashbook/client-fee",
                headers={"X-Idempotency-Key": "hdr-fee-1"},
                json={"client_id": CLIENT_ID, "fee_type": "Passbook", "amount": 500.0, "date": POST_DATE_STR},
            )
            assert replayed.status_code == 200
            assert replayed.json()["fee_id"] == "fee-cached-1"
            uow.client.rpc.assert_not_called()
    finally:
        app.dependency_overrides.clear()


def test_execute_idempotent_lifecycle_conflict_mismatch_and_retry_recovery():
    uow = _make_uow()
    # 1. CONFLICT -> 409
    with patch.object(IdempotencyService, "acquire_lock", side_effect=HTTPException(status_code=409, detail="In progress")):
        with pytest.raises(HTTPException) as exc409:
            IdempotencyService.execute_idempotent(uow, "k-1", "scope", {"a": 1}, lambda: {"ok": True})
        assert exc409.value.status_code == 409

    # 2. PAYLOAD MISMATCH -> 422
    with patch.object(IdempotencyService, "acquire_lock", side_effect=HTTPException(status_code=422, detail="Mismatch")):
        with pytest.raises(HTTPException) as exc422:
            IdempotencyService.execute_idempotent(uow, "k-1", "scope", {"a": 2}, lambda: {"ok": True})
        assert exc422.value.status_code == 422

    # 3. FAILURE -> records failure so retry can proceed cleanly
    with patch.object(IdempotencyService, "acquire_lock", return_value={"action": "PROCEED"}), \
         patch.object(IdempotencyService, "record_failure") as mock_fail, \
         patch.object(IdempotencyService, "commit_result") as mock_commit:
        with pytest.raises(RuntimeError, match="transient db drop"):
            IdempotencyService.execute_idempotent(
                uow, "k-retry", "scope", {"a": 1}, lambda: (_ for _ in ()).throw(RuntimeError("transient db drop"))
            )
        mock_fail.assert_called_once()
        mock_commit.assert_not_called()

    # 4. Retry succeeds -> commits result
    with patch.object(IdempotencyService, "acquire_lock", return_value={"action": "PROCEED"}), \
         patch.object(IdempotencyService, "commit_result") as mock_commit:
        out = IdempotencyService.execute_idempotent(uow, "k-retry", "scope", {"a": 1}, lambda: {"success": True})
        assert out == {"success": True}
        mock_commit.assert_called_once()
