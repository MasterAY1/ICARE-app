"""
Comprehensive Offline Regression & RBAC Suite for BIA-BM-GROUPS-001 (Rev 2):
Branch-Level Groups & Members Directory.
"""
from datetime import date
import io
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient
import pandas as pd
import pytest

from api.dependencies import get_current_user, get_uow
from api.main import app
from models.user import CurrentUser
from services.group_directory_service import GroupDirectoryService

client = TestClient(app)


@pytest.fixture(autouse=True)
def _clear_overrides():
    yield
    app.dependency_overrides.clear()


class _FakeQuery:
    """In-memory chainable query builder supporting range(), filters, insert, update."""

    def __init__(self, table_name: str, store: dict, recorded_updates: list):
        self._table_name = table_name
        self._store = store
        self._recorded_updates = recorded_updates
        self._filters = []
        self._op = "select"
        self._payload = None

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

    def eq(self, col, val):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col, val):
        self._filters.append(("neq", col, val))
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

    def order(self, *_args, **_kwargs):
        return self

    def limit(self, *_args, **_kwargs):
        return self

    def range(self, start, end):
        self._filters.append(("range", start, end))
        return self

    def _matches(self, row: dict) -> bool:
        for kind, col, val in self._filters:
            if kind == "range":
                continue
            rv = row.get(col)
            if kind == "eq":
                if rv != val:
                    return False
            elif kind == "neq":
                if rv == val:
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

    def execute(self):
        rows = self._rows()
        if self._op == "insert":
            items = list(self._payload) if isinstance(self._payload, list) else [dict(self._payload)]
            rows.extend(items)
            return MagicMock(data=items)

        matched = [r for r in rows if self._matches(r)]
        if self._op == "update":
            self._recorded_updates.append((self._table_name, dict(self._payload), len(matched)))
            for r in matched:
                r.update(self._payload)
            return MagicMock(data=matched)

        # select with optional range
        range_spec = next((f for f in self._filters if f[0] == "range"), None)
        if range_spec is not None:
            _, start, end = range_spec
            matched = matched[start : end + 1]
        return MagicMock(data=matched)


def _make_fake_uow(seed=None):
    store = {tbl: [dict(r) for r in rows] for tbl, rows in (seed or {}).items()}
    recorded_updates = []
    uow = MagicMock()
    uow._store = store
    uow._recorded_updates = recorded_updates
    uow.client.table.side_effect = lambda name: _FakeQuery(name, store, recorded_updates)
    return uow


