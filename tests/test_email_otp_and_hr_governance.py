"""
Offline tests for Resend Email OTP 2FA, Forgot Password Recovery, Session Revocation,
Core HR Governance, Protected-Role Boundaries, Financial Audit Isolation for HR,
and Area Manager Groups/Members + Atomic Portfolio Transfer/Swap.
Zero live DB or live network calls.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
import os
import uuid
from unittest.mock import MagicMock, patch

os.environ["ENVIRONMENT"] = "test"

import pytest
from fastapi.testclient import TestClient

from api.main import app
from api.dependencies import get_current_user, get_uow
from auth.password import hash_password
from auth.session import generate_password_change_token, validate_session_token
from auth.session_cache import invalidate_user_session_cache
from auth.token_store import get_revocation_store
from domain.entities.user import User
from models.user import CurrentUser
from services.email_service import EmailNotConfiguredError, EmailService, mask_email
from services.group_directory_service import GroupDirectoryService
from services.hr_service import HrService
from services.otp_service import (
    OTP_RESEND_COOLDOWN_SECONDS,
    PURPOSE_EMAIL_VERIFY,
    PURPOSE_LOGIN_2FA_EMAIL,
    PURPOSE_PASSWORD_RESET,
    OtpCooldownError,
    OtpService,
)
from services.user_service import UserService

client = TestClient(app)


class _InMemoryTableQuery:
    def __init__(self, rows: list[dict]):
        self._rows = rows
        self._filters: list = []
        self._order_col: str | None = None
        self._order_desc: bool = False
        self._limit: int | None = None
        self._op: str = "select"
        self._payload: dict | list | None = None

    def select(self, *_args, **_kwargs):
        self._op = "select"
        return self

    def insert(self, payload):
        self._op = "insert"
        self._payload = payload
        return self

    def upsert(self, payload):
        self._op = "upsert"
        self._payload = payload
        return self

    def update(self, payload):
        self._op = "update"
        self._payload = payload
        return self

    def delete(self):
        self._op = "delete"
        return self

    def eq(self, col, val):
        self._filters.append(lambda r: str(r.get(col)) == str(val) if r.get(col) is not None and val is not None else r.get(col) is val)
        return self

    def neq(self, col, val):
        self._filters.append(lambda r: r.get(col) != val)
        return self

    def ilike(self, col, val):
        target = str(val or "").strip().lower()
        self._filters.append(lambda r: str(r.get(col) or "").strip().lower() == target)
        return self

    def in_(self, col, vals):
        allowed = set(vals or [])
        self._filters.append(lambda r: r.get(col) in allowed)
        return self

    def is_(self, col, val):
        if str(val).lower() == "null":
            self._filters.append(lambda r: r.get(col) is None)
        else:
            self._filters.append(lambda r: r.get(col) is val)
        return self

    def range(self, start, end):
        self._limit = (end - start) + 1
        return self

    def order(self, col, desc=False):
        self._order_col = col
        self._order_desc = desc
        return self

    def limit(self, n):
        self._limit = int(n)
        return self

    def _matches(self, row: dict) -> bool:
        return all(fn(row) for fn in self._filters)

    def execute(self):
        if self._op == "insert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            inserted = []
            for item in items:
                rec = dict(item)
                rec.setdefault("id", str(uuid.uuid4()))
                rec.setdefault("created_at", datetime.now(timezone.utc).isoformat())
                self._rows.append(rec)
                inserted.append(rec)
            return MagicMock(data=inserted)

        if self._op == "upsert":
            rec = dict(self._payload)
            key = "user_id" if "user_id" in rec else "id"
            existing = next((r for r in self._rows if r.get(key) == rec.get(key)), None)
            if existing is not None:
                existing.update(rec)
                return MagicMock(data=[existing])
            self._rows.append(rec)
            return MagicMock(data=[rec])

        if self._op == "update":
            updated = []
            for r in self._rows:
                if self._matches(r):
                    r.update(self._payload or {})
                    updated.append(r)
            return MagicMock(data=updated)

        if self._op == "delete":
            kept = []
            deleted = []
            for r in self._rows:
                if self._matches(r):
                    deleted.append(r)
                else:
                    kept.append(r)
            self._rows[:] = kept
            return MagicMock(data=deleted)

        matched = [dict(r) for r in self._rows if self._matches(r)]
        if self._order_col:
            matched.sort(
                key=lambda r: str(r.get(self._order_col) or ""),
                reverse=self._order_desc,
            )
        if self._limit is not None:
            matched = matched[: self._limit]
        return MagicMock(data=matched)


class _StatefulUow:
    def __init__(self, users: list[User] | None = None, tables: dict[str, list[dict]] | None = None):
        self._users = {u.id: u for u in (users or [])}
        self.tables: dict[str, list[dict]] = {
            "auth_verification_tokens": [],
            "hr_staff_profiles": [],
            "hr_branch_transfer_history": [],
            "app_users": [],
            "branches": [],
            "groups": [],
            "clients": [],
            "loans": [],
            "am_branch_assignments": [],
            "user_roles": [],
            "roles": [],
            "audit_logs": [],
        }
        if tables:
            for k, v in tables.items():
                self.tables[k] = [dict(r) for r in v]

        self.users = MagicMock()
        self.users.find_all.side_effect = lambda: list(self._users.values())
        self.users.find_by_id.side_effect = lambda uid: self._users.get(uid)
        self.users.find_by_username.side_effect = lambda uname: next(
            (u for u in self._users.values() if u.username.lower() == str(uname).strip().lower()),
            None,
        )

        def _update_extra(uid, new_extra):
            if uid in self._users:
                self._users[uid].extra_fields = dict(new_extra)
                return True
            return False

        def _update_pw(uname, new_hash):
            for u in self._users.values():
                if u.username.lower() == str(uname).strip().lower():
                    u.password_hash = new_hash
                    return True
            return False

        self.users.update_extra_fields.side_effect = _update_extra
        self.users.update_password.side_effect = _update_pw
        self.users.update_last_login.return_value = True

        self.login_history = MagicMock()
        self.login_history.find_by_user.return_value = []
        self.login_history.find_recent.return_value = []
        self.login_history.record.return_value = None

        self.client = MagicMock()
        self.client.table.side_effect = lambda name: _InMemoryTableQuery(
            self.tables.setdefault(name, [])
        )


def _make_domain_user(
    *,
    uid: str | None = None,
    username: str = "bm_user",
    role: str = "Branch Manager",
    branch_id: str | None = "b-1",
    branch_name: str = "Ogijo",
    password: str = "OldPass@2026",
    extra_fields: dict | None = None,
    assigned_branch_ids: list[str] | None = None,
    email: str | None = None,
    is_active: bool = True,
) -> User:
    u = User(
        id=uid or str(uuid.uuid4()),
        username=username,
        full_name=f"{username} Full",
        role=role,
        branch_id=branch_id,
        branch_name=branch_name,
        password_hash=hash_password(password),
        created_at=datetime.now(timezone.utc),
        is_active=is_active,
        extra_fields=dict(extra_fields or {}),
    )
    if assigned_branch_ids is not None:
        u.assigned_branch_ids = list(assigned_branch_ids)
    if email:
        u.email = email
    return u


def _current_from_domain(u: User) -> CurrentUser:
    extra = dict(u.extra_fields or {})
    return CurrentUser(
        id=u.id,
        username=u.username,
        role=u.role,
        branch=u.branch_name or "",
        branch_id=u.branch_id or "",
        full_name=u.full_name,
        email=str(extra.get("email") or ""),
        email_verified=bool(extra.get("email_verified", False)),
        mfa_enabled=bool(extra.get("mfa_enabled", False)),
        mfa_method=str(extra.get("mfa_method") or ""),
        assigned_branch_ids=list(getattr(u, "assigned_branch_ids", []) or []),
    )


@pytest.fixture(autouse=True)
def _clean_overrides():
    app.dependency_overrides.clear()
    invalidate_user_session_cache()
    yield
    app.dependency_overrides.clear()
    invalidate_user_session_cache()


# =============================================================================
# 1. RESEND EMAIL DELIVERY & OTP LIFECYCLE TESTS
# =============================================================================

def test_email_service_fail_closed_and_resend_https(monkeypatch):
    assert mask_email("john.doe@gmail.com") == "j****e@gmail.com"
    monkeypatch.delenv("RESEND_API_KEY", raising=False)
    monkeypatch.delenv("RESEND_FROM_EMAIL", raising=False)
    assert EmailService.is_configured() is False

    with pytest.raises(EmailNotConfiguredError):
        EmailService.send_email_verification_otp(
            to_email="staff@gmail.com",
            full_name="Ada",
            code="123456",
        )

    monkeypatch.setenv("RESEND_API_KEY", "re_test_key")
    monkeypatch.setenv("RESEND_FROM_EMAIL", "ICARE <security@icare.ng>")
    assert EmailService.is_configured() is True

    fake_resp = MagicMock(status_code=200)
    fake_resp.json.return_value = {"id": "email_123"}
    with patch("services.email_service.httpx.post", return_value=fake_resp) as mock_post:
        res = EmailService.send_login_2fa_otp(
            to_email="staff@gmail.com",
            full_name="Ada",
            code="654321",
        )
    assert res["id"] == "email_123"
    sent_payload = mock_post.call_args.kwargs["json"]
    assert sent_payload["to"] == ["staff@gmail.com"]
    assert "654321" in sent_payload["html"]


def test_otp_service_cooldown_ttl_single_use_and_max_attempts():
    uow = _StatefulUow()
    code = OtpService.issue_otp(
        uow,
        user_id="u-1",
        purpose=PURPOSE_EMAIL_VERIFY,
        target_email="staff@gmail.com",
        enforce_cooldown=True,
    )
    assert len(code) == 6 and code.isdigit()

    # Stored row is HMAC-hashed, never raw plaintext code
    stored = uow.tables["auth_verification_tokens"][0]
    assert stored["code_hash"] != code

    # 60s cooldown rejects immediate reissue
    with pytest.raises(OtpCooldownError) as exc:
        OtpService.issue_otp(
            uow,
            user_id="u-1",
            purpose=PURPOSE_EMAIL_VERIFY,
            target_email="staff@gmail.com",
            enforce_cooldown=True,
        )
    assert 1 <= exc.value.retry_after_seconds <= OTP_RESEND_COOLDOWN_SECONDS + 1

    # 5 invalid attempts consume and lock the token
    for _ in range(5):
        ok, _, _ = OtpService.verify_otp(
            uow, user_id="u-1", purpose=PURPOSE_EMAIL_VERIFY, code="000000"
        )
        assert ok is False

    # Even the previously valid code is now exhausted
    ok_after, _, msg_after = OtpService.verify_otp(
        uow, user_id="u-1", purpose=PURPOSE_EMAIL_VERIFY, code=code
    )
    assert ok_after is False
    assert "new code" in msg_after.lower()

    # Issue a fresh OTP (bypass cooldown) and verify single-use consumption
    code2 = OtpService.issue_otp(
        uow,
        user_id="u-1",
        purpose=PURPOSE_LOGIN_2FA_EMAIL,
        target_email="staff@gmail.com",
        enforce_cooldown=False,
        ttl_seconds=600,
    )
    ok2, _, _ = OtpService.verify_otp(
        uow, user_id="u-1", purpose=PURPOSE_LOGIN_2FA_EMAIL, code=code2
    )
    assert ok2 is True
    ok_replay, _, _ = OtpService.verify_otp(
        uow, user_id="u-1", purpose=PURPOSE_LOGIN_2FA_EMAIL, code=code2
    )
    assert ok_replay is False

    # Expired OTP rejects
    code_exp = OtpService.issue_otp(
        uow,
        user_id="u-1",
        purpose=PURPOSE_PASSWORD_RESET,
        target_email="staff@gmail.com",
        enforce_cooldown=False,
    )
    uow.tables["auth_verification_tokens"][-1]["expires_at"] = (
        datetime.now(timezone.utc) - timedelta(minutes=1)
    ).isoformat()
    ok_exp, _, msg_exp = OtpService.verify_otp(
        uow, user_id="u-1", purpose=PURPOSE_PASSWORD_RESET, code=code_exp
    )
    assert ok_exp is False
    assert "expired" in msg_exp.lower()


# =============================================================================
# 2. EMAIL VERIFICATION, OPTIONAL EMAIL 2FA, FORGOT PASSWORD & SESSION REVOKE
# =============================================================================

@patch("api.routes.auth.AuditLogService")
@patch("api.routes.auth.EmailService.send_email_verification_otp")
@patch("api.routes.auth.EmailService.send_login_2fa_otp")
def test_email_verification_and_email_otp_2fa_login_flow(
    mock_send_2fa, mock_send_verify, mock_audit
):
    captured_verify_code = {}
    captured_2fa_code = {}
    mock_send_verify.side_effect = lambda **kw: captured_verify_code.__setitem__("code", kw["code"])
    mock_send_2fa.side_effect = lambda **kw: captured_2fa_code.__setitem__("code", kw["code"])

    bm = _make_domain_user(username="bm_verify_flow", role="Branch Manager")
    co = _make_domain_user(username="co_locked_2fa", role="Credit Officer")
    uow = _StatefulUow(users=[bm, co])
    app.dependency_overrides[get_uow] = lambda: uow

    # 1. CO is blocked from Email 2FA
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(co)
    assert client.post("/api/v1/auth/email-2fa/enable").status_code == 403

    # 2. BM cannot enable Email 2FA before verifying email
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(bm)
    assert client.post("/api/v1/auth/email-2fa/enable").status_code == 400

    # 3. Verify BM email via OTP
    req_resp = client.post(
        "/api/v1/auth/email/request-verification",
        json={"email": "bm.ogijo@gmail.com"},
    )
    assert req_resp.status_code == 200
    assert req_resp.json()["masked_email"] == "b****o@gmail.com"
    assert len(captured_verify_code["code"]) == 6

    conf_resp = client.post(
        "/api/v1/auth/email/confirm-verification",
        json={"email": "bm.ogijo@gmail.com", "code": captured_verify_code["code"]},
    )
    assert conf_resp.status_code == 200
    assert conf_resp.json()["user"]["email_verified"] is True

    # 4. Enable Email 2FA -> returns 8 backup codes
    en_resp = client.post("/api/v1/auth/email-2fa/enable")
    assert en_resp.status_code == 200
    en_body = en_resp.json()
    assert en_body["mfa_method"] == "email_otp"
    assert len(en_body["backup_codes"]) == 8

    # 5. Sign in triggers Email OTP 2FA challenge
    login_resp = client.post(
        "/api/v1/auth/login",
        json={"username": "bm_verify_flow", "password": "OldPass@2026"},
    )
    assert login_resp.status_code == 200
    lb = login_resp.json()
    assert lb["mfa_required"] is True
    assert lb["mfa_method"] == "email_otp"
    assert lb["mfa_destination"] == "b****o@gmail.com"
    mfa_token = lb["mfa_token"]
    assert len(captured_2fa_code["code"]) == 6

    # 6. Immediate resend respects 60s cooldown (429), then succeeds once cooldown elapses
    resend_cool = client.post("/api/v1/auth/mfa/resend", json={"mfa_token": mfa_token})
    assert resend_cool.status_code == 429
    uow.tables["auth_verification_tokens"][-1]["created_at"] = (
        datetime.now(timezone.utc) - timedelta(seconds=65)
    ).isoformat()
    resend_resp = client.post("/api/v1/auth/mfa/resend", json={"mfa_token": mfa_token})
    assert resend_resp.status_code == 200
    assert resend_resp.json()["mfa_destination"] == "b****o@gmail.com"

    # 7. Complete MFA challenge with latest OTP
    chal_resp = client.post(
        "/api/v1/auth/mfa/challenge",
        json={"mfa_token": mfa_token, "code": captured_2fa_code["code"]},
    )
    assert chal_resp.status_code == 200
    assert chal_resp.json()["access_token"] is not None

    # 8. First-time initial password change also dispatches Email OTP if Email 2FA is active
    bm.extra_fields["must_change_password"] = True
    temp_tok = generate_password_change_token(bm.id, bm.username)
    captured_2fa_code.clear()
    init_resp = client.post(
        "/api/v1/auth/change-initial-password",
        json={
            "temp_token": temp_tok,
            "current_password": "OldPass@2026",
            "new_password": "RotatedPass#2026",
        },
    )
    assert init_resp.status_code == 200
    ib = init_resp.json()
    assert ib["mfa_required"] is True
    assert ib["mfa_method"] == "email_otp"
    assert ib["mfa_destination"] == "b****o@gmail.com"
    assert len(captured_2fa_code["code"]) == 6

    # 9. Disable Email 2FA requires current password
    assert (
        client.post(
            "/api/v1/auth/email-2fa/disable",
            json={"password": "WrongPassword"},
        ).status_code
        == 401
    )
    assert (
        client.post(
            "/api/v1/auth/email-2fa/disable",
            json={"password": "RotatedPass#2026"},
        ).status_code
        == 200
    )
    assert bm.extra_fields.get("mfa_enabled") is None


@patch("api.routes.auth.AuditLogService")
@patch("api.routes.auth.EmailService.is_configured", return_value=True)
@patch("api.routes.auth.EmailService.send_password_reset_otp")
@patch("api.routes.auth.EmailService.send_password_changed_alert")
def test_forgot_password_anti_enumeration_and_confirm_flow(
    mock_alert, mock_send_reset, _mock_cfg, _mock_audit
):
    issued_codes = []
    mock_send_reset.side_effect = lambda **kw: issued_codes.append(kw["code"])

    verified_hr = _make_domain_user(
        username="hr_verified",
        role="HR",
        extra_fields={"email": "hr.lead@gmail.com", "email_verified": True},
    )
    co_user = _make_domain_user(
        username="co_verified",
        role="Credit Officer",
        extra_fields={"email": "co.field@gmail.com", "email_verified": True},
    )
    uow = _StatefulUow(users=[verified_hr, co_user])
    app.dependency_overrides[get_uow] = lambda: uow

    # Anti-enumeration: unknown user, CO user, and verified HR all get identical 200 generic response
    r_unknown = client.post("/api/v1/auth/forgot-password/request", json={"identifier": "nobody_999"})
    r_co = client.post("/api/v1/auth/forgot-password/request", json={"identifier": "co_verified"})
    r_hr = client.post("/api/v1/auth/forgot-password/request", json={"identifier": "hr_verified"})
    assert r_unknown.status_code == r_co.status_code == r_hr.status_code == 200
    assert r_unknown.json()["message"] == r_co.json()["message"] == r_hr.json()["message"]
    assert len(issued_codes) == 1  # Only non-CO verified account received an email

    # Short whitespace password fails 422 BEFORE consuming the OTP
    r_short = client.post(
        "/api/v1/auth/forgot-password/confirm",
        json={"identifier": "hr.lead@gmail.com", "code": issued_codes[0], "new_password": "  abc  "},
    )
    assert r_short.status_code == 422

    # Same valid OTP still succeeds with strong password and triggers security alert email
    r_ok = client.post(
        "/api/v1/auth/forgot-password/confirm",
        json={"identifier": "hr.lead@gmail.com", "code": issued_codes[0], "new_password": "StrongReset#2026"},
    )
    assert r_ok.status_code == 200
    mock_alert.assert_called_once()


@patch("api.routes.auth.AuditLogService")
def test_revoke_other_sessions_rotates_token_safely(mock_audit):
    bm = _make_domain_user(username="bm_sessions", role="Branch Manager")
    uow = _StatefulUow(users=[bm])
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(bm)

    with patch("auth.session_cache.time.sleep"):
        resp = client.post("/api/v1/auth/sessions/revoke-others")
    assert resp.status_code == 200
    body = resp.json()
    assert body["success"] is True
    assert body["access_token"] is not None
    # New token validates cleanly; earlier epoch is active in revocation store
    assert validate_session_token(body["access_token"]) is not None
    assert get_revocation_store().get_user_revocation_epoch(bm.id) is not None


# =============================================================================
# 3. HR GOVERNANCE, PROTECTED ROLES & FINANCIAL AUDIT BLOCK
# =============================================================================

@pytest.mark.parametrize(
    "protected_role",
    ["Super Admin", "Admin", "Director", "Auditor"],
)
def test_hr_blocked_from_creating_or_modifying_protected_roles(protected_role):
    hr = _make_domain_user(username="hr_officer", role="HR", branch_id=None, branch_name="Head Office")
    target = _make_domain_user(
        username=f"target_{protected_role.lower().replace(' ', '_')}",
        role=protected_role,
        branch_id=None,
        branch_name="Head Office",
    )
    uow = _StatefulUow(users=[hr, target])

    with patch("database.repositories.unit_of_work.SupabaseUnitOfWork") as mock_uow_cls:
        mock_uow_cls.return_value.__enter__.return_value = uow

        res_create = UserService.create_user(
            username="new_prot",
            full_name="Protected",
            password="Password123!",
            role=protected_role,
            branch_name=None,
            requesting_user=hr,
        )
        assert res_create["success"] is False

        res_toggle = UserService.deactivate_user(target.id, requesting_user=hr)
        assert res_toggle["success"] is False

        res_pw = UserService.reset_password(target.username, "Password123!", requesting_user=hr)
        assert res_pw["success"] is False

        res_edit = UserService.update_user_profile_admin(
            target.id, full_name="Hijack", requesting_user=hr
        )
        assert res_edit["success"] is False

    # HTTP route checks for HR: reset-user 2FA & revoke-sessions & dossier PUT must return 403
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(hr)
    assert client.post("/api/v1/auth/mfa/reset-user", json={"user_id": target.id}).status_code == 403
    assert client.post(f"/api/v1/users/{target.id}/revoke-sessions").status_code == 403
    assert client.put(f"/api/v1/hr/staff/{target.id}/dossier", json={"job_title": "Test"}).status_code == 403


def test_regular_admin_cannot_touch_super_admin_and_blind_reset_rules():
    reg_admin = _make_domain_user(username="admin_regular", role="Admin", branch_id=None, branch_name="Head Office")
    super_admin = _make_domain_user(username="Master", role="Super Admin", branch_id=None, branch_name="Head Office")
    bm_verified = _make_domain_user(
        username="bm_with_email",
        role="Branch Manager",
        extra_fields={"email": "bm.verified@gmail.com", "email_verified": True},
    )
    co_verified = _make_domain_user(
        username="co_with_email",
        role="Credit Officer",
        extra_fields={"email": "co.verified@gmail.com", "email_verified": True},
    )
    am = _make_domain_user(
        username="am_area",
        role="Area Manager",
        branch_id=None,
        assigned_branch_ids=["b-1"],
    )
    uow = _StatefulUow(users=[reg_admin, super_admin, bm_verified, co_verified, am])

    with patch("database.repositories.unit_of_work.SupabaseUnitOfWork") as mock_uow_cls:
        mock_uow_cls.return_value.__enter__.return_value = uow
        assert UserService.reset_password("Master", "Password123!", requesting_user=reg_admin)["success"] is False
        assert UserService.deactivate_user(super_admin.id, requesting_user=reg_admin)["success"] is False

        # Blind temporary reset on verified non-CO is blocked for AM/HR/regular Admin
        assert UserService.reset_password("bm_with_email", "TempPass#99", requesting_user=am)["success"] is False
        assert UserService.reset_password("bm_with_email", "TempPass#99", requesting_user=reg_admin)["success"] is False
        # Super Admin retains emergency break-glass override
        assert UserService.reset_password("bm_with_email", "TempPass#99", requesting_user=super_admin)["success"] is True

        # CO remains supervisor-managed
        assert UserService.reset_password("co_with_email", "OfficerTemp#99", requesting_user=am)["success"] is True

    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(reg_admin)
    assert client.post("/api/v1/auth/mfa/reset-user", json={"user_id": super_admin.id}).status_code == 403

    # Supervisory /users/password-reset/send-otp checks
    with patch("database.repositories.unit_of_work.SupabaseUnitOfWork") as mock_uow_cls, \
         patch("services.email_service.EmailService.send_password_reset_otp") as mock_send:
        mock_uow_cls.return_value.__enter__.return_value = uow
        app.dependency_overrides[get_current_user] = lambda: _current_from_domain(am)
        ok_send = client.post("/api/v1/users/password-reset/send-otp", json={"username": "bm_with_email"})
        assert ok_send.status_code == 200
        mock_send.assert_called_once()

        hr_usr = _make_domain_user(username="hr_otp", role="HR", branch_id=None, branch_name="Head Office")
        app.dependency_overrides[get_current_user] = lambda: _current_from_domain(hr_usr)
        assert client.post("/api/v1/users/password-reset/send-otp", json={"username": "Master"}).status_code == 403

        app.dependency_overrides[get_current_user] = lambda: _current_from_domain(
            _make_domain_user(username="bm_other", role="Branch Manager", branch_id="b-1")
        )
        assert client.post("/api/v1/users/password-reset/send-otp", json={"username": "bm_with_email"}).status_code == 403


def test_hr_strictly_blocked_from_financial_audit_and_gets_hr_dashboard_and_dossier():
    hr = _make_domain_user(username="hr_gov", role="HR", branch_id=None, branch_name="Head Office")
    bm = _make_domain_user(username="bm_ogijo", role="Branch Manager", branch_id="b-1", branch_name="Ogijo")
    co = _make_domain_user(
        username="co_ogijo",
        role="Credit Officer",
        branch_id="b-1",
        branch_name="Ogijo",
        extra_fields={"email": "co@icare.ng", "email_verified": False},
    )
    uow = _StatefulUow(
        users=[hr, bm, co],
        tables={
            "branches": [{"branch_id": "b-1", "name": "Ogijo"}],
            "hr_branch_transfer_history": [
                {
                    "id": "tr-1",
                    "user_id": co.id,
                    "from_branch_id": None,
                    "to_branch_id": "b-1",
                    "from_role": None,
                    "to_role": "Credit Officer",
                    "effective_date": "2026-12-01",
                    "reason": "Initial posting",
                    "transferred_by": hr.id,
                    "created_at": "2026-12-01T09:00:00Z",
                }
            ],
        },
    )
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(hr)

    # Financial audit endpoints strictly reject HR
    assert client.get("/api/v1/audit/meta").status_code == 403
    assert client.get("/api/v1/audit/integrity-6way").status_code == 403
    assert client.get("/api/v1/audit/export-csv?ledger=fees").status_code == 403

    # HR Dashboard works cleanly
    dash_resp = client.get("/api/v1/hr/dashboard")
    assert dash_resp.status_code == 200
    db = dash_resp.json()
    assert db["total_staff"] == 3
    assert db["active_staff"] == 3
    assert db["email_2fa_enabled_count"] == 0

    # HR creates and reads CO dossier; BM gets read-only dossier (can_edit=False, PUT=403)
    with patch("services.hr_service.AuditLogService.log_user_action"):
        put_resp = client.put(
            f"/api/v1/hr/staff/{co.id}/dossier",
            json={
                "employee_code": "IC-2026-099",
                "job_title": "Field Credit Officer",
                "employment_type": "Full-Time",
                "employment_status": "Active",
                "hire_date": "2026-02-01",
                "guarantor_name": "Chief Ade",
            },
        )
    assert put_resp.status_code == 200
    assert put_resp.json()["dossier"]["employee_code"] == "IC-2026-099"
    assert put_resp.json()["can_edit"] is True

    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(bm)
    bm_get = client.get(f"/api/v1/hr/staff/{co.id}/dossier")
    assert bm_get.status_code == 200
    assert bm_get.json()["can_edit"] is False
    assert client.put(f"/api/v1/hr/staff/{co.id}/dossier", json={"job_title": "X"}).status_code == 403

    # HR transfers endpoint returns posting record cleanly
    app.dependency_overrides[get_current_user] = lambda: _current_from_domain(hr)
    tr_resp = client.get("/api/v1/hr/transfers")
    assert tr_resp.status_code == 200
    assert len(tr_resp.json()["items"]) == 1
    assert tr_resp.json()["items"][0]["to_branch_name"] == "Ogijo"


# =============================================================================
# 4. AREA MANAGER GROUPS/MEMBERS SCOPING & ATOMIC PORTFOLIO TRANSFER / SWAP
# =============================================================================

def test_am_groups_directory_scoping_and_portfolio_transfer_swap():
    am = _current_from_domain(
        _make_domain_user(
            uid="am-1",
            username="AM_Area",
            role="Area Manager",
            branch_id=None,
            assigned_branch_ids=["b-1"],
        )
    )
    co1_id = str(uuid.uuid4())
    co2_id = str(uuid.uuid4())
    uow = _StatefulUow(
        tables={
            "branches": [
                {"branch_id": "b-1", "name": "Ogijo", "is_operational": True, "is_deleted": False},
                {"branch_id": "b-2", "name": "Unassigned Branch", "is_operational": True, "is_deleted": False},
            ],
            "roles": [{"role_id": "r-co", "name": "Credit Officer"}],
            "user_roles": [
                {"user_id": co1_id, "role_id": "r-co"},
                {"user_id": co2_id, "role_id": "r-co"},
            ],
            "app_users": [
                {
                    "id": co1_id,
                    "username": "co1",
                    "full_name": "Officer One",
                    "branch_id": "b-1",
                    "is_active": True,
                    "is_deleted": False,
                    "user_roles": [{"roles": {"name": "Credit Officer"}}],
                },
                {
                    "id": co2_id,
                    "username": "co2",
                    "full_name": "Officer Two",
                    "branch_id": "b-1",
                    "is_active": True,
                    "is_deleted": False,
                    "user_roles": [{"roles": {"name": "Credit Officer"}}],
                },
            ],
            "groups": [
                {"group_id": "g-1", "branch_id": "b-1", "officer_id": co1_id, "name": "Unity Group", "is_deleted": False},
                {"group_id": "g-2", "branch_id": "b-1", "officer_id": co2_id, "name": "Victory Group", "is_deleted": False},
            ],
            "clients": [
                {"client_id": "c-1", "branch_id": "b-1", "officer_id": co1_id, "group_id": "g-1", "is_deleted": False},
                {"client_id": "c-2", "branch_id": "b-1", "officer_id": co1_id, "group_id": None, "is_deleted": False},
                {"client_id": "c-3", "branch_id": "b-1", "officer_id": co2_id, "group_id": "g-2", "is_deleted": False},
            ],
            "loans": [
                {"loan_id": "l-1", "client_id": "c-1", "branch_id": "b-1", "officer_id": co1_id, "status": "Active", "is_deleted": False},
                {"loan_id": "l-2", "client_id": "c-3", "branch_id": "b-1", "officer_id": co2_id, "status": "Active", "is_deleted": False},
            ],
        }
    )

    def _rpc_exec(fn_name, params):
        assert fn_name == "execute_officer_portfolio_transfer"
        mock_res = MagicMock()
        mock_res.data = {
            "mode": params["p_mode"],
            "branch_id": params["p_branch_id"],
            "groups_updated": 2 if params["p_mode"] == "SWAP" else 1,
            "clients_updated": 3 if params["p_mode"] == "SWAP" else 2,
            "memberships_updated": 3 if params["p_mode"] == "SWAP" else 2,
            "loans_updated": 2 if params["p_mode"] == "SWAP" else 1,
        }
        res_wrap = MagicMock()
        res_wrap.execute.return_value = mock_res
        return res_wrap

    uow.client.rpc.side_effect = _rpc_exec

    # Unassigned branch raises PermissionError for AM
    with pytest.raises(PermissionError):
        GroupDirectoryService.preview_portfolio_transfer(
            uow,
            am,
            mode="transfer",
            branch_id="b-2",
            from_officer_id=co1_id,
            to_officer_id=co2_id,
            include_ungrouped=True,
        )

    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides[get_current_user] = lambda: am

    # Preview on assigned branch returns accurate counts
    prev = client.post(
        "/api/v1/bm/directory/portfolio/preview",
        json={
            "mode": "swap",
            "branch_id": "b-1",
            "from_officer_id": co1_id,
            "to_officer_id": co2_id,
            "include_ungrouped": True,
        },
    )
    assert prev.status_code == 200
    pb = prev.json()
    assert pb["from_officer"]["groups_count"] == 1
    assert pb["from_officer"]["affected_clients_count"] == 2
    assert pb["from_officer"]["open_loans_count"] == 1
    assert pb["to_officer"]["groups_count"] == 1

    # Execute SWAP calls atomic RPC cleanly
    with patch.object(GroupDirectoryService, "_record_audit"):
        exec_resp = client.post(
            "/api/v1/bm/directory/portfolio/execute",
            json={
                "mode": "swap",
                "branch_id": "b-1",
                "from_officer_id": co1_id,
                "to_officer_id": co2_id,
                "include_ungrouped": True,
                "reason": "Annual officer rotation",
            },
        )
    assert exec_resp.status_code == 200
    eb = exec_resp.json()
    assert eb["success"] is True
    assert eb["mode"] == "swap"
    assert eb["groups_updated"] == 2
    assert eb["loans_updated"] == 2
