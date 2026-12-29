"""
api/schemas/am_dashboard.py
Pydantic Schemas for Area Manager Dashboard, Regional Supervision, and Governance Hub.
"""
from typing import Optional, List, Dict, Any
from pydantic import BaseModel, Field


class RegionalSummary(BaseModel):
    area_name: str = ""
    business_date: str
    branches_count: int
    open_branches_count: int
    active_clients: int
    active_credit: float
    outstanding_portfolio: float
    total_savings: float
    today_expected: float
    today_collected: float
    compliance_pct: float
    vault_cash_acct_1000: float
    par: str
    defaulters_count: int
    assigned_branches: List[str]
    overdue_amount: float = 0.0
    overdue_recovered: float = 0.0
    recovery_events_count: int = 0
    recovery_rate_pct: float = 0.0
    par_pct: float = 0.0
    par_band: Optional[Dict[str, Any]] = None
    period: str = "today"
    period_label: str = "Today"
    disbursed_period: float = 0.0
    disbursed_count_period: int = 0
    disbursed_today: float = 0.0
    disbursed_month: float = 0.0
    disbursed_ytd: float = 0.0
    expected_period: float = 0.0
    collected_period: float = 0.0
    collection_rate_pct: float = 0.0
    new_clients_period: int = 0
    closed_clients_period: int = 0
    net_client_growth_period: int = 0
    net_savings_movement_period: float = 0.0
    asset_sales_value_period: float = 0.0
    asset_sales_units_period: int = 0
    bank_balance_total: float = 0.0


class BranchPerformanceItem(BaseModel):
    branch_id: str
    branch_name: str
    bm_name: str
    is_closed: bool
    closure_reason: Optional[str] = None
    expected_collection: float
    collected: float
    outstanding_today: float
    compliance_pct: float
    vault_cash_acct_1000: float
    par: str
    defaulters_count: int
    cash_variance: float
    eod_status: str
    operational_status: str
    reversals_count: int = 0
    loans_disbursed_count: int = 0
    principal_disbursed_amount: float = 0.0
    active_credit_disbursed_amount: float = 0.0
    full_payments_count: int = 0
    full_payments_active_credit: float = 0.0
    net_loan_count: int = 0
    net_active_credit_volume: float = 0.0
    overdue_amount: float = 0.0
    overdue_recovered: float = 0.0
    recovery_events_count: int = 0
    recovery_rate_pct: float = 0.0
    par_pct: float = 0.0
    par_band: Optional[Dict[str, Any]] = None
    bank_balance: float = 0.0
    total_liquid_cash: float = 0.0
    disbursed_period: float = 0.0
    new_clients_period: int = 0
    closed_clients_period: int = 0
    net_client_growth_period: int = 0
    net_savings_balance: float = 0.0
    net_savings_movement_period: float = 0.0
    asset_sales_value_period: float = 0.0
    asset_sales_units_period: int = 0


class OfficerProductivityItem(BaseModel):
    officer_id: str
    username: str
    full_name: str
    active_clients_count: int = 0
    active_portfolio: float = 0.0
    loans_disbursed_count: int = 0
    principal_disbursed_amount: float = 0.0
    active_credit_disbursed_amount: float = 0.0
    full_payments_count: int = 0
    full_payments_active_credit: float = 0.0
    net_loan_count: int = 0
    net_active_credit_volume: float = 0.0
    compliance_pct: float = 0.0
    par_pct: str = "0.0%"
    overdue_amount: float = 0.0
    overdue_recovered: float = 0.0
    recovery_events_count: int = 0
    recovery_rate_pct: float = 0.0
    defaulters_count: int = 0
    par_band: Optional[Dict[str, Any]] = None


class BranchOfficerProductivityResponse(BaseModel):
    branch_id: str
    branch_name: str
    start_date: str
    end_date: str
    officers: List[OfficerProductivityItem]


class PendingHighValueLoanItem(BaseModel):
    loan_id: str
    branch_id: str
    branch_name: str
    client_id: str
    client_name: str
    client_code: str
    officer: str
    loan_product: str
    loan_amount: float
    application_date: str
    escalation_reason: str
    qualification_action: Optional[str] = None
    risk_grade: Optional[str] = None
    historical_missed_count: int = 0
    past_defaulter_flags: int = 0
    credit_history: Optional[Dict[str, Any]] = None