def _seed_sample_db():
    return {
        "branches": [
            {"branch_id": "br-ogi", "name": "Ogijo", "code": "OGI", "is_operational": True, "is_active": True},
            {"branch_id": "br-kol", "name": "Kola", "code": "KOL", "is_operational": True, "is_active": True},
        ],
        "app_users": [
            {
                "id": "co-1",
                "username": "co_ogi_1",
                "full_name": "Ada Obi",
                "branch_id": "br-ogi",
                "is_active": True,
                "is_deleted": False,
                "user_roles": [{"roles": {"name": "Credit Officer"}}],
            },
            {
                "id": "co-2",
                "username": "co_ogi_2",
                "full_name": "Bola Ade",
                "branch_id": "br-ogi",
                "is_active": True,
                "is_deleted": False,
                "user_roles": [{"roles": {"name": "Credit Officer"}}],
            },
            {
                "id": "co-kol",
                "username": "co_kol_1",
                "full_name": "Kola Officer",
                "branch_id": "br-kol",
                "is_active": True,
                "is_deleted": False,
                "user_roles": [{"roles": {"name": "Credit Officer"}}],
            },
            {
                "id": "bm-1",
                "username": "bm_ogi",
                "full_name": "BM Ogijo",
                "branch_id": "br-ogi",
                "is_active": True,
                "is_deleted": False,
                "user_roles": [{"roles": {"name": "Branch Manager"}}],
            },
        ],
        "groups": [
            {
                "group_id": "grp-1",
                "name": "=CMD|Alpha Market",
                "group_number": "G-001",
                "meeting_day": "Monday",
                "meeting_location": "Ogijo Town Hall",
                "branch_id": "br-ogi",
                "officer_id": "co-1",
                "leader_client_id": "cli-1",
                "leader_name": "Grace Okafor",
                "status": "Active",
                "current_member_sequence": 3,
                "is_deleted": False,
                "created_at": "2026-09-01T00:00:00+00:00",
            },
            {
                "group_id": "grp-2",
                "name": "Unity Traders",
                "group_number": "G-002",
                "meeting_day": "Tuesday",
                "meeting_location": "",
                "branch_id": "br-ogi",
                "officer_id": "co-1",
                "leader_client_id": None,
                "leader_name": "",
                "status": "Active",
                "current_member_sequence": 0,
                "is_deleted": False,
                "created_at": "2026-09-02T00:00:00+00:00",
            },
            {
                "group_id": "grp-kol",
                "name": "Kola Sunrise",
                "group_number": "K-001",
                "meeting_day": "Wednesday",
                "meeting_location": "Kola Square",
                "branch_id": "br-kol",
                "officer_id": "co-kol",
                "leader_client_id": None,
                "leader_name": "",
                "status": "Active",
                "current_member_sequence": 1,
                "is_deleted": False,
                "created_at": "2026-09-03T00:00:00+00:00",
            },
        ],
        "clients": [
            {
                "client_id": "cli-1",
                "client_code": "OGI-001",
                "name": "Grace Okafor",
                "phone": "08011112222",
                "gender": "Female",
                "branch_id": "br-ogi",
                "group_id": "grp-1",
                "officer_id": "co-1",
                "status": "On Loan",
                "client_statuses": {"name": "On Loan"},
                "registration_date": "2026-09-01",
                "is_deleted": False,
            },
            {
                "client_id": "cli-2",
                "client_code": "OGI-002",
                "name": "Amina Bello",
                "phone": "",
                "gender": "Female",
                "branch_id": "br-ogi",
                "group_id": "grp-1",
                "officer_id": "co-1",
                "status": "Pending Loan",
                "client_statuses": {"name": "Pending Loan"},
                "registration_date": "2026-09-05",
                "is_deleted": False,
            },
            {
                "client_id": "cli-3",
                "client_code": "OGI-003",
                "name": "Tunde Bakare",
                "phone": None,
                "gender": "Male",
                "branch_id": "br-ogi",
                "group_id": "grp-1",
                "officer_id": "co-1",
                "status": "Inactive (Savings Only)",
                "client_statuses": {"name": "Inactive (Savings Only)"},
                "registration_date": "2026-09-06",
                "is_deleted": False,
            },
            {
                "client_id": "cli-ind",
                "client_code": "OGI-IND-1",
                "name": "Solo Trader",
                "phone": "08099990000",
                "gender": "Female",
                "branch_id": "br-ogi",
                "group_id": None,
                "officer_id": "co-1",
                "status": "Registered",
                "client_statuses": {"name": "Registered"},
                "registration_date": "2026-09-07",
                "is_deleted": False,
            },
        ],
        "client_memberships": [
            {
                "membership_id": "mem-1",
                "client_id": "cli-1",
                "group_id": "grp-1",
                "branch_id": "br-ogi",
                "officer_id": "co-1",
                "start_date": "2026-09-01",
                "end_date": None,
            },
        ],
        "loans": [
            {
                "loan_id": "ln-1",
                "client_id": "cli-1",
                "branch_id": "br-ogi",
                "officer_id": "co-1",
                "status": "Active",
                "loan_amount": 100000.0,
                "active_credit": 100000.0,
                "total_due": 120000.0,
                "is_deleted": False,
            },
            {
                "loan_id": "ln-pend",
                "client_id": "cli-2",
                "branch_id": "br-ogi",
                "officer_id": "co-1",
                "status": "Pending",
                "loan_amount": 50000.0,
                "active_credit": 50000.0,
                "total_due": 60000.0,
                "is_deleted": False,
            },
        ],
        "repayments": [
            {"loan_id": "ln-1", "amount_paid": 20000.0},
        ],
        "loan_schedule": [
            {"loan_id": "ln-1", "due_date": "2026-10-01", "total_due": 10000.0, "paid_amount": 4000.0, "status": "Partial"},
        ],
        "individual_savings": [
            {"client_id": "cli-1", "branch_id": "br-ogi", "deposit_amount": 5000.0, "withdrawal_amount": 0.0, "posting_date": "2026-08-20", "reference": "LEGACY-OLD", "remarks": "onboarding"},
            {"client_id": "cli-1", "branch_id": "br-ogi", "deposit_amount": 15000.0, "withdrawal_amount": 2000.0, "posting_date": "2026-09-01", "reference": "OPENING-SAVINGS-BF", "remarks": "Verified BF"},
        ],
        "group_savings": [
            {"group_id": "grp-1", "branch_id": "br-ogi", "deposit_amount": 25000.0, "withdrawal_amount": 5000.0},
        ],
        "client_profile_update_requests": [
            {
                "request_id": "req-1",
                "client_id": "cli-2",
                "branch_id": "br-ogi",
                "status": "Pending",
                "proposed_changes": {"phone": "08022223333"},
                "previous_values": {"phone": ""},
                "created_at": "2026-12-01T10:00:00+00:00",
            }
        ],
        "audit_logs": [],
    }


