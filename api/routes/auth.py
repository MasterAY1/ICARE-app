"""
Authentication and MFA Route Adapter for ICARE Core Banking.
Reuses SupabaseUnitOfWork, RBACScopeService, and RFC 6238 MFA Service.
Complies with Strict Zero-Emoji Governance.
"""
from datetime import datetime, timezone
import hashlib
import io
import re
from typing import Any, Dict, List, Optional, Tuple
from fastapi import APIRouter, Depends, File, HTTPException, Header, Request, Response, UploadFile, status
from PIL import Image, ImageOps

from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, CurrentUser, is_super_admin_role
from api.schemas.auth import (
    LoginRequest,
    LoginResponse,
    SessionMeResponse,
    UserInfo,
    MFASetupResponse,
    MFAActivateRequest,
    MFAChallengeRequest,
    MFADisableRequest,
    MFAResetUserRequest,
    MFAStatusResponse,
    GenericMFAActionResponse,
    ChangeInitialPasswordRequest,
    ProfileUpdateRequest,
    ProfileLoginActivityItem,
    ProfileResponse,
    ProfileUpdateResponse,
    AvatarUploadResponse,
    ChangeOwnPasswordRequest,
    ChangeOwnPasswordResponse,
    EmailVerificationRequest,
    EmailVerificationRequestResponse,
    EmailVerificationConfirmRequest,
    EmailVerificationConfirmResponse,
    Email2FAEnableResponse,
    MFAResendRequest,
    MFAResendResponse,
    ForgotPasswordRequest,
    ForgotPasswordConfirmRequest,
    RevokeOtherSessionsResponse,
)
from auth.cookies import (
    SESSION_COOKIE_NAME,
    is_cookie_auth_mode,
    set_auth_cookies,
    ensure_csrf_cookie,
    clear_auth_cookies,
)
from auth.password import verify_password, hash_password
from auth.session import (
    generate_session_token,
    generate_password_change_token,
    validate_password_change_token,
)
from auth.session_cache import invalidate_user_session_cache
from auth.token_store import get_revocation_store
from services.rate_limiter import get_auth_rate_limiter, extract_client_ip
from services.rbac_scope_service import RBACScopeService, UnknownRoleError
from services.email_service import (
    EmailService,
    EmailDeliveryError,
    EmailNotConfiguredError,
    mask_email,
)
from services.otp_service import (
    OtpService,
    OtpCooldownError,
    OtpError,
    OtpSchemaNotReadyError,
    PURPOSE_EMAIL_VERIFY,
    PURPOSE_LOGIN_2FA_EMAIL,
    PURPOSE_PASSWORD_RESET,
)
from auth.mfa import (
    generate_totp_secret,
    verify_totp_code,
    generate_backup_codes,
    hash_backup_code,
    verify_and_consume_backup_code,
    generate_otpauth_uri,
    generate_mfa_challenge_token,
    validate_mfa_challenge_token,
)
from config.roles import ROLE_SUPER_ADMIN, ROLE_ADMIN, ROLE_DIRECTOR, ROLE_AUDITOR
from services.audit_log_service import AuditLogService

router = APIRouter(prefix="/api/v1/auth", tags=["Authentication"])


def _build_user_info(user, uow: SupabaseUnitOfWork) -> UserInfo:
    """Extracts authoritative UserInfo with AM branch assignments, allowed products, and personal profile fields."""
    from config.roles import get_role_org_scope, is_non_branch_label

    org_scope = str(getattr(user, "org_scope", "") or "").strip().upper()
    if org_scope not in ("HEAD_OFFICE", "AREA", "BRANCH"):
        org_scope = get_role_org_scope(getattr(user, "role", ""))

    assigned_branches = []
    assigned_branch_ids = []
    if user.role in ["Area Manager", "AM", "AREA_MANAGER"]:
        try:
            assignments = uow.users.load_am_assignments(user.id)
            assigned_branches = [a["name"] for a in assignments if a.get("name")]
            assigned_branch_ids = [a["branch_id"] for a in assignments if a.get("branch_id")]
        except Exception:
            assigned_branches = []
            assigned_branch_ids = []

    extra = getattr(user, "extra_fields", None)
    if not isinstance(extra, dict):
        extra = {}

    allowed_prods = extra.get("allowed_products", []) or []
    prefs = extra.get("preferences")
    if not isinstance(prefs, dict):
        prefs = {}

    raw_bname = str(getattr(user, "branch_name", "") or "").strip()
    if is_non_branch_label(raw_bname):
        raw_bname = ""
    raw_bid = str(getattr(user, "branch_id", "") or "").strip()
    if raw_bid.lower() in ("none", "null"):
        raw_bid = ""
    display_branch = raw_bname if raw_bname else ("Head Office" if org_scope in ("HEAD_OFFICE", "AREA") else "")

    mfa_enabled = bool(extra.get("mfa_enabled", False))
    mfa_method = str(
        extra.get("mfa_method")
        or ("totp" if extra.get("mfa_secret") else ("email_otp" if mfa_enabled else ""))
    )

    return UserInfo(
        id=user.id,
        username=user.username,
        full_name=user.full_name or user.username,
        role=user.role,
        branch=display_branch,
        branch_id=raw_bid,
        org_scope=org_scope,
        head_office_unit_id=getattr(user, "head_office_unit_id", None),
        head_office_unit_name=getattr(user, "head_office_unit_name", None) or None,
        head_office_unit_code=getattr(user, "head_office_unit_code", None) or None,
        assigned_branches=assigned_branches,
        assigned_branch_ids=assigned_branch_ids,
        allowed_products=allowed_prods,
        phone=str(extra.get("phone") or ""),
        email=str(getattr(user, "email", None) or extra.get("email") or ""),
        email_verified=bool(extra.get("email_verified", False)),
        email_verified_at=str(extra.get("email_verified_at")) if extra.get("email_verified_at") else None,
        avatar_url=str(extra.get("avatar_url") or ""),
        bio=str(extra.get("bio") or ""),
        mfa_enabled=mfa_enabled,
        mfa_method=mfa_method,
        password_changed_at=str(extra.get("password_changed_at")) if extra.get("password_changed_at") else None,
        is_misc_savings_manager=bool(extra.get("is_misc_savings_manager", False)),
        created_at=user.created_at.isoformat() if getattr(user, "created_at", None) else None,
        last_login=user.last_login.isoformat() if getattr(user, "last_login", None) else None,
        preferences=prefs,
    )


def _parse_client_ua(request: Optional[Request]) -> Tuple[str, str, str]:
    """Extracts browser, OS, and device summary cleanly from User-Agent header."""
    if request is None:
        return ("Unknown", "Unknown", "Web/Desktop")
    ua = str(request.headers.get("user-agent") or "").strip()
    if not ua:
        return ("Unknown", "Unknown", "Web/Desktop")
    low = ua.lower()
    if "edg/" in low:
        browser = "Edge"
    elif "chrome/" in low and "safari/" in low:
        browser = "Chrome"
    elif "firefox/" in low:
        browser = "Firefox"
    elif "safari/" in low and "chrome/" not in low:
        browser = "Safari"
    elif "dart/" in low or "flutter" in low:
        browser = "ICARE App"
    else:
        browser = ua[:40]

    if "windows" in low:
        os_name = "Windows"
    elif "android" in low:
        os_name = "Android"
    elif "iphone" in low or "ipad" in low or "ios" in low:
        os_name = "iOS"
    elif "mac os" in low or "macintosh" in low:
        os_name = "macOS"
    elif "linux" in low:
        os_name = "Linux"
    else:
        os_name = "Other"

    if any(k in low for k in ("iphone", "android", "mobile")):
        device = "Mobile"
    elif any(k in low for k in ("ipad", "tablet")):
        device = "Tablet"
    else:
        device = "Desktop"
    return (browser, os_name, device)


