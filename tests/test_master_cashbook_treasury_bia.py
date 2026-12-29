"""
tests/test_master_cashbook_treasury_bia.py
Deterministic unit & FastAPI route verification suite for BIA-BM-MCASH-001:
1. Unbanked Vault + Local Field Cash Expense (10k -> 2k BM-approved expense + 8k bank deposit = 0 Vault).
2. Manual Branch Bank Withdrawals (BM submits -> AM approves CR 1050 with Net Vault = 0, or AM rejects untouched).
3. EOD Close guards (blocks PENDING_BM CO expenses, rebuilds Master Cashbook first, preserves negative Vault).
4. Treasury Reversal symmetry, no double-deduction, and idempotency guards.
5. Master Cashbook projection fixes (Accountant/Coordinator CO exclusion, Asset Loan single-count, gl_vault_adj_in).
6. AM EOD confirm/reject fixes, Director write exclusion, retired bulk manual-entries, and CO EOD hardening.
"""
from datetime import date
from types import SimpleNamespace
from unittest.mock import MagicMock, patch
import uuid

from fastapi.testclient import TestClient
import pytest

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser
from services.area_manager_service import AreaManagerService
from services.branch_treasury_request_service import BranchTreasuryRequestService
from services.business_date_service import BusinessDateService
from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
from services.financial_reconciliation_service import FinancialReconciliationService
from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
from services.posting_engine import FinancialPostingEngine
from services.treasury_service import TreasuryService


BRANCH_ID = "11111111-1111-1111-1111-111111111111"
CO_ID = "22222222-2222-2222-2222-222222222222"
BM_ID = "33333333-3333-3333-3333-333333333333"
AM_ID = "44444444-4444-4444-4444-444444444444"
POST_DATE = date(2026, 11, 27)
POST_DATE_STR = "2026-11-27"


class _ChainMock:
    def __init__(self, data=None, on_exec=None):
        self._data = data if data is not None else []
        self._on_exec = on_exec
        self._op = "select"
        self._payload = None
        self._filters = {}

    def select(self, *args, **kwargs):
        self._op = "select"
        return self

    def insert(self, payload):
        self._op = "insert"
        self._payload = payload
        return self

    def update(self, payload):
        self._op = "update"
        self._payload = payload
        return self

    def upsert(self, payload, **kwargs):
        self._op = "upsert"
        self._payload = payload
        return self

    def eq(self, k, v):
        self._filters[k] = v
        return self

    def neq(self, k, v):
        return self

    def in_(self, k, v):
        self._filters[f"{k}__in"] = v
        return self

    def gt(self, k, v):
        self._filters[f"{k}__gt"] = v
        return self

    def gte(self, k, v):
        self._filters[f"{k}__gte"] = v
        return self

    def lt(self, k, v):
        return self

    def lte(self, k, v):
        return self

    def ilike(self, *args, **kwargs):
        return self

    def is_(self, *args, **kwargs):
        return self

    def or_(self, *args, **kwargs):
        return self

    def order(self, *args, **kwargs):
        return self

    def limit(self, *args, **kwargs):
        return self

    def execute(self):
        if self._on_exec:
            out = self._on_exec(self._op, self._filters, self._payload)
            if out is not None:
                return MagicMock(data=out)
        return MagicMock(data=self._data)


@pytest.fixture(autouse=True)
def _reset_caches():
    BusinessDateService._operational_cache.clear()
    FinancialPostingEngine._rules_cache.clear()
    FinancialPostingEngine._branch_cache.clear()
    FinancialPostingEngine._officer_cache.clear()
    yield
    BusinessDateService._operational_cache.clear()
    FinancialPostingEngine._rules_cache.clear()
    FinancialPostingEngine._branch_cache.clear()
    FinancialPostingEngine._officer_cache.clear()


