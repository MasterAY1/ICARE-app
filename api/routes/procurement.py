"""
Asset & Procurement Hub API Routes (BIA-ASSET-PROC-001).

Provides institution-wide stock visibility, multi-branch transfers,
supplier stock receipt (GRN), write-offs, cost/selling pricing management,
and asset program Profit & Loss analytics.
"""
from __future__ import annotations

import uuid
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from pydantic import BaseModel, Field

from api.dependencies import get_uow, require_role, require_role_with_super_admin
from api.schemas.branch_stock import (
    CreateHoDispatchRequest,
    RequestInterBranchTransferRequest,
    ReviewAdjustmentRequest,
    ReviewMonthlyStockReportRequest,
    ReviewRequisitionRequest,
    ReviewTransferRequest,
    UpdateHoReorderLevelRequest,
)
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.asset_inventory_service import AssetInventoryService
from services.branch_stock_service import BranchStockService

router = APIRouter(prefix="/api/v1/procurement", tags=["Asset & Procurement"])

_READ_ROLES = [
    "Procurement Officer",
    "Asset Manager",
    "Admin",
    "Super Admin",
    "Director",
    "Auditor",
]
_WRITE_ROLES = [
    "Procurement Officer",
    "Asset Manager",
]


class ReceiveStockLineInput(BaseModel):
    item_id: str = Field(..., min_length=1)
    quantity_received: int = Field(..., gt=0)
    unit_cost_price: Optional[float] = Field(None, ge=0)
    new_cash_price: Optional[float] = Field(None, ge=0)


class ReceiveStockBatchInput(BaseModel):
    branch_id: Optional[str] = None
    destination_type: Optional[str] = None
    reference_code: Optional[str] = ""
    supplier_name: Optional[str] = ""
    remarks: Optional[str] = ""
    items: List[ReceiveStockLineInput] = Field(..., min_length=1)


class TransferStockInput(BaseModel):
    from_branch_id: str = Field(..., min_length=1)
    to_branch_id: str = Field(..., min_length=1)
    item_id: str = Field(..., min_length=1)
    quantity: int = Field(..., gt=0)
    reference_code: Optional[str] = ""
    remarks: Optional[str] = ""


class WriteOffStockInput(BaseModel):
    branch_id: str = Field(..., min_length=1)
    item_id: str = Field(..., min_length=1)
    quantity: int = Field(..., gt=0)
    reason: str = Field(..., min_length=2)
    reference_code: Optional[str] = ""


class UpsertCatalogItemInput(BaseModel):
    item_id: Optional[str] = None
    sku_code: Optional[str] = None
    category: str = Field(..., min_length=1)
    item_name: str = Field(..., min_length=1)
    cash_and_carry_price: float = Field(..., ge=0)
    unit_cost_price: float = Field(0.0, ge=0)
    easy_buy_60d_price: Optional[float] = Field(None, ge=0)
    easy_buy_120d_price: Optional[float] = Field(None, ge=0)
    supplier_name: Optional[str] = None
    initial_branch_id: Optional[str] = None
    initial_quantity: int = Field(0, ge=0)


class BulkPriceUpdateItemInput(BaseModel):
    item_id: Optional[str] = None
    sku_code: Optional[str] = None
    unit_cost_price: Optional[float] = Field(None, ge=0)
    cash_and_carry_price: Optional[float] = Field(None, ge=0)
    easy_buy_60d_price: Optional[float] = Field(None, ge=0)
    easy_buy_120d_price: Optional[float] = Field(None, ge=0)
    supplier_name: Optional[str] = None


class BulkPriceUpdateInput(BaseModel):
    updates: List[BulkPriceUpdateItemInput] = Field(..., min_length=1)


def _record_audit(
    uow: SupabaseUnitOfWork,
    user: CurrentUser,
    action: str,
    description: str,
    table_name: str,
    record_id: str,
) -> None:
    try:
        uow.client.table("audit_logs").insert(
            {
                "id": str(uuid.uuid4()),
                "user_id": user.id,
                "action": action,
                "description": description,
                "table_name": table_name,
                "record_id": record_id,
            }
        ).execute()
    except Exception:
        pass


