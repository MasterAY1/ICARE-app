"""
Branch-Level Groups & Members Directory Router (BIA-BM-GROUPS-001 Rev 2).
Accessible strictly to Branch Manager (locked to own branch), Admin/Super Admin
(operational branch selector, write-enabled), and Auditor (read-only oversight + export).
"""
import io
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import StreamingResponse

from api.dependencies import get_uow, require_role
from api.schemas.groups_directory import (
    CreateGroupRequest,
    GroupDirectoryListResponse,
    GroupMembersDetailResponse,
    MemberDirectoryListResponse,
    MoveMemberGroupRequest,
    PortfolioTransferExecuteRequest,
    PortfolioTransferExecuteResponse,
    PortfolioTransferPreviewRequest,
    PortfolioTransferPreviewResponse,
    ReassignGroupOfficerRequest,
    UpdateGroupRequest,
)
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.group_directory_service import GroupDirectoryService

router = APIRouter(prefix="/api/v1/bm/directory", tags=["Groups & Members Directory"])

_READ_ROLES = ["BM", "Branch Manager", "AM", "Area Manager", "AREA_MANAGER", "Admin", "Super Admin", "Auditor", "Internal Auditor"]
_WRITE_ROLES = ["BM", "Branch Manager", "AM", "Area Manager", "AREA_MANAGER", "Admin", "Super Admin"]


def _handle_service_error(exc: Exception) -> HTTPException:
    if isinstance(exc, PermissionError):
        return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    if isinstance(exc, LookupError):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    if isinstance(exc, ValueError):
        return HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
    if isinstance(exc, RuntimeError):
        return HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
    return HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))


@router.get("/groups", response_model=GroupDirectoryListResponse)
def list_directory_groups(
    branch_id: Optional[str] = Query(None, description="Operational branch ID (Admin/Auditor selector)"),
    officer_id: Optional[str] = Query(None, description="Credit Officer ID filter"),
    meeting_day: Optional[str] = Query(None, description="Meeting day filter"),
    status_filter: Optional[str] = Query(None, alias="status", description="Group status or EMPTY filter"),
    search: Optional[str] = Query(None, description="Search by group name, number, leader, location, or officer"),
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return GroupDirectoryService.list_groups(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            officer_id=officer_id,
            meeting_day=meeting_day,
            status=status_filter,
            search=search,
            limit=limit,
            offset=offset,
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.post("/groups")
def create_directory_group(
    payload: CreateGroupRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        created = GroupDirectoryService.create_group(uow, current_user, payload.model_dump())
        return {"success": True, "group": created, "message": f"Group '{created.get('name')}' created successfully."}
    except Exception as exc:
        raise _handle_service_error(exc)


@router.patch("/groups/{group_id}")
def update_directory_group(
    group_id: str,
    payload: UpdateGroupRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        updated = GroupDirectoryService.update_group(
            uow, current_user, group_id, payload.model_dump(exclude_unset=True)
        )
        return {"success": True, "group": updated, "message": f"Group '{updated.get('name')}' updated successfully."}
    except Exception as exc:
        raise _handle_service_error(exc)


@router.post("/groups/{group_id}/reassign-officer")
def reassign_directory_group_officer(
    group_id: str,
    payload: ReassignGroupOfficerRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return GroupDirectoryService.reassign_group_officer(
            uow=uow,
            actor=current_user,
            group_id=group_id,
            to_officer_id=payload.to_officer_id,
            reason=payload.reason,
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.get("/groups/{group_id}/members", response_model=GroupMembersDetailResponse)
def get_directory_group_members(
    group_id: str,
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return GroupDirectoryService.get_group_members(uow, current_user, group_id)
    except Exception as exc:
        raise _handle_service_error(exc)


@router.get("/members", response_model=MemberDirectoryListResponse)
def list_directory_members(
    branch_id: Optional[str] = Query(None, description="Operational branch ID"),
    group_id: Optional[str] = Query(None, description="Group ID filter (or INDIVIDUAL for ungrouped members)"),
    officer_id: Optional[str] = Query(None, description="Credit Officer ID filter"),
    meeting_day: Optional[str] = Query(None, description="Meeting day filter"),
    status_filter: Optional[str] = Query(None, alias="status", description="Visual lifecycle status filter"),
    overdue_only: bool = Query(False, description="Show only members with overdue installments or Defaulter flag"),
    search: Optional[str] = Query(None, description="Search by member name, client code, phone, or group"),
    limit: int = Query(50, ge=1, le=200),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return GroupDirectoryService.list_members(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            group_id=group_id,
            officer_id=officer_id,
            meeting_day=meeting_day,
            status=status_filter,
            overdue_only=overdue_only,
            search=search,
            limit=limit,
            offset=offset,
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.post("/members/{client_id}/move-group")
def move_directory_member_group(
    client_id: str,
    payload: MoveMemberGroupRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return GroupDirectoryService.move_member_group(
            uow=uow,
            actor=current_user,
            client_id=client_id,
            target_group_id=payload.target_group_id,
            reason=payload.reason,
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.get("/export")
def export_directory_data(
    dataset: str = Query("groups", description="Dataset: groups or members"),
    fmt: str = Query("csv", description="Export format: csv or xlsx"),
    branch_id: Optional[str] = Query(None),
    group_id: Optional[str] = Query(None),
    officer_id: Optional[str] = Query(None),
    meeting_day: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    overdue_only: bool = Query(False),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        content, filename, media_type = GroupDirectoryService.export_directory(
            uow=uow,
            current_user=current_user,
            dataset=dataset,
            fmt=fmt,
            branch_id=branch_id,
            group_id=group_id,
            officer_id=officer_id,
            meeting_day=meeting_day,
            status=status_filter,
            overdue_only=overdue_only,
            search=search,
        )
        return StreamingResponse(
            io.BytesIO(content),
            media_type=media_type,
            headers={"Content-Disposition": f'attachment; filename="{filename}"'},
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.post("/portfolio/preview", response_model=PortfolioTransferPreviewResponse)
def preview_officer_portfolio_transfer(
    payload: PortfolioTransferPreviewRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Dry-run impact count for transferring or swapping portfolios between two branch Credit Officers."""
    try:
        return GroupDirectoryService.preview_portfolio_transfer(
            uow=uow,
            actor=current_user,
            mode=payload.mode,
            branch_id=payload.branch_id,
            from_officer_id=payload.from_officer_id,
            to_officer_id=payload.to_officer_id,
            include_ungrouped=payload.include_ungrouped,
        )
    except Exception as exc:
        raise _handle_service_error(exc)


@router.post("/portfolio/execute", response_model=PortfolioTransferExecuteResponse)
def execute_officer_portfolio_transfer(
    payload: PortfolioTransferExecuteRequest,
    current_user: CurrentUser = Depends(require_role(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Atomically transfers (CO1 -> CO2) or swaps (CO1 <-> CO2) active groups, clients, and open loans."""
    try:
        return GroupDirectoryService.execute_portfolio_transfer(
            uow=uow,
            actor=current_user,
            mode=payload.mode,
            branch_id=payload.branch_id,
            from_officer_id=payload.from_officer_id,
            to_officer_id=payload.to_officer_id,
            include_ungrouped=payload.include_ungrouped,
            reason=payload.reason,
        )
    except Exception as exc:
        raise _handle_service_error(exc)
