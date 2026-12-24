"""
tests/test_phase28_admin_dashboard_redesign.py

Pure-backend verification suite for BIA-PHASE28-ADMIN-DASHBOARD-REDESIGN:
1. Multi-bank GL aggregation (1050 + 1051 + 1052) in InstitutionPerformanceService.
2. Area Performance Rankings aggregation (Area Manager attribution, branch counts, 6-pillar scores).
3. Approved 6-pillar executive scorecard (25 / 25 / 20 / 15 / 10 / 5):
   - Clean 0 overdue at period-end = 25/25 (Zero Overdue wins ties over 100% Recovered).
   - Any remaining overdue or active defaulter capped at <= 18/25 (PAR 0..9 + Recovery 0..9).
   - Client Compliance strictly lowest (5 pts).
   - Peer-based disbursements (zero tie to salary bonus thresholds).
4. Strict role gating of salary-linked disbursement bonus targets:
   - Hidden/stripped server-side for Admin, Super Admin, Director, Auditor.
   - Visible strictly to Account Manager / Finance Manager (HO-FIN).
5. Head Office Activity Pulse (funds sent, remittances received, HO stock dispatches, EOD status, pending reversals)
   and multi-horizon disbursements (Today / Month / YTD).
6. Read-only GET purity: zero ScheduleService.maybe_sync_overdue_states calls in /operations & /risk-health,
   and zero full-table fetch_all_paginated scan of financial_ledger_entries in /risk-health.
7. GET /api/v1/admin/system/telemetry uses get_ledger_integrity_summary RPC, allows Admin/Super Admin, blocks Director/Auditor (403).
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
from config.roles import is_finance_manager_role
from models.user import CurrentUser
from services.institution_performance_service import InstitutionPerformanceService

client = TestClient(app)


class _Query:
    def __init__(self, db: "_DB", table: str):
        self.db = db
        self.table = table
        self._filters: List[tuple] = []
        self._limit: Optional[int] = None
        self._range: Optional[tuple[int, int]] = None
        self._select = "*"
        self._count: Optional[str] = None

    def select(self, expr: str = "*", count: Optional[str] = None, **kwargs):
        self._select = expr or "*"
        self._count = count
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
        rows = [copy.deepcopy(r) for r in self.db.tables.get(self.table, [])]
        if self.table == "financial_ledger_entries" and "financial_transactions" in self._select:
            # Test records already include nested financial_transactions
            pass
        if self.table == "user_roles":
            roles = {r["id"]: r for r in self.db.tables.get("roles", [])}
            users = {r["id"]: r for r in self.db.tables.get("app_users", [])}
            for r in rows:
                r["roles"] = copy.deepcopy(roles.get(r.get("role_id"), {}))
                r["app_users"] = copy.deepcopy(users.get(r.get("user_id"), {}))
        matched = [r for r in rows if self._matches(r)]
        if self.table == "financial_ledger_entries":
            self.db.ledger_scans += 1
        cnt = len(matched)
        if self._range is not None:
            s, e = self._range
            matched = matched[s : e + 1]
        elif self._limit is not None:
            matched = matched[: self._limit]
        return SimpleNamespace(data=matched, count=cnt if self._count == "exact" else None)


class _RPC:
    def __init__(self, db: "_DB", fn: str, params: dict):
        self.db = db
        self.fn = fn
        self.params = params

    def execute(self):
        self.db.rpc_calls.append(self.fn)
        if self.fn == "get_ledger_integrity_summary":
            return SimpleNamespace(
                data={
                    "total_entries": 42,
                    "total_debits": 1500000.0,
                    "total_credits": 1500000.0,
                    "variance": 0.0,
                    "is_balanced": True,
                }
            )
        return SimpleNamespace(data=None)


class _DB:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.tables = tables
        self.rpc_calls: List[str] = []
        self.ledger_scans = 0

    def table(self, name: str) -> _Query:
        return _Query(self, name)

    def rpc(self, fn: str, params: Optional[dict] = None) -> _RPC:
        return _RPC(self, fn, params or {})


class _UoW:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.client = _DB(tables)


def _seed_tables() -> Dict[str, List[dict]]:
    return {
        "zones": [
            {"zone_id": "z1", "name": "Area 1"},
            {"zone_id": "z2", "name": "Area 2"},
        ],
        "branches": [
            {"branch_id": "b1", "zone_id": "z1", "name": "Ogijo", "code": "OGI", "is_operational": True, "is_active": True},
            {"branch_id": "b2", "zone_id": "z2", "name": "Ikeja", "code": "IKJ", "is_operational": True, "is_active": True},
        ],
        "roles": [
            {"id": "r-co", "name": "Credit Officer"},
            {"id": "r-bm", "name": "Branch Manager"},
            {"id": "r-am", "name": "Area Manager"},
        ],
        "app_users": [
            {"id": "am1", "username": "am_area1", "full_name": "Ade Region", "branch_id": None, "is_active": True},
            {"id": "bm1", "username": "bm_ogi", "full_name": "BM Ogijo", "branch_id": "b1", "is_active": True},
            {"id": "co1", "username": "co_ogi1", "full_name": "CO One", "branch_id": "b1", "is_active": True},
            {"id": "co2", "username": "co_ikj1", "full_name": "CO Two", "branch_id": "b2", "is_active": True},
        ],
        "user_roles": [
            {"user_id": "bm1", "role_id": "r-bm"},
            {"user_id": "co1", "role_id": "r-co"},
            {"user_id": "co2", "role_id": "r-co"},
        ],
        "area_manager_assignments": [
            {"am_id": "am1", "branch_id": "b1"},
        ],
        "loans": [
            {
                "loan_id": "l1",
                "branch_id": "b1",
                "client_id": "c1",
                "officer_id": "co1",
                "loan_amount": 1_000_000.0,
                "active_credit": 1_000_000.0,
                "total_due": 1_000_000.0,
                "product_category": "Finance",
                "disbursement_date": "2026-12-08",
                "start_date": "2026-12-08",
                "status": "Active",
                "is_deleted": False,
                "extra_fields": {},
            },
            {
                "loan_id": "l2",
                "branch_id": "b2",
                "client_id": "c2",
                "officer_id": "co2",
                "loan_amount": 500_000.0,
                "active_credit": 500_000.0,
                "total_due": 500_000.0,
                "product_category": "Asset",
                "disbursement_date": "2026-12-03",
                "start_date": "2026-12-03",
                "status": "Active",
                "is_deleted": False,
                "extra_fields": {"asset_items": [{"quantity": 2}]},
            },
            {
                "loan_id": "l3",
                "branch_id": "b1",
                "client_id": "c1",
                "officer_id": "co1",
                "loan_amount": 400_000.0,
                "active_credit": 0.0,
                "total_due": 400_000.0,
                "product_category": "Finance",
                "disbursement_date": "2026-05-10",
                "start_date": "2026-05-10",
                "status": "Completed",
                "is_deleted": False,
                "extra_fields": {},
            },
        ],
        "loan_schedule": [],
        "repayments": [
            {"loan_id": "l1", "branch_id": "b1", "officer_id": "co1", "amount_paid": 200_000.0, "transaction_type": "REPAYMENT", "note": "", "date": "2026-12-08T10:00:00"},
        ],
        "loan_overdue_recovery_records": [],
        "loan_payoff_excess_records": [],
        "individual_savings": [
            {"branch_id": "b1", "officer_id": "co1", "deposit_amount": 100_000.0, "withdrawal_amount": 20_000.0, "posting_date": "2026-12-08"},
        ],
        "group_savings": [],
        "internal_savings": [],
        "laps_savings": [],
        "client_statuses": [{"status_id": "st-closed", "name": "Closed"}],
        "clients": [
            {"client_id": "c1", "branch_id": "b1", "officer_id": "co1", "status_id": "st-act", "registration_date": "2026-12-08", "is_deleted": False},
            {"client_id": "c2", "branch_id": "b2", "officer_id": "co2", "status_id": "st-act", "registration_date": "2026-12-03", "is_deleted": False},
        ],
        "client_status_history": [],
        "asset_stock_movements": [],
        "master_cashbook": [],
        "area_eod_confirmations": [
            {"branch_id": "b1", "status": "CONFIRMED", "closure_date": "2026-12-08"},
        ],
        "correction_requests": [
            {"id": "rv1", "branch_id": "b1", "record_type": "Repayment", "record_id": "rep1", "reason": "Duplicate", "requested_by": "co1", "created_at": "2026-12-08T11:00:00", "status": "Pending"},
        ],
        "stock_dispatches": [
            {"dispatch_id": "d1", "dispatch_type": "HO_DISPATCH", "source_location_type": "HO_WAREHOUSE", "status": "IN_TRANSIT", "created_at": "2026-12-08T09:00:00"},
            {"dispatch_id": "d2", "dispatch_type": "HO_DISPATCH", "source_location_type": "HO_WAREHOUSE", "status": "CANCELLED", "created_at": "2026-12-08T09:30:00"},
        ],
        "stock_dispatch_lines": [
            {"dispatch_id": "d1", "quantity_dispatched": 5, "unit_cost_snapshot": 100_000.0, "unit_cash_price_snapshot": 120_000.0},
            {"dispatch_id": "d2", "quantity_dispatched": 9, "unit_cost_snapshot": 100_000.0, "unit_cash_price_snapshot": 120_000.0},
        ],
        "financial_ledger_entries": [
            # Multi-bank balances across 1050, 1051, 1052 for b1
            {"branch_id": "b1", "account_code": "1000", "side": "Debit", "amount": 50_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "RepaymentReceived"}}},
            {"branch_id": "b1", "account_code": "1050", "side": "Debit", "amount": 100_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "BankDeposited"}}},
            {"branch_id": "b1", "account_code": "1051", "side": "Debit", "amount": 250_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "CashTransferred_HO_In"}}},
            {"branch_id": "b1", "account_code": "1052", "side": "Debit", "amount": 150_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "AssetFundReceived"}}},
            # HO funds sent to branch (3100/3110 Credit) & remittances received (3100/2040 Debit)
            {"branch_id": "b1", "account_code": "3100", "side": "Credit", "amount": 250_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "CashTransferred_HO_In"}}},
            {"branch_id": "b1", "account_code": "3110", "side": "Credit", "amount": 150_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "AssetFundReceived"}}},
            {"branch_id": "b1", "account_code": "3100", "side": "Debit", "amount": 80_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "CashTransferred_HO_Out"}}},
            {"branch_id": "b1", "account_code": "2040", "side": "Debit", "amount": 20_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "ContingencyRemitted"}}},
            # Cutover B/F on 3100 MUST be excluded from HO funds sent
            {"branch_id": "b1", "account_code": "3100", "side": "Credit", "amount": 999_000.0, "financial_transactions": {"posting_date": "2026-12-08", "event_store": {"event_type": "OpeningVaultCashBF"}}},
        ],
    }


def test_01_six_pillar_weights_and_25_18_overdue_tie_breaker():
    # Zero overdue all period -> 25/25, ZERO_OVERDUE_CHAMPION
    s_clean, _, t_clean, _, champ = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True, overdue_amount=0.0, overdue_recovered=0.0,
        defaulters_count=0, period_new_overdues=0.0, active_credit_book=5_000_000.0, par_pct=0.0,
    )
    # 100% recovered to ₦0 -> FULL 25/25, FULLY_RECOVERED
    s_full, _, t_full, r_full, champ_full = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True, overdue_amount=0.0, overdue_recovered=400_000.0,
        defaulters_count=0, period_new_overdues=400_000.0, active_credit_book=5_000_000.0, par_pct=0.0,
    )
    # Unrecovered overdue remaining -> capped at <= 18/25
    s_open, _, t_open, _, champ_open = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True, overdue_amount=100_000.0, overdue_recovered=300_000.0,
        defaulters_count=0, period_new_overdues=0.0, active_credit_book=5_000_000.0, par_pct=2.0,
    )
    assert s_clean == 25.0 and t_clean == "ZERO_OVERDUE_CHAMPION" and champ is True
    assert s_full == 25.0 and t_full == "FULLY_RECOVERED" and r_full == 100.0 and champ_full is False
    assert s_open <= 18.0 and t_open == "RECOVERING" and champ_open is False

    # Verify exact 25 + 25 + 20 + 15 + 10 (5+5) + 5 = 100 peer scorecard
    sc = InstitutionPerformanceService._compute_six_pillar_scorecard(
        disb_principal=1_000_000.0, max_disb=1_000_000.0,
        overdue_recovery_score=25.0, par_sub_score=9.0,
        collected_amount=200_000.0, expected_repayment=200_000.0, max_collected=200_000.0,
        net_member_growth=10, max_pos_growth=10,
        period_net_savings=50_000.0, max_pos_savings=50_000.0,
        assets_sold_value=200_000.0, max_assets_val=200_000.0,
        compliance_pct=100.0,
    )
    assert sc["disbursement_score"] == 25.0
    assert sc["overdue_recovery_score"] == 25.0
    assert sc["collections_score"] == 20.0
    assert sc["portfolio_growth_score"] == 15.0
    assert sc["net_savings_score"] == 5.0
    assert sc["asset_sales_score"] == 5.0
    assert sc["savings_assets_score"] == 10.0
    assert sc["client_compliance_score"] == 5.0  # Strictly lowest weight
    assert sc["composite_score"] == 100.0


def test_02_multibank_area_rankings_ho_pulse_and_multi_horizon_disbursements():
    uow = _UoW(_seed_tables())
    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 8)):
        perf = InstitutionPerformanceService.compute_institution_performance(
            uow, year=2026, month=12, period="today", business_date="2026-12-08"
        )
        b_map = {b["branch_id"]: b for b in perf["branch_rankings"]}
        # Multi-bank 1050 (100k) + 1051 (250k) + 1052 (150k) = 500k
        assert b_map["b1"]["bank_cash"] == 500_000.0
        assert b_map["b1"]["vault_cash"] == 50_000.0
        # Multi-horizon disbursements
        summary = perf["branch_performance"]["summary"]
        assert summary["disbursed_today"] == 1_000_000.0
        assert summary["disbursed_month"] == 1_500_000.0
        assert summary["disbursed_ytd"] == 1_900_000.0
        # Area rankings populated with Area Manager attribution
        areas = perf["area_rankings"]
        assert len(areas) == 2
        a1 = next(a for a in areas if a["area_name"] == "Area 1")
        assert a1["area_manager_name"] == "Ade Region"
        assert a1["branch_count"] == 1
        assert areas[0]["rank"] == 1
        assert areas[1]["rank"] == 2

        ho = InstitutionPerformanceService.compute_head_office_pulse(
            uow,
            start_date="2026-12-08",
            end_date="2026-12-08",
            ref_date=date(2026, 12, 8),
            eod_closed_count=1,
            eod_pending_count=0,
            total_operational_branches=2,
            pending_reversals_count=1,
        )
        # 250k (3100) + 150k (3110); excludes 999k OpeningVaultCashBF
        assert ho["funds_sent_to_branches"] == 400_000.0
        # 80k (3100) + 20k (2040 ContingencyRemitted)
        assert ho["remittances_received_from_branches"] == 100_000.0
        # Excludes CANCELLED dispatch d2
        assert ho["stock_dispatches_count"] == 1
        assert ho["stock_units_dispatched"] == 5
        assert ho["stock_dispatch_value"] == 500_000.0
        assert ho["branches_eod_closed"] == 1
        assert ho["total_operational_branches"] == 2


@pytest.mark.parametrize("role_name,expected_bonus,expected_approve", [
    ("Admin", False, True),
    ("Super Admin", False, True),
    ("Director", False, False),
    ("Auditor", False, False),
    ("Account Manager", True, False),
    ("Finance Manager", True, False),
])
def test_03_role_gating_bonus_targets_and_readonly_get_purity(role_name, expected_bonus, expected_approve):
    assert is_finance_manager_role(role_name) is expected_bonus
    uow = _UoW(_seed_tables())
    actor = CurrentUser(id="u1", username="tester", role=role_name, branch="Head Office", permissions=set())
    app.dependency_overrides[get_current_user] = lambda: actor
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 8)), \
             patch("services.schedule_service.ScheduleService.maybe_sync_overdue_states") as mock_sync:
            res_ops = client.get("/api/v1/admin/dashboard/operations?period=today&business_date=2026-12-08")
            assert res_ops.status_code == 200
            body_ops = res_ops.json()
            assert body_ops["show_bonus_targets"] is expected_bonus
            assert body_ops["can_approve_reversals"] is expected_approve
            assert body_ops["can_manage_bf"] is expected_approve
            if expected_bonus:
                assert body_ops["bonus_targets"] is not None
            else:
                assert body_ops["bonus_targets"] is None
                for row in body_ops["branch_performance_summary"]:
                    assert "disbursement_target" not in row
                    assert "bonus_qualified" not in row

            res_perf = client.get("/api/v1/admin/dashboard/performance?period=month&year=2026&month=12")
            assert res_perf.status_code == 200
            body_perf = res_perf.json()
            assert body_perf["show_bonus_targets"] is expected_bonus
            assert len(body_perf["area_rankings"]) == 2
            if not expected_bonus:
                assert body_perf["targets"] is None
                for br in body_perf["branch_rankings"]:
                    assert "disbursement_target" not in br
                    assert "bonus_qualified" not in br

            # Reset ledger scan count before calling /risk-health
            uow.client.ledger_scans = 0
            res_risk = client.get("/api/v1/admin/dashboard/risk-health?period=month&year=2026&month=12")
            assert res_risk.status_code == 200
            body_risk = res_risk.json()
            assert "engine_health" not in body_risk
            assert "1_7_days_count" in body_risk["risk_indicators"]["aging_buckets"]
            assert uow.client.ledger_scans == 0  # Zero full-table scan in /risk-health
            assert mock_sync.call_count == 0  # Zero mutating sync calls in GET endpoints
    finally:
        app.dependency_overrides.pop(get_current_user, None)
        app.dependency_overrides.pop(get_uow, None)


def test_04_system_telemetry_rpc_and_rbac():
    uow = _UoW(_seed_tables())
    app.dependency_overrides[get_uow] = lambda: uow
    try:
        # Admin & Super Admin allowed and invoke RPC
        for allowed in ("Admin", "Super Admin"):
            uow.client.rpc_calls.clear()
            app.dependency_overrides[get_current_user] = lambda r=allowed: CurrentUser(id="a1", username="adm", role=r, branch="Head Office", permissions=set())
            res = client.get("/api/v1/admin/system/telemetry")
            assert res.status_code == 200
            data = res.json()
            assert "get_ledger_integrity_summary" in uow.client.rpc_calls
            assert data["engine_health"]["ledger_balanced"] is True
            assert data["engine_health"]["total_ledger_entries"] == 42

        # Director & Auditor blocked (403)
        for denied in ("Director", "Auditor", "Account Manager"):
            app.dependency_overrides[get_current_user] = lambda r=denied: CurrentUser(id="d1", username="dir", role=r, branch="Head Office", permissions=set())
            res = client.get("/api/v1/admin/system/telemetry")
            assert res.status_code == 403
    finally:
        app.dependency_overrides.pop(get_current_user, None)
        app.dependency_overrides.pop(get_uow, None)