def _make_posting_uow(captured_rpc_calls: list, table_map: dict):
    uow = MagicMock()

    def _rule_lookup(event_type, version=1):
        rules = {
            "ExpenseRecorded": ("4000", "1000"),
            "ExpenseReversed": ("1000", "4000"),
            "BankExpenseRecorded": ("4000", "1050"),
            "BankExpenseReversed": ("1050", "4000"),
            "BankDeposited": ("1050", "1000"),
            "BankDepositReversed": ("1000", "1050"),
            "SalaryPaid": ("4100", "1050"),
            "SalaryReversed": ("1050", "4100"),
            "CashTransferred_HO_In": ("1050", "3100"),
            "CashTransferred_HO_Out": ("3100", "1050"),
            "CashTransferred_HO_Out_Reversed": ("1050", "3100"),
        }
        if event_type in rules:
            return SimpleNamespace(debit_account=rules[event_type][0], credit_account=rules[event_type][1])
        return None

    uow.posting_rules.get_rule.side_effect = _rule_lookup

    def _rpc(name, params):
        captured_rpc_calls.append((name, params))
        return _ChainMock([])

    uow.client.rpc.side_effect = _rpc
    uow.client.table.side_effect = lambda t: table_map.get(t, lambda: _ChainMock([]))()
    return uow


# =============================================================================
# 1. UNBANKED VAULT + CO LOCAL FIELD CASH EXPENSE + BANK DEPOSIT FLOW
# =============================================================================

