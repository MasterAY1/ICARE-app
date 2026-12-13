"""
ICARE Core Banking — Branch Onboarding & Digital Ingestion REST API Router.
Exposes tokenized endpoints for public field onboarding entry and
RBAC-protected administrative endpoints for review, approval, and atomic commitment.
"""
from typing import Dict, Any, Optional, List
from fastapi import APIRouter, Depends, HTTPException, UploadFile, File, Body, status, Query
from pydantic import BaseModel, Field

from api.dependencies import get_uow, get_current_user, require_role
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.onboarding_service import OnboardingService
from services.rbac_scope_service import RBACScopeService

router = APIRouter(prefix="/api/v1/onboarding", tags=["Branch Onboarding"])


# ============================================================================
# Pydantic Request / Response Schemas
# ============================================================================

class AmLockedBfInput(BaseModel):
    vault_cash_bf: float = Field(0.0, description="Locked branch physical Vault Cash B/F (negative allowed for excess-banked)")
    bank_cash_bf: float = Field(0.0, description="Locked branch commercial Bank Cash B/F")
    laps_savings_bf: float = Field(0.0, ge=0.0, description="Locked branch LAPS risk reserve B/F")
    misc_savings_bf: float = Field(0.0, ge=0.0, description="Locked branch Misc savings reserve B/F")
    overdue_bf: float = Field(0.0, ge=0.0, description="Locked branch Overdue loan B/F")
    cutover_date: Optional[str] = Field(None, description="Optional ISO cutover date (YYYY-MM-DD)")


class CreateSessionRequest(BaseModel):
    branch_name: str = Field(..., description="Full branch name, e.g. 'Sagamu Branch'")
    branch_code: str = Field(..., description="Short 2-4 letter branch code, e.g. 'SAG'")
    contact_person: Optional[str] = Field(None, description="Branch Manager or coordinator name")
    contact_phone: Optional[str] = Field(None, description="Contact phone number")
    am_locked_bf: Optional[AmLockedBfInput] = Field(None, description="AM/HO locked branch opening B/F figures")


class SaveDraftRequest(BaseModel):
    payload: Dict[str, Any] = Field(..., description="Onboarding payload containing officers, groups, and members")
    scoped_officer: Optional[str] = Field(None, description="Optional credit officer scope for isolated, multi-officer draft merging")
    contact_person: Optional[str] = Field(None, description="Branch Manager full name")
    contact_phone: Optional[str] = Field(None, description="Branch Manager phone number")


class BmSubmitRequest(BaseModel):
    contact_person: Optional[str] = Field(None, description="Branch Manager full name")
    contact_phone: Optional[str] = Field(None, description="Branch Manager phone number")


class CoOpeningAllocationInput(BaseModel):
    officer_id: Optional[str] = None
    officer_name: Optional[str] = None
    opening_balance: float = 0.0


class ApproveSessionRequest(BaseModel):
    approval_notes: Optional[str] = Field(None, description="Optional sign-off notes or audit comment")
    contact_person: Optional[str] = Field(None, description="Optional Branch Manager full name override for legacy drafts")
    contact_phone: Optional[str] = Field(None, description="Optional Branch Manager phone number override")
    co_opening_balances: Optional[List[CoOpeningAllocationInput]] = Field(None, description="AM/Admin per-CO opening cash B/F allocation")
    cutover_date: Optional[str] = Field(None, description="Optional ISO cutover date for opening ledger postings")


class RejectSessionRequest(BaseModel):
    rejection_reason: str = Field(..., description="Feedback or required revision instructions for branch")


class ProvisionOfficerRequest(BaseModel):
    name: str = Field(..., description="Credit Officer full name")
    phone: Optional[str] = Field(None, description="Contact phone number")
    is_misc_savings_manager: Optional[bool] = Field(False, description="Designated branch Misc Savings manager")


class SaveOfficerDraftRequest(BaseModel):
    payload: Dict[str, Any] = Field(..., description="Credit officer draft payload (groups, members)")


# ============================================================================
# 1. PUBLIC TOKENIZED ENDPOINTS (Zero Login Required for Branch Field Link)
# ============================================================================

