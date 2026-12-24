"""
api/routes/admin/system.py
Unified System Control Hub FastAPI Routes.

RBAC Split:
- Admin & Super Admin: Products & Rates CRUD, Groups CRUD, Members CRUD/reassignment,
  Inventory Reorder/Status controls, Branch Misc Officer assignment.
- Super Admin ONLY (`require_super_admin()`): Technical Branch parameters & creation,
  System `settings` editor, Soft-Delete/Restore, Status Recovery Overrides,
  Read-Only System Database Explorer, and Backend Cache Flush.
"""
from __future__ import annotations

from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field

from api.dependencies import (
    get_uow,
    is_super_admin_user,
    require_role,
    require_role_with_super_admin,
    require_super_admin,
)
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.system_admin_service import SystemAdminService

router = APIRouter(prefix="/api/v1/admin/system", tags=["System Control Hub"])

_ADMIN_ROLES = ["Admin", "Super Admin", "ADMIN"]


# =============================================================================
# REQUEST SCHEMAS
# =============================================================================
class ProductCreateInput(BaseModel):
    name: str = Field(..., min_length=1)
    product_category: str = Field("Finance", description="Finance or Asset")
    repayment_cycle: str = Field("Weekly", description="Daily, Weekly, Monthly, or One-Time")
    markup_rate: float = Field(..., ge=0)
    contingency_rate: Optional[float] = Field(1.0, ge=0)
    installments: int = Field(..., ge=1)
    max_term: Optional[int] = Field(None, ge=1)
    rounding_rule: int = Field(50, ge=1)
    force_gap_multiple: int = Field(0, ge=0)
    is_one_time: bool = False
    is_active: bool = True
    credit_form_fee: float = Field(0.0, ge=0)
    risk_premium: float = Field(0.0, ge=0)
    processing_fee_rate: float = Field(0.0, ge=0)
    savings_rule: float = Field(0.0, ge=0)
    savings_requirement: float = Field(0.0, ge=0)
    grace_period: int = Field(0, ge=0)
    penalties: float = Field(0.0, ge=0)
    penalty_rule: Optional[str] = None
    eligibility_threshold: float = Field(90.0, ge=0)
    review_meeting_count: int = Field(12, ge=1)


class ProductUpdateInput(BaseModel):
    name: Optional[str] = None
    product_category: Optional[str] = None
    repayment_cycle: Optional[str] = None
    markup_rate: Optional[float] = Field(None, ge=0)
    contingency_rate: Optional[float] = Field(None, ge=0)
    interest_rate: Optional[float] = Field(None, ge=0)
    installments: Optional[int] = Field(None, ge=1)
    max_term: Optional[int] = Field(None, ge=1)
    rounding_rule: Optional[int] = Field(None, ge=1)
    force_gap_multiple: Optional[int] = Field(None, ge=0)
    is_one_time: Optional[bool] = None
    is_active: Optional[bool] = None
    credit_form_fee: Optional[float] = Field(None, ge=0)
    risk_premium: Optional[float] = Field(None, ge=0)
    processing_fee_rate: Optional[float] = Field(None, ge=0)
    savings_rule: Optional[float] = Field(None, ge=0)
    savings_requirement: Optional[float] = Field(None, ge=0)
    grace_period: Optional[int] = Field(None, ge=0)
    penalties: Optional[float] = Field(None, ge=0)
    penalty_rule: Optional[str] = None
    eligibility_threshold: Optional[float] = Field(None, ge=0)
    review_meeting_count: Optional[int] = Field(None, ge=1)


class GroupCreateInput(BaseModel):
    name: str = Field(..., min_length=1)
    group_number: Optional[str] = None
    meeting_day: str = Field("Monday")
    branch_id: str = Field(..., min_length=1)
    officer_id: Optional[str] = None
    leader_name: Optional[str] = None
    status: str = Field("Active")


class GroupUpdateInput(BaseModel):
    name: Optional[str] = None
    group_number: Optional[str] = None
    meeting_day: Optional[str] = None
    branch_id: Optional[str] = None
    officer_id: Optional[str] = None
    leader_name: Optional[str] = None
    status: Optional[str] = None
    cascade_members_officer: bool = False


class MemberGuarantorPatch(BaseModel):
    full_name: Optional[str] = None
    nickname: Optional[str] = None
    phone: Optional[str] = None
    address: Optional[str] = None
    occupation: Optional[str] = None
    relationship: Optional[str] = None
    office_address: Optional[str] = None
    marital_status: Optional[str] = None
    id_means: Optional[str] = None
    id_number: Optional[str] = None


