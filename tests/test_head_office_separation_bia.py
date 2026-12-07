"""
Regression & Governance Verification Suite for BIA-SYS-HO-001 (Option 1):
1. UserMapper handles SQL NULL branch_id without producing literal 'None' and parses org_scope / head_office_units.
2. RBACScopeService normalizes Director, Auditor, HR and Account Manager (HO-FIN) with Head Office scope.
3. get_current_user & /api/v1/auth/me never return 'Unknown' for HO/Area users and never inject HO into AM assignments.
4. is_operational_branch_row segregates Head Office consistently across Admin Dashboard, Users API, AM Assignments, and Procurement.
5. Master Cashbook & CO origination/cashbook endpoints fail closed (HTTP 400) when HO user omits operational branch.
6. UserService enforces org_scope transitions, clears branch_id on promotion to HO/Area, and enforces HR non-Admin bounds.
7. Global Asset catalog audit writes to asset_catalog_price_audit rather than synthetic Head Office stock movements.
8. check_branch_access restricts Auditor to read-only operations and restricts HR to workforce/governance operations.
"""
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from api.dependencies import check_branch_access, get_current_user, get_uow
from api.main import app
from auth.session import generate_session_token
from config.roles import (
    ORG_SCOPE_AREA,
    ORG_SCOPE_BRANCH,
    ORG_SCOPE_HEAD_OFFICE,
    get_default_ho_unit,
    get_role_org_scope,
    is_operational_branch_row,
)
from mappers.base_mappers import UserMapper
from models.user import CurrentUser
from services.asset_inventory_service import AssetInventoryService
from services.rbac_scope_service import RBACScopeService
from services.user_service import UserService

client = TestClient(app)


@pytest.fixture(autouse=True)
def _clear_overrides():
    yield
    app.dependency_overrides.clear()


def _make_chain_mock(data=None):
    tbl = MagicMock()
    for method in (
        "select", "eq", "neq", "in_", "is_", "ilike", "gte", "lte", "lt", "gt",
        "order", "limit", "range", "update", "insert", "delete", "upsert", "contains",
    ):
        getattr(tbl, method).return_value = tbl
    tbl.execute.return_value = MagicMock(data=list(data) if data is not None else [])
    return tbl


def _make_uow(tables_data=None):
    uow = MagicMock()
    uow.__enter__.return_value = uow
    uow.__exit__.return_value = False
    tables_data = tables_data or {}
    table_mocks = {name: _make_chain_mock(rows) for name, rows in tables_data.items()}

    def _table(name):
        if name not in table_mocks:
            table_mocks[name] = _make_chain_mock([])
        return table_mocks[name]

    uow.client.table.side_effect = _table
    uow._table_mocks = table_mocks
    uow.cashbook = MagicMock()
    uow.users = MagicMock()
    return uow


def test_user_mapper_null_branch_id_and_head_office_unit():
    dto = {
        "id": "00000000-0000-0000-0000-000000000000",
        "username": "admin",
        "full_name": "System Administrator",
        "branch_id": None,
        "org_scope": "HEAD_OFFICE",
        "head_office_unit_id": "10000000-0000-4000-8000-000000000002",
        "branches": None,
        "head_office_units": {
            "unit_id": "10000000-0000-4000-8000-000000000002",
            "code": "HO-ADMIN",
            "name": "System Administration",
        },
        "user_roles": [{"role_id": "59539343-690a-4286-9467-854728562d5f", "roles": {"name": "Admin"}}],
        "is_active": True,
        "created_at": datetime.now(timezone.utc).isoformat(),
    }
    user = UserMapper.to_domain(dto)
    assert user.branch_id == ""
    assert user.branch_id != "None"
    assert user.branch_name == ""
    assert user.org_scope == "HEAD_OFFICE"
    assert user.head_office_unit_id == "10000000-0000-4000-8000-000000000002"
    assert user.head_office_unit_code == "HO-ADMIN"
    assert user.head_office_unit_name == "System Administration"


