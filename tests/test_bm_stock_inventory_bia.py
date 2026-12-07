"""
Comprehensive Offline Regression, Lifecycle, & RBAC Suite for BIA-BM-STOCK-001 (Rev 3):
Branch-Level Stock Inventory, HO Central Warehouse, Dispatch/Transfer Workflows,
Mandatory Stock Picking, Server-Side Cost Masking, Monthly Stock Report & Exports.
"""
from __future__ import annotations

from datetime import date, datetime, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock, patch
import uuid

from fastapi.testclient import TestClient
import pytest

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser
from services.asset_inventory_service import AssetInventoryService
from services.rate_limiter import get_financial_rate_limiter

client = TestClient(app)


@pytest.fixture(autouse=True)
def _clear_overrides():
    get_financial_rate_limiter()._requests.clear()
    yield
    app.dependency_overrides.clear()


_SENSITIVE_COST_KEYS = {
    "unit_cost_price",
    "unit_cost_snapshot",
    "cost_value",
    "inventory_cost_value",
    "total_inventory_cost_value",
    "has_cost_price",
    "retail_margin_amount",
    "retail_margin_pct",
    "easy_buy_60d_total_profit",
    "easy_buy_120d_total_profit",
    "supplier_name",
}


def _assert_no_cost_keys(obj, path="root"):
    if isinstance(obj, list):
        for idx, item in enumerate(obj):
            _assert_no_cost_keys(item, f"{path}[{idx}]")
    elif isinstance(obj, dict):
        leaked = _SENSITIVE_COST_KEYS & set(obj.keys())
        assert not leaked, f"Leaked sensitive wholesale keys {leaked} at {path}"
        for k, v in obj.items():
            _assert_no_cost_keys(v, f"{path}.{k}")


class _FakeQuery:
    """In-memory chainable query builder supporting select/insert/update/upsert/delete + filters."""

    def __init__(self, table_name: str, store: dict, recorded_updates: list):
        self._table_name = table_name
        self._store = store
        self._recorded_updates = recorded_updates
        self._filters = []
        self._op = "select"
        self._payload = None
        self._on_conflict = None
        self._order_by = []
        self._limit = None
        self._range = None

    def _rows(self):
        return self._store.setdefault(self._table_name, [])

    def select(self, *_args, **_kwargs):
        self._op = "select"
        return self

    def insert(self, payload):
        self._op = "insert"
        self._payload = payload
        return self

    def update(self, payload):
        self._op = "update"
        self._payload = dict(payload)
        return self

    def upsert(self, payload, on_conflict=None):
        self._op = "upsert"
        self._payload = payload
        self._on_conflict = on_conflict
        return self

    def delete(self):
        self._op = "delete"
        return self

    def eq(self, col, val):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col, val):
        self._filters.append(("neq", col, val))
        return self

    def gt(self, col, val):
        self._filters.append(("gt", col, val))
        return self

    def gte(self, col, val):
        self._filters.append(("gte", col, val))
        return self

    def lt(self, col, val):
        self._filters.append(("lt", col, val))
        return self

    def lte(self, col, val):
        self._filters.append(("lte", col, val))
        return self

    def in_(self, col, vals):
        self._filters.append(("in_", col, set(vals or [])))
        return self

    def is_(self, col, val):
        self._filters.append(("is_", col, val))
        return self

    def ilike(self, col, val):
        self._filters.append(("ilike", col, str(val or "").lower()))
        return self

    def order(self, col, desc=False, **_kwargs):
        self._order_by.append((col, bool(desc)))
        return self

    def limit(self, n, **_kwargs):
        self._limit = int(n)
        return self

    def range(self, start, end):
        self._range = (int(start), int(end))
        return self

    def _matches(self, row: dict) -> bool:
        for kind, col, val in self._filters:
            rv = row.get(col)
            if kind == "eq":
                if rv != val:
                    return False
            elif kind == "neq":
                if rv == val:
                    return False
            elif kind == "gt":
                if rv is None or rv <= val:
                    return False
            elif kind == "gte":
                if rv is None or rv < val:
                    return False
            elif kind == "lt":
                if rv is None or rv >= val:
                    return False
            elif kind == "lte":
                if rv is None or rv > val:
                    return False
            elif kind == "in_":
                if rv not in val:
                    return False
            elif kind == "is_":
                if str(val).lower() == "null" and rv is not None:
                    return False
            elif kind == "ilike":
                if str(rv or "").lower() != val:
                    return False
        return True

    def _enrich_new_row(self, row: dict) -> dict:
        out = dict(row)
        now_iso = datetime.now(timezone.utc).isoformat()
        if "created_at" not in out:
            out["created_at"] = now_iso
        if self._table_name == "branch_asset_inventory" and not out.get("inventory_id"):
            out["inventory_id"] = str(uuid.uuid4())
        if self._table_name == "ho_warehouse_inventory" and not out.get("warehouse_inventory_id"):
            out["warehouse_inventory_id"] = str(uuid.uuid4())
        if self._table_name == "asset_stock_movements" and not out.get("movement_id"):
            out["movement_id"] = str(uuid.uuid4())
        if self._table_name == "branch_monthly_stock_reports" and not out.get("report_id"):
            out["report_id"] = str(uuid.uuid4())
        return out

    def execute(self):
        rows = self._rows()
        if self._op == "insert":
            raw_items = list(self._payload) if isinstance(self._payload, list) else [self._payload]
            items = [self._enrich_new_row(r) for r in raw_items]
            rows.extend(items)
            return MagicMock(data=items)

        if self._op == "upsert":
            raw_items = list(self._payload) if isinstance(self._payload, list) else [self._payload]
            conflict_cols = [c.strip() for c in str(self._on_conflict or "").split(",") if c.strip()]
            out_items = []
            for r in raw_items:
                found = None
                if conflict_cols:
                    for ex in rows:
                        if all(ex.get(c) == r.get(c) for c in conflict_cols):
                            found = ex
                            break
                if found is not None:
                    found.update(r)
                    out_items.append(found)
                else:
                    nr = self._enrich_new_row(r)
                    rows.append(nr)
                    out_items.append(nr)
            return MagicMock(data=out_items)

        matched = [r for r in rows if self._matches(r)]
        if self._op == "update":
            self._recorded_updates.append((self._table_name, dict(self._payload), len(matched)))
            for r in matched:
                r.update(self._payload)
            return MagicMock(data=matched)

        if self._op == "delete":
            self._store[self._table_name] = [r for r in rows if r not in matched]
            return MagicMock(data=matched)

        # select
        for col, desc in reversed(self._order_by):
            matched.sort(key=lambda r: str(r.get(col) or ""), reverse=desc)
        if self._range is not None:
            start, end = self._range
            matched = matched[start : end + 1]
        elif self._limit is not None:
            matched = matched[: self._limit]
        return MagicMock(data=matched)


