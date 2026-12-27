"""
Phase 30 Automated Verification Suite: Multi-Role Workspace Overhaul
Covers:
1. GET /api/v1/audit/command-summary RBAC, zero full-table scan, 6-way tie-out, anomaly-first sort, reversals.
2. GET /api/v1/hr/dashboard branch staffing coverage, vacant-BM ordering, 30-day metrics.
3. GET /api/v1/procurement/overview period filtering (today/month/ytd/all) + live action queues & low-stock alerts.
4. GET /api/v1/am/dashboard & GET /api/v1/am/rankings period sync, Area-scoped 6-pillar scorecard, zero bonus targets.
5. RBACScopeService.ROLE_NAVIGATION 1:1 parity with Flutter scaffold + Director/Auditor read-only enforcement.
"""
from datetime import date, datetime, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest
from fastapi.testclient import TestClient

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser
from services.asset_inventory_service import AssetInventoryService
from services.audit_command_service import AuditCommandService
from services.area_manager_service import AreaManagerService
from services.hr_service import HrService
from services.rbac_scope_service import RBACScopeService


def _user(role: str, uid: str = "u-1", branch_id: str = "b-1", assigned=None) -> CurrentUser:
    return CurrentUser(
        id=uid,
        username=f"user_{role.lower().replace(' ', '_')}",
        full_name=f"Test {role}",
        role=role,
        branch="Ogijo" if branch_id else "Head Office",
        branch_id=branch_id,
        assigned_branch_ids=assigned or [],
    )


class _ChainQuery:
    def __init__(self, rows):
        self._rows = list(rows)

    def select(self, *_a, **_k):
        return self

    def eq(self, *_a, **_k):
        return self

    def in_(self, *_a, **_k):
        return self

    def gte(self, *_a, **_k):
        return self

    def lte(self, *_a, **_k):
        return self

    def lt(self, *_a, **_k):
        return self

    def order(self, *_a, **_k):
        return self

    def range(self, start, end):
        self._rows = self._rows[start : end + 1]
        return self

    def limit(self, n):
        self._rows = self._rows[:n]
        return self

    def execute(self):
        return SimpleNamespace(data=list(self._rows))


def _mock_client(table_data, rpc_data=None):
    client = MagicMock()
    client.table.side_effect = lambda name: _ChainQuery(table_data.get(name, []))
    rpc_map = rpc_data or {}

    def _rpc(fn_name, *_a, **_k):
        m = MagicMock()
        m.execute.return_value = SimpleNamespace(data=rpc_map.get(fn_name, []))
        return m

    client.rpc.side_effect = _rpc
    return client


def test_rbac_navigation_exact_parity_with_flutter_scaffold():
    assert RBACScopeService.ROLE_NAVIGATION["Director"] == [
        "Dashboard",
        "Asset & Procurement",
        "Stock Inventory",
        "Overdues & Recoveries",
        "Audit Ledger",
        "Reports & Export",
    ]
    for forbidden in ("Loan Origination", "Collections", "Withdrawal Operations", "Portfolio"):
        assert forbidden not in RBACScopeService.ROLE_NAVIGATION["Director"]

    assert RBACScopeService.ROLE_NAVIGATION["Auditor"] == [
        "Dashboard",
        "Asset & Procurement",
        "Stock Inventory",
        "Overdues & Recoveries",
        "Groups & Members",
        "Master Cashbook",
        "Audit Ledger",
        "Reports & Export",
    ]
    assert RBACScopeService.ROLE_NAVIGATION["Account Manager"] == [
        "Dashboard",
        "Master Cashbook",
        "Audit Ledger",
        "Stock Inventory",
        "Overdues & Recoveries",
        "Reports & Export",
    ]
    assert "Overdues & Recoveries" in RBACScopeService.ROLE_NAVIGATION["CO"]
    assert "Client Dossier" in RBACScopeService.ROLE_NAVIGATION["CO"]
    assert "Client Dossier" in RBACScopeService.ROLE_NAVIGATION["Branch Manager"]
    assert "Client Dossier" not in RBACScopeService.ROLE_NAVIGATION["Area Manager"]
    assert "Withdrawal Operations" in RBACScopeService.ROLE_NAVIGATION["Branch Manager"]
    assert "B/F Cutover Workbench" in RBACScopeService.ROLE_NAVIGATION["Area Manager"]
    assert "System Control" in RBACScopeService.ROLE_NAVIGATION["Admin"]