@pytest.mark.parametrize(
    "role,expected_status",
    [
        ("Branch Manager", 200),
        ("Admin", 200),
        ("Super Admin", 200),
        ("Auditor", 200),
        ("Area Manager", 403),
        ("Director", 403),
        ("HR", 403),
        ("Account Manager", 403),
        ("Procurement Officer", 403),
        ("Credit Officer", 403),
    ],
)
def test_directory_read_rbac_matrix_strictly_bm_admin_auditor_only(role, expected_status):
    uow = _make_fake_uow(_seed_sample_db())
    caller = CurrentUser(
        id="u-1",
        username="u1",
        role=role,
        branch="Ogijo" if role in ("Branch Manager", "Credit Officer") else "Head Office",
        branch_id="br-ogi" if role in ("Branch Manager", "Credit Officer") else "",
        org_scope="BRANCH" if role in ("Branch Manager", "Credit Officer") else "HEAD_OFFICE",
    )
    app.dependency_overrides[get_current_user] = lambda: caller
    app.dependency_overrides[get_uow] = lambda: uow

    for endpoint in ("/api/v1/bm/directory/groups", "/api/v1/bm/directory/members", "/api/v1/bm/directory/export?dataset=groups&fmt=csv"):
        res = client.get(endpoint)
        assert res.status_code == expected_status, f"{role} on {endpoint} -> {res.status_code}: {res.text}"

    res_req = client.get("/api/v1/bm/approvals/client-updates/pending")
    if role in ("Branch Manager", "Admin", "Super Admin", "Auditor"):
        assert res_req.status_code == 200