def _make_fake_uow(seed=None, am_assignments=None):
    store = {tbl: [dict(r) for r in rows] for tbl, rows in (seed or {}).items()}
    recorded_updates = []
    am_map = am_assignments if am_assignments is not None else {"am-1": [{"branch_id": "br-ogi", "name": "Ogijo"}]}

    uow = MagicMock()
    uow._store = store
    uow._recorded_updates = recorded_updates
    uow.client.table.side_effect = lambda name: _FakeQuery(name, store, recorded_updates)

    def _rpc(fn_name, params=None):
        res = MagicMock()
        if fn_name == "atomic_execute_operations":
            for op in (params or {}).get("p_operations") or []:
                tbl = op.get("table")
                action = op.get("action")
                rec = op.get("record") or {}
                if action == "insert" and tbl:
                    _FakeQuery(tbl, store, recorded_updates).insert(rec).execute()
                elif action == "update" and tbl:
                    q = _FakeQuery(tbl, store, recorded_updates).update(rec)
                    for k, v in (op.get("match") or {}).items():
                        q.eq(k, v)
                    q.execute()
        res.execute.return_value = MagicMock(data={"success": True})
        return res

    uow.client.rpc.side_effect = _rpc
    uow.users.load_am_assignments.side_effect = lambda uid: list(am_map.get(uid, []))
    uow.users.find_by_id.side_effect = lambda uid: None
    return uow