@pytest.mark.parametrize(
    "role,expected_status",
    [
        ("Auditor", 200),
        ("Admin", 200),
        ("Super Admin", 200),
        ("Director", 200),
        ("HR", 403),
        ("CO", 403),
        ("Branch Manager", 403),
        ("Area Manager", 403),
        ("Procurement Officer", 403),
        ("Account Manager", 403),
    ],
)
def test_audit_command_summary_rbac(role, expected_status):
    uow = MagicMock()
    uow.client = _mock_client(
        {
            "branches": [
                {"branch_id": "b-1", "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True}
            ]
        },
        rpc_data={
            "get_branch_control_gl_balances": [],
            "get_ledger_integrity_summary": [{"total_debits": 0.0, "total_credits": 0.0, "is_balanced": True}],
        },
    )
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: _user(role)
    try:
        client = TestClient(app)
        resp = client.get("/api/v1/audit/command-summary?period=today")
        assert resp.status_code == expected_status
    finally:
        app.dependency_overrides.clear()


def test_audit_command_summary_sorts_anomalies_first_and_uses_rpc():
    today_iso = date.today().isoformat()
    uow = MagicMock()
    uow.client = _mock_client(
        {
            "branches": [
                {"branch_id": "b-clean", "name": "Alpha", "code": "ALP", "is_active": True, "is_operational": True},
                {"branch_id": "b-bad", "name": "Zeta", "code": "ZET", "is_active": True, "is_operational": True},
            ],
            "master_cashbook": [
                {"branch_id": "b-clean", "date": today_iso, "closing_balance": 1000.0, "status": "CLOSED"},
                {"branch_id": "b-bad", "date": today_iso, "closing_balance": 5000.0, "status": "Open"},
            ],
            "loans": [
                {"loan_id": "l-1", "branch_id": "b-bad", "loan_amount": 50000.0, "active_credit": 50000.0, "status": "Active", "is_deleted": False},
            ],
            "correction_requests": [
                {
                    "id": "cr-1",
                    "branch_id": "b-bad",
                    "record_id": "r-1",
                    "record_type": "repayment",
                    "requested_by": "u-co",
                    "reason": "Duplicate entry",
                    "status": "PENDING",
                    "created_at": f"{today_iso}T09:00:00Z",
                }
            ],
            "app_users": [{"id": "u-co", "full_name": "Officer One", "username": "co1"}],
        },
        rpc_data={
            "get_branch_control_gl_balances": [
                {"branch_id": "b-clean", "account_code": "1000", "total_debit": 1000.0, "total_credit": 0.0},
                {"branch_id": "b-clean", "account_code": "3100", "total_debit": 0.0, "total_credit": 1000.0},
                {"branch_id": "b-bad", "account_code": "1000", "total_debit": 2000.0, "total_credit": 0.0},
                {"branch_id": "b-bad", "account_code": "3100", "total_debit": 0.0, "total_credit": 2000.0},
            ],
            "get_ledger_integrity_summary": [{"total_debits": 3000.0, "total_credits": 3000.0, "is_balanced": True}],
        },
    )

    res = AuditCommandService.get_command_summary(uow, period="today")
    assert res["six_way_watch"]["total_branches"] == 2
    assert res["six_way_watch"]["balanced_branches"] == 1
    assert res["six_way_watch"]["unbalanced_branches"] == 1
    assert res["branch_matrix"][0]["branch_name"] == "Zeta"
    assert res["branch_matrix"][0]["six_way_status"] == "VARIANCE"
    assert res["branch_matrix"][1]["branch_name"] == "Alpha"
    assert res["branch_matrix"][1]["six_way_status"] == "BALANCED"
    assert res["reversals_summary"]["pending"] == 1
    assert res["exceptions_summary"]["critical_count"] >= 1


def test_hr_dashboard_branch_staffing_and_30d_metrics():
    now_iso = datetime.now(timezone.utc).isoformat()
    today_iso = date.today().isoformat()
    u1 = SimpleNamespace(
        id="u-bm", username="bm1", full_name="Ada BM", role="Branch Manager",
        branch_id="b-1", branch_name="Ogijo", is_active=True, is_deleted=False,
        created_at=now_iso, updated_at=now_iso,
        extra_fields={"email": "bm@icare.ng", "email_verified": True, "mfa_enabled": True, "mfa_method": "email_otp"},
    )
    u2 = SimpleNamespace(
        id="u-co", username="co1", full_name="Tobi CO", role="Credit Officer",
        branch_id="b-2", branch_name="Kola", is_active=True, is_deleted=False,
        created_at=now_iso, updated_at=now_iso,
        extra_fields={"email": "co@icare.ng", "email_verified": False},
    )
    u3 = SimpleNamespace(
        id="u-exit", username="co2", full_name="Old CO", role="Credit Officer",
        branch_id="b-2", branch_name="Kola", is_active=False, is_deleted=False,
        created_at="2025-01-01T00:00:00Z", updated_at=now_iso,
        extra_fields={},
    )
    uow = MagicMock()
    uow.users.find_all.return_value = [u1, u2, u3]
    uow.login_history.find_recent.return_value = []
    uow.client = _mock_client(
        {
            "branches": [
                {"branch_id": "b-1", "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True},
                {"branch_id": "b-2", "name": "Kola", "code": "KOL", "is_active": True, "is_operational": True},
            ],
            "hr_staff_profiles": [
                {"user_id": "u-bm", "job_title": "Branch Manager", "hire_date": today_iso, "exit_date": None},
                {"user_id": "u-exit", "job_title": "Credit Officer", "hire_date": "2025-01-01", "exit_date": today_iso},
            ],
            "hr_branch_transfer_history": [
                {"id": "tr-1", "effective_date": today_iso, "created_at": now_iso},
            ],
        }
    )

    with patch.object(HrService, "list_transfers", return_value=[]):
        dash = HrService.get_dashboard(uow, _user("HR", branch_id=""))

    assert dash["branches_missing_bm"] == 1
    assert dash["new_hires_30d"] == 2
    assert dash["exits_or_deactivations_30d"] == 1
    assert dash["transfers_30d"] == 1
    # Vacant BM branch sorts first
    assert dash["branch_staffing_coverage"][0]["branch_name"] == "Kola"
    assert dash["branch_staffing_coverage"][0]["has_branch_manager"] is False
    assert dash["branch_staffing_coverage"][0]["active_co_count"] == 1
    assert dash["branch_staffing_coverage"][0]["incomplete_dossiers_count"] == 1
    assert dash["branch_staffing_coverage"][0]["unverified_email_count"] == 1
    assert dash["branch_staffing_coverage"][1]["branch_name"] == "Ogijo"
    assert dash["branch_staffing_coverage"][1]["has_branch_manager"] is True


def test_procurement_overview_period_sync_and_low_stock_queues():
    today_iso = date.today().isoformat()
    snapshot = (
        [{"branch_id": "b-1", "name": "Ogijo"}],
        [
            {
                "item_id": "i-1",
                "sku_code": "SKU-001",
                "category": "APPLIANCES",
                "item_name": "Fridge",
                "unit_cost_price": 100000.0,
                "cash_and_carry_price": 130000.0,
                "easy_buy_60d_price": 150000.0,
                "easy_buy_120d_price": 170000.0,
            }
        ],
        [
            {
                "branch_id": "b-1",
                "item_id": "i-1",
                "quantity_on_hand": 2,
                "quantity_reserved": 1,
                "quantity_pending_transfer": 0,
                "reorder_level": 3,
            }
        ],
        [
            {
                "movement_id": "m-today",
                "branch_id": "b-1",
                "item_id": "i-1",
                "movement_type": "DEDUCT_ON_DISBURSE",
                "quantity_delta": -1,
                "unit_cost_price": 100000.0,
                "unit_cash_price": 130000.0,
                "unit_selling_price": 150000.0,
                "created_at": f"{today_iso}T10:00:00Z",
            },
            {
                "movement_id": "m-old",
                "branch_id": "b-1",
                "item_id": "i-1",
                "movement_type": "DEDUCT_ON_DISBURSE",
                "quantity_delta": -2,
                "unit_cost_price": 100000.0,
                "unit_cash_price": 130000.0,
                "unit_selling_price": 150000.0,
                "created_at": "2024-01-10T10:00:00Z",
            },
        ],
        True,
    )
    uow = MagicMock()
    uow.client = _mock_client(
        {
            "ho_warehouse_inventory": [{"item_id": "i-1", "quantity_on_hand": 1, "quantity_in_transit_out": 0, "reorder_level": 5}],
            "stock_restock_requisitions": [{"status": "PENDING"}],
            "stock_dispatches": [{"dispatch_type": "INTER_BRANCH", "status": "PENDING_HO_APPROVAL"}],
            "stock_adjustment_requests": [{"status": "PENDING_APPROVAL"}],
        }
    )

    with patch.object(AssetInventoryService, "_load_institution_snapshot", return_value=snapshot):
        all_ov = AssetInventoryService.get_procurement_overview(uow, period="all")
        today_ov = AssetInventoryService.get_procurement_overview(uow, period="today")

    assert all_ov["pnl_summary"]["units_sold"] == 3
    assert today_ov["pnl_summary"]["units_sold"] == 1
    # Point-in-time inventory stays identical regardless of period
    assert all_ov["inventory_summary"]["units_on_hand"] == 2
    assert today_ov["inventory_summary"]["units_on_hand"] == 2
    assert today_ov["pending_requisitions_count"] == 1
    assert today_ov["pending_transfers_count"] == 1
    assert today_ov["pending_adjustments_count"] == 1
    assert len(today_ov["low_stock_alerts"]) == 2


def test_am_rankings_scoped_to_area_and_strips_bonus_targets():
    uow = MagicMock()
    mock_branches = [
        {
            "branch_id": "b-1", "branch_name": "Ogijo", "disb_principal": 2000000.0,
            "collected_amount": 500000.0, "expected_repayment": 500000.0,
            "net_member_growth": 5, "period_net_savings": 100000.0, "assets_sold_value": 50000.0,
            "compliance_pct": 95.0, "zero_overdue_champion": True, "prevention_tier": "ZERO_OVERDUE_CHAMPION",
            "bonus_qualified": True, "disbursement_target": 20000000.0,
            "scorecard": {"overdue_recovery_score": 25.0, "par_score": 9.0},
        },
        {
            "branch_id": "b-other", "branch_name": "Other Area Branch", "disb_principal": 9999999.0,
            "collected_amount": 999999.0, "expected_repayment": 999999.0,
            "net_member_growth": 50, "period_net_savings": 500000.0, "assets_sold_value": 500000.0,
            "compliance_pct": 100.0, "zero_overdue_champion": True, "prevention_tier": "ZERO_OVERDUE_CHAMPION",
            "bonus_qualified": True, "disbursement_target": 20000000.0,
            "scorecard": {"overdue_recovery_score": 25.0, "par_score": 9.0},
        },
    ]
    with patch.object(AreaManagerService, "get_assigned_branches", return_value=[{"branch_id": "b-1", "name": "Ogijo"}]), \
         patch.object(AreaManagerService, "resolve_area_name", return_value="Area 1"), \
         patch("services.institution_performance_service.InstitutionPerformanceService.get_branch_performance_rankings", return_value={"rankings": mock_branches}), \
         patch("services.institution_performance_service.InstitutionPerformanceService.get_officer_performance_rankings", return_value={"rankings": []}):
        res = AreaManagerService.get_area_period_rankings(uow, "u-am", period="month")

    assert res["show_bonus_targets"] is False
    assert len(res["branch_rankings"]) == 1
    assert res["branch_rankings"][0]["branch_id"] == "b-1"
    assert res["branch_rankings"][0]["rank"] == 1
    assert "bonus_qualified" not in res["branch_rankings"][0]
    assert "disbursement_target" not in res["branch_rankings"][0]
    # 25 (disb) + 25 (overdue) + 20 (collections) + 15 (growth) + 5 (savings) + 5 (assets) + 4.75 (95% compliance) = 99.75 -> 99.8
    assert res["branch_rankings"][0]["composite_score"] == 99.8
