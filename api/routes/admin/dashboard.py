"""
api/routes/admin/dashboard.py
Global Administrator Dashboard, Approvals Clearinghouse & Performance Engine.
Strict Zero-Emoji Governance & Corporate Banking Abstraction.
"""
from collections import defaultdict
from datetime import date, timedelta
import time
from typing import Optional, List, Dict, Any
from fastapi import APIRouter, Depends, Query, HTTPException, status
from pydantic import BaseModel, Field

from api.dependencies import get_uow, require_role
from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.business_date_service import BusinessDateService
from services.circuit_breaker import get_circuit_breaker
from services.correction_service import CorrectionService
from services.institution_performance_service import InstitutionPerformanceService
from services.loan_service import LoanService
from services.metrics_service import get_metrics_service
from services.overdue_metrics_service import OverdueMetricsService


router = APIRouter(prefix="/api/v1/admin/dashboard", tags=["Global Administrator Dashboard"])


class AdminReversalApprovalRequest(BaseModel):
    request_id: str = Field(..., description="UUID of correction_requests record")
    action: str = Field("APPROVE", description="APPROVE or REJECT")
    notes: Optional[str] = None


class AdminLoanApprovalRequest(BaseModel):
    loan_id: str = Field(..., description="UUID of loan application")
    action: str = Field("APPROVE", description="APPROVE or REJECT")
    disbursement_date: Optional[str] = None
    notes: Optional[str] = None


class AdminActionResponse(BaseModel):
    success: bool
    message: str


