"""
api/routes/am/dashboard.py
Area Manager Dashboard & Regional Governance Route Adapter.
Full parity with ICARE Governance Invariants:
1. Strict Account 1000 vault cash integrity.
2. Two-tier End-of-Day (EOD) daily reconciliation sign-off.
3. High-Value Loan Confirmation (> ₦300,000).
4. Inter-Branch Transfer Sign-off.
5. Branch Supervisory Drill-down and Read-Only Handover Download Suite.
"""
from typing import Optional, List, Dict, Any
from datetime import date, datetime
from fastapi import APIRouter, Depends, Header, Query, HTTPException, status
from fastapi.responses import StreamingResponse

from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, require_role, check_branch_access
from models.user import CurrentUser
from services.area_manager_service import AreaManagerService
from services.loan_service import LoanService
from services.client_service import ClientService
from api.schemas.am_dashboard import (
    AmDashboardResponse,
    RegionalSummary,
    BranchPerformanceItem,
    AreaApprovalsHub,
    PendingHighValueLoanItem,
    PendingBranchTransferItem,
    PendingBranchEodItem,
    PendingBranchReversalItem,
    PendingBranchWithdrawalItem,
    BranchHandoverSummary,
    ConfirmBranchEodRequest,
    RejectBranchEodRequest,
    ConfirmAreaClosureRequest,
    ApproveLoanRequest,
    RejectLoanRequest,
    SignOffTransferRequest,
    RejectTransferRequest,
    ApproveBranchReversalRequest,
    RejectBranchReversalRequest,
    ApproveBranchWithdrawalRequest,
    RejectBranchWithdrawalRequest,
    AmActionResponse,
    OfficerProductivityItem,
    BranchOfficerProductivityResponse
)

router = APIRouter(prefix="/api/v1/am", tags=["Area Manager Dashboard & Governance"])


def _check_am_permissions(current_user: CurrentUser):
    role = (current_user.role or "").strip().lower()
    if role not in ["am", "area manager", "admin", "super admin", "director"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: Area Manager or Executive privileges required."
        )


def _check_am_write_permissions(current_user: CurrentUser):
    role = (current_user.role or "").strip().lower()
    if role not in ["am", "area manager", "admin", "super admin"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: Area Manager write privileges required."
        )