def test_co_10k_collection_2k_bm_approved_expense_8k_bank_deposit_balances_to_zero_vault():
    """
    CO1 collects ₦10,000 in field, spends ₦2,000 transport with BM approval, deposits ₦8,000 to bank.
    Result: Closing Vault (1000) = ₦0.00, Bank (1050) = +₦8,000, Office Expenses = ₦2,000.
    """
    rpc_calls = []
    stored_requests = {}

    def _btr_table():
        def on_exec(op, filters, payload):
            if op == "select" and "id" in filters:
                rec = stored_requests.get(filters["id"])
                return [rec] if rec else []
            return list(stored_requests.values())
        return _ChainMock([], on_exec=on_exec)

    def _users_table():
        def on_exec(op, filters, payload):
            if filters.get("username") == "co1":
                return [{"id": CO_ID, "username": "co1", "full_name": "Officer One", "role": "Credit Officer"}]
            if filters.get("id") == CO_ID:
                return [{"id": CO_ID, "username": "co1", "full_name": "Officer One", "role": "Credit Officer"}]
            if filters.get("id") == BM_ID:
                return [{"id": BM_ID, "username": "bm1", "full_name": "Branch Mgr", "role": "Branch Manager"}]
            return [{"id": CO_ID, "username": "co1", "full_name": "Officer One", "role": "Credit Officer"}]
        return _ChainMock([], on_exec=on_exec)

    def _branches_table():
        return _ChainMock([{"branch_id": BRANCH_ID, "name": "Ogijo"}])

    uow = _make_posting_uow(
        rpc_calls,
        {
            "branch_treasury_requests": _btr_table,
            "app_users": _users_table,
            "branches": _branches_table,
        },
    )

    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService._rebuild_branch_projections"):
        # Step A: CO1 submits ₦2,000 transport expense
        req_res = BranchTreasuryRequestService.submit_co_cash_expense(
            uow=uow,
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            officer_id=CO_ID,
            amount=2000.0,
            reason="Transport to client field collection route",
            requested_by_id=CO_ID,
            reference="TRN-001",
        )
        assert req_res["status"] == "PENDING_BM"
        assert rpc_calls[-1][0] == "atomic_execute_branch_treasury_ops"
        btr_insert = next(op["record"] for op in rpc_calls[-1][1]["p_operations"] if op["table"] == "branch_treasury_requests")
        stored_requests[btr_insert["id"]] = btr_insert

        # Step B: BM approves ₦2,000 local field cash expense -> DR 4000 / CR 1000
        app_res = BranchTreasuryRequestService.approve_co_cash_expense(
            uow=uow,
            request_id=btr_insert["id"],
            bm_user_id=BM_ID,
            branch_id=BRANCH_ID,
        )
        assert app_res["success"] is True
        approve_ops = rpc_calls[-1][1]["p_operations"]
        post_exp_op = next(op for op in approve_ops if op["type"] == "post_financial_transaction")
        exp_entries = post_exp_op["record"]["entries_payload"]
        assert any(e["account_code"] == "4000" and e["side"] == "Debit" and float(e["amount"]) == 2000.0 for e in exp_entries)
        assert any(e["account_code"] == "1000" and e["side"] == "Credit" and float(e["amount"]) == 2000.0 for e in exp_entries)
        tt_exp = next(op["record"] for op in approve_ops if op.get("table") == "treasury_transactions")
        assert tt_exp["payment_channel"] == "VAULT"
        assert tt_exp["transaction_type"] == "OFFICE_EXPENSE"

        # Step C: CO1 deposits remaining ₦8,000 to bank -> DR 1050 / CR 1000
        tx_dep_id = BranchTreasuryRequestService.post_direct_vault_bank_deposit(
            uow=uow,
            branch_name="Ogijo",
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            officer_username="co1",
            amount=8000.0,
            reason="Field collection cash banked",
            actor_username="co1",
            actor_role="Credit Officer",
            reference="SLIP-8000",
        )
        assert tx_dep_id
        dep_ops = rpc_calls[-1][1]["p_operations"]
        post_dep_op = next(op for op in dep_ops if op["type"] == "post_financial_transaction")
        dep_entries = post_dep_op["record"]["entries_payload"]
        assert any(e["account_code"] == "1050" and e["side"] == "Debit" and float(e["amount"]) == 8000.0 for e in dep_entries)
        assert any(e["account_code"] == "1000" and e["side"] == "Credit" and float(e["amount"]) == 8000.0 for e in dep_entries)

    # Step D: Verify CO Cashbook & Master Cashbook projections balance to ₦0.00 Vault
    co_entries_1000 = [
        {
            "account_code": "1000",
            "side": "Debit",
            "amount": 10000.0,
            "financial_transactions": {
                "officer_id": CO_ID,
                "event_store": {"event_type": "RepaymentReceived", "payload": {"repayment_cycle": "Daily", "duration": 60}},
            },
        },
        {
            "account_code": "1000",
            "side": "Credit",
            "amount": 2000.0,
            "financial_transactions": {
                "officer_id": CO_ID,
                "event_store": {"event_type": "ExpenseRecorded", "payload": {"payment_channel": "VAULT"}},
            },
        },
        {
            "account_code": "1000",
            "side": "Credit",
            "amount": 8000.0,
            "financial_transactions": {
                "officer_id": CO_ID,
                "event_store": {"event_type": "BankDeposited", "payload": {"payment_channel": "VAULT"}},
            },
        },
    ]

    proj_uow = MagicMock()
    saved_co = {}
    saved_master = {}

    def proj_tables(tname):
        if tname == "app_users":
            return _ChainMock([{"id": CO_ID, "role": "Credit Officer", "username": "co1"}])
        if tname == "financial_ledger_entries":
            def on_exec(op, filters, payload):
                if filters.get("financial_transactions.officer_id") == CO_ID:
                    return co_entries_1000
                return []
            return _ChainMock([], on_exec=on_exec)
        if tname == "co_cashbooks":
            def on_exec(op, filters, payload):
                if op == "upsert":
                    saved_co.update(payload)
                    return [payload]
                if filters.get("date") == POST_DATE_STR and saved_co:
                    return [saved_co]
                return []
            return _ChainMock([], on_exec=on_exec)
        if tname == "master_cashbook":
            def on_exec(op, filters, payload):
                if op == "upsert":
                    saved_master.update(payload)
                    return [payload]
                return []
            return _ChainMock([], on_exec=on_exec)
        return _ChainMock([])

    proj_uow.client.table.side_effect = proj_tables
    co_row = CoCashbookProjectionBuilder.rebuild_co_projection(proj_uow, BRANCH_ID, CO_ID, POST_DATE)
    assert co_row["rep_daily"] == 10000.0
    assert co_row["office_expenses"] == 2000.0
    assert co_row["bank_deposit"] == 8000.0
    assert co_row["closing_balance"] == 0.0

    master_row = MasterCashbookProjectionBuilder.rebuild_master_projection(proj_uow, BRANCH_ID, POST_DATE)
    assert master_row["rep_daily"] == 10000.0
    assert master_row["office_expenses"] == 2000.0
    assert master_row["bank_deposit"] == 8000.0
    assert master_row["closing_balance"] == 0.0


# =============================================================================
# 2. MANUAL BRANCH BANK WITHDRAWALS (AM APPROVAL -> CR 1050, NET VAULT = 0)
# =============================================================================

