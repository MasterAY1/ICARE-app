"""
User Management API Route Adapter.
Reuses UserService, ScheduleService, SupabaseUnitOfWork, and RBACScopeService.
Implements 1:1 Streamlit parity for User Directory, Create User, Password Reset,
Officer Turnover, Product Assignment, AM Assignments, Branch Closures,
System Audit Logs, and Login History (app.py L13862–14316).
"""
from datetime import date
from typing import List, Optional, Dict, Any
from fastapi import APIRouter, Depends, HTTPException, Request, status, Query

from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, CurrentUser, is_super_admin_role
from auth.session_cache import invalidate_user_session_cache
from auth.token_store import get_revocation_store
from domain.entities.branch_closure import BranchClosure
from services.user_service import UserService, HR_PROTECTED_ROLES
from services.schedule_service import ScheduleService
from services.rate_limiter import extract_client_ip
from config.roles import (
    ROLE_SUPER_ADMIN, ROLE_ADMIN, ROLE_AREA_MANAGER,
    ROLE_BRANCH_MANAGER, ROLE_CREDIT_OFFICER, ROLE_HR,
    get_role_org_scope, is_operational_branch_row,
    ORG_SCOPE_AREA, ORG_SCOPE_HEAD_OFFICE,
)
from api.schemas.users import (
    UserListItem, UserListResponse, HeadOfficeUnitOptionItem,
    CreateUserRequest, CreateUserResponse, UpdateUserProfileRequest,
    UserStatusToggleRequest, GenericActionResponse,
    PasswordResetRequest, SendPasswordResetOtpRequest, OfficerTurnoverRequest,
    ProductAssignmentMetaResponse, CreditOfficerProductMeta,
    AssignProductsRequest,
    AMAssignmentsResponse, AMAssignmentItem, BranchOptionItem,
    SaveAMAssignmentsRequest,
    BranchClosuresResponse, BranchClosureItem,
    CreateBranchClosureRequest, CreateBranchClosureResponse,
    UserAuditLogsResponse, UserAuditLogItem,
    LoginHistoryResponse, LoginHistoryItem,
)

router = APIRouter(prefix="/api/v1/users", tags=["User Management"])


def _is_am(current_user: CurrentUser) -> bool:
    role = (current_user.role or "").strip().lower()
    return role in ["area manager", "am", "area_manager"]


def _is_admin(current_user: CurrentUser) -> bool:
    role = (current_user.role or "").strip().lower()
    return role in [ROLE_SUPER_ADMIN.lower(), ROLE_ADMIN.lower(), "super admin", "super_admin", "admin"]


def _is_bm(current_user: CurrentUser) -> bool:
    role = (current_user.role or "").strip().lower()
    return role in [ROLE_BRANCH_MANAGER.lower(), "bm", "branch manager", "branch_manager"]


def _is_hr(current_user: CurrentUser) -> bool:
    role = " ".join((current_user.role or "").strip().lower().replace("_", " ").split())
    return role in [ROLE_HR.lower(), "human resources", "hr manager", "hr officer"]


def _check_not_co(current_user: CurrentUser):
    if not (_is_admin(current_user) or _is_hr(current_user) or _is_am(current_user) or _is_bm(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You do not have permission to access User Management."
        )


def _get_scoped_branches(uow: SupabaseUnitOfWork, current_user: CurrentUser) -> List[BranchOptionItem]:
    try:
        res_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).execute()
        rows = [b for b in (res_b.data or []) if is_operational_branch_row(b)]
    except Exception:
        rows = []
    out: List[BranchOptionItem] = []
    if _is_admin(current_user) or _is_hr(current_user):
        for b in rows:
            if b.get("branch_id"):
                out.append(BranchOptionItem(branch_id=str(b["branch_id"]), name=str(b.get("name") or "")))
    elif _is_am(current_user):
        am_bids = {str(x) for x in (current_user.assigned_branch_ids or []) if x}
        if str(getattr(current_user, "org_scope", "") or "") == "BRANCH" and current_user.branch_id:
            am_bids.add(str(current_user.branch_id))
        for b in rows:
            if str(b.get("branch_id") or "") in am_bids:
                out.append(BranchOptionItem(branch_id=str(b["branch_id"]), name=str(b.get("name") or "")))
    elif _is_bm(current_user) and current_user.branch_id:
        for b in rows:
            if str(b.get("branch_id") or "") == str(current_user.branch_id):
                out.append(BranchOptionItem(branch_id=str(b["branch_id"]), name=str(b.get("name") or "")))
    out.sort(key=lambda item: item.name.lower())
    return out


