"""
Audit Ledger & Audit Center Route Adapter.
Provides full 1:1 Streamlit Parity for Phase 9: Audit Ledger & Audit Center (app.py L9833–10747).
Backed by SupabaseAuditViewRepository, AuditEnricher, FinancialReconciliationService,
TransactionExplorerService, and ClientRiskRatingService.
"""
from typing import Optional, List, Dict, Any
from datetime import date, datetime, timedelta
import io
import csv

from fastapi import APIRouter, Depends, Query, HTTPException, status
from fastapi.responses import StreamingResponse

from database.repositories.unit_of_work import SupabaseUnitOfWork
from database.repositories.audit_view_repository import SupabaseAuditViewRepository
from api.dependencies import get_uow, get_current_user, require_role
from models.user import CurrentUser
from services.audit_command_service import AuditCommandService
from services.audit_enricher_service import AuditEnricher
from services.audit_reporting_service import AuditReportingService
from services.financial_reconciliation_service import FinancialReconciliationService
from services.transaction_explorer_service import TransactionExplorerService
from services.client_risk_rating_service import ClientRiskRatingService
from services.rbac_scope_service import RBACScopeService

from api.schemas.audit import (
    BranchOption,
    OfficerOption,
    ProductOption,
    AuditMetaResponse,
    Integrity6WayResponse,
    VarianceItem,
    AuditSummaryMetrics,
    FeeLedgerResponse,
    TreasuryLedgerResponse,
    SavingsSummaryMetrics,
    SavingsLedgerResponse,
    LoanDisbursementMetrics,
    LoanRepaymentMetrics,
    LoanLedgerResponse,
    CollectionPerformanceMetrics,
    CollectionPerformanceResponse,
    ExceptionReportsResponse,
    UniversalExplorerResponse,
    LoanTimelineResponse,
    RiskDistributionResponse,
    ReconciliationRepairRequest,
    ReconciliationRepairResponse,
    WithdrawalAuditSummary,
    WithdrawalAuditResponse,
    AuditCommandSummaryResponse,
)

router = APIRouter(prefix="/api/v1/audit", tags=["Audit Ledger"])