def _session_ref_from_token(token: Optional[str]) -> str:
    if not token:
        return ""
    return hashlib.sha256(str(token).encode("utf-8")).hexdigest()[:32]


def _safe_record_login_history(
    uow: SupabaseUnitOfWork,
    request: Optional[Request],
    *,
    user_id: Optional[str],
    username: str,
    status_val: str,
    failed_attempts: int = 0,
    session_id: str = "",
) -> None:
    """Non-blocking insert into login_history so audit visibility matches legacy login flow."""
    try:
        browser, os_name, device = _parse_client_ua(request)
        ip_addr = extract_client_ip(request) if request is not None else None
        uow.login_history.record_login({
            "user_id": user_id,
            "username": username,
            "session_id": session_id,
            "failed_attempts": int(failed_attempts or 0),
            "ip_address": ip_addr,
            "device_name": device,
            "browser": browser,
            "operating_system": os_name,
            "status": status_val,
        })
    except Exception:
        pass


@router.post("/login", response_model=LoginResponse)
def login(payload: LoginRequest, request: Request, response: Response, uow: SupabaseUnitOfWork = Depends(get_uow)):
    """
    Authenticates user against app_users.
    If MFA is enabled for the user, issues a short-lived MFA challenge token.
    Otherwise, returns authoritative session token and user profile.
    Protected by IP and username-level sliding window rate limiting.
    """
    username = payload.username.strip()
    password = payload.password
    client_ip = extract_client_ip(request)
    limiter = get_auth_rate_limiter()

    # 1. Enforce rate limiting lockout check
    is_ip_locked, ip_retry = limiter.is_locked_out(client_ip)
    is_user_locked, user_retry = limiter.is_locked_out(username)
    if is_ip_locked or is_user_locked:
        retry_after = max(ip_retry, user_retry)
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many failed login attempts. Access temporarily locked. Try again in {retry_after} seconds.",
            headers={"Retry-After": str(retry_after)}
        )

    user = uow.users.find_by_username(username)
    if not user:
        limiter.record_failure(client_ip)
        limiter.record_failure(username)
        AuditLogService.log_login(username, "FAILURE", "User not found")
        _safe_record_login_history(uow, request, user_id=None, username=username, status_val="FAILURE", failed_attempts=1)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid credentials. Please try again."
        )

    if not user.is_active:
        AuditLogService.log_login(username, "FAILURE", "Account deactivated")
        _safe_record_login_history(uow, request, user_id=user.id, username=user.username, status_val="FAILURE", failed_attempts=1)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Account is deactivated. Contact administrator."
        )

    if not verify_password(password, user.password_hash):
        limiter.record_failure(client_ip)
        limiter.record_failure(username)
        AuditLogService.log_login(username, "FAILURE", "Invalid password")
        _safe_record_login_history(uow, request, user_id=user.id, username=user.username, status_val="FAILURE", failed_attempts=1)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid credentials. Please try again."
        )

    # Authentication succeeded: reset rate limit counters
    limiter.reset(client_ip)
    limiter.reset(username)

    extra = user.extra_fields if isinstance(user.extra_fields, dict) else {}

    # Check for first-time password rotation requirement for all non-CO staff roles
    try:
        normalized_role = RBACScopeService.normalize_role(user.role)
    except UnknownRoleError:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Account role is unrecognized. Contact administrator."
        )
    if normalized_role != "CO" and extra.get("must_change_password") is True:
        temp_token = generate_password_change_token(user.id, user.username)
        user_info = _build_user_info(user, uow)
        AuditLogService.log_login(username, "PASSWORD_CHANGE_REQUIRED", "Temporary password detected. First-time rotation required.")
        return LoginResponse(
            access_token=None,
            token_type="Bearer",
            user=user_info,
            mfa_required=False,
            mfa_token=None,
            password_change_required=True,
            temp_token=temp_token,
            message="Temporary password active. Set a personal password before proceeding."
        )

    if extra.get("mfa_enabled") is True:
        mfa_method = str(
            extra.get("mfa_method")
            or ("totp" if extra.get("mfa_secret") else "email_otp")
        ).strip().lower()
        mfa_token = generate_mfa_challenge_token(user.id, user.username)
        if mfa_method == "email_otp":
            dest_email = str(getattr(user, "email", None) or extra.get("email") or "").strip().lower()
            if not dest_email or not extra.get("email_verified", False):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Two-factor email verification is enabled but no verified email is on file. Contact HR or your Administrator to reset 2FA."
                )
            try:
                otp_code = OtpService.issue_otp(
                    uow,
                    user_id=user.id,
                    purpose=PURPOSE_LOGIN_2FA_EMAIL,
                    target_email=dest_email,
                    requested_ip=client_ip,
                    enforce_cooldown=False,
                )
                EmailService.send_login_2fa_otp(
                    to_email=dest_email,
                    full_name=user.full_name or user.username,
                    code=otp_code,
                )
            except OtpSchemaNotReadyError as exc:
                raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
            except EmailDeliveryError as exc:
                raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
            masked = mask_email(dest_email)
            AuditLogService.log_login(username, "MFA_CHALLENGE", f"Primary authentication succeeded; Email OTP sent to {masked}")
            return LoginResponse(
                access_token=None,
                token_type="Bearer",
                user=None,
                mfa_required=True,
                mfa_token=mfa_token,
                mfa_method="email_otp",
                mfa_destination=masked,
                password_change_required=False,
                temp_token=None,
                message=f"Enter the 6-digit verification code sent to {masked}.",
            )

        AuditLogService.log_login(username, "MFA_CHALLENGE", "Primary authentication succeeded; MFA challenge initiated")
        return LoginResponse(
            access_token=None,
            token_type="Bearer",
            user=None,
            mfa_required=True,
            mfa_token=mfa_token,
            mfa_method="totp",
            mfa_destination=None,
            password_change_required=False,
            temp_token=None,
        )

    # Standard non-MFA login
    try:
        uow.users.update_last_login(user.id)
    except Exception:
        pass

    AuditLogService.log_login(username, "SUCCESS", "User authenticated successfully")
    token = generate_session_token(user.id, user.username)
    _safe_record_login_history(
        uow,
        request,
        user_id=user.id,
        username=user.username,
        status_val="SUCCESS",
        failed_attempts=0,
        session_id=_session_ref_from_token(token),
    )
    csrf_token = set_auth_cookies(response, request, token)
    user_info = _build_user_info(user, uow)

    return LoginResponse(
        access_token=None if is_cookie_auth_mode(request) else token,
        token_type="Bearer",
        user=user_info,
        mfa_required=False,
        mfa_token=None,
        csrf_token=csrf_token,
    )


