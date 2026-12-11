"""
Collections schemas for Phase 2 1:1 Parity.
"""
from typing import Annotated, List, Optional, Any, Dict
from pydantic import BaseModel, Field, StringConstraints


class CollectionSheetMember(BaseModel):
    client_id: str
    client_code: str
    client_name: str
    loan_id: Optional[str] = None
    loan_product: str
    active_credit: float
    remaining_balance: float
    expected_repayment: float
    savings_balance: float
    is_asset: bool = False
    has_overdue: bool = False
    overdue_arrears: float = 0.0
    current_installment: float = 0.0
    collection_mode: str = "NONE"
    can_record_off_meeting_recovery: bool = False
    loan_status: str = "Active"
    is_future_loan: bool = False
    start_date: Optional[str] = None
    prev_rep: Optional[float] = None
    prev_dep: Optional[float] = None
    prev_status: Optional[str] = None
    today_repayment: float = 0.0
    today_savings: float = 0.0
    today_status: str = "UNRECORDED"
    today_collected_total: float = 0.0
    repayment_cycle: str = "Weekly"
    is_meeting_today: bool = True
    is_off_meeting_locked: bool = False
    lock_reason: Optional[str] = None


class CollectionSheetResponse(BaseModel):
    group_name: str
    date: str
    meeting_day: str
    is_open: bool
    open_reason: str
    group_savings_balance: float = 0.0
    available_groups: List[str] = []
    members: List[CollectionSheetMember] = []
    group_meeting_day: Optional[str] = None
    is_group_meeting_today: bool = True


# Single Client Quick Entry Models
class SingleClientLoanOption(BaseModel):
    loan_id: str
    label: str
    product: str
    active_credit: float
    remaining_balance: float
    expected_repayment: float
    overdue_arrears: float = 0.0
    has_overdue: bool = False
    current_installment: float = 0.0
    collection_mode: str = "NONE"
    can_record_off_meeting_recovery: bool = False
    loan_status: str = "Active"
    repayment_cycle: str = "Weekly"
    is_meeting_today: bool = True
    is_off_meeting_locked: bool = False
    lock_reason: Optional[str] = None


class SingleClientOption(BaseModel):
    client_id: str
    client_code: str
    client_name: str
    group_id: Optional[str] = None
    group_name: str
    raw_group_name: Optional[str] = None
    is_in_group: bool
    personal_savings_balance: float
    group_savings_balance: float
    loans: List[SingleClientLoanOption] = []
    today_repayment: float = 0.0
    today_savings: float = 0.0
    today_collected: bool = False
    today_status: str = "UNRECORDED"
    today_collected_total: float = 0.0
    group_meeting_day: Optional[str] = None
    is_group_meeting_today: bool = True
    is_off_meeting_locked: bool = False
    lock_reason: Optional[str] = None


class SingleClientOptionsResponse(BaseModel):
    date: str = ""
    is_open: bool = True
    open_reason: str = "Working Day"
    clients: List[SingleClientOption] = []


class SingleClientSubmitInput(BaseModel):
    client_id: str = Field(..., min_length=1)
    client_code: Optional[str] = None
    client_name: str = Field(..., min_length=1)
    group_name: Optional[str] = None
    group_id: Optional[str] = None
    loan_id: Optional[str] = None
    loan_product: Optional[str] = "Loan"
    savings_deposit: float = 0.0
    group_savings_deposit: float = 0.0
    loan_repayment: float = 0.0
    app_fee: float = 0.0
    passbook_fee: float = 0.0
    misc_fee: float = 0.0
    credit_form_damage: float = 0.0
    bonus: float = 0.0
    note: Optional[str] = "Single Client Collection"
    date: Optional[str] = None
    mark_not_paid: bool = False
    expected_amount: float = 0.0
    idempotency_key: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=128)] = Field(..., description="Mandatory unique client transaction key for financial idempotency")
    batch_id: Optional[str] = Field(None, description="Deterministic batch identifier")
    is_late_entry: bool = Field(False, description="Administrative late-entry override (requires Admin or Super Admin role)")
    is_offline_sync: bool = Field(False, description="Audit metadata indicating offline outbox replay; does not bypass business-date controls")


class SingleClientSubmitResponse(BaseModel):
    success: bool
    receipt: Optional[Dict[str, Any]] = None
    message: str
    idempotency_key: Optional[str] = None
    batch_id: Optional[str] = None


# Collection History & Audit Models
class GroupSummaryRow(BaseModel):
    group_name: str
    total_repayment: float
    member_savings: float
    group_savings: float
    total_savings: float
    grand_total: float
    paying_members_count: int
    details: List[Dict[str, Any]] = []
    items: List[Dict[str, Any]] = []


class RepaymentHistoryRow(BaseModel):
    time: str
    officer: str
    client_id: Optional[str] = None
    client_name: str
    client_code: str
    group_name: Optional[str] = None
    loan_id: Optional[str] = None
    product: str
    expected_amount: float
    amount_paid: float
    status: str
    note: str
    ref_id: str


class SavingsHistoryRow(BaseModel):
    time: str
    officer: str
    client_id: Optional[str] = None
    client_name: str
    client_code: str
    group_name: Optional[str] = None
    deposit_amount: float
    remarks: str
    ref_id: str


class ReversedAuditRow(BaseModel):
    type: str
    client: str
    amount: float
    status: str
    ref_id: str
    reason: str


class EodSummaryData(BaseModel):
    opening_cash: float = 0.0
    bank_deposit: float = 0.0
    office_expenses: float = 0.0
    app_fee: float = 0.0
    passbook: float = 0.0
    misc_fees: float = 0.0
    form_damage: float = 0.0
    bonus: float = 0.0


class FeeHistoryRow(BaseModel):
    id: Optional[str] = None
    posting_date: str
    client_id: Optional[str] = None
    client_name: str
    client_code: Optional[str] = None
    fee_type: str
    fee_label: Optional[str] = None
    amount: float
    collecting_officer: Optional[str] = None
    managing_officer: Optional[str] = None
    remarks: Optional[str] = None
    reference: Optional[str] = None


class CollectionsHistoryResponse(BaseModel):
    date: str
    total_repayments: float
    paid_repayments_count: int
    not_paid_repayments_count: int
    total_savings: float
    savings_deposits_count: int
    total_fees: float = 0.0
    grand_total_cash: float
    groups: List[GroupSummaryRow] = []
    repayments: List[RepaymentHistoryRow] = []
    savings: List[SavingsHistoryRow] = []
    fees: List[FeeHistoryRow] = []
    reversed_records: List[ReversedAuditRow] = []
    eod_summary: Optional[EodSummaryData] = None
    eod_log: List[Dict[str, Any]] = []
    available_officers: List[str] = []


# Error Correction & Reversals Hub Models
class ReversalCandidateItem(BaseModel):
    ref_id: str
    client_name: str
    client_code: str
    amount: float
    date: str
    category: str
    note: str
    label: str


class ReversalCandidatesResponse(BaseModel):
    category: str
    items: List[ReversalCandidateItem] = []


class SubmittedReversalItem(BaseModel):
    request_id: str
    date: str
    record_type: str
    record_ref: str
    reason: str
    status: str
    approved_by: Optional[str] = None


class SubmittedReversalsResponse(BaseModel):
    requests: List[SubmittedReversalItem] = []

