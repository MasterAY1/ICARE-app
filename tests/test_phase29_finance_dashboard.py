"""
tests/test_phase29_finance_dashboard.py

Pure-backend verification suite for BIA-PHASE29-FINANCE-WORKSPACE:
1. RBAC on GET /api/v1/finance/dashboard:
   - 200 for Account Manager, Finance Manager, Accountant, Admin, Super Admin
   - 403 for Director, Auditor, Area Manager, Branch Manager, CO, HR, Procurement Officer
2. 3-Way Liquidity (GL 1000, 1051 + legacy 1050, 1052), Cashbook closing variance, and
   Bank Statement variance (entered vs unentered).
3. Inter-Entity Treasury Flows (3100-3140) with reversal netting, cutover exclusion,
   Contingency Remittances (2040), Salaries, and Cash vs Bank operating expense separation.
4. Exclusive Salary-Linked Disbursement Bonus Qualification (branches & officers, PAR%).
5. Monthly Close tracker statuses (Draft..Locked) & unclosed prior EOD dates (skipping weekends/closures).
6. Read-only Audit Ledger access for Account Manager & Finance Manager (200 on financial tabs,
   403 on repair wizard) and Reports monthly workflow access (200).
"""
from __future__ import annotations

import copy
from datetime import date
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser

client = TestClient(app)


class _Query:
    def __init__(self, db: "_DB", table: str):
        self.db = db
        self.table = table
        self._filters: List[tuple] = []
        self._limit: Optional[int] = None
        self._range: Optional[tuple[int, int]] = None

    def select(self, expr: str = "*", count: Optional[str] = None, **kwargs):
        return self

    def eq(self, col: str, val: Any):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col: str, val: Any):
        self._filters.append(("neq", col, val))
        return self

    def in_(self, col: str, vals: Any):
        self._filters.append(("in", col, [str(v) for v in (vals or [])]))
        return self

    def gte(self, col: str, val: Any):
        self._filters.append(("gte", col, val))
        return self

    def lte(self, col: str, val: Any):
        self._filters.append(("lte", col, val))
        return self

    def gt(self, col: str, val: Any):
        self._filters.append(("gt", col, val))
        return self

    def lt(self, col: str, val: Any):
        self._filters.append(("lt", col, val))
        return self

    def is_(self, col: str, val: Any):
        self._filters.append(("is", col, val))
        return self

    def or_(self, expr: str):
        return self

    def order(self, col: str, desc: bool = False):
        return self

    def limit(self, n: int):
        self._limit = int(n)
        return self

    def range(self, start: int, end: int):
        self._range = (int(start), int(end))
        return self

    @staticmethod
    def _get_path(row: dict, path: str) -> Any:
        cur: Any = row
        for part in path.split("."):
            if isinstance(cur, list):
                cur = cur[0] if cur else None
            if not isinstance(cur, dict):
                return None
            cur = cur.get(part)
        return cur

    def _matches(self, row: dict) -> bool:
        for op, col, val in self._filters:
            act = self._get_path(row, col)
            if op == "eq" and str(act) != str(val):
                return False
            if op == "neq" and str(act) == str(val):
                return False
            if op == "in" and (act is None or str(act) not in val):
                return False
            if op == "gte" and (act is None or str(act) < str(val)):
                return False
            if op == "lte" and (act is None or str(act) > str(val)):
                return False
            if op == "gt" and (act is None or str(act) <= str(val)):
                return False
            if op == "lt" and (act is None or str(act) >= str(val)):
                return False
            if op == "is":
                if val in (None, "null") and act is not None:
                    return False
        return True

    def execute(self):
        rows = [copy.deepcopy(r) for r in self.db.tables.get(self.table, []) if self._matches(r)]
        if self._range is not None:
            s, e = self._range
            rows = rows[s : e + 1]
        if self._limit is not None:
            rows = rows[: self._limit]
        return SimpleNamespace(data=rows, count=len(rows))


class _DB:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.tables = tables

    def table(self, name: str):
        return _Query(self, name)


