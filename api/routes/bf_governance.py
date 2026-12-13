"""
api/routes/bf_governance.py
Tamper-Proof Brought Forward (B/F) & Cutover Balances Governance Router.
Strictly accessible ONLY to Area Managers (assigned branches) and Head Office Admin / Super Admin.
"""
from typing import Any, Dict, List, Optional
from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field

from api.dependencies import get_uow, require_role
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.bf_migration_service import BfMigrationService


router = APIRouter(prefix="/api/v1/bf-governance", tags=["B/F Governance & Cutover Workbench"])


class CoOpeningBalanceInput(BaseModel):
    officer_id: str
    officer_name: Optional[str] = None
    opening_balance: float = 0.0


class SealBfCutoverRequest(BaseModel):
    branch_id: str
    cutover_date: str = Field(..., min_length=10, description="YYYY-MM-DD")
    vault_cash_bf: float = 0.0
    bank_cash_bf: float = 0.0
    overdue_bf: float = 0.0
    co_opening_balances: List[CoOpeningBalanceInput] = Field(default_factory=list)
    banks: Optional[List[Dict[str, Any]]] = None
    retained_earnings: Optional[float] = None
    head_office_asset_allocation: Optional[float] = None
    lapse_deposit_reserve: Optional[float] = None
    tb_fund_internal: Optional[float] = None
    deposit_statement: Optional[Dict[str, Any]] = None
    credit_statement: Optional[Dict[str, Any]] = None
    lock_immediately: bool = False
    notes: Optional[str] = None


class ReverseBfCutoverRequest(BaseModel):
    reason: str = Field(..., min_length=5, description="Mandatory audit reason for reversal")


@router.get("/overview")
def get_bf_overview(
    current_user: CurrentUser = Depends(require_role(["Area Manager", "AM", "Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return BfMigrationService.get_overview(uow, current_user)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.get("/branch/{branch_id}")
def get_branch_bf_workspace(
    branch_id: str,
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None, ge=1, le=12),
    current_user: CurrentUser = Depends(require_role(["Area Manager", "AM", "Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return BfMigrationService.get_branch_bf_workspace(uow, current_user, branch_id, year=year, month=month)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except LookupError as le:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(le))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/seal")
def seal_bf_cutover(
    payload: SealBfCutoverRequest,
    current_user: CurrentUser = Depends(require_role(["Area Manager", "AM", "Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return BfMigrationService.seal_branch_bf_cutover(uow, current_user, payload.model_dump())
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except LookupError as le:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(le))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/{cutover_id}/lock")
def lock_bf_cutover(
    cutover_id: str,
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return BfMigrationService.lock_cutover(uow, current_user, cutover_id)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except LookupError as le:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(le))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))


@router.post("/{cutover_id}/reverse")
def reverse_bf_cutover(
    cutover_id: str,
    payload: ReverseBfCutoverRequest,
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    try:
        return BfMigrationService.reverse_cutover(uow, current_user, cutover_id, payload.reason)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except LookupError as le:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(le))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))
