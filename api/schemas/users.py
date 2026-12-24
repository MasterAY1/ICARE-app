"""
Pydantic Schemas for Phase 10: User Management.
Covers User CRUD, Activation/Deactivation, Password Resets, Officer Turnover,
Product Assignments, AM Branch Assignments, Branch Closures, Audit Logs, and Login History.
"""
from typing import List, Optional, Dict, Any
from pydantic import BaseModel, Field


# -----------------------------------------------------------------------------
# User Listing & CRUD
# -----------------------------------------------------------------------------
class HeadOfficeUnitOptionItem(BaseModel):
    unit_id: str
    code: str
    name: str
    description: Optional[str] = None


class UserListItem(BaseModel):
    id: str
    username: str
    full_name: str
    role: str
    branch_name: Optional[str] = None
    branch_id: Optional[str] = None
    org_scope: str = "BRANCH"
    head_office_unit_id: Optional[str] = None
    head_office_unit_name: Optional[str] = None
    head_office_unit_code: Optional[str] = None
    is_active: bool = True
    created_at: Optional[str] = None
    last_login: Optional[str] = None
    has_hr_dossier: bool = False
    extra_fields: Optional[Dict[str, Any]] = None


class UserListResponse(BaseModel):
    users: List[UserListItem]
    total_count: int
    available_branches: List["BranchOptionItem"] = Field(default_factory=list)
    available_head_office_units: List[HeadOfficeUnitOptionItem] = Field(default_factory=list)


class CreateUserRequest(BaseModel):
    username: str = Field(..., min_length=2, max_length=50)
    full_name: str = Field(..., min_length=2, max_length=100)
    password: str = Field(..., min_length=8)
    role: str
    branch_name: Optional[str] = None
    head_office_unit_id: Optional[str] = None
    email: Optional[str] = Field(None, max_length=120)


class CreateUserResponse(BaseModel):
    success: bool
    message: str
    user: Optional[UserListItem] = None


class UpdateUserProfileRequest(BaseModel):
    username: Optional[str] = Field(None, min_length=2, max_length=50)
    full_name: Optional[str] = Field(None, min_length=2, max_length=100)
    role: Optional[str] = None
    branch_id: Optional[str] = None
    branch_name: Optional[str] = None
    head_office_unit_id: Optional[str] = None
    clear_branch: bool = False
    reason: Optional[str] = Field(None, max_length=240)


class UserStatusToggleRequest(BaseModel):
    activate: bool


class GenericActionResponse(BaseModel):
    success: bool
    message: str


# -----------------------------------------------------------------------------
# Password Reset & Turnover
# -----------------------------------------------------------------------------
class PasswordResetRequest(BaseModel):
    username: str
    new_password: str = Field(..., min_length=8)


class SendPasswordResetOtpRequest(BaseModel):
    username: str = Field(..., min_length=2, max_length=50)


class OfficerTurnoverRequest(BaseModel):
    username: str
    new_name: str = Field(..., min_length=2, max_length=100)


# -----------------------------------------------------------------------------
# Product Assignment
# -----------------------------------------------------------------------------
class CreditOfficerProductMeta(BaseModel):
    id: str
    username: str
    full_name: str
    allowed_products: List[str] = []


class ProductAssignmentMetaResponse(BaseModel):
    available_products: List[str]
    credit_officers: List[CreditOfficerProductMeta]


class AssignProductsRequest(BaseModel):
    username: str
    user_id: Optional[str] = None
    allowed_products: List[str] = []


# -----------------------------------------------------------------------------
# AM Branch Assignments
# -----------------------------------------------------------------------------
class BranchOptionItem(BaseModel):
    branch_id: str
    name: str


class AMAssignmentItem(BaseModel):
    user_id: str
    username: str
    full_name: str
    assigned_branch_ids: List[str] = []
    assigned_branch_names: List[str] = []


class AMAssignmentsResponse(BaseModel):
    area_managers: List[AMAssignmentItem]
    all_branches: List[BranchOptionItem]


class SaveAMAssignmentsRequest(BaseModel):
    am_id: str
    branch_ids: List[str]


# -----------------------------------------------------------------------------
# Branch Closures & Settings
# -----------------------------------------------------------------------------
class BranchClosureItem(BaseModel):
    id: str
    start_date: str
    end_date: str
    reason: str
    branch_id: Optional[str] = None
    branch_name: Optional[str] = None


class BranchClosuresResponse(BaseModel):
    closures: List[BranchClosureItem]
    available_branches: List[BranchOptionItem] = Field(default_factory=list)


class CreateBranchClosureRequest(BaseModel):
    start_date: str
    end_date: str
    reason: str
    branch_id: Optional[str] = None


class CreateBranchClosureResponse(BaseModel):
    success: bool
    message: str
    rescheduled_loans: int = 0


# -----------------------------------------------------------------------------
# System Audit Logs & Login History
# -----------------------------------------------------------------------------
class UserAuditLogItem(BaseModel):
    id: Optional[str] = None
    timestamp: str
    username: str
    role: Optional[str] = None
    branch: Optional[str] = None
    action: str
    module: Optional[str] = None
    entity_type: Optional[str] = None
    display_name: Optional[str] = None
    status: Optional[str] = None


class UserAuditLogsResponse(BaseModel):
    logs: List[UserAuditLogItem]
    total_count: int


class LoginHistoryItem(BaseModel):
    id: Optional[str] = None
    user_id: Optional[str] = None
    login_time: str
    username: str
    status: str
    session_id: Optional[str] = None
    logout_time: Optional[str] = None
    failed_attempts: Optional[int] = 0
    ip_address: Optional[str] = None
    device_name: Optional[str] = None
    browser: Optional[str] = None
    operating_system: Optional[str] = None


class LoginHistoryResponse(BaseModel):
    history: List[LoginHistoryItem]
    total_count: int