@router.get("/overview")
def get_procurement_overview(
    branch_id: Optional[str] = Query(None, description="Optional branch filter or ALL"),
    period: str = Query("all", pattern="^(all|today|month|ytd)$", description="Sales/P&L window: all, today, month, or ytd"),
    year: Optional[int] = Query(None, description="Target year for month or ytd window"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Target month (1-12) for month window"),
    business_date: Optional[str] = Query(None, description="Reference date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Returns live inventory valuation, cost readiness, period-synced asset P&L, and action queues."""
    return AssetInventoryService.get_procurement_overview(
        uow=uow,
        branch_id=branch_id,
        period=period,
        year=year,
        month=month,
        business_date=business_date,
    )


@router.get("/stock-matrix")
def get_multi_branch_stock_matrix(
    category: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    in_stock_only: bool = Query(False),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Returns SKU-level physical stock across all branches side-by-side."""
    return AssetInventoryService.get_multi_branch_stock_matrix(
        uow=uow,
        category=category,
        search=search,
        in_stock_only=in_stock_only,
    )


@router.post("/receive-stock")
def receive_stock_batch(
    payload: ReceiveStockBatchInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Records supplier GRN stock receipts strictly into Head Office Central Warehouse and updates Weighted Average Cost."""
    dest_raw = str(payload.destination_type or "").strip().upper()
    branch_raw = str(payload.branch_id or "").strip()
    if dest_raw == "BRANCH" or (branch_raw and branch_raw.upper() != "HO_WAREHOUSE"):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Supplier GRN receipts must enter Head Office Central Warehouse first; dispatch to branches via approved HO waybills.",
        )
    try:
        res = AssetInventoryService.receive_stock_batch(
            uow=uow,
            branch_id=None,
            items=[ln.model_dump() for ln in payload.items],
            reference_code=payload.reference_code or "",
            supplier_name=payload.supplier_name or "",
            remarks=payload.remarks or "",
            performed_by=current_user.username,
            destination_type="HO_WAREHOUSE",
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except RuntimeError as re_err:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(re_err))

    _record_audit(
        uow,
        current_user,
        "PROCUREMENT_RECEIVE_STOCK",
        (
            f"Received {res.get('total_units_received', 0)} unit(s) across "
            f"{res.get('total_lines') or res.get('items_count') or 1} SKU(s) at "
            f"{res.get('branch_name') or res.get('location_name') or 'Head Office Central Warehouse'} "
            f"(Ref: {res.get('reference_code') or 'N/A'})"
        ),
        "ho_warehouse_inventory",
        str(res.get("branch_id") or "HO_WAREHOUSE"),
    )
    return res


@router.post("/transfer-stock")
def transfer_stock_between_branches(
    payload: TransferStockInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Dispatches available physical stock from one branch to another via an auditable IN_TRANSIT waybill."""
    try:
        note_text = str(payload.remarks or "").strip() or "HO inter-branch stock transfer dispatch"
        if len(note_text) < 3:
            note_text = f"Inter-branch dispatch: {note_text}"
        dispatch_res = BranchStockService.request_inter_branch_transfer(
            uow=uow,
            current_user=current_user,
            payload={
                "source_branch_id": payload.from_branch_id,
                "destination_branch_id": payload.to_branch_id,
                "waybill_code": (payload.reference_code or "").strip() or None,
                "notes": note_text,
                "auto_dispatch": True,
                "items": [{"item_id": payload.item_id, "quantity": payload.quantity}],
            },
        )
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except RuntimeError as re_err:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(re_err))

    lines = dispatch_res.get("lines") or []
    first_line = lines[0] if lines else {}
    res = {
        **dispatch_res,
        "item_id": str(first_line.get("item_id") or payload.item_id),
        "sku_code": str(first_line.get("sku_code") or ""),
        "item_name": str(first_line.get("item_name") or ""),
        "quantity": int(first_line.get("quantity") or payload.quantity),
        "from_branch_name": str(dispatch_res.get("source_branch_name") or ""),
        "to_branch_name": str(dispatch_res.get("destination_branch_name") or ""),
        "reference_code": str(dispatch_res.get("waybill_code") or payload.reference_code or ""),
    }

    _record_audit(
        uow,
        current_user,
        "PROCUREMENT_TRANSFER_STOCK",
        f"Dispatched {res['quantity']}x {res['item_name']} ({res['sku_code']}) from {res['from_branch_name']} to {res['to_branch_name']} (Waybill: {res['reference_code']}, status IN_TRANSIT)",
        "stock_dispatches",
        str(dispatch_res.get("dispatch_id") or res["item_id"]),
    )
    return res


@router.post("/write-off")
def record_stock_write_off(
    payload: WriteOffStockInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Records damaged or lost physical stock write-offs for P&L loss tracking and audit logging."""
    try:
        res = AssetInventoryService.record_stock_write_off(
            uow=uow,
            branch_id=payload.branch_id,
            item_id=payload.item_id,
            quantity=payload.quantity,
            reason=payload.reason,
            reference_code=payload.reference_code or "",
            performed_by=current_user.username,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except RuntimeError as re_err:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(re_err))

    try:
        import uuid as _uuid
        from datetime import datetime, timezone

        qty = int(res.get("quantity_written_off") or payload.quantity or 0)
        new_oh = int(res.get("new_on_hand") or 0)
        sys_qty = new_oh + qty
        now_iso = datetime.now(timezone.utc).isoformat()
        uow.client.table("stock_adjustment_requests").insert(
            {
                "request_id": str(_uuid.uuid4()),
                "request_code": str(res.get("reference_code") or f"WO-{_uuid.uuid4().hex[:6].upper()}"),
                "branch_id": str(res.get("branch_id") or payload.branch_id),
                "item_id": str(res.get("item_id") or payload.item_id),
                "request_type": "DAMAGE_WRITE_OFF",
                "system_quantity": sys_qty,
                "counted_quantity": new_oh,
                "quantity_delta": -qty,
                "reason": str(payload.reason or "").strip(),
                "evidence_note": f"Posted directly by {current_user.username}",
                "status": "APPROVED",
                "requested_by_name": getattr(current_user, "full_name", None) or current_user.username,
                "reviewed_by_name": getattr(current_user, "full_name", None) or current_user.username,
                "reviewed_at": now_iso,
                "created_at": now_iso,
                "updated_at": now_iso,
            }
        ).execute()
    except Exception:
        pass

    _record_audit(
        uow,
        current_user,
        "PROCUREMENT_WRITE_OFF",
        f"Wrote off {res['quantity_written_off']}x {res['item_name']} ({res['sku_code']}) at {res['branch_name']} (Ref: {res['reference_code']})",
        "asset_stock_movements",
        res["item_id"],
    )
    return res


@router.post("/catalog-item")
def upsert_catalog_item(
    payload: UpsertCatalogItemInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Creates a new asset SKU or updates master cost/selling prices for an existing SKU."""
    try:
        res = AssetInventoryService.upsert_catalog_item(
            uow=uow,
            item_id=payload.item_id,
            sku_code=payload.sku_code,
            category=payload.category,
            item_name=payload.item_name,
            cash_and_carry_price=payload.cash_and_carry_price,
            unit_cost_price=payload.unit_cost_price,
            easy_buy_60d_price=payload.easy_buy_60d_price,
            easy_buy_120d_price=payload.easy_buy_120d_price,
            supplier_name=payload.supplier_name,
            initial_branch_id=payload.initial_branch_id,
            initial_quantity=payload.initial_quantity,
            performed_by=current_user.username,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except RuntimeError as re_err:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(re_err))

    it = res["item"]
    _record_audit(
        uow,
        current_user,
        "PROCUREMENT_CATALOG_CREATE" if res["created"] else "PROCUREMENT_CATALOG_UPDATE",
        f"{'Created' if res['created'] else 'Updated'} {it['item_name']} ({it['sku_code']}): Cost=₦{it['unit_cost_price']:,.2f}, Cash=₦{it['cash_and_carry_price']:,.2f}",
        "asset_catalog_items",
        it["item_id"],
    )
    return res


@router.post("/catalog-prices/bulk")
def bulk_update_catalog_prices(
    payload: BulkPriceUpdateInput,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Batch-updates supplier cost prices and/or retail selling prices across catalog SKUs."""
    try:
        res = AssetInventoryService.bulk_update_catalog_prices(
            uow=uow,
            updates=[u.model_dump() for u in payload.updates],
            performed_by=current_user.username,
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except RuntimeError as re_err:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(re_err))

    _record_audit(
        uow,
        current_user,
        "PROCUREMENT_BULK_PRICE_UPDATE",
        f"Bulk updated pricing/cost metadata for {res['updated_count']} catalog SKU(s)",
        "asset_catalog_items",
        "BULK",
    )
    return res


def _handle_proc_stock_err(exc: Exception) -> HTTPException:
    if isinstance(exc, PermissionError):
        return HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(exc))
    if isinstance(exc, LookupError) and not isinstance(exc, (KeyError, IndexError)):
        return HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
    if isinstance(exc, ValueError):
        return HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
    return HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))


@router.get("/ho-warehouse")
def get_ho_warehouse_stock(
    category: Optional[str] = Query(None),
    search: Optional[str] = Query(None),
    in_stock_only: bool = Query(False),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.get_ho_warehouse_stock(
            uow=uow,
            current_user=current_user,
            category=category,
            search=search,
            in_stock_only=in_stock_only,
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.patch("/ho-warehouse/reorder-level")
def update_ho_warehouse_reorder_level(
    payload: UpdateHoReorderLevelRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.update_ho_reorder_level(
            uow=uow,
            current_user=current_user,
            item_id=payload.item_id,
            reorder_level=payload.reorder_level,
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.get("/dispatches")
def list_institution_dispatches(
    branch_id: Optional[str] = Query(None),
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_dispatches(
            uow=uow,
            current_user=current_user,
            branch_id=branch_id,
            status_filter=status_filter,
            all_branches=(branch_id is None),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/dispatches/ho-send")
def dispatch_from_ho_warehouse(
    payload: CreateHoDispatchRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.create_ho_dispatch(
            uow=uow,
            current_user=current_user,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/transfers/ho-send")
def dispatch_inter_branch_by_ho(
    payload: RequestInterBranchTransferRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    data = payload.model_dump()
    data["auto_dispatch"] = True
    try:
        return BranchStockService.request_inter_branch_transfer(
            uow=uow,
            current_user=current_user,
            payload=data,
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/transfers/{dispatch_id}/review")
def review_inter_branch_transfer(
    dispatch_id: str,
    payload: ReviewTransferRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.review_inter_branch_transfer(
            uow=uow,
            current_user=current_user,
            dispatch_id=dispatch_id,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.get("/requisitions")
def list_institution_requisitions(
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
            all_branches=(branch_id is None),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/requisitions/{requisition_id}/review")
def review_branch_requisition(
    requisition_id: str,
    payload: ReviewRequisitionRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.review_requisition(
            uow=uow,
            current_user=current_user,
            requisition_id=requisition_id,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.get("/adjustments")
def list_institution_adjustments(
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
            all_branches=(branch_id is None),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/adjustments/{request_id}/review")
def review_branch_adjustment(
    request_id: str,
    payload: ReviewAdjustmentRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.review_adjustment_request(
            uow=uow,
            current_user=current_user,
            request_id=request_id,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.get("/monthly-reports")
def list_institution_monthly_stock_reports(
    status_filter: Optional[str] = Query(None, alias="status"),
    current_user: CurrentUser = Depends(require_role(_READ_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.list_institution_monthly_reports(
            uow=uow,
            current_user=current_user,
            status_filter=status_filter,
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)


@router.post("/monthly-reports/{report_id}/review")
def review_institution_monthly_stock_report(
    report_id: str,
    payload: ReviewMonthlyStockReportRequest,
    current_user: CurrentUser = Depends(require_role_with_super_admin(_WRITE_ROLES)),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    try:
        return BranchStockService.review_monthly_stock_report(
            uow=uow,
            current_user=current_user,
            report_id=report_id,
            payload=payload.model_dump(),
        )
    except Exception as exc:
        raise _handle_proc_stock_err(exc)
