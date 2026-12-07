"""
api/routes/hr.py
Human Resources Governance Endpoints:
- GET /api/v1/hr/dashboard
- GET /api/v1/hr/staff/{user_id}/dossier
- PUT /api/v1/hr/staff/{user_id}/dossier
- GET /api/v1/hr/transfers
"""
from __future__ import annotations

from typing import Optional
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field

from api.dependencies import get_current_user, get_uow
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.hr_service import HrService

router = APIRouter(prefix="/api/v1/hr", tags=["Human Resources"])


class StaffDossierUpsertRequest(BaseModel):
    employee_code: Optional[str] = Field(None, max_length=60)
    job_title: Optional[str] = Field(None, max_length=120)
    grade_level: Optional[str] = Field(None, max_length=60)
    employment_type: Optional[str] = Field("Full-Time", max_length=60)
    employment_status: Optional[str] = Field("Active", max_length=60)
    hire_date: Optional[str] = None
    confirmation_date: Optional[str] = None
    exit_date: Optional[str] = None
    residential_address: Optional[str] = Field(None, max_length=300)
    guarantor_name: Optional[str] = Field(None, max_length=120)
    guarantor_phone: Optional[str] = Field(None, max_length=30)
    guarantor_relationship: Optional[str] = Field(None, max_length=80)
    next_of_kin_name: Optional[str] = Field(None, max_length=120)
    next_of_kin_phone: Optional[str] = Field(None, max_length=30)
    notes: Optional[str] = Field(None, max_length=1000)


def _handle_hr_error(exc: Exception) -> HTTPException:
    if isinstance(exc, PermissionError):
        return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    if isinstance(exc, LookupError):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    if isinstance(exc, ValueError):
        return HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
    if isinstance(exc, RuntimeError):
        return HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
    return HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))


@router.get("/dashboard")
def get_hr_dashboard(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Returns live workforce headcount, verified email / 2FA coverage, and recent transfer & login activity."""
    try:
        return HrService.get_dashboard(uow, current_user)
    except Exception as exc:
        raise _handle_hr_error(exc)


@router.get("/staff/{user_id}/dossier")
def get_staff_dossier(
    user_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Returns Core HR Dossier for a staff member (scoped read-only for AM/BM; full for HR/Admin)."""
    try:
        return HrService.get_staff_dossier(uow, current_user, user_id)
    except Exception as exc:
        raise _handle_hr_error(exc)


@router.put("/staff/{user_id}/dossier")
def upsert_staff_dossier(
    user_id: str,
    payload: StaffDossierUpsertRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Creates or updates a Core HR Dossier for a staff member (HR non-protected + Admin + Super Admin)."""
    try:
        return HrService.upsert_staff_dossier(uow, current_user, user_id, payload.model_dump())
    except Exception as exc:
        raise _handle_hr_error(exc)


@router.get("/transfers")
def list_branch_transfers(
    user_id: Optional[str] = Query(None),
    branch_id: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=300),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Lists staff branch postings and role transfer logs (HR and Admin)."""
    try:
        items = HrService.list_transfers(
            uow, current_user, user_id=user_id, branch_id=branch_id, limit=limit
        )
        return {"items": items, "total_count": len(items)}
    except Exception as exc:
        raise _handle_hr_error(exc)