class MemberUpdateInput(BaseModel):
    name: Optional[str] = None
    nickname: Optional[str] = None
    phone: Optional[str] = None
    address: Optional[str] = None
    business_type: Optional[str] = None
    business_address: Optional[str] = None
    marital_status: Optional[str] = None
    gender: Optional[str] = None
    occupation: Optional[str] = None
    average_monthly_income: Optional[float] = Field(None, ge=0)
    other_obligations: Optional[str] = None
    id_means: Optional[str] = None
    id_number: Optional[str] = None
    client_code: Optional[str] = None
    branch_id: Optional[str] = None
    group_id: Optional[str] = None
    officer_id: Optional[str] = None
    target_status: Optional[str] = None
    status_reason: Optional[str] = None
    guarantor: Optional[MemberGuarantorPatch] = None


class ReorderLevelInput(BaseModel):
    branch_id: str = Field(..., min_length=1)
    item_id: str = Field(..., min_length=1)
    reorder_level: int = Field(..., ge=0)


class CatalogToggleInput(BaseModel):
    is_active: bool


class AssignMiscOfficerInput(BaseModel):
    officer_id: str = Field(..., min_length=1)


class BranchCreateInput(BaseModel):
    name: str = Field(..., min_length=1)
    code: str = Field(..., min_length=1)
    zone_id: Optional[str] = None
    is_active: bool = True
    dormancy_threshold_days: int = Field(90, ge=1)
    working_days: List[str] = Field(default_factory=lambda: ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"])
    meeting_days: List[str] = Field(default_factory=list)
    default_loan_products: List[str] = Field(default_factory=list)


class BranchTechnicalUpdateInput(BaseModel):
    name: Optional[str] = None
    code: Optional[str] = None
    zone_id: Optional[str] = None
    is_active: Optional[bool] = None
    dormancy_threshold_days: Optional[int] = Field(None, ge=1)
    working_days: Optional[List[str]] = None
    meeting_days: Optional[List[str]] = None
    default_loan_products: Optional[List[str]] = None


class SettingUpsertInput(BaseModel):
    key: str = Field(..., min_length=1)
    value: str = Field(...)
    description: Optional[str] = None


# =============================================================================
# SHARED ADMIN + SUPER ADMIN ENDPOINTS
# =============================================================================
@router.get("/overview")
def get_system_overview(
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return SystemAdminService.get_overview(uow, is_super_admin=is_super_admin_user(current_user))


# --- Products & Rates ---
@router.get("/products")
def list_system_products(
    include_deleted: bool = Query(False),
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    allow_del = bool(include_deleted and is_super_admin_user(current_user))
    items = SystemAdminService.list_products(uow, include_deleted=allow_del)
    return {"items": items, "forward_only_policy": True}


@router.post("/products")
def create_system_product(
    payload: ProductCreateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.create_product(uow, current_user, payload.model_dump())
        return {"success": True, "item": item, "message": f"Created product '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.patch("/products/{product_id}")
def update_system_product(
    product_id: str,
    payload: ProductUpdateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.update_product(
            uow, current_user, product_id, payload.model_dump(exclude_unset=True)
        )
        return {
            "success": True,
            "item": item,
            "forward_only": True,
            "message": f"Updated '{item['name']}'. Rate and term changes apply forward-only to new loans.",
        }
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.delete("/products/{product_id}")
def delete_system_product(
    product_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_product_deleted(uow, current_user, product_id, deleted=True)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.post("/products/{product_id}/restore")
def restore_system_product(
    product_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_product_deleted(uow, current_user, product_id, deleted=False)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


# --- Groups ---
@router.get("/groups")
def list_system_groups(
    branch_id: Optional[str] = Query(None),
    officer_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    include_deleted: bool = Query(False),
    limit: int = Query(100, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    allow_del = bool(include_deleted and is_super_admin_user(current_user))
    return SystemAdminService.list_groups(
        uow,
        branch_id=branch_id,
        officer_id=officer_id,
        search=search,
        include_deleted=allow_del,
        limit=limit,
        offset=offset,
    )


@router.post("/groups")
def create_system_group(
    payload: GroupCreateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.create_group(uow, current_user, payload.model_dump())
        return {"success": True, "item": item, "message": f"Group '{item['name']}' created."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.patch("/groups/{group_id}")
def update_system_group(
    group_id: str,
    payload: GroupUpdateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.update_group(
            uow, current_user, group_id, payload.model_dump(exclude_unset=True)
        )
        return {"success": True, "item": item, "message": f"Group '{item['name']}' updated."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.delete("/groups/{group_id}")
def delete_system_group(
    group_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_group_deleted(uow, current_user, group_id, deleted=True)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.post("/groups/{group_id}/restore")
def restore_system_group(
    group_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_group_deleted(uow, current_user, group_id, deleted=False)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


# --- Members ---
@router.get("/members")
def list_system_members(
    branch_id: Optional[str] = Query(None),
    group_id: Optional[str] = Query(None),
    status_name: Optional[str] = Query(None, alias="status"),
    search: Optional[str] = Query(None),
    include_deleted: bool = Query(False),
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    allow_del = bool(include_deleted and is_super_admin_user(current_user))
    return SystemAdminService.list_members(
        uow,
        branch_id=branch_id,
        group_id=group_id,
        status_name=status_name,
        search=search,
        include_deleted=allow_del,
        limit=limit,
        offset=offset,
    )


@router.get("/members/{client_id}")
def get_system_member_detail(
    client_id: str,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.get_member_detail(uow, client_id)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(ve))


@router.patch("/members/{client_id}")
def update_system_member(
    client_id: str,
    payload: MemberUpdateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        dump = payload.model_dump(exclude_unset=True)
        item = SystemAdminService.update_member(
            uow,
            current_user,
            client_id,
            dump,
            is_super_admin=is_super_admin_user(current_user),
        )
        return {"success": True, "item": item, "message": f"Member '{item['name']}' updated."}
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.delete("/members/{client_id}")
def delete_system_member(
    client_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_member_deleted(uow, current_user, client_id, deleted=True)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.post("/members/{client_id}/restore")
def restore_system_member(
    client_id: str,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_member_deleted(uow, current_user, client_id, deleted=False)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


# --- Inventory & Catalog Complementary Helpers ---
@router.patch("/inventory/reorder-level")
def set_inventory_reorder_level(
    payload: ReorderLevelInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(["Procurement Officer", "Asset Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_inventory_reorder_level(
            uow, current_user, payload.branch_id, payload.item_id, payload.reorder_level
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.patch("/catalog-item/{item_id}/active")
def toggle_catalog_item_active(
    item_id: str,
    payload: CatalogToggleInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(["Procurement Officer", "Asset Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.set_catalog_item_active(uow, current_user, item_id, payload.is_active)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


# --- Branches & Misc Officer Assignment ---
@router.get("/branches")
def list_system_branches(
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": SystemAdminService.list_branches_detail(uow)}


@router.post("/branches/{branch_id}/misc-officer")
def assign_branch_misc_officer(
    branch_id: str,
    payload: AssignMiscOfficerInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.assign_misc_officer(uow, current_user, branch_id, payload.officer_id)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


# =============================================================================
# SUPER ADMIN EXCLUSIVE TECHNICAL ENDPOINTS
# =============================================================================
@router.post("/technical/branches")
def create_branch_technical(
    payload: BranchCreateInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.create_branch(uow, current_user, payload.model_dump())
        return {"success": True, "item": item, "message": f"Branch '{item['name']}' created."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.patch("/technical/branches/{branch_id}")
def update_branch_technical(
    branch_id: str,
    payload: BranchTechnicalUpdateInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.update_branch_technical(
            uow, current_user, branch_id, payload.model_dump(exclude_unset=True)
        )
        return {"success": True, "item": item, "message": f"Technical settings updated for '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.get("/technical/settings")
def list_system_settings(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": SystemAdminService.list_settings(uow)}


@router.put("/technical/settings")
def upsert_system_setting(
    payload: SettingUpsertInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = SystemAdminService.upsert_setting(
            uow, current_user, payload.key, payload.value, payload.description
        )
        return {"success": True, "item": item, "message": f"Setting '{item['key']}' saved."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.get("/technical/records/{entity}")
def inspect_system_records(
    entity: str,
    branch_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return SystemAdminService.inspect_records(
            uow, entity=entity, branch_id=branch_id, search=search, limit=limit, offset=offset
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.post("/technical/cache/flush")
def flush_system_caches(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return SystemAdminService.flush_system_caches(uow, current_user)


@router.get("/telemetry")
def get_system_telemetry(
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Live infrastructure & ledger integrity telemetry strictly for Admin / Super Admin
    inside System Control. Uses the read-only SQL aggregate RPC (zero full-table scan).
    """
    import time
    from config.roles import is_operational_branch_row
    from services.business_date_service import BusinessDateService
    from services.circuit_breaker import get_circuit_breaker
    from services.metrics_service import get_metrics_service

    today_iso = BusinessDateService.get_nigeria_today().isoformat()
    db_t0 = time.monotonic()
    db_connected = False
    db_latency_ms = 0.0
    db_error_name = ""
    field_branch_ids: List[str] = []
    try:
        res_branches = uow.client.table("branches").select("branch_id, name, code, is_operational").execute()
        db_connected = True
        db_latency_ms = round((time.monotonic() - db_t0) * 1000.0, 1)
        for br in (res_branches.data or []):
            if not is_operational_branch_row(br):
                continue
            bid = str(br.get("branch_id") or "").strip()
            if bid:
                field_branch_ids.append(bid)
    except Exception as db_exc:
        db_connected = False
        db_error_name = type(db_exc).__name__

    pending_reversals_cnt = 0
    try:
        res_rev_p = uow.client.table("correction_requests").select("id", count="exact").eq("status", "Pending").execute()
        cnt = getattr(res_rev_p, "count", None)
        pending_reversals_cnt = cnt if isinstance(cnt, int) else len(res_rev_p.data or [])
    except Exception:
        pass

    pending_loans_cnt = 0
    try:
        res_loan_p = uow.client.table("loans").select("loan_id", count="exact").in_("status", ["PENDING", "Pending", "AWAITING_APPROVAL"]).execute()
        cnt = getattr(res_loan_p, "count", None)
        pending_loans_cnt = cnt if isinstance(cnt, int) else len(res_loan_p.data or [])
    except Exception:
        pass

    pending_eod_cnt = 0
    confirmed_eod_branch_ids = set()
    try:
        res_eod = uow.client.table("area_eod_confirmations").select("branch_id, status").eq("closure_date", today_iso).execute()
        for row in (res_eod.data or []):
            bid = str(row.get("branch_id") or "").strip()
            e_st = str(row.get("status") or "").upper()
            if e_st in ("CONFIRMED", "CLOSED", "BRANCH_CONFIRMED", "AREA_LOCKED") and bid:
                confirmed_eod_branch_ids.add(bid)
            elif e_st in ("PENDING", "READY_FOR_REVIEW") and bid:
                pending_eod_cnt += 1
    except Exception:
        pass

    ledger_entries_cnt = 0
    ledger_variance = 0.0
    ledger_verified = False
    ledger_balanced = False
    try:
        rpc_res = uow.client.rpc("get_ledger_integrity_summary", {}).execute()
        raw = getattr(rpc_res, "data", None)
        if isinstance(raw, list):
            raw = raw[0] if raw else None
        if isinstance(raw, dict) and "get_ledger_integrity_summary" in raw:
            raw = raw["get_ledger_integrity_summary"]
        if isinstance(raw, dict) and "total_entries" in raw:
            ledger_verified = True
            ledger_entries_cnt = int(raw.get("total_entries") or 0)
            ledger_variance = round(float(raw.get("variance") or 0.0), 2)
            ledger_balanced = bool(raw.get("is_balanced"))
    except Exception:
        ledger_verified = False

    pending_backlog = pending_reversals_cnt + pending_loans_cnt + pending_eod_cnt
    cb_status = get_circuit_breaker("database").get_status()
    cb_state = str(cb_status.get("state") or "UNKNOWN")
    active_alerts = get_metrics_service().get_active_alerts()

    if not db_connected or cb_state != "CLOSED":
        projection_status = f"Degraded ({db_error_name or cb_state})"
    elif active_alerts:
        projection_status = f"Attention ({len(active_alerts)} active alerts)"
    elif pending_backlog > 0:
        projection_status = f"Live ({pending_backlog} queued approvals)"
    else:
        projection_status = f"Live ({db_latency_ms:.0f} ms)"

    if field_branch_ids:
        closed_cnt = len([b for b in field_branch_ids if b in confirmed_eod_branch_ids])
        eod_sync_status = f"{closed_cnt}/{len(field_branch_ids)} Field Branches EOD Closed"
    else:
        eod_sync_status = "0 Field Branches Found"

    audit_state_str = (
        f"Verified Balanced ({ledger_entries_cnt:,} ledger rows)"
        if (ledger_verified and ledger_balanced)
        else (f"Variance Detected (NGN {ledger_variance:,.2f}, {ledger_entries_cnt:,} rows)" if ledger_verified else "Ledger Check Unavailable")
    )

    return {
        "engine_health": {
            "projection_engine_status": projection_status,
            "pending_event_backlog": pending_backlog,
            "offline_device_sync_status": eod_sync_status,
            "database_cluster": f"Connected ({db_latency_ms:.0f} ms)" if db_connected else f"Unavailable ({db_error_name or cb_state})",
            "immutable_audit_state": audit_state_str,
            "total_ledger_entries": ledger_entries_cnt,
            "ledger_variance": ledger_variance,
            "ledger_balanced": ledger_balanced,
            "db_latency_ms": db_latency_ms,
        },
        "queues": {
            "pending_reversals": pending_reversals_cnt,
            "pending_loans": pending_loans_cnt,
            "pending_eod": pending_eod_cnt,
        },
    }


from api.routes.admin.system_ext import ext_router as _system_ext_router
router.include_router(_system_ext_router)