def _get_head_office_units_safe(uow: SupabaseUnitOfWork) -> List[HeadOfficeUnitOptionItem]:
    raw_units: List[Dict[str, Any]] = []
    try:
        fn = getattr(uow.users, "list_head_office_units", None)
        if callable(fn):
            candidate = fn()
            if isinstance(candidate, list):
                raw_units = candidate
    except Exception:
        raw_units = []
    if not raw_units:
        try:
            res = (
                uow.client.table("head_office_units")
                .select("unit_id, code, name, description")
                .eq("is_active", True)
                .order("sort_order")
                .execute()
            )
            data = getattr(res, "data", None)
            if isinstance(data, list):
                raw_units = data
        except Exception:
            raw_units = []
    out: List[HeadOfficeUnitOptionItem] = []
    for row in raw_units:
        if isinstance(row, dict) and row.get("unit_id"):
            out.append(
                HeadOfficeUnitOptionItem(
                    unit_id=str(row["unit_id"]),
                    code=str(row.get("code") or ""),
                    name=str(row.get("name") or ""),
                    description=row.get("description"),
                )
            )
    return out


@router.get("/head-office-units", response_model=List[HeadOfficeUnitOptionItem])
def list_head_office_units(
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch active Head Office controlling units for corporate provisioning and oversight."""
    role_clean = " ".join((current_user.role or "").strip().lower().replace("_", " ").split())
    if not (
        _is_admin(current_user)
        or _is_hr(current_user)
        or _is_am(current_user)
        or role_clean in ("director", "board director", "executive", "executive director", "auditor", "internal auditor", "chief auditor")
    ):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You do not have permission to view Head Office units.",
        )
    return _get_head_office_units_safe(uow)


# -----------------------------------------------------------------------------
# 1. User Directory & Listing
# -----------------------------------------------------------------------------
def _is_permission_error_message(msg: str) -> bool:
    low = (msg or "").lower()
    return any(
        tok in low
        for tok in (
            "only human resources",
            "only super admin",
            "only administrators",
            "human resources cannot",
            "do not have permission",
            "unauthorized",
            "cannot reset passwords for",
            "only reset passwords for",
            "branch managers can only",
            "area managers can only",
            "cannot reset your own",
        )
    )


def _sanitize_user_extra(raw: Any) -> Optional[Dict[str, Any]]:
    if not isinstance(raw, dict):
        return None
    cleaned = dict(raw)
    for k in ("mfa_secret", "mfa_backup_codes", "mfa_pending", "totp_secret"):
        cleaned.pop(k, None)
    return cleaned


@router.get("", response_model=UserListResponse)
def get_users(
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch users scoped to caller's role (app.py L13886)."""
    _check_not_co(current_user)

    user_dicts = UserService.list_users(current_user)

    # Fetch extra_fields for rich client data (scrubbing MFA secrets/recovery hashes)
    try:
        res_raw = uow.client.table("app_users").select("id, extra_fields").execute()
        extra_map = {
            r["id"]: _sanitize_user_extra(r.get("extra_fields"))
            for r in (res_raw.data or [])
            if r.get("id")
        }
    except Exception:
        extra_map = {}

    dossier_ids = set()
    if _is_admin(current_user) or _is_hr(current_user):
        try:
            res_prof = (
                uow.client.table("hr_staff_profiles")
                .select("user_id, job_title, guarantor_name, next_of_kin_name")
                .execute()
            )
            for row in (getattr(res_prof, "data", None) or []):
                uid_p = str(row.get("user_id") or "")
                if uid_p and (row.get("job_title") or row.get("guarantor_name") or row.get("next_of_kin_name")):
                    dossier_ids.add(uid_p)
        except Exception:
            dossier_ids = set()

    items: List[UserListItem] = []
    for u in user_dicts:
        uid = str(u.get("id") or "")
        u_scope = str(u.get("org_scope") or get_role_org_scope(u.get("role")))
        items.append(UserListItem(
            id=uid,
            username=u.get("username", ""),
            full_name=u.get("full_name", ""),
            role=u.get("role", ""),
            branch_name=u.get("branch_name"),
            branch_id=u.get("branch_id"),
            org_scope=u_scope,
            head_office_unit_id=u.get("head_office_unit_id"),
            head_office_unit_name=u.get("head_office_unit_name"),
            head_office_unit_code=u.get("head_office_unit_code"),
            is_active=bool(u.get("is_active", True)),
            created_at=str(u.get("created_at") or ""),
            last_login=str(u.get("last_login") or "Never"),
            has_hr_dossier=(uid in dossier_ids),
            extra_fields=extra_map.get(uid),
        ))

    return UserListResponse(
        users=items,
        total_count=len(items),
        available_branches=_get_scoped_branches(uow, current_user),
        available_head_office_units=_get_head_office_units_safe(uow) if (_is_admin(current_user) or _is_hr(current_user)) else [],
    )


# -----------------------------------------------------------------------------
# 2. Create User (Admin / HR / AM / BM)
# -----------------------------------------------------------------------------
@router.post("", response_model=CreateUserResponse)
def create_user(
    payload: CreateUserRequest,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Create a new user (strictly Admin / Super Admin / HR)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or Administrators can create staff accounts and assign branches.",
        )

    res = UserService.create_user(
        username=payload.username.strip(),
        full_name=payload.full_name.strip(),
        password=payload.password,
        role=payload.role.strip(),
        branch_name=payload.branch_name.strip() if payload.branch_name else "",
        requesting_user=current_user,
        head_office_unit_id=payload.head_office_unit_id,
        email=payload.email,
    )

    if not res.get("success"):
        msg = res.get("message", "Failed to create user.")
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN if _is_permission_error_message(msg) else status.HTTP_400_BAD_REQUEST,
            detail=msg,
        )

    created_user = res.get("user")
    user_item = None
    if created_user:
        c_scope = getattr(created_user, "org_scope", None) or get_role_org_scope(created_user.role)
        user_item = UserListItem(
            id=str(created_user.id or ""),
            username=created_user.username,
            full_name=created_user.full_name,
            role=created_user.role,
            branch_name=created_user.branch_name if created_user.branch_name else ("Head Office" if c_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA) else None),
            branch_id=created_user.branch_id or None,
            org_scope=c_scope,
            head_office_unit_id=getattr(created_user, "head_office_unit_id", None),
            head_office_unit_name=getattr(created_user, "head_office_unit_name", None) or None,
            head_office_unit_code=getattr(created_user, "head_office_unit_code", None) or None,
            is_active=created_user.is_active,
            created_at=str(created_user.created_at) if created_user.created_at else None,
            last_login="Never"
        )

    return CreateUserResponse(
        success=True,
        message=res.get("message", "User created successfully."),
        user=user_item
    )