@router.post("/mfa/challenge", response_model=LoginResponse)
def mfa_challenge(
    payload: MFAChallengeRequest,
    request: Request,
    response: Response,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Validates a 6-digit TOTP code or backup code against a temporary MFA challenge token.
    On successful verification, completes login and returns authoritative session token.
    Protected by rate limiting.
    """
    client_ip = extract_client_ip(request)
    limiter = get_auth_rate_limiter()

    is_ip_locked, ip_retry = limiter.is_locked_out(client_ip)
    if is_ip_locked:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many failed verification attempts. Access temporarily locked. Try again in {ip_retry} seconds.",
            headers={"Retry-After": str(ip_retry)}
        )

    token_data = validate_mfa_challenge_token(payload.mfa_token)
    if not token_data:
        limiter.record_failure(client_ip)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="MFA challenge token is invalid or expired. Please log in again."
        )

    user_id = token_data.get("user_id")
    is_user_locked, user_retry = limiter.is_locked_out(user_id)
    if is_user_locked:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many failed verification attempts. Access temporarily locked. Try again in {user_retry} seconds.",
            headers={"Retry-After": str(user_retry)}
        )

    user = uow.users.find_by_id(user_id)
    if not user or not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User account is inactive or not found."
        )

    extra = dict(user.extra_fields or {})
    if not extra.get("mfa_enabled"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="MFA is not enabled for this user."
        )

    submitted_code = payload.code.strip()
    mfa_method = str(
        extra.get("mfa_method")
        or ("totp" if extra.get("mfa_secret") else "email_otp")
    ).strip().lower()
    mfa_secret = extra.get("mfa_secret", "")
    authenticated = False

    if mfa_method == "email_otp":
        dest_email = str(getattr(user, "email", None) or extra.get("email") or "").strip().lower()
        try:
            ok, _, _ = OtpService.verify_otp(
                uow,
                user_id=user.id,
                purpose=PURPOSE_LOGIN_2FA_EMAIL,
                code=submitted_code,
                expected_email=dest_email or None,
            )
        except OtpSchemaNotReadyError as exc:
            raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
        if ok:
            authenticated = True
        else:
            hashed_codes = extra.get("mfa_backup_codes", [])
            matched, remaining_hashes = verify_and_consume_backup_code(submitted_code, hashed_codes)
            if matched:
                authenticated = True
                extra["mfa_backup_codes"] = remaining_hashes
                try:
                    uow.users.update_extra_fields(user.id, extra)
                    invalidate_user_session_cache(user.id)
                except Exception:
                    pass
                AuditLogService.log_user_action(
                    action="MFA_BACKUP_CODE_USED",
                    target_user_id=user.id,
                    display_name=user.username,
                    new={"remaining_backup_codes": len(remaining_hashes)},
                )
    else:
        # Attempt TOTP verification with replay protection (+/- 30s window)
        if verify_totp_code(mfa_secret, submitted_code, window=1, user_id=user.id):
            authenticated = True
        else:
            # Attempt Backup Code verification (single-use)
            hashed_codes = extra.get("mfa_backup_codes", [])
            matched, remaining_hashes = verify_and_consume_backup_code(submitted_code, hashed_codes)
            if matched:
                authenticated = True
                extra["mfa_backup_codes"] = remaining_hashes
                try:
                    uow.users.update_extra_fields(user.id, extra)
                    invalidate_user_session_cache(user.id)
                except Exception:
                    pass
                AuditLogService.log_user_action(
                    action="MFA_BACKUP_CODE_USED",
                    target_user_id=user.id,
                    display_name=user.username,
                    new={"remaining_backup_codes": len(remaining_hashes)},
                )

    if not authenticated:
        limiter.record_failure(client_ip)
        limiter.record_failure(user_id)
        AuditLogService.log_login(user.username, "FAILURE", "Invalid MFA verification code")
        _safe_record_login_history(uow, request, user_id=user.id, username=user.username, status_val="FAILURE", failed_attempts=1)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired verification code. Check your code or recovery backup code."
        )

    # Success: reset limiter and consume MFA challenge token (single-use)
    limiter.reset(client_ip)
    limiter.reset(user_id)
    get_revocation_store().revoke_token(payload.mfa_token, ttl_seconds=300.0, user_id=user.id)

    try:
        uow.users.update_last_login(user.id)
    except Exception:
        pass

    AuditLogService.log_login(user.username, "SUCCESS", "User completed MFA authentication successfully")
    token = generate_session_token(user.id, user.username)
    _safe_record_login_history(
        uow,
        request,
        user_id=user.id,
        username=user.username,
        status_val="SUCCESS",
        failed_attempts=0,
        session_id=_session_ref_from_token(token),
    )
    csrf_token = set_auth_cookies(response, request, token)
    user_info = _build_user_info(user, uow)

    return LoginResponse(
        access_token=None if is_cookie_auth_mode(request) else token,
        token_type="Bearer",
        user=user_info,
        mfa_required=False,
        mfa_token=None,
        csrf_token=csrf_token,
    )


@router.get("/me", response_model=SessionMeResponse)
def get_current_session(
    request: Request,
    response: Response,
    current_user: CurrentUser = Depends(get_current_user),
):
    """
    Validates active HttpOnly session cookie (or Bearer token) and returns
    the authoritative current user profile and CSRF token for session restoration.
    """
    from config.roles import get_role_org_scope, is_non_branch_label

    me_scope = str(getattr(current_user, "org_scope", "") or "").strip().upper()
    if me_scope not in ("HEAD_OFFICE", "AREA", "BRANCH"):
        me_scope = get_role_org_scope(getattr(current_user, "role", ""))
    raw_me_branch = str(getattr(current_user, "branch", "") or "").strip()
    if is_non_branch_label(raw_me_branch):
        raw_me_branch = ""
    raw_me_bid = str(getattr(current_user, "branch_id", "") or "").strip()
    if raw_me_bid.lower() in ("none", "null"):
        raw_me_bid = ""
    me_branch_display = raw_me_branch if raw_me_branch else ("Head Office" if me_scope in ("HEAD_OFFICE", "AREA") else "")

    user_info = UserInfo(
        id=current_user.id,
        username=current_user.username,
        full_name=current_user.full_name or current_user.username,
        role=current_user.role,
        branch=me_branch_display,
        branch_id=raw_me_bid,
        org_scope=me_scope,
        head_office_unit_id=getattr(current_user, "head_office_unit_id", None),
        head_office_unit_name=getattr(current_user, "head_office_unit_name", None) or None,
        head_office_unit_code=getattr(current_user, "head_office_unit_code", None) or None,
        assigned_branches=list(getattr(current_user, "assigned_branches", []) or []),
        assigned_branch_ids=list(getattr(current_user, "assigned_branch_ids", []) or []),
        allowed_products=list(getattr(current_user, "allowed_products", []) or []),
        phone=str(getattr(current_user, "phone", "") or ""),
        email=str(getattr(current_user, "email", "") or ""),
        email_verified=bool(getattr(current_user, "email_verified", False)),
        email_verified_at=getattr(current_user, "email_verified_at", None),
        avatar_url=str(getattr(current_user, "avatar_url", "") or ""),
        bio=str(getattr(current_user, "bio", "") or ""),
        mfa_enabled=bool(getattr(current_user, "mfa_enabled", False)),
        mfa_method=str(getattr(current_user, "mfa_method", "") or ""),
        password_changed_at=getattr(current_user, "password_changed_at", None),
        is_misc_savings_manager=bool(getattr(current_user, "is_misc_savings_manager", False)),
        created_at=getattr(current_user, "created_at", None),
        last_login=getattr(current_user, "last_login", None),
        preferences=dict(getattr(current_user, "preferences", {}) or {}),
    )
    csrf_token = ensure_csrf_cookie(response, request)
    return SessionMeResponse(
        authenticated=True,
        user=user_info,
        csrf_token=csrf_token,
    )


@router.post("/logout")
def logout(
    request: Request,
    response: Response,
    authorization: Optional[str] = Header(None),
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """
    Explicitly revokes the caller's active session token (Bearer or HttpOnly cookie),
    clears auth cookies, and purges the user session cache.
    Complies with Strict Zero-Emoji Governance.
    """
    token = ""
    if authorization:
        token = authorization.replace("Bearer ", "").strip()
    elif request is not None and request.cookies.get(SESSION_COOKIE_NAME):
        token = str(request.cookies.get(SESSION_COOKIE_NAME) or "").strip()

    if token:
        get_revocation_store().revoke_token(token, user_id=current_user.id)
        try:
            uow.login_history.record_logout(_session_ref_from_token(token))
        except Exception:
            pass

    clear_auth_cookies(response, request)
    invalidate_user_session_cache(current_user.id)
    invalidate_user_session_cache(current_user.username)

    AuditLogService.log_user_action(
        action="USER_LOGOUT",
        target_user_id=current_user.id,
        display_name=current_user.username,
        new={"status": "revoked"}
    )
    return {"success": True, "message": "Successfully logged out and session revoked."}


@router.post("/change-initial-password", response_model=LoginResponse)
def change_initial_password(
    payload: ChangeInitialPasswordRequest,
    request: Request,
    response: Response,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Allows Admin, AM, or BM to change their initial default password on first login.
    Officers cannot call this endpoint; their credentials are controlled by BM/AM.
    Complies with Strict Zero-Emoji Governance.
    """
    token_data = validate_password_change_token(payload.temp_token)
    if not token_data:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Password change token is invalid or expired. Please log in again."
        )

    user_id = token_data.get("user_id")
    user = uow.users.find_by_id(user_id)
    if not user or not user.is_active:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User account is inactive or not found."
        )

    # Enforce role restriction: all non-CO staff rotate initial/temporary passwords on first sign-in
    try:
        normalized_role = RBACScopeService.normalize_role(user.role)
    except UnknownRoleError:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Account role is unrecognized. Contact administrator."
        )
    if normalized_role == "CO":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Credit Officer passwords must be configured and managed by your supervising Branch Manager or Area Manager."
        )

    # Verify current default password
    if not verify_password(payload.current_password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Current temporary/default password is incorrect."
        )

    # Complexity checks
    new_pw = payload.new_password.strip()
    if len(new_pw) < 8:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="New password must be at least 8 characters long."
        )

    if verify_password(new_pw, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="New password cannot be identical to the current temporary password."
        )

    # Hash and update password
    new_hash = hash_password(new_pw)
    uow.users.update_password(user.username, new_hash)

    # Clear must_change_password flag
    extra = dict(user.extra_fields or {})
    extra["must_change_password"] = False
    extra["password_changed_at"] = datetime.now().isoformat()
    try:
        uow.users.update_extra_fields(user.id, extra)
    except Exception:
        pass

    get_revocation_store().revoke_user_sessions(user.id)
    get_revocation_store().revoke_token(payload.temp_token, ttl_seconds=900.0, user_id=user.id)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="INITIAL_PASSWORD_ROTATED",
        target_user_id=user.id,
        display_name=user.username,
        new={"must_change_password": False}
    )

    if extra.get("mfa_enabled") is True:
        mfa_method = str(
            extra.get("mfa_method")
            or ("totp" if extra.get("mfa_secret") else "email_otp")
        ).strip().lower()
        mfa_token = generate_mfa_challenge_token(user.id, user.username)
        if mfa_method == "email_otp":
            dest_email = str(getattr(user, "email", None) or extra.get("email") or "").strip().lower()
            if not dest_email or not extra.get("email_verified", False):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Two-factor email verification is enabled but no verified email is on file. Contact HR or your Administrator to reset 2FA."
                )
            try:
                otp_code = OtpService.issue_otp(
                    uow,
                    user_id=user.id,
                    purpose=PURPOSE_LOGIN_2FA_EMAIL,
                    target_email=dest_email,
                    requested_ip=extract_client_ip(request),
                    enforce_cooldown=False,
                )
                EmailService.send_login_2fa_otp(
                    to_email=dest_email,
                    full_name=user.full_name or user.username,
                    code=otp_code,
                )
            except (OtpSchemaNotReadyError, EmailDeliveryError) as exc:
                raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
            masked = mask_email(dest_email)
            return LoginResponse(
                access_token=None,
                token_type="Bearer",
                user=None,
                mfa_required=True,
                mfa_token=mfa_token,
                mfa_method="email_otp",
                mfa_destination=masked,
                password_change_required=False,
                temp_token=None,
                message=f"Password updated. Enter the 6-digit verification code sent to {masked}."
            )
        return LoginResponse(
            access_token=None,
            token_type="Bearer",
            user=None,
            mfa_required=True,
            mfa_token=mfa_token,
            mfa_method="totp",
            mfa_destination=None,
            password_change_required=False,
            temp_token=None,
            message="Password updated. Enter your authentication code to complete sign in."
        )

    # Issue authoritative session token
    token = generate_session_token(user.id, user.username)
    csrf_token = set_auth_cookies(response, request, token)
    user_info = _build_user_info(user, uow)

    return LoginResponse(
        access_token=None if is_cookie_auth_mode(request) else token,
        token_type="Bearer",
        user=user_info,
        mfa_required=False,
        mfa_token=None,
        password_change_required=False,
        temp_token=None,
        csrf_token=csrf_token,
        message="Password updated successfully. Session activated."
    )