def _seed_stock_db():
    now_iso = datetime.now(timezone.utc).isoformat()
    return {
        "branches": [
            {"branch_id": "br-ogi", "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True},
            {"branch_id": "br-ibd", "name": "Ibadan", "code": "IBD", "is_active": True, "is_operational": True},
            {"branch_id": "br-kol", "name": "Kola", "code": "KOL", "is_active": True, "is_operational": True},
        ],
        "head_office_units": [
            {
                "unit_id": "10000000-0000-4000-8000-000000000004",
                "code": "HO-PROC",
                "name": "Procurement & Assets",
                "is_active": True,
            }
        ],
        "app_users": [
            {"id": "bm-ogi", "username": "bm_ogi", "full_name": "BM Ogijo", "branch_id": "br-ogi", "is_active": True, "is_deleted": False},
            {"id": "bm-ibd", "username": "bm_ibd", "full_name": "BM Ibadan", "branch_id": "br-ibd", "is_active": True, "is_deleted": False},
        ],
        "asset_catalog_items": [
            {
                "item_id": "item-phn",
                "sku_code": "PHN-001",
                "category": "PHONES",
                "item_name": "=CMD|Samsung A06",
                "unit_cost_price": 100000.0,
                "cash_and_carry_price": 135000.0,
                "easy_buy_60d_price": 150000.0,
                "easy_buy_120d_price": 165000.0,
                "supplier_name": "Acme Distributors",
                "is_custom_price_allowed": False,
                "in_master_pdf": True,
                "is_active": True,
            },
            {
                "item_id": "item-tv",
                "sku_code": "TV-032",
                "category": "APPLIANCES",
                "item_name": "Hisense 32in LED",
                "unit_cost_price": 150000.0,
                "cash_and_carry_price": 195000.0,
                "easy_buy_60d_price": 215000.0,
                "easy_buy_120d_price": 235000.0,
                "supplier_name": "Vision Trade Ltd",
                "is_custom_price_allowed": False,
                "in_master_pdf": True,
                "is_active": True,
            },
        ],
        "ho_warehouse_inventory": [
            {
                "warehouse_inventory_id": "ho-inv-1",
                "head_office_unit_id": "10000000-0000-4000-8000-000000000004",
                "item_id": "item-phn",
                "quantity_on_hand": 25,
                "quantity_in_transit_out": 0,
                "reorder_level": 5,
                "updated_at": now_iso,
            }
        ],
        "branch_asset_inventory": [
            {
                "inventory_id": "inv-ogi-phn",
                "branch_id": "br-ogi",
                "item_id": "item-phn",
                "quantity_on_hand": 10,
                "quantity_reserved": 2,
                "quantity_pending_transfer": 0,
                "quantity_in_transit_out": 0,
                "reorder_level": 4,
                "branch_item_alias": None,
                "updated_at": now_iso,
            },
            {
                "inventory_id": "inv-ibd-phn",
                "branch_id": "br-ibd",
                "item_id": "item-phn",
                "quantity_on_hand": 2,
                "quantity_reserved": 0,
                "quantity_pending_transfer": 0,
                "quantity_in_transit_out": 0,
                "reorder_level": 5,
                "branch_item_alias": None,
                "updated_at": now_iso,
            },
        ],
        "asset_stock_movements": [
            {
                "movement_id": "mov-init-1",
                "branch_id": "br-ogi",
                "location_type": "BRANCH",
                "item_id": "item-phn",
                "movement_type": "HO_DISPATCH_IN",
                "quantity_delta": 10,
                "reserved_delta": 0,
                "balance_after": 10,
                "unit_cost_price": 100000.0,
                "unit_cash_price": 135000.0,
                "unit_selling_price": 135000.0,
                "reference_code": "DSP-INIT-01",
                "performed_by": "proc_ho",
                "remarks": "Initial HO dispatch",
                "created_at": now_iso,
            }
        ],
        "stock_dispatches": [],
        "stock_dispatch_lines": [],
        "stock_restock_requisitions": [],
        "stock_restock_requisition_lines": [],
        "stock_adjustment_requests": [],
        "branch_monthly_stock_reports": [],
        "loans": [],
        "audit_logs": [],
        "clients": [],
    }


def _user(
    role: str,
    uid: str = "user-1",
    branch_id: str | None = "br-ogi",
    branch: str = "Ogijo",
) -> CurrentUser:
    is_ho = role not in ("Branch Manager", "BM", "Credit Officer", "CO")
    return CurrentUser(
        id=uid,
        username=uid,
        full_name=f"{role} User",
        role=role,
        branch=branch,
        branch_id=branch_id,
        org_scope="HEAD_OFFICE" if is_ho else "BRANCH",
    )


def _use(uow, user: CurrentUser):
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: user


# ---------------------------------------------------------------------------
# 1. 10-Role RBAC Matrix & No Local Branch Purchases
# ---------------------------------------------------------------------------


def test_rbac_matrix_stock_inventory_and_ho_approvals():
    uow = _make_fake_uow(_seed_stock_db())

    # Blocked roles: Credit Officer & HR
    for denied_role in ("Credit Officer", "HR"):
        _use(uow, _user(denied_role, uid=f"u-{denied_role}", branch_id="br-ogi"))
        r = client.get("/api/v1/bm/stock/overview")
        assert r.status_code == 403, f"{denied_role} must be denied on GET /overview"
        r_post = client.post(
            "/api/v1/bm/stock/requisitions",
            json={"priority": "NORMAL", "reason": "Unauthorized", "items": [{"item_id": "item-phn", "quantity_requested": 1}]},
        )
        assert r_post.status_code == 403

    # Read-only oversight roles: Auditor, Director, Account Manager
    for ro_role in ("Auditor", "Director", "Account Manager"):
        _use(uow, _user(ro_role, uid=f"u-{ro_role}", branch_id=None, branch="Head Office"))
        r_ov = client.get("/api/v1/bm/stock/overview?branch_id=br-ogi")
        assert r_ov.status_code == 200
        assert r_ov.json()["permissions"]["is_read_only"] is True
        assert r_ov.json()["permissions"]["can_branch_write"] is False

        assert client.patch("/api/v1/bm/stock/reorder-level", json={"branch_id": "br-ogi", "item_id": "item-phn", "reorder_level": 3}).status_code == 403
        assert client.post("/api/v1/bm/stock/transfers/request", json={"source_branch_id": "br-ogi", "destination_branch_id": "br-ibd", "notes": "Read only test", "items": [{"item_id": "item-phn", "quantity": 1}]}).status_code == 403
        assert client.post("/api/v1/bm/stock/requisitions", json={"branch_id": "br-ogi", "priority": "NORMAL", "reason": "Need restock", "items": [{"item_id": "item-phn", "quantity_requested": 1}]}).status_code == 403
        assert client.post("/api/v1/bm/stock/adjustments", json={"branch_id": "br-ogi", "item_id": "item-phn", "request_type": "DAMAGE_WRITE_OFF", "counted_quantity": 9, "reason": "Screen cracked"}).status_code == 403
        assert client.post("/api/v1/bm/stock/monthly-report/submit", json={"branch_id": "br-ogi", "year": 2026, "month": 12}).status_code == 403

    # Area Manager: supervised branch ok, unsupervised 403, unassigned fail-closed empty, writes 403
    _use(uow, _user("Area Manager", uid="am-1", branch_id=None, branch="Head Office"))
    assert client.get("/api/v1/bm/stock/overview?branch_id=br-ogi").status_code == 200
    assert client.get("/api/v1/bm/stock/overview?branch_id=br-kol").status_code == 403
    assert client.patch("/api/v1/bm/stock/reorder-level", json={"branch_id": "br-ogi", "item_id": "item-phn", "reorder_level": 3}).status_code == 403

    _use(uow, _user("Area Manager", uid="am-unassigned", branch_id=None, branch="Head Office"))
    r_am_empty = client.get("/api/v1/bm/stock/overview")
    assert r_am_empty.status_code == 200
    assert r_am_empty.json()["branch_id"] is None
    assert r_am_empty.json()["items"] == []

    # Branch Manager: cross-branch 403, HO approval routes 403, auto_dispatch bypass 403
    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    assert client.get("/api/v1/bm/stock/overview?branch_id=br-ibd").status_code == 403
    assert client.patch("/api/v1/bm/stock/reorder-level", json={"branch_id": "br-ibd", "item_id": "item-phn", "reorder_level": 2}).status_code == 403
    assert client.post("/api/v1/bm/stock/transfers/request", json={"destination_branch_id": "br-ibd", "notes": "Bypass test", "auto_dispatch": True, "items": [{"item_id": "item-phn", "quantity": 1}]}).status_code == 403
    assert client.post("/api/v1/procurement/transfers/nonexistent/review", json={"decision": "APPROVE_AND_DISPATCH"}).status_code == 403
    assert client.post("/api/v1/procurement/requisitions/nonexistent/review", json={"decision": "APPROVE"}).status_code == 403
    assert client.post("/api/v1/procurement/adjustments/nonexistent/review", json={"decision": "APPROVE"}).status_code == 403
    assert client.post("/api/v1/procurement/monthly-reports/nonexistent/review", json={"decision": "VERIFY"}).status_code == 403

    # Regular Admin: allowed operational branch mutation, 403 on HO approval/dispatch routes and auto_dispatch
    _use(uow, _user("Admin", uid="admin-reg", branch_id=None, branch="Head Office"))
    r_adm = client.patch("/api/v1/bm/stock/reorder-level", json={"branch_id": "br-ogi", "item_id": "item-phn", "reorder_level": 5})
    assert r_adm.status_code == 200
    assert client.post("/api/v1/bm/stock/transfers/request", json={"source_branch_id": "br-ogi", "destination_branch_id": "br-ibd", "notes": "Admin auto test", "auto_dispatch": True, "items": [{"item_id": "item-phn", "quantity": 1}]}).status_code == 403
    assert client.post("/api/v1/procurement/dispatches/ho-send", json={"destination_branch_id": "br-ogi", "items": [{"item_id": "item-phn", "quantity": 1}]}).status_code == 403
    assert client.post("/api/v1/procurement/transfers/nonexistent/review", json={"decision": "APPROVE_AND_DISPATCH"}).status_code == 403

    # No direct local branch stock purchase endpoint exists on /api/v1/bm/stock/*
    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    for banned_path in ("/api/v1/bm/stock/receive-stock", "/api/v1/bm/stock/purchase"):
        assert client.post(banned_path, json={}).status_code in (404, 405)


# ---------------------------------------------------------------------------
# 2. Server-Side Cost Masking (BM, AM, CO stripped; Procurement sees cost)
# ---------------------------------------------------------------------------


def test_server_side_cost_masking_across_stock_and_catalog():
    now_dt = datetime.now(timezone.utc)
    uow = _make_fake_uow(_seed_stock_db())

    for masked_role, uid, bid in (
        ("Branch Manager", "bm-ogi", "br-ogi"),
        ("Area Manager", "am-1", None),
    ):
        _use(uow, _user(masked_role, uid=uid, branch_id=bid))
        _assert_no_cost_keys(client.get("/api/v1/bm/stock/overview?branch_id=br-ogi").json(), f"{masked_role}.overview")
        _assert_no_cost_keys(
            client.get(f"/api/v1/bm/stock/monthly-report?branch_id=br-ogi&year={now_dt.year}&month={now_dt.month}").json(),
            f"{masked_role}.monthly",
        )
        _assert_no_cost_keys(client.get("/api/v1/bm/stock/movements?branch_id=br-ogi").json(), f"{masked_role}.movements")
        _assert_no_cost_keys(client.get("/api/v1/co/origination/asset-catalog?branch_id=br-ogi").json(), f"{masked_role}.catalog")

    _use(uow, _user("Credit Officer", uid="co-1", branch_id="br-ogi", branch="Ogijo"))
    co_cat = client.get("/api/v1/co/origination/asset-catalog").json()
    _assert_no_cost_keys(co_cat, "CO.catalog")
    assert co_cat["items"][0]["cash_and_carry_price"] == 135000.0

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    proc_ov = client.get("/api/v1/bm/stock/overview?branch_id=br-ogi").json()
    assert proc_ov["permissions"]["can_see_cost"] is True
    assert proc_ov["items"][0]["unit_cost_price"] == 100000.0
    assert proc_ov["summary"]["total_inventory_cost_value"] == 1000000.0


# ---------------------------------------------------------------------------
# 3. Mandatory Live Stock Picking & Blocking Raw Asset Sales
# ---------------------------------------------------------------------------


def test_mandatory_live_stock_picking_and_block_raw_collection_asset_sales():
    uow = _make_fake_uow(_seed_stock_db())
    uow._store["clients"].append(
        {
            "client_id": "cli-ogi-1",
            "client_code": "OGI-001",
            "name": "Amina Trader",
            "branch_id": "br-ogi",
            "group_id": None,
            "officer_id": "co-1",
            "status": "Registered",
        }
    )
    uow.clients.find_by_id.side_effect = lambda cid: SimpleNamespace(
        client_id="cli-ogi-1",
        client_code="OGI-001",
        name="Amina Trader",
        branch_id="br-ogi",
        group_id=None,
        officer_id="co-1",
        status="Registered",
        savings_balance=50000.0,
    ) if cid == "cli-ogi-1" else None
    uow.settings.get_all.return_value = {}

    _use(uow, _user("Credit Officer", uid="co-1", branch_id="br-ogi", branch="Ogijo"))
    with patch("services.business_date_service.BusinessDateService.get_business_date", return_value=date.today()), patch(
        "services.business_date_service.BusinessDateService.get_branch_closures", return_value=[]
    ), patch("services.business_date_service.BusinessDateService.expand_closure_dates", return_value=set()):
        # Asset loan without selected_assets -> 400 fail-closed
        r_no_pick = client.post(
            "/api/v1/co/origination/apply",
            json={
                "client_id": "cli-ogi-1",
                "product_category": "Asset",
                "product_type": "Easy Buy 60 Days",
                "requested_amount": 150000.0,
                "cash_downpayment": 30000.0,
            },
        )
        assert r_no_pick.status_code == 400
        assert "live branch stock" in r_no_pick.json()["detail"].lower()

        # Asset loan with unstocked SKU -> 400 fail-closed
        r_zero_stock = client.post(
            "/api/v1/co/origination/apply",
            json={
                "client_id": "cli-ogi-1",
                "product_category": "Asset",
                "product_type": "Easy Buy 60 Days",
                "requested_amount": 215000.0,
                "cash_downpayment": 40000.0,
                "selected_assets": [{"item_id": "item-tv", "quantity": 1}],
            },
        )
        assert r_zero_stock.status_code == 400
        assert "available" in r_zero_stock.json()["detail"].lower()

    # Disbursement fail-closed: HTTP /disburse blocks legacy Asset loan without picked stock,
    # and AssetInventoryService.commit_disbursed_stock fails closed if physical stock is missing
    uow._store["loans"].append(
        {
            "loan_id": "loan-fail-1",
            "client_id": "cli-ogi-1",
            "product_id": "prod-asset-1",
            "branch_id": "br-ogi",
            "product_category": "Asset",
            "product_type": "Easy Buy 60 Days",
            "loan_amount": 150000.0,
            "active_credit": 150000.0,
            "expected_installment": 15000.0,
            "status": "Pending",
            "officer_id": "co-1",
            "extra_fields": {},
            "clients": {"name": "Amina Trader", "group_id": None},
            "branches": {"name": "Ogijo"},
            "loan_products": {"name": "Easy Buy 60 Days"},
        }
    )
    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    with patch("services.business_date_service.BusinessDateService.get_branch_closures", return_value=[]), patch(
        "services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")
    ), patch("services.business_date_service.BusinessDateService.expand_closure_dates", return_value=set()):
        r_disb_no_pick = client.post(
            "/api/v1/co/origination/disburse",
            json={"loan_id": "loan-fail-1", "disbursement_date": date.today().isoformat()},
        )
        assert r_disb_no_pick.status_code == 400
        assert "pick" in r_disb_no_pick.json()["detail"].lower() or "asset" in r_disb_no_pick.json()["detail"].lower()

    with pytest.raises(ValueError):
        AssetInventoryService.commit_disbursed_stock(
            uow,
            loan_id="loan-fail-1",
            branch_id="br-ogi",
            extra_fields={"asset_items": [{"item_id": "item-tv", "sku_code": "TV-032", "item_name": "Hisense 32in LED", "quantity": 1}]},
            performed_by="bm_ogi",
            fail_closed=True,
        )

    # Batch collection rejects raw unlinked cash_and_carry > 0 and asset_credit_sales > 0
    _use(uow, _user("Credit Officer", uid="co-1", branch_id="br-ogi", branch="Ogijo"))
    with patch("api.routes.co.collections._resolve_target_date", return_value=date(2026, 12, 7)), patch(
        "services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 7)
    ), patch(
        "services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")
    ), patch(
        "services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "NEW"}
    ):
        r_raw_cc = client.post(
            "/api/v1/co/collections/batch-submit",
            json={
                "group_name": "Individual",
                "idempotency_key": f"idem-{uuid.uuid4()}",
                "collections": [
                    {
                        "client_id": "cli-ogi-1",
                        "client_name": "Amina Trader",
                        "cash_and_carry": 135000.0,
                    }
                ],
            },
        )
        assert r_raw_cc.status_code == 400
        assert "origination" in r_raw_cc.json()["detail"].lower()

        get_financial_rate_limiter()._requests.clear()
        r_raw_ac = client.post(
            "/api/v1/co/collections/batch-submit",
            json={
                "group_name": "Individual",
                "idempotency_key": f"idem-{uuid.uuid4()}",
                "collections": [
                    {
                        "client_id": "cli-ogi-1",
                        "client_name": "Amina Trader",
                        "asset_credit_sales": 150000.0,
                    }
                ],
            },
        )
        assert r_raw_ac.status_code == 400
        assert "origination" in r_raw_ac.json()["detail"].lower()


