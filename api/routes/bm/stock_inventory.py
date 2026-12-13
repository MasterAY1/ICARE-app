"""
Branch-Level Stock Inventory Router (BIA-BM-STOCK-001 Rev 3).
- Operational mutations: Branch Manager (own branch only), Admin / Super Admin.
- Read-only oversight + exports: Auditor, Area Manager (supervised branches only),
  Director, Account Manager, and Procurement Officer.
- Strictly hidden & blocked (403) for Credit Officer and HR.
- No direct local branch stock purchase endpoints exist by design.
"""
import io
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from fastapi.responses import StreamingResponse

from api.dependencies import get_uow, require_role
from api.schemas.branch_stock import (
    ConfirmDispatchReceiptRequest,
    CreateAdjustmentRequest,
    CreateRequisitionRequest,
    RequestInterBranchTransferRequest,
    SubmitMonthlyStockReportRequest,
    UpdateReorderLevelRequest,
)
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.branch_stock_service import BranchStockService

router = APIRouter(prefix="/api/v1/bm/stock", tags=["Branch Stock Inventory"])

_READ_ROLES = [
    "BM",
    "Branch Manager",
    "AM",
    "Area Manager",
    "Account Manager",
    "Accountant",
    "Procurement Officer",
    "Asset Manager",
    "Admin",
    "Super Admin",
    "Director",
    "Board Director",
    "Auditor",
    "Internal Auditor",
]

_BRANCH_WRITE_ROLES = [
    "BM",
    "Branch Manager",
    "Admin",
    "Super Admin",
]


def _handle_stock_error(exc: Exception) -> HTTPException:
    if isinstance(exc, PermissionError):
        return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    if isinstance(exc, LookupError) and not isinstance(exc, (KeyError, IndexError)):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    if isinstance(exc, ValueError):
        return HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
    return HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))


