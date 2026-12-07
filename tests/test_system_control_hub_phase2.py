"""
tests/test_system_control_hub_phase2.py
Verification suite for BIA-ADMIN-SYS-002 (Super Admin Control Expansion Phases 1-4).
"""
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock

from fastapi.testclient import TestClient

from api.main import app
from api.dependencies import get_current_user, get_uow
from auth.password import hash_password
from database.repositories.user_repository import SupabaseUserRepository
from models.user import CurrentUser
from services import system_admin_operations as ops
from services.correction_service import CorrectionService
from services.system_admin_catalog import FULL_INSPECTABLE_TABLES, sanitize_csv_cell
from services.system_admin_service import INSPECTABLE_TABLES
from services.user_service import UserService

client = TestClient(app)


def _make_user(role: str, username: str = "tester", uid: str = "11111111-1111-1111-1111-111111111111") -> CurrentUser:
    return CurrentUser(
        id=uid,
        username=username,
        role=role,
        branch="Head Office",
        branch_id="b-ho",
        full_name=f"{username} ({role})",
    )


class _RecordingMockUow:
    """In-memory programmable UoW recording inserts/updates/deletes per table."""

    def __init__(self, rows_by_table=None):
        self.rows_by_table = {k: [dict(r) for r in v] for k, v in (rows_by_table or {}).items()}
        self.updates = []
        self.inserts = []
        self.deletes = []
        self.rpc_calls = []

        self.login_history = MagicMock()
        self.users = MagicMock()
        self.loans = MagicMock()

        def _table(name):
            tbl = MagicMock()
            state = {
                "op": "select",
                "payload": None,
                "eq": {},
                "neq": {},
                "gte": {},
                "lte": {},
                "in": {},
                "is_null": [],
                "ilike": {},
            }

            def _select(*args, **kwargs):
                state["op"] = "select"
                return tbl

            def _insert(rec):
                state["op"] = "insert"
                state["payload"] = rec
                return tbl

            def _update(rec):
                state["op"] = "update"
                state["payload"] = rec
                return tbl

            def _upsert(rec, **kwargs):
                state["op"] = "upsert"
                state["payload"] = rec
                return tbl

            def _delete():
                state["op"] = "delete"
                return tbl

            def _eq(col, val):
                state["eq"][col] = val
                return tbl

            def _neq(col, val):
                state["neq"][col] = val
                return tbl

            def _gte(col, val):
                state["gte"][col] = val
                return tbl

            def _lte(col, val):
                state["lte"][col] = val
                return tbl

            def _in(col, vals):
                state["in"][col] = list(vals)
                return tbl

            def _is(col, val):
                if val == "null":
                    state["is_null"].append(col)
                return tbl

            def _ilike(col, val):
                state["ilike"][col] = str(val)
                return tbl

            def _matches(row):
                for k, v in state["eq"].items():
                    if str(row.get(k)) != str(v):
                        return False
                for k, v in state["neq"].items():
                    if str(row.get(k)) == str(v):
                        return False
                for k, v in state["gte"].items():
                    if str(row.get(k) or "") < str(v):
                        return False
                for k, v in state["lte"].items():
                    if str(row.get(k) or "") > str(v):
                        return False
                for k, vals in state["in"].items():
                    if str(row.get(k)) not in {str(x) for x in vals}:
                        return False
                for k in state["is_null"]:
                    if row.get(k) is not None:
                        return False
                for k, pat in state["ilike"].items():
                    cell_low = str(row.get(k) or "").lower()
                    if "%" in pat:
                        if pat.replace("%", "").lower() not in cell_low:
                            return False
                    elif cell_low != pat.lower():
                        return False
                return True

            def _execute():
                res = MagicMock()
                all_rows = self.rows_by_table.setdefault(name, [])
                if state["op"] == "select":
                    matched = [dict(r) for r in all_rows if _matches(r)]
                    res.data = matched
                    res.count = len(matched)
                elif state["op"] in ("insert", "upsert"):
                    payload = state["payload"]
                    items = payload if isinstance(payload, list) else [payload]
                    for item in items:
                        copy_item = dict(item)
                        all_rows.append(copy_item)
                        self.inserts.append((name, copy_item))
                    res.data = items
                    res.count = len(items)
                elif state["op"] == "update":
                    upd = state["payload"]
                    changed = []
                    for r in all_rows:
                        if _matches(r):
                            r.update(upd)
                            changed.append(dict(r))
                    self.updates.append((name, dict(upd), dict(state["eq"])))
                    res.data = changed
                    res.count = len(changed)
                elif state["op"] == "delete":
                    kept = []
                    deleted = []
                    for r in all_rows:
                        if _matches(r):
                            deleted.append(r)
                        else:
                            kept.append(r)
                    self.rows_by_table[name] = kept
                    self.deletes.append((name, dict(state["eq"]), len(deleted)))
                    res.data = deleted
                    res.count = len(deleted)
                return res

            tbl.select.side_effect = _select
            tbl.insert.side_effect = _insert
            tbl.update.side_effect = _update
            tbl.upsert.side_effect = _upsert
            tbl.delete.side_effect = _delete
            tbl.eq.side_effect = _eq
            tbl.neq.side_effect = _neq
            tbl.gte.side_effect = _gte
            tbl.lte.side_effect = _lte
            tbl.in_.side_effect = _in
            tbl.is_.side_effect = _is
            tbl.ilike.side_effect = _ilike
            tbl.or_.return_value = tbl
            tbl.order.return_value = tbl
            tbl.limit.return_value = tbl
            tbl.range.return_value = tbl
            tbl.execute.side_effect = _execute
            return tbl

        self.client = MagicMock()
        self.client.table.side_effect = _table

        def _rpc(fn_name, params=None):
            m = MagicMock()
            def _exec():
                self.rpc_calls.append((fn_name, params))
                r = MagicMock()
                r.data = True
                return r
            m.execute.side_effect = _exec
            return m

        self.client.rpc.side_effect = _rpc

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