# ---------------------------------------------------------------------------
# 4. HO Central Warehouse Receipt, WAC, HO Dispatch & Receipt / Variance / Return
# ---------------------------------------------------------------------------


def test_ho_warehouse_receipt_wac_and_dispatch_lifecycle():
    uow = _make_fake_uow(_seed_stock_db())
    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))

    # Receive 10 units of item-phn @ N110,000 into HO_WAREHOUSE
    # Existing qty across HO (25) + Ogijo (10) + Ibadan (2) = 37 @ N100,000 -> new WAC = (37*100000 + 10*110000)/47 = 102127.66
    r_grn = client.post(
        "/api/v1/procurement/receive-stock",
        json={
            "destination_type": "HO_WAREHOUSE",
            "reference_code": "GRN-HO-001",
            "supplier_name": "Samsung Nigeria",
            "items": [{"item_id": "item-phn", "quantity_received": 10, "unit_cost_price": 110000.0}],
        },
    )
    assert r_grn.status_code == 200
    grn_data = r_grn.json()
    assert grn_data["destination_type"] == "HO_WAREHOUSE"

    ho_view = client.get("/api/v1/procurement/ho-warehouse?in_stock_only=true").json()
    phn_ho = next(x for x in ho_view["items"] if x["item_id"] == "item-phn")
    assert phn_ho["quantity_on_hand"] == 35
    assert abs(phn_ho["unit_cost_price"] - 102127.66) < 0.05

    ho_movs = [m for m in uow._store["asset_stock_movements"] if m.get("movement_type") == "HO_RECEIPT"]
    assert len(ho_movs) == 1
    assert ho_movs[0]["branch_id"] is None
    assert ho_movs[0]["location_type"] == "HO_WAREHOUSE"

    r_rl = client.patch("/api/v1/procurement/ho-warehouse/reorder-level", json={"item_id": "item-phn", "reorder_level": 40})
    assert r_rl.status_code == 200
    assert r_rl.json()["reorder_level"] == 40

    # HO Dispatch 5 units -> Ibadan (full confirm), 4 units -> Ibadan (variance: 3 ok + 1 damaged), 3 units -> Ibadan (return)
    d1 = client.post(
        "/api/v1/procurement/dispatches/ho-send",
        json={
            "destination_branch_id": "br-ibd",
            "courier_info": "ABC Logistics",
            "items": [{"item_id": "item-phn", "quantity": 5, "serial_or_warranty_note": "IMEI-101..105"}],
        },
    ).json()
    assert d1["status"] == "IN_TRANSIT"
    assert d1["waybill_code"].startswith("DSP-")

    d2 = client.post(
        "/api/v1/procurement/dispatches/ho-send",
        json={"destination_branch_id": "br-ibd", "items": [{"item_id": "item-phn", "quantity": 4}]},
    ).json()
    d3 = client.post(
        "/api/v1/procurement/dispatches/ho-send",
        json={"destination_branch_id": "br-ibd", "items": [{"item_id": "item-phn", "quantity": 3}]},
    ).json()

    # HO OH: 35 - (5+4+3) = 23, in_transit_out = 12
    phn_ho_mid = next(x for x in client.get("/api/v1/procurement/ho-warehouse").json()["items"] if x["item_id"] == "item-phn")
    assert phn_ho_mid["quantity_on_hand"] == 23
    assert phn_ho_mid["quantity_in_transit_out"] == 12

    # Switch to BM Ibadan to confirm d1 (full), d2 (variance), d3 (return)
    _use(uow, _user("Branch Manager", uid="bm-ibd", branch_id="br-ibd", branch="Ibadan"))
    c1 = client.post(f"/api/v1/bm/stock/dispatches/{d1['dispatch_id']}/confirm", json={"action": "CONFIRM"}).json()
    assert c1["status"] == "RECEIVED"

    c2 = client.post(
        f"/api/v1/bm/stock/dispatches/{d2['dispatch_id']}/confirm",
        json={
            "action": "CONFIRM",
            "lines": [
                {
                    "item_id": "item-phn",
                    "quantity_received": 3,
                    "quantity_shortage": 0,
                    "quantity_damaged": 1,
                    "variance_reason": "Cracked display on arrival",
                }
            ],
        },
    ).json()
    assert c2["status"] == "RECEIVED_WITH_VARIANCE"

    c3 = client.post(
        f"/api/v1/bm/stock/dispatches/{d3['dispatch_id']}/confirm",
        json={"action": "RETURN", "receipt_notes": "Wrong model delivered"},
    ).json()
    assert c3["status"] == "RETURNED"

    # Ibadan started with 2 -> +5 +3 = 10; HO on_hand 23 + 3 returned = 26, transit = 0
    ibd_ov = client.get("/api/v1/bm/stock/overview").json()
    assert next(i for i in ibd_ov["items"] if i["item_id"] == "item-phn")["quantity_on_hand"] == 10

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    phn_ho_end = next(x for x in client.get("/api/v1/procurement/ho-warehouse").json()["items"] if x["item_id"] == "item-phn")
    assert phn_ho_end["quantity_on_hand"] == 26
    assert phn_ho_end["quantity_in_transit_out"] == 0


