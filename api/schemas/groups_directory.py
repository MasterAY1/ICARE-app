"""
Pydantic V2 schemas for Branch-Level Groups & Members Directory (BIA-BM-GROUPS-001 Rev 2).
Strict Zero-Emoji Governance.
"""
from typing import Any, Dict, List, Literal, Optional
from pydantic import BaseModel, Field


class DirectoryBranchOption(BaseModel):
    branch_id: str
    name: str
    code: str = ""


class DirectoryOfficerOption(BaseModel):
    officer_id: str
    username: str
    full_name: str
    branch_id: str
    is_active: bool = True


class LifecycleBreakdown(BaseModel):
    registered: int = 0
    pending_loan_included: int = 0
    on_loan: int = 0
    completed: int = 0
    defaulters: int = 0
    closed: int = 0
    extra_counts: Dict[str, int] = Field(default_factory=dict)
    total: int = 0


class GroupDirectoryItem(BaseModel):
    group_id: str
    name: str
    group_number: str = ""
    meeting_day: str = ""
    meeting_location: str = ""
    branch_id: str
    branch_name: str = ""
    officer_id: Optional[str] = None
    officer_name: str = "Unassigned"
    officer_username: str = ""
    leader_client_id: Optional[str] = None
    leader_name: str = ""
    leader_client_code: str = ""
    leader_phone: Optional[str] = None
    leader_linked: bool = False
    status: str = "Active"
    member_count: int = 0
    active_loan_count: int = 0
    outstanding_balance: float = 0.0
    group_savings_balance: float = 0.0
    overdue_member_count: int = 0
    lifecycle: LifecycleBreakdown = Field(default_factory=LifecycleBreakdown)
    created_at: Optional[str] = None


class GroupDirectoryListResponse(BaseModel):
    items: List[GroupDirectoryItem] = Field(default_factory=list)
    total: int = 0
    limit: int = 50
    offset: int = 0
    summary_total_groups: int = 0
    summary_empty_groups: int = 0
    summary_total_members: int = 0
    summary_ungrouped_members: int = 0
    summary_active_loans: int = 0
    summary_outstanding_balance: float = 0.0
    summary_group_savings: float = 0.0
    lifecycle_summary: LifecycleBreakdown = Field(default_factory=LifecycleBreakdown)
    available_branches: List[DirectoryBranchOption] = Field(default_factory=list)
    available_officers: List[DirectoryOfficerOption] = Field(default_factory=list)
    meeting_days: List[str] = Field(default_factory=list)
    is_read_only: bool = False


class MemberDirectoryItem(BaseModel):
    client_id: str
    client_code: str = ""
    name: str
    phone: Optional[str] = None
    gender: str = ""
    branch_id: str
    branch_name: str = ""
    group_id: Optional[str] = None
    group_name: str = "Ungrouped / Individual"
    group_number: str = ""
    meeting_day: str = ""
    officer_id: Optional[str] = None
    officer_name: str = "Unassigned"
    officer_username: str = ""
    raw_status: str = "Registered"
    display_status: str = "Registered"
    has_pending_loan: bool = False
    is_group_leader: bool = False
    is_overdue: bool = False
    overdue_amount: float = 0.0
    active_loan_count: int = 0
    outstanding_balance: float = 0.0
    savings_balance: float = 0.0
    registration_date: Optional[str] = None


class MemberDirectoryListResponse(BaseModel):
    items: List[MemberDirectoryItem] = Field(default_factory=list)
    total: int = 0
    limit: int = 50
    offset: int = 0
    lifecycle_summary: LifecycleBreakdown = Field(default_factory=LifecycleBreakdown)
    ungrouped_count: int = 0
    overdue_count: int = 0
    available_branches: List[DirectoryBranchOption] = Field(default_factory=list)
    available_officers: List[DirectoryOfficerOption] = Field(default_factory=list)
    available_groups: List[Dict[str, Any]] = Field(default_factory=list)
    is_read_only: bool = False


class GroupMembersDetailResponse(BaseModel):
    group: GroupDirectoryItem
    members: List[MemberDirectoryItem] = Field(default_factory=list)
    available_officers: List[DirectoryOfficerOption] = Field(default_factory=list)
    is_read_only: bool = False


class CreateGroupRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=120)
    branch_id: Optional[str] = None
    group_number: Optional[str] = Field(None, max_length=40)
    meeting_day: str = Field("Monday", min_length=1, max_length=32)
    meeting_location: Optional[str] = Field(None, max_length=250)
    officer_id: Optional[str] = None
    leader_name: Optional[str] = Field(None, max_length=120)
    status: str = Field("Active", max_length=32)


class UpdateGroupRequest(BaseModel):
    name: Optional[str] = Field(None, max_length=120)
    group_number: Optional[str] = Field(None, max_length=40)
    meeting_day: Optional[str] = Field(None, max_length=32)
    meeting_location: Optional[str] = Field(None, max_length=250)
    leader_client_id: Optional[str] = None
    clear_leader: bool = False
    status: Optional[str] = Field(None, max_length=32)


class ReassignGroupOfficerRequest(BaseModel):
    to_officer_id: str = Field(..., min_length=1)
    reason: str = Field(..., min_length=3, max_length=300)


class MoveMemberGroupRequest(BaseModel):
    target_group_id: str = Field(..., min_length=1)
    reason: str = Field(..., min_length=3, max_length=300)


class PortfolioTransferPreviewRequest(BaseModel):
    mode: Literal["transfer", "swap"] = "transfer"
    branch_id: Optional[str] = None
    from_officer_id: str = Field(..., min_length=1)
    to_officer_id: str = Field(..., min_length=1)
    include_ungrouped: bool = True


class PortfolioOfficerSummary(BaseModel):
    officer_id: str
    username: str
    full_name: str
    groups_count: int = 0
    grouped_clients_count: int = 0
    ungrouped_clients_count: int = 0
    affected_clients_count: int = 0
    open_loans_count: int = 0


class PortfolioTransferPreviewResponse(BaseModel):
    mode: Literal["transfer", "swap"]
    branch_id: str
    branch_name: str = ""
    include_ungrouped: bool = True
    from_officer: PortfolioOfficerSummary
    to_officer: PortfolioOfficerSummary


class PortfolioTransferExecuteRequest(BaseModel):
    mode: Literal["transfer", "swap"] = "transfer"
    branch_id: Optional[str] = None
    from_officer_id: str = Field(..., min_length=1)
    to_officer_id: str = Field(..., min_length=1)
    include_ungrouped: bool = True
    reason: str = Field(..., min_length=3, max_length=300)


class PortfolioTransferExecuteResponse(BaseModel):
    success: bool
    mode: Literal["transfer", "swap"]
    branch_id: str
    from_officer_name: str
    to_officer_name: str
    groups_updated: int = 0
    clients_updated: int = 0
    memberships_updated: int = 0
    loans_updated: int = 0
    message: str