@router.get("/operations")
def get_admin_operations(
    business_date: Optional[str] = Query(None, description="ISO format operational date (YYYY-MM-DD)"),
    period: str = Query("today", pattern="^(today|month|ytd)$", description="Operational window: today, month, or ytd"),
    year: Optional[int] = Query(None, description="Target year for month or ytd view"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Target month (1-12) for month view"),
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN", "Director", "Auditor", "Account Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Returns period-aware operational pulse for Global Admin & Director across Today, Monthly, and YTD:
    - Expected Repayment vs Actual Collections & Overdues (institution + per-branch)
    - Net Savings Movements (Individual + Group + Misc, excluding LAPS)
    - Disbursements & Monthly Bonus Target Pulse (₦20M Branch / ₦5M CO)
    - New Member Registrations vs Closed Members
    - Total Active Loans & Open Loan Book
    - Primary Vault Cash & Bank Reserve + Multi-Branch Operational Status Matrix
    """
    p_win = InstitutionPerformanceService.resolve_period_window(
        period=period,
        year=year,
        month=month,
        business_date=business_date,
    )
    target_date: date = p_win["ref_date"]
    p_date_str = target_date.isoformat()
    s_date = p_win["start_str"]
    e_date = p_win["end_str"]

    perf = InstitutionPerformanceService.compute_institution_performance(
        uow,
        year=p_win["year"],
        month=p_win["month"],
        period=p_win["period"],
        business_date=p_date_str,
    )
    b_perf = perf.get("branch_performance") or {}
    o_perf = perf.get("officer_performance") or {}
    b_rankings: List[Dict[str, Any]] = b_perf.get("rankings") or []
    b_summary: Dict[str, Any] = b_perf.get("summary") or {}
    targets: Dict[str, Any] = perf.get("targets") or {}

    # Period Savings Inflows & Withdrawals (Individual + Group + Misc only per BR-SAV-001)
    period_savings_deposit = 0.0
    period_savings_withdrawal = 0.0
    try:
        for tbl in ("individual_savings", "group_savings", "internal_savings"):
            q_s = (
                uow.client.table(tbl)
                .select("deposit_amount, withdrawal_amount, posting_date")
                .gte("posting_date", s_date)
                .lte("posting_date", e_date)
            )
            for row in fetch_all_paginated(q_s):
                period_savings_deposit += float(row.get("deposit_amount") or 0.0)
                period_savings_withdrawal += float(row.get("withdrawal_amount") or 0.0)
    except Exception:
        pass
    period_net_savings = round(period_savings_deposit - period_savings_withdrawal, 2)

    # Working Day Verification (BR-DATE-001, BR-DATE-004)
    try:
        sys_closures = BusinessDateService.get_branch_closures(uow, None)
        is_working_day, status_reason = BusinessDateService.is_working_day(target_date, custom_closures=sys_closures)
    except Exception:
        is_working_day, status_reason = True, "Standard operational day"

    try:
        next_working_day = BusinessDateService.get_next_working_day(
            target_date if is_working_day else target_date + timedelta(days=1)
        ).isoformat()
    except Exception:
        next_working_day = (target_date + timedelta(days=1)).isoformat()

    # Branch Operational Status Matrix (Accurately handles Weekends, Holidays, Closures & EOD)
    eod_by_branch: Dict[str, str] = {}
    mc_by_branch: Dict[str, str] = {}
    try:
        res_eod = uow.client.table("area_eod_confirmations").select("branch_id, status").eq("closure_date", p_date_str).execute()
        for row in (res_eod.data or []):
            bid = str(row.get("branch_id") or "")
            if bid:
                eod_by_branch[bid] = str(row.get("status") or "").upper()
    except Exception:
        pass
    try:
        res_mc = uow.client.table("master_cashbook").select("branch_id, status").eq("date", p_date_str).execute()
        for row in (res_mc.data or []):
            bid = str(row.get("branch_id") or "")
            if bid:
                mc_by_branch[bid] = str(row.get("status") or "").upper()
    except Exception:
        pass

    branch_statuses: List[Dict[str, Any]] = []
    branch_name_lookup: Dict[str, str] = {}
    for b in b_rankings:
        bid = str(b.get("branch_id") or "")
        bname = str(b.get("branch_name") or "Branch")
        branch_name_lookup[bid] = bname

        op_state = "OPEN"
        try:
            closures_b = BusinessDateService.get_branch_closures(uow, bid)
            b_work, b_reason = BusinessDateService.is_working_day(target_date, custom_closures=closures_b)
        except Exception:
            b_work, b_reason = is_working_day, status_reason

        if not b_work:
            r_low = str(b_reason or "").lower()
            if "weekend" in r_low or "saturday" in r_low or "sunday" in r_low:
                op_state = "WEEKEND"
            elif "holiday" in r_low:
                op_state = "HOLIDAY"
            else:
                op_state = "CLOSED"
        else:
            eod_st = eod_by_branch.get(bid, "")
            mc_st = mc_by_branch.get(bid, "")
            if eod_st in ("CONFIRMED", "CLOSED", "BRANCH_CONFIRMED", "AREA_LOCKED"):
                op_state = "CLOSED"
            elif eod_st in ("PENDING", "READY_FOR_REVIEW") or mc_st in ("CLOSED", "VERIFIED"):
                op_state = "EOD_PENDING"

        branch_statuses.append({
            "branch_id": bid,
            "branch_name": bname,
            "branch_code": b.get("branch_code") or bname[:3].upper(),
            "area_name": b.get("area_name") or "Assigned Region",
            "manager_name": b.get("bm_name") or "Unassigned",
            "operational_status": op_state,
            "vault_cash": float(b.get("vault_cash") or 0.0),
            "bank_cash": float(b.get("bank_cash") or 0.0),
            "today_collected": float(b.get("collected_amount") or 0.0),
            "expected_repayment": float(b.get("expected_repayment") or 0.0),
            "period_overdue": float(b.get("period_new_overdues") or 0.0),
            "overdue_amount": float(b.get("overdue_amount") or 0.0),
            "overdue_recovered": float(b.get("overdue_recovered") or 0.0),
            "disb_principal": float(b.get("disb_principal") or 0.0),
            "disb_count": int(b.get("disb_count") or 0),
            "disbursement_target": float(b.get("disbursement_target") or 0.0),
            "target_achievement_pct": float(b.get("target_achievement_pct") or 0.0),
            "bonus_qualified": bool(b.get("bonus_qualified")),
            "period_net_savings": float(b.get("period_net_savings") or 0.0),
            "net_savings_balance": float(b.get("net_savings_balance") or 0.0),
            "new_members_registered": int(b.get("new_members_registered") or 0),
            "closed_members": int(b.get("closed_members") or 0),
            "net_member_growth": int(b.get("net_member_growth") or 0),
            "active_loans_count": int(b.get("active_loans_count") or 0),
            "defaulters_count": int(b.get("defaulters_count") or 0),
            "is_head_office": False,
        })

    # Action Center Queues (All Pending Reversals & All Pending Loans for full visibility)
    if not branch_name_lookup:
        try:
            for br in (uow.client.table("branches").select("branch_id, name, code, is_operational").execute().data or []):
                if is_operational_branch_row(br):
                    branch_name_lookup[str(br.get("branch_id"))] = br.get("name") or "Branch"
        except Exception:
            pass

    pending_reversals = []
    try:
        q_rev = (
            uow.client.table("correction_requests")
            .select("id, branch_id, record_type, record_id, reason, requested_by, created_at, status")
            .eq("status", "Pending")
            .order("created_at", desc=False)
        )
        for rv in fetch_all_paginated(q_rev):
            pending_reversals.append({
                "request_id": str(rv.get("id")),
                "branch_name": branch_name_lookup.get(str(rv.get("branch_id")), "Branch"),
                "record_type": rv.get("record_type"),
                "record_id": str(rv.get("record_id")),
                "reason": rv.get("reason"),
                "requested_by": rv.get("requested_by"),
                "created_at": str(rv.get("created_at") or "")[:19],
            })
    except Exception:
        pass

    pending_loans = []
    try:
        q_hl = (
            uow.client.table("loans")
            .select("loan_id, client_id, branch_id, loan_amount, active_credit, product_category, created_at, status, is_deleted")
            .in_("status", ["PENDING", "Pending", "AWAITING_APPROVAL"])
            .order("loan_amount", desc=True)
        )
        for hl in fetch_all_paginated(q_hl):
            if hl.get("is_deleted"):
                continue
            pending_loans.append({
                "loan_id": str(hl.get("loan_id")),
                "branch_name": branch_name_lookup.get(str(hl.get("branch_id")), "Branch"),
                "loan_amount": float(hl.get("loan_amount") or 0.0),
                "active_credit": float(hl.get("active_credit") or 0.0),
                "product_category": hl.get("product_category") or "Finance",
                "created_at": str(hl.get("created_at") or "")[:19],
            })
    except Exception:
        pass

    vault_cash_total = round(sum(float(b.get("vault_cash") or 0.0) for b in b_rankings), 2)
    bank_cash_total = round(sum(float(b.get("bank_cash") or 0.0) for b in b_rankings), 2)
    total_collections = round(float(b_summary.get("total_collected") or 0.0), 2)
    total_expected = round(float(b_summary.get("total_expected_repayment") or 0.0), 2)
    total_period_overdue = round(sum(float(b.get("period_new_overdues") or 0.0) for b in b_rankings), 2)
    total_disbursements = round(float(b_summary.get("total_disbursed_ytd") or 0.0), 2)
    disb_count = int(b_summary.get("total_disbursed_count") or 0)
    total_registered_clients = int(b_summary.get("total_registered_clients") or 0)
    total_active_portfolio = round(float(b_summary.get("total_active_credit") or 0.0), 2)
    total_open_remaining = round(float(b_summary.get("total_open_remaining_balance") or 0.0), 2)
    total_active_loans = int(b_summary.get("total_active_loans") or 0)
    total_defaulter_loans = sum(int(b.get("defaulters_count") or 0) for b in b_rankings)
    total_overdue_exposure = round(float(b_summary.get("total_overdue") or 0.0), 2)
    total_overdue_recovered = round(float(b_summary.get("total_overdue_recovered_ytd") or 0.0), 2)
    new_members_reg = int(b_summary.get("total_new_members_registered") or 0)
    closed_members = int(b_summary.get("total_closed_members") or 0)
    net_member_growth = int(b_summary.get("total_net_member_growth") or 0)

    total_sched_due = sum(float(b.get("expected_repayment") or 0.0) for b in b_rankings)
    total_sched_paid_weighted = sum((float(b.get("expected_repayment") or 0.0) * float(b.get("compliance_pct") or 0.0) / 100.0) for b in b_rankings)
    collection_compliance_pct = round((total_sched_paid_weighted / total_sched_due * 100.0), 1) if total_sched_due > 0 else 0.0

    # Working Week Financial Activity
    try:
        financial_activity_week = InstitutionPerformanceService.get_working_days_financial_activity(uow, target_date)
    except Exception:
        financial_activity_week = []

    branch_performance_summary = []
    max_b_vol = max([float(b.get("today_collected") or 0.0) for b in branch_statuses] or [0.0])
    for b in branch_statuses:
        vol = float(b.get("today_collected") or 0.0)
        rel_pct = round((vol / max_b_vol), 2) if max_b_vol > 0 else 0.0
        branch_performance_summary.append({
            "branch_id": str(b.get("branch_id") or ""),
            "branch_name": str(b.get("branch_name") or "Branch"),
            "area_name": str(b.get("area_name") or "Assigned Region"),
            "volume": vol,
            "relative_pct": rel_pct,
            "vault_cash": float(b.get("vault_cash") or 0.0),
            "bank_cash": float(b.get("bank_cash") or 0.0),
            "expected_repayment": float(b.get("expected_repayment") or 0.0),
            "period_overdue": float(b.get("period_overdue") or 0.0),
            "overdue_amount": float(b.get("overdue_amount") or 0.0),
            "overdue_recovered": float(b.get("overdue_recovered") or 0.0),
            "disb_principal": float(b.get("disb_principal") or 0.0),
            "disbursement_target": float(b.get("disbursement_target") or 0.0),
            "target_achievement_pct": float(b.get("target_achievement_pct") or 0.0),
            "bonus_qualified": bool(b.get("bonus_qualified")),
            "period_net_savings": float(b.get("period_net_savings") or 0.0),
            "new_members_registered": int(b.get("new_members_registered") or 0),
            "closed_members": int(b.get("closed_members") or 0),
            "net_member_growth": int(b.get("net_member_growth") or 0),
            "active_loans_count": int(b.get("active_loans_count") or 0),
            "manager_name": str(b.get("manager_name") or "Unassigned"),
            "status": str(b.get("operational_status") or "OPEN"),
            "is_head_office": False,
        })

    return {
        "business_date": p_date_str,
        "period": p_win["period"],
        "period_meta": perf.get("period_meta"),
        "business_date_status": {
            "is_working_day": is_working_day,
            "status_reason": status_reason,
            "next_working_day": next_working_day,
        },
        "overview": {
            "total_clients_count": total_registered_clients,
            "total_clients_display": f"{total_registered_clients:,}",
            "active_branches_count": len(branch_statuses),
            "total_portfolio": total_active_portfolio,
            "open_remaining_balance": total_open_remaining,
            "active_loans_count": total_active_loans,
            "defaulter_loans_count": total_defaulter_loans,
            "open_loans_count": total_active_loans + total_defaulter_loans,
            "today_collections": total_collections,
            "expected_repayment": total_expected,
            "actual_collection": total_collections,
            "period_overdue": total_period_overdue,
            "overdue_exposure": total_overdue_exposure,
            "overdue_recovered": total_overdue_recovered,
            "net_savings": period_net_savings,
            "total_active_savings_book": round(float(b_summary.get("total_net_savings") or 0.0), 2),
            "disbursements_amount": total_disbursements,
            "disbursements_count": disb_count,
            "new_members_registered": new_members_reg,
            "closed_members": closed_members,
            "net_member_growth": net_member_growth,
            "vault_cash_balance": vault_cash_total,
            "bank_cash_balance": bank_cash_total,
        },
        "bonus_targets": {
            "co_monthly_target": float(targets.get("co_monthly_target") or 5000000.0),
            "branch_monthly_target": float(targets.get("branch_monthly_target") or 20000000.0),
            "co_period_target": float(targets.get("period_co_target") or 5000000.0),
            "branch_period_target": float(targets.get("period_branch_target") or 20000000.0),
            "branches_qualified": int(targets.get("branches_bonus_qualified") or 0),
            "total_branches": len(b_rankings),
            "officers_qualified": int(targets.get("officers_bonus_qualified") or 0),
            "total_officers": int(o_perf.get("total_officers") or 0),
        },
        "liquidity": {
            "vault_cash_in_custody": vault_cash_total,
            "bank_cash_in_custody": bank_cash_total,
            "today_collections": total_collections,
            "expected_repayment": total_expected,
            "period_overdue": total_period_overdue,
            "overdue_recovered": total_overdue_recovered,
            "today_disbursements": total_disbursements,
            "today_disbursed_count": disb_count,
            "today_savings_deposit": round(period_savings_deposit, 2),
            "today_savings_withdrawal": round(period_savings_withdrawal, 2),
            "today_net_savings": period_net_savings,
            "collection_compliance_pct": collection_compliance_pct,
        },
        "financial_activity_week": financial_activity_week,
        "branch_performance_summary": branch_performance_summary,
        "branch_matrix": branch_statuses,
        "action_center": {
            "pending_reversals_count": len(pending_reversals),
            "pending_reversals": pending_reversals[:20],
            "pending_high_loans_count": len(pending_loans),
            "pending_high_loans": pending_loans[:20],
        },
    }


@router.get("/branch/{branch_id}")
def get_admin_branch_detail(
    branch_id: str,
    business_date: Optional[str] = Query(None, description="ISO format operational date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN", "Director", "Auditor", "Account Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """Detailed operational and portfolio drilldown for a single branch."""
    return InstitutionPerformanceService.get_branch_detail_metrics(uow, branch_id, business_date)


@router.get("/performance")
def get_institution_performance(
    year: Optional[int] = Query(None, description="Evaluation cycle year"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Evaluation month (1-12) when period=month"),
    period: str = Query("ytd", pattern="^(today|month|ytd)$", description="Ranking period: today, month, or ytd"),
    business_date: Optional[str] = Query(None, description="Reference date (YYYY-MM-DD)"),
    branch_id: Optional[str] = Query(None, description="Optional branch ID to filter officer rankings"),
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN", "Director", "Auditor", "Account Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Returns Branch and Officer Performance Rankings across Today, Monthly, or YTD
    using the 5-Pillar Scorecard with Zero-Overdue Champion priority and Bonus Target progress.
    """
    return InstitutionPerformanceService.compute_institution_performance(
        uow,
        year=year,
        month=month,
        period=period,
        business_date=business_date,
        branch_id=branch_id,
    )


@router.get("/risk-health")
def get_risk_and_platform_health(
    period: str = Query("ytd", pattern="^(today|month|ytd)$", description="Risk window: today, month, or ytd"),
    year: Optional[int] = Query(None, description="Evaluation year"),
    month: Optional[int] = Query(None, ge=1, le=12, description="Evaluation month"),
    business_date: Optional[str] = Query(None, description="Reference business date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN", "Director", "Auditor", "Account Manager"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
) -> Dict[str, Any]:
    """
    Returns institutional loan health, overdue exposure, recovery performance,
    Full Loan Completions, Excess Collections, aging buckets, and platform engine telemetry.
    """
    p_win = InstitutionPerformanceService.resolve_period_window(
        period=period,
        year=year,
        month=month,
        business_date=business_date,
    )
    eval_date: date = p_win["eval_cutoff"]
    s_date = p_win["start_str"]
    e_date = p_win["end_str"]

    try:
        inst_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
            uow,
            evaluation_date=eval_date,
            recovery_start_date=p_win["start_date"],
            recovery_end_date=p_win["end_date"],
            include_loan_details=True,
        )
    except Exception:
        inst_snap = {}

    par_val = float(inst_snap.get("par_pct") or 0.0)
    total_active_credit = float(inst_snap.get("total_active_credit") or 0.0)
    total_overdue_amt = float(inst_snap.get("total_overdue_amount") or 0.0)
    total_recovered = float(inst_snap.get("total_overdue_recovered") or 0.0)
    recoveries_count = int(inst_snap.get("recovery_events_count") or 0)
    full_recoveries_count = int(inst_snap.get("full_recoveries_count") or 0)
    recovery_rate_pct = float(inst_snap.get("recovery_rate_pct") or 0.0)
    par_band = inst_snap.get("par_band") or OverdueMetricsService.classify_par_band(par_val)

    # Full Loan Completions & Excess Collections (BR-DASH-005)
    full_completions_settled = 0.0
    full_completion_count = 0
    excess_cash_collected = 0.0
    excess_events_count = 0
    try:
        q_pay = (
            uow.client.table("loan_payoff_excess_records")
            .select("active_credit_settled, excess_amount, record_type, date")
            .gte("date", s_date)
            .lte("date", e_date)
        )
        for p in fetch_all_paginated(q_pay):
            rtype = str(p.get("record_type") or "").upper()
            settled_v = float(p.get("active_credit_settled") or 0.0)
            excess_v = float(p.get("excess_amount") or 0.0)
            if "FULL" in rtype or settled_v > 0:
                full_completion_count += 1
                full_completions_settled += settled_v
            if excess_v > 0:
                excess_events_count += 1
                excess_cash_collected += excess_v
    except Exception:
        pass

    # Live Overdue Aging Buckets (1-7d, 8-30d, 30+d) from unpaid overdue schedules
    aging = {"1_7_days": 0.0, "8_30_days": 0.0, "over_30_days": 0.0}
    by_loan_map: Dict[str, Dict[str, Any]] = inst_snap.get("by_loan") or {}
    overdue_lids = [lid for lid, meta in by_loan_map.items() if float(meta.get("overdue_amount") or 0.0) > 0]
    if overdue_lids:
        try:
            for i in range(0, len(overdue_lids), 50):
                chunk = overdue_lids[i:i + 50]
                q_s = (
                    uow.client.table("loan_schedule")
                    .select("loan_id, due_date, total_due, paid_amount")
                    .in_("loan_id", chunk)
                    .lt("due_date", eval_date.isoformat())
                )
                for row in fetch_all_paginated(q_s):
                    due_v = float(row.get("total_due") or 0.0)
                    paid_v = float(row.get("paid_amount") or 0.0)
                    unpaid = max(0.0, due_v - paid_v)
                    if unpaid <= 0:
                        continue
                    try:
                        due_d = date.fromisoformat(str(row.get("due_date") or "")[:10])
                    except Exception:
                        continue
                    age_days = max(1, (eval_date - due_d).days)
                    if age_days <= 7:
                        aging["1_7_days"] += unpaid
                    elif age_days <= 30:
                        aging["8_30_days"] += unpaid
                    else:
                        aging["over_30_days"] += unpaid
            aging = {k: round(v, 2) for k, v in aging.items()}
        except Exception:
            pass

    # Zero-overdue branches vs at-risk branches
    by_branch_ov: Dict[str, Dict[str, Any]] = inst_snap.get("by_branch") or {}
    zero_overdue_branches_count = 0
    at_risk_branches_count = 0
    for bid, bm in by_branch_ov.items():
        if int(bm.get("open_loans_count") or 0) > 0:
            if float(bm.get("overdue_amount") or 0.0) <= 0.01 and int(bm.get("defaulters_count") or 0) == 0:
                zero_overdue_branches_count += 1
            else:
                at_risk_branches_count += 1

    # Live Engine, Queue, EOD & DB Health Telemetry (Fixes Bug D6 financial_ledger_entries.select("entry_id"))
    today_wat = BusinessDateService.get_nigeria_today()
    today_iso = today_wat.isoformat()
    db_t0 = time.monotonic()
    db_connected = False
    db_latency_ms = 0.0
    db_error_name = ""
    field_branch_ids: List[str] = []
    try:
        res_branches = uow.client.table("branches").select("branch_id, name, code, is_operational").execute()
        db_connected = True
        db_latency_ms = round((time.monotonic() - db_t0) * 1000.0, 1)
        for br in (res_branches.data or []):
            if not is_operational_branch_row(br):
                continue
            bid = str(br.get("branch_id") or "").strip()
            if bid:
                field_branch_ids.append(bid)
    except Exception as db_exc:
        db_connected = False
        db_error_name = type(db_exc).__name__

    pending_reversals_cnt = 0
    try:
        res_rev_p = uow.client.table("correction_requests").select("id", count="exact").eq("status", "Pending").execute()
        cnt = getattr(res_rev_p, "count", None)
        pending_reversals_cnt = cnt if isinstance(cnt, int) else len(res_rev_p.data or [])
    except Exception:
        pass

    pending_loans_cnt = 0
    try:
        res_loan_p = uow.client.table("loans").select("loan_id", count="exact").in_("status", ["PENDING", "Pending", "AWAITING_APPROVAL"]).execute()
        cnt = getattr(res_loan_p, "count", None)
        pending_loans_cnt = cnt if isinstance(cnt, int) else len(res_loan_p.data or [])
    except Exception:
        pass

    pending_eod_cnt = 0
    confirmed_eod_branch_ids = set()
    try:
        res_eod = uow.client.table("area_eod_confirmations").select("branch_id, status").eq("closure_date", today_iso).execute()
        for row in (res_eod.data or []):
            bid = str(row.get("branch_id") or "").strip()
            e_st = str(row.get("status") or "").upper()
            if e_st in ("CONFIRMED", "CLOSED", "BRANCH_CONFIRMED", "AREA_LOCKED") and bid:
                confirmed_eod_branch_ids.add(bid)
            elif e_st in ("PENDING", "READY_FOR_REVIEW") and bid:
                pending_eod_cnt += 1
    except Exception:
        pass

    # Bug D6 fix: primary key is `entry_id` (not `id`) + real double-entry debit==credit check
    ledger_entries_cnt = 0
    ledger_verified = False
    ledger_balanced = True
    try:
        res_led = uow.client.table("financial_ledger_entries").select("entry_id", count="exact").limit(1).execute()
        ledger_verified = True
        cnt_val = getattr(res_led, "count", None)
        ledger_entries_cnt = cnt_val if isinstance(cnt_val, int) else len(res_led.data or [])
        all_led = fetch_all_paginated(uow.client.table("financial_ledger_entries").select("amount, side"))
        tot_deb = sum(float(r.get("amount") or 0.0) for r in all_led if r.get("side") == "Debit")
        tot_crd = sum(float(r.get("amount") or 0.0) for r in all_led if r.get("side") == "Credit")
        ledger_balanced = abs(tot_deb - tot_crd) < 0.01
    except Exception:
        ledger_verified = False

    pending_backlog = pending_reversals_cnt + pending_loans_cnt + pending_eod_cnt
    cb_status = get_circuit_breaker("database").get_status()
    cb_state = str(cb_status.get("state") or "UNKNOWN")
    active_alerts = get_metrics_service().get_active_alerts()

    if not db_connected or cb_state != "CLOSED":
        projection_status = f"Degraded ({db_error_name or cb_state})"
    elif active_alerts:
        projection_status = f"Attention ({len(active_alerts)} active alerts)"
    elif pending_backlog > 0:
        projection_status = f"Live ({pending_backlog} queued approvals)"
    else:
        projection_status = f"Live ({db_latency_ms:.0f} ms)"

    if field_branch_ids:
        closed_cnt = len([b for b in field_branch_ids if b in confirmed_eod_branch_ids])
        eod_sync_status = f"{closed_cnt}/{len(field_branch_ids)} Field Branches EOD Closed"
    else:
        eod_sync_status = "0 Field Branches Found"

    audit_state_str = (
        f"Verified Balanced ({ledger_entries_cnt:,} ledger rows)"
        if (ledger_verified and ledger_balanced)
        else (f"Variance Detected ({ledger_entries_cnt:,} rows)" if ledger_verified else "Ledger Check Unavailable")
    )

    return {
        "period": p_win["period"],
        "period_meta": {
            "period": p_win["period"],
            "start_date": s_date,
            "end_date": e_date,
            "eval_cutoff": eval_date.isoformat(),
            "label": p_win["label"],
        },
        "risk_indicators": {
            "par_pct": par_val,
            "par_band": par_band,
            "total_active_credit": total_active_credit,
            "total_overdue_amount": total_overdue_amt,
            "overdue_loans_count": int(inst_snap.get("overdue_loans_count") or 0),
            "defaulters_count": int(inst_snap.get("defaulters_count") or 0),
            "zero_overdue_branches_count": zero_overdue_branches_count,
            "at_risk_branches_count": at_risk_branches_count,
            "aging_buckets": aging,
            "recovery_overview": {
                "total_overdue_recovered": total_recovered,
                "recovery_events_count": recoveries_count,
                "full_client_restorations": full_recoveries_count,
                "recovery_rate_pct": recovery_rate_pct,
            },
            "settlement_overview": {
                "full_completions_amount": round(full_completions_settled, 2),
                "full_completions_count": full_completion_count,
                "full_payoffs_settled_amount": round(full_completions_settled, 2),
                "full_payoff_count": full_completion_count,
                "excess_cash_collected": round(excess_cash_collected, 2),
                "excess_events_count": excess_events_count,
            },
        },
        "engine_health": {
            "projection_engine_status": projection_status,
            "pending_event_backlog": pending_backlog,
            "offline_device_sync_status": eod_sync_status,
            "database_cluster": f"Connected ({db_latency_ms:.0f} ms)" if db_connected else f"Unavailable ({db_error_name or cb_state})",
            "immutable_audit_state": audit_state_str,
        },
    }


@router.post("/approvals/reversal", response_model=AdminActionResponse)
def handle_reversal_approval(
    payload: AdminReversalApprovalRequest,
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Approves or rejects an escalated error correction / reversal ticket."""
    try:
        action = payload.action.strip().upper()
        if action == "APPROVE":
            CorrectionService.approve_correction(uow, payload.request_id, approved_by=current_user.username)
            return AdminActionResponse(success=True, message="Correction approved. Reversing ledger transaction executed.")
        else:
            CorrectionService.reject_correction(uow, payload.request_id, approved_by=current_user.username)
            return AdminActionResponse(success=True, message="Correction rejected.")
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))


@router.post("/approvals/loan", response_model=AdminActionResponse)
def handle_loan_approval(
    payload: AdminLoanApprovalRequest,
    current_user: CurrentUser = Depends(require_role(["Admin", "Super Admin", "ADMIN"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Approves or rejects a pending loan application."""
    try:
        action = payload.action.strip().upper()
        if action == "APPROVE":
            d_date = date.fromisoformat(payload.disbursement_date) if payload.disbursement_date else BusinessDateService.get_nigeria_today()
            LoanService.approve_and_disburse_loan(
                uow=uow,
                loan_id=payload.loan_id,
                approved_by=current_user.username,
                disbursement_date=d_date,
            )
            return AdminActionResponse(success=True, message=f"Loan #{payload.loan_id[:8]} approved and disbursed.")
        else:
            LoanService.reject_loan(uow=uow, loan_id=payload.loan_id, rejected_by=current_user.username)
            return AdminActionResponse(success=True, message=f"Loan #{payload.loan_id[:8]} rejected.")
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(e))