def test_manual_branch_bank_withdrawal_am_approval_and_rejection():
    rpc_calls = []
    stored_reqs = {}

    def _btr_table():
        def on_exec(op, filters, payload):
            if op == "select" and "id" in filters:
                rec = stored_reqs.get(filters["id"])
                return [rec] if rec else []
            return list(stored_reqs.values())
        return _ChainMock([], on_exec=on_exec)

    def _users_table():
        return _ChainMock([{"id": AM_ID, "username": "am1", "full_name": "Mrs. Shobande"}])

    uow = _make_posting_uow(
        rpc_calls,
        {
            "branch_treasury_requests": _btr_table,
            "app_users": _users_table,
            "branches": lambda: _ChainMock([{"branch_id": BRANCH_ID, "name": "Ogijo"}]),
        },
    )

    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService._rebuild_branch_projections"):
        # Validation: short reason must fail
        with pytest.raises(ValueError, match="reason"):
            BranchTreasuryRequestService.submit_branch_bank_withdrawal(
                uow=uow,
                branch_id=BRANCH_ID,
                posting_date=POST_DATE,
                category="BANK_OFFICE_EXPENSE",
                amount=15000.0,
                reason="abc",
                requested_by_id=BM_ID,
            )

        # Submit valid request
        sub = BranchTreasuryRequestService.submit_branch_bank_withdrawal(
            uow=uow,
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            category="BANK_OFFICE_EXPENSE",
            amount=15000.0,
            reason="Generator diesel purchase from branch bank account",
            requested_by_id=BM_ID,
            beneficiary="Total Station",
            reference="BNK-EXP-01",
        )
        assert sub["status"] == "PENDING_AM"
        req_rec = next(op["record"] for op in rpc_calls[-1][1]["p_operations"] if op["table"] == "branch_treasury_requests")
        stored_reqs[req_rec["id"]] = req_rec

        # AM approves -> DR 4000 / CR 1050, ZERO Account 1000 legs
        app_res = BranchTreasuryRequestService.approve_branch_bank_withdrawal(
            uow=uow,
            request_id=req_rec["id"],
            am_user_id=AM_ID,
            assigned_branch_ids=[BRANCH_ID],
            review_notes="Verified invoice",
        )
        assert app_res["success"] is True
        ops = rpc_calls[-1][1]["p_operations"]
        post_op = next(op for op in ops if op["type"] == "post_financial_transaction")
        entries = post_op["record"]["entries_payload"]
        assert any(e["account_code"] == "4000" and e["side"] == "Debit" and float(e["amount"]) == 15000.0 for e in entries)
        assert any(e["account_code"] == "1050" and e["side"] == "Credit" and float(e["amount"]) == 15000.0 for e in entries)
        assert all(e["account_code"] != "1000" for e in entries)

        # Master Cashbook projection pairs Bank Withdrawal (Left) + Office Expenses (Right) -> Net Vault = 0.0
        mc_uow = MagicMock()
        def mc_tables(tname):
            if tname == "financial_ledger_entries":
                def on_exec(op, filters, payload):
                    if "1050" in (filters.get("account_code__in") or []):
                        return [{
                            "account_code": "1050",
                            "side": "Credit",
                            "amount": 15000.0,
                            "financial_transactions": {
                                "officer_id": BM_ID,
                                "event_store": {"event_type": "BankExpenseRecorded", "payload": {"category": "BANK_OFFICE_EXPENSE"}},
                            },
                        }]
                    return []
                return _ChainMock([], on_exec=on_exec)
            return _ChainMock([])

        mc_uow.client.table.side_effect = mc_tables
        mc_row = MasterCashbookProjectionBuilder.rebuild_master_projection(mc_uow, BRANCH_ID, POST_DATE)
        assert mc_row["bank_withdrawal"] == 15000.0
        assert mc_row["office_expenses"] == 15000.0
        assert mc_row["closing_balance"] == 0.0

        # Submit second request and AM rejects -> zero ledger ops
        BranchTreasuryRequestService.submit_branch_bank_withdrawal(
            uow=uow,
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            category="STAFF_SALARY",
            amount=50000.0,
            reason="Duplicate payroll withdrawal request",
            requested_by_id=BM_ID,
        )
        req2 = next(op["record"] for op in rpc_calls[-1][1]["p_operations"] if op["table"] == "branch_treasury_requests")
        stored_reqs[req2["id"]] = req2

        rej = BranchTreasuryRequestService.reject_branch_bank_withdrawal(
            uow=uow,
            request_id=req2["id"],
            am_user_id=AM_ID,
            assigned_branch_ids=[BRANCH_ID],
            review_notes="Duplicate request",
        )
        assert rej["success"] is True
        rej_ops = rpc_calls[-1][1]["p_operations"]
        assert all(op["type"] != "post_financial_transaction" for op in rej_ops)
        assert all(op.get("table") != "treasury_transactions" for op in rej_ops)


