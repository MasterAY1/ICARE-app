"""
Reports and Export Pydantic Schemas — Phase 11 Parity Migration.
Models for General Ledger Trial Balance, Savings Summary, Repayment Summary,
Portfolio Performance, Area Branch Comparison, and Data Exports.
"""
from typing import Dict, Any, List, Optional, Union
from datetime import date
from pydantic import BaseModel, Field


# --- METADATA ---

class BranchOption(BaseModel):
    branch_id: Optional[str] = None
    name: str


class OfficerOption(BaseModel):
    user_id: str
    username: str
    full_name: str
    branch_id: Optional[str] = None
    branch_name: Optional[str] = None


class ReportsMetaResponse(BaseModel):
    branches: List[BranchOption]
    products: List[str]
    officers: List[OfficerOption]
    default_branch: Optional[str] = None
    scope_level: str  # "BRANCH", "AREA", "INSTITUTION"


# --- TRIAL BALANCE ---

class TrialBalanceRow(BaseModel):
    account_code: str
    account_name: str
    account_type: str
    normal_balance: str
    gross_debits: float
    gross_credits: float
    debit_balance: float
    credit_balance: float
    net_position: float


class TrialBalanceResponse(BaseModel):
    is_balanced: bool
    status: str
    total_debits: float
    total_credits: float
    total_net_debits: float
    total_net_credits: float
    variance: float
    as_of_date: Optional[str] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    rows: List[TrialBalanceRow]


# --- SAVINGS SUMMARY ---

class SaverRow(BaseModel):
    client_id: str
    client_name: str
    group: str
    branch: str
    officer: str
    total_deposited: float
    total_withdrawn: float
    net_savings_balance: float
    last_transaction_date: Optional[str] = None


class SavingsSummaryResponse(BaseModel):
    total_individual_deposits: float
    total_individual_withdrawals: float
    net_individual_savings: float
    total_group_deposits: float
    total_group_withdrawals: float
    net_group_savings: float
    laps_reserve: float
    total_consolidated_savings: float
    active_savers_count: int
    total_savers_recorded: int
    savers: List[SaverRow]


# --- REPAYMENT SUMMARY ---

class ProductCollectionRow(BaseModel):
    loan_product: str
    collections_ngn: float
    transactions: int
    unique_clients: int


class RepaymentLogRow(BaseModel):
    date: str
    client_code: str
    client_name: str
    loan_product: str
    officer: str
    branch: str
    amount_paid: float
    expected_amount: float
    payment_status: str
    transaction_type: str


class RepaymentSummaryResponse(BaseModel):
    total_collected: float
    total_expected: float
    base_collections: float
    collection_efficiency: float
    total_overdue_collected: float
    total_overdue_recovered: float = 0.0
    total_overdue_shortfall: float = 0.0
    recovery_events_count: int = 0
    full_payoff_amount: float
    full_payoff_count: int
    excess_payment_amount: float
    excess_payment_count: int
    status_counts: Dict[str, int]
    total_transactions: int
    products: List[ProductCollectionRow]
    repayments: List[RepaymentLogRow]


# --- PORTFOLIO & OFFICER PERFORMANCE ---

class OfficerPerformanceRow(BaseModel):
    client_id: str
    client_name: str
    phone: str
    group: str
    product: str
    active_credit: float
    loan_repay: float
    paid_to_loan: float
    loan_balance: float
    savings: float
    overdue: float
    status: str


class PortfolioPerformanceResponse(BaseModel):
    active_loans: int
    total_portfolio: float
    par_percentage: float
    officers_list: List[str]
    officer_records: List[OfficerPerformanceRow]
    risk_distribution: Dict[str, int]


# --- AREA BRANCH COMPARISON (AM EXCLUSIVE) ---

class AreaBranchRow(BaseModel):
    branch: str
    people_on_loan: int
    active_loans: int
    active_savers: int
    total_savings: float
    collections_received: float
    expected_collections: float
    collection_efficiency: float
    outstanding_portfolio: float
    par_percentage: float
    status: str
    overdue_amount: float = 0.0
    overdue_recovered: float = 0.0
    recovery_rate_pct: float = 0.0


class AreaComparisonResponse(BaseModel):
    total_branches: int
    total_people_on_loan: int
    total_active_loans: int
    total_active_savers: int
    total_area_collections: float
    total_area_expected: float
    overall_efficiency: float
    total_area_savings: float
    total_area_portfolio: float
    overall_par: float
    total_area_overdue: float = 0.0
    total_area_recovered: float = 0.0
    overall_recovery_rate_pct: float = 0.0
    rows: List[AreaBranchRow]