@router.get("/session/{token}", summary="Retrieve onboarding session by token")
def get_onboarding_session(
    token: str,
    officer: Optional[str] = Query(None, description="Optional credit officer scope"),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Public token-gated endpoint to load branch metadata, reference product catalogs,
    and current draft progress into the Branch Onboarding Web Portal.
    """
    try:
        return OnboardingService.get_session_by_token(uow, token, officer=officer)
    except ValueError as e:
        err_msg = str(e)
        if "expired" in err_msg.lower():
            raise HTTPException(status_code=status.HTTP_410_GONE, detail=err_msg)
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=err_msg)


@router.put("/session/{token}/am-bf", summary="Update AM/Admin locked Branch Opening Balances (B/F)")
def update_am_locked_bf(
    token: str,
    req: AmLockedBfInput,
    current_user: CurrentUser = Depends(require_role(["Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """AM/Admin endpoint to set or revise locked branch opening B/F figures before go-live."""
    try:
        sess_data = OnboardingService.get_session_by_token(uow, token)
        sess_rec = sess_data.get("session") if isinstance(sess_data, dict) and "session" in sess_data else sess_data
        _verify_am_onboarding_access(uow, current_user, sess_rec, action_desc="update branch B/F balances")
        actor_name = getattr(current_user, "full_name", None) or current_user.username
        return OnboardingService.update_am_locked_bf(uow, token, req.model_dump(), actor_name=actor_name)
    except HTTPException:
        raise
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.put("/session/{token}/save-draft", summary="Auto-save onboarding draft progress (AM/Admin Only)")
@router.post("/session/{token}/save-draft", summary="Auto-save onboarding draft progress (AM/Admin Only)")
def save_onboarding_draft(
    token: str,
    req: SaveDraftRequest,
    current_user: CurrentUser = Depends(require_role(["Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Anti-tampering B/F lockdown: saving migration/B/F drafts is restricted strictly to
    authenticated Area Managers (within their assigned area) and Head Office Admin / Super Admin.
    """
    try:
        sess_data = OnboardingService.get_session_by_token(uow, token)
        sess_rec = sess_data.get("session") if isinstance(sess_data, dict) and "session" in sess_data else sess_data
        _verify_am_onboarding_access(uow, current_user, sess_rec, action_desc="modify onboarding B/F draft")
        return OnboardingService.save_draft(
            uow,
            token,
            req.payload,
            scoped_officer=req.scoped_officer,
            contact_person=req.contact_person,
            contact_phone=req.contact_phone,
        )
    except HTTPException:
        raise
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/session/{token}/upload-excel", summary="Upload and parse onboarding Excel template (AM/Admin Only)")
async def upload_onboarding_excel(
    token: str,
    scoped_officer: Optional[str] = Query(None, description="Optional credit officer scope"),
    file: UploadFile = File(...),
    current_user: CurrentUser = Depends(require_role(["Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Anti-tampering B/F lockdown: uploading migration Excel sheets containing opening B/F balances
    is restricted strictly to authenticated Area Managers and Head Office Admin / Super Admin.
    """
    if not file.filename.endswith((".xlsx", ".xls")):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid file format. Please upload an Excel workbook (.xlsx)."
        )

    try:
        sess_data = OnboardingService.get_session_by_token(uow, token)
        sess_rec = sess_data.get("session") if isinstance(sess_data, dict) and "session" in sess_data else sess_data
        _verify_am_onboarding_access(uow, current_user, sess_rec, action_desc="upload onboarding B/F Excel")
        contents = await file.read()
        parsed_payload = OnboardingService.parse_excel_bytes(contents, uow, scoped_officer=scoped_officer)
        # Automatically persist as draft with scoped merge
        draft_res = OnboardingService.save_draft(uow, token, parsed_payload, scoped_officer=scoped_officer)
        return {
            "status": "success",
            "message": f"Successfully parsed {len(parsed_payload['groups'])} groups and {len(parsed_payload['members'])} members.",
            "payload": draft_res.get("payload", parsed_payload),
            "aggregates": draft_res["aggregates"],
            "validation_summary": draft_res["validation_summary"]
        }
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"Failed to parse Excel file: {str(e)}")


@router.post("/session/{token}/submit", summary="Submit onboarding package for administrative sign-off")
def submit_onboarding_session(
    token: str,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Transitions session status to 'submitted' once all validation checks pass.
    Notifies Head of Operations and Area Manager for sign-off.
    """
    try:
        return OnboardingService.submit_session(uow, token)
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


# ============================================================================
# 1.5. DEDICATED CREDIT OFFICER ENDPOINTS (100% Data Isolation)
# ============================================================================

@router.get("/officer/{co_token}", summary="Retrieve isolated Credit Officer workspace")
def get_officer_workspace(
    co_token: str,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Dedicated endpoint for Credit Officers.
    Guarantees 100% data isolation: returns strictly that officer's solidarity groups,
    members, and portfolio balances. Zero visibility into other officers or pooled branch funds.
    """
    try:
        return OnboardingService.get_officer_workspace(uow, co_token)
    except ValueError as e:
        err_msg = str(e)
        if "expired" in err_msg.lower():
            raise HTTPException(status_code=status.HTTP_410_GONE, detail=err_msg)
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=err_msg)


_FORBIDDEN_CO_BF_KEYS = frozenset({
    "am_locked_bf",
    "vault_cash_bf",
    "bank_cash_bf",
    "overdue_bf",
    "misc_savings",
    "misc_savings_bf",
    "laps_savings",
    "laps_savings_bf",
    "co_opening_balances",
    "opening_balance",
})


def _assert_no_co_bf_keys(raw_payload: Dict[str, Any]) -> None:
    if not isinstance(raw_payload, dict):
        return
    present = sorted(k for k in _FORBIDDEN_CO_BF_KEYS if k in raw_payload and raw_payload[k] is not None)
    if present:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Credit Officers cannot set or modify Branch/CO B/F balances ({', '.join(present)}).",
        )


@router.put("/officer/{co_token}/save-draft", summary="Save Credit Officer draft groups and members (CO Token Isolated)")
@router.post("/officer/{co_token}/save-draft", summary="Save Credit Officer draft groups and members (CO Token Isolated)")
def save_officer_draft(
    co_token: str,
    req: SaveOfficerDraftRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Stage 3 isolated CO draft endpoint: scoped strictly by unique co_token (onb_co_...).
    Strictly forbids any Branch or CO Cash B/F mutations (HTTP 403).
    """
    _assert_no_co_bf_keys(req.payload)
    try:
        return OnboardingService.save_officer_draft(uow, co_token, req.payload)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except HTTPException:
        raise
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/officer/{co_token}/upload-excel", summary="Upload and parse Credit Officer Excel template (CO Token Isolated)")
async def upload_officer_excel(
    co_token: str,
    file: UploadFile = File(...),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Stage 3 isolated CO Excel upload: parses strictly the officer's own Groups & Members
    and strips pooled Branch reserves/B/F so COs can never modify Branch or CO Cash B/F.
    """
    if not file.filename.endswith((".xlsx", ".xls")):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid file format. Please upload an Excel workbook (.xlsx)."
        )

    try:
        _, target_officer = OnboardingService.find_session_by_co_token(uow, co_token)
        off_name = target_officer.get("name")
        contents = await file.read()
        parsed_payload = OnboardingService.parse_excel_bytes(contents, uow, scoped_officer=off_name)
        my_groups = [g for g in parsed_payload.get("groups", []) if (g.get("officer_name") or "").strip().lower() == off_name.lower()]
        my_members = [m for m in parsed_payload.get("members", []) if (m.get("officer_name") or "").strip().lower() == off_name.lower()]
        officer_payload = {"groups": my_groups, "members": my_members}
        return OnboardingService.save_officer_draft(uow, co_token, officer_payload)
    except PermissionError as pe:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(pe))
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"Failed to parse Excel file: {str(e)}")


@router.post("/officer/{co_token}/submit", summary="Credit Officer submits roster to Branch Manager")
def submit_officer_roster(
    co_token: str,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Credit Officer submits completed groups and members to the Branch Manager.
    Workspace becomes read-only until Branch Manager unlocks if revision is needed.
    """
    try:
        return OnboardingService.submit_officer_roster(uow, co_token)
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


# ============================================================================
# 1.6. BRANCH MANAGER & SUPERVISOR MANAGEMENT ENDPOINTS
# ============================================================================

@router.post("/session/{token}/officers", summary="Provision a new Credit Officer and generate dedicated link")
def provision_officer(
    token: str,
    req: ProvisionOfficerRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Branch Manager provisions a Credit Officer and generates a dedicated onb_co_... link.
    """
    try:
        return OnboardingService.provision_officer(uow, token, req.model_dump())
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/session/{token}/officers/{officer_id}/unlock", summary="Unlock submitted officer roster for corrections")
def unlock_officer_roster(
    token: str,
    officer_id: str,
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Branch Manager supervisor override to unlock a submitted officer's roster for edits.
    """
    try:
        return OnboardingService.unlock_officer_roster(uow, token, officer_id)
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/session/{token}/bm-submit", summary="Branch Manager confirms totals and submits to Area Manager")
def bm_submit_session(
    token: str,
    req: Optional[BmSubmitRequest] = Body(default=None),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Branch Manager confirms combined officer balances and pooled reserves,
    submitting the package for Area Manager final review and commitment.
    """
    try:
        return OnboardingService.bm_submit_session(
            uow,
            token,
            contact_person=req.contact_person if req else None,
            contact_phone=req.contact_phone if req else None,
        )
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


def _verify_am_onboarding_access(
    uow: SupabaseUnitOfWork,
    current_user: CurrentUser,
    session: Dict[str, Any],
    action_desc: str = "review"
) -> None:
    """
    Enforces strict multi-branch authorization for onboarding review and approval:
    - Admin / Super Admin / Director: authorized across all branches.
    - Area Manager: target branch must fall within assigned supervisory area.
      First resolves the canonical branch identifier from the branches table.
      If the branch already exists in the system, verifies that its branch_id is in current_user.assigned_branch_ids.
      If the branch is brand-new (uncommitted), verifies that its branch_name matches current_user.assigned_branches.
    - Credit Officer / Branch Manager / Other roles: strictly forbidden (HTTP 403).
    """
    if isinstance(session, dict) and "session" in session and isinstance(session["session"], dict):
        session = session["session"]
    norm_role = RBACScopeService.normalize_role(current_user.role)
    if norm_role in ["Admin", "Director"]:
        return

    if norm_role != "Area Manager":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: Role '{current_user.role}' is not authorized to {action_desc} onboarding sessions."
        )

    # Establish canonical branch identifier
    target_branch_id = session.get("branch_id")
    if not target_branch_id and session.get("branch_code"):
        b_res = uow.client.table("branches").select("branch_id").eq("code", session.get("branch_code")).execute()
        if b_res.data:
            target_branch_id = b_res.data[0]["branch_id"]
    if not target_branch_id and session.get("branch_name"):
        b_res = uow.client.table("branches").select("branch_id").eq("name", session.get("branch_name")).execute()
        if b_res.data:
            target_branch_id = b_res.data[0]["branch_id"]

    assigned_ids = getattr(current_user, "assigned_branch_ids", []) or []
    assigned_names = [n.strip().lower() for n in (getattr(current_user, "assigned_branches", []) or []) if n]

    if target_branch_id:
        if target_branch_id in assigned_ids:
            return
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: You are not authorized to {action_desc} onboarding for branch '{session.get('branch_name')}' outside your supervisory area."
        )

    # If branch does not yet exist in branches table (new branch onboarding), verify against assigned_branches name
    session_bname = (session.get("branch_name") or "").strip().lower()
    if session_bname and session_bname in assigned_names:
        return

    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail=f"Forbidden: You are not authorized to {action_desc} onboarding for branch '{session.get('branch_name')}' outside your supervisory area."
    )


@router.get("/session/{token}/am-review", summary="Area Manager pre-flight package inspection")
def am_review_session(
    token: str,
    current_user: CurrentUser = Depends(require_role(["Area Manager", "Admin", "Director", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager pre-flight inspection of complete branch onboarding package.
    Strictly requires an authenticated Area Manager, Admin, or Director with valid branch scope.
    """
    try:
        session_data = OnboardingService.get_session_by_token(uow, token)
        session_record = session_data.get("session") if isinstance(session_data, dict) and "session" in session_data else session_data
        _verify_am_onboarding_access(uow, current_user, session_record, action_desc="review")
        return session_data
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(e))


@router.post("/session/{token}/am-approve", summary="Area Manager commits confirmed branch to live core banking")
def am_approve_session(
    token: str,
    req: ApproveSessionRequest = Body(default=ApproveSessionRequest()),
    current_user: CurrentUser = Depends(require_role(["Area Manager", "Admin", "Director", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager signs off and atomically commits all groups, clients, memberships,
    savings, loans, and schedules to live database tables.
    Strictly requires an authenticated Area Manager, Admin, or Director with valid branch scope.
    """
    session_res = uow.client.table("branch_onboarding_sessions").select("id, branch_id, branch_name, branch_code, status, expires_at").eq("token", token).execute()
    if not session_res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Invalid onboarding link or token not found.")
    session = session_res.data[0]
    _verify_am_onboarding_access(uow, current_user, session, action_desc="approve")

    try:
        co_allocs = [c.model_dump() for c in req.co_opening_balances] if req.co_opening_balances is not None else None
        return OnboardingService.am_approve_session(
            uow=uow,
            branch_token=token,
            approved_by_id=current_user.id,
            approval_notes=req.approval_notes,
            contact_person=req.contact_person,
            contact_phone=req.contact_phone,
            co_opening_balances=co_allocs,
            cutover_date=req.cutover_date,
            approved_by_name=getattr(current_user, "full_name", None) or current_user.username,
        )
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/admin/sessions/create", summary="Generate a new branch onboarding token link")
def create_onboarding_session(
    req: CreateSessionRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Generates a secure onboarding session link for a new branch with optional AM/HO locked Branch B/F."""
    if current_user.role not in ("Admin", "Director", "Super Admin", "Area Manager"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only Admins and Area Managers can generate onboarding links.")

    session = OnboardingService.create_session(
        uow=uow,
        branch_name=req.branch_name,
        branch_code=req.branch_code,
        contact_person=req.contact_person,
        contact_phone=req.contact_phone,
        created_by_id=current_user.id,
        am_locked_bf=req.am_locked_bf.model_dump() if req.am_locked_bf is not None else None,
        created_by_name=getattr(current_user, "full_name", None) or current_user.username,
    )
    return {
        "status": "success",
        "session": session,
        "onboarding_url": f"/#/onboarding?token={session['token']}"
    }


@router.get("/admin/sessions", summary="List all branch onboarding sessions")
def list_onboarding_sessions(
    status_filter: Optional[str] = None,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Lists pending, draft, or approved branch onboarding sessions with B/F lock & officer summaries."""
    if current_user.role not in ("Admin", "Director", "Super Admin", "Area Manager", "Auditor"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access denied.")

    query = uow.client.table("branch_onboarding_sessions").select(
        "id, branch_id, branch_name, branch_code, token, status, contact_person, contact_phone, total_groups, total_members, total_savings, total_active_credit, total_current_balance, expires_at, created_at, submitted_at, approved_at, approval_notes, payload"
    ).order("created_at", desc=True)

    if status_filter:
        query = query.eq("status", status_filter)

    res = query.execute()
    sessions_out: List[Dict[str, Any]] = []
    for row in (res.data or []):
        item = dict(row)
        pl = item.pop("payload", None) or {}
        am_bf = pl.get("am_locked_bf")
        if not isinstance(am_bf, dict):
            am_bf = {
                "vault_cash_bf": 0.0,
                "bank_cash_bf": 0.0,
                "laps_savings_bf": float(pl.get("laps_savings") or 0.0),
                "misc_savings_bf": float(pl.get("misc_savings") or 0.0),
                "overdue_bf": 0.0,
            }
        raw_officers = pl.get("officers") if isinstance(pl.get("officers"), list) else []
        officers_summary = [
            {
                "id": o.get("id") or o.get("officer_id") or "",
                "name": o.get("name") or o.get("officer_name") or "",
                "phone": o.get("phone") or o.get("phone_number") or "",
                "status": o.get("status") or "drafting",
                "is_misc_savings_manager": bool(o.get("is_misc_savings_manager", False)),
            }
            for o in raw_officers
            if isinstance(o, dict) and (o.get("name") or o.get("officer_name"))
        ]
        item["am_locked_bf"] = am_bf
        item["officers"] = officers_summary
        item["co_opening_balances"] = pl.get("co_opening_balances") or []
        sessions_out.append(item)
    return {"sessions": sessions_out}


@router.post("/admin/sessions/{session_id}/approve", summary="Approve and atomically commit branch into core banking")
def approve_onboarding_session(
    session_id: str,
    req: ApproveSessionRequest = Body(default=ApproveSessionRequest()),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Executes atomic migration of all groups, clients, memberships, savings,
    loans, and repayment schedules into live core banking tables.
    """
    if current_user.role not in ("Admin", "Director", "Super Admin", "Area Manager"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Only Admins and Directors can execute final onboarding activation.")

    try:
        co_allocs = [c.model_dump() for c in req.co_opening_balances] if req.co_opening_balances is not None else None
        return OnboardingService.commit_session(
            uow=uow,
            session_id=session_id,
            approved_by_id=current_user.id,
            approval_notes=req.approval_notes,
            contact_person=req.contact_person,
            contact_phone=req.contact_phone,
            co_opening_balances=co_allocs,
            cutover_date=req.cutover_date,
            approved_by_name=getattr(current_user, "full_name", None) or current_user.username,
        )
    except ValueError as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.delete("/admin/sessions/{session_id}", summary="Delete a draft or submitted onboarding session")
def delete_onboarding_session(
    session_id: str,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Permanently deletes a draft or submitted onboarding session.
    Approved sessions cannot be deleted because core banking records have already been committed.
    """
    if current_user.role not in ("Admin", "Director", "Super Admin", "Area Manager"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access denied. Only Admins and Area Managers can delete onboarding sessions."
        )

    try:
        return OnboardingService.delete_session(
            uow=uow,
            session_id=session_id,
            deleted_by_id=current_user.id
        )
    except ValueError as e:
        err_msg = str(e)
        if "not found" in err_msg.lower():
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=err_msg)
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=err_msg)