# =============================================================================
# 3. EOD CLOSE GUARD (PENDING CO EXPENSE BLOCKER + NEGATIVE VAULT PRESERVATION)
# =============================================================================

def test_eod_close_blocks_pending_co_expense_and_preserves_negative_vault_balance():
    # Case A: Pending CO cash expense must block EOD close
    uow_blocked = MagicMock()
    uow_blocked.client.table.side_effect = lambda t: (
        _ChainMock([{"id": "req-pending-1"}]) if t == "branch_treasury_requests" else _ChainMock([])
    )
    with pytest.raises(ValueError, match="pending"):
        BusinessDateService.close_business_date(
            uow=uow_blocked,
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            closed_by=BM_ID,
        )

    # Case B: No pending expenses -> rebuilds closing date first & preserves negative Vault (-5000.0)
    eod_upserts = []
    rebuilt_dates = []
    uow_ok = MagicMock()

    def ok_tables(tname):
        if tname == "branch_treasury_requests":
            return _ChainMock([])
        if tname == "app_users":
            return _ChainMock([{"id": BM_ID}])
        if tname == "master_cashbook":
            return _ChainMock([{"closing_balance": -5000.0, "date": POST_DATE_STR, "status": "Open"}])
        if tname == "financial_ledger_entries":
            return _ChainMock([
                {"amount": 10000.0, "side": "Debit"},
                {"amount": 15000.0, "side": "Credit"},
            ])
        if tname == "area_eod_confirmations":
            def on_exec(op, filters, payload):
                if op == "upsert":
                    eod_upserts.append(payload)
                return []
            return _ChainMock([], on_exec=on_exec)
        if tname == "branches":
            return _ChainMock([{"branch_id": BRANCH_ID, "cashbook_defaults": {"business_date": POST_DATE_STR}}])
        return _ChainMock([])

    uow_ok.client.table.side_effect = ok_tables
    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=POST_DATE), \
         patch(
             "services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection",
             side_effect=lambda u, b, d: rebuilt_dates.append(d) or {"closing_balance": -5000.0},
         ):
        ok = BusinessDateService.close_business_date(
            uow=uow_ok,
            branch_id=BRANCH_ID,
            posting_date=POST_DATE,
            closed_by=BM_ID,
        )
    assert ok is True
    assert POST_DATE in rebuilt_dates
    assert eod_upserts[0]["acct_1000_balance"] == -5000.0


# =============================================================================
# 4. TREASURY REVERSAL SYMMETRY, NO DOUBLE-DEDUCTION & IDEMPOTENCY
# =============================================================================