class _UoW:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.client = _DB(tables)
        self.users = SimpleNamespace(
            find_by_id=lambda uid: SimpleNamespace(id=uid, role="Account Manager", branch_id=None)
        )


def _le(tx_id: str, branch_id: str, account_code: str, side: str, amount: float, posting_date: str, event_type: str) -> dict:
    return {
        "transaction_id": tx_id,
        "branch_id": branch_id,
        "account_code": account_code,
        "side": side,
        "amount": amount,
        "financial_transactions": {
            "posting_date": posting_date,
            "event_store": {"event_type": event_type},
        },
    }


def _seed_tables() -> Dict[str, List[dict]]:
    return {
        "branches": [
            {"branch_id": "b-1", "name": "Ogijo", "code": "OGI", "zone_id": "z-1", "is_active": True, "is_operational": True},
            {"branch_id": "b-2", "name": "Ikeja", "code": "IKJ", "zone_id": "z-1", "is_active": True, "is_operational": True},
            {"branch_id": "b-ho", "name": "Head Office", "code": "HO", "zone_id": None, "is_active": True, "is_operational": False},
        ],
        "zones": [{"zone_id": "z-1", "region_id": "r-1", "name": "Lagos East"}],
        "regions": [{"region_id": "r-1", "name": "Lagos"}],
        "area_manager_assignments": [],
        "user_roles": [
            {
                "user_id": "co-1",
                "roles": {"name": "Credit Officer"},
                "app_users": {"id": "co-1", "username": "OGI_CO1", "full_name": "Ada Obi", "is_active": True, "branch_id": "b-1"},
            },
        ],
        "app_users": [
            {"id": "co-1", "username": "OGI_CO1", "full_name": "Ada Obi", "is_active": True, "branch_id": "b-1"},
        ],
        "financial_ledger_entries": [
            # Branch 1 Liquidity: Vault 1000 = 100k, Bank 1 (1051 + legacy 1050) = 250k + 50k = 300k, Bank 2 (1052) = 150k
            _le("tx-1", "b-1", "1000", "Debit", 100000.0, "2026-12-08", "CashCollected"),
            _le("tx-2", "b-1", "1051", "Debit", 250000.0, "2026-12-08", "BankDeposited"),
            _le("tx-3", "b-1", "1050", "Debit", 50000.0, "2026-12-01", "OpeningBankCashBF"),
            _le("tx-4", "b-1", "1052", "Debit", 150000.0, "2026-12-08", "BankDeposited"),
            # Cutover entry on 3100 MUST be excluded from period treasury flows
            _le("tx-cut", "b-1", "3100", "Credit", 999999.0, "2026-12-08", "OpeningVaultCashBF"),
            # Inter-entity HO Main IN = 500k, Reversed IN = 100k -> Net IN = 400k
            _le("tx-f1", "b-1", "3100", "Credit", 500000.0, "2026-12-08", "CashTransferred_HO_In"),
            _le("tx-f2", "b-1", "3100", "Debit", 100000.0, "2026-12-08", "CashTransferred_HO_In_Reversed"),
            # HO Main OUT (remittance) = 180k
            _le("tx-f3", "b-1", "3100", "Debit", 180000.0, "2026-12-08", "CashTransferred_HO_Out"),
            # HO Asset IN = 200k, Branch Office OUT = 40k, Other Area IN = 30k, Internal OUT = 20k
            _le("tx-f4", "b-1", "3110", "Credit", 200000.0, "2026-12-08", "AssetFundReceived"),
            _le("tx-f5", "b-1", "3120", "Debit", 40000.0, "2026-12-08", "BranchFundTransferred"),
            _le("tx-f6", "b-1", "3130", "Credit", 30000.0, "2026-12-08", "AreaFundReceived"),
            _le("tx-f7", "b-1", "3140", "Debit", 20000.0, "2026-12-08", "InternalFundTransferred"),
            # Contingency collected (50k) & remitted (35k)
            _le("tx-c1", "b-1", "2040", "Credit", 50000.0, "2026-12-08", "LoanDisbursed"),
            _le("tx-c2", "b-1", "2040", "Debit", 35000.0, "2026-12-08", "ContingencyRemitted"),
            # Salaries (4103 = 120k)
            _le("tx-s1", "b-1", "4103", "Debit", 120000.0, "2026-12-08", "SalaryPaid"),
            _le("tx-s1", "b-1", "1051", "Credit", 0.0, "2026-12-08", "SalaryPaid"),
            # Cash OpEx (4203 via Vault 1000 = 15k)
            _le("tx-e1", "b-1", "4203", "Debit", 15000.0, "2026-12-08", "ExpenseRecorded"),
            _le("tx-e1", "b-1", "1000", "Credit", 0.0, "2026-12-08", "ExpenseRecorded"),
            # Bank OpEx (4201 via Bank 1051 = 25k) + Bank Charges (4010 = 2k)
            _le("tx-e2", "b-1", "4201", "Debit", 25000.0, "2026-12-08", "BankExpenseRecorded"),
            _le("tx-e2", "b-1", "1051", "Credit", 0.0, "2026-12-08", "BankExpenseRecorded"),
            _le("tx-e3", "b-1", "4010", "Debit", 2000.0, "2026-12-08", "BankChargesRecorded"),
            # Branch 2 Liquidity: Vault 1000 = 50k, Bank 1 = 0, Bank 2 = 0
            _le("tx-b2", "b-2", "1000", "Debit", 50000.0, "2026-12-08", "CashCollected"),
        ],
        "master_cashbook": [
            # Branch 1 matches Vault 100k on 2026-12-08 (Closed)
            {"branch_id": "b-1", "date": "2026-12-08", "status": "Closed", "opening_balance": 0.0, "total_inflows": 100000.0, "total_outflows": 0.0, "closing_balance": 100000.0},
            # Branch 2 has cashbook closing 45k vs Vault 50k -> variance -5k, AND unclosed prior Monday 2026-12-07
            {"branch_id": "b-2", "date": "2026-12-07", "status": "Open", "opening_balance": 10000.0, "total_inflows": 35000.0, "total_outflows": 0.0, "closing_balance": 45000.0},
            # Saturday 2026-12-05 (weekend — MUST be skipped from unclosed prior EODs)
            {"branch_id": "b-2", "date": "2026-12-05", "status": "Open", "opening_balance": 10000.0, "total_inflows": 1000.0, "total_outflows": 0.0, "closing_balance": 11000.0},
        ],
        "monthly_statement_reconciliations": [
            # Branch 1 has bank statement closing 450,000 matching Bank 1 (300k) + Bank 2 (150k) -> RECONCILED
            {
                "branch_id": "b-1",
                "year": 2026,
                "month": 12,
                "data": {
                    "statement_reference": "STMT-DEC-01",
                    "banks": [
                        {"bank_name": "Primary Bank", "closing_balance": 300000.0},
                        {"bank_name": "Secondary Bank", "closing_balance": 150000.0},
                    ],
                },
            },
        ],
        "area_eod_confirmations": [
            {"branch_id": "b-1", "closure_date": "2026-12-08", "status": "BRANCH_CONFIRMED"},
        ],
        "branch_closures": [],
        "monthly_report_submissions": [
            {
                "id": "sub-1",
                "branch_id": "b-1",
                "area_name": "Lagos East",
                "year": 2026,
                "month": 12,
                "status": "AM_VERIFIED",
                "bm_name": "Bola BM",
                "am_name": "Kola AM",
                "is_gl_balanced": True,
                "gl_variance": 0.0,
            },
        ],
        "loans": [
            {
                "loan_id": "l-1",
                "client_id": "c-1",
                "branch_id": "b-1",
                "officer_id": "co-1",
                "loan_amount": 6000000.0,
                "active_credit": 6000000.0,
                "total_due": 6600000.0,
                "loan_repay": 550000.0,
                "status": "Active",
                "disbursement_date": "2026-12-08",
                "start_date": "2026-12-08",
                "is_deleted": False,
                "loan_products": {"name": "Weekly 12W", "repayment_cycle": "Weekly", "installments": 12},
            },
        ],
        "clients": [],
        "repayments": [],
        "savings": [],
        "loan_schedule": [],
        "loan_overdue_recovery_records": [],
        "loan_payoff_excess_records": [],
        "stock_dispatches": [],
        "stock_dispatch_lines": [],
        "correction_requests": [],
        "system_settings": [],
        "audit_logs": [],
        "loan_products": [],
        "fee_ledger": [],
        "treasury_transactions": [],
        "savings_transactions": [],
        "withdrawal_requests": [],
        "collection_performance": [],
    }