# -----------------------------------------------------------------------------
# 3. Activate / Deactivate User
# -----------------------------------------------------------------------------
@router.post("/{user_id}/status", response_model=GenericActionResponse)
def toggle_user_status(
    user_id: str,
    payload: UserStatusToggleRequest,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Toggle user active status (strictly Admin / Super Admin / HR; AM/BM blocked)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or Administrators can activate or deactivate staff accounts.",
        )

    if payload.activate:
        res = UserService.activate_user(user_id, requesting_user=current_user)
    else:
        res = UserService.deactivate_user(user_id, requesting_user=current_user)

    if not res.get("success"):
        msg = res.get("message", "Failed to update user status.")
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN if _is_permission_error_message(msg) else status.HTTP_400_BAD_REQUEST,
            detail=msg,
        )

    if not payload.activate:
        get_revocation_store().revoke_user_sessions(user_id)
    invalidate_user_session_cache(user_id)
    if res.get("username"):
        invalidate_user_session_cache(str(res["username"]))
    return GenericActionResponse(success=True, message=res["message"])


# -----------------------------------------------------------------------------
# 4. Permanently Delete User (Admin Only)
# -----------------------------------------------------------------------------
@router.delete("/{user_id}", response_model=GenericActionResponse)
def delete_user(
    user_id: str,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Permanently delete user from system (Admin / Super Admin only)."""
    if not _is_admin(current_user):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Administrators can permanently delete user accounts.",
        )

    res = UserService.remove_user_permanently(user_id, requesting_user=current_user)
    if not res.get("success"):
        msg = res.get("message", "Failed to delete user.")
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN if _is_permission_error_message(msg) else status.HTTP_400_BAD_REQUEST,
            detail=msg,
        )

    get_revocation_store().revoke_user_sessions(user_id)
    invalidate_user_session_cache(user_id)
    if res.get("username"):
        invalidate_user_session_cache(str(res["username"]))
    return GenericActionResponse(success=True, message=res["message"])


# -----------------------------------------------------------------------------
# 5. Password Reset
# -----------------------------------------------------------------------------
@router.post("/password-reset", response_model=GenericActionResponse)
def reset_password(
    payload: PasswordResetRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Temporary password reset (CO or unverified break-glass recovery)."""
    _check_not_co(current_user)

    clean_username = payload.username.strip()
    res = UserService.reset_password(
        username=clean_username,
        new_password=payload.new_password,
        requesting_user=current_user,
    )
    if not res.get("success"):
        msg = res.get("message", "Failed to reset password.")
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN if _is_permission_error_message(msg) else status.HTTP_400_BAD_REQUEST,
            detail=msg,
        )

    target_uid = res.get("user_id")
    if not target_uid and uow is not None:
        try:
            target_rec = uow.users.find_by_username(clean_username)
            if target_rec:
                target_uid = target_rec.id
        except Exception:
            pass
    if target_uid:
        get_revocation_store().revoke_user_sessions(str(target_uid))
        invalidate_user_session_cache(str(target_uid))
    invalidate_user_session_cache(clean_username)
    return GenericActionResponse(success=True, message=res["message"])