def test_treasury_reversal_symmetry_no_double_deduction_and_idempotency():
    orig_bank_id = str(uuid.uuid4())
    orig_vault_id = str(uuid.uuid4())
    rev_id = str(uuid.uuid4())
    rpc_calls = []

    # 4a. Reject reversing a reversal record
    uow_is_rev = _make_posting_uow(
        rpc_calls,
        {
            "treasury_transactions": lambda: _ChainMock([
                {"id": rev_id, "transaction_type": "OFFICE_EXPENSE", "is_reversal": True, "amount": 500.0}
            ])
        },
    )
    with pytest.raises(ValueError, match="already a reversal"):
        TreasuryService.reverse_treasury_transaction(uow_is_rev, rev_id, "test", "bm1")

    # 4b. Reject duplicate reversal when reversal_of already exists
    def _dup_table():
        def on_exec(op, filters, payload):
            if filters.get("id") == orig_vault_id:
                return [{"id": orig_vault_id, "transaction_type": "OFFICE_EXPENSE", "is_reversal": False, "amount": 2000.0}]
            if filters.get("reversal_of") == orig_vault_id:
                return [{"id": rev_id}]
            return []
        return _ChainMock([], on_exec=on_exec)

    uow_dup = _make_posting_uow(rpc_calls, {"treasury_transactions": _dup_table})
    with pytest.raises(ValueError, match="already been reversed"):
        TreasuryService.reverse_treasury_transaction(uow_dup, orig_vault_id, "dup", "bm1")

    # 4c. Reverse BANK OFFICE_EXPENSE -> BankExpenseReversed (DR 1050 / CR 4000) with payment_channel=BANK & is_reversal=True
    def _bank_orig_table():
        def on_exec(op, filters, payload):
            if filters.get("id") == orig_bank_id:
                return [{
                    "id": orig_bank_id,
                    "posting_date": POST_DATE_STR,
                    "branch_id": BRANCH_ID,
                    "officer_id": BM_ID,
                    "transaction_type": "OFFICE_EXPENSE",
                    "payment_channel": "BANK",
                    "category": "BANK_OFFICE_EXPENSE",
                    "amount": 12000.0,
                    "is_reversal": False,
                }]
            return []
        return _ChainMock([], on_exec=on_exec)

    uow_bank = _make_posting_uow(
        rpc_calls,
        {
            "treasury_transactions": _bank_orig_table,
            "branches": lambda: _ChainMock([{"branch_id": BRANCH_ID}]),
            "app_users": lambda: _ChainMock([{"id": BM_ID}]),
        },
    )
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")):
        TreasuryService.reverse_treasury_transaction(uow_bank, orig_bank_id, "Wrong vendor", "am1")

    ops = rpc_calls[-1][1]["p_operations"]
    tt_rev = next(op["record"] for op in ops if op.get("table") == "treasury_transactions")
    assert tt_rev["is_reversal"] is True
    assert tt_rev["reversal_of"] == orig_bank_id
    assert tt_rev["payment_channel"] == "BANK"
    post_op = next(op for op in ops if op["type"] == "post_financial_transaction")
    entries = post_op["record"]["entries_payload"]
    assert any(e["account_code"] == "1050" and e["side"] == "Debit" and float(e["amount"]) == 12000.0 for e in entries)
    assert any(e["account_code"] == "4000" and e["side"] == "Credit" and float(e["amount"]) == 12000.0 for e in entries)

    # 4d. FinancialReconciliationService skips BANK rows and cancels VAULT reversal without double-deduction
    recon_uow = MagicMock()
    def recon_tables(tname):
        if tname == "financial_ledger_entries":
            # Net Account 1000 = +10000 (collection) - 2000 (vault exp) + 2000 (vault exp reversal) = 10000
            return _ChainMock([
                {"side": "Debit", "amount": 10000.0},
                {"side": "Credit", "amount": 2000.0},
                {"side": "Debit", "amount": 2000.0},
            ])
        if tname == "repayments":
            return _ChainMock([{"amount_paid": 10000.0}])
        if tname == "treasury_transactions":
            return _ChainMock([
                {"transaction_type": "OFFICE_EXPENSE", "payment_channel": "VAULT", "is_reversal": False, "amount": 2000.0},
                {"transaction_type": "OFFICE_EXPENSE", "payment_channel": "VAULT", "is_reversal": True, "amount": 2000.0},
                {"transaction_type": "OFFICE_EXPENSE", "payment_channel": "BANK", "is_reversal": False, "amount": 12000.0},
            ])
        if tname == "co_cashbooks":
            return _ChainMock([{"officer_id": CO_ID, "opening_balance": 0.0, "total_inflows": 10000.0, "total_outflows": 0.0}])
        if tname == "master_cashbook":
            return _ChainMock([{"opening_balance": 0.0, "total_inflows": 10000.0, "total_outflows": 0.0}])
        if tname == "financial_transactions":
            return _ChainMock([
                {"transaction_id": "t1", "reference": "r1", "financial_ledger_entries": [{"account_code": "1000", "side": "Debit", "amount": 10000.0}, {"account_code": "1100", "side": "Credit", "amount": 10000.0}]}
            ])
        return _ChainMock([])

    recon_uow.client.table.side_effect = recon_tables
    recon = FinancialReconciliationService.verify_6way_financial_integrity(recon_uow, BRANCH_ID, POST_DATE)
    assert recon["is_balanced"] is True
    assert recon["audit_views_total"] == 10000.0
    assert recon["dashboard_total"] == 10000.0