# --- MONTHLY EXECUTIVE SUITE SCHEMAS ---

class MonthlyParityOfficer(BaseModel):
    officer_id: str
    name: str
    username: Optional[str] = None
    full_name: Optional[str] = None


class MonthlyParityMetricRow(BaseModel):
    metric: str
    values: Dict[str, Union[float, int]]


class MonthlyParitySummaryCards(BaseModel):
    disbursed_principal: float
    upfront_fees: float
    net_active_credit: float
    opening_credit: float
    collections: float
    closing_credit: float
    opening_savings: float
    savings_deposits: float
    savings_withdrawals: float
    closing_savings: float
    bank_deposits: float
    transport_expenses: Optional[float] = 0.0
    stationery_expenses: Optional[float] = 0.0
    entertainment_expenses: Optional[float] = 0.0
    utilities_expenses: Optional[float] = 0.0
    office_expenses: float
    active_loans: int
    active_savers: int
    gl_debits: float
    gl_credits: float
    gl_diff: float
    is_gl_balanced: bool


class MonthlyParityResponse(BaseModel):
    year: int
    month: int
    month_label: str
    branch_id: str
    branch_name: str
    total_col_name: str
    officers: List[MonthlyParityOfficer]
    rows: List[MonthlyParityMetricRow]
    summary_cards: MonthlyParitySummaryCards


class OfficialTrialBalanceRow(BaseModel):
    section: str
    item: str
    debit: float
    credit: float


class OfficialTrialBalanceData(BaseModel):
    rows: List[OfficialTrialBalanceRow]
    total_debits: float
    total_credits: float
    variance: float
    is_balanced: bool


class ReceiptsPaymentsItem(BaseModel):
    item: str
    sub_detail: Optional[str] = None
    amount: float


class OverdueMovementMemo(BaseModel):
    overdue_bf: float = 0.0
    newly_overdue: float = 0.0
    overdue_recovered: float = 0.0
    overdue_cf: float = 0.0
    live_schedule_overdue_cf: float = 0.0


class ReceiptsPaymentsData(BaseModel):
    receipts: List[ReceiptsPaymentsItem]
    payments: List[ReceiptsPaymentsItem]
    total_receipts: float
    total_payments: float
    variance: float
    overdue_movement_memo: Optional[OverdueMovementMemo] = None


# --- STATEMENT A: MONTHLY DEPOSIT STATEMENT ---
class DepositStatementRow(BaseModel):
    programme: str
    member_prev: int = 0
    member_curr: int = 0
    member_total: int = 0
    deposit_prev: float = 0.0
    deposit_curr: float = 0.0
    deposit_total: float = 0.0
    withdrawal_prev_no: int = 0
    withdrawal_prev_amount: float = 0.0
    withdrawal_curr_no: int = 0
    withdrawal_curr_amount: float = 0.0
    withdrawal_total_no: int = 0
    withdrawal_total_amount: float = 0.0
    return_prev_no: int = 0
    return_prev_amount: float = 0.0
    return_curr_no: int = 0
    return_curr_amount: float = 0.0
    return_total_no: int = 0
    return_total_amount: float = 0.0
    balance_no: int = 0
    balance_amount: float = 0.0


class DepositStatementData(BaseModel):
    rows: List[DepositStatementRow]


# --- STATEMENT B: MONTHLY CREDIT STATEMENT ---
class CreditStatementRow(BaseModel):
    section: str
    item: str
    monthly: Union[float, int] = 0.0
    weekly: Union[float, int] = 0.0
    daily: Union[float, int] = 0.0
    total: Union[float, int] = 0.0


class CreditStatementData(BaseModel):
    rows: List[CreditStatementRow]


class MonthlyExecutiveStatementsResponse(BaseModel):
    branch_name: str
    area_name: str
    month_label: str
    year: int
    month: int
    trial_balance: OfficialTrialBalanceData
    receipts_and_payments: ReceiptsPaymentsData
    deposit_statement: Optional[DepositStatementData] = None
    credit_statement: Optional[CreditStatementData] = None
    overdue_movement_memo: Optional[OverdueMovementMemo] = None


class MonthlyReconciliationBankItem(BaseModel):
    bank_name: str = ""
    account_number: str = ""
    opening_balance: float = 0.0
    bank_charges: float = 0.0
    bank_interest: float = 0.0
    closing_balance: float = 0.0


class MonthlyReconciliationPayload(BaseModel):
    branch_id: Optional[str] = None
    branch_name: Optional[str] = None
    year: int
    month: int
    data: Dict[str, Any]


