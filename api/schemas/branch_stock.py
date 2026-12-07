"""
Pydantic V2 Schemas for Branch-Level Stock Inventory & HO Dispatch Operations
(BIA-BM-STOCK-001 Rev 3).
"""
from __future__ import annotations

from typing import List, Literal, Optional
from pydantic import BaseModel, Field


class UpdateReorderLevelRequest(BaseModel):
    branch_id: Optional[str] = None
    item_id: str = Field(..., min_length=1)
    reorder_level: int = Field(..., ge=0, le=100000)


class UpdateHoReorderLevelRequest(BaseModel):
    item_id: str = Field(..., min_length=1)
    reorder_level: int = Field(..., ge=0, le=100000)


class RequisitionLineInput(BaseModel):
    item_id: str = Field(..., min_length=1)
    quantity_requested: int = Field(..., gt=0, le=100000)
    notes: Optional[str] = None


class CreateRequisitionRequest(BaseModel):
    branch_id: Optional[str] = None
    priority: Literal["LOW", "NORMAL", "URGENT"] = "NORMAL"
    reason: str = Field(..., min_length=3, max_length=500)
    items: List[RequisitionLineInput] = Field(..., min_length=1)


class ReviewRequisitionLineInput(BaseModel):
    item_id: str = Field(..., min_length=1)
    quantity_approved: int = Field(..., ge=0, le=100000)


class ReviewRequisitionRequest(BaseModel):
    decision: Literal["APPROVE", "REJECT"]
    review_notes: Optional[str] = None
    approved_lines: Optional[List[ReviewRequisitionLineInput]] = None


class DispatchLineInput(BaseModel):
    item_id: str = Field(..., min_length=1)
    quantity: int = Field(..., gt=0, le=100000)
    serial_or_warranty_note: Optional[str] = Field(None, max_length=250)


class CreateHoDispatchRequest(BaseModel):
    destination_branch_id: str = Field(..., min_length=1)
    origin_requisition_id: Optional[str] = None
    waybill_code: Optional[str] = Field(None, max_length=60)
    courier_info: Optional[str] = Field(None, max_length=200)
    notes: Optional[str] = Field(None, max_length=500)
    items: List[DispatchLineInput] = Field(..., min_length=1)


class RequestInterBranchTransferRequest(BaseModel):
    source_branch_id: Optional[str] = None
    destination_branch_id: str = Field(..., min_length=1)
    waybill_code: Optional[str] = Field(None, max_length=60)
    courier_info: Optional[str] = Field(None, max_length=200)
    notes: str = Field(..., min_length=3, max_length=500)
    auto_dispatch: bool = False
    items: List[DispatchLineInput] = Field(..., min_length=1)


class ReviewTransferRequest(BaseModel):
    decision: Literal["APPROVE_AND_DISPATCH", "REJECT"]
    courier_info: Optional[str] = Field(None, max_length=200)
    approval_notes: Optional[str] = Field(None, max_length=500)


class ConfirmDispatchLineInput(BaseModel):
    item_id: str = Field(..., min_length=1)
    quantity_received: int = Field(..., ge=0, le=100000)
    quantity_shortage: int = Field(0, ge=0, le=100000)
    quantity_damaged: int = Field(0, ge=0, le=100000)
    variance_reason: Optional[str] = Field(None, max_length=300)


class ConfirmDispatchReceiptRequest(BaseModel):
    action: Literal["CONFIRM", "RETURN"] = "CONFIRM"
    receipt_notes: Optional[str] = Field(None, max_length=500)
    lines: Optional[List[ConfirmDispatchLineInput]] = None


class CreateAdjustmentRequest(BaseModel):
    branch_id: Optional[str] = None
    item_id: str = Field(..., min_length=1)
    request_type: Literal[
        "DAMAGE_WRITE_OFF",
        "LOSS_THEFT",
        "PHYSICAL_COUNT_SHORTAGE",
        "PHYSICAL_COUNT_SURPLUS",
    ]
    counted_quantity: int = Field(..., ge=0, le=100000)
    reason: str = Field(..., min_length=4, max_length=500)
    evidence_note: Optional[str] = Field(None, max_length=300)


class ReviewAdjustmentRequest(BaseModel):
    decision: Literal["APPROVE", "REJECT"]
    review_notes: Optional[str] = Field(None, max_length=500)


class SubmitMonthlyStockReportRequest(BaseModel):
    branch_id: Optional[str] = None
    year: int = Field(..., ge=2020, le=2100)
    month: int = Field(..., ge=1, le=12)
    bm_notes: Optional[str] = Field(None, max_length=500)


class ReviewMonthlyStockReportRequest(BaseModel):
    decision: Literal["VERIFY", "RETURN", "LOCK"]
    review_notes: Optional[str] = Field(None, max_length=500)
