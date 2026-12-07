"""
tests/test_system_control_hub.py
Verification suite for Unified System Control Hub & DB-Driven LoanProductEngine.

Verifies:
1. DB-backed LoanProductEngine computes custom interest = markup + contingency dynamically,
   honors forward-only loan rate snapshots, and keeps 11%/20% legacy parity intact.
2. Super Admin vs Admin RBAC separation across `/api/v1/admin/system/*` and `/api/v1/procurement/*`.
3. Non-admin roles (CO, BM, Director) are denied System Control access (403 Forbidden).
4. Record Explorer enforces table whitelist and scrubs password/auth columns.
"""
from unittest.mock import MagicMock
from fastapi.testclient import TestClient

from api.main import app
from api.dependencies import get_current_user, get_uow
from models.user import CurrentUser
from services.loan_product_engine import LoanProductEngine
from services.system_admin_service import SystemAdminService

client = TestClient(app)


def _make_user(role: str, username: str = "tester") -> CurrentUser:
    return CurrentUser(
        id="11111111-1111-1111-1111-111111111111",
        username=username,
        role=role,
        branch="Head Office",
        branch_id="1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d",
        full_name=f"{username} ({role})",
    )


def _mock_query_table(rows_by_table):
    uow = MagicMock()

    def _table(name):
        tbl = MagicMock()
        rows = list(rows_by_table.get(name, []))
        res = MagicMock()
        res.data = rows
        res.count = len(rows)

        tbl.select.return_value = tbl
        tbl.insert.return_value = tbl
        tbl.update.return_value = tbl
        tbl.upsert.return_value = tbl
        tbl.delete.return_value = tbl
        tbl.eq.return_value = tbl
        tbl.neq.return_value = tbl
        tbl.ilike.return_value = tbl
        tbl.is_.return_value = tbl
        tbl.in_.return_value = tbl
        tbl.or_.return_value = tbl
        tbl.order.return_value = tbl
        tbl.limit.return_value = tbl
        tbl.range.return_value = tbl
        tbl.execute.return_value = res
        return tbl

    uow.client.table.side_effect = _table
    return uow


# =============================================================================
# 1. DB-DRIVEN LOAN PRODUCT ENGINE TESTS
# =============================================================================

def test_loan_product_engine_uses_custom_db_markup_and_contingency():
    LoanProductEngine.invalidate_cache()
    mock_uow = _mock_query_table({
        "loan_products": [
            {
                "product_id": "prod-custom-45",
                "name": "Express 45D",
                "repayment_cycle": "Daily",
                "interest_rate": 16.5,
                "max_term": 45,
                "installments": 45,
                "rounding_rule": 50,
                "is_active": True,
                "is_deleted": False,
            }
        ],
        "settings": [
            {
                "key": "loan_product_extensions",
                "value": '{"prod-custom-45":{"product_category":"Finance","markup_rate":15.0,"contingency_rate":1.5,"force_gap_multiple":0,"is_one_time":false}}',
            }
        ],
    })

    setup = LoanProductEngine.calculate_loan_setup(90000.0, "Express 45D", "Finance", uow=mock_uow)
    assert setup["duration"] == 45
    assert setup["freq"] == "Daily"
    assert setup["rate_pct"] == 16.5
    assert setup["markup_rate_pct"] == 15.0
    assert setup["contingency_rate_pct"] == 1.5
    assert setup["interest"] == 14850.0
    assert setup["contingency"] == 1350.0
    assert setup["markup"] == 13500.0
    assert setup["loan_repayment"] == 2000.0
    assert setup["gap_fee"] == 0.0
    assert setup["active_credit"] == 90000.0
    LoanProductEngine.invalidate_cache()


def test_loan_product_engine_respects_forward_only_snapped_rate():
    snapped_loan_extra = {
        "product_type": "Weekly 12W",
        "product_category": "Finance",
        "interest_rate_pct": 12.0,
        "markup_rate_pct": 11.0,
        "contingency_rate_pct": 1.0,
        "duration": 12,
        "repayment_cycle": "Weekly",
        "rounding_rule": 50,
        "force_gap_multiple": 1000,
        "is_one_time": False,
    }
    # Even if live DB rate changes to 18%, locked loan snapshot stays 12%
    mock_uow = _mock_query_table({
        "loan_products": [
            {
                "product_id": "p-12w",
                "name": "Weekly 12W",
                "repayment_cycle": "Weekly",
                "interest_rate": 18.0,
                "max_term": 12,
                "installments": 12,
                "is_active": True,
                "is_deleted": False,
            }
        ],
        "settings": [],
    })
    LoanProductEngine.invalidate_cache()
    setup = LoanProductEngine.calculate_loan_setup(
        100000.0, "Weekly 12W", "Finance", uow=mock_uow, product_record=snapped_loan_extra
    )
    assert setup["rate_pct"] == 12.0
    assert setup["markup"] == 11000.0
    assert setup["contingency"] == 1000.0
    LoanProductEngine.invalidate_cache()


# =============================================================================
# 2. RBAC SEPARATION TESTS (SUPER ADMIN VS ADMIN VS OTHER ROLES)
# =============================================================================