@router.get("/mfa/status", response_model=MFAStatusResponse)
def get_mfa_status(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns current user's MFA enrollment status and count of remaining backup codes.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")

    extra = user.extra_fields if isinstance(user.extra_fields, dict) else {}
    mfa_enabled = bool(extra.get("mfa_enabled", False))
    enrolled_at = extra.get("mfa_enrolled_at")
    remaining_codes = len(extra.get("mfa_backup_codes", []))

    return MFAStatusResponse(
        mfa_enabled=mfa_enabled,
        enrolled_at=enrolled_at,
        remaining_backup_codes=remaining_codes,
    )


@router.post("/mfa/setup", response_model=MFASetupResponse)
def setup_mfa(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Generates a new Base32 TOTP secret and 8 single-use recovery backup codes.
    Stores setup state as pending until confirmed via /activate.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")

    extra = dict(user.extra_fields or {})
    if extra.get("mfa_enabled") is True:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Multi-Factor Authentication is already enabled on this account."
        )

    secret = generate_totp_secret()
    backup_codes = generate_backup_codes(count=8)
    hashed_codes = [hash_backup_code(c) for c in backup_codes]

    extra["mfa_pending"] = {
        "secret": secret,
        "backup_codes": hashed_codes,
        "created_at": datetime.now().isoformat(),
    }

    uow.users.update_extra_fields(user.id, extra)
    invalidate_user_session_cache(user.id)

    otpauth_uri = generate_otpauth_uri(user.username, secret)

    return MFASetupResponse(
        secret=secret,
        otpauth_uri=otpauth_uri,
        backup_codes=backup_codes,
    )


@router.post("/mfa/activate", response_model=GenericMFAActionResponse)
def activate_mfa(
    payload: MFAActivateRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Verifies initial TOTP code against pending MFA setup and enables MFA on the account.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")

    extra = dict(user.extra_fields or {})
    pending = extra.get("mfa_pending")
    if not pending or not isinstance(pending, dict):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="No pending MFA setup found. Please initiate setup before activating."
        )

    pending_secret = pending.get("secret", "")
    if not verify_totp_code(pending_secret, payload.code, window=1, user_id=user.id):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid verification code. Ensure your device clock is accurate and try again."
        )

    # Transition from pending to active
    extra["mfa_enabled"] = True
    extra["mfa_method"] = "totp"
    extra["mfa_secret"] = pending_secret
    extra["mfa_backup_codes"] = pending.get("backup_codes", [])
    extra["mfa_enrolled_at"] = datetime.now().isoformat()
    extra.pop("mfa_pending", None)

    uow.users.update_extra_fields(user.id, extra)
    invalidate_user_session_cache(user.id)

    AuditLogService.log_user_action(
        action="MFA_ENROLLED",
        target_user_id=user.id,
        display_name=user.username,
    )

    return GenericMFAActionResponse(
        success=True,
        message="Multi-Factor Authentication activated successfully."
    )