# =============================================================================
# 5. MASTER CASHBOOK PROJECTION FIXES (CO ROLE, ASSET LOAN, VAULT ADJUSTMENT)
# =============================================================================

def test_master_cashbook_projection_fixes_co_role_asset_loan_and_vault_adj():
    assert MasterCashbookProjectionBuilder._is_credit_officer_user({"id": "1", "role": "Accountant", "username": "acct_ogijo"}) is False
    assert MasterCashbookProjectionBuilder._is_credit_officer_user({"id": "2", "role": "Coordinator", "username": "coord_1"}) is False
    assert MasterCashbookProjectionBuilder._is_credit_officer_user({"id": "3", "role": "Credit Officer", "username": "ogi_co1"}) is True
    assert MasterCashbookProjectionBuilder._is_credit_officer_user({"id": "4", "role": "", "username": "co1"}) is True

    upserted_payloads = []
    uow = MagicMock()

    def tables(tname):
        if tname == "app_users":
            return _ChainMock([{"id": CO_ID, "role": "Credit Officer", "username": "co1"}])
        if tname == "co_cashbooks":
            return _ChainMock([{
                "officer_id": CO_ID,
                "opening_balance": 0.0,
                "asset_credit_sales": 100000.0,  # Rolled from CO Asset Loan principal
                "daily_20_pct": 20000.0,
                "disb_12w": 120000.0,
                "_asset_loan_principal": 100000.0,
            }])
        if tname == "financial_ledger_entries":
            def on_exec(op, filters, payload):
                if filters.get("account_code") == "1000":
                    return [{
                        "account_code": "1000",
                        "side": "Debit",
                        "amount": 5000.0,
                        "financial_transactions": {
                            "officer_id": BM_ID,
                            "event_store": {"event_type": "VaultAdjusted_In", "payload": {}},
                        },
                    }]
                return []
            return _ChainMock([], on_exec=on_exec)
        if tname == "master_cashbook":
            def on_exec(op, filters, payload):
                if op == "upsert":
                    upserted_payloads.append(payload)
                    return [payload]
                return []
            return _ChainMock([], on_exec=on_exec)
        return _ChainMock([])

    uow.client.table.side_effect = tables
    with patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=None):
        res = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, BRANCH_ID, POST_DATE)

    # Asset Loan principal moved cleanly out of asset_credit_sales into loan_received_asset (no double-count)
    assert res["asset_credit_sales"] == 0.0
    assert res["loan_received_asset"] == 100000.0
    # VaultAdjusted_In persisted in db_payload["adjustment_in"] and included in closing balance
    assert res["adjustment_in"] == 5000.0
    assert upserted_payloads[-1]["adjustment_in"] == 5000.0
    assert res["closing_balance"] == 5000.0


# =============================================================================
# 6. AM EOD CONFIRM/REJECT & FASTAPI RBAC/ROUTE GUARDS
# =============================================================================

