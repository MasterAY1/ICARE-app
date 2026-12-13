"""
api/routes/overdues.py
4-Tier Role-Granular Overdue & Recovery Monitor Endpoint.
- CO: Client & loan-level arrears, default history, and recovery triggers.
- Branch Manager: Branch -> Officer -> Client breakdown.
- Area Manager: Assigned Branches -> Officers ONLY (no client PII).
- Admin / Director / Auditor / Account Manager: Institution Branches -> Officers ONLY (no client PII).
"""
from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, HTTPException, Query, status

from api.dependencies import get_uow, require_role
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.overdue_monitor_service import OverdueMonitorService


router = APIRouter(prefix="/api/v1/overdues", tags=["Overdue & Recovery Monitor"])


@router.get("/monitor")
def get_overdue_recovery_monitor(
    period: str = Query("month", pattern="^(today|month|ytd)$", description="Window: today, month, or ytd"),
    year: Optional[int] = Query(None, description="Evaluation year"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Evaluation month (1-12)"),
    business_date: Optional[str] = Query(None, description="Reference business date (YYYY-MM-DD)"),
    branch_id: Optional[str] = Query(None, description="Optional branch filter"),
    officer_id: Optional[str] = Query(None, description="Optional officer filter"),
    filter_status: str = Query(
        "all",
        pattern="^(all|overdue_only|recovered|defaulters)$",
        description="Filter scope items: all, overdue_only, recovered, or defaulters",
    ),
    current_user: CurrentUser = Depends(
        require_role([
            "CO",
            "Branch Manager",
            "BM",
            "Area Manager",
            "AM",
            "Admin",
            "Super Admin",
            "ADMIN",
            "Director",
            "Auditor",
            "Account Manager",
        ])
    ),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Returns strict RBAC-scoped overdue & recovery telemetry."""
    try:
        return OverdueMonitorService.get_monitor_overview(
            uow,
            current_user,
            period=period,
            year=year,
            month=month,
            business_date=business_date,
            branch_id=branch_id,
            officer_id=officer_id,
            filter_status=filter_status,
        )
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))