@router.post("/mfa/disable", response_model=GenericMFAActionResponse)
def disable_mfa(
    payload: MFADisableRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Disables MFA for current user after confirming account password.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found.")

    if not verify_password(payload.password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid account password. MFA could not be disabled."
        )

    extra = dict(user.extra_fields or {})
    extra.pop("mfa_enabled", None)
    extra.pop("mfa_method", None)
    extra.pop("mfa_secret", None)
    extra.pop("mfa_backup_codes", None)
    extra.pop("mfa_enrolled_at", None)
    extra.pop("mfa_pending", None)

    uow.users.update_extra_fields(user.id, extra)
    invalidate_user_session_cache(user.id)

    AuditLogService.log_user_action(
        action="MFA_DISABLED",
        target_user_id=user.id,
        display_name=user.username,
    )

    return GenericMFAActionResponse(
        success=True,
        message="Multi-Factor Authentication disabled successfully."
    )


@router.post("/mfa/reset-user", response_model=GenericMFAActionResponse)
def admin_reset_mfa(
    payload: MFAResetUserRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Supervisory reset endpoint:
    - Super Admin may reset 2FA for any staff member.
    - Regular Admin may reset 2FA for any staff member except Super Admin.
    - HR may reset 2FA for non-protected roles (blocks Super Admin, Admin, Director, Auditor).
    """
    caller_norm = RBACScopeService.normalize_role_or_none(current_user.role)
    caller_is_super = is_super_admin_role(getattr(current_user, "role", None))
    if not (caller_is_super or caller_norm in ("Admin", "HR")):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Permission denied. Only Administrators or Human Resources can reset staff 2FA credentials."
        )

    target_user = uow.users.find_by_id(payload.user_id)
    if not target_user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Target user not found."
        )

    target_norm = RBACScopeService.normalize_role_or_none(target_user.role)
    target_is_super = is_super_admin_role(getattr(target_user, "role", None))
    if target_is_super and not caller_is_super:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Super Admin can reset Two-Factor Authentication for a Super Admin account."
        )
    if caller_norm == "HR" and (target_is_super or target_norm in ("Admin", "Director", "Auditor")):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Human Resources cannot reset 2FA for Admin, Director, or Auditor accounts."
        )

    extra = dict(target_user.extra_fields or {})
    extra.pop("mfa_enabled", None)
    extra.pop("mfa_method", None)
    extra.pop("mfa_secret", None)
    extra.pop("mfa_backup_codes", None)
    extra.pop("mfa_enrolled_at", None)
    extra.pop("mfa_pending", None)

    uow.users.update_extra_fields(target_user.id, extra)
    invalidate_user_session_cache(target_user.id)

    AuditLogService.log_user_action(
        action="MFA_ADMIN_RESET",
        target_user_id=target_user.id,
        display_name=target_user.username,
        new={"reset_by": current_user.username},
    )

    return GenericMFAActionResponse(
        success=True,
        message=f"Two-Factor Authentication reset successfully for user {target_user.username}."
    )


# -----------------------------------------------------------------------------
# Self-Service Profile, Avatar, Appearance Preferences & Password Rotation
# -----------------------------------------------------------------------------

_ALLOWED_AVATAR_EXTENSIONS = {"jpg", "jpeg", "png", "webp"}
_MAX_AVATAR_BYTES = 5 * 1024 * 1024  # 5 MB
_AVATAR_BUCKET = "user-avatars"
_ALLOWED_THEME_MODES = {"system", "light", "dark"}
_ALLOWED_ACCENT_PRESETS = {"emerald", "sapphire", "teal", "indigo"}
_EMAIL_REGEX = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
_PHONE_REGEX = re.compile(r"^[0-9+\-\s()]{7,25}$")


def _sanitize_preferences(raw_prefs: Optional[Dict[str, Any]], existing_prefs: Dict[str, Any]) -> Dict[str, Any]:
    """Merges and validates self-service UI preferences safely."""
    merged = dict(existing_prefs or {})
    if not isinstance(raw_prefs, dict):
        return merged

    if "theme_mode" in raw_prefs and raw_prefs["theme_mode"] is not None:
        tm = str(raw_prefs["theme_mode"]).strip().lower()
        if tm not in _ALLOWED_THEME_MODES:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Theme mode must be 'system', 'light', or 'dark'."
            )
        merged["theme_mode"] = tm

    if "accent_preset" in raw_prefs and raw_prefs["accent_preset"] is not None:
        ap = str(raw_prefs["accent_preset"]).strip().lower()
        if ap not in _ALLOWED_ACCENT_PRESETS:
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Accent preset must be 'emerald', 'sapphire', 'teal', or 'indigo'."
            )
        merged["accent_preset"] = ap

    for bool_key in ("compact_density", "reduce_motion", "haptics_enabled"):
        if bool_key in raw_prefs and raw_prefs[bool_key] is not None:
            merged[bool_key] = bool(raw_prefs[bool_key])

    return merged


@router.get("/profile", response_model=ProfileResponse)
def get_my_profile(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """
    Returns complete self-service profile, security posture, preferences, and recent logins
    for the authenticated staff member across all roles.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    extra = dict(user.extra_fields or {})
    user_info = _build_user_info(user, uow)

    try:
        normalized_role = RBACScopeService.normalize_role(user.role)
        can_change_pw = normalized_role != "CO"
    except UnknownRoleError:
        can_change_pw = False

    recent_items: List[ProfileLoginActivityItem] = []
    try:
        rows = uow.login_history.find_by_user(user.id, limit=10)
        for r in (rows or []):
            recent_items.append(
                ProfileLoginActivityItem(
                    login_time=str(r.get("login_time") or ""),
                    status=str(r.get("status") or "SUCCESS"),
                    device_name=r.get("device_name"),
                    browser=r.get("browser"),
                    operating_system=r.get("operating_system"),
                )
            )
    except Exception:
        recent_items = []

    return ProfileResponse(
        user=user_info,
        emergency_contact=str(extra.get("emergency_contact") or ""),
        can_self_change_password=can_change_pw,
        remaining_backup_codes=len(extra.get("mfa_backup_codes", []) or []),
        mfa_enrolled_at=extra.get("mfa_enrolled_at"),
        recent_activity=recent_items,
    )


@router.patch("/profile", response_model=ProfileUpdateResponse)
def update_my_profile(
    payload: ProfileUpdateRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """
    Updates personal contact details and UI preferences in app_users.extra_fields.
    Role, branch scope, username, display full name, and MFA state are strictly read-only here.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    extra = dict(user.extra_fields or {})

    if payload.phone is not None:
        clean_phone = payload.phone.strip()
        if clean_phone and not _PHONE_REGEX.match(clean_phone):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Enter a valid contact phone number (7-25 digits/characters)."
            )
        extra["phone"] = clean_phone

    if payload.email is not None:
        clean_email = payload.email.strip().lower()
        if clean_email and not _EMAIL_REGEX.match(clean_email):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
                detail="Enter a valid email address."
            )
        prev_email = str(extra.get("email") or "").strip().lower()
        if clean_email != prev_email:
            if (
                extra.get("mfa_enabled") is True
                and str(extra.get("mfa_method") or "").strip().lower() == "email_otp"
                and extra.get("email_verified") is True
            ):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Verify your new email address or disable Email 2FA before replacing your verified email."
                )
            if clean_email and OtpService.is_email_taken_by_other(uow, clean_email, user.id):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="That email address is already linked to another staff account."
                )
            extra["email"] = clean_email
            extra["email_verified"] = False
            extra.pop("email_verified_at", None)
            _sync_app_users_email_columns(uow, user.id, clean_email or None, None)

    if payload.bio is not None:
        extra["bio"] = payload.bio.strip()[:280]

    if payload.emergency_contact is not None:
        extra["emergency_contact"] = payload.emergency_contact.strip()[:120]

    if payload.preferences is not None:
        existing_prefs = extra.get("preferences") if isinstance(extra.get("preferences"), dict) else {}
        extra["preferences"] = _sanitize_preferences(payload.preferences.model_dump(), existing_prefs)

    extra["profile_updated_at"] = datetime.now().isoformat()
    uow.users.update_extra_fields(user.id, extra)
    user.extra_fields = extra

    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_PROFILE_UPDATED",
        target_user_id=user.id,
        display_name=user.username,
        new={"updated_fields": [k for k, v in payload.model_dump(exclude_none=True).items()]},
    )

    return ProfileUpdateResponse(
        success=True,
        message="Profile and preferences saved.",
        user=_build_user_info(user, uow),
        emergency_contact=str(extra.get("emergency_contact") or ""),
    )


@router.post("/profile/avatar", response_model=AvatarUploadResponse)
async def upload_profile_avatar(
    file: UploadFile = File(...),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """
    Uploads, EXIF-strips, downscales (max 512px), and stores the authenticated user's
    profile photograph in Supabase Storage (`user-avatars`).
    """
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    raw_bytes = await file.read()
    if not raw_bytes:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Selected image file is empty.")
    if len(raw_bytes) > _MAX_AVATAR_BYTES:
        raise HTTPException(
            status_code=status.HTTP_413_REQUEST_ENTITY_TOO_LARGE,
            detail="Profile photo exceeds the 5 MB maximum upload limit."
        )

    filename = file.filename or "avatar.jpg"
    ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    if ext and ext not in _ALLOWED_AVATAR_EXTENSIONS:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Unsupported image format. Allowed formats: JPG, JPEG, PNG, WEBP."
        )

    try:
        img = Image.open(io.BytesIO(raw_bytes))
        try:
            img = ImageOps.exif_transpose(img)
        except Exception:
            pass
        if img.mode in ("RGBA", "P", "LA"):
            bg = Image.new("RGB", img.size, (255, 255, 255))
            if img.mode == "RGBA":
                bg.paste(img, mask=img.split()[3])
            else:
                bg.paste(img)
            img = bg
        elif img.mode != "RGB":
            img = img.convert("RGB")

        img.thumbnail((512, 512), Image.Resampling.LANCZOS)
        out_buf = io.BytesIO()
        # Re-saving via Pillow strips GPS/EXIF metadata while optimizing size
        img.save(out_buf, format="JPEG", quality=82, optimize=True)
        target_bytes = out_buf.getvalue()
    except Exception:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Could not decode image file. Please select a valid JPG, PNG, or WEBP photo."
        )

    try:
        buckets = uow.client.storage.list_buckets()
        bucket_names = [b.name for b in (buckets or [])]
        if _AVATAR_BUCKET not in bucket_names:
            uow.client.storage.create_bucket(_AVATAR_BUCKET, options={"public": True})
    except Exception:
        pass

    extra = dict(user.extra_fields or {})
    old_path = extra.get("avatar_storage_path")
    timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    storage_path = f"{user.id}/avatar_{timestamp}.jpg"

    try:
        uow.client.storage.from_(_AVATAR_BUCKET).upload(
            path=storage_path,
            file=target_bytes,
            file_options={"content-type": "image/jpeg"}
        )
    except Exception as upload_err:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to store profile photograph: {upload_err}"
        )

    if old_path and old_path != storage_path:
        try:
            uow.client.storage.from_(_AVATAR_BUCKET).remove([old_path])
        except Exception:
            pass

    public_url = uow.client.storage.from_(_AVATAR_BUCKET).get_public_url(storage_path)
    extra["avatar_url"] = public_url
    extra["avatar_storage_path"] = storage_path
    extra["avatar_updated_at"] = datetime.now().isoformat()

    uow.users.update_extra_fields(user.id, extra)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_AVATAR_UPDATED",
        target_user_id=user.id,
        display_name=user.username,
    )

    return AvatarUploadResponse(
        success=True,
        message="Profile photograph updated successfully.",
        avatar_url=public_url,
        size_kb=round(len(target_bytes) / 1024.0, 1),
    )


@router.delete("/profile/avatar", response_model=ProfileUpdateResponse)
def remove_profile_avatar(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Removes the authenticated user's profile photograph and clears avatar metadata."""
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    extra = dict(user.extra_fields or {})
    old_path = extra.pop("avatar_storage_path", None)
    extra.pop("avatar_url", None)
    extra["avatar_updated_at"] = datetime.now().isoformat()

    if old_path:
        try:
            uow.client.storage.from_(_AVATAR_BUCKET).remove([old_path])
        except Exception:
            pass

    uow.users.update_extra_fields(user.id, extra)
    user.extra_fields = extra
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_AVATAR_REMOVED",
        target_user_id=user.id,
        display_name=user.username,
    )

    return ProfileUpdateResponse(
        success=True,
        message="Profile photograph removed.",
        user=_build_user_info(user, uow),
        emergency_contact=str(extra.get("emergency_contact") or ""),
    )


@router.post("/change-password", response_model=ChangeOwnPasswordResponse)
def change_own_password(
    payload: ChangeOwnPasswordRequest,
    request: Request,
    response: Response,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """
    Allows authenticated management & administrative roles to rotate their own password.
    Credit Officer credentials remain centrally managed by Branch/Area Managers.
    Issues a fresh session token so the active session remains uninterrupted.
    """
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    try:
        normalized_role = RBACScopeService.normalize_role(user.role)
    except UnknownRoleError:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Account role is unrecognized. Contact administrator."
        )

    if normalized_role == "CO":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Credit Officer passwords must be configured and managed by your supervising Branch Manager or Area Manager."
        )

    if not verify_password(payload.current_password, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Current password is incorrect."
        )

    new_pw = payload.new_password.strip()
    if len(new_pw) < 8:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="New password must be at least 8 characters long."
        )

    if verify_password(new_pw, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="New password must be different from your current password."
        )

    new_hash = hash_password(new_pw)
    uow.users.update_password(user.username, new_hash)

    extra = dict(user.extra_fields or {})
    extra["must_change_password"] = False
    extra["password_changed_at"] = datetime.now().isoformat()
    try:
        uow.users.update_extra_fields(user.id, extra)
    except Exception:
        pass

    get_revocation_store().revoke_user_sessions(user.id)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_PASSWORD_CHANGED",
        target_user_id=user.id,
        display_name=user.username,
    )

    if extra.get("email_verified") and extra.get("email") and EmailService.is_configured():
        try:
            EmailService.send_password_changed_alert(
                to_email=str(extra["email"]),
                full_name=user.full_name or user.username,
                username=user.username,
            )
        except Exception:
            pass

    # Issue a fresh replacement session token for the active caller after revoking prior sessions
    new_token = generate_session_token(user.id, user.username)
    csrf_token = set_auth_cookies(response, request, new_token)

    return ChangeOwnPasswordResponse(
        success=True,
        message="Password updated successfully. Active session refreshed.",
        access_token=None if is_cookie_auth_mode(request) else new_token,
        csrf_token=csrf_token,
    )