def test_rbac_scope_normalizes_head_office_roles_including_account_manager():
    assert RBACScopeService.normalize_role("Executive Director") == "Director"
    assert RBACScopeService.normalize_role("Internal Auditor") == "Auditor"
    assert RBACScopeService.normalize_role("Human Resources") == "HR"

    aud_scope = RBACScopeService.resolve_scope({"id": "u-aud", "username": "aud1", "role": "Auditor", "org_scope": "HEAD_OFFICE"})
    assert aud_scope.scope_level == "INSTITUTION"
    assert aud_scope.is_read_only() is True
    assert aud_scope.assigned_branch_ids == []

    hr_scope = RBACScopeService.resolve_scope({"id": "u-hr", "username": "hr1", "role": "HR", "org_scope": "HEAD_OFFICE"})
    assert hr_scope.scope_level == "INSTITUTION"
    assert hr_scope.is_read_only() is False
    assert hr_scope.org_scope == ORG_SCOPE_HEAD_OFFICE

    acct_scope = RBACScopeService.resolve_scope({"id": "u-acct", "username": "acct1", "role": "Account Manager", "branch": "Head Office", "branch_id": None})
    assert acct_scope.scope_level == "INSTITUTION"
    assert acct_scope.org_scope == ORG_SCOPE_HEAD_OFFICE
    assert acct_scope.is_read_only() is False
    assert get_role_org_scope("Account Manager") == ORG_SCOPE_HEAD_OFFICE
    assert get_role_org_scope("Accountant") == ORG_SCOPE_HEAD_OFFICE
    assert get_default_ho_unit("Account Manager")["code"] == "HO-FIN"
    assert get_role_org_scope("Branch Manager") == ORG_SCOPE_BRANCH
    assert get_role_org_scope("Auditor") == ORG_SCOPE_HEAD_OFFICE
    assert get_role_org_scope("HR") == ORG_SCOPE_HEAD_OFFICE
    assert get_role_org_scope("Area Manager") == ORG_SCOPE_AREA


def test_operational_branch_filter_excludes_head_office_variants():
    assert is_operational_branch_row({"branch_id": "b-1", "name": "Ogijo", "code": "OGI", "is_operational": True}) is True
    assert is_operational_branch_row({"branch_id": "b-ho", "name": "Head Office", "code": "HO", "is_operational": False}) is False
    assert is_operational_branch_row({"branch_id": "b-ho", "name": "Head Office"}) is False
    assert is_operational_branch_row({"branch_id": "b-ho", "name": "HQ", "code": "HO"}) is False
    assert is_operational_branch_row({"branch_id": "b-ho", "name": "headquarters"}) is False


def test_get_current_user_and_me_for_area_manager_never_returns_unknown_or_injects_home_branch(monkeypatch):
    monkeypatch.setenv("ENVIRONMENT", "test")
    monkeypatch.setenv("ICARE_AUTH_SECRET", "test-secret-bia-sys-ho-001")
    am_rec = SimpleNamespace(
        id="am-1",
        username="AM_Area_1",
        full_name="Mrs. Shobande",
        role="Area Manager",
        branch_name="",
        branch_id="",
        org_scope="AREA",
        head_office_unit_id="10000000-0000-4000-8000-000000000007",
        head_office_unit_name="Regional Supervision",
        head_office_unit_code="HO-OPS",
        is_active=True,
        extra_fields={},
        created_at=None,
        last_login=None,
    )
    mock_uow = _make_uow()
    mock_uow.users.find_by_id.return_value = am_rec
    mock_uow.users.load_am_assignments.return_value = [
        {"branch_id": "b-ogi", "name": "Ogijo"},
        {"branch_id": "b-kol", "name": "Kola"},
    ]

    token = generate_session_token("am-1", "AM_Area_1")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    res = client.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {token}"})
    assert res.status_code == 200
    uinfo = res.json()["user"]
    assert uinfo["branch"] == "Head Office"
    assert uinfo["branch"] != "Unknown"
    assert uinfo["branch_id"] == ""
    assert uinfo["org_scope"] == "AREA"
    assert uinfo["head_office_unit_name"] == "Regional Supervision"
    assert uinfo["assigned_branch_ids"] == ["b-ogi", "b-kol"]


