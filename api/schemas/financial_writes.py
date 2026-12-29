"""
Schemas for Phase 3 Atomic Financial Writes & Ledger Postings.
"""
from typing import Annotated, List, Optional
from pydantic import BaseModel, Field, StringConstraints


class BatchCollectionItem(BaseModel):
    client_id: str = Field(..., min_length=1)
    client_name: str = Field(..., min_length=1)
    loan_id: Optional[str] = None
    loan_product: Optional[str] = "Daily 60 Days"
    loan_repayment_amount: float = 0.0
    savings_deposit_amount: float = 0.0
    savings_withdrawal_amount: float = 0.0
    app_fee: float = 0.0
    passbook_bonus: float = 0.0
    misc_fees: float = 0.0
    asset_credit_sales: float = 0.0
    cash_and_carry: float = 0.0
    credit_form_damage: float = 0.0
    bonus: float = 0.0
    mark_not_paid: bool = False
    expected_amount: float = 0.0


class BatchCollectionInput(BaseModel):
    group_name: str = Field(..., min_length=1)
    date: Optional[str] = Field(None, description="ISO Date (YYYY-MM-DD)")
    collections: List[BatchCollectionItem]
    group_savings_deposit: float = 0.0
    group_savings_withdrawal: float = 0.0
    idempotency_key: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=128)] = Field(..., description="Mandatory unique client transaction key for financial idempotency")
    batch_id: Optional[str] = Field(None, description="Batch identifier for idempotent submission")
    is_late_entry: bool = Field(False, description="Administrative late-entry override (requires Admin or Super Admin role)")
    is_offline_sync: bool = Field(False, description="Audit metadata indicating offline outbox replay; does not bypass business-date controls")


class BatchCollectionResponse(BaseModel):
    success: bool
    total_cash_in: float
    total_repayments: float
    total_savings: float
    items_processed: int
    message: str
    receipt: Optional[dict] = None


class EodAdjustmentsInput(BaseModel):
    date: Optional[str] = Field(None, description="ISO Date (YYYY-MM-DD)")
    officer: Optional[str] = Field(None, description="Credit Officer username")
    opening_balance: Optional[float] = None
    office_expenses: Optional[float] = None
    bank_deposit: Optional[float] = None
    app_fee: Optional[float] = None
    passbook: Optional[float] = None
    misc_fee: Optional[float] = None
    credit_form_damage: Optional[float] = None
    bonus: Optional[float] = None
    idempotency_key: Optional[str] = None


class EodAdjustmentsResponse(BaseModel):
    success: bool
    date: str
    message: str