def _sync_app_users_email_columns(
    uow: SupabaseUnitOfWork,
    user_id: str,
    clean_email: Optional[str],
    verified_at_iso: Optional[str],
) -> None:
    """Best-effort sync of dedicated app_users.email / email_verified_at columns (safe pre-migration)."""
    try:
        (
            uow.client.table("app_users")
            .update({"email": clean_email, "email_verified_at": verified_at_iso})
            .eq("id", user_id)
            .execute()
        )
    except Exception:
        pass


def _find_user_for_recovery(uow: SupabaseUnitOfWork, identifier: str):
    """Finds an active staff user by username or verified email address."""
    clean = str(identifier or "").strip()
    if not clean:
        return None

    if "@" in clean:
        low_email = clean.lower()
        try:
            res = (
                uow.client.table("app_users")
                .select("id, email, is_deleted")
                .ilike("email", low_email)
                .execute()
            )
            for row in (getattr(res, "data", None) or []):
                if row.get("is_deleted") is True:
                    continue
                candidate = uow.users.find_by_id(str(row["id"]))
                if candidate and candidate.is_active:
                    extra = dict(candidate.extra_fields or {})
                    if extra.get("email_verified") is True or getattr(candidate, "email_verified_at", None):
                        return candidate
        except Exception:
            pass

        try:
            for u in uow.users.find_all():
                if not getattr(u, "is_active", False) or getattr(u, "is_deleted", False) is True:
                    continue
                extra = dict(getattr(u, "extra_fields", None) or {})
                u_email = str(extra.get("email") or "").strip().lower()
                if u_email == low_email and extra.get("email_verified") is True:
                    return u
        except Exception:
            pass
        return None

    user = uow.users.find_by_username(clean)
    if user and user.is_active:
        return user
    return None


