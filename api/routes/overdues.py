"""
api/routes/overdues.py
4-Tier Role-Granular Overdue & Recovery Monitor Endpoint.
- CO: Client & loan-level arrears, default history, and recovery triggers.
- Branch Manager: Branch -> Officer -> Client breakdown.
- Area Manager: Assigned Branches -> Officers ONLY (no client PII).
- Admin / Director / Auditor / Account Manager: Institution Branches -> Officers ONLY (no client PII).
"""
import hmac
import os
from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, Header, HTTPException, Query, status

from api.dependencies import get_uow, require_role
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.overdue_automation_service import OverdueAutomationService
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


@router.post("/cron/daily-sweep")
def trigger_daily_overdue_cron_sweep(
    branch_id: Optional[str] = Query(None, description="Optional operational branch UUID"),
    dry_run: bool = Query(False, description="Preview only without writing changes"),
    evaluation_date: Optional[str] = Query(None, description="Optional YYYY-MM-DD override"),
    x_icare_cron_secret: Optional[str] = Header(None, alias="X-ICARE-Cron-Secret"),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Secret-protected nightly failsafe endpoint invoked after midnight WAT.
    Fails closed when ICARE_CRON_SECRET is missing or shorter than 16 characters.
    """
    expected_secret = os.getenv("ICARE_CRON_SECRET", "").strip()
    if len(expected_secret) < 16:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Scheduled overdue sweep secret is not configured.",
        )
    if not x_icare_cron_secret or not hmac.compare_digest(x_icare_cron_secret.strip(), expected_secret):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing cron authorization secret.",
        )

    target_b = None if (not branch_id or branch_id.strip().upper() == "ALL") else branch_id.strip()
    try:
        return OverdueAutomationService.run_daily_overdue_sweep(
            uow=uow,
            branch_id=target_b,
            evaluation_date=evaluation_date,
            actor_id=None,
            trigger_source="NIGHTLY_CRON_FAILSAFE",
            dry_run=dry_run,
            include_gl_reclassification=True,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))