def test_auditor_read_only_blocked_from_all_directory_and_approval_mutations():
    uow = _make_fake_uow(_seed_sample_db())
    auditor = CurrentUser(
        id="u-aud",
        username="auditor_1",
        role="Auditor",
        branch="Head Office",
        branch_id="",
        org_scope="HEAD_OFFICE",
    )
    app.dependency_overrides[get_current_user] = lambda: auditor
    app.dependency_overrides[get_uow] = lambda: uow

    assert client.post("/api/v1/bm/directory/groups", json={"name": "New Grp", "branch_id": "br-ogi"}).status_code == 403
    assert client.patch("/api/v1/bm/directory/groups/grp-1", json={"meeting_location": "Hall B"}).status_code == 403
    assert client.post("/api/v1/bm/directory/groups/grp-1/reassign-officer", json={"to_officer_id": "co-2", "reason": "Audit test"}).status_code == 403
    assert client.post("/api/v1/bm/directory/members/cli-ind/move-group", json={"target_group_id": "grp-2", "reason": "Audit test"}).status_code == 403
    assert client.post("/api/v1/bm/approvals/client-updates/req-1/approve").status_code == 403
    assert client.post("/api/v1/bm/approvals/client-updates/req-1/reject", json={"reason": "No"}).status_code == 403


def test_bm_directory_summary_empty_groups_ungrouped_pending_rollup_and_leader_phone():
    uow = _make_fake_uow(_seed_sample_db())
    bm = CurrentUser(id="bm-1", username="bm_ogi", role="Branch Manager", branch="Ogijo", branch_id="br-ogi")
    app.dependency_overrides[get_current_user] = lambda: bm
    app.dependency_overrides[get_uow] = lambda: uow

    res_grp = client.get("/api/v1/bm/directory/groups")
    assert res_grp.status_code == 200
    gdata = res_grp.json()
    assert gdata["is_read_only"] is False
    assert gdata["summary_total_groups"] == 2
    assert gdata["summary_empty_groups"] == 1
    assert gdata["summary_ungrouped_members"] == 1
    # Pending Loan (cli-2) visually rolls into Registered alongside cli-ind -> registered=2, pending_loan_included=1
    assert gdata["lifecycle_summary"]["registered"] == 2
    assert gdata["lifecycle_summary"]["pending_loan_included"] == 1
    assert gdata["lifecycle_summary"]["on_loan"] == 1
    assert gdata["lifecycle_summary"]["closed"] == 0
    assert gdata["lifecycle_summary"]["extra_counts"] == {"Inactive (Savings Only)": 1}

    grp1 = next(g for g in gdata["items"] if g["group_id"] == "grp-1")
    assert grp1["leader_name"] == "Grace Okafor"
    assert grp1["leader_phone"] == "08011112222"
    assert grp1["meeting_location"] == "Ogijo Town Hall"
    assert grp1["outstanding_balance"] == 100000.0
    assert grp1["group_savings_balance"] == 20000.0

    # Individual filter surfaces ungrouped clients cleanly
    res_ind = client.get("/api/v1/bm/directory/members?group_id=INDIVIDUAL")
    assert res_ind.status_code == 200
    m_ind = res_ind.json()
    assert m_ind["total"] == 1
    assert m_ind["items"][0]["client_id"] == "cli-ind"

    # OPENING-SAVINGS-BF deduplicates legacy row: net savings = 15000 - 2000 = 13000
    res_mem = client.get("/api/v1/bm/directory/members")
    cli1 = next(m for m in res_mem.json()["items"] if m["client_id"] == "cli-1")
    assert cli1["savings_balance"] == 13000.0
    assert cli1["overdue_amount"] == 6000.0

    # BM blocked from inspecting another branch
    assert client.get("/api/v1/bm/directory/groups?branch_id=br-kol").status_code == 403
    assert client.get("/api/v1/bm/directory/groups/grp-kol/members").status_code == 403