# =============================================================================
# 1. RBAC SEPARATION: REGULAR ADMIN BLOCKED FROM TECHNICAL & BULK PROCUREMENT
# =============================================================================

def test_regular_admin_blocked_from_new_technical_routes_and_bulk_pricing():
    mock_uow = _RecordingMockUow({"branches": [{"branch_id": "b1", "name": "Ogijo"}]})
    app.dependency_overrides[get_current_user] = lambda: _make_user("Admin", "reg_admin")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        tech_gets = [
            "/api/v1/admin/system/technical/eod-status",
            "/api/v1/admin/system/technical/monthly-reports",
            "/api/v1/admin/system/technical/auth-lockouts",
            "/api/v1/admin/system/technical/hierarchy",
            "/api/v1/admin/system/technical/idempotency-keys",
            "/api/v1/admin/system/technical/accounting-rules",
            "/api/v1/admin/system/technical/client-statuses",
            "/api/v1/admin/system/technical/notifications",
            "/api/v1/admin/system/technical/records/loans/export-csv",
        ]
        for ep in tech_gets:
            assert client.get(ep).status_code == 403, f"Expected 403 on {ep}"

        assert client.patch(
            "/api/v1/admin/system/technical/branches/b1/business-date",
            json={"business_date": "2026-12-01", "reason": "Align date manually for audit"},
        ).status_code == 403
        assert client.post(
            "/api/v1/admin/system/technical/eod/reopen",
            json={"branch_id": "b1", "target_date": "2026-12-01", "reason": "Reopen closed cashbook date"},
        ).status_code == 403
        assert client.post("/api/v1/admin/system/technical/auth-lockouts/unlock", json={"limit_key": "bm_kola"}).status_code == 403
        assert client.post("/api/v1/admin/system/technical/maintenance/prune-security-tokens").status_code == 403
        assert client.post(
            "/api/v1/admin/system/technical/loans/shift-schedule",
            json={"branch_id": "b1", "from_date": "2026-12-01", "dry_run": True},
        ).status_code == 403
        assert client.post(
            "/api/v1/procurement/catalog-prices/bulk",
            json={"updates": [{"sku_code": "TV-001", "unit_cost_price": 150000}]},
        ).status_code == 403
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 2. LOGIN HISTORY RECORDING ON SUCCESS / FAILURE / LOGOUT
# =============================================================================