@router.get("/dashboard", response_model=AmDashboardResponse)
def get_am_dashboard(
    business_date: Optional[str] = Query(None, description="ISO format operational date (YYYY-MM-DD)"),
    target_date: Optional[str] = Query(None, description="Alias for business_date (YYYY-MM-DD)"),
    start_date: Optional[str] = Query(None, description="Period start date (YYYY-MM-DD)"),
    end_date: Optional[str] = Query(None, description="Period end date (YYYY-MM-DD)"),
    period: str = Query("today", pattern="^(today|month|ytd)$", description="KPI window: today, month, or ytd"),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None, ge=1, le=12),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns the comprehensive Area Manager dashboard:
    1. Regional Executive Summary & period-synced KPIs (no salary bonus targets).
    2. Branch Comparative Performance Matrix with Vault + Bank cash and growth.
    3. Area Approvals Hub (High-value loans, transfers, EODs, withdrawals, reversals).
    """
    _check_am_permissions(current_user)

    target_d = date.today()
    effective_date_str = business_date or target_date
    if effective_date_str:
        try:
            target_d = date.fromisoformat(effective_date_str[:10])
        except Exception:
            target_d = date.today()

    s_d = None
    e_d = None
    if start_date:
        try: s_d = date.fromisoformat(start_date)
        except Exception: pass
    if end_date:
        try: e_d = date.fromisoformat(end_date)
        except Exception: pass

    try:
        from services.institution_performance_service import InstitutionPerformanceService

        reg_dict = AreaManagerService.get_regional_summary(uow, current_user.id, target_d)
        perf_list = AreaManagerService.get_branch_performance_matrix(
            uow, current_user.id, target_date=target_d, start_date=s_d, end_date=e_d
        )
        appr_dict = AreaManagerService.get_pending_area_approvals(uow, current_user.id, target_d)

        # Enrich with period-synced metrics (Today | Month | YTD) scoped strictly to assigned branches
        p_win = InstitutionPerformanceService.resolve_period_window(
            period=period,
            year=year,
            month=month,
            business_date=target_d.isoformat(),
        )
        assigned_bids = {str(b.get("branch_id") or "") for b in perf_list if b.get("branch_id")}
        b_perf_by_id: Dict[str, Dict[str, Any]] = {}
        try:
            b_rank_res = InstitutionPerformanceService.get_branch_performance_rankings(
                uow,
                year=p_win["year"],
                month=p_win["month"],
                period=p_win["period"],
                business_date=target_d.isoformat(),
            )
            for br in (b_rank_res.get("rankings") or []):
                bid = str(br.get("branch_id") or "")
                if bid and (not assigned_bids or bid in assigned_bids):
                    b_perf_by_id[bid] = br
        except Exception:
            b_perf_by_id = {}

        disb_period = 0.0
        disb_cnt_period = 0
        disb_today = 0.0
        disb_month = 0.0
        disb_ytd = 0.0
        exp_period = 0.0
        col_period = 0.0
        new_period = 0
        closed_period = 0
        net_sav_mov = 0.0
        assets_val = 0.0
        assets_units = 0
        bank_total = 0.0

        for b in perf_list:
            bid = str(b.get("branch_id") or "")
            br = b_perf_by_id.get(bid)
            if br:
                b_bank = round(float(br.get("bank_cash") or 0.0), 2)
                b_vault = round(float(b.get("vault_cash_acct_1000") or br.get("vault_cash") or 0.0), 2)
                b["bank_balance"] = b_bank
                b["total_liquid_cash"] = round(b_vault + b_bank, 2)
                b["disbursed_period"] = round(float(br.get("disb_principal") or 0.0), 2)
                b["new_clients_period"] = int(br.get("new_members_registered") or 0)
                b["closed_clients_period"] = int(br.get("closed_members") or 0)
                b["net_client_growth_period"] = int(br.get("net_member_growth") or 0)
                b["net_savings_balance"] = round(float(br.get("net_savings_balance") or 0.0), 2)
                b["net_savings_movement_period"] = round(float(br.get("period_net_savings") or 0.0), 2)
                b["asset_sales_value_period"] = round(float(br.get("assets_sold_value") or 0.0), 2)
                b["asset_sales_units_period"] = int(br.get("assets_sold_units") or 0)

                disb_period += b["disbursed_period"]
                disb_cnt_period += int(br.get("disb_count") or 0)
                disb_today += float(br.get("disbursed_today") or 0.0)
                disb_month += float(br.get("disbursed_month") or 0.0)
                disb_ytd += float(br.get("disbursed_ytd") or 0.0)
                exp_period += float(br.get("expected_repayment") or 0.0)
                col_period += float(br.get("collected_amount") or 0.0)
                new_period += b["new_clients_period"]
                closed_period += b["closed_clients_period"]
                net_sav_mov += b["net_savings_movement_period"]
                assets_val += b["asset_sales_value_period"]
                assets_units += b["asset_sales_units_period"]
                bank_total += b_bank
            else:
                b["total_liquid_cash"] = round(float(b.get("vault_cash_acct_1000") or 0.0), 2)

        reg_dict["period"] = p_win["period"]
        reg_dict["period_label"] = p_win["label"]
        reg_dict["disbursed_period"] = round(disb_period, 2)
        reg_dict["disbursed_count_period"] = disb_cnt_period
        reg_dict["disbursed_today"] = round(disb_today, 2)
        reg_dict["disbursed_month"] = round(disb_month, 2)
        reg_dict["disbursed_ytd"] = round(disb_ytd, 2)
        reg_dict["expected_period"] = round(exp_period, 2)
        reg_dict["collected_period"] = round(col_period, 2)
        reg_dict["collection_rate_pct"] = round((col_period / exp_period * 100.0), 1) if exp_period > 0 else 0.0
        reg_dict["new_clients_period"] = new_period
        reg_dict["closed_clients_period"] = closed_period
        reg_dict["net_client_growth_period"] = new_period - closed_period
        reg_dict["net_savings_movement_period"] = round(net_sav_mov, 2)
        reg_dict["asset_sales_value_period"] = round(assets_val, 2)
        reg_dict["asset_sales_units_period"] = assets_units
        reg_dict["bank_balance_total"] = round(bank_total, 2)

        regional_summary = RegionalSummary(**reg_dict)
        branch_performance = [BranchPerformanceItem(**b) for b in perf_list]
        approvals_hub = AreaApprovalsHub(
            pending_high_value_loans=[PendingHighValueLoanItem(**l) for l in appr_dict["pending_high_value_loans"]],
            pending_branch_transfers=[PendingBranchTransferItem(**t) for t in appr_dict["pending_branch_transfers"]],
            pending_branch_eods=[PendingBranchEodItem(**e) for e in appr_dict["pending_branch_eods"]],
            pending_branch_reversals=[PendingBranchReversalItem(**r) for r in appr_dict.get("pending_branch_reversals", [])],
            pending_branch_withdrawals=[PendingBranchWithdrawalItem(**w) for w in appr_dict.get("pending_branch_withdrawals", [])],
            can_lock_area=appr_dict.get("can_lock_area", False)
        )

        return AmDashboardResponse(
            regional_summary=regional_summary,
            branch_performance=branch_performance,
            approvals_hub=approvals_hub
        )
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to load Area Manager dashboard: {str(e)}"
        )


@router.get("/rankings")
def get_am_area_rankings(
    period: str = Query("today", pattern="^(today|month|ytd)$"),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None, ge=1, le=12),
    business_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Area-scoped Branch & Credit Officer peer rankings (zero salary bonus targets)."""
    _check_am_permissions(current_user)
    return AreaManagerService.get_area_period_rankings(
        uow,
        current_user.id,
        period=period,
        year=year,
        month=month,
        business_date=business_date,
    )