@pytest.mark.parametrize("role_name,expected_status", [
    ("Account Manager", 200),
    ("Finance Manager", 200),
    ("Accountant", 200),
    ("Admin", 200),
    ("Super Admin", 200),
    ("Director", 403),
    ("Auditor", 403),
    ("Area Manager", 403),
    ("Branch Manager", 403),
    ("Credit Officer", 403),
    ("HR", 403),
    ("Procurement Officer", 403),
])
def test_01_finance_dashboard_rbac(role_name: str, expected_status: int):
    uow = _UoW(_seed_tables())
    actor = CurrentUser(id="u-1", username="tester", role=role_name, branch="Head Office", permissions=set())
    app.dependency_overrides[get_current_user] = lambda: actor
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 8)), \
             patch("services.overdue_metrics_service.ScheduleService._get_wat_today", return_value=date(2026, 12, 8)):
            res = client.get("/api/v1/finance/dashboard?period=today&business_date=2026-12-08")
        assert res.status_code == expected_status, f"Role {role_name}: {res.status_code} {res.text}"
    finally:
        app.dependency_overrides.clear()


def test_02_liquidity_flows_bonus_and_monthly_close():
    uow = _UoW(_seed_tables())
    actor = CurrentUser(id="u-fin", username="fin_ho", role="Finance Manager", branch="Head Office", permissions=set())
    app.dependency_overrides[get_current_user] = lambda: actor
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 8)), \
             patch("services.overdue_metrics_service.ScheduleService._get_wat_today", return_value=date(2026, 12, 8)):
            res = client.get("/api/v1/finance/dashboard?period=month&year=2026&month=12&business_date=2026-12-08")
        assert res.status_code == 200, res.text
        data = res.json()

        # 1. Liquidity & 3-Way Bank Position
        liq = data["liquidity_summary"]
        assert liq["total_vault_cash"] == pytest.approx(150000.0)
        assert liq["total_bank_1"] == pytest.approx(300000.0)
        assert liq["total_legacy_bank"] == pytest.approx(50000.0)
        assert liq["total_bank_2"] == pytest.approx(150000.0)
        assert liq["total_bank_balances"] == pytest.approx(450000.0)
        assert liq["total_cash_and_bank"] == pytest.approx(600000.0)
        assert liq["branches_with_variance"] == 1
        assert liq["branches_statement_reconciled"] == 1

        by_b = {b["branch_id"]: b for b in data["branch_liquidity"]}
        assert by_b["b-1"]["variance_status"] == "RECONCILED"
        assert by_b["b-1"]["bank_statement_variance"] == pytest.approx(0.0)
        assert by_b["b-1"]["eod_status"] == "CLOSED"
        assert by_b["b-2"]["variance_status"] == "VARIANCE"
        assert by_b["b-2"]["cashbook_variance"] == pytest.approx(-5000.0)
        assert by_b["b-2"]["bank_statement_entered"] is False

        # 2. Treasury Flows (with reversal netting & cutover exclusion)
        flows = data["treasury_flows"]
        ch = {c["key"]: c for c in flows["channels"]}
        assert ch["ho_main"]["received_in"] == pytest.approx(400000.0)  # 500k - 100k reversed (cutover excluded!)
        assert ch["ho_main"]["transferred_out"] == pytest.approx(180000.0)
        assert ch["ho_asset"]["received_in"] == pytest.approx(200000.0)
        assert ch["branch_office"]["transferred_out"] == pytest.approx(40000.0)
        assert ch["other_area"]["received_in"] == pytest.approx(30000.0)
        assert ch["internal"]["transferred_out"] == pytest.approx(20000.0)
        assert flows["contingency_remittances"] == pytest.approx(35000.0)
        assert flows["contingency_collected"] == pytest.approx(50000.0)
        assert flows["total_funds_sent_to_branches"] == pytest.approx(600000.0)  # 400k + 200k
        assert flows["total_remittances_received"] == pytest.approx(215000.0)  # 180k + 35k
        assert flows["net_ho_fund_flow"] == pytest.approx(-385000.0)
        assert flows["salaries_paid"] == pytest.approx(120000.0)
        assert flows["cash_operating_expenses"] == pytest.approx(15000.0)
        assert flows["bank_operating_expenses"] == pytest.approx(27000.0)  # 25k + 2k bank charges
        assert flows["bank_charges"] == pytest.approx(2000.0)
        assert flows["total_salaries_and_expenses"] == pytest.approx(162000.0)

        # Ensure no raw GL codes leak into channel labels
        for c in flows["channels"]:
            for raw_code in ("3100", "3110", "3120", "3130", "3140"):
                assert raw_code not in c["label"]

        # 3. Bonus Qualification (CO target = 5M, CO disbursed 6M -> Qualified!)
        bonus = data["bonus_qualification"]
        assert bonus["targets"]["branch_monthly_target"] == pytest.approx(20000000.0)
        assert bonus["targets"]["co_monthly_target"] == pytest.approx(5000000.0)
        assert bonus["officers_qualified_count"] == 1
        assert bonus["branches_qualified_count"] == 0
        co1 = bonus["officers"][0]
        assert co1["bonus_qualified"] is True
        assert co1["qualification_status"] == "Qualified"
        assert co1["attainment_pct"] == pytest.approx(120.0)

        # 4. Monthly Close & Unclosed Prior EOD Dates
        mc = data["monthly_close"]
        assert mc["counts"]["endorsed_by_am"] == 1
        assert mc["counts"]["draft"] == 1
        mc_by_b = {b["branch_id"]: b for b in mc["branches"]}
        assert mc_by_b["b-1"]["status_label"] == "Endorsed by AM"
        assert mc_by_b["b-1"]["bm_submitted"] is True
        assert mc_by_b["b-1"]["am_endorsed"] is True
        assert mc_by_b["b-2"]["status_label"] == "Draft"
        assert mc_by_b["b-2"]["unclosed_eod_dates"] == ["2026-12-07"]  # Saturday 2026-12-05 skipped!
    finally:
        app.dependency_overrides.clear()