def test_am_eod_confirmation_reject_reopen_and_route_guards():
    # 6a. confirm_branch_eod requires Closed/Verified cashbook (rejects Open)
    uow_open = MagicMock()
    uow_open.client.table.side_effect = lambda t: (
        _ChainMock([{"status": "Open", "closing_balance": 0.0}]) if t == "master_cashbook" else _ChainMock([])
    )
    with patch.object(AreaManagerService, "get_assigned_branches", return_value=[{"branch_id": BRANCH_ID, "name": "Ogijo"}]), \
         patch("services.business_date_service.BusinessDateService.get_business_date", return_value=POST_DATE):
        with pytest.raises(ValueError, match="close the Master Cashbook"):
            AreaManagerService.confirm_branch_eod(uow_open, AM_ID, BRANCH_ID, closure_date=POST_DATE)

    # 6b. confirm_branch_eod succeeds on Closed cashbook and updates status to Verified
    mc_updates = []
    uow_closed = MagicMock()
    def closed_tables(tname):
        if tname == "master_cashbook":
            def on_exec(op, filters, payload):
                if op == "update":
                    mc_updates.append(payload)
                    return [payload]
                return [{"status": "Closed", "closing_balance": 0.0}]
            return _ChainMock([], on_exec=on_exec)
        if tname == "financial_ledger_entries":
            return _ChainMock([])
        return _ChainMock([])

    uow_closed.client.table.side_effect = closed_tables
    with patch.object(AreaManagerService, "get_assigned_branches", return_value=[{"branch_id": BRANCH_ID, "name": "Ogijo"}]), \
         patch("services.business_date_service.BusinessDateService.get_business_date", return_value=POST_DATE):
        res_cf = AreaManagerService.confirm_branch_eod(uow_closed, AM_ID, BRANCH_ID, closure_date=POST_DATE)
    assert res_cf["success"] is True
    assert any(u.get("status") == "Verified" for u in mc_updates)

    # 6c. reject_branch_eod reopens master_cashbook & co_cashbooks
    reopened_mc = []
    reopened_co = []
    uow_rej = MagicMock()
    def rej_tables(tname):
        if tname == "master_cashbook":
            return _ChainMock([], on_exec=lambda op, f, p: reopened_mc.append(p) if op == "update" else [])
        if tname == "co_cashbooks":
            return _ChainMock([], on_exec=lambda op, f, p: reopened_co.append(p) if op == "update" else [])
        return _ChainMock([])

    uow_rej.client.table.side_effect = rej_tables
    with patch.object(AreaManagerService, "get_assigned_branches", return_value=[{"branch_id": BRANCH_ID, "name": "Ogijo"}]), \
         patch("services.business_date_service.BusinessDateService.get_business_date", return_value=POST_DATE):
        res_rj = AreaManagerService.reject_branch_eod(uow_rej, AM_ID, BRANCH_ID, POST_DATE, "Missing deposit slip")
    assert res_rj["success"] is True
    assert any(u.get("status") == "Open" for u in reopened_mc)
    assert any(u.get("status") == "COMPLETED" for u in reopened_co)

    # 6d. FastAPI Route Guards
    client = TestClient(app)
    director_user = CurrentUser(id="dir-1", username="director", role="Director", branch="Head Office", branch_id=BRANCH_ID)
    bm_user = CurrentUser(id=BM_ID, username="bm1", role="Branch Manager", branch="Ogijo", branch_id=BRANCH_ID)
    co_user = CurrentUser(id=CO_ID, username="co1", role="Credit Officer", branch="Ogijo", branch_id=BRANCH_ID)

    mock_uow = MagicMock()
    mock_uow.cashbook._resolve_branch_id.return_value = BRANCH_ID
    mock_uow.loans._resolve_officer_id.return_value = CO_ID
    mock_uow.client.table.side_effect = lambda t: _ChainMock([])

    try:
        # Director excluded from AM write route
        app.dependency_overrides[get_current_user] = lambda: director_user
        app.dependency_overrides[get_uow] = lambda: mock_uow
        r_dir = client.post("/api/v1/am/approve-branch-withdrawal", json={"request_id": "req-1"})
        assert r_dir.status_code == 403

        # BM retired bulk overwrite endpoint returns HTTP 400
        app.dependency_overrides[get_current_user] = lambda: bm_user
        r_bm = client.post("/api/v1/bm/cashbook/daily/manual-entries", json={"date": POST_DATE_STR})
        assert r_bm.status_code == 400

        # CO eod-adjustments rejects negative delta (HTTP 400) & CO cash expense without BM authority (HTTP 403)
        app.dependency_overrides[get_current_user] = lambda: co_user
        with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
             patch(
                 "services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection",
                 return_value={"opening_balance": 0.0, "office_expenses": 0.0, "bank_deposit": 5000.0},
             ):
            r_neg = client.post(
                "/api/v1/co/cashbook/eod-adjustments",
                json={"date": POST_DATE_STR, "bank_deposit": 1000.0, "idempotency_key": "test-neg-1"},
            )
            assert r_neg.status_code == 400

            r_exp = client.post(
                "/api/v1/co/cashbook/eod-adjustments",
                json={"date": POST_DATE_STR, "office_expenses": 2000.0, "idempotency_key": "test-exp-1"},
            )
            assert r_exp.status_code == 403
    finally:
        app.dependency_overrides.clear()