def test_admin_dashboard_excludes_head_office_from_count_and_allows_readonly_director_auditor():
    mock_uow = _make_uow({
        "branches": [
            {"branch_id": "1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d", "name": "Head Office", "code": "HO", "is_operational": False},
            {"branch_id": "b-ogi", "name": "Ogijo", "code": "OGI", "is_operational": True},
            {"branch_id": "b-kol", "name": "Kola", "code": "KOL", "is_operational": True},
        ]
    })
    app.dependency_overrides[get_uow] = lambda: mock_uow

    for role_name in ("Director", "Auditor", "Account Manager"):
        caller = CurrentUser(
            id=f"u-{role_name.lower().replace(' ', '_')}",
            username=role_name.lower().replace(" ", "_"),
            role=role_name,
            branch="Head Office",
            branch_id="",
            org_scope="HEAD_OFFICE",
        )
        app.dependency_overrides[get_current_user] = lambda c=caller: c
        r = client.get("/api/v1/admin/dashboard/operations")
        assert r.status_code == 200, r.text
        data = r.json()
        assert data["overview"]["active_branches_count"] == 2
        assert [b["branch_name"] for b in data["branch_performance_summary"]] == ["Ogijo", "Kola"]

    hr_caller = CurrentUser(id="u-hr", username="hr1", role="HR", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    app.dependency_overrides[get_current_user] = lambda: hr_caller
    r_hr = client.get("/api/v1/admin/dashboard/operations")
    assert r_hr.status_code == 403


def test_master_cashbook_fails_closed_without_operational_branch_for_ho_user():
    mock_uow = _make_uow()
    app.dependency_overrides[get_uow] = lambda: mock_uow

    for role_name in ("Admin", "Account Manager"):
        caller = CurrentUser(
            id=f"u-{role_name.lower().replace(' ', '_')}",
            username=role_name.lower().replace(" ", "_"),
            role=role_name,
            branch="Head Office",
            branch_id="",
            org_scope="HEAD_OFFICE",
        )
        app.dependency_overrides[get_current_user] = lambda c=caller: c

        res = client.get("/api/v1/bm/cashbook/daily")
        assert res.status_code == 400
        assert "operational branch" in res.json()["detail"].lower()

        res_co_agg = client.get("/api/v1/bm/cashbook/co-aggregation")
        assert res_co_agg.status_code == 400
        assert "operational branch" in res_co_agg.json()["detail"].lower()


def test_users_api_separates_ho_units_and_enforces_hr_guard():
    hr_caller = CurrentUser(
        id="u-hr",
        username="hr1",
        role="HR",
        branch="Head Office",
        branch_id="",
        org_scope="HEAD_OFFICE",
        head_office_unit_id="10000000-0000-4000-8000-000000000005",
        head_office_unit_name="Human Resources",
        head_office_unit_code="HO-HR",
    )
    mock_uow = _make_uow({
        "branches": [
            {"branch_id": "1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d", "name": "Head Office", "code": "HO", "is_operational": False, "is_active": True},
            {"branch_id": "b-ogi", "name": "Ogijo", "code": "OGI", "is_operational": True, "is_active": True},
        ],
        "head_office_units": [
            {"unit_id": "10000000-0000-4000-8000-000000000005", "code": "HO-HR", "name": "Human Resources", "description": "HR"}
        ],
        "app_users": [],
    })
    mock_uow.users.list_head_office_units.return_value = [
        {"unit_id": "10000000-0000-4000-8000-000000000005", "code": "HO-HR", "name": "Human Resources", "description": "HR"}
    ]
    app.dependency_overrides[get_current_user] = lambda: hr_caller
    app.dependency_overrides[get_uow] = lambda: mock_uow

    with patch("api.routes.users.UserService.list_users", return_value=[]):
        res = client.get("/api/v1/users")
    assert res.status_code == 200
    body = res.json()
    assert [b["name"] for b in body["available_branches"]] == ["Ogijo"]
    assert [u["code"] for u in body["available_head_office_units"]] == ["HO-HR"]

    # HR cannot delete users permanently
    del_res = client.delete("/api/v1/users/u-co-1")
    assert del_res.status_code == 400 or del_res.status_code == 403


def test_user_service_hr_cannot_create_admin_and_promotion_clears_branch(monkeypatch):
    hr_caller = CurrentUser(id="u-hr", username="hr1", role="HR", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    res_block = UserService.create_user("bad_adm", "Rogue Admin", "Pass1234", "Admin", "", requesting_user=hr_caller)
    assert res_block["success"] is False
    assert "human resources cannot" in res_block["message"].lower()

    # Promote BM -> Area Manager clears branch_id and assigns Regional Supervision HO unit
    bm_target = SimpleNamespace(
        id="u-bm1",
        username="bm_ogi",
        full_name="BM Ogijo",
        role="Branch Manager",
        branch_name="Ogijo",
        branch_id="b-ogi",
        org_scope="BRANCH",
        head_office_unit_id=None,
        is_active=True,
    )
    updated_am = SimpleNamespace(
        id="u-bm1",
        username="bm_ogi",
        full_name="BM Ogijo",
        role="Area Manager",
        branch_name="",
        branch_id="",
        org_scope="AREA",
        head_office_unit_id="10000000-0000-4000-8000-000000000007",
        head_office_unit_name="Regional Supervision",
        head_office_unit_code="HO-OPS",
        is_active=True,
        created_at=None,
        last_login=None,
    )
    uow_mock = _make_uow({
        "roles": [{"role_id": "r-am", "name": "Area Manager"}],
        "head_office_units": [{"unit_id": "10000000-0000-4000-8000-000000000007", "is_active": True}],
        "branches": [{"branch_id": "b-ho", "name": "Head Office", "code": "HO", "is_operational": False}],
    })
    find_calls = {"n": 0}

    def _find_by_id(_uid):
        find_calls["n"] += 1
        return bm_target if find_calls["n"] == 1 else updated_am

    uow_mock.users.find_by_id.side_effect = _find_by_id
    uow_mock.users.replace_user_role.return_value = "Area Manager"

    import database.repositories.unit_of_work as uow_mod
    monkeypatch.setattr(uow_mod, "SupabaseUnitOfWork", lambda: uow_mock)

    super_caller = CurrentUser(id="u-sa", username="Master", role="Super Admin", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    res_promote = UserService.update_user_profile_admin(
        "u-bm1",
        role="Area Manager",
        clear_branch=True,
        requesting_user=super_caller,
    )
    assert res_promote["success"] is True, res_promote
    assert res_promote["security_changed"] is True

    # Inspect the payload written to app_users.update(...)
    app_users_tbl = uow_mock._table_mocks.get("app_users")
    assert app_users_tbl is not None
    app_users_tbl.update.assert_called_once()
    written_updates = app_users_tbl.update.call_args.args[0]
    assert written_updates["org_scope"] == "AREA"
    assert written_updates["branch_id"] is None
    assert written_updates["head_office_unit_id"] == "10000000-0000-4000-8000-000000000007"

    # Demoting an HO user without an operational branch must fail closed
    ho_target = SimpleNamespace(
        id="u-aud",
        username="aud1",
        full_name="Chief Auditor",
        role="Auditor",
        branch_name="",
        branch_id="",
        org_scope="HEAD_OFFICE",
        head_office_unit_id="10000000-0000-4000-8000-000000000003",
        is_active=True,
    )
    uow_mock2 = _make_uow()
    uow_mock2.users.find_by_id.return_value = ho_target
    monkeypatch.setattr(uow_mod, "SupabaseUnitOfWork", lambda: uow_mock2)

    res_demote = UserService.update_user_profile_admin(
        "u-aud",
        role="Branch Manager",
        requesting_user=super_caller,
    )
    assert res_demote["success"] is False
    assert "operational branch" in res_demote["message"].lower()


def test_auditor_and_hr_check_branch_access():
    auditor = CurrentUser(id="u-aud", username="aud1", role="Auditor", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    check_branch_access(auditor, "b-ogi", "view master cashbook")
    with pytest.raises(HTTPException) as exc_aud:
        check_branch_access(auditor, "b-ogi", "disburse loan")
    assert exc_aud.value.status_code == 403

    hr = CurrentUser(id="u-hr", username="hr1", role="HR", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    check_branch_access(hr, "b-ogi", "manage staff user")
    with pytest.raises(HTTPException) as exc_hr:
        check_branch_access(hr, "b-ogi", "disburse loan")
    assert exc_hr.value.status_code == 403

    acct = CurrentUser(id="u-acct", username="acct1", role="Account Manager", branch="Head Office", branch_id="", org_scope="HEAD_OFFICE")
    check_branch_access(acct, "b-ogi", "view master cashbook")
    check_branch_access(acct, "b-ogi", "record branch bank deposit")
    for blocked_act in ("disburse loan", "manage staff user"):
        with pytest.raises(HTTPException) as exc_acct:
            check_branch_access(acct, "b-ogi", blocked_act)
        assert exc_acct.value.status_code == 403


def test_upsert_catalog_item_writes_price_audit_without_ho_branch_lookup():
    uow = MagicMock()
    written_tables = []

    def _tbl(name):
        t = _make_chain_mock(
            [{"item_id": "item-1", "sku_code": "SKU-001", "category": "Generators", "item_name": "Gen 3kVA"}]
            if name == "asset_catalog_items"
            else []
        )

        def _insert(payload):
            written_tables.append((name, payload))
            return t

        t.insert.side_effect = _insert
        return t

    uow.client.table.side_effect = _tbl
    res = AssetInventoryService.upsert_catalog_item(
        uow=uow,
        item_id="item-1",
        sku_code="SKU-001",
        category="Generators",
        item_name="Gen 3kVA",
        cash_and_carry_price=250000.0,
        unit_cost_price=200000.0,
        performed_by="procurement",
    )
    assert res["success"] is True
    audit_writes = [(tbl, pl) for tbl, pl in written_tables if tbl == "asset_catalog_price_audit"]
    mov_writes = [(tbl, pl) for tbl, pl in written_tables if tbl == "asset_stock_movements"]
    assert len(audit_writes) == 1
    assert audit_writes[0][1]["head_office_unit_id"] == get_default_ho_unit("Procurement Officer")["unit_id"]
    assert len(mov_writes) == 0
