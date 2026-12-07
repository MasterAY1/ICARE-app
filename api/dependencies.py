"""
FastAPI dependencies for authentication, database Unit of Work, and RBAC scope resolution.
"""
import hmac
from typing import Generator, Optional, List
from fastapi import Header, HTTPException, Depends, Request, status
from database.repositories.unit_of_work import SupabaseUnitOfWork
from auth.cookies import SESSION_COOKIE_NAME, CSRF_COOKIE_NAME
from auth.session import validate_session_token
from auth.session_cache import (
    get_cached_user,
    set_cached_user,
    invalidate_user_session_cache,
)
from services.rbac_scope_service import RBACScopeService, RBACScope, UnknownRoleError
from services.audit_log_service import set_audit_actor
from models.user import CurrentUser
from auth.authorization import PERMISSIONS
from config.roles import get_role_org_scope, is_non_branch_label


def get_uow() -> Generator[SupabaseUnitOfWork, None, None]:
    """Provides a transactional UnitOfWork session."""
    with SupabaseUnitOfWork() as uow:
        yield uow


def get_current_user(
    request: Request = None,
    authorization: Optional[str] = Header(None),
    uow: SupabaseUnitOfWork = Depends(get_uow)
) -> CurrentUser:
    """
    Extracts session token from Authorization Bearer header (mobile/CLI) or
    HttpOnly session cookie (web), enforces CSRF double-submit verification on
    cookie-authenticated mutating requests, validates signature and revocation,
    and returns authoritative CurrentUser object from cache/database.
    Fails closed with HTTP 401/403 on any error.
    """
    auth_source = "bearer"
    if authorization is not None and authorization != "":
        token = authorization.replace("Bearer ", "").strip()
        if not token:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Malformed Authorization header."
            )
    elif authorization == "":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authentication token required. Missing Authorization header."
        )
    elif request is not None and request.cookies.get(SESSION_COOKIE_NAME):
        token = str(request.cookies.get(SESSION_COOKIE_NAME) or "").strip()
        if not token:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Authentication token required. Missing credentials."
            )
        auth_source = "cookie"
    else:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authentication token required. Missing Authorization header."
        )

    if (
        auth_source == "cookie"
        and request is not None
        and request.method.upper() in ("POST", "PUT", "PATCH", "DELETE")
    ):
        csrf_cookie = (request.cookies.get(CSRF_COOKIE_NAME) or "").strip()
        csrf_header = (request.headers.get("x-csrf-token") or "").strip()
        if not csrf_cookie or not csrf_header or not hmac.compare_digest(csrf_cookie, csrf_header):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="CSRF validation failed. Please refresh your session and retry."
            )

    token_data = validate_session_token(token)
    if not token_data:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired session token. Please log in again."
        )

    user_id = token_data.get("user_id")
    username = token_data.get("username")

    # Fast-path: Check in-memory session cache (eliminates PostgREST roundtrip)
    cached_user = get_cached_user(user_id) or get_cached_user(username)
    if cached_user is not None:
        set_audit_actor(cached_user, session_id=str(token_data.get("jti") or ""))
        return cached_user

    # Cache miss: fetch authoritative user record from database
    user_record = uow.users.find_by_id(user_id) if user_id else uow.users.find_by_username(username)
    if not user_record or not user_record.is_active:
        invalidate_user_session_cache(user_id)
        invalidate_user_session_cache(username)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="User account is deactivated or no longer exists."
        )

    role = user_record.role
    user_permissions = PERMISSIONS.get(role, set())

    extra_fields = getattr(user_record, "extra_fields", None)
    if not isinstance(extra_fields, dict):
        extra_fields = {}

    allowed_prods = extra_fields.get("allowed_products", []) or []
    prefs = extra_fields.get("preferences")
    if not isinstance(prefs, dict):
        prefs = {}

    current_org_scope = str(getattr(user_record, "org_scope", "") or "").strip().upper()
    if current_org_scope not in ("HEAD_OFFICE", "AREA", "BRANCH"):
        current_org_scope = get_role_org_scope(role)
    ho_unit_id = getattr(user_record, "head_office_unit_id", None)
    ho_unit_name = str(getattr(user_record, "head_office_unit_name", "") or "")
    ho_unit_code = str(getattr(user_record, "head_office_unit_code", "") or "")

    raw_bname = str(getattr(user_record, "branch_name", "") or "").strip()
    if is_non_branch_label(raw_bname):
        raw_bname = ""
    raw_bid = str(getattr(user_record, "branch_id", "") or "").strip()
    if raw_bid.lower() in ("none", "null"):
        raw_bid = ""

    display_branch = raw_bname if raw_bname else ("Head Office" if current_org_scope in ("HEAD_OFFICE", "AREA") else "")

    current_user = CurrentUser(
        id=user_record.id,
        username=user_record.username,
        role=role,
        branch=display_branch,
        branch_id=raw_bid,
        org_scope=current_org_scope,
        head_office_unit_id=ho_unit_id,
        head_office_unit_name=ho_unit_name,
        head_office_unit_code=ho_unit_code,
        full_name=user_record.full_name or '',
        permissions=user_permissions,
        allowed_products=allowed_prods,
        phone=str(extra_fields.get("phone") or ""),
        email=str(getattr(user_record, "email", None) or extra_fields.get("email") or ""),
        email_verified=bool(getattr(user_record, "email_verified_at", None) or extra_fields.get("email_verified", False)),
        email_verified_at=(
            user_record.email_verified_at.isoformat()
            if getattr(user_record, "email_verified_at", None) and hasattr(user_record.email_verified_at, "isoformat")
            else (str(extra_fields.get("email_verified_at")) if extra_fields.get("email_verified_at") else None)
        ),
        avatar_url=str(extra_fields.get("avatar_url") or ""),
        bio=str(extra_fields.get("bio") or ""),
        mfa_enabled=bool(extra_fields.get("mfa_enabled", False)),
        mfa_method=str(extra_fields.get("mfa_method") or ("totp" if extra_fields.get("mfa_secret") else ("email_otp" if extra_fields.get("mfa_enabled") else ""))),
        password_changed_at=str(extra_fields.get("password_changed_at")) if extra_fields.get("password_changed_at") else None,
        is_misc_savings_manager=bool(extra_fields.get("is_misc_savings_manager", False)),
        preferences=prefs,
        created_at=user_record.created_at.isoformat() if getattr(user_record, "created_at", None) else None,
        last_login=user_record.last_login.isoformat() if getattr(user_record, "last_login", None) else None,
    )

    if role in ["Area Manager", "AM", "AREA_MANAGER"]:
        try:
            assignments = uow.users.load_am_assignments(user_record.id)
            current_user.assigned_branch_ids = [a["branch_id"] for a in assignments if a.get("branch_id")]
            current_user.assigned_branches = [a["name"] for a in assignments if a.get("name")]
            if current_org_scope == "BRANCH":
                if raw_bid and raw_bid not in current_user.assigned_branch_ids:
                    current_user.assigned_branch_ids.append(raw_bid)
                if raw_bname and raw_bname not in current_user.assigned_branches:
                    current_user.assigned_branches.append(raw_bname)
        except Exception:
            if current_org_scope == "BRANCH" and raw_bid:
                current_user.assigned_branch_ids = [raw_bid]
                current_user.assigned_branches = [raw_bname] if raw_bname else []
            else:
                current_user.assigned_branch_ids = []
                current_user.assigned_branches = []

    # Cache resolved user profile
    if user_id:
        set_cached_user(user_id, current_user)
    if username:
        set_cached_user(username, current_user)
    set_audit_actor(current_user, session_id=str(token_data.get("jti") or ""))

    return current_user


