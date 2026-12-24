"""
api/routes/finance.py
Dedicated Finance Manager (Account Manager / unit HO-FIN) Dashboard & Workspace API.
Read-only institutional treasury liquidity, inter-entity flows, exclusive disbursement
bonus qualification, and monthly close statutory sign-off tracker.
"""
from typing import Any, Dict, Optional
from fastapi import APIRouter, Depends, Query

from api.dependencies import get_uow, require_role
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.finance_dashboard_service import FinanceDashboardService


router = APIRouter(prefix="/api/v1/finance", tags=["Finance Manager Workspace"])


@router.get("/dashboard")
def get_finance_dashboard(
    period: str = Query("today", pattern="^(today|month|ytd)$", description="Reporting window: today, month, or ytd"),
    year: Optional[int] = Query(None, description="Target year for month or ytd view"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Target month (1-12) for month view"),
    business_date: Optional[str] = Query(None, description="ISO format reference date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(
        require_role(["Account Manager", "Finance Manager", "Accountant", "Admin", "Super Admin"])
    ),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Returns the complete Finance Manager workspace payload:
    - Liquidity & 3-Way Bank Position (ledger source of truth + cashbook/statement variances)
    - Head Office & Inter-Entity Treasury Flows (net of reversals)
    - Salary-Linked Disbursement Bonus Qualification (exclusive to Finance Manager & Admin)
    - Monthly Financial Close & Statutory Sign-Off Tracker + unclosed prior EOD dates
    """
    return FinanceDashboardService.build_finance_dashboard(
        uow,
        period=period,
        year=year,
        month=month,
        business_date=business_date,
    )