# --- ANNEX-1 SUNDRY ACCOUNTS SCHEMAS ---

class Annex1LineItem(BaseModel):
    code: str
    name: str
    amount: float


class Annex1CategoryGroup(BaseModel):
    category_code: str
    category_name: str
    subtotal: float
    items: List[Annex1LineItem]


class Annex1ReportResponse(BaseModel):
    branch_name: str
    year: int
    month: int
    month_label: str
    sundry_receipts: List[Annex1LineItem]
    sundry_receipts_groups: List[Annex1CategoryGroup] = []
    total_sundry_receipts: float
    sundry_payments_groups: List[Annex1CategoryGroup]
    total_sundry_payments: float


class BankItemQuickPostRequest(BaseModel):
    branch_name: Optional[str] = None
    branch_id: Optional[str] = None
    date: str
    entry_type: str  # BANK_INTEREST | BANK_CHARGES
    amount: float
    bank_account_code: Optional[str] = None
    reason: str
    reference: Optional[str] = None
    idempotency_key: Optional[str] = None


class FiscalYearCloseRequest(BaseModel):
    branch_name: Optional[str] = None
    branch_id: Optional[str] = None
    fiscal_year: int
    notes: Optional[str] = None


class MonthlyWorkflowStatusResponse(BaseModel):
    id: Optional[str] = None
    branch_id: str
    area_name: str
    year: int
    month: int
    status: str
    disbursed_principal: float
    upfront_fees: float
    net_active_credit: float
    collections: float
    closing_credit: float
    closing_savings: float
    vault_cash_acct_1000: float
    bank_deposits_acct_1050: float
    is_gl_balanced: bool
    gl_variance: float
    bm_name: Optional[str] = None
    bm_notes: Optional[str] = None
    bm_submitted_at: Optional[str] = None
    am_name: Optional[str] = None
    am_notes: Optional[str] = None
    am_endorsed_at: Optional[str] = None
    am_query_notes: Optional[str] = None
    admin_name: Optional[str] = None
    admin_notes: Optional[str] = None
    admin_locked_at: Optional[str] = None
    overdue_amount: float = 0.0
    par_pct: float = 0.0
    overdue_recovered: float = 0.0
    recovery_count: int = 0
    recovery_rate_pct: float = 0.0
    defaulters_count: int = 0


class MonthlyWorkflowSubmitRequest(BaseModel):
    branch_name: Optional[str] = None
    year: int = Field(default_factory=lambda: date.today().year)
    month: int = Field(default_factory=lambda: date.today().month)
    notes: Optional[str] = None


class MonthlyWorkflowEndorseRequest(BaseModel):
    branch_name: Optional[str] = None
    year: int = Field(default_factory=lambda: date.today().year)
    month: int = Field(default_factory=lambda: date.today().month)
    notes: Optional[str] = None


class MonthlyWorkflowReturnRequest(BaseModel):
    branch_name: Optional[str] = None
    year: int = Field(default_factory=lambda: date.today().year)
    month: int = Field(default_factory=lambda: date.today().month)
    query_notes: str


class MonthlyWorkflowSealAreaRequest(BaseModel):
    area_name: str = ""
    year: int = Field(default_factory=lambda: date.today().year)
    month: int = Field(default_factory=lambda: date.today().month)
    notes: Optional[str] = None


class MonthlyWorkflowLockRequest(BaseModel):
    branch_name: Optional[str] = None
    year: int = Field(default_factory=lambda: date.today().year)
    month: int = Field(default_factory=lambda: date.today().month)
    notes: Optional[str] = None


class MonthlyWorkflowPendingBranchItem(BaseModel):
    branch_id: str
    branch_name: str
    area_name: Optional[str] = None
    year: int
    month: int
    status: str
    disbursed_principal: float
    upfront_fees: float = 0.0
    net_active_credit: float = 0.0
    collections: float
    closing_credit: float
    closing_savings: float
    vault_cash: float
    bank_deposits: float = 0.0
    is_gl_balanced: bool
    gl_variance: float = 0.0
    bm_name: Optional[str] = None
    bm_notes: Optional[str] = None
    submitted_at: Optional[str] = None
    am_name: Optional[str] = None
    am_notes: Optional[str] = None
    am_endorsed_at: Optional[str] = None
    am_query_notes: Optional[str] = None
    admin_name: Optional[str] = None
    admin_notes: Optional[str] = None
    admin_locked_at: Optional[str] = None
    overdue_amount: float = 0.0
    par_pct: float = 0.0
    overdue_recovered: float = 0.0
    recovery_count: int = 0
    recovery_rate_pct: float = 0.0
    defaulters_count: int = 0