def get_current_user_optional(
    request: Request = None,
    authorization: Optional[str] = Header(None),
    uow: SupabaseUnitOfWork = Depends(get_uow)
) -> Optional[CurrentUser]:
    """
    Extracts CurrentUser if Authorization header or session cookie is present and valid; returns None otherwise.
    """
    has_cookie = bool(request is not None and request.cookies.get(SESSION_COOKIE_NAME))
    if not authorization and not has_cookie:
        return None
    try:
        return get_current_user(request=request, authorization=authorization, uow=uow)
    except Exception:
        return None


def get_current_scope(current_user: CurrentUser = Depends(get_current_user)) -> RBACScope:
    """Resolves authoritative RBACScope from authenticated CurrentUser."""
    user_dict = {
        "id": current_user.id,
        "username": current_user.username,
        "role": current_user.role,
        "branch": current_user.branch,
        "branch_id": current_user.branch_id,
        "org_scope": getattr(current_user, "org_scope", "BRANCH"),
        "assigned_branches": getattr(current_user, "assigned_branches", []),
        "assigned_branch_ids": getattr(current_user, "assigned_branch_ids", [])
    }
    try:
        return RBACScopeService.resolve_scope(user_dict)
    except UnknownRoleError as exc:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Access forbidden: {exc}"
        )


def is_super_admin_role(raw_role: Optional[str]) -> bool:
    """Returns True strictly for the raw Super Admin authority role."""
    clean = str(raw_role or "").strip().upper().replace("_", " ")
    return clean in ("SUPER ADMIN", "SUPERADMIN")


