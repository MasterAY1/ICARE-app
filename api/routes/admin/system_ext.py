"""
api/routes/admin/system_ext.py
Extended FastAPI endpoints for System Control Hub Phases 2-4 (BIA-ADMIN-SYS-002).
Mounted into /api/v1/admin/system via api/routes/admin/system.py.
"""
from __future__ import annotations

from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import Response
from pydantic import BaseModel, Field

from api.dependencies import get_uow, require_role, require_super_admin
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services import system_admin_operations as ops
from services.client_service import ClientService
from services.correction_service import CorrectionService
from services.monthly_report_workflow_service import MonthlyReportWorkflowService
from services.overdue_automation_service import OverdueAutomationService
from services.savings_service import SavingsService
from services.schedule_service import ScheduleService

ext_router = APIRouter()

_ADMIN_ROLES = ["Admin", "Super Admin", "ADMIN"]


# =============================================================================
# REQUEST SCHEMAS
# =============================================================================
class ReversalRequestInput(BaseModel):
    record_id: str = Field(..., min_length=1)
    record_type: str = Field(..., min_length=1)
    branch_id: Optional[str] = None
    reason: str = Field(..., min_length=10)


class ApprovalActionInput(BaseModel):
    action: str = Field(..., description="APPROVE or REJECT")
    notes_or_reason: Optional[str] = None
    operational_date: Optional[str] = None


class EodApprovalActionInput(BaseModel):
    branch_id: str = Field(..., min_length=1)
    closure_date: str = Field(..., min_length=10)
    action: str = Field(..., description="APPROVE or REJECT")
    notes_or_reason: Optional[str] = None


class LoanNonFinancialUpdateInput(BaseModel):
    officer_id: Optional[str] = None
    notes: Optional[str] = None


class GuarantorUpdateInput(BaseModel):
    name: Optional[str] = None
    phone: Optional[str] = None
    address: Optional[str] = None
    occupation: Optional[str] = None
    business_address: Optional[str] = None
    id_means: Optional[str] = None
    id_number: Optional[str] = None


class BusinessDateSetInput(BaseModel):
    business_date: str = Field(..., min_length=10)
    reason: str = Field(..., min_length=10)
    force_non_working: bool = False


class EodReopenInput(BaseModel):
    branch_id: str = Field(..., min_length=1)
    target_date: str = Field(..., min_length=10)
    reopen_master_cashbook: bool = True
    reopen_area_confirmation: bool = True
    reason: str = Field(..., min_length=10)


class MonthlyReportReopenInput(BaseModel):
    reason: str = Field(..., min_length=10)


class AuthUnlockInput(BaseModel):
    limit_key: str = Field(..., min_length=1)
    reason: Optional[str] = None


class RegionUpsertInput(BaseModel):
    name: str = Field(..., min_length=1)


class ZoneUpsertInput(BaseModel):
    name: str = Field(..., min_length=1)
    region_id: Optional[str] = None


class ScheduleShiftInput(BaseModel):
    branch_id: str = Field(..., min_length=1)
    from_date: str = Field(..., min_length=10)
    group_id: Optional[str] = None
    loan_id: Optional[str] = None
    target_meeting_day: Optional[str] = None
    reason: Optional[str] = None
    dry_run: bool = True


class IdempotencyReleaseInput(BaseModel):
    key: str = Field(..., min_length=1)
    reason: str = Field(..., min_length=10)


class PostingRuleToggleInput(BaseModel):
    enabled: bool
    reason: str = Field(..., min_length=10)


class PostingRuleCreateInput(BaseModel):
    event_type: str = Field(..., min_length=1)
    debit_account: str = Field(..., min_length=1)
    credit_account: str = Field(..., min_length=1)
    reason: str = Field(..., min_length=10)
    effective_from: Optional[str] = None


class ClientStatusMetaUpdateInput(BaseModel):
    name: Optional[str] = None
    description: Optional[str] = None
    color_code: Optional[str] = None
    sort_order: Optional[int] = Field(None, ge=0)


class NotificationCreateInput(BaseModel):
    type: str = Field("SYSTEM_BROADCAST")
    recipient: str = Field("ALL")
    title: str = Field(..., min_length=2)
    message: str = Field(..., min_length=5)