def test_login_history_recorded_on_success_failure_and_logout():
    pw = "StrongPass123!"
    user_obj = SimpleNamespace(
        id="u-login-1",
        username="officer_1",
        full_name="Officer One",
        role="Credit Officer",
        branch_name="Ogijo",
        branch_id="b1",
        password_hash=hash_password(pw),
        is_active=True,
        extra_fields={},
        created_at=datetime.now(timezone.utc),
        last_login=None,
    )
    mock_uow = _RecordingMockUow({"area_manager_assignments": []})
    mock_uow.users.find_by_username.return_value = user_obj

    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        bad = client.post("/api/v1/auth/login", json={"username": "officer_1", "password": "wrong-password"})
        assert bad.status_code == 401
        assert mock_uow.login_history.record_login.called
        fail_entry = mock_uow.login_history.record_login.call_args[0][0]
        assert fail_entry["status"] == "FAILURE"
        assert fail_entry["failed_attempts"] == 1

        mock_uow.login_history.record_login.reset_mock()
        ok = client.post("/api/v1/auth/login", json={"username": "officer_1", "password": pw})
        assert ok.status_code == 200
        assert mock_uow.login_history.record_login.called
        ok_entry = mock_uow.login_history.record_login.call_args[0][0]
        assert ok_entry["status"] == "SUCCESS"
        assert ok_entry["user_id"] == "u-login-1"
        assert len(ok_entry["session_id"]) > 10
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 3. FOUR-EYES SEGREGATION ON REVERSALS, WITHDRAWALS & TREASURY
# =============================================================================

def test_four_eyes_rejects_self_approval_uuid_and_username():
    mock_uow = _RecordingMockUow({
        "correction_requests": [
            {
                "id": "corr-1",
                "record_id": "rec-1",
                "record_type": "Repayment",
                "requested_by": "u-super-1",
                "branch_id": "b1",
                "reason": "Wrong amount entered",
                "status": "Pending",
            }
        ],
        "app_users": [{"id": "u-super-1", "username": "Master"}],
        "withdrawal_requests": [
            {"id": "wr-1", "requested_by": "Master", "status": "PENDING", "branch_id": "b1", "amount": 5000}
        ],
        "branch_treasury_requests": [
            {"id": "btr-1", "requested_by": "u-super-1", "status": "PENDING_AM", "branch_id": "b1", "request_kind": "BRANCH_BANK_WITHDRAWAL", "amount": 10000}
        ],
    })
    try:
        # CorrectionService self-approval via UUID OR username fails closed
        for actor_ident in ("u-super-1", "Master"):
            try:
                CorrectionService.approve_correction(mock_uow, "corr-1", actor_ident)
                assert False, "Expected four-eyes rejection"
            except ValueError as ve:
                assert "Four-Eyes" in str(ve)

        app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master", uid="u-super-1")
        app.dependency_overrides[get_uow] = lambda: mock_uow

        w_res = client.post("/api/v1/admin/system/approvals/withdrawal/wr-1", json={"action": "APPROVE"})
        assert w_res.status_code == 403

        t_res = client.post("/api/v1/admin/system/approvals/treasury/btr-1", json={"action": "APPROVE"})
        assert t_res.status_code == 403
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 4. BUSINESS DATE, EOD REOPEN & MONTHLY REPORT REOPEN
# =============================================================================

def test_business_date_override_preserves_defaults_and_checks_weekend(monkeypatch):
    mock_uow = _RecordingMockUow({
        "branches": [
            {
                "branch_id": "b-sag",
                "name": "Sagamu 1",
                "cashbook_defaults": {"business_date": "2026-12-03", "opening_vault_mode": "auto"},
            }
        ],
        "branch_closures": [],
    })
    invalidated = []
    monkeypatch.setattr(ops.BusinessDateService, "invalidate_operational_cache", lambda *a, **k: invalidated.append((a, k)))

    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        # Weekend (Saturday 2026-12-05) rejected unless force_non_working=True
        wk = client.patch(
            "/api/v1/admin/system/technical/branches/b-sag/business-date",
            json={"business_date": "2026-12-05", "reason": "Align Sagamu branch date cleanly", "force_non_working": False},
        )
        assert wk.status_code == 400

        # Working weekday (Friday 2026-11-27) succeeds and preserves opening_vault_mode
        ok = client.patch(
            "/api/v1/admin/system/technical/branches/b-sag/business-date",
            json={"business_date": "2026-11-27", "reason": "Align Sagamu branch date cleanly", "force_non_working": False},
        )
        assert ok.status_code == 200
        defaults = mock_uow.rows_by_table["branches"][0]["cashbook_defaults"]
        assert defaults["business_date"] == "2026-11-27"
        assert defaults["opening_vault_mode"] == "auto"
        assert len(invalidated) >= 1
        assert any(t == "audit_logs" and r["action"] == "SUPERADMIN_BUSINESS_DATE_SET" for t, r in mock_uow.inserts)
    finally:
        app.dependency_overrides.clear()