@router.post("/mfa/resend", response_model=MFAResendResponse)
def resend_mfa_email_code(
    payload: MFAResendRequest,
    request: Request,
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Resends a 6-digit Email OTP code using an active MFA challenge token."""
    client_ip = extract_client_ip(request)
    limiter = get_auth_rate_limiter()
    is_ip_locked, ip_retry = limiter.is_locked_out(client_ip)
    if is_ip_locked:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many attempts. Try again in {ip_retry} seconds.",
            headers={"Retry-After": str(ip_retry)},
        )

    token_data = validate_mfa_challenge_token(payload.mfa_token)
    if not token_data:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Verification session expired. Please sign in again.",
        )

    user = uow.users.find_by_id(token_data.get("user_id"))
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="User account not found.")

    extra = dict(user.extra_fields or {})
    if not extra.get("mfa_enabled"):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Two-factor authentication is not enabled.")

    dest_email = str(extra.get("email") or "").strip().lower()
    if not dest_email or not extra.get("email_verified", False):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="No verified email address is configured for two-factor verification."
        )

    try:
        otp_code = OtpService.issue_otp(
            uow,
            user_id=user.id,
            purpose=PURPOSE_LOGIN_2FA_EMAIL,
            target_email=dest_email,
            requested_ip=client_ip,
            enforce_cooldown=True,
        )
        EmailService.send_login_2fa_otp(
            to_email=dest_email,
            full_name=user.full_name or user.username,
            code=otp_code,
        )
    except OtpCooldownError as exc:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=str(exc),
            headers={"Retry-After": str(exc.retry_after_seconds)},
        )
    except OtpSchemaNotReadyError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
    except EmailDeliveryError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))

    masked = mask_email(dest_email)
    return MFAResendResponse(
        success=True,
        message=f"A fresh 6-digit verification code was sent to {masked}.",
        mfa_destination=masked,
        cooldown_seconds=60,
    )


@router.post("/email/request-verification", response_model=EmailVerificationRequestResponse)
def request_email_verification(
    payload: EmailVerificationRequest,
    request: Request,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Sends a 6-digit confirmation OTP via Resend to verify or change a user's email address."""
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    clean_email = payload.email.strip().lower()
    if not clean_email or not _EMAIL_REGEX.match(clean_email):
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Enter a valid email address.")

    if OtpService.is_email_taken_by_other(uow, clean_email, user.id):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="That email address is already linked to another staff account."
        )

    client_ip = extract_client_ip(request)
    try:
        otp_code = OtpService.issue_otp(
            uow,
            user_id=user.id,
            purpose=PURPOSE_EMAIL_VERIFY,
            target_email=clean_email,
            requested_ip=client_ip,
            enforce_cooldown=True,
        )
        EmailService.send_email_verification_otp(
            to_email=clean_email,
            full_name=user.full_name or user.username,
            code=otp_code,
        )
    except OtpCooldownError as exc:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=str(exc),
            headers={"Retry-After": str(exc.retry_after_seconds)},
        )
    except OtpError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc))
    except (OtpSchemaNotReadyError, EmailDeliveryError) as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))

    masked = mask_email(clean_email)
    AuditLogService.log_user_action(
        action="USER_EMAIL_OTP_SENT",
        target_user_id=user.id,
        display_name=user.username,
        new={"target_email": masked},
    )
    return EmailVerificationRequestResponse(
        success=True,
        message=f"A 6-digit verification code has been sent to {masked}.",
        masked_email=masked,
        cooldown_seconds=60,
    )


@router.post("/email/confirm-verification", response_model=EmailVerificationConfirmResponse)
def confirm_email_verification(
    payload: EmailVerificationConfirmRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Verifies a 6-digit OTP and marks the user's email address as confirmed."""
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    clean_email = payload.email.strip().lower()
    if not clean_email or not _EMAIL_REGEX.match(clean_email):
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="Enter a valid email address.")

    if OtpService.is_email_taken_by_other(uow, clean_email, user.id):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="That email address is already linked to another staff account."
        )

    try:
        ok, _, err_msg = OtpService.verify_otp(
            uow,
            user_id=user.id,
            purpose=PURPOSE_EMAIL_VERIFY,
            code=payload.code,
            expected_email=clean_email,
        )
    except OtpSchemaNotReadyError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))

    if not ok:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=err_msg)

    now_iso = datetime.now(timezone.utc).isoformat()
    extra = dict(user.extra_fields or {})
    extra["email"] = clean_email
    extra["email_verified"] = True
    extra["email_verified_at"] = now_iso

    uow.users.update_extra_fields(user.id, extra)
    user.extra_fields = extra
    _sync_app_users_email_columns(uow, user.id, clean_email, now_iso)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_EMAIL_VERIFIED",
        target_user_id=user.id,
        display_name=user.username,
        new={"email": mask_email(clean_email), "verified_at": now_iso},
    )
    return EmailVerificationConfirmResponse(
        success=True,
        message="Email address verified successfully.",
        user=_build_user_info(user, uow),
    )