class PendingBranchTransferItem(BaseModel):
    transfer_id: str
    client_id: str
    client_name: str
    client_code: str
    source_branch_id: str
    source_branch_name: str
    dest_branch_id: str
    dest_branch_name: str
    outstanding_balance: float
    savings_balance: float
    reason: str
    requested_at: str


class PendingBranchEodItem(BaseModel):
    branch_id: str
    branch_name: str
    closure_date: str
    master_cashbook_status: str
    cash_variance: float
    vault_cash: float
    is_confirmed: bool
    status: str
    confirmed_by: Optional[str] = None
    confirmed_at: Optional[str] = None
    notes: Optional[str] = None


class PendingBranchReversalItem(BaseModel):
    request_id: str
    branch_id: str
    branch_name: str
    record_id: str
    record_type: str
    amount: float = 0.0
    description: str
    requested_by: str
    reason: str
    created_at: str


class PendingBranchWithdrawalItem(BaseModel):
    id: str
    branch_id: str
    branch_name: str
    posting_date: str
    category: str
    category_label: str = ""
    amount: float = 0.0
    reason: str
    reference: Optional[str] = None
    beneficiary: Optional[str] = None
    requested_by: str = ""
    requested_by_name: str = "Branch Manager"
    status: str = "PENDING_AM"
    status_label: str = "Pending Area Manager"
    sub_account_code: Optional[str] = None
    sub_account_label: Optional[str] = None
    bank_account_code: Optional[str] = None
    bank_account_label: Optional[str] = None
    created_at: str = ""


class AreaApprovalsHub(BaseModel):
    pending_high_value_loans: List[PendingHighValueLoanItem] = []
    pending_branch_transfers: List[PendingBranchTransferItem] = []
    pending_branch_eods: List[PendingBranchEodItem] = []
    pending_branch_reversals: List[PendingBranchReversalItem] = []
    pending_branch_withdrawals: List[PendingBranchWithdrawalItem] = []
    can_lock_area: bool = False


class AvailableHandoverReport(BaseModel):
    title: str
    format: str
    report_type: str
    description: str
    is_ready: bool


class BranchHandoverSummary(BaseModel):
    branch_id: str
    branch_name: str
    bm_name: str
    target_date: str
    is_cashbook_closed: bool
    cash_variance: float
    available_reports: List[AvailableHandoverReport]


class AmDashboardResponse(BaseModel):
    regional_summary: RegionalSummary
    branch_performance: List[BranchPerformanceItem]
    approvals_hub: AreaApprovalsHub


class ConfirmBranchEodRequest(BaseModel):
    branch_id: str
    closure_date: str
    notes: Optional[str] = None


class RejectBranchEodRequest(BaseModel):
    branch_id: str
    closure_date: str
    reason: str


class ConfirmAreaClosureRequest(BaseModel):
    area_name: str = ""
    closure_date: str


class ApproveLoanRequest(BaseModel):
    loan_id: str
    disbursement_date: str


class RejectLoanRequest(BaseModel):
    loan_id: str
    reason: Optional[str] = "Rejected by Area Manager"


class SignOffTransferRequest(BaseModel):
    transfer_id: str
    notes: Optional[str] = None


class RejectTransferRequest(BaseModel):
    transfer_id: str
    reason: str


class ApproveBranchReversalRequest(BaseModel):
    request_id: str
    idempotency_key: Optional[str] = None


class RejectBranchReversalRequest(BaseModel):
    request_id: str
    reason: str
    idempotency_key: Optional[str] = None


class ApproveBranchWithdrawalRequest(BaseModel):
    request_id: str
    notes: Optional[str] = None
    idempotency_key: Optional[str] = None


class RejectBranchWithdrawalRequest(BaseModel):
    request_id: str
    reason: str
    idempotency_key: Optional[str] = None


class AmActionResponse(BaseModel):
    success: bool
    message: str
    details: Optional[Dict[str, Any]] = None