@router.post("/password-reset/send-otp", response_model=GenericActionResponse)
def send_password_reset_otp(
    payload: SendPasswordResetOtpRequest,
    request: Request,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Triggers a non-blind 6-digit Email OTP password reset via Resend for verified non-CO staff."""
    _check_not_co(current_user)
    clean_username = payload.username.strip()
    res = UserService.send_password_reset_otp(
        username=clean_username,
        requesting_user=current_user,
        client_ip=extract_client_ip(request),
    )
    if not res.get("success"):
        code = int(res.get("status_code") or status.HTTP_400_BAD_REQUEST)
        raise HTTPException(status_code=code, detail=res.get("message", "Failed to send reset code."))
    return GenericActionResponse(success=True, message=res["message"])


# -----------------------------------------------------------------------------
# 6. Officer Turnover (Admin Only)
# -----------------------------------------------------------------------------
@router.post("/officer-turnover", response_model=GenericActionResponse)
def update_officer_turnover(
    payload: OfficerTurnoverRequest,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Update officer display name preserving historical username (Admin/HR, app.py L14026–14055)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only administrators or HR can update officer names."
        )

    res = UserService.update_officer_name(
        username=payload.username.strip(),
        new_name=payload.new_name.strip(),
        requesting_user=current_user,
    )
    if not res.get("success"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=res.get("message", "Failed to update officer name.")
        )

    invalidate_user_session_cache(payload.username.strip())
    if res.get("user_id"):
        invalidate_user_session_cache(str(res["user_id"]))
    return GenericActionResponse(success=True, message=res["message"])


# -----------------------------------------------------------------------------
# 7. Product Assignment (Admin & BM)
# -----------------------------------------------------------------------------
@router.get("/products/meta", response_model=ProductAssignmentMetaResponse)
def get_product_assignment_meta(
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch loan products and Credit Officers with current allowed products (app.py L14060–14095)."""
    _check_not_co(current_user)

    # Available products (DB-backed only; no hardcoded static fallback)
    try:
        res_prods = uow.client.table("loan_products").select("name").execute()
        available_products = [p["name"] for p in (res_prods.data or []) if p.get("name")]
    except Exception:
        available_products = []

    # Scoped CO users
    all_users = UserService.list_users(current_user)
    co_users = [
        u for u in all_users
        if str(u.get("role") or "").strip().lower() in ["credit officer", "co", "officer", "credit_officer"]
    ]

    # Fetch extra_fields
    co_meta: List[CreditOfficerProductMeta] = []
    for co in co_users:
        uid = str(co.get("id"))
        uname = co.get("username", "")
        fname = co.get("full_name") or uname

        try:
            res_u = uow.client.table("app_users").select("extra_fields").eq("id", uid).execute()
            extra = (res_u.data[0].get("extra_fields") or {}) if res_u.data else {}
            allowed = extra.get("allowed_products", [])
            if not isinstance(allowed, list):
                allowed = []
        except Exception:
            allowed = []

        co_meta.append(CreditOfficerProductMeta(
            id=uid,
            username=uname,
            full_name=fname,
            allowed_products=allowed,
        ))

    return ProductAssignmentMetaResponse(
        available_products=available_products,
        credit_officers=co_meta
    )


@router.post("/products/assign", response_model=GenericActionResponse)
def assign_products_to_officer(
    payload: AssignProductsRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Save allowed products for a Credit Officer (app.py L14098–14112)."""
    _check_not_co(current_user)

    target_uname = payload.username.strip()
    target_user = uow.users.find_by_username(target_uname)
    if not target_user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Credit Officer '{target_uname}' not found."
        )

    # BM & AM Scope Checks
    if _is_bm(current_user) and target_user.branch_id != current_user.branch_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You can only manage Credit Officers in your own branch."
        )
    if _is_am(current_user):
        am_bids = {str(bid) for bid in (current_user.assigned_branch_ids or []) if bid}
        if str(target_user.branch_id or "") not in am_bids:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Area Managers can only manage Credit Officers within their supervised branches."
            )

    try:
        res_raw = uow.client.table("app_users").select("extra_fields").eq("id", target_user.id).execute()
        extra_fields = dict((res_raw.data[0].get("extra_fields") or {}) if res_raw.data else {})
        extra_fields["allowed_products"] = payload.allowed_products

        uow.client.table("app_users").update({"extra_fields": extra_fields}).eq("id", target_user.id).execute()
        invalidate_user_session_cache(target_user.id)
        invalidate_user_session_cache(target_user.username)
        return GenericActionResponse(
            success=True,
            message=f"Successfully updated allowed products for {target_uname}."
        )
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Error updating products: {str(e)}"
        )


# -----------------------------------------------------------------------------
# 8. AM Branch Assignments (Admin Only)
# -----------------------------------------------------------------------------
@router.get("/am-assignments", response_model=AMAssignmentsResponse)
def get_am_assignments(
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch Area Managers and their current assigned branches (Admin and HR)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or administrators can view Area Manager branch assignments."
        )

    # 1. Fetch active operational branches (Head Office cannot be assigned to an AM)
    try:
        res_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).execute()
        all_branches = [
            BranchOptionItem(branch_id=str(b["branch_id"]), name=b["name"])
            for b in (res_b.data or [])
            if is_operational_branch_row(b)
        ]
    except Exception:
        all_branches = []

    # 2. Fetch Area Managers
    all_users = UserService.list_users(current_user)
    am_users = [u for u in all_users if u.get("role") in [ROLE_AREA_MANAGER, "Area Manager", "AM"]]

    am_items: List[AMAssignmentItem] = []
    for am in am_users:
        am_id = str(am["id"])
        assignments = UserService.get_am_assignments(am_id)
        assigned_ids = [str(a["branch_id"]) for a in assignments if a.get("branch_id")]
        assigned_names = [str(a["name"]) for a in assignments if a.get("name")]

        am_items.append(AMAssignmentItem(
            user_id=am_id,
            username=am.get("username", ""),
            full_name=am.get("full_name") or am.get("username", ""),
            assigned_branch_ids=assigned_ids,
            assigned_branch_names=assigned_names,
        ))

    return AMAssignmentsResponse(
        area_managers=am_items,
        all_branches=all_branches
    )


@router.post("/am-assignments", response_model=GenericActionResponse)
def save_am_assignments(
    payload: SaveAMAssignmentsRequest,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Save 5-7 branch assignments for an Area Manager (Admin and HR)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or administrators can assign branches to Area Managers."
        )

    res = UserService.save_am_assignments(
        am_id=payload.am_id,
        branch_ids=payload.branch_ids,
        requesting_user=current_user,
    )
    if not res.get("success"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=res.get("message", "Failed to assign branches.")
        )

    invalidate_user_session_cache(payload.am_id)
    if res.get("username"):
        invalidate_user_session_cache(str(res["username"]))
    return GenericActionResponse(success=True, message=res["message"])


# -----------------------------------------------------------------------------
# 9. Branch Closures & Settings
# -----------------------------------------------------------------------------
@router.get("/closures", response_model=BranchClosuresResponse)
def get_branch_closures(
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch custom branch closures (app.py L14231–14252)."""
    _check_not_co(current_user)

    try:
        # Branch map
        res_b = uow.client.table("branches").select("branch_id, name").execute()
        b_map = {str(b["branch_id"]): b["name"] for b in (res_b.data or [])}

        closures = uow.branch_closures.find_all()
        # Filter for AM and BM
        if _is_am(current_user):
            am_bids = set(str(bid) for bid in (current_user.assigned_branch_ids or []))
            closures = [c for c in closures if c.branch_id is None or str(c.branch_id) in am_bids]
        elif _is_bm(current_user):
            closures = [c for c in closures if c.branch_id is None or str(c.branch_id) == str(current_user.branch_id)]

        items: List[BranchClosureItem] = []
        for c in closures:
            b_name = b_map.get(str(c.branch_id), "Global") if c.branch_id else "Global"
            items.append(BranchClosureItem(
                id=str(c.id or ""),
                start_date=c.start_date.isoformat(),
                end_date=c.end_date.isoformat(),
                reason=c.reason or "",
                branch_id=str(c.branch_id) if c.branch_id else None,
                branch_name=b_name,
            ))
        return BranchClosuresResponse(
            closures=items,
            available_branches=_get_scoped_branches(uow, current_user),
        )
    except Exception:
        return BranchClosuresResponse(
            closures=[],
            available_branches=_get_scoped_branches(uow, current_user),
        )


@router.post("/closures", response_model=CreateBranchClosureResponse)
def create_branch_closure(
    payload: CreateBranchClosureRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Add new branch closure and reschedule loan installments (app.py L14177–14227)."""
    _check_not_co(current_user)

    target_branch_id = payload.branch_id
    if _is_am(current_user):
        am_bids = set(str(bid) for bid in (current_user.assigned_branch_ids or []))
        if not target_branch_id or str(target_branch_id) not in am_bids:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Area Managers can only create branch closures for their assigned branches."
            )
    elif _is_bm(current_user):
        target_branch_id = current_user.branch_id

    try:
        s_date = date.fromisoformat(payload.start_date[:10])
        e_date = date.fromisoformat(payload.end_date[:10])
    except Exception:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid date format. Expected YYYY-MM-DD."
        )

    if s_date > e_date:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Start date cannot be after end date."
        )

    try:
        closure = BranchClosure(
            id=None,
            start_date=s_date,
            end_date=e_date,
            reason=payload.reason.strip(),
            branch_id=target_branch_id
        )
        created = uow.branch_closures.create(closure)

        # Reschedule active loan schedules
        rescheduled_count = ScheduleService.reschedule_branch_loans_on_closure(
            uow=uow,
            branch_id=target_branch_id or "",
            start_date=s_date,
            end_date=e_date
        )

        from services.business_date_service import BusinessDateService
        BusinessDateService.invalidate_operational_cache(branch_name=target_branch_id)
        return CreateBranchClosureResponse(
            success=True,
            message="Branch closure added and loan schedules rescheduled successfully!",
            rescheduled_loans=rescheduled_count
        )
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Failed to add closure: {str(e)}"
        )


@router.delete("/closures/{closure_id}", response_model=GenericActionResponse)
def delete_branch_closure(
    closure_id: str,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Delete a branch closure entry."""
    _check_not_co(current_user)

    try:
        target_closure = None
        for c in uow.branch_closures.find_all():
            if str(c.id or "") == str(closure_id):
                target_closure = c
                break
        if not target_closure:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Closure not found or already deleted."
            )

        c_branch_id = str(target_closure.branch_id) if target_closure.branch_id else None
        if _is_bm(current_user):
            if not c_branch_id or c_branch_id != str(current_user.branch_id or ""):
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Branch Managers can only delete closures belonging to their own branch."
                )
        elif _is_am(current_user):
            am_bids = {str(bid) for bid in (current_user.assigned_branch_ids or []) if bid}
            if not c_branch_id or c_branch_id not in am_bids:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Area Managers can only delete closures within their assigned branches."
                )

        deleted = uow.branch_closures.delete(closure_id)
        if not deleted:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Closure not found or already deleted."
            )
        from services.business_date_service import BusinessDateService
        BusinessDateService.invalidate_operational_cache()
        return GenericActionResponse(success=True, message="Branch closure deleted successfully.")
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Failed to delete closure: {str(e)}"
        )