@router.get("/overview")
def get_branch_stock_overview(
    branch_id: Optional[str] = Query(None),
    category: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    stock_filter: Optional[str] = Query(None, description="ALL, IN_STOCK, LOW_STOCK, OUT_OF_STOCK, RESERVED"),
    in_stock_only: bool = Query(False),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.get_branch_stock(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            category=category,
            search=search,
            stock_filter=stock_filter,
            in_stock_only=in_stock_only,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/consolidated-overview")
def get_consolidated_stock_overview(
    category: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role([
        "Admin", "Super Admin", "Procurement Officer", "Asset Manager",
        "Director", "Board Director", "Auditor", "Internal Auditor",
        "Account Manager", "Accountant", "AM", "Area Manager",
    ])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Consolidated Head Office Central Warehouse + Multi-Branch Stock Inventory overview."""
    try:
        return BranchStockService.get_consolidated_overview(
            uow=uow,
            current_user=current_user,
            category=category,
            search=search,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.patch("/reorder-level")
def update_branch_reorder_level(
    payload: UpdateReorderLevelRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.update_branch_reorder_level(
            uow=uow,
            current_user=current_user,
            branch_id=payload.branch_id,
            item_id=payload.item_id,
            reorder_level=payload.reorder_level,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/dispatches")
def list_branch_dispatches(
    branch_id: Optional[str] = Query(None),
    direction: Optional[str] = Query(None, description="ALL, INCOMING, OUTGOING"),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_dispatches(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            direction=direction,
            status_filter=status_filter,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/transfers/request")
def request_inter_branch_transfer(
    payload: RequestInterBranchTransferRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.request_inter_branch_transfer(
            uow=uow,
            current_user=current_user,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/dispatches/{dispatch_id}/confirm")
def confirm_branch_dispatch_receipt(
    dispatch_id: str,
    payload: ConfirmDispatchReceiptRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.confirm_dispatch_receipt(
            uow=uow,
            current_user=current_user,
            dispatch_id=dispatch_id,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/dispatches/{dispatch_id}/cancel")
def cancel_branch_transfer_request(
    dispatch_id: str,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.cancel_dispatch(
            uow=uow,
            current_user=current_user,
            dispatch_id=dispatch_id,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/requisitions")
def list_branch_requisitions(
    branch_id: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_requisitions(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            status_filter=status_filter,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/requisitions")
def create_branch_requisition(
    payload: CreateRequisitionRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.create_requisition(
            uow=uow,
            current_user=current_user,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/requisitions/{requisition_id}/cancel")
def cancel_branch_requisition(
    requisition_id: str,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.cancel_requisition(
            uow=uow,
            current_user=current_user,
            requisition_id=requisition_id,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/adjustments")
def list_branch_adjustments(
    branch_id: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_adjustment_requests(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            status_filter=status_filter,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/adjustments")
def create_branch_adjustment_request(
    payload: CreateAdjustmentRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.create_adjustment_request(
            uow=uow,
            current_user=current_user,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/adjustments/{request_id}/cancel")
def cancel_branch_adjustment_request(
    request_id: str,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.cancel_adjustment_request(
            uow=uow,
            current_user=current_user,
            request_id=request_id,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/monthly-report/institution-summary")
def get_institution_monthly_stock_summary(
    year: int = Query(..., ge=2020, le=2100),
    month: int = Query(..., ge=1, le=12),
    current_user: CurrentUser = Depends(require_role([
        "Admin", "Super Admin", "Procurement Officer", "Asset Manager",
        "Director", "Board Director", "Auditor", "Internal Auditor",
        "Account Manager", "Accountant", "AM", "Area Manager",
    ])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Head Office consolidated monthly asset stock report across all operational branches & HO warehouse."""
    try:
        return BranchStockService.get_institution_monthly_stock_summary(
            uow=uow,
            current_user=current_user,
            year=year,
            month=month,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/monthly-report")
def get_branch_monthly_stock_report(
    year: int = Query(..., ge=2020, le=2100),
    month: int = Query(..., ge=1, le=12),
    branch_id: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.get_monthly_stock_report(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            year=year,
            month=month,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.post("/monthly-report/submit")
def submit_branch_monthly_stock_report(
    payload: SubmitMonthlyStockReportRequest,
    current_user: CurrentUser = Depends(require_role(_BRANCH_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.submit_monthly_stock_report(
            uow=uow,
            current_user=current_user,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/movements")
def list_branch_stock_movements(
    branch_id: Optional[str] = Query(None),
    movement_type: Optional[str] = Query(None),
    sale_type: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    date_from: Optional[str] = Query(None),
    date_to: Optional[str] = Query(None),
    limit: int = Query(100, ge=1, le=500),
    offset: int = Query(0, ge=0),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_movements(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            movement_type=movement_type,
            sale_type=sale_type,
            search=search,
            date_from=date_from,
            date_to=date_to,
            limit=limit,
            offset=offset,
        )
    except Exception as exc:
        raise _handle_stock_error(exc)


@router.get("/export")
def export_branch_stock(
    dataset: str = Query("stock", description="stock, monthly_report, movements, dispatches"),
    format: str = Query("csv", alias="format"),
    branch_id: Optional[str] = Query(None),
    year: Optional[int] = Query(None, ge=2020, le=2100),
    month: Optional[int] = Query(None, ge=1, le=12),
    category: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    fmt = str(format or "csv").strip().lower()
    try:
        if fmt == "pdf" or dataset.strip().lower() == "monthly_report_pdf":
            if year is None or month is None:
                raise ValueError("Year and month are required to export the monthly stock PDF.")
            content, filename = BranchStockService.export_monthly_report_pdf(
                uow=uow,
                current_user=current_user,
                branch_id=branch_id,
                year=year,
                month=month,
            )
            media = "application/pdf"
        else:
            content, filename = BranchStockService.export_csv(
                uow=uow,
                current_user=current_user,
                dataset=dataset,
                branch_id=branch_id,
                year=year,
                month=month,
                category=category,
                search=search,
            )
            media = "text/csv; charset=utf-8"
    except Exception as exc:
        raise _handle_stock_error(exc)

    return StreamingResponse(
        io.BytesIO(content),
        media_type=media,
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )
