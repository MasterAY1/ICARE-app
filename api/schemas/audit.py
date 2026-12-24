"""
Pydantic Schemas for Phase 9: Audit Ledger & Audit Center.
Covers 6-Way Integrity Verification, Virtual Audit Ledgers, 15 Exception Reports,
360° Universal Explorer, Performance Insights, and Reconciliation Wizard.
"""
from typing import List, Dict, Any, Optional
from pydantic import BaseModel, Field


class BranchOption(BaseModel):
    branch_id: Optional[str] = None
    name: str
    code: Optional[str] = None


class OfficerOption(BaseModel):
    id: str
    username: str
    full_name: str
    display_name: str
    role: Optional[str] = None


class ProductOption(BaseModel):
    product_id: str
    name: str
    code: Optional[str] = None


class AuditMetaResponse(BaseModel):
    branches: List[BranchOption]
    officers: List[OfficerOption]
    products: List[ProductOption]


class VarianceItem(BaseModel):
    source: str
    expected: float
    actual: float
    variance: float
    cause: str


class Integrity6WayResponse(BaseModel):
    branch_id: str
    posting_date: str
    is_balanced: bool
    status_text: str
    status_badge: str  # Institutional status description (e.g. "PERFECT_MATCH", "MISMATCH")
    ledger_total: float
    audit_views_total: float
    co_cashbooks_total: float
    master_cashbook_total: float
    dashboard_total: float
    reports_total: float
    variances: List[VarianceItem] = Field(default_factory=list)


class AuditSummaryMetrics(BaseModel):
    total_amount: float
    total_count: int
    average_amount: float
    last_transaction_date: str
    highest_amount: float


class FeeLedgerResponse(BaseModel):
    metrics: AuditSummaryMetrics
    records: List[Dict[str, Any]] = Field(default_factory=list)


class TreasuryLedgerResponse(BaseModel):
    metrics: AuditSummaryMetrics
    records: List[Dict[str, Any]] = Field(default_factory=list)


class SavingsSummaryMetrics(BaseModel):
    total_deposits: float
    total_withdrawals: float
    net_savings_movement: float
    transactions_count: int
    active_accounts_count: int


class SavingsLedgerResponse(BaseModel):
    metrics: SavingsSummaryMetrics
    records: List[Dict[str, Any]] = Field(default_factory=list)


class LoanDisbursementMetrics(BaseModel):
    total_principal_disbursed: float
    loans_disbursed: int
    average_principal: float
    borrowers_count: int
    active_portfolio: float


class LoanRepaymentMetrics(BaseModel):
    total_repayments_collected: float
    repayment_count: int
    average_repayment: float
    active_paying_clients: int


class LoanLedgerResponse(BaseModel):
    view_type: str  # "Loan Disbursements" or "Repayments"
    disbursement_metrics: Optional[LoanDisbursementMetrics] = None
    repayment_metrics: Optional[LoanRepaymentMetrics] = None
    records: List[Dict[str, Any]] = Field(default_factory=list)


class CollectionPerformanceMetrics(BaseModel):
    expected_collections: float
    actual_collections: float
    collection_variance: float
    meeting_compliance_ratio: float
    meetings_audited: int
    paid_count: int


class CollectionPerformanceResponse(BaseModel):
    metrics: CollectionPerformanceMetrics
    records: List[Dict[str, Any]] = Field(default_factory=list)


class ExceptionReportsResponse(BaseModel):
    total_exceptions: int
    exception_rules_evaluated: int
    details: Dict[str, List[Dict[str, Any]]] = Field(default_factory=dict)


class UniversalExplorerResponse(BaseModel):
    query: str
    found: bool
    loans: List[Dict[str, Any]] = Field(default_factory=list)
    repayments: List[Dict[str, Any]] = Field(default_factory=list)
    savings: List[Dict[str, Any]] = Field(default_factory=list)
    fees: List[Dict[str, Any]] = Field(default_factory=list)
    treasury_transactions: List[Dict[str, Any]] = Field(default_factory=list)
    ledger_transactions: List[Dict[str, Any]] = Field(default_factory=list)
    audit_logs: List[Dict[str, Any]] = Field(default_factory=list)


class LoanTimelineResponse(BaseModel):
    loan_id: str
    timeline: List[Dict[str, Any]] = Field(default_factory=list)


class RiskDistributionResponse(BaseModel):
    branch_id: Optional[str] = "ALL"
    distribution: Dict[str, int] = Field(default_factory=dict)


class ReconciliationRepairRequest(BaseModel):
    branch_id: str
    reconciliation_date: str


class ReconciliationRepairResponse(BaseModel):
    rebuilt_officer_count: int
    master_cashbook_rebuilt: bool
    verification_after_repair: Integrity6WayResponse


class WithdrawalAuditSummary(BaseModel):
    total_requests: int
    pending_count: int
    approved_count: int
    rejected_count: int
    approved_amount: float
    pending_amount: float


class WithdrawalAuditResponse(BaseModel):
    summary: WithdrawalAuditSummary
    requests: List[Dict[str, Any]] = Field(default_factory=list)
    audit_events: List[Dict[str, Any]] = Field(default_factory=list)


class AuditCommandSixWayWatch(BaseModel):
    total_branches: int = 0
    balanced_branches: int = 0
    unbalanced_branches: int = 0
    institution_gl_balanced: bool = True
    institution_gl_variance: float = 0.0
    ledger_variance_exposure: float = 0.0


class AuditCommandExceptionsSummary(BaseModel):
    total_open: int = 0
    critical_count: int = 0
    warning_count: int = 0
    info_count: int = 0
    total_exposure: float = 0.0


class AuditCommandReversalsSummary(BaseModel):
    total: int = 0
    pending: int = 0
    approved: int = 0
    rejected: int = 0


class AuditCommandEodCompliance(BaseModel):
    branches_with_unclosed_eod: int = 0
    total_unclosed_prior_eod_days: int = 0
    total_branches: int = 0


class AuditCommandBranchMatrixRow(BaseModel):
    branch_id: str
    branch_name: str
    area_name: str
    six_way_status: str
    checks_passed: int = 0
    checks_total: int = 6
    checks: Dict[str, bool] = Field(default_factory=dict)
    vault_variance: float = 0.0
    bank_variance: float = 0.0
    loan_variance: float = 0.0
    savings_variance: float = 0.0
    laps_variance: float = 0.0
    trial_balance_variance: float = 0.0
    cash_bank_variance: float = 0.0
    ledger_variance_exposure: float = 0.0
    open_exceptions: int = 0
    critical_exceptions: int = 0
    warning_exceptions: int = 0
    pending_reversals: int = 0
    eod_status: str = "OPEN"
    eod_label: str = "Open"
    unclosed_prior_days: int = 0
    monthly_close_status: str = "DRAFT"
    monthly_close_label: str = "Draft"


class AuditCommandAlertItem(BaseModel):
    severity: str
    category: str
    branch_id: str
    branch_name: str
    title: str
    detail: str
    amount: float = 0.0
    count: int = 1


class AuditCommandReversalItem(BaseModel):
    id: str
    branch_id: str
    branch_name: str
    record_id: str
    record_type: str
    reason: str
    status: str
    requested_by: str
    reviewed_by: Optional[str] = None
    approval_date: Optional[str] = None
    created_at: str


class AuditCommandSummaryResponse(BaseModel):
    period: str
    period_meta: Dict[str, Any] = Field(default_factory=dict)
    filters: Dict[str, Any] = Field(default_factory=dict)
    six_way_watch: AuditCommandSixWayWatch
    exceptions_summary: AuditCommandExceptionsSummary
    reversals_summary: AuditCommandReversalsSummary
    eod_compliance: AuditCommandEodCompliance
    branch_matrix: List[AuditCommandBranchMatrixRow] = Field(default_factory=list)
    exception_alerts: List[AuditCommandAlertItem] = Field(default_factory=list)
    recent_reversals: List[AuditCommandReversalItem] = Field(default_factory=list)