# ---------------------------------------------------------------------------
# 5. HO-Approved Inter-Branch Transfer Workflow
# ---------------------------------------------------------------------------


def test_inter_branch_transfer_ho_approval_cancel_reject_and_confirm():
    uow = _make_fake_uow(_seed_stock_db())

    # Ogijo has 10 on hand, 2 reserved => 8 available
    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))

    # Request 3 -> cancel releases pending hold
    t_cancel = client.post(
        "/api/v1/bm/stock/transfers/request",
        json={"destination_branch_id": "br-ibd", "notes": "Send spare phones", "items": [{"item_id": "item-phn", "quantity": 3}]},
    ).json()
    assert t_cancel["status"] == "PENDING_HO_APPROVAL"
    ov_mid = client.get("/api/v1/bm/stock/overview").json()["items"][0]
    assert ov_mid["quantity_pending_transfer"] == 3
    assert ov_mid["quantity_available"] == 5

    assert client.post(f"/api/v1/bm/stock/dispatches/{t_cancel['dispatch_id']}/cancel").json()["status"] == "CANCELLED"
    assert client.get("/api/v1/bm/stock/overview").json()["items"][0]["quantity_pending_transfer"] == 0

    # Request 2 -> HO rejects -> releases pending hold
    t_rej = client.post(
        "/api/v1/bm/stock/transfers/request",
        json={"destination_branch_id": "br-ibd", "notes": "Transfer batch B", "items": [{"item_id": "item-phn", "quantity": 2}]},
    ).json()
    # Request 4 -> HO approves & dispatches -> destination BM Ibadan confirms
    t_ok = client.post(
        "/api/v1/bm/stock/transfers/request",
        json={"destination_branch_id": "br-ibd", "notes": "Transfer batch C", "items": [{"item_id": "item-phn", "quantity": 4}]},
    ).json()

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    assert client.post(f"/api/v1/procurement/transfers/{t_rej['dispatch_id']}/review", json={"decision": "REJECT", "approval_notes": "Keep stock in Ogijo"}).json()["status"] == "REJECTED_BY_HO"

    # Check list_dispatches exposes live source_available and destination_available
    proc_dispatches = client.get("/api/v1/procurement/dispatches").json()["items"]
    t_ok_row = next(d for d in proc_dispatches if d["dispatch_id"] == t_ok["dispatch_id"])
    assert "source_available" in t_ok_row["lines"][0]
    assert "destination_available" in t_ok_row["lines"][0]

    r_app = client.post(
        f"/api/v1/procurement/transfers/{t_ok['dispatch_id']}/review",
        json={"decision": "APPROVE_AND_DISPATCH", "courier_info": "Rider Ben"},
    ).json()
    assert r_app["status"] == "IN_TRANSIT"

    # Ogijo on hand dropped 10 -> 6, in_transit_out = 4, pending_transfer = 0
    ogi_inv = next(x for x in uow._store["branch_asset_inventory"] if x["branch_id"] == "br-ogi")
    assert ogi_inv["quantity_on_hand"] == 6
    assert ogi_inv["quantity_in_transit_out"] == 4
    assert ogi_inv["quantity_pending_transfer"] == 0

    # BM Ibadan confirms receipt
    _use(uow, _user("Branch Manager", uid="bm-ibd", branch_id="br-ibd", branch="Ibadan"))
    assert client.post(f"/api/v1/bm/stock/dispatches/{t_ok['dispatch_id']}/confirm", json={"action": "CONFIRM"}).json()["status"] == "RECEIVED"
    ibd_inv = next(x for x in uow._store["branch_asset_inventory"] if x["branch_id"] == "br-ibd")
    assert ibd_inv["quantity_on_hand"] == 6
    assert next(x for x in uow._store["branch_asset_inventory"] if x["branch_id"] == "br-ogi")["quantity_in_transit_out"] == 0

    # HO direct inter-branch transfer goes straight to IN_TRANSIT
    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    t_direct = client.post(
        "/api/v1/procurement/transfers/ho-send",
        json={"source_branch_id": "br-ibd", "destination_branch_id": "br-kol", "notes": "HO rebalance", "items": [{"item_id": "item-phn", "quantity": 1}]},
    ).json()
    assert t_direct["status"] == "IN_TRANSIT"