@router.post("/email-2fa/enable", response_model=Email2FAEnableResponse)
def enable_email_2fa(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Enables optional Email OTP Two-Factor Authentication for a verified non-CO account."""
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    try:
        norm_role = RBACScopeService.normalize_role(user.role)
    except UnknownRoleError:
        norm_role = ""
    if norm_role == "CO":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Credit Officer sign-in security is managed by your branch supervisor."
        )

    extra = dict(user.extra_fields or {})
    clean_email = str(extra.get("email") or "").strip().lower()
    if not clean_email or extra.get("email_verified") is not True:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Confirm your email address with a verification code before enabling Email 2FA."
        )

    backup_codes = generate_backup_codes(count=8)
    hashed_codes = [hash_backup_code(c) for c in backup_codes]
    now_iso = datetime.now(timezone.utc).isoformat()

    extra["mfa_enabled"] = True
    extra["mfa_method"] = "email_otp"
    extra["mfa_backup_codes"] = hashed_codes
    extra["mfa_enrolled_at"] = now_iso
    extra.pop("mfa_secret", None)
    extra.pop("mfa_pending", None)

    uow.users.update_extra_fields(user.id, extra)
    user.extra_fields = extra
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="MFA_EMAIL_OTP_ENROLLED",
        target_user_id=user.id,
        display_name=user.username,
    )
    return Email2FAEnableResponse(
        success=True,
        message=f"Email Two-Factor Authentication enabled for {mask_email(clean_email)}. Save your recovery backup codes.",
        mfa_method="email_otp",
        backup_codes=backup_codes,
        user=_build_user_info(user, uow),
    )


@router.post("/email-2fa/disable", response_model=GenericMFAActionResponse)
def disable_email_2fa(
    payload: MFADisableRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Disables Email 2FA after confirming the caller's current password."""
    return disable_mfa(payload=payload, current_user=current_user, uow=uow)


@router.post("/forgot-password/request", response_model=GenericMFAActionResponse)
def request_forgot_password_otp(
    payload: ForgotPasswordRequest,
    request: Request,
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """
    Public self-service recovery request for non-CO accounts with a verified email.
    Always returns a generic success message to prevent account enumeration.
    """
    client_ip = extract_client_ip(request)
    clean_id = payload.identifier.strip()
    limiter = get_auth_rate_limiter()

    is_ip_locked, ip_retry = limiter.is_locked_out(client_ip)
    is_id_locked, id_retry = limiter.is_locked_out(f"fp:{clean_id.lower()}")
    if is_ip_locked or is_id_locked:
        retry_after = max(ip_retry, id_retry)
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many recovery attempts. Try again in {retry_after} seconds.",
            headers={"Retry-After": str(retry_after)},
        )

    if not EmailService.is_configured():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Email delivery is not configured on the server. Contact Human Resources or an Administrator."
        )

    generic_msg = (
        "If an eligible account with a verified email matches your entry, "
        "a 6-digit password reset code has been sent."
    )
    user = _find_user_for_recovery(uow, clean_id)
    if not user:
        return GenericMFAActionResponse(success=True, message=generic_msg)

    norm_role = RBACScopeService.normalize_role_or_none(user.role)
    extra = dict(user.extra_fields or {})
    verified_email = str(extra.get("email") or "").strip().lower()
    if norm_role == "CO" or not verified_email or extra.get("email_verified") is not True:
        return GenericMFAActionResponse(success=True, message=generic_msg)

    try:
        otp_code = OtpService.issue_otp(
            uow,
            user_id=user.id,
            purpose=PURPOSE_PASSWORD_RESET,
            target_email=verified_email,
            requested_ip=client_ip,
            enforce_cooldown=True,
        )
        EmailService.send_password_reset_otp(
            to_email=verified_email,
            full_name=user.full_name or user.username,
            username=user.username,
            code=otp_code,
        )
        AuditLogService.log_user_action(
            action="USER_PASSWORD_RESET_OTP_REQUESTED",
            target_user_id=user.id,
            display_name=user.username,
            new={"destination": mask_email(verified_email)},
        )
    except OtpCooldownError:
        return GenericMFAActionResponse(
            success=True,
            message="A reset code was recently requested. Check your email or wait 60 seconds before trying again.",
        )
    except (OtpSchemaNotReadyError, EmailDeliveryError) as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))

    return GenericMFAActionResponse(success=True, message=generic_msg)


@router.post("/forgot-password/confirm", response_model=GenericMFAActionResponse)
def confirm_forgot_password_otp(
    payload: ForgotPasswordConfirmRequest,
    request: Request,
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Confirms a 6-digit Email OTP and rotates the account password securely."""
    client_ip = extract_client_ip(request)
    clean_id = payload.identifier.strip()
    limiter = get_auth_rate_limiter()

    is_ip_locked, ip_retry = limiter.is_locked_out(client_ip)
    is_id_locked, id_retry = limiter.is_locked_out(f"fp:{clean_id.lower()}")
    if is_ip_locked or is_id_locked:
        retry_after = max(ip_retry, id_retry)
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail=f"Too many failed attempts. Try again in {retry_after} seconds.",
            headers={"Retry-After": str(retry_after)},
        )

    user = _find_user_for_recovery(uow, clean_id)
    norm_role = RBACScopeService.normalize_role_or_none(user.role) if user else None
    extra = dict(user.extra_fields or {}) if user else {}
    verified_email = str(extra.get("email") or "").strip().lower()

    if not user or norm_role == "CO" or not verified_email or extra.get("email_verified") is not True:
        limiter.record_failure(client_ip)
        limiter.record_failure(f"fp:{clean_id.lower()}")
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid recovery request or verification code."
        )

    new_pw = payload.new_password.strip()
    if len(new_pw) < 8:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="New password must be at least 8 characters long."
        )

    try:
        ok, _, err_msg = OtpService.verify_otp(
            uow,
            user_id=user.id,
            purpose=PURPOSE_PASSWORD_RESET,
            code=payload.code,
            expected_email=verified_email,
        )
    except OtpSchemaNotReadyError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))

    if not ok:
        limiter.record_failure(client_ip)
        limiter.record_failure(f"fp:{clean_id.lower()}")
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=err_msg)

    if verify_password(new_pw, user.password_hash):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="New password must be different from your current password."
        )

    now_iso = datetime.now(timezone.utc).isoformat()
    uow.users.update_password(user.username, hash_password(new_pw))
    extra["must_change_password"] = False
    extra["password_changed_at"] = now_iso
    try:
        uow.users.update_extra_fields(user.id, extra)
    except Exception:
        pass

    limiter.reset(client_ip)
    limiter.reset(f"fp:{clean_id.lower()}")
    get_revocation_store().revoke_user_sessions(user.id)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    AuditLogService.log_user_action(
        action="USER_PASSWORD_RESET_SELF_OTP",
        target_user_id=user.id,
        display_name=user.username,
    )
    if EmailService.is_configured():
        try:
            EmailService.send_password_changed_alert(
                to_email=verified_email,
                full_name=user.full_name or user.username,
                username=user.username,
            )
        except Exception:
            pass

    return GenericMFAActionResponse(
        success=True,
        message="Password reset successfully. Sign in with your new password.",
    )


@router.post("/sessions/revoke-others", response_model=RevokeOtherSessionsResponse)
def revoke_other_sessions(
    request: Request,
    response: Response,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Revokes all active sessions for the current user and issues a fresh session for this device."""
    user = uow.users.find_by_id(current_user.id)
    if not user or not user.is_active:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User account not found.")

    get_revocation_store().revoke_user_sessions(user.id)
    invalidate_user_session_cache(user.id)
    invalidate_user_session_cache(user.username)

    new_token = generate_session_token(user.id, user.username)
    csrf_token = set_auth_cookies(response, request, new_token)

    AuditLogService.log_user_action(
        action="USER_OTHER_SESSIONS_REVOKED",
        target_user_id=user.id,
        display_name=user.username,
    )
    return RevokeOtherSessionsResponse(
        success=True,
        message="All other active sessions have been signed out.",
        access_token=None if is_cookie_auth_mode(request) else new_token,
        csrf_token=csrf_token,
    )