# -----------------------------------------------------------------------------
# 10. Audit Logs & Login History
# -----------------------------------------------------------------------------
@router.get("/audit-logs", response_model=UserAuditLogsResponse)
def get_user_audit_logs(
    limit: int = Query(200, ge=1, le=500),
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch user audit logs, scoped to branch for BM and supervised area for AM."""
    _check_not_co(current_user)

    try:
        query = uow.client.table("user_audit_logs").select("*")
        allowed_branch_tokens = None
        if _is_bm(current_user):
            branch_name = (current_user.branch or "").strip()
            if not branch_name:
                return UserAuditLogsResponse(logs=[], total_count=0)
            query = query.ilike("branch", f"*{branch_name}*")
        elif _is_am(current_user):
            am_bids = {str(bid) for bid in (current_user.assigned_branch_ids or []) if bid}
            if str(getattr(current_user, "org_scope", "") or "") == "BRANCH" and current_user.branch_id:
                am_bids.add(str(current_user.branch_id))
            if not am_bids:
                return UserAuditLogsResponse(logs=[], total_count=0)
            b_rows = uow.client.table("branches").select("branch_id, name").in_("branch_id", list(am_bids)).execute().data or []
            allowed_branch_tokens = set()
            for br in b_rows:
                bn = str(br.get("name") or "").strip().lower()
                if bn:
                    allowed_branch_tokens.add(bn)
                    allowed_branch_tokens.add(bn.replace(" branch", "").strip())
            if not allowed_branch_tokens:
                return UserAuditLogsResponse(logs=[], total_count=0)

        res = query.order("timestamp", desc=True).limit(limit).execute()
        rows = res.data or []
        if allowed_branch_tokens is not None:
            filtered_rows = []
            for r in rows:
                b_val = str(r.get("branch") or "").strip().lower()
                b_short = b_val.replace(" branch", "").strip()
                if b_val in allowed_branch_tokens or b_short in allowed_branch_tokens:
                    filtered_rows.append(r)
            rows = filtered_rows

        items = [
            UserAuditLogItem(
                id=str(r.get("id") or ""),
                timestamp=str(r.get("timestamp") or ""),
                username=r.get("username", "System"),
                role=r.get("role"),
                branch=r.get("branch"),
                action=r.get("action", ""),
                module=r.get("module"),
                entity_type=r.get("entity_type"),
                display_name=r.get("display_name"),
                status=r.get("status"),
            )
            for r in rows
        ]
        return UserAuditLogsResponse(logs=items, total_count=len(items))
    except Exception:
        return UserAuditLogsResponse(logs=[], total_count=0)


@router.get("/login-history", response_model=LoginHistoryResponse)
def get_login_history(
    limit: int = Query(200, ge=1, le=500),
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Fetch login history records (Admin, Super Admin, and HR)."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or administrators can view system login history."
        )

    try:
        rows = uow.login_history.find_recent(limit=limit)
        items = [
            LoginHistoryItem(
                id=str(r.get("id") or ""),
                user_id=str(r.get("user_id") or "") or None,
                login_time=str(r.get("login_time") or ""),
                username=r.get("username", ""),
                status=r.get("status", "SUCCESS"),
                session_id=r.get("session_id"),
                logout_time=str(r.get("logout_time")) if r.get("logout_time") else None,
                failed_attempts=int(r.get("failed_attempts") or 0),
                ip_address=r.get("ip_address"),
                device_name=r.get("device_name"),
                browser=r.get("browser"),
                operating_system=r.get("operating_system"),
            )
            for r in (rows or [])
        ]
        return LoginHistoryResponse(history=items, total_count=len(items))
    except Exception:
        return LoginHistoryResponse(history=[], total_count=0)



@router.post("/{user_id}/revoke-sessions", response_model=GenericActionResponse)
def revoke_user_sessions(
    user_id: str,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """
    Administratively terminates all active session tokens for the target user immediately.
    Restricted strictly to Admin / Super Admin / HR (AM and BM blocked).
    """
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Human Resources or Administrators can revoke staff sessions."
        )

    target_user = uow.users.find_by_id(user_id)
    if not target_user:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="Target user not found."
        )

    target_norm = UserService._norm_role(target_user.role)
    caller_is_super = is_super_admin_role(getattr(current_user, "role", None))
    if UserService._is_super_admin_role(target_user.role) and not caller_is_super:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Super Admin can revoke active sessions for a Super Admin account."
        )
    if _is_hr(current_user) and target_norm in HR_PROTECTED_ROLES:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Human Resources cannot revoke sessions for Admin, Director, or Auditor accounts."
        )

    from auth.token_store import get_revocation_store
    get_revocation_store().revoke_user_sessions(user_id)
    invalidate_user_session_cache(user_id)
    invalidate_user_session_cache(target_user.username)

    from services.audit_log_service import AuditLogService
    AuditLogService.log_user_action(
        action="USER_SESSIONS_REVOKED",
        target_user_id=user_id,
        display_name=target_user.username,
        new={"revoked_by": current_user.username}
    )

    return GenericActionResponse(
        success=True,
        message=f"All active sessions for user '{target_user.username}' have been revoked."
    )


# -----------------------------------------------------------------------------
# 11. Full Staff Profile / Role / Branch Edit (Admin / Super Admin)
# -----------------------------------------------------------------------------
@router.patch("/{user_id}", response_model=CreateUserResponse)
def update_user_profile(
    user_id: str,
    payload: UpdateUserProfileRequest,
    current_user: CurrentUser = Depends(get_current_user),
):
    """Update user full_name, role, branch_id/branch_name, Head Office unit, or username with RBAC & session guards."""
    if not (_is_admin(current_user) or _is_hr(current_user)):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only administrators or HR can modify staff profiles, roles, or assignments.",
        )

    res = UserService.update_user_profile_admin(
        user_id=user_id,
        username=payload.username,
        full_name=payload.full_name,
        role=payload.role,
        branch_id=payload.branch_id,
        branch_name=payload.branch_name,
        head_office_unit_id=payload.head_office_unit_id,
        clear_branch=payload.clear_branch,
        reason=payload.reason,
        requesting_user=current_user,
    )
    if not res.get("success"):
        msg = res.get("message", "Failed to update user.")
        low_msg = msg.lower()
        code = (
            status.HTTP_403_FORBIDDEN
            if ("only super admin" in low_msg or "human resources cannot" in low_msg)
            else status.HTTP_400_BAD_REQUEST
        )
        raise HTTPException(status_code=code, detail=msg)

    if res.get("security_changed"):
        get_revocation_store().revoke_user_sessions(user_id)
    invalidate_user_session_cache(user_id)
    if res.get("old_username"):
        invalidate_user_session_cache(str(res["old_username"]))
    updated = res.get("user")
    user_item = None
    if updated:
        if getattr(updated, "username", None):
            invalidate_user_session_cache(str(updated.username))
        u_scope = getattr(updated, "org_scope", None) or get_role_org_scope(updated.role)
        user_item = UserListItem(
            id=str(updated.id or user_id),
            username=updated.username,
            full_name=updated.full_name,
            role=updated.role,
            branch_name=updated.branch_name if updated.branch_name else ("Head Office" if u_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA) else None),
            branch_id=updated.branch_id or None,
            org_scope=u_scope,
            head_office_unit_id=getattr(updated, "head_office_unit_id", None),
            head_office_unit_name=getattr(updated, "head_office_unit_name", None) or None,
            head_office_unit_code=getattr(updated, "head_office_unit_code", None) or None,
            is_active=updated.is_active,
            created_at=str(updated.created_at) if updated.created_at else None,
            last_login=str(updated.last_login) if updated.last_login else "Never",
        )
    return CreateUserResponse(success=True, message=res.get("message", "User updated."), user=user_item)