@router.get("/command-summary", response_model=AuditCommandSummaryResponse)
def get_audit_command_summary(
    period: str = Query("today", pattern="^(today|month|ytd)$"),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None, ge=1, le=12),
    business_date: Optional[str] = Query(None),
    branch_id: Optional[str] = Query(None),
    area_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["Auditor", "Admin", "Super Admin", "Director"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Read-only Internal Audit & Controls Command Summary (zero full-table Python scans)."""
    return AuditCommandService.get_command_summary(
        uow,
        period=period,
        year=year,
        month=month,
        business_date=business_date,
        branch_id=branch_id,
        area_name=area_name,
    )


def _assert_financial_audit_role(current_user: CurrentUser) -> str:
    """Rejects HR and unauthorized roles from accessing financial audit ledgers."""
    norm = RBACScopeService.normalize_role_or_none(getattr(current_user, "role", None))
    if norm not in ("CO", "Branch Manager", "Area Manager", "Account Manager", "Admin", "Director", "Auditor"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: Financial audit ledgers are restricted to authorized oversight and operational roles. Use Workforce Logs for staff activity and login history."
        )
    return norm


def _resolve_scope(
    current_user: CurrentUser,
    requested_branch_id: Optional[str] = None,
    requested_officer_id: Optional[str] = None
) -> tuple[Any, Optional[str]]:
    """Enforces strict RBAC scoping rules."""
    norm_role = _assert_financial_audit_role(current_user)
    is_officer = norm_role == "CO"
    is_bm = norm_role == "Branch Manager"
    is_am = norm_role == "Area Manager"

    final_branch_id = requested_branch_id
    final_officer_id = requested_officer_id

    if is_officer:
        final_branch_id = current_user.branch_id
        final_officer_id = current_user.id
    elif is_bm:
        final_branch_id = current_user.branch_id
        if requested_officer_id in ["All", "All Officers", ""]:
            final_officer_id = None
    elif is_am:
        allowed_bids = [b for b in getattr(current_user, "assigned_branch_ids", []) if b]
        if current_user.branch_id and current_user.branch_id not in allowed_bids:
            allowed_bids.append(current_user.branch_id)
        if requested_branch_id in ["All", "All Branches", "All Assigned Branches", "", None]:
            final_branch_id = allowed_bids if allowed_bids else (current_user.branch_id or None)
        else:
            if requested_branch_id not in allowed_bids:
                raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Forbidden: Requested branch is outside your assigned area.")
            final_branch_id = requested_branch_id
        if requested_officer_id in ["All", "All Officers", ""]:
            final_officer_id = None
    else:  # Admin / Director / Auditor
        if requested_branch_id in ["All", "All Branches", "All Assigned Branches", ""]:
            final_branch_id = None
        if requested_officer_id in ["All", "All Officers", ""]:
            final_officer_id = None

    return final_branch_id, final_officer_id


def _get_resilient_collection_records(
    audit_views: SupabaseAuditViewRepository,
    uow: SupabaseUnitOfWork,
    b_id: Optional[str] = None,
    off_id: Optional[str] = None,
    c_id: Optional[str] = None,
    d_from: Optional[date] = None,
    d_to: Optional[date] = None,
    limit: int = 500
) -> List[Dict[str, Any]]:
    """Resilient collection performance record loader matching app.py L9930-10036."""
    if audit_views and hasattr(audit_views, "get_collection_performance"):
        try:
            records = audit_views.get_collection_performance(
                branch_id=b_id,
                officer_id=off_id if off_id not in ["All", "All Officers"] else None,
                client_id=c_id,
                date_from=d_from,
                date_to=d_to,
                limit=limit
            )
            if records:
                return records
        except Exception:
            pass

    d_from_iso = d_from.isoformat() if isinstance(d_from, date) else (str(d_from)[:10] if d_from else None)
    d_to_iso = d_to.isoformat() if isinstance(d_to, date) else (str(d_to)[:10] if d_to else None)

    branch_officer_ids = []
    if b_id and b_id not in ["All", "All Branches", "All Assigned Branches"]:
        try:
            q_off = uow.client.table("app_users").select("id")
            if isinstance(b_id, list):
                valid_bids = [b for b in b_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                if valid_bids:
                    q_off = q_off.in_("branch_id", valid_bids)
                else:
                    q_off = None
            else:
                q_off = q_off.eq("branch_id", b_id)
            if q_off:
                res_off = q_off.execute()
                branch_officer_ids = [str(u["id"]) for u in (res_off.data or []) if u.get("id")]
        except Exception:
            pass

    cp_records = []
    fallback_bid = b_id[0] if isinstance(b_id, list) and b_id else (b_id if isinstance(b_id, str) else None)
    try:
        query_cp = uow.client.table("collection_performance").select("*")
        if off_id and off_id not in ["All", "All Officers"]:
            query_cp = query_cp.eq("officer_id", off_id)
        elif branch_officer_ids:
            query_cp = query_cp.in_("officer_id", branch_officer_ids)

        if c_id:
            query_cp = query_cp.eq("client_id", c_id)
        if d_from_iso:
            query_cp = query_cp.gte("meeting_date", d_from_iso)
        if d_to_iso:
            query_cp = query_cp.lte("meeting_date", d_to_iso)

        res_cp = query_cp.order("meeting_date", desc=True).limit(limit).execute()
        for r in (res_cp.data or []):
            if b_id and not r.get("branch_id"):
                r["branch_id"] = fallback_bid
            cp_records.append(r)
    except Exception:
        cp_records = []

    if not cp_records:
        try:
            query_rep = uow.client.table("repayments").select("*")
            if b_id and b_id not in ["All", "All Branches", "All Assigned Branches"]:
                if isinstance(b_id, list):
                    valid_bids = [b for b in b_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                    if valid_bids:
                        query_rep = query_rep.in_("branch_id", valid_bids)
                else:
                    query_rep = query_rep.eq("branch_id", b_id)
            if off_id and off_id not in ["All", "All Officers"]:
                query_rep = query_rep.eq("officer_id", off_id)
            elif branch_officer_ids:
                query_rep = query_rep.in_("officer_id", branch_officer_ids)

            if c_id:
                query_rep = query_rep.eq("client_id", c_id)
            if d_from_iso:
                query_rep = query_rep.gte("date", d_from_iso)
            if d_to_iso:
                query_rep = query_rep.lte("date", f"{d_to_iso}T23:59:59")

            res_rep = query_rep.order("date", desc=True).limit(limit).execute()
            for r in (res_rep.data or []):
                paid = float(r.get("amount_paid") or 0.0)
                expected = float(r.get("expected_amount") or 0.0)

                status = r.get("payment_status")
                if not status or status.upper() not in ["PAID", "PART_PAYMENT", "NOT_PAID"]:
                    if expected > 0:
                        ratio = (paid / expected) * 100.0
                        status = "PAID" if ratio >= 99.0 else ("PART_PAYMENT" if paid > 0 else "NOT_PAID")
                    else:
                        status = "PAID" if paid > 0 else "NOT_PAID"

                m_date = str(r.get("date") or r.get("created_at") or "")[:10]
                cp_records.append({
                    "id": r.get("id"),
                    "client_id": r.get("client_id"),
                    "loan_id": r.get("loan_id"),
                    "officer_id": r.get("officer_id"),
                    "branch_id": r.get("branch_id") or fallback_bid,
                    "meeting_date": m_date,
                    "date": m_date,
                    "expected_amount": expected,
                    "amount_paid": paid,
                    "collected_amount": paid,
                    "status": status,
                    "remarks": r.get("note") or r.get("transaction_type") or "Meeting repayment",
                    "created_at": r.get("created_at")
                })
        except Exception:
            pass

    if audit_views and hasattr(audit_views, "_append_elapsed_schedule_misses"):
        audit_views._append_elapsed_schedule_misses(
            cp_records=cp_records,
            branch_id=b_id,
            officer_id=off_id,
            client_id=c_id,
            d_from_iso=d_from_iso,
            d_to_iso=d_to_iso,
        )

    cp_records.sort(key=lambda x: str(x.get("meeting_date") or x.get("date") or x.get("created_at") or ""), reverse=True)
    return cp_records[:limit]


# -----------------------------------------------------------------------------
# Metadata Endpoint
# -----------------------------------------------------------------------------
@router.get("/meta", response_model=AuditMetaResponse)
def get_audit_metadata(
    branch_id: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Returns branches, officers, and loan products for dropdown filters."""
    norm_role = _assert_financial_audit_role(current_user)
    is_admin = norm_role in ("Admin", "Director", "Auditor", "Account Manager")
    is_am = norm_role == "Area Manager"
    is_co = norm_role == "CO"

    effective_branch_id = branch_id
    if not is_admin and not is_am and current_user.branch_id:
        effective_branch_id = current_user.branch_id

    # 1. Branches
    branches: List[BranchOption] = []
    try:
        from config.roles import is_operational_branch_row
        q_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True)
        if not is_admin and not is_am:
            if current_user.branch_id:
                q_b = q_b.eq("branch_id", current_user.branch_id)
        elif is_am and current_user.assigned_branch_ids:
            allowed_bids = list(set([
                b for b in (
                    ([current_user.branch_id] if str(getattr(current_user, "org_scope", "") or "") == "BRANCH" else [])
                    + current_user.assigned_branch_ids
                )
                if b
            ]))
            if allowed_bids:
                q_b = q_b.in_("branch_id", allowed_bids)
        res_b = q_b.execute()
        for b in (res_b.data or []):
            if not is_operational_branch_row(b):
                continue
            branches.append(BranchOption(
                branch_id=str(b.get("branch_id")),
                name=str(b.get("name") or b.get("code") or "Unknown Branch"),
                code=b.get("code")
            ))
    except Exception:
        pass

    if not is_admin and not branches and current_user.branch and current_user.branch_id:
        branches.append(BranchOption(
            branch_id=current_user.branch_id,
            name=current_user.branch,
            code=None
        ))

    # 2. Officers
    officers: List[OfficerOption] = []
    try:
        res_ur = uow.client.table("user_roles").select("user_id, roles(name)").execute()
        user_role_map = {r["user_id"]: ((r.get("roles") or {}).get("name") or "") for r in (res_ur.data or []) if r.get("user_id")}

        q_off = uow.client.table("app_users").select("id, username, full_name, branch_id").eq("is_active", True)
        if effective_branch_id and effective_branch_id not in ["All", "All Branches"]:
            q_off = q_off.eq("branch_id", effective_branch_id)
        elif not is_admin and not is_am and current_user.branch_id:
            q_off = q_off.eq("branch_id", current_user.branch_id)
        elif is_am and current_user.assigned_branch_ids:
            allowed_bids = list(set([b for b in ([current_user.branch_id] + current_user.assigned_branch_ids) if b]))
            if allowed_bids:
                q_off = q_off.in_("branch_id", allowed_bids)

        res_o = q_off.execute()
        for u in (res_o.data or []):
            uid = str(u.get("id") or "")
            uname = u.get("username", "")
            fname = u.get("full_name") or uname
            role_name = user_role_map.get(uid, "")
            role_str = role_name.lower()
            if uname.startswith("CO") or "officer" in uname.lower() or "co" in uname.lower() or "officer" in role_str or "credit" in role_str:
                disp = f"{fname} ({uname})"
                officers.append(OfficerOption(
                    id=uid or uname,
                    username=uname,
                    full_name=fname,
                    display_name=disp,
                    role=role_name or None
                ))

        if is_co:
            officers = [o for o in officers if str(o.id) == str(current_user.id) or o.username == current_user.username]
    except Exception:
        pass

    # 3. Loan Products
    products: List[ProductOption] = []
    try:
        res_p = uow.client.table("loan_products").select("product_id, name, code").execute()
        for p in (res_p.data or []):
            products.append(ProductOption(
                product_id=str(p.get("product_id")),
                name=str(p.get("name") or p.get("code") or "Product"),
                code=p.get("code")
            ))
    except Exception:
        pass

    return AuditMetaResponse(branches=branches, officers=officers, products=products)