# =============================================================================
# SHARED ADMIN + SUPER ADMIN ENDPOINTS (OPERATIONAL GOVERNANCE)
# =============================================================================
@ext_router.get("/approvals/summary")
def get_admin_approvals_summary(
    branch_id: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.get_approvals_summary(uow, branch_id=branch_id)


@ext_router.post("/reversals/request")
def create_reversal_request(
    payload: ReversalRequestInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        req_id = CorrectionService.request_correction(
            uow=uow,
            record_id=payload.record_id,
            record_type=payload.record_type,
            reason=payload.reason.strip(),
            requested_by=current_user.id or current_user.username,
            branch_id=payload.branch_id,
        )
        return {
            "success": True,
            "request_id": req_id,
            "message": "Reversal request submitted. Another manager must approve (four-eyes required).",
        }
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/approvals/withdrawal/{request_id}")
def act_on_withdrawal_request(
    request_id: str,
    payload: ApprovalActionInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.approve_or_reject_withdrawal(
            uow, current_user, request_id, payload.action, payload.notes_or_reason, payload.operational_date
        )
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/approvals/treasury/{request_id}")
def act_on_treasury_request(
    request_id: str,
    payload: ApprovalActionInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.approve_or_reject_treasury_request(uow, current_user, request_id, payload.action, payload.notes_or_reason)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/approvals/transfer/{transfer_id}")
def act_on_client_transfer(
    transfer_id: str,
    payload: ApprovalActionInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.approve_or_reject_client_transfer(uow, current_user, transfer_id, payload.action, payload.notes_or_reason)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/approvals/eod")
def act_on_eod_confirmation(
    payload: EodApprovalActionInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.approve_or_reject_eod_confirmation(
            uow, current_user, payload.branch_id, payload.closure_date, payload.action, payload.notes_or_reason
        )
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/approvals/profile-update/{request_id}")
def act_on_profile_update(
    request_id: str,
    payload: ApprovalActionInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        act = payload.action.strip().upper()
        actor_ident = current_user.id or current_user.username
        if act == "APPROVE":
            return ClientService.approve_profile_update_request(uow, request_id, approved_by=actor_ident)
        if act == "REJECT":
            reason = (payload.notes_or_reason or "").strip()
            if len(reason) < 5:
                raise ValueError("Rejection reason (at least 5 characters) is required.")
            return ClientService.reject_profile_update_request(uow, request_id, rejected_by=actor_ident, reason=reason)
        raise ValueError("Action must be 'APPROVE' or 'REJECT'.")
    except Exception as ex:
        code = status.HTTP_403_FORBIDDEN if "SELF_APPROVAL" in str(ex) or "Four-Eyes" in str(ex) else status.HTTP_400_BAD_REQUEST
        raise HTTPException(status_code=code, detail=str(ex))


# --- Loans Non-Financial & Member Guarantors / Sequences / Docs ---
@ext_router.get("/loans")
def list_system_loans(
    branch_id: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    officer_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    limit: int = Query(50, ge=1, le=100),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.list_loans_admin(uow, branch_id=branch_id, status_filter=status_filter, officer_id=officer_id, search=search, limit=limit, offset=offset)


@ext_router.patch("/loans/{loan_id}")
def update_loan_metadata(
    loan_id: str,
    payload: LoanNonFinancialUpdateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.update_loan_non_financial(uow, current_user, loan_id, officer_id=payload.officer_id, notes=payload.notes)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/groups/{group_id}/resync-sequence")
def resync_group_member_sequence(
    group_id: str,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.resync_group_sequence(uow, current_user, group_id)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/members/{client_id}/guarantors")
def get_member_guarantors(
    client_id: str,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.list_member_guarantors(uow, client_id)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(ve))


@ext_router.patch("/guarantors/{guarantor_id}")
def update_guarantor(
    guarantor_id: str,
    payload: GuarantorUpdateInput,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.update_guarantor_record(uow, current_user, guarantor_id, payload.model_dump(exclude_unset=True))
        return {"success": True, "item": item, "message": "Guarantor details updated."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/members/{client_id}/documents")
def get_member_kyc_documents(
    client_id: str,
    current_user: CurrentUser = Depends(require_role(_ADMIN_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.get_member_documents(uow, client_id)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(ve))


# =============================================================================
# SUPER ADMIN EXCLUSIVE TECHNICAL ENDPOINTS
# =============================================================================
@ext_router.patch("/technical/branches/{branch_id}/business-date")
def set_branch_business_date(
    branch_id: str,
    payload: BusinessDateSetInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.update_branch_business_date(
            uow, current_user, branch_id, payload.business_date, payload.reason, payload.force_non_working
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/eod-status")
def list_technical_eod_status(
    branch_id: Optional[str] = Query(None),
    date_from: Optional[str] = Query(None),
    date_to: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_eod_status(uow, branch_id=branch_id, date_from=date_from, date_to=date_to, status_filter=status_filter)}


@ext_router.post("/technical/eod/reopen")
def reopen_eod_status(
    payload: EodReopenInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.reopen_eod_day(
            uow,
            current_user,
            payload.branch_id,
            payload.target_date,
            payload.reason,
            reopen_master_cashbook=payload.reopen_master_cashbook,
            reopen_area_confirmation=payload.reopen_area_confirmation,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/monthly-reports")
def list_technical_monthly_reports(
    branch_id: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_monthly_reports(uow, branch_id=branch_id, year=year, status_filter=status_filter)}


@ext_router.post("/technical/monthly-reports/{submission_id}/reopen")
def reopen_monthly_report(
    submission_id: str,
    payload: MonthlyReportReopenInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return MonthlyReportWorkflowService.reopen_by_super_admin(
            uow=uow,
            submission_id=submission_id,
            admin_user_id=current_user.id or "",
            admin_username=current_user.username,
            reason=payload.reason,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/auth-lockouts")
def list_auth_lockouts(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_auth_lockouts(uow)}


@ext_router.post("/technical/auth-lockouts/unlock")
def unlock_auth_key(
    payload: AuthUnlockInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.unlock_auth_key(uow, current_user, payload.limit_key, payload.reason)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/technical/auth-lockouts/clear-expired")
def clear_expired_auth_lockouts(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.clear_expired_auth_lockouts(uow, current_user)


@ext_router.get("/technical/hierarchy")
def list_org_hierarchy(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.list_hierarchy(uow)


@ext_router.post("/technical/regions")
def create_region(
    payload: RegionUpsertInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.upsert_region(uow, current_user, payload.name)
        return {"success": True, "item": item, "message": f"Created region '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.patch("/technical/regions/{region_id}")
def update_region(
    region_id: str,
    payload: RegionUpsertInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.upsert_region(uow, current_user, payload.name, region_id=region_id)
        return {"success": True, "item": item, "message": f"Updated region '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/technical/zones")
def create_zone(
    payload: ZoneUpsertInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.upsert_zone(uow, current_user, payload.name, region_id=payload.region_id)
        return {"success": True, "item": item, "message": f"Created zone '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.patch("/technical/zones/{zone_id}")
def update_zone(
    zone_id: str,
    payload: ZoneUpsertInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.upsert_zone(uow, current_user, payload.name, region_id=payload.region_id, zone_id=zone_id)
        return {"success": True, "item": item, "message": f"Updated zone '{item['name']}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/technical/loans/shift-schedule")
def shift_loans_schedule(
    payload: ScheduleShiftInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.shift_loan_schedules(
            uow,
            current_user,
            branch_id=payload.branch_id,
            from_date=payload.from_date,
            group_id=payload.group_id,
            loan_id=payload.loan_id,
            target_meeting_day=payload.target_meeting_day,
            reason=payload.reason,
            dry_run=payload.dry_run,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/batch/sweep-laps-preview")
def preview_laps_sweep_admin(
    branch_id: Optional[str] = Query(None),
    threshold_days: int = Query(90, ge=1),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    target_b = None if (not branch_id or branch_id == "ALL") else branch_id
    items = SavingsService.preview_automatic_laps_sweep(uow=uow, branch_id=target_b, threshold_days=threshold_days)
    return {"items": items, "count": len(items)}


@ext_router.post("/technical/batch/sweep-laps")
def execute_laps_sweep_admin(
    branch_id: Optional[str] = Query(None),
    threshold_days: int = Query(90, ge=1),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    target_b = None if (not branch_id or branch_id == "ALL") else branch_id
    return SavingsService.process_automatic_laps_sweep(uow=uow, branch_id=target_b, threshold_days=threshold_days)


@ext_router.post("/technical/batch/evaluate-defaulters")
def evaluate_defaulters_admin(
    branch_id: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    target_b = None if (not branch_id or branch_id == "ALL") else branch_id
    return ScheduleService.evaluate_branch_defaults(uow=uow, branch_id=target_b, actor_id=current_user.id or current_user.username)


@ext_router.post("/technical/batch/overdue-sweep")
def run_overdue_sweep_admin(
    branch_id: Optional[str] = Query(None),
    dry_run: bool = Query(False),
    include_gl_reclassification: bool = Query(True),
    evaluation_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    target_b = None if (not branch_id or branch_id == "ALL") else branch_id
    try:
        return OverdueAutomationService.run_daily_overdue_sweep(
            uow=uow,
            branch_id=target_b,
            evaluation_date=evaluation_date,
            actor_id=current_user.id or current_user.username,
            trigger_source="SUPER_ADMIN_MANUAL",
            dry_run=dry_run,
            include_gl_reclassification=include_gl_reclassification,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/batch/overdue-sweep/history")
def get_overdue_sweep_history_admin(
    limit: int = Query(10, ge=1, le=50),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": OverdueAutomationService.get_recent_sweep_runs(uow, limit=limit)}


@ext_router.delete("/technical/storage/object")
def delete_kyc_storage_object(
    bucket: str = Query(..., min_length=1),
    path: str = Query(..., min_length=1),
    reason: str = Query(..., min_length=5),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.delete_storage_object(uow, current_user, bucket, path, reason)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/idempotency-keys")
def list_technical_idempotency_keys(
    status_filter: Optional[str] = Query(None, alias="status"),
    branch_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_idempotency_keys(uow, status_filter=status_filter, branch_id=branch_id, search=search)}


@ext_router.post("/technical/idempotency-keys/release")
def release_idempotency_lock(
    payload: IdempotencyReleaseInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.release_stale_idempotency_key(uow, current_user, payload.key, payload.reason)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/technical/maintenance/prune-security-tokens")
def prune_security_tokens(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.prune_security_tokens(uow, current_user)


@ext_router.get("/technical/records/{entity}/export-csv")
def export_inspector_csv(
    entity: str,
    branch_id: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Response:
    try:
        filename, csv_text = ops.export_records_csv(uow, entity=entity, branch_id=branch_id, search=search)
        return Response(
            content=csv_text,
            media_type="text/csv; charset=utf-8",
            headers={"Content-Disposition": f'attachment; filename="{filename}"'},
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/accounting-rules")
def get_accounting_rules(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return ops.list_accounting_rules(uow)


@ext_router.patch("/technical/posting-rules/{rule_id}/toggle")
def toggle_accounting_posting_rule(
    rule_id: str,
    payload: PostingRuleToggleInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return ops.toggle_posting_rule(uow, current_user, rule_id, payload.enabled, payload.reason)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.post("/technical/posting-rules")
def create_accounting_posting_rule(
    payload: PostingRuleCreateInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.create_posting_rule_version(
            uow,
            current_user,
            payload.event_type,
            payload.debit_account,
            payload.credit_account,
            payload.reason,
            effective_from=payload.effective_from,
        )
        return {"success": True, "item": item, "message": f"Created posting rule '{item['event_type']}' v{item['version']}."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/client-statuses")
def list_client_statuses_technical(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_client_statuses_detail(uow)}


@ext_router.patch("/technical/client-statuses/{status_id}")
def update_client_status_technical(
    status_id: str,
    payload: ClientStatusMetaUpdateInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.update_client_status_metadata(uow, current_user, status_id, payload.model_dump(exclude_unset=True))
        return {"success": True, "item": item, "message": f"Updated lifecycle status metadata for '{item.get('name')}'."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@ext_router.get("/technical/notifications")
def list_notifications_technical(
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    return {"items": ops.list_notifications_admin(uow)}


@ext_router.post("/technical/notifications")
def create_notification_technical(
    payload: NotificationCreateInput,
    current_user: CurrentUser = Depends(require_super_admin()),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        item = ops.create_notification_admin(uow, current_user, payload.type, payload.recipient, payload.title, payload.message)
        return {"success": True, "item": item, "message": "System notification created."}
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