# ---------------------------------------------------------------------------
# 6. Reorder Level, Restock Requisitions & Four-Eyes Adjustments
# ---------------------------------------------------------------------------


def test_reorder_requisitions_and_four_eyes_adjustments():
    uow = _make_fake_uow(_seed_stock_db())

    # Ibadan has 2 <= reorder_level 5 -> low stock
    _use(uow, _user("Branch Manager", uid="bm-ibd", branch_id="br-ibd", branch="Ibadan"))
    assert client.get("/api/v1/bm/stock/overview").json()["summary"]["low_stock_skus"] >= 1
    client.patch("/api/v1/bm/stock/reorder-level", json={"item_id": "item-phn", "reorder_level": 1})
    assert client.get("/api/v1/bm/stock/overview").json()["items"][0]["is_low_stock"] is False

    # Requisition create -> cancel & create -> approve -> partial -> fulfilled
    req_c_list = client.post("/api/v1/bm/stock/requisitions", json={"priority": "LOW", "reason": "Mistake", "items": [{"item_id": "item-phn", "quantity_requested": 2}]}).json()["items"]
    req_c = next(r for r in req_c_list if r["reason"] == "Mistake")
    assert client.post(f"/api/v1/bm/stock/requisitions/{req_c['requisition_id']}/cancel").json()["status"] == "CANCELLED"

    req_1_list = client.post(
        "/api/v1/bm/stock/requisitions",
        json={"priority": "URGENT", "reason": "Weekly restock needed", "items": [{"item_id": "item-phn", "quantity_requested": 6}]},
    ).json()["items"]
    req_1 = next(r for r in req_1_list if r["reason"] == "Weekly restock needed")

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    assert client.post(f"/api/v1/procurement/requisitions/{req_1['requisition_id']}/review", json={"decision": "APPROVE"}).json()["status"] == "APPROVED"

    client.post(
        "/api/v1/procurement/dispatches/ho-send",
        json={"destination_branch_id": "br-ibd", "origin_requisition_id": req_1["requisition_id"], "items": [{"item_id": "item-phn", "quantity": 2}]},
    )
    req_mid = next(r for r in client.get("/api/v1/procurement/requisitions").json()["items"] if r["requisition_id"] == req_1["requisition_id"])
    assert req_mid["status"] == "PARTIALLY_DISPATCHED"

    client.post(
        "/api/v1/procurement/dispatches/ho-send",
        json={"destination_branch_id": "br-ibd", "origin_requisition_id": req_1["requisition_id"], "items": [{"item_id": "item-phn", "quantity": 4}]},
    )
    req_done = next(r for r in client.get("/api/v1/procurement/requisitions").json()["items"] if r["requisition_id"] == req_1["requisition_id"])
    assert req_done["status"] == "FULFILLED"

    # Adjustments: directional validation & four-eyes approval
    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    r_bad_dir = client.post(
        "/api/v1/bm/stock/adjustments",
        json={"item_id": "item-phn", "request_type": "PHYSICAL_COUNT_SURPLUS", "counted_quantity": 5, "reason": "Wrong direction"},
    )
    assert r_bad_dir.status_code == 400

    adj_wo = client.post(
        "/api/v1/bm/stock/adjustments",
        json={"item_id": "item-phn", "request_type": "DAMAGE_WRITE_OFF", "counted_quantity": 8, "reason": "2 units water damaged"},
    ).json()
    assert adj_wo["status"] == "PENDING_APPROVAL"

    adj_sur = client.post(
        "/api/v1/bm/stock/adjustments",
        json={"item_id": "item-phn", "request_type": "PHYSICAL_COUNT_SURPLUS", "counted_quantity": 11, "reason": "Found 1 extra sealed unit"},
    ).json()

    # BM cannot self-approve adjustment request (four-eyes maker-checker)
    assert client.post(f"/api/v1/procurement/adjustments/{adj_wo['request_id']}/review", json={"decision": "APPROVE"}).status_code == 403

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    assert client.post(f"/api/v1/procurement/adjustments/{adj_wo['request_id']}/review", json={"decision": "APPROVE", "review_notes": "Verified photos"}).json()["status"] == "APPROVED"
    # Ogijo: 10 + (-2) = 8; next surplus counted=11 had delta=+3 at submission -> wait 8 + (+1) = 9
    assert client.post(f"/api/v1/procurement/adjustments/{adj_sur['request_id']}/review", json={"decision": "APPROVE", "review_notes": "Audit matched"}).json()["status"] == "APPROVED"
    ogi_oh = next(x for x in uow._store["branch_asset_inventory"] if x["branch_id"] == "br-ogi")["quantity_on_hand"]
    assert ogi_oh == 9