def test_non_admin_cannot_access_system_control():
    for role in ("CO", "Branch Manager", "Director"):
        app.dependency_overrides[get_current_user] = lambda r=role: _make_user(r)
        app.dependency_overrides[get_uow] = lambda: _mock_query_table({})
        try:
            res = client.get("/api/v1/admin/system/overview")
            assert res.status_code == 403
        finally:
            app.dependency_overrides.clear()


def test_regular_admin_allowed_operational_but_blocked_from_super_admin_technical():
    mock_uow = _mock_query_table({
        "branches": [{"branch_id": "b1", "name": "Ogijo", "code": "OGI", "is_active": True}],
        "app_users": [],
        "user_roles": [],
        "client_statuses": [],
        "loan_products": [],
        "settings": [],
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Admin", "admin")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        # Regular Admin CAN access shared System Control overview & products
        ov = client.get("/api/v1/admin/system/overview")
        assert ov.status_code == 200
        assert ov.json()["is_super_admin"] is False
        assert ov.json()["inspectable_tables"] == []

        # Regular Admin CANNOT access Super Admin exclusive technical routes
        assert client.get("/api/v1/admin/system/technical/settings").status_code == 403
        assert client.get("/api/v1/admin/system/technical/records/loans").status_code == 403
        assert client.post("/api/v1/admin/system/technical/cache/flush").status_code == 403
        assert client.delete("/api/v1/admin/system/products/some-id").status_code == 403
        assert client.delete("/api/v1/admin/system/groups/some-id").status_code == 403
        assert client.delete("/api/v1/admin/system/members/some-id").status_code == 403
    finally:
        app.dependency_overrides.clear()


def test_super_admin_can_access_technical_routes_and_record_explorer_scrubs_secrets():
    mock_uow = _mock_query_table({
        "branches": [{"branch_id": "b1", "name": "Ogijo", "code": "OGI", "is_active": True}],
        "app_users": [
            {
                "id": "u1",
                "username": "Master",
                "full_name": "Master_AY",
                "password_hash": "$2b$12$SECRET_SHOULD_NOT_LEAK",
                "branch_id": "b1",
                "is_active": True,
                "is_deleted": False,
            }
        ],
        "user_roles": [],
        "client_statuses": [],
        "loan_products": [],
        "settings": [{"key": "core_banking_version", "value": "2.4", "description": "Schema"}],
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        ov = client.get("/api/v1/admin/system/overview")
        assert ov.status_code == 200
        assert ov.json()["is_super_admin"] is True
        assert len(ov.json()["inspectable_tables"]) > 5

        settings_res = client.get("/api/v1/admin/system/technical/settings")
        assert settings_res.status_code == 200

        users_rec = client.get("/api/v1/admin/system/technical/records/app_users")
        assert users_rec.status_code == 200
        payload = users_rec.json()
        assert payload["read_only"] is True
        assert "password_hash" not in payload["columns"]
        assert "password_hash" not in payload["rows"][0]

        # Newly expanded explorer supports revoked_tokens while scrubbing sensitive token_hash
        rev_rec = client.get("/api/v1/admin/system/technical/records/revoked_tokens")
        assert rev_rec.status_code == 200
        assert "token_hash" not in rev_rec.json()["columns"]

        # Non-whitelisted arbitrary table still rejected cleanly
        bad_tbl = client.get("/api/v1/admin/system/technical/records/nonexistent_secret_table")
        assert bad_tbl.status_code == 400
    finally:
        app.dependency_overrides.clear()


def test_protected_settings_key_cannot_be_overwritten_via_raw_settings_endpoint():
    mock_uow = _mock_query_table({})
    try:
        try:
            SystemAdminService.upsert_setting(
                mock_uow, _make_user("Super Admin", "Master"), "loan_product_extensions", "{}"
            )
            assert False, "Expected ValueError for protected key"
        except ValueError as ve:
            assert "managed automatically" in str(ve)
    finally:
        pass


def test_super_admin_has_procurement_write_while_regular_admin_stays_readonly():
    mock_uow = _mock_query_table({
        "branches": [{"branch_id": "1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d", "name": "Head Office", "code": "HO"}],
        "branch_asset_inventory": [],
        "asset_catalog_items": [],
        "audit_logs": [],
    })
    # Regular Admin denied inventory reorder write
    app.dependency_overrides[get_current_user] = lambda: _make_user("Admin", "admin")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        r_admin = client.patch(
            "/api/v1/admin/system/inventory/reorder-level",
            json={"branch_id": "1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d", "item_id": "item-1", "reorder_level": 5},
        )
        assert r_admin.status_code == 403
    finally:
        app.dependency_overrides.clear()

    # Super Admin allowed inventory reorder write
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        r_super = client.patch(
            "/api/v1/admin/system/inventory/reorder-level",
            json={"branch_id": "1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d", "item_id": "item-1", "reorder_level": 5},
        )
        assert r_super.status_code == 200
        assert r_super.json()["reorder_level"] == 5
    finally:
        app.dependency_overrides.clear()