def test_bm_create_edit_group_reassign_officer_and_move_member_same_co():
    uow = _make_fake_uow(_seed_sample_db())
    bm = CurrentUser(id="bm-1", username="bm_ogi", role="Branch Manager", branch="Ogijo", branch_id="br-ogi")
    app.dependency_overrides[get_current_user] = lambda: bm
    app.dependency_overrides[get_uow] = lambda: uow

    # 1. Duplicate group number fails closed
    dup = client.post("/api/v1/bm/directory/groups", json={"name": "Dup", "group_number": "G-001", "meeting_day": "Friday"})
    assert dup.status_code == 400

    # 2. Create new group in own branch
    cr = client.post(
        "/api/v1/bm/directory/groups",
        json={"name": "Hope Risers", "group_number": "G-003", "meeting_day": "Thursday", "meeting_location": "Market Gate", "officer_id": "co-1"},
    )
    assert cr.status_code == 200, cr.text
    new_gid = cr.json()["group"]["group_id"]

    # 3. Updating group rejects non-member leader
    bad_ldr = client.patch(f"/api/v1/bm/directory/groups/{new_gid}", json={"leader_client_id": "cli-1"})
    assert bad_ldr.status_code == 400

    # 4. Move group's current leader cli-1 from grp-1 -> grp-2 (same CO co-1)
    #    - Preserves client_code OGI-001
    #    - Closes prior membership & inserts new open membership
    #    - Clears leader_client_id & leader_name on source group grp-1
    mv = client.post(
        "/api/v1/bm/directory/members/cli-1/move-group",
        json={"target_group_id": "grp-2", "reason": "Switching meeting schedule"},
    )
    assert mv.status_code == 200, mv.text
    assert mv.json()["source_leader_cleared"] is True

    cli1_row = next(c for c in uow._store["clients"] if c["client_id"] == "cli-1")
    assert cli1_row["group_id"] == "grp-2"
    assert cli1_row["client_code"] == "OGI-001"
    grp1_row = next(g for g in uow._store["groups"] if g["group_id"] == "grp-1")
    assert grp1_row["leader_client_id"] is None
    assert grp1_row["leader_name"] is None
    mems = [m for m in uow._store["client_memberships"] if m["client_id"] == "cli-1"]
    assert len(mems) == 2
    assert mems[0]["end_date"] == date.today().isoformat()
    assert mems[1]["end_date"] is None and mems[1]["group_id"] == "grp-2"

    # 5. Reassign grp-1 to co-2 cascades groups, clients, client_memberships & open loans cleanly
    ras = client.post(
        "/api/v1/bm/directory/groups/grp-1/reassign-officer",
        json={"to_officer_id": "co-2", "reason": "Balanced caseload"},
    )
    assert ras.status_code == 200, ras.text
    assert ras.json()["members_updated"] == 2  # cli-2 and cli-3 remain in grp-1
    assert ras.json()["loans_updated"] == 1  # ln-pend

    loan_updates = [pl for tbl, pl, _ in uow._recorded_updates if tbl == "loans"]
    assert loan_updates
    for pl in loan_updates:
        assert set(pl.keys()) <= {"officer_id", "updated_at"}

    # 6. Moving member between DIFFERENT COs fails closed (cli-ind is co-1, grp-1 is now co-2)
    cross_co_move = client.post(
        "/api/v1/bm/directory/members/cli-ind/move-group",
        json={"target_group_id": "grp-1", "reason": "Should fail cross-CO"},
    )
    assert cross_co_move.status_code == 400
    assert "same credit officer" in cross_co_move.json()["detail"].lower()


def test_directory_csv_formula_sanitization_and_xlsx_export():
    uow = _make_fake_uow(_seed_sample_db())
    bm = CurrentUser(id="bm-1", username="bm_ogi", role="Branch Manager", branch="Ogijo", branch_id="br-ogi")
    app.dependency_overrides[get_current_user] = lambda: bm
    app.dependency_overrides[get_uow] = lambda: uow

    res_csv = client.get("/api/v1/bm/directory/export?dataset=groups&fmt=csv")
    assert res_csv.status_code == 200
    csv_text = res_csv.content.decode("utf-8")
    assert "'=CMD|Alpha Market" in csv_text

    res_xlsx = client.get("/api/v1/bm/directory/export?dataset=members&fmt=xlsx")
    assert res_xlsx.status_code == 200
    df = pd.read_excel(io.BytesIO(res_xlsx.content), sheet_name="Members Directory")
    assert len(df) == 4