# -----------------------------------------------------------------------------
# TAB 1: 6-Way Financial Integrity Verification
# -----------------------------------------------------------------------------
@router.get("/integrity-6way", response_model=Integrity6WayResponse)
def get_6way_integrity(
    branch_id: Optional[str] = None,
    posting_date: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Automated 6-Way mathematical balance verification (app.py L10057-10082)."""
    target_b_id, _ = _resolve_scope(current_user, branch_id)
    if isinstance(target_b_id, list):
        target_b_id = target_b_id[0] if target_b_id else current_user.branch_id
    p_date_iso = posting_date or date.today().isoformat()
    try:
        p_date = date.fromisoformat(p_date_iso)
    except Exception:
        p_date = date.today()

    rec_result = FinancialReconciliationService.verify_6way_financial_integrity(uow, target_b_id, p_date)

    variances = [
        VarianceItem(
            source=v.get("source", ""),
            expected=float(v.get("expected", 0.0)),
            actual=float(v.get("actual", 0.0)),
            variance=float(v.get("variance", 0.0)),
            cause=v.get("cause", "")
        )
        for v in rec_result.get("variances", [])
    ]

    is_bal = bool(rec_result.get("is_balanced", False))
    return Integrity6WayResponse(
        branch_id=target_b_id,
        posting_date=p_date_iso,
        is_balanced=is_bal,
        status_text=str(rec_result.get("status_text", "Integrity Checked")),
        status_badge="PERFECT_MATCH" if is_bal else "MISMATCH",
        ledger_total=float(rec_result.get("ledger_total", 0.0)),
        audit_views_total=float(rec_result.get("audit_views_total", 0.0)),
        co_cashbooks_total=float(rec_result.get("co_cashbooks_total", 0.0)),
        master_cashbook_total=float(rec_result.get("master_cashbook_total", 0.0)),
        dashboard_total=float(rec_result.get("dashboard_total", 0.0)),
        reports_total=float(rec_result.get("reports_total", 0.0)),
        variances=variances
    )


# -----------------------------------------------------------------------------
# TAB 2: Fee Audit Ledgers
# -----------------------------------------------------------------------------
@router.get("/fees", response_model=FeeLedgerResponse)
def get_fees_audit_ledger(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    fee_type: str = "ALL",
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Itemized audit trail of loan origination fees, passbooks, and charges (app.py L10086-10160)."""
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else date.today().replace(day=1)
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    audit_views = SupabaseAuditViewRepository(uow.client)
    raw_records = audit_views.get_fee_ledger(
        fee_type=fee_type,
        branch_id=b_id,
        officer_id=off_id,
        date_from=d_from,
        date_to=d_to,
        limit=500
    )

    enricher = AuditEnricher(uow=uow)
    enriched = enricher.enrich_fee_records(raw_records)

    if search:
        s_lower = search.lower()
        enriched = [
            f for f in enriched
            if s_lower in str(f.get("Client Code", "")).lower()
            or s_lower in str(f.get("Client Name", "")).lower()
            or s_lower in str(f.get("Officer", "")).lower()
            or s_lower in str(f.get("Branch", "")).lower()
            or s_lower in str(f.get("Reference", "")).lower()
        ]

    summary = AuditReportingService.calculate_summary_metrics(enriched, amount_key="Amount_Raw")
    metrics = AuditSummaryMetrics(
        total_amount=float(summary.get("total_amount", 0.0)),
        total_count=int(summary.get("total_count", 0)),
        average_amount=float(summary.get("average_amount", 0.0)),
        last_transaction_date=str(summary.get("last_transaction_date", "N/A")),
        highest_amount=float(summary.get("highest_amount", 0.0))
    )

    return FeeLedgerResponse(metrics=metrics, records=enriched)


# -----------------------------------------------------------------------------
# TAB 3: Treasury Audit Ledgers
# -----------------------------------------------------------------------------
@router.get("/treasury", response_model=TreasuryLedgerResponse)
def get_treasury_audit_ledger(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    category: str = "ALL",
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Audit trail of bank deposits, withdrawals, staff salaries, and transfers (app.py L10164-10237)."""
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else date.today().replace(day=1)
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    audit_views = SupabaseAuditViewRepository(uow.client)
    raw_records = audit_views.get_treasury_ledger(
        category,
        branch_id=b_id,
        officer_id=off_id,
        date_from=d_from,
        date_to=d_to,
        limit=500
    )

    enricher = AuditEnricher(uow=uow)
    enriched = enricher.enrich_treasury_records(raw_records)

    if search:
        s_lower = search.lower()
        enriched = [
            t for t in enriched
            if s_lower in str(t.get("Category", "")).lower()
            or s_lower in str(t.get("Officer", "")).lower()
            or s_lower in str(t.get("Branch", "")).lower()
            or s_lower in str(t.get("Reference", "")).lower()
            or s_lower in str(t.get("Narration", "")).lower()
        ]

    summary = AuditReportingService.calculate_summary_metrics(enriched, amount_key="Amount_Raw")
    metrics = AuditSummaryMetrics(
        total_amount=float(summary.get("total_amount", 0.0)),
        total_count=int(summary.get("total_count", 0)),
        average_amount=float(summary.get("average_amount", 0.0)),
        last_transaction_date=str(summary.get("last_transaction_date", "N/A")),
        highest_amount=float(summary.get("highest_amount", 0.0))
    )

    return TreasuryLedgerResponse(metrics=metrics, records=enriched)


# -----------------------------------------------------------------------------
# TAB 4: Savings Audit Ledgers
# -----------------------------------------------------------------------------
@router.get("/savings", response_model=SavingsLedgerResponse)
def get_savings_audit_ledger(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    savings_ledger: str = "ALL",
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Audit trail of voluntary deposits, group collateral, and laps (app.py L10241-10340)."""
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else date.today().replace(day=1)
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    tbl_map = {
        "ALL": "ALL",
        "Individual Savings": "individual_savings",
        "Group Savings": "group_savings",
        "Misc Savings": "internal_savings",
        "Laps Savings": "laps_savings"
    }
    table_target = tbl_map.get(savings_ledger, "ALL")

    audit_views = SupabaseAuditViewRepository(uow.client)
    raw_records = audit_views.get_savings_ledger(
        table_target,
        branch_id=b_id,
        officer_id=off_id,
        date_from=d_from,
        date_to=d_to,
        limit=500
    )

    enricher = AuditEnricher(uow=uow)
    enriched = enricher.enrich_savings_records(raw_records)

    # Scoping for CO
    role = (current_user.role or "").strip()
    if role in ["CO", "Officer", "Credit Officer", "CREDIT_OFFICER"]:
        co_full = current_user.full_name or ""
        enriched = [
            s for s in enriched
            if str(s.get("_raw_record", {}).get("officer_id") or "") == str(current_user.user_id)
            or str(s.get("Officer", "")).lower() in [
                str(current_user.username or "").lower(),
                co_full.lower(),
                f"{co_full.lower()} ({str(current_user.username or '').lower()})"
            ]
        ]

    if search:
        s_lower = search.lower()
        enriched = [
            s for s in enriched
            if s_lower in str(s.get("Client Code", "")).lower()
            or s_lower in str(s.get("Client Name", "")).lower()
            or s_lower in str(s.get("Officer", "")).lower()
            or s_lower in str(s.get("Branch", "")).lower()
        ]

    tot_dep = sum(float(s.get("Deposit_Raw", 0.0) or 0.0) for s in enriched)
    tot_wth = sum(float(s.get("Withdrawal_Raw", 0.0) or 0.0) for s in enriched)
    unique_clients = len(set(s.get("Client Code") for s in enriched if s.get("Client Code") not in [None, "N/A"]))

    metrics = SavingsSummaryMetrics(
        total_deposits=tot_dep,
        total_withdrawals=tot_wth,
        net_savings_movement=tot_dep - tot_wth,
        transactions_count=len(enriched),
        active_accounts_count=unique_clients
    )

    return SavingsLedgerResponse(metrics=metrics, records=enriched)


# -----------------------------------------------------------------------------
# TAB 4b: Withdrawal Approval & Lifecycle Audit Trail
# -----------------------------------------------------------------------------
@router.get("/withdrawals", response_model=WithdrawalAuditResponse)
def get_withdrawal_lifecycle_audit(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    status_filter: str = "ALL",
    branch_id: Optional[str] = None,
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Audit trail of withdrawal requests across PENDING -> APPROVED / REJECTED + user_audit_logs."""
    import re
    b_id, _ = _resolve_scope(current_user, branch_id, None)
    d_from = date.fromisoformat(date_from) if date_from else date.today().replace(day=1)
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    wr_q = uow.client.table("withdrawal_requests").select("*")
    if isinstance(b_id, list):
        bids = [str(x) for x in b_id if x]
        if not bids:
            return WithdrawalAuditResponse(
                summary=WithdrawalAuditSummary(
                    total_requests=0, pending_count=0, approved_count=0,
                    rejected_count=0, approved_amount=0.0, pending_amount=0.0,
                ),
                requests=[], audit_events=[],
            )
        wr_q = wr_q.in_("branch_id", bids)
    elif b_id and b_id != "ALL":
        wr_q = wr_q.eq("branch_id", b_id)
    wr_q = wr_q.gte("created_at", f"{d_from.isoformat()}T00:00:00").lte("created_at", f"{d_to.isoformat()}T23:59:59.999999")
    role = (current_user.role or "").strip()
    if role in ["CO", "Officer", "Credit Officer", "CREDIT_OFFICER"]:
        wr_q = wr_q.eq("requested_by", current_user.username)
    raw_reqs = wr_q.order("created_at", desc=True).limit(300).execute().data or []

    branch_name_map = {}
    try:
        b_res = uow.client.table("branches").select("branch_id, name").execute()
        branch_name_map = {str(b["branch_id"]): str(b.get("name") or "") for b in (b_res.data or []) if b.get("branch_id")}
    except Exception:
        branch_name_map = {}

    def _clean_rem(txt: Optional[str]) -> str:
        t = str(txt or "")
        for pat in (
            r"\[DEST_ID:[^\]]*\]", r"\[DEST_NAME:[^\]]*\]", r"\[DEST_TYPE:[^\]]*\]",
            r"\[FEE:[^\]]*\]", r"\[LOAN_OFFSET:[^\]]*\]",
        ):
            t = re.sub(pat, "", t, flags=re.IGNORECASE)
        return re.sub(r"\s+", " ", t).strip()

    formatted_reqs = []
    for r in raw_reqs:
        st_val = str(r.get("status") or "PENDING").upper()
        if status_filter != "ALL" and st_val != status_filter.upper():
            continue
        rem_clean = _clean_rem(r.get("remarks"))
        op_date = str(r.get("operational_date") or str(r.get("created_at") or ""))[:10]
        c_name = str(r.get("client_name") or "-")
        s_type = str(r.get("savings_type") or "Individual")
        op_type = str(r.get("operation_type") or "Withdrawal")
        p_method = str(r.get("payout_method") or "Cash")
        amt_val = float(r.get("amount") or 0.0)
        req_by = str(r.get("requested_by") or "-")
        app_by = str(r.get("approved_by") or "-")
        ref_val = str(r.get("reference") or "-")
        rej_reason = str(r.get("rejection_reason") or "")
        exec_tbl = str(r.get("executed_table") or "")
        exec_id = str(r.get("executed_record_id") or "")
        req_bid = str(r.get("branch_id") or "")
        req_bname = branch_name_map.get(req_bid, str(r.get("branch") or ""))
        row = {
            "id": str(r.get("id") or ""),
            "branch_id": req_bid,
            "branch": req_bname,
            "operational_date": op_date,
            "created_at": str(r.get("created_at") or ""),
            "client_name": c_name,
            "savings_type": s_type,
            "operation_type": op_type,
            "payout_method": p_method,
            "amount": amt_val,
            "requested_by": req_by,
            "approved_by": app_by,
            "status": st_val,
            "reference": ref_val,
            "remarks": rem_clean,
            "rejection_reason": rej_reason,
            "executed_table": exec_tbl,
            "executed_record_id": exec_id,
            "Date": op_date,
            "Client": c_name,
            "Savings Type": s_type,
            "Operation": op_type,
            "Payout Method": p_method,
            "Amount": amt_val,
            "Requested By": req_by,
            "Approved By": app_by,
            "Status": st_val,
            "Reference": ref_val,
            "Remarks": rem_clean,
            "Rejection Reason": rej_reason,
            "Executed Table": exec_tbl,
            "Executed Record ID": exec_id,
        }
        if search:
            sk = search.lower().strip()
            if sk not in row["Client"].lower() and sk not in row["Reference"].lower() and sk not in row["Requested By"].lower() and sk not in row["Remarks"].lower():
                continue
        formatted_reqs.append(row)

    audit_events = []
    try:
        aq = uow.client.table("user_audit_logs").select("*").eq("module", "Withdrawals")
        allowed_branch_names = None
        if isinstance(b_id, list):
            allowed_branch_names = {
                branch_name_map[x].strip().lower()
                for x in b_id
                if x in branch_name_map and branch_name_map[x]
            }
        elif b_id and b_id != "ALL":
            bn = branch_name_map.get(str(b_id)) or (current_user.branch or "")
            if bn:
                allowed_branch_names = {bn.strip().lower()}
        aq_res = aq.order("timestamp", desc=True).limit(100).execute().data or []
        for ev in aq_res:
            if allowed_branch_names is not None:
                ev_b = str(ev.get("branch") or "").strip().lower()
                if ev_b not in allowed_branch_names and ev_b.replace(" branch", "").strip() not in {x.replace(" branch", "").strip() for x in allowed_branch_names}:
                    continue
            audit_events.append({
                "timestamp": str(ev.get("timestamp") or "")[:19].replace("T", " "),
                "username": str(ev.get("username") or "-"),
                "role": str(ev.get("role") or "-"),
                "action": str(ev.get("action") or "-"),
                "display_name": str(ev.get("display_name") or "-"),
                "previous_value": str(ev.get("previous_value") or ""),
                "new_value": str(ev.get("new_value") or ""),
                "status": str(ev.get("status") or ""),
                "branch": str(ev.get("branch") or ""),
            })
    except Exception:
        pass

    summary = WithdrawalAuditSummary(
        total_requests=len(formatted_reqs),
        pending_count=sum(1 for x in formatted_reqs if x["Status"] == "PENDING"),
        approved_count=sum(1 for x in formatted_reqs if x["Status"] == "APPROVED"),
        rejected_count=sum(1 for x in formatted_reqs if x["Status"] == "REJECTED"),
        approved_amount=sum(x["Amount"] for x in formatted_reqs if x["Status"] == "APPROVED"),
        pending_amount=sum(x["Amount"] for x in formatted_reqs if x["Status"] == "PENDING"),
    )

    return WithdrawalAuditResponse(
        summary=summary,
        requests=formatted_reqs,
        audit_events=audit_events,
    )


# -----------------------------------------------------------------------------
# TAB 5: Loan Audit Ledgers
# -----------------------------------------------------------------------------
@router.get("/loans", response_model=LoanLedgerResponse)
def get_loans_audit_ledger(
    view_type: str = "Loan Disbursements",  # "Loan Disbursements" or "Repayments"
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    product_id: Optional[str] = None,
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Audit trail of loan disbursements and repayments (app.py L10344-10505)."""
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else date.today().replace(day=1)
    d_to = date.fromisoformat(date_to) if date_to else date.today()
    p_id = product_id if product_id not in ["All Products", "All", "", None] else None

    audit_views = SupabaseAuditViewRepository(uow.client)
    enricher = AuditEnricher(uow=uow)
    role = (current_user.role or "").strip()
    is_co = role in ["CO", "Officer", "Credit Officer", "CREDIT_OFFICER"]

    if view_type == "Loan Disbursements":
        raw_records = audit_views.get_loan_disbursements(
            branch_id=b_id,
            officer_id=off_id,
            product_id=p_id,
            date_from=d_from,
            date_to=d_to,
            limit=500
        )
        enriched = enricher.enrich_loan_records(raw_records)

        if is_co:
            co_full = current_user.full_name or ""
            enriched = [
                l for l in enriched
                if str(l.get("_raw_record", {}).get("officer_id") or "") == str(current_user.user_id)
                or str(l.get("Officer", "")).lower() in [
                    str(current_user.username or "").lower(),
                    co_full.lower(),
                    f"{co_full.lower()} ({str(current_user.username or '').lower()})"
                ]
            ]

        if search:
            s_lower = search.lower()
            enriched = [
                l for l in enriched
                if s_lower in str(l.get("Loan Number", "")).lower()
                or s_lower in str(l.get("Client Code", "")).lower()
                or s_lower in str(l.get("Client Name", "")).lower()
                or s_lower in str(l.get("Officer", "")).lower()
                or s_lower in str(l.get("Branch", "")).lower()
                or s_lower in str(l.get("Product", "")).lower()
            ]

        tot_p = sum(float(l.get("Principal_Raw", 0.0) or 0.0) for l in enriched)
        borrowers = len(set(l.get("Client Code") for l in enriched if l.get("Client Code") not in [None, "N/A"]))
        d_metrics = LoanDisbursementMetrics(
            total_principal_disbursed=tot_p,
            loans_disbursed=len(enriched),
            average_principal=(tot_p / len(enriched)) if enriched else 0.0,
            borrowers_count=borrowers,
            active_portfolio=tot_p
        )
        return LoanLedgerResponse(
            view_type="Loan Disbursements",
            disbursement_metrics=d_metrics,
            records=enriched
        )

    else:  # Repayments
        raw_records = audit_views.get_loan_repayments(
            branch_id=b_id,
            officer_id=off_id,
            product_id=p_id,
            date_from=d_from,
            date_to=d_to,
            limit=500
        )
        enriched = enricher.enrich_repayment_records(raw_records)

        if is_co:
            co_full = current_user.full_name or ""
            enriched = [
                r for r in enriched
                if str(r.get("_raw_record", {}).get("officer_id") or "") == str(current_user.user_id)
                or str(r.get("Officer", "")).lower() in [
                    str(current_user.username or "").lower(),
                    co_full.lower(),
                    f"{co_full.lower()} ({str(current_user.username or '').lower()})"
                ]
            ]

        if search:
            s_lower = search.lower()
            enriched = [
                r for r in enriched
                if s_lower in str(r.get("Loan Number", "")).lower()
                or s_lower in str(r.get("Client Code", "")).lower()
                or s_lower in str(r.get("Client Name", "")).lower()
                or s_lower in str(r.get("Product", "")).lower()
                or s_lower in str(r.get("Officer", "")).lower()
                or s_lower in str(r.get("Branch", "")).lower()
            ]

        tot_r = sum(float(r.get("Amount_Raw", 0.0) or 0.0) for r in enriched)
        active_payers = len(set(r.get("Client Code") for r in enriched if r.get("Client Code") not in [None, "N/A"]))
        r_metrics = LoanRepaymentMetrics(
            total_repayments_collected=tot_r,
            repayment_count=len(enriched),
            average_repayment=(tot_r / len(enriched)) if enriched else 0.0,
            active_paying_clients=active_payers
        )
        return LoanLedgerResponse(
            view_type="Repayments",
            repayment_metrics=r_metrics,
            records=enriched
        )


# -----------------------------------------------------------------------------
# TAB 6: Collection Performance Audit
# -----------------------------------------------------------------------------
@router.get("/collections", response_model=CollectionPerformanceResponse)
def get_collections_audit_ledger(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    compliance_status: str = "ALL",  # ALL, PAID, PART_PAYMENT, NOT_PAID
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Meeting compliance matrix comparing expected collections against actual payments (app.py L10509-10624)."""
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else (date.today() - timedelta(days=30))
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    audit_views = SupabaseAuditViewRepository(uow.client)
    raw_records = _get_resilient_collection_records(
        audit_views,
        uow=uow,
        b_id=b_id,
        off_id=off_id,
        d_from=d_from,
        d_to=d_to,
        limit=500
    )

    enricher = AuditEnricher(uow=uow)
    enriched = enricher.enrich_collection_records(raw_records)

    role = (current_user.role or "").strip()
    if role in ["CO", "Officer", "Credit Officer", "CREDIT_OFFICER"]:
        co_full = current_user.full_name or ""
        enriched = [
            c for c in enriched
            if str(c.get("_raw_record", {}).get("officer_id") or "") == str(current_user.user_id)
            or str(c.get("Officer", "")).lower() in [
                str(current_user.username or "").lower(),
                co_full.lower(),
                f"{co_full.lower()} ({str(current_user.username or '').lower()})"
            ]
        ]

    if compliance_status != "ALL":
        enriched = [
            c for c in enriched
            if c.get("Status_Raw") == compliance_status or compliance_status in str(c.get("Status", ""))
        ]

    if search:
        s_lower = search.lower()
        enriched = [
            c for c in enriched
            if s_lower in str(c.get("Client Code", "")).lower()
            or s_lower in str(c.get("Client Name", "")).lower()
            or s_lower in str(c.get("Officer", "")).lower()
            or s_lower in str(c.get("Group", "")).lower()
            or s_lower in str(c.get("Branch", "")).lower()
        ]

    tot_exp = sum(float(c.get("Expected_Raw", 0.0) or 0.0) for c in enriched)
    tot_act = sum(float(c.get("Paid_Raw", 0.0) or 0.0) for c in enriched)
    tot_var = sum(max(0.0, float(c.get("Expected_Raw", 0.0) or 0.0) - float(c.get("Paid_Raw", 0.0) or 0.0)) for c in enriched)
    comp_ratio = (tot_act / tot_exp * 100.0) if tot_exp > 0 else 0.0
    paid_count = sum(1 for c in enriched if c.get("Status_Raw") == "PAID" or "PAID" in str(c.get("Status", "")).upper())

    metrics = CollectionPerformanceMetrics(
        expected_collections=tot_exp,
        actual_collections=tot_act,
        collection_variance=tot_var,
        meeting_compliance_ratio=comp_ratio,
        meetings_audited=len(enriched),
        paid_count=paid_count
    )

    return CollectionPerformanceResponse(metrics=metrics, records=enriched)


@router.get("/overdue-recoveries")
def get_overdue_recoveries_audit_ledger(
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    recovery_type: str = "ALL",
    search: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Audit Center ledger of permanent overdue recoveries (loan_overdue_recovery_records)."""
    _assert_financial_audit_role(current_user)
    b_id, off_id = _resolve_scope(current_user, branch_id, officer_id)
    d_from = date.fromisoformat(date_from) if date_from else (date.today() - timedelta(days=30))
    d_to = date.fromisoformat(date_to) if date_to else date.today()

    from database.query_utils import fetch_all_paginated
    from services.overdue_metrics_service import OverdueMetricsService

    q = (
        uow.client.table("loan_overdue_recovery_records")
        .select(
            "id, repayment_id, loan_id, client_id, officer_id, branch_id, "
            "recovery_date, recovery_timestamp, recovered_amount, overdue_before, "
            "overdue_after, total_repayment_amount, recovery_type, notes"
        )
        .gte("recovery_date", d_from.isoformat())
        .lte("recovery_date", d_to.isoformat())
        .order("recovery_date", desc=True)
    )
    if b_id:
        if isinstance(b_id, list):
            q = q.in_("branch_id", b_id) if b_id else q.eq("branch_id", "__none__")
        else:
            q = q.eq("branch_id", b_id)
    if off_id:
        q = q.eq("officer_id", off_id)

    raw_recs = [r for r in fetch_all_paginated(q) if isinstance(r, dict)]
    if recovery_type and recovery_type.upper() != "ALL":
        rt_up = recovery_type.strip().upper()
        raw_recs = [r for r in raw_recs if str(r.get("recovery_type") or "").upper() == rt_up]

    # Resolve names cleanly in bulk
    cids = sorted({str(r["client_id"]) for r in raw_recs if r.get("client_id")})
    oids = sorted({str(r["officer_id"]) for r in raw_recs if r.get("officer_id")})
    bids = sorted({str(r["branch_id"]) for r in raw_recs if r.get("branch_id")})
    lids = sorted({str(r["loan_id"]) for r in raw_recs if r.get("loan_id")})

    client_map: Dict[str, dict] = {}
    for i in range(0, len(cids), 100):
        try:
            res_c = uow.client.table("clients").select("client_id, name, client_code").in_("client_id", cids[i:i + 100]).execute()
            for c in (res_c.data or []):
                client_map[str(c.get("client_id"))] = c
        except Exception:
            pass

    officer_map: Dict[str, str] = {}
    if oids:
        try:
            res_u = uow.client.table("app_users").select("id, full_name, username").in_("id", oids).execute()
            for u in (res_u.data or []):
                officer_map[str(u.get("id"))] = u.get("full_name") or u.get("username") or "Officer"
        except Exception:
            pass

    branch_map: Dict[str, str] = {}
    if bids:
        try:
            res_b = uow.client.table("branches").select("branch_id, name").in_("branch_id", bids).execute()
            for b in (res_b.data or []):
                branch_map[str(b.get("branch_id"))] = b.get("name") or "Branch"
        except Exception:
            pass

    prod_map: Dict[str, str] = {}
    for i in range(0, len(lids), 100):
        try:
            res_l = uow.client.table("loans").select("loan_id, loan_products(name)").in_("loan_id", lids[i:i + 100]).execute()
            for l in (res_l.data or []):
                lp = l.get("loan_products") or {}
                prod_map[str(l.get("loan_id"))] = lp.get("name") or "Loan"
        except Exception:
            pass

    enriched: List[Dict[str, Any]] = []
    search_low = (search or "").strip().lower()
    for r in raw_recs:
        c_info = client_map.get(str(r.get("client_id") or ""), {})
        c_name = str(c_info.get("name") or "Unknown Client")
        c_code = str(c_info.get("client_code") or "")
        o_name = officer_map.get(str(r.get("officer_id") or ""), "Officer")
        b_name = branch_map.get(str(r.get("branch_id") or ""), "Branch")
        p_name = prod_map.get(str(r.get("loan_id") or ""), "Loan")
        r_type = str(r.get("recovery_type") or "PARTIAL_RECOVERY").upper()

        if search_low:
            hay = f"{c_name} {c_code} {o_name} {b_name} {p_name} {r.get('notes') or ''}".lower()
            if search_low not in hay:
                continue

        enriched.append({
            "id": r.get("id"),
            "repayment_id": r.get("repayment_id"),
            "loan_id": r.get("loan_id"),
            "client_id": r.get("client_id"),
            "Recovery Date": str(r.get("recovery_date") or "")[:10],
            "Timestamp": str(r.get("recovery_timestamp") or "")[:19].replace("T", " "),
            "Client Code": c_code,
            "Client Name": c_name,
            "Loan Product": p_name,
            "Branch": b_name,
            "Officer": o_name,
            "Recovery Type": "Full Recovery" if r_type == "FULL_RECOVERY" else "Partial Recovery",
            "recovery_type": r_type,
            "Overdue Before": round(float(r.get("overdue_before") or 0.0), 2),
            "Recovered Amount": round(float(r.get("recovered_amount") or 0.0), 2),
            "Overdue After": round(float(r.get("overdue_after") or 0.0), 2),
            "Total Repayment": round(float(r.get("total_repayment_amount") or 0.0), 2),
            "Notes": r.get("notes") or "",
        })

    tot_recovered = round(sum(float(x.get("Recovered Amount") or 0.0) for x in enriched), 2)
    full_cnt = sum(1 for x in enriched if x.get("recovery_type") == "FULL_RECOVERY")
    partial_cnt = len(enriched) - full_cnt

    b_single = b_id if (b_id and not isinstance(b_id, list)) else None
    b_multi = b_id if isinstance(b_id, list) else None
    ov_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_id=b_single,
        branch_ids=b_multi,
        officer_id=off_id,
        evaluation_date=d_to,
        recovery_start_date=d_from,
        recovery_end_date=d_to,
    )
    current_overdue = float(ov_snap.get("total_overdue_amount") or 0.0)
    exp_denom = tot_recovered + current_overdue
    rec_rate_pct = round((tot_recovered / exp_denom) * 100.0, 1) if exp_denom > 0 else (100.0 if tot_recovered == 0 and current_overdue == 0 and ov_snap.get("open_loans_count", 0) > 0 else 0.0)

    return {
        "records": enriched,
        "total_count": len(enriched),
        "summary": {
            "total_recovered": tot_recovered,
            "recovery_count": len(enriched),
            "full_count": full_cnt,
            "partial_count": partial_cnt,
            "current_overdue": round(current_overdue, 2),
            "recovery_rate_pct": rec_rate_pct,
        },
    }


# -----------------------------------------------------------------------------
# TAB 7: 15 Exception Reports
# -----------------------------------------------------------------------------
@router.get("/exceptions", response_model=ExceptionReportsResponse)
def get_15_exception_reports(
    branch_id: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Scans core database for compliance breaches, unposted transactions, or anomalies."""
    target_b_id, _ = _resolve_scope(current_user, branch_id)
    ex_data = FinancialReconciliationService.run_15_exception_reports(uow, target_b_id)
    return ExceptionReportsResponse(
        total_exceptions=int(ex_data.get("total_exceptions", 0)),
        exception_rules_evaluated=int(ex_data.get("exception_rules_evaluated", 15)),
        details=ex_data.get("details", {})
    )


# -----------------------------------------------------------------------------
# TAB 8: 360° Universal Explorer & Timeline
# -----------------------------------------------------------------------------
@router.get("/explorer", response_model=UniversalExplorerResponse)
def search_360_universal_explorer(
    query: str,
    branch_id: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Universal 360-degree transaction search by Client Code / Name / Ref."""
    target_b_id, _ = _resolve_scope(current_user, branch_id)

    res = TransactionExplorerService.explore_transaction(uow, query, branch_id=target_b_id)
    return UniversalExplorerResponse(
        query=str(res.get("query", query)),
        found=bool(res.get("found", False)),
        loans=res.get("loans", []),
        repayments=res.get("repayments", []),
        savings=res.get("savings", []),
        fees=res.get("fees", []),
        treasury_transactions=res.get("treasury_transactions", []),
        ledger_transactions=res.get("ledger_transactions", []),
        audit_logs=res.get("audit_logs", [])
    )


@router.get("/explorer/loan-timeline", response_model=LoanTimelineResponse)
def get_loan_audit_timeline(
    loan_id: str,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Builds chronological audit timeline for a specific loan with strict RBAC scoping."""
    try:
        loan_res = uow.client.table("loans").select("loan_id, branch_id, officer_id").eq("loan_id", loan_id).limit(1).execute()
        if loan_res.data:
            l_row = loan_res.data[0]
            target_b_id, target_off_id = _resolve_scope(current_user, None, None)
            if target_off_id and str(l_row.get("officer_id") or "") != str(target_off_id):
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="You do not have permission to inspect another officer's loan timeline."
                )
            if isinstance(target_b_id, list):
                if str(l_row.get("branch_id") or "") not in {str(b) for b in target_b_id}:
                    raise HTTPException(
                        status_code=status.HTTP_403_FORBIDDEN,
                        detail="This loan is outside your supervised area."
                    )
            elif target_b_id and target_b_id != "ALL":
                if str(l_row.get("branch_id") or "") != str(target_b_id):
                    raise HTTPException(
                        status_code=status.HTTP_403_FORBIDDEN,
                        detail="This loan belongs to another branch."
                    )
    except HTTPException:
        raise
    except Exception:
        pass
    timeline = TransactionExplorerService.build_loan_audit_timeline(uow, loan_id)
    return LoanTimelineResponse(loan_id=loan_id, timeline=timeline)


# -----------------------------------------------------------------------------
# TAB 9: Executive Performance Insights
# -----------------------------------------------------------------------------
@router.get("/performance-insights", response_model=RiskDistributionResponse)
def get_performance_insights(
    branch_id: Optional[str] = None,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Returns risk distribution breakdown scoped to branch, area, or enterprise."""
    target_b_id, _ = _resolve_scope(current_user, branch_id)
    risk_dist = ClientRiskRatingService.get_branch_risk_distribution(uow, target_b_id)
    dist = {
        "EXCELLENT": int(risk_dist.get("EXCELLENT", 0)),
        "GOOD": int(risk_dist.get("GOOD", 0)),
        "FAIR": int(risk_dist.get("FAIR", 0)),
        "RISKY": int(risk_dist.get("RISKY", 0)),
        "HIGH_RISK": int(risk_dist.get("HIGH_RISK", 0)),
        "total_clients": int(risk_dist.get("total_clients", 0)),
    }
    resp_branch = target_b_id if isinstance(target_b_id, str) else "ALL"
    return RiskDistributionResponse(branch_id=resp_branch, distribution=dist)


# -----------------------------------------------------------------------------
# TAB 10: Guided Reconciliation Wizard Repair
# -----------------------------------------------------------------------------
@router.post("/reconciliation-wizard/repair", response_model=ReconciliationRepairResponse)
def execute_reconciliation_wizard_repair(
    req: ReconciliationRepairRequest,
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Guided projection repair and 6-way integrity re-evaluation (Admin / Super Admin only)."""
    role_norm = (current_user.role or "").strip().lower()
    if role_norm not in ["admin", "super admin", "super_admin"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Only Admin or Super Admin may execute reconciliation projection repairs."
        )
    try:
        rw_date = date.fromisoformat(req.reconciliation_date)
    except Exception:
        rw_date = date.today()

    repair_res = FinancialReconciliationService.run_reconciliation_wizard_repair(
        uow, req.branch_id, rw_date
    )
    verification = repair_res.get("verification_after_repair", {})
    variances = [
        VarianceItem(
            source=v.get("source", ""),
            expected=float(v.get("expected", 0.0)),
            actual=float(v.get("actual", 0.0)),
            variance=float(v.get("variance", 0.0)),
            cause=v.get("cause", "")
        )
        for v in verification.get("variances", [])
    ]
    is_bal = bool(verification.get("is_balanced", False))

    verif_resp = Integrity6WayResponse(
        branch_id=req.branch_id,
        posting_date=req.reconciliation_date,
        is_balanced=is_bal,
        status_text=str(verification.get("status_text", "Repaired")),
        status_badge="PERFECT_MATCH" if is_bal else "MISMATCH",
        ledger_total=float(verification.get("ledger_total", 0.0)),
        audit_views_total=float(verification.get("audit_views_total", 0.0)),
        co_cashbooks_total=float(verification.get("co_cashbooks_total", 0.0)),
        master_cashbook_total=float(verification.get("master_cashbook_total", 0.0)),
        dashboard_total=float(verification.get("dashboard_total", 0.0)),
        reports_total=float(verification.get("reports_total", 0.0)),
        variances=variances
    )

    return ReconciliationRepairResponse(
        rebuilt_officer_count=int(repair_res.get("rebuilt_officer_count", 0)),
        master_cashbook_rebuilt=bool(repair_res.get("master_cashbook_rebuilt", True)),
        verification_after_repair=verif_resp
    )


# -----------------------------------------------------------------------------
# CSV Export Endpoint
# -----------------------------------------------------------------------------
@router.get("/export-csv")
def export_audit_csv(
    ledger: str,  # fees, treasury, savings, loan_disbursements, repayments, collections
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    fee_type: str = "ALL",
    category: str = "ALL",
    savings_ledger: str = "ALL",
    product_id: Optional[str] = None,
    branch_id: Optional[str] = None,
    officer_id: Optional[str] = None,
    compliance_status: str = "ALL",
    uow: SupabaseUnitOfWork = Depends(get_uow),
    current_user: CurrentUser = Depends(get_current_user),
):
    """Export filtered audit ledgers directly to clean CSV."""
    _assert_financial_audit_role(current_user)
    records = []
    filename = f"audit_{ledger}_{date.today().isoformat()}.csv"

    if ledger == "fees":
        resp = get_fees_audit_ledger(date_from, date_to, fee_type, branch_id, officer_id, None, uow, current_user)
        records = resp.records
    elif ledger == "treasury":
        resp = get_treasury_audit_ledger(date_from, date_to, category, branch_id, officer_id, None, uow, current_user)
        records = resp.records
    elif ledger == "savings":
        resp = get_savings_audit_ledger(date_from, date_to, savings_ledger, branch_id, officer_id, None, uow, current_user)
        records = resp.records
    elif ledger == "loan_disbursements":
        resp = get_loans_audit_ledger("Loan Disbursements", date_from, date_to, product_id, branch_id, officer_id, None, uow, current_user)
        records = resp.records
    elif ledger == "repayments":
        resp = get_loans_audit_ledger("Repayments", date_from, date_to, product_id, branch_id, officer_id, None, uow, current_user)
        records = resp.records
    elif ledger == "collections":
        resp = get_collections_audit_ledger(date_from, date_to, branch_id, officer_id, compliance_status, None, uow, current_user)
        records = resp.records
    elif ledger == "overdue_recoveries":
        resp = get_overdue_recoveries_audit_ledger(date_from, date_to, branch_id, officer_id, "ALL", None, uow, current_user)
        records = resp.get("records", [])

    clean_records = []
    for r in records:
        clean_records.append({k: v for k, v in r.items() if not k.endswith("_Raw") and not k.startswith("_")})

    output = io.StringIO()
    if clean_records:
        writer = csv.DictWriter(output, fieldnames=clean_records[0].keys())
        writer.writeheader()
        writer.writerows(clean_records)

    output.seek(0)
    return StreamingResponse(
        iter([output.getvalue()]),
        media_type="text/csv",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'}
    )