# ---------------------------------------------------------------------------
# 7. Monthly Stock Report Reconciliation, Submission, CSV Injection & PDF Export
# ---------------------------------------------------------------------------


def test_monthly_report_split_sales_submission_and_csv_pdf_exports():
    seed = _seed_stock_db()
    now_dt = datetime.now(timezone.utc)
    ts_in_month = now_dt.replace(day=min(now_dt.day, 15)).isoformat()
    seed["asset_stock_movements"] = [
        {
            "movement_id": "m1",
            "branch_id": "br-ogi",
            "location_type": "BRANCH",
            "item_id": "item-phn",
            "movement_type": "HO_DISPATCH_IN",
            "quantity_delta": 10,
            "balance_after": 10,
            "unit_cash_price": 135000.0,
            "unit_selling_price": 135000.0,
            "unit_cost_price": 100000.0,
            "performed_by": "proc_ho",
            "remarks": "HO receipt",
            "created_at": ts_in_month,
        },
        {
            "movement_id": "m2",
            "branch_id": "br-ogi",
            "location_type": "BRANCH",
            "item_id": "item-phn",
            "movement_type": "DEDUCT_ON_DISBURSE",
            "sale_type": "ASSET_LOAN",
            "quantity_delta": -2,
            "balance_after": 8,
            "unit_cash_price": 135000.0,
            "unit_selling_price": 150000.0,
            "unit_cost_price": 100000.0,
            "performed_by": "bm_ogi",
            "remarks": "Easy Buy 60D Loan",
            "created_at": ts_in_month,
        },
        {
            "movement_id": "m3",
            "branch_id": "br-ogi",
            "location_type": "BRANCH",
            "item_id": "item-phn",
            "movement_type": "DEDUCT_ON_DISBURSE",
            "sale_type": "CASH_AND_CARRY",
            "quantity_delta": -1,
            "balance_after": 7,
            "unit_cash_price": 135000.0,
            "unit_selling_price": 135000.0,
            "unit_cost_price": 100000.0,
            "performed_by": "bm_ogi",
            "remarks": "Cash & Carry",
            "created_at": ts_in_month,
        },
    ]
    # Live balance after +10 -2 -1 = 7
    seed["branch_asset_inventory"][0]["quantity_on_hand"] = 7
    uow = _make_fake_uow(seed)

    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    rep = client.get(f"/api/v1/bm/stock/monthly-report?year={now_dt.year}&month={now_dt.month}").json()
    assert rep["opening_units"] == 0
    assert rep["received_ho_units"] == 10
    assert rep["sold_asset_loan_units"] == 2
    assert rep["sold_cash_and_carry_units"] == 1
    assert rep["closing_units_on_hand"] == 7

    sub = client.post(
        "/api/v1/bm/stock/monthly-report/submit",
        json={"year": now_dt.year, "month": now_dt.month, "bm_notes": "Reconciled cleanly"},
    ).json()
    assert sub["status"] == "BM_SUBMITTED"
    rep_id = sub["report_id"]

    # BM CSV export: formula neutralization ('=CMD|Samsung A06) + cost column omitted
    r_csv_bm = client.get("/api/v1/bm/stock/export?dataset=stock&format=csv")
    assert r_csv_bm.status_code == 200
    csv_bm_text = r_csv_bm.content.decode("utf-8-sig")
    assert "'=CMD|Samsung A06" in csv_bm_text
    assert "Supplier Cost Price" not in csv_bm_text

    # BM PDF export
    r_pdf = client.get(f"/api/v1/bm/stock/export?dataset=monthly_report&format=pdf&year={now_dt.year}&month={now_dt.month}")
    assert r_pdf.status_code == 200
    assert "application/pdf" in r_pdf.headers["content-type"]
    assert r_pdf.content.startswith(b"%PDF")

    # HO Procurement reviews report (RETURN -> resubmit -> VERIFY -> LOCK) & CSV includes cost column
    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    r_csv_proc = client.get("/api/v1/bm/stock/export?dataset=stock&format=csv&branch_id=br-ogi")
    assert "Supplier Cost Price" in r_csv_proc.content.decode("utf-8-sig")

    assert client.post(f"/api/v1/procurement/monthly-reports/{rep_id}/review", json={"decision": "RETURN", "review_notes": "Attach courier note"}).json()["status"] == "RETURNED"

    _use(uow, _user("Branch Manager", uid="bm-ogi", branch_id="br-ogi", branch="Ogijo"))
    assert client.post("/api/v1/bm/stock/monthly-report/submit", json={"year": now_dt.year, "month": now_dt.month, "bm_notes": "Note attached"}).json()["status"] == "BM_SUBMITTED"

    _use(uow, _user("Procurement Officer", uid="proc-1", branch_id=None, branch="Head Office"))
    assert client.post(f"/api/v1/procurement/monthly-reports/{rep_id}/review", json={"decision": "VERIFY", "review_notes": "Matched"}).json()["status"] == "PROCUREMENT_VERIFIED"
    assert client.post(f"/api/v1/procurement/monthly-reports/{rep_id}/review", json={"decision": "LOCK", "review_notes": "Closed month"}).json()["status"] == "LOCKED"