def is_super_admin_user(current_user: Optional[CurrentUser]) -> bool:
    """Checks whether the authenticated user holds strict Super Admin privilege."""
    if current_user is None:
        return False
    return is_super_admin_role(getattr(current_user, "role", None))


def require_super_admin():
    """FastAPI dependency restricting deep technical system controls strictly to Super Admin."""
    def super_admin_checker(current_user: CurrentUser = Depends(get_current_user)) -> CurrentUser:
        if not is_super_admin_user(current_user):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Access forbidden: This technical control is restricted strictly to Super Admin."
            )
        return current_user
    return super_admin_checker


def require_role_with_super_admin(allowed_roles: List[str]):
    """Enforces allowed_roles OR strict raw Super Admin privilege (without elevating regular Admin)."""
    def role_checker(current_user: CurrentUser = Depends(get_current_user)) -> CurrentUser:
        if is_super_admin_user(current_user):
            return current_user
        try:
            normalized_role = RBACScopeService.normalize_role(current_user.role)
        except UnknownRoleError:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Access forbidden: Role '{current_user.role}' is unrecognized."
            )
        normalized_allowed = [RBACScopeService.normalize_role(r) for r in allowed_roles]
        if normalized_role not in normalized_allowed:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Access forbidden: Role '{current_user.role}' is not authorized for this operation."
            )
        return current_user
    return role_checker


def require_role(allowed_roles: List[str]):
    """Enforces that the authenticated user's role is in allowed_roles."""
    def role_checker(current_user: CurrentUser = Depends(get_current_user)) -> CurrentUser:
        try:
            normalized_role = RBACScopeService.normalize_role(current_user.role)
        except UnknownRoleError:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Access forbidden: Role '{current_user.role}' is unrecognized."
            )
        normalized_allowed = [RBACScopeService.normalize_role(r) for r in allowed_roles]
        if normalized_role not in normalized_allowed:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Access forbidden: Role '{current_user.role}' is not authorized for this operation."
            )
        return current_user
    return role_checker


def check_branch_access(current_user: CurrentUser, target_branch_id: Optional[str], action_desc: str = "manage records") -> None:
    """
    Enforces strict multi-branch authorization:
    - Admin / Super Admin / Director: allowed across all branches
    - Account Manager: Head Office Finance & Accounts (domain-scoped across branches without Admin elevation)
    - Branch Manager / Credit Officer: target_branch_id must match current_user.branch_id
    - Area Manager: target_branch_id must be in current_user.assigned_branch_ids
    - Unrecognized role fails closed with 403 Forbidden
    - Missing target_branch_id fails closed with 400 Bad Request
    """
    try:
        norm_role = RBACScopeService.normalize_role(current_user.role)
    except UnknownRoleError:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: Unrecognized user role."
        )
    if norm_role in ["Admin", "Director"]:
        return

    if norm_role == "Auditor":
        act_lower = (action_desc or "").lower()
        if any(tok in act_lower for tok in ("view", "read", "inspect", "audit", "export", "list", "download", "generate")):
            return
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Auditor has read-only access and cannot {action_desc}."
        )

    if norm_role == "HR":
        act_lower = (action_desc or "").lower()
        if any(tok in act_lower for tok in ("user", "staff", "closure", "workforce", "hr")):
            return
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: HR cannot {action_desc}."
        )

    if norm_role == "Procurement Officer":
        act_lower = (action_desc or "").lower()
        if "asset" in act_lower or "inventory" in act_lower:
            return
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Procurement Officer cannot {action_desc}."
        )

    if norm_role == "Account Manager":
        act_lower = (action_desc or "").lower()
        if any(
            tok in act_lower
            for tok in (
                "view", "read", "inspect", "export", "list", "download", "generate",
                "cashbook", "treasury", "deposit", "expense", "funding", "bank",
                "report", "statement", "reconcil",
            )
        ):
            return
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Account Manager is scoped to Finance & Accounts and cannot {action_desc}.",
        )

    if not target_branch_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Target record has no valid branch assignment; cannot {action_desc}."
        )

    if norm_role in ["Branch Manager", "CO"]:
        if target_branch_id != current_user.branch_id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Forbidden: You cannot {action_desc} belonging to another branch."
            )
    elif norm_role == "Area Manager":
        allowed_ids = getattr(current_user, "assigned_branch_ids", [])
        if target_branch_id not in allowed_ids:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Forbidden: You cannot {action_desc} belonging to a branch outside your supervisory area."
            )
    else:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Insufficient privileges to {action_desc}."
        )