@pytest.mark.parametrize("role_name", ["Account Manager", "Finance Manager"])
def test_03_finance_manager_audit_readonly_and_reports_workflow_access(role_name: str):
    uow = _UoW(_seed_tables())
    actor = CurrentUser(id="u-fin", username="fin_ho", role=role_name, branch="Head Office", permissions=set())
    app.dependency_overrides[get_current_user] = lambda: actor
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        assert client.get("/api/v1/audit/meta").status_code == 200
        assert client.get("/api/v1/audit/integrity-6way?branch_id=b-1").status_code == 200
        assert client.get("/api/v1/audit/fees").status_code == 200
        assert client.get("/api/v1/audit/treasury").status_code == 200
        assert client.get("/api/v1/audit/savings").status_code == 200
        assert client.get("/api/v1/audit/withdrawals").status_code == 200
        assert client.get("/api/v1/audit/collections").status_code == 200
        # Mutating reconciliation wizard repair MUST remain 403
        res_rep = client.post(
            "/api/v1/audit/reconciliation-wizard/repair",
            json={"branch_id": "b-1", "reconciliation_date": "2026-12-08"},
        )
        assert res_rep.status_code == 403
        # Reports monthly workflow endpoints
        assert client.get("/api/v1/reports/monthly-workflow/admin-signed?year=2026&month=12").status_code == 200
        assert client.get("/api/v1/reports/monthly-workflow/pending-am?year=2026&month=12").status_code == 200
    finally:
        app.dependency_overrides.clear()