@router.get("/branch-officer-productivity/{branch_id}", response_model=BranchOfficerProductivityResponse)
def get_branch_officer_productivity(
    branch_id: str,
    start_date: Optional[str] = Query(None, description="Start date (YYYY-MM-DD)"),
    end_date: Optional[str] = Query(None, description="End date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Retrieves officer productivity metrics for Credit Officers within an assigned branch.
    """
    _check_am_permissions(current_user)

    s_d = None
    e_d = None
    if start_date:
        try: s_d = date.fromisoformat(start_date)
        except Exception: pass
    if end_date:
        try: e_d = date.fromisoformat(end_date)
        except Exception: pass

    try:
        data = AreaManagerService.get_branch_officer_productivity(
            uow, current_user.id, branch_id, start_date=s_d, end_date=e_d
        )
        return BranchOfficerProductivityResponse(**data)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(ve))
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to fetch branch officer productivity: {str(e)}"
        )


@router.get("/approvals", response_model=AreaApprovalsHub)
def get_am_approvals_hub(
    business_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns all pending Area-level approvals.
    """
    _check_am_permissions(current_user)
    target_d = date.today()
    if business_date:
        try:
            target_d = date.fromisoformat(business_date)
        except Exception:
            pass

    try:
        appr_dict = AreaManagerService.get_pending_area_approvals(uow, current_user.id, target_d)
        return AreaApprovalsHub(
            pending_high_value_loans=[PendingHighValueLoanItem(**l) for l in appr_dict["pending_high_value_loans"]],
            pending_branch_transfers=[PendingBranchTransferItem(**t) for t in appr_dict["pending_branch_transfers"]],
            pending_branch_eods=[PendingBranchEodItem(**e) for e in appr_dict["pending_branch_eods"]],
            pending_branch_reversals=[PendingBranchReversalItem(**r) for r in appr_dict.get("pending_branch_reversals", [])],
            pending_branch_withdrawals=[PendingBranchWithdrawalItem(**w) for w in appr_dict.get("pending_branch_withdrawals", [])],
            can_lock_area=appr_dict.get("can_lock_area", False)
        )
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to load Area approvals: {str(e)}"
        )


@router.post("/confirm-branch-eod", response_model=AmActionResponse)
def confirm_branch_eod(
    payload: ConfirmBranchEodRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager confirms an individual branch's EOD daily reconciliation.
    """
    _check_am_write_permissions(current_user)
    try:
        closure_d = date.fromisoformat(payload.closure_date)
        res = AreaManagerService.confirm_branch_eod(
            uow=uow,
            am_user_id=current_user.id,
            branch_id=payload.branch_id,
            closure_date=closure_d,
            notes=payload.notes
        )
        return AmActionResponse(
            success=True,
            message=res["message"],
            details=res
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/reject-branch-eod", response_model=AmActionResponse)
def reject_branch_eod(
    payload: RejectBranchEodRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager returns an individual branch's EOD submission to Branch Manager with notes for correction.
    """
    _check_am_write_permissions(current_user)
    try:
        closure_d = date.fromisoformat(payload.closure_date)
        res = AreaManagerService.reject_branch_eod(
            uow=uow,
            am_user_id=current_user.id,
            branch_id=payload.branch_id,
            closure_date=closure_d,
            reason=payload.reason
        )
        return AmActionResponse(
            success=True,
            message=res["message"],
            details=res
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/confirm-area-closure", response_model=AmActionResponse)
def confirm_area_closure(
    payload: ConfirmAreaClosureRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager locks and seals daily operations for the entire Area once all branches are confirmed.
    """
    _check_am_write_permissions(current_user)
    try:
        closure_d = date.fromisoformat(payload.closure_date)
        res = AreaManagerService.confirm_area_closure(
            uow=uow,
            am_user_id=current_user.id,
            area_name=payload.area_name,
            closure_date=closure_d
        )
        return AmActionResponse(
            success=True,
            message=res["message"],
            details=res
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/approve-loan", response_model=AmActionResponse)
def approve_high_value_loan(
    payload: ApproveLoanRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager approves an escalated or high-value loan (> ₦300,000).
    """
    _check_am_permissions(current_user)
    res_l = uow.client.table("loans").select("branch_id, loan_amount").eq("loan_id", payload.loan_id).execute()
    if not res_l.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Loan not found.")
    loan_row = res_l.data[0]
    check_branch_access(current_user, loan_row.get("branch_id"), "approve high-value loans")

    try:
        d_date = date.fromisoformat(payload.disbursement_date)
        res = LoanService.approve_and_disburse_loan(
            uow=uow,
            loan_id=payload.loan_id,
            approved_by=current_user.username,
            disbursement_date=d_date
        )
        return AmActionResponse(
            success=True,
            message=f"High-Value Loan #{payload.loan_id[:8]} confirmed and disbursed for {d_date.isoformat()}."
        )
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/reject-loan", response_model=AmActionResponse)
def reject_high_value_loan(
    payload: RejectLoanRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager rejects an escalated loan.
    """
    _check_am_permissions(current_user)
    res_l = uow.client.table("loans").select("branch_id").eq("loan_id", payload.loan_id).execute()
    if not res_l.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Loan not found.")
    check_branch_access(current_user, res_l.data[0].get("branch_id"), "reject high-value loans")

    try:
        LoanService.reject_loan(
            uow=uow,
            loan_id=payload.loan_id,
            rejected_by=current_user.username,
            reason=payload.reason or "Rejected by Area Manager"
        )
        return AmActionResponse(
            success=True,
            message=f"Loan #{payload.loan_id[:8]} rejected by Area Manager."
        )
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/sign-off-transfer", response_model=AmActionResponse)
def sign_off_client_transfer(
    payload: SignOffTransferRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager signs off on an inter-branch client transfer.
    Transitions status to PENDING_RECEIVING_BM so the destination Branch Manager
    can accept and assign a local Credit Officer and Solidarity Group.
    """
    _check_am_permissions(current_user)
    res_t = uow.client.table("client_transfers").select("transfer_id, client_id, from_branch_id, to_branch_id").eq("transfer_id", payload.transfer_id).execute()
    if not res_t.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Transfer request not found.")
    t_row = res_t.data[0]
    check_branch_access(current_user, t_row.get("from_branch_id") or t_row.get("to_branch_id"), "sign off client transfer")

    try:
        now_iso = datetime.now().isoformat()
        user_uuid = current_user.id if current_user.id else None

        uow.client.table("client_transfers").update({
            "status": "PENDING_RECEIVING_BM",
            "approved_by": user_uuid,
            "approved_at": now_iso,
            "notes": payload.notes or f"Signed off by AM {current_user.username}"
        }).eq("transfer_id", payload.transfer_id).execute()

        # Audit Log
        uow.client.table("audit_logs").insert({
            "action": "CLIENT_TRANSFER_AM_APPROVED",
            "entity": "client_transfers",
            "entity_id": payload.transfer_id,
            "user_id": user_uuid,
            "details": f"Area Manager {current_user.username} approved inter-branch transfer #{payload.transfer_id[:8]} (Awaiting Receiving BM Assignment)"
        }).execute()

        return AmActionResponse(
            success=True,
            message="Inter-branch transfer approved by Area Manager and forwarded to destination branch."
        )
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/reject-transfer", response_model=AmActionResponse)
def reject_client_transfer(
    payload: RejectTransferRequest,
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager rejects an inter-branch client transfer.
    """
    _check_am_permissions(current_user)
    try:
        now_iso = datetime.now().isoformat()
        user_uuid = current_user.id if current_user.id else None

        res_t = uow.client.table("client_transfers").select("transfer_id, client_id, from_branch_id, to_branch_id").eq("transfer_id", payload.transfer_id).execute()
        if not res_t.data:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Transfer request not found.")
        t_row = res_t.data[0]
        check_branch_access(current_user, t_row.get("from_branch_id") or t_row.get("to_branch_id"), "reject client transfer")

        uow.client.table("client_transfers").update({
            "status": "REJECTED",
            "rejected_by": user_uuid,
            "rejected_at": now_iso,
            "rejection_reason": payload.reason,
            "notes": payload.reason
        }).eq("transfer_id", payload.transfer_id).execute()

        uow.client.table("audit_logs").insert({
            "action": "CLIENT_TRANSFER_AM_REJECTED",
            "entity": "client_transfers",
            "entity_id": payload.transfer_id,
            "user_id": user_uuid,
            "details": f"Area Manager {current_user.username} rejected inter-branch transfer #{payload.transfer_id[:8]}. Reason: {payload.reason}"
        }).execute()

        return AmActionResponse(
            success=True,
            message=f"Inter-branch transfer #{payload.transfer_id[:8]} rejected."
        )
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.get("/branch-handover/{branch_id}", response_model=BranchHandoverSummary)
def get_branch_handover(
    branch_id: str,
    business_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns available reports and handover summary for a supervised branch in read-only mode.
    """
    _check_am_permissions(current_user)
    target_d = date.today()
    if business_date:
        try:
            target_d = date.fromisoformat(business_date)
        except Exception:
            pass

    try:
        res = AreaManagerService.get_branch_handover_summary(uow, current_user.id, branch_id, target_d)
        return BranchHandoverSummary(**res)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.get("/branch-inspection/{branch_id}")
def get_branch_inspection(
    branch_id: str,
    business_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns full supervisory drill-down details for an individual branch (equivalent to BM console).
    """
    _check_am_permissions(current_user)
    target_d = date.today()
    if business_date:
        try:
            target_d = date.fromisoformat(business_date)
        except Exception:
            pass

    try:
        return AreaManagerService.get_branch_inspection_data(uow, current_user.id, branch_id, target_d)
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/approve-branch-reversal", response_model=AmActionResponse)
def approve_branch_reversal(
    payload: ApproveBranchReversalRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager signs off on a branch-level correction / treasury reversal (BR-ERR-001).
    """
    from services.idempotency_service import IdempotencyService
    _check_am_permissions(current_user)
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "action": "approve_branch_reversal"}
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="am_treasury_approve_reversal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=current_user.branch_id,
        response_model=AmActionResponse,
        handler_fn=lambda: AmActionResponse(
            success=True,
            message=(res := AreaManagerService.approve_branch_reversal(
                uow=uow,
                am_user_id=current_user.id,
                request_id=payload.request_id
            ))["message"],
            details=res,
        ),
    )


@router.post("/reject-branch-reversal", response_model=AmActionResponse)
def reject_branch_reversal(
    payload: RejectBranchReversalRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager rejects a branch-level correction / treasury reversal.
    """
    from services.idempotency_service import IdempotencyService
    _check_am_write_permissions(current_user)
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "reason": payload.reason, "action": "reject_branch_reversal"}
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="am_treasury_reject_reversal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=current_user.branch_id,
        response_model=AmActionResponse,
        handler_fn=lambda: AmActionResponse(
            success=True,
            message=(res := AreaManagerService.reject_branch_reversal(
                uow=uow,
                am_user_id=current_user.id,
                request_id=payload.request_id,
                reason=payload.reason
            ))["message"],
            details=res,
        ),
    )


@router.post("/approve-branch-withdrawal", response_model=AmActionResponse)
def approve_branch_withdrawal(
    payload: ApproveBranchWithdrawalRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager approves a manual branch-level bank withdrawal request and posts CR 1050 atomically.
    """
    from services.idempotency_service import IdempotencyService
    _check_am_write_permissions(current_user)
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "notes": payload.notes, "action": "approve_branch_withdrawal"}
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="am_treasury_approve_withdrawal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=current_user.branch_id,
        response_model=AmActionResponse,
        handler_fn=lambda: AmActionResponse(
            success=True,
            message=(res := AreaManagerService.approve_branch_withdrawal(
                uow=uow,
                am_user_id=current_user.id,
                request_id=payload.request_id,
                notes=payload.notes,
                idempotency_key=idem_key,
            ))["message"],
            details=res,
        ),
    )


@router.post("/reject-branch-withdrawal", response_model=AmActionResponse)
def reject_branch_withdrawal(
    payload: RejectBranchWithdrawalRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Area Manager rejects a manual branch-level bank withdrawal request.
    """
    from services.idempotency_service import IdempotencyService
    _check_am_write_permissions(current_user)
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "reason": payload.reason, "action": "reject_branch_withdrawal"}
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="am_treasury_reject_withdrawal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=current_user.branch_id,
        response_model=AmActionResponse,
        handler_fn=lambda: AmActionResponse(
            success=True,
            message=(res := AreaManagerService.reject_branch_withdrawal(
                uow=uow,
                am_user_id=current_user.id,
                request_id=payload.request_id,
                reason=payload.reason,
            ))["message"],
            details=res,
        ),
    )


@router.get("/reports/excel")
def download_area_excel_workbook(
    business_date: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["AM", "Area Manager", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Downloads multi-tab regional Excel workbook for Area 1.
    """
    _check_am_permissions(current_user)
    target_d = date.today()
    if business_date:
        try:
            target_d = date.fromisoformat(business_date)
        except Exception:
            pass

    try:
        stream = AreaManagerService.generate_area_excel_workbook(uow, current_user.id, target_d)
        filename = f"Area_1_Regional_Report_{target_d.isoformat()}.xlsx"
        return StreamingResponse(
            stream,
            media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            headers={"Content-Disposition": f'attachment; filename="{filename}"'}
        )
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to generate Area Excel workbook: {str(e)}"
        )