def test_eod_reopen_mutates_status_only_and_monthly_report_reopen():
    mock_uow = _RecordingMockUow({
        "master_cashbook": [
            {"id": "mc-1", "branch_id": "b1", "date": "2026-11-27", "status": "Closed", "closing_balance": 250000.0, "verified_by": "u-bm"}
        ],
        "co_cashbooks": [
            {"id": "co-1", "branch_id": "b1", "date": "2026-11-27", "status": "Verified"}
        ],
        "area_eod_confirmations": [
            {"id": "ae-1", "branch_id": "b1", "closure_date": "2026-11-27", "status": "AREA_LOCKED", "notes": "Sealed"}
        ],
        "monthly_report_submissions": [
            {"id": "mr-1", "branch_id": "b1", "year": 2026, "month": 11, "status": "ADMIN_LOCKED", "admin_locked_at": "2026-12-01T10:00:00"}
        ],
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        re = client.post(
            "/api/v1/admin/system/technical/eod/reopen",
            json={"branch_id": "b1", "target_date": "2026-11-27", "reason": "Reopen closed day for approved late posting"},
        )
        assert re.status_code == 200
        assert mock_uow.rows_by_table["master_cashbook"][0]["status"] == "Open"
        assert mock_uow.rows_by_table["master_cashbook"][0]["closing_balance"] == 250000.0
        assert mock_uow.rows_by_table["area_eod_confirmations"][0]["status"] == "PENDING"

        mr = client.post(
            "/api/v1/admin/system/technical/monthly-reports/mr-1/reopen",
            json={"reason": "Executive requested November adjustment entry"},
        )
        assert mr.status_code == 200
        assert mock_uow.rows_by_table["monthly_report_submissions"][0]["status"] == "RETURNED_FOR_CORRECTION"
        assert mock_uow.rows_by_table["monthly_report_submissions"][0]["admin_locked_at"] is None
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 5. AUTH LOCKOUT UNLOCK & FULL USER EDIT RBAC / ROLE REPLACEMENT
# =============================================================================

def test_auth_lockout_unlock_invokes_rate_limiter_reset(monkeypatch):
    mock_uow = _RecordingMockUow({"auth_rate_limit_state": [{"limit_key": "bm_kola", "failure_timestamps": [1, 2], "locked_until": "2099-01-01T00:00:00Z"}]})
    reset_calls = []
    fake_limiter = MagicMock()
    fake_limiter.reset.side_effect = lambda k: reset_calls.append(k)
    monkeypatch.setattr(ops, "get_auth_rate_limiter", lambda: fake_limiter)

    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        res = client.post("/api/v1/admin/system/technical/auth-lockouts/unlock", json={"limit_key": "bm_kola"})
        assert res.status_code == 200
        assert reset_calls == ["bm_kola"]
    finally:
        app.dependency_overrides.clear()


def test_user_profile_edit_rbac_last_super_admin_and_replace_role(monkeypatch):
    mock_uow = _RecordingMockUow({
        "roles": [
            {"role_id": "r-sa", "name": "Super Admin"},
            {"role_id": "r-adm", "name": "Admin"},
            {"role_id": "r-bm", "name": "Branch Manager"},
        ],
        "user_roles": [{"user_id": "u-sa", "role_id": "r-sa"}],
        "branches": [{"branch_id": "b2", "name": "Ibadan"}],
        "app_users": [{"id": "u-sa", "username": "master", "full_name": "Master", "branch_id": "b1", "is_active": True}],
    })
    super_user = SimpleNamespace(id="u-sa", username="master", full_name="Master", role="Super Admin", branch_name="Head Office", branch_id="b1", is_active=True)
    bm_user = SimpleNamespace(id="u-bm", username="bm1", full_name="BM One", role="Branch Manager", branch_name="Ogijo", branch_id="b1", is_active=True)
    mock_uow.users.find_by_id.side_effect = lambda uid: super_user if uid == "u-sa" else (bm_user if uid == "u-bm" else None)
    mock_uow.users.find_all.return_value = [super_user, bm_user]

    real_repo = SupabaseUserRepository(mock_uow.client)
    mock_uow.users.replace_user_role.side_effect = real_repo.replace_user_role

    import database.repositories.unit_of_work as uow_mod
    monkeypatch.setattr(uow_mod, "SupabaseUnitOfWork", lambda: mock_uow)

    # Regular Admin cannot edit Super Admin or assign Admin role
    res_priv = UserService.update_user_profile_admin(
        "u-sa", full_name="Hacked", requesting_user=_make_user("Admin", "reg_admin")
    )
    assert res_priv["success"] is False
    assert "Only Super Admin" in res_priv["message"]

    res_assign = UserService.update_user_profile_admin(
        "u-bm", role="Admin", requesting_user=_make_user("Admin", "reg_admin")
    )
    assert res_assign["success"] is False

    # Cannot demote last active Super Admin
    res_last = UserService.update_user_profile_admin(
        "u-sa", role="Branch Manager", requesting_user=_make_user("Super Admin", "Master", uid="u-other-sa")
    )
    assert res_last["success"] is False
    assert "last active Super Admin" in res_last["message"]

    # Super Admin promotes u-bm to Admin -> deletes old user_roles & inserts new
    mock_uow.rows_by_table["user_roles"] = [{"user_id": "u-bm", "role_id": "r-bm"}]
    res_ok = UserService.update_user_profile_admin(
        "u-bm", role="Admin", branch_id="b2", requesting_user=_make_user("Super Admin", "Master")
    )
    assert res_ok["success"] is True
    assert res_ok["security_changed"] is True
    assert mock_uow.rows_by_table["user_roles"] == [{"user_id": "u-bm", "role_id": "r-adm"}]


# =============================================================================
# 6. SCHEDULE SHIFT DRY-RUN / APPLY & GROUP SEQUENCE RESYNC
# =============================================================================

def test_schedule_shift_dry_run_and_apply_skips_paid_installments():
    bid = "11111111-1111-1111-1111-111111111b01"
    mock_uow = _RecordingMockUow({
        "branches": [{"branch_id": bid, "name": "Ogijo"}],
        "loans": [{"loan_id": "l-1", "client_id": "c-1", "branch_id": bid, "product_id": "p-1", "status": "Active", "is_deleted": False}],
        "loan_products": [{"product_id": "p-1", "repayment_cycle": "Weekly"}],
        "branch_closures": [{"branch_id": bid, "start_date": "2026-12-07", "end_date": "2026-12-07", "reason": "Holiday"}],
        "loan_schedule": [
            {"id": "s-paid", "loan_id": "l-1", "installment_number": 1, "due_date": "2026-12-07", "status": "Pending", "paid_amount": 1000.0},
            {"id": "s-open", "loan_id": "l-1", "installment_number": 2, "due_date": "2026-12-07", "status": "Pending", "paid_amount": 0.0},
        ],
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        # Dry run mutates 0 rows
        dry = client.post(
            "/api/v1/admin/system/technical/loans/shift-schedule",
            json={"branch_id": bid, "from_date": "2026-12-01", "dry_run": True},
        )
        assert dry.status_code == 200
        body = dry.json()
        assert body["dry_run"] is True
        assert body["affected_count"] == 1
        assert body["diffs"][0]["schedule_id"] == "s-open"
        assert len(mock_uow.updates) == 0

        # Apply shifts only unpaid row past closed date 2026-12-07 -> 2026-12-08
        app_res = client.post(
            "/api/v1/admin/system/technical/loans/shift-schedule",
            json={"branch_id": bid, "from_date": "2026-12-01", "reason": "Holiday closure schedule shift", "dry_run": False},
        )
        assert app_res.status_code == 200
        sched_by_id = {r["id"]: r for r in mock_uow.rows_by_table["loan_schedule"]}
        assert sched_by_id["s-paid"]["due_date"] == "2026-12-07"
        assert sched_by_id["s-open"]["due_date"] == "2026-12-08"
    finally:
        app.dependency_overrides.clear()


def test_group_sequence_resync_ignores_individual_null_group_clients():
    mock_uow = _RecordingMockUow({
        "groups": [{"group_id": "g-1", "name": "Victory", "current_member_sequence": 1}],
        "clients": [
            {"client_id": "c-1", "group_id": "g-1", "client_code": "OGI-01-002", "is_deleted": False},
            {"client_id": "c-2", "group_id": "g-1", "client_code": "OGI-01-014", "is_deleted": False},
            {"client_id": "c-ind", "group_id": None, "client_code": "OGI-IND-999", "is_deleted": False},
        ],
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Admin", "reg_admin")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        res = client.post("/api/v1/admin/system/groups/g-1/resync-sequence")
        assert res.status_code == 200
        assert res.json()["current_member_sequence"] == 14
        assert mock_uow.rows_by_table["groups"][0]["current_member_sequence"] == 14
    finally:
        app.dependency_overrides.clear()


# =============================================================================
# 7. IDEMPOTENCY LOCK RELEASE, CSV SANITIZATION & 64-ENTITY CATALOG
# =============================================================================

def test_idempotency_release_safety_guards():
    now_utc = datetime.now(timezone.utc)
    mock_uow = _RecordingMockUow({
        "idempotency_keys": [
            {"key": "k-committed", "status": "COMMITTED", "locked_at": (now_utc - timedelta(hours=2)).isoformat()},
            {"key": "k-fresh", "status": "IN_PROGRESS", "locked_at": (now_utc - timedelta(seconds=60)).isoformat()},
            {"key": "k-stale", "status": "IN_PROGRESS", "locked_at": (now_utc - timedelta(minutes=25)).isoformat()},
        ]
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        assert client.post("/api/v1/admin/system/technical/idempotency-keys/release", json={"key": "k-committed", "reason": "Try releasing committed key"}).status_code == 400
        assert client.post("/api/v1/admin/system/technical/idempotency-keys/release", json={"key": "k-fresh", "reason": "Try releasing active fresh lock"}).status_code == 400
        ok = client.post("/api/v1/admin/system/technical/idempotency-keys/release", json={"key": "k-stale", "reason": "Mobile client crashed mid-sync"}).status_code
        assert ok == 200
        stale = [r for r in mock_uow.rows_by_table["idempotency_keys"] if r["key"] == "k-stale"][0]
        assert stale["status"] == "FAILED"
    finally:
        app.dependency_overrides.clear()


def test_explorer_covers_64_entities_scrubs_secrets_and_neutralizes_csv_formulas():
    assert len(FULL_INSPECTABLE_TABLES) == 67
    assert len(INSPECTABLE_TABLES) == 67
    for table_name in (
        "auth_verification_tokens",
        "hr_staff_profiles",
        "hr_branch_transfer_history",
    ):
        assert table_name in FULL_INSPECTABLE_TABLES
    assert sanitize_csv_cell("=CMD|'/C calc'!A0").startswith("'=")
    assert sanitize_csv_cell("+SUM(1,2)").startswith("'+")
    assert sanitize_csv_cell("-1+1").startswith("'-")
    assert sanitize_csv_cell("@SUM(1)").startswith("'@")

    mock_uow = _RecordingMockUow({
        "app_users": [
            {
                "id": "u1",
                "username": "Master",
                "full_name": "=HYPERLINK(\"http://bad\",\"click\")",
                "password_hash": "$2b$SECRET",
                "mfa_secret": "TOTP_SECRET",
            }
        ]
    })
    app.dependency_overrides[get_current_user] = lambda: _make_user("Super Admin", "Master")
    app.dependency_overrides[get_uow] = lambda: mock_uow
    try:
        res = client.get("/api/v1/admin/system/technical/records/app_users/export-csv")
        assert res.status_code == 200
        text = res.text
        assert "password_hash" not in text
        assert "mfa_secret" not in text
        assert "$2b$SECRET" not in text
        assert "'=HYPERLINK" in text
    finally:
        app.dependency_overrides.clear()
