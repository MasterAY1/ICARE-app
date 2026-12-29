"""
Reports & Export API Route Adapter.
Full 1:1 Streamlit parity with app.py L13222–13861.
Provides Trial Balance, Savings Summary, Repayment Summary, Portfolio Health & Officer Breakdown,
Area Manager Branch Comparison, and direct in-memory Excel/CSV downloads.
"""
from typing import Optional, List, Dict, Any, Union
from datetime import date, datetime
import io
import csv
import pandas as pd
from fastapi import APIRouter, Depends, Header, Query, HTTPException, status
from fastapi.responses import StreamingResponse

from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, CurrentUser
from domain.queries import LoanFilter, RepaymentFilter
from services.report_service import ReportService
from services.monthly_report_workflow_service import MonthlyReportWorkflowService
from services.client_risk_rating_service import ClientRiskRatingService
from services.rbac_scope_service import RBACScopeService
from utils.reports import (
    generate_portfolio_summary,
    generate_officer_report,
    export_dataframe_to_excel_bytes,
    export_consolidated_report_to_excel,
)
from api.schemas.reports import (
    BranchOption,
    OfficerOption,
    ReportsMetaResponse,
    TrialBalanceRow,
    TrialBalanceResponse,
    SaverRow,
    SavingsSummaryResponse,
    ProductCollectionRow,
    RepaymentLogRow,
    RepaymentSummaryResponse,
    OfficerPerformanceRow,
    PortfolioPerformanceResponse,
    AreaBranchRow,
    AreaComparisonResponse,
    MonthlyParityResponse,
    MonthlyExecutiveStatementsResponse,
    DepositStatementData,
    CreditStatementData,
    MonthlyReconciliationPayload,
    Annex1ReportResponse,
    MonthlyWorkflowStatusResponse,
    MonthlyWorkflowSubmitRequest,
    MonthlyWorkflowEndorseRequest,
    MonthlyWorkflowReturnRequest,
    MonthlyWorkflowSealAreaRequest,
    MonthlyWorkflowLockRequest,
    MonthlyWorkflowPendingBranchItem,
    BankItemQuickPostRequest,
    FiscalYearCloseRequest,
)

router = APIRouter(prefix="/api/v1/reports", tags=["Reports & Export"])

# UI-to-DB Column Mappings matching app.py
DB_TO_UI_LOANS = {
    "client_id": "Client ID", "client_code": "Client Code", "date": "Date", "branch": "Branch", "officer": "Officer",
    "client_name": "Client Name", "phone": "Phone", "address": "Address", "business_type": "Business Type",
    "group_name": "Group Name", "meeting_day": "Meeting Day", "loan_product": "Loan Product",
    "loan_amount": "Loan Amount", "active_credit": "Active Credit", "loan_repay": "Loan Repay",
    "total_due": "Total Due", "status": "Status", "id": "id"
}

DB_TO_UI_REP = {
    "date": "Date", "branch": "Branch", "client_id": "Client ID", "client_code": "Client Code",
    "client_name": "Client Name", "amount_paid": "Amount Paid", "officer": "Officer",
    "note": "Note", "transaction_type": "Transaction Type", "loan_id": "loan_id"
}


def _check_reports_permission(current_user: CurrentUser):
    role = " ".join((current_user.role or "").strip().lower().replace("_", " ").split())
    if role in ["co", "credit officer", "officer", "hr", "human resources", "hr manager", "hr officer"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access Denied: You do not have permission to access Reports & Export."
        )


def _check_reports_write_permission(current_user: CurrentUser):
    _check_reports_permission(current_user)
    role = " ".join((current_user.role or "").strip().lower().replace("_", " ").split())
    if role in ["director", "executive director", "auditor", "internal auditor", "chief auditor"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access Denied: Executive and audit oversight accounts have read-only access."
        )


def _check_bf_reconciliation_write_permission(
    current_user: CurrentUser,
    *,
    allow_bm_bank_statement: bool = False,
):
    """
    Anti-tampering B/F lockdown:
    - Brought Forward (B/F) & capital/equity fields are strictly restricted to AM & Admin.
    - Per Decision 1A, Branch Managers may ONLY save external commercial bank statement
      closing balance, charges, and interest in DRAFT/RETURNED status.
    - All other roles (CO, Director, Auditor, Account Manager, HR, Procurement) -> HTTP 403.
    """
    _check_reports_write_permission(current_user)
    norm_role = RBACScopeService.normalize_role(current_user.role)
    allowed = ("Area Manager", "Admin", "Branch Manager") if allow_bm_bank_statement else ("Area Manager", "Admin")
    if norm_role not in allowed:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=(
                "Access Denied: Brought Forward (B/F) balances and monthly statement reconciliations "
                "are controlled exclusively by Area Managers and Head Office Management."
            ),
        )


def _sanitize_bm_bank_statement_payload(
    uow: SupabaseUnitOfWork,
    branch_id: str,
    year: int,
    month: int,
    raw_data: Dict[str, Any],
    wf_status: str,
) -> Dict[str, Any]:
    """
    Decision 1A: Validates & extracts strictly external Commercial Bank Statement inputs
    when submitted by a Branch Manager. Any attempt to touch B/F balances, overdue,
    expenses, operational totals, or equity reserves raises HTTP 403.
    """
    norm_st = (wf_status or "DRAFT").strip().upper()
    if norm_st not in ("DRAFT", "RETURNED", "RETURNED_FOR_CORRECTION", ""):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Monthly statement is '{norm_st}' and locked from Branch Manager edits.",
        )

    allowed_top_keys = {"banks", "statement_reference", "reconciliation_notes"}
    forbidden_top = [k for k in (raw_data or {}).keys() if k not in allowed_top_keys]
    if forbidden_top:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=(
                "Access Denied: Branch Managers may only enter monthly Bank Statement closing "
                "balances, bank charges, and bank interest. B/F balances, overdue, and equity "
                f"fields are controlled by Area Management and Head Office ({', '.join(forbidden_top)})."
            ),
        )

    current_recon = ReportService.get_monthly_statement_reconciliation(
        uow, branch_id=branch_id, year=year, month=month
    )
    server_banks = current_recon.get("banks") or []
    submitted_banks = raw_data.get("banks")
    if not isinstance(submitted_banks, list) or not submitted_banks:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="At least one commercial bank statement entry is required.",
        )

    allowed_bank_keys = {
        "bank_name",
        "account_number",
        "opening_balance",
        "closing_balance",
        "bank_charges",
        "bank_interest",
    }
    clean_banks: List[Dict[str, Any]] = []
    for idx, entry in enumerate(submitted_banks[:2]):
        if not isinstance(entry, dict):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid bank entry format.")
        extra_b = [k for k in entry.keys() if k not in allowed_bank_keys]
        if extra_b:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"Unsupported bank statement field(s): {', '.join(extra_b)}.",
            )
        srv_open = (
            float(server_banks[idx].get("opening_balance") or 0.0)
            if idx < len(server_banks) and isinstance(server_banks[idx], dict)
            else 0.0
        )
        if "opening_balance" in entry and entry["opening_balance"] is not None:
            if abs(float(entry["opening_balance"]) - srv_open) >= 0.01:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Access Denied: Bank Opening Balance (B/F) cannot be modified by Branch Managers.",
                )
        clean_banks.append({
            "bank_name": str(entry.get("bank_name") or "").strip(),
            "account_number": str(entry.get("account_number") or "").strip(),
            "opening_balance": srv_open,
            "closing_balance": round(float(entry.get("closing_balance") or 0.0), 2),
            "bank_charges": round(float(entry.get("bank_charges") or 0.0), 2),
            "bank_interest": round(float(entry.get("bank_interest") or 0.0), 2),
        })

    return {
        "banks": clean_banks,
        "statement_reference": str(raw_data.get("statement_reference") or "").strip(),
        "reconciliation_notes": str(raw_data.get("reconciliation_notes") or "").strip(),
    }


def _is_executive_admin(current_user: CurrentUser) -> bool:
    role = (current_user.role or "").strip().lower()
    return role in ["admin", "super admin", "superadmin"]


def _resolve_period_year_month(
    year: Optional[int],
    month: Optional[int],
    as_of_date: Optional[date] = None,
    end_date: Optional[date] = None,
) -> tuple[int, int]:
    if year and month:
        return year, month
    ref_dt = as_of_date or end_date or datetime.now().date()
    return (year or ref_dt.year), (month or ref_dt.month)


def _resolve_admin_branch_for_period(
    uow: SupabaseUnitOfWork,
    current_user: CurrentUser,
    requested_branch_name: Optional[str],
    resolved_branch_id: Optional[Union[str, List[str]]],
    year: int,
    month: int,
) -> str:
    """
    Resolves target operational branch for monthly statement endpoints.
    Head Office Admin/Executive users have full visibility across all operational branches
    without being blocked when Area Manager endorsement has not yet occurred.
    """
    if not _is_executive_admin(current_user):
        bid = _resolve_single_branch_id(resolved_branch_id, uow)
        if not bid:
            raise HTTPException(status_code=400, detail="Unable to resolve a valid Branch.")
        return bid

    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if bid:
        return bid

    is_consolidated = (
        not requested_branch_name
        or requested_branch_name in ["All Branches (Consolidated)", "All Assigned Branches (Consolidated Area View)", "All Branches", "All"]
    )
    if is_consolidated:
        signed_bids = MonthlyReportWorkflowService.get_admin_signed_branch_ids(uow, year, month)
        if signed_bids:
            return signed_bids[0]
        from config.roles import is_operational_branch_row
        res_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).order("name").execute()
        ops = [b["branch_id"] for b in (res_b.data or []) if b.get("branch_id") and is_operational_branch_row(b)]
        if ops:
            return ops[0]

    raise HTTPException(status_code=400, detail="Unable to resolve a valid operational Branch.")


def _resolve_validated_branch_id(
    scope_level: str,
    resolved_branch_id: Optional[Union[str, List[str]]],
    requested_branch_id: Optional[str],
    uow: SupabaseUnitOfWork,
) -> Optional[str]:
    """Validates an explicit branch_id against the caller's RBAC scope before falling back to _resolve_single_branch_id."""
    if requested_branch_id:
        if scope_level == "BRANCH" and resolved_branch_id and requested_branch_id != resolved_branch_id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Forbidden: Branch is outside your assigned branch scope."
            )
        if scope_level == "AREA":
            allowed = resolved_branch_id if isinstance(resolved_branch_id, list) else ([resolved_branch_id] if resolved_branch_id else [])
            if allowed and requested_branch_id not in allowed:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Forbidden: Branch is outside your assigned supervisory area."
                )
        return requested_branch_id
    return _resolve_single_branch_id(resolved_branch_id, uow)


def _load_loans_df(uow: SupabaseUnitOfWork) -> pd.DataFrame:
    try:
        loans = uow.loans.find_all()
        if not loans:
            return pd.DataFrame(columns=list(DB_TO_UI_LOANS.values()))
        from mappers.base_mappers import LoanMapper
        df = pd.DataFrame([LoanMapper.to_database(L) for L in loans]).rename(columns=DB_TO_UI_LOANS)
        if not df.empty and 'Date' in df.columns:
            df['Date'] = pd.to_datetime(df['Date'], errors='coerce').dt.strftime('%Y-%m-%d')

        res_c = uow.client.table("clients").select(
            "client_id, client_code, group_id, groups!clients_group_id_fkey(name, meeting_day), "
            "client_memberships(group_id, groups(name, meeting_day)), "
            "app_users!clients_officer_id_fkey(full_name)"
        ).execute()
        if res_c.data:
            code_to_group = {}
            code_to_meeting = {}
            code_to_officer = {}
            for c in res_c.data:
                cid_uuid = c.get("client_id")
                code = c.get("client_code")
                g_name = c.get("groups", {}).get("name") if c.get("groups") else None
                if not g_name and c.get("client_memberships"):
                    m_list = c.get("client_memberships")
                    if isinstance(m_list, list) and len(m_list) > 0:
                        g_name = (m_list[0].get("groups") or {}).get("name")
                m_day = None
                if c.get("groups"):
                    m_day = c.get("groups", {}).get("meeting_day")
                if not m_day and c.get("client_memberships"):
                    m_list = c.get("client_memberships")
                    if isinstance(m_list, list) and len(m_list) > 0:
                        m_day = (m_list[0].get("groups") or {}).get("meeting_day")
                o_name = c.get("app_users", {}).get("full_name") if c.get("app_users") else None
                if cid_uuid:
                    if g_name: code_to_group[cid_uuid] = g_name
                    if m_day: code_to_meeting[cid_uuid] = m_day
                    if o_name: code_to_officer[cid_uuid] = o_name
                if code:
                    if g_name: code_to_group[code] = g_name
                    if m_day: code_to_meeting[code] = m_day
                    if o_name: code_to_officer[code] = o_name
            c_col = 'Client Code' if 'Client Code' in df.columns else ('client_code' if 'client_code' in df.columns else None)
            if c_col:
                df['Group Name'] = df['Client ID'].map(code_to_group).fillna(df[c_col].map(code_to_group)).fillna(df.get('Group Name'))
                df['Meeting Day'] = df['Client ID'].map(code_to_meeting).fillna(df[c_col].map(code_to_meeting)).fillna(df.get('Meeting Day'))
                df['Officer'] = df['Client ID'].map(code_to_officer).fillna(df[c_col].map(code_to_officer)).fillna(df.get('Officer'))
            else:
                df['Group Name'] = df['Client ID'].map(code_to_group).fillna(df.get('Group Name'))
                df['Meeting Day'] = df['Client ID'].map(code_to_meeting).fillna(df.get('Meeting Day'))
                df['Officer'] = df['Client ID'].map(code_to_officer).fillna(df.get('Officer'))

        num_cols = ['Loan Amount', 'Active Credit', 'Loan Repay', 'Total Due']
        for c in num_cols:
            if c in df.columns:
                df[c] = pd.to_numeric(df[c], errors='coerce').fillna(0)
        if not df.empty and 'Date' in df.columns:
            df = df.sort_values('Date', ascending=True).reset_index(drop=True)
        return df
    except Exception:
        return pd.DataFrame(columns=list(DB_TO_UI_LOANS.values()))


def _load_repayments_df(uow: SupabaseUnitOfWork) -> pd.DataFrame:
    try:
        from database.query_utils import fetch_all_paginated
        rows = fetch_all_paginated(
            uow.client.table("repayments").select(
                "date, loan_id, client_id, branch_id, officer_id, amount_paid, note, transaction_type, "
                "branches(name), clients(client_code, name), app_users(full_name)"
            )
        )
        if not rows:
            return pd.DataFrame(columns=list(DB_TO_UI_REP.values()))
        records = []
        for r in rows:
            if not isinstance(r, dict):
                continue
            b_obj = r.get("branches") if isinstance(r.get("branches"), dict) else {}
            c_obj = r.get("clients") if isinstance(r.get("clients"), dict) else {}
            u_obj = r.get("app_users") if isinstance(r.get("app_users"), dict) else {}
            d_raw = str(r.get("date") or "")[:10]
            records.append({
                "Date": d_raw,
                "Branch": b_obj.get("name") or "",
                "Client ID": r.get("client_id") or "",
                "Client Code": c_obj.get("client_code") or "",
                "Client Name": c_obj.get("name") or "",
                "Amount Paid": float(r.get("amount_paid") or 0.0),
                "Officer": u_obj.get("full_name") or "",
                "Note": r.get("note") or "",
                "Transaction Type": r.get("transaction_type") or "",
                "loan_id": r.get("loan_id") or "",
            })
        return pd.DataFrame(records)
    except Exception:
        return pd.DataFrame(columns=list(DB_TO_UI_REP.values()))


def _resolve_scope_and_branches(
    current_user: CurrentUser,
    uow: SupabaseUnitOfWork,
    requested_branch_name: Optional[str] = None
) -> tuple[str, Optional[Union[str, List[str]]], List[str], Dict[str, str]]:
    """
    Returns (scope_level, resolved_branch_id_or_ids, relevant_branch_names, branch_name_to_id).
    """
    role = (current_user.role or "").strip()
    is_bm = role in ["BM", "Branch Manager"]
    is_am = role in ["AM", "Area Manager"]

    from config.roles import is_non_branch_label, is_operational_branch_row

    res_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).order("name").execute()
    branch_rows = [b for b in (res_b.data or []) if is_operational_branch_row(b)]
    branch_name_to_id = {b["name"]: b["branch_id"] for b in branch_rows}

    if is_bm:
        scope_level = "BRANCH"
        branch_name = current_user.branch
        if is_non_branch_label(branch_name):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Authenticated Branch Manager has no assigned branch."
            )
        branch_id = branch_name_to_id.get(branch_name) or current_user.branch_id
        return scope_level, branch_id, [branch_name], branch_name_to_id

    elif is_am:
        scope_level = "AREA"
        assigned_names = getattr(current_user, "assigned_branches", [])
        assigned_ids = getattr(current_user, "assigned_branch_ids", [])
        if not assigned_names or not assigned_ids:
            try:
                am_recs = uow.users.load_am_assignments(current_user.id)
                assigned_ids = [r["branch_id"] for r in am_recs if r.get("branch_id")]
                assigned_names = [r["name"] for r in am_recs if r.get("name")]
            except Exception:
                assigned_names = []
                assigned_ids = []

        if not requested_branch_name or requested_branch_name in ["All Assigned Branches (Consolidated Area View)", "All Branches", "All"]:
            return scope_level, assigned_ids, assigned_names, branch_name_to_id
        else:
            if requested_branch_name not in assigned_names:
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail=f"Forbidden: Branch '{requested_branch_name}' is outside your assigned supervisory area."
                )
            single_id = branch_name_to_id.get(requested_branch_name)
            return scope_level, single_id, [requested_branch_name], branch_name_to_id

    else:
        scope_level = "INSTITUTION"
        all_names = [b["name"] for b in branch_rows]
        if not requested_branch_name or requested_branch_name in ["All Branches (Consolidated)", "All Branches", "All"]:
            return scope_level, None, all_names, branch_name_to_id
        else:
            single_id = branch_name_to_id.get(requested_branch_name)
            return scope_level, single_id, [requested_branch_name], branch_name_to_id


def _resolve_single_branch_id(
    resolved_branch_id: Optional[Union[str, List[str]]],
    uow: SupabaseUnitOfWork
) -> Optional[str]:
    """
    Fail-closed resolution of a single branch_id from RBAC scope (FP-001).
    Never guesses an arbitrary branch when operating across multiple branches or institution-wide.
    """
    if isinstance(resolved_branch_id, str) and resolved_branch_id:
        return resolved_branch_id

    if isinstance(resolved_branch_id, list) and len(resolved_branch_id) == 1:
        return resolved_branch_id[0]

    return None



# -----------------------------------------------------------------------------
# 1. Metadata / Filter Options
# -----------------------------------------------------------------------------
@router.get("/meta", response_model=ReportsMetaResponse)
def get_reports_meta(
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Provides dynamic filter options (branches, products, officers) scoped to user role."""
    _check_reports_permission(current_user)
    scope_level, _, branch_names, branch_name_to_id = _resolve_scope_and_branches(current_user, uow)

    # 1. Branches list
    branches = [BranchOption(branch_id=branch_name_to_id.get(name), name=name) for name in branch_names]

    # 2. Loan products
    try:
        res_prods = uow.client.table("loan_products").select("name").execute()
        products = sorted(list(set(p["name"] for p in (res_prods.data or []) if p.get("name"))))
    except Exception:
        products = []

    # 3. Credit Officers scoped to branches
    try:
        all_app_users = uow.users.find_all()
        co_users = [u for u in all_app_users if u.role in ["CO", "Officer", "Credit Officer"]]
        if scope_level == "BRANCH":
            bm_branch = current_user.branch
            co_users = [u for u in co_users if u.branch_name == bm_branch or u.branch_id == branch_name_to_id.get(bm_branch)]
        elif scope_level == "AREA":
            co_users = [u for u in co_users if u.branch_name in branch_names or u.branch_id in [branch_name_to_id.get(n) for n in branch_names]]

        officers = [
            OfficerOption(
                user_id=u.id,
                username=u.username,
                full_name=u.full_name or u.username,
                branch_id=u.branch_id,
                branch_name=u.branch_name
            )
            for u in co_users
        ]
    except Exception:
        officers = []

    default_branch = current_user.branch if scope_level == "BRANCH" else None

    return ReportsMetaResponse(
        branches=branches,
        products=products,
        officers=officers,
        default_branch=default_branch,
        scope_level=scope_level
    )


# -----------------------------------------------------------------------------
# 2. General Ledger & Trial Balance
# -----------------------------------------------------------------------------
@router.get("/trial-balance", response_model=TrialBalanceResponse)
def get_trial_balance(
    branch_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Double-entry verification of all Chart of Accounts balances."""
    _check_reports_permission(current_user)
    _, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    tb_dict = ReportService.get_trial_balance(
        uow=uow,
        branch_id=resolved_branch_id,
        as_of_date=as_of_date,
        start_date=start_date,
        end_date=end_date
    )

    rows = [
        TrialBalanceRow(
            account_code=r.get("Account Code", ""),
            account_name=r.get("Account Name", ""),
            account_type=r.get("Account Type", ""),
            normal_balance=r.get("Normal Balance", "Debit"),
            gross_debits=float(r.get("Gross Debits", 0.0)),
            gross_credits=float(r.get("Gross Credits", 0.0)),
            debit_balance=float(r.get("Debit Balance", 0.0)),
            credit_balance=float(r.get("Credit Balance", 0.0)),
            net_position=float(r.get("Net Position", 0.0))
        )
        for r in tb_dict.get("rows", [])
    ]

    return TrialBalanceResponse(
        is_balanced=tb_dict["is_balanced"],
        status=tb_dict["status"],
        total_debits=tb_dict["total_debits"],
        total_credits=tb_dict["total_credits"],
        total_net_debits=tb_dict["total_net_debits"],
        total_net_credits=tb_dict["total_net_credits"],
        variance=tb_dict["variance"],
        as_of_date=tb_dict.get("as_of_date"),
        start_date=tb_dict.get("start_date"),
        end_date=tb_dict.get("end_date"),
        rows=rows
    )


# -----------------------------------------------------------------------------
# 3. Savings Summary
# -----------------------------------------------------------------------------
@router.get("/savings-summary", response_model=SavingsSummaryResponse)
def get_savings_summary(
    branch_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    officer_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Savings Portfolio & Savers Breakdown derived from individual deposits and group reserves."""
    _check_reports_permission(current_user)
    _, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    sav_dict = ReportService.get_savings_summary(
        uow=uow,
        branch_id=resolved_branch_id,
        start_date=start_date,
        end_date=end_date,
        as_of_date=as_of_date,
        officer_name=officer_name if officer_name != "All Officers" else None,
        product_name=product_name if product_name != "All Products" else None
    )

    savers = []
    df_savers = sav_dict.get("savers_dataframe")
    if df_savers is not None and not df_savers.empty:
        for _, r in df_savers.iterrows():
            savers.append(SaverRow(
                client_id=str(r.get("Client ID", "")),
                client_name=str(r.get("Client Name", "")),
                group=str(r.get("Group", "")),
                branch=str(r.get("Branch", "")),
                officer=str(r.get("Officer", "")),
                total_deposited=float(r.get("Total Deposited", 0.0)),
                total_withdrawn=float(r.get("Total Withdrawn", 0.0)),
                net_savings_balance=float(r.get("Net Savings Balance", 0.0)),
                last_transaction_date=str(r.get("Last Transaction Date", "")) if r.get("Last Transaction Date") else None
            ))

    return SavingsSummaryResponse(
        total_individual_deposits=sav_dict["total_individual_deposits"],
        total_individual_withdrawals=sav_dict["total_individual_withdrawals"],
        net_individual_savings=sav_dict["net_individual_savings"],
        total_group_deposits=sav_dict["total_group_deposits"],
        total_group_withdrawals=sav_dict["total_group_withdrawals"],
        net_group_savings=sav_dict["net_group_savings"],
        laps_reserve=sav_dict["laps_reserve"],
        total_consolidated_savings=sav_dict["total_consolidated_savings"],
        active_savers_count=sav_dict["active_savers_count"],
        total_savers_recorded=sav_dict["total_savers_recorded"],
        savers=savers
    )


# -----------------------------------------------------------------------------
# 4. Repayment Summary
# -----------------------------------------------------------------------------
@router.get("/repayment-summary", response_model=RepaymentSummaryResponse)
def get_repayment_summary(
    branch_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    officer_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Repayments, collections efficiency, full loan completions, and excess payments."""
    _check_reports_permission(current_user)
    _, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    rep_dict = ReportService.get_repayment_summary(
        uow=uow,
        branch_id=resolved_branch_id,
        start_date=start_date,
        end_date=end_date,
        as_of_date=as_of_date,
        product_name=product_name if product_name != "All Products" else None,
        officer_name=officer_name if officer_name != "All Officers" else None
    )

    products = []
    df_prod = rep_dict.get("product_dataframe")
    if df_prod is not None and not df_prod.empty:
        for _, r in df_prod.iterrows():
            products.append(ProductCollectionRow(
                loan_product=str(r.get("Loan Product", "")),
                collections_ngn=float(r.get("Collections (NGN)", 0.0)),
                transactions=int(r.get("Transactions", 0)),
                unique_clients=int(r.get("Unique Clients", 0))
            ))

    repayments = []
    df_reps = rep_dict.get("repayments_dataframe")
    if df_reps is not None and not df_reps.empty:
        for _, r in df_reps.iterrows():
            repayments.append(RepaymentLogRow(
                date=str(r.get("Date", "")),
                client_code=str(r.get("Client Code", "")),
                client_name=str(r.get("Client Name", "")),
                loan_product=str(r.get("Loan Product", "")),
                officer=str(r.get("Officer", "")),
                branch=str(r.get("Branch", "")),
                amount_paid=float(r.get("Amount Paid", 0.0)),
                expected_amount=float(r.get("Expected Amount", 0.0)),
                payment_status=str(r.get("Payment Status", "PAID")),
                transaction_type=str(r.get("Transaction Type", "Collection"))
            ))

    return RepaymentSummaryResponse(
        total_collected=rep_dict["total_collected"],
        total_expected=rep_dict["total_expected"],
        base_collections=rep_dict["base_collections"],
        collection_efficiency=rep_dict["collection_efficiency"],
        total_overdue_collected=rep_dict["total_overdue_collected"],
        total_overdue_recovered=float(rep_dict.get("total_overdue_recovered", rep_dict["total_overdue_collected"])),
        total_overdue_shortfall=float(rep_dict.get("total_overdue_shortfall", 0.0)),
        recovery_events_count=int(rep_dict.get("recovery_events_count", 0)),
        full_payoff_amount=rep_dict["full_payoff_amount"],
        full_payoff_count=rep_dict["full_payoff_count"],
        excess_payment_amount=rep_dict["excess_payment_amount"],
        excess_payment_count=rep_dict["excess_payment_count"],
        status_counts=rep_dict.get("status_counts", {}),
        total_transactions=rep_dict.get("total_transactions", 0),
        products=products,
        repayments=repayments
    )


# -----------------------------------------------------------------------------
# 5. Portfolio & Officer Performance
# -----------------------------------------------------------------------------
@router.get("/portfolio-performance", response_model=PortfolioPerformanceResponse)
def get_portfolio_performance(
    branch_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    officer_name: Optional[str] = Query(None),
    inspect_officer: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Portfolio health KPIs, Officer performance breakdown, and Credit Risk Ratings."""
    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, branch_name_to_id = _resolve_scope_and_branches(current_user, uow, branch_name)

    all_loans = _load_loans_df(uow)
    all_reps = _load_repayments_df(uow)

    filtered_loans = all_loans.copy() if not all_loans.empty else pd.DataFrame()
    filtered_reps = all_reps.copy() if not all_reps.empty else pd.DataFrame()

    # Apply branch filtering
    if scope_level == "BRANCH":
        bm_branch = current_user.branch
        if not filtered_loans.empty and "Branch" in filtered_loans.columns:
            filtered_loans = filtered_loans[filtered_loans["Branch"] == bm_branch]
        if not filtered_reps.empty and "Branch" in filtered_reps.columns:
            filtered_reps = filtered_reps[filtered_reps["Branch"] == bm_branch]
    elif scope_level == "AREA":
        if branch_name and branch_name not in ["All Assigned Branches (Consolidated Area View)", "All Branches", "All"]:
            if not filtered_loans.empty and "Branch" in filtered_loans.columns:
                filtered_loans = filtered_loans[filtered_loans["Branch"] == branch_name]
            if not filtered_reps.empty and "Branch" in filtered_reps.columns:
                filtered_reps = filtered_reps[filtered_reps["Branch"] == branch_name]
        else:
            if not filtered_loans.empty and "Branch" in filtered_loans.columns:
                filtered_loans = filtered_loans[filtered_loans["Branch"].isin(branch_names)]
            if not filtered_reps.empty and "Branch" in filtered_reps.columns:
                filtered_reps = filtered_reps[filtered_reps["Branch"].isin(branch_names)]
    else:
        if branch_name and branch_name not in ["All Branches (Consolidated)", "All Branches", "All"]:
            if not filtered_loans.empty and "Branch" in filtered_loans.columns:
                filtered_loans = filtered_loans[filtered_loans["Branch"] == branch_name]
            if not filtered_reps.empty and "Branch" in filtered_reps.columns:
                filtered_reps = filtered_reps[filtered_reps["Branch"] == branch_name]

    # Apply product filtering
    if product_name and product_name not in ["All", "All Products"]:
        if not filtered_loans.empty and "Loan Product" in filtered_loans.columns:
            filtered_loans = filtered_loans[filtered_loans["Loan Product"] == product_name]
        if not filtered_reps.empty:
            prod_loan_ids = set(filtered_loans["id"].tolist()) if "id" in filtered_loans.columns else set()
            if prod_loan_ids and "loan_id" in filtered_reps.columns:
                filtered_reps = filtered_reps[filtered_reps["loan_id"].isin(prod_loan_ids)]

    # Apply officer filter
    if officer_name and officer_name not in ["All", "All Officers"]:
        if not filtered_loans.empty and "Officer" in filtered_loans.columns:
            filtered_loans = filtered_loans[filtered_loans["Officer"].astype(str).str.strip().str.lower() == officer_name.strip().lower()]
        if not filtered_reps.empty and "Officer" in filtered_reps.columns:
            filtered_reps = filtered_reps[filtered_reps["Officer"].astype(str).str.strip().str.lower() == officer_name.strip().lower()]

    # Generate portfolio summary
    port_sum = generate_portfolio_summary(filtered_loans, filtered_reps)

    # Officer performance breakdown
    officers_list = sorted([str(o) for o in filtered_loans["Officer"].dropna().unique()]) if not filtered_loans.empty and "Officer" in filtered_loans.columns else []
    target_inspect = inspect_officer if (inspect_officer and inspect_officer not in ["All", "All Officers"]) else None

    df_officer_rep = generate_officer_report(filtered_loans, filtered_reps, target_inspect)

    # Reconcile Portfolio Summary & Officer Breakdown against canonical OverdueMetricsService (Option A PAR & Schedule Overdues)
    try:
        from services.business_date_service import BusinessDateService
        from services.overdue_metrics_service import OverdueMetricsService

        snap_bid = resolved_branch_id if isinstance(resolved_branch_id, str) else None
        snap_bids = (
            resolved_branch_id
            if isinstance(resolved_branch_id, list)
            else (list(branch_name_to_id.values()) if (scope_level != "ADMIN" and branch_name_to_id and not snap_bid) else None)
        )
        ov_snap_p = OverdueMetricsService.compute_overdue_and_par_snapshot(
            uow,
            branch_id=snap_bid,
            branch_ids=snap_bids,
            evaluation_date=BusinessDateService.get_nigeria_today(),
            include_loan_details=True,
        )
        by_loan_snap = ov_snap_p.get("by_loan") or {}
        if isinstance(by_loan_snap, dict) and by_loan_snap and not filtered_loans.empty and "id" in filtered_loans.columns:
            open_df = filtered_loans[
                filtered_loans["Status"].astype(str).str.strip().str.lower().isin({"active", "approved", "disbursed", "defaulter"})
            ]
            matched_cnt = 0
            tot_ac_ov = 0.0
            tot_port_ov = 0.0
            tot_ov_amt = 0.0
            snap_by_client_prod: Dict[tuple, List[dict]] = {}
            for _, lrow in open_df.iterrows():
                lid_s = str(lrow.get("id") or "").strip()
                sm = by_loan_snap.get(lid_s)
                if isinstance(sm, dict):
                    matched_cnt += 1
                    tot_ac_ov += float(sm.get("active_credit") or 0.0)
                    tot_port_ov += float(sm.get("remaining_balance") or 0.0)
                    tot_ov_amt += float(sm.get("overdue_amount") or 0.0)
                    c_key = (str(lrow.get("Client ID") or ""), str(lrow.get("Loan Product") or ""))
                    total_due_base = float(lrow.get("Total Due") or sm.get("active_credit") or 0.0)
                    snap_by_client_prod.setdefault(c_key, []).append({
                        "active_credit": float(sm.get("active_credit") or 0.0),
                        "remaining_balance": float(sm.get("remaining_balance") or 0.0),
                        "overdue_amount": float(sm.get("overdue_amount") or 0.0),
                        "paid_to_loan": round(max(0.0, total_due_base - float(sm.get("remaining_balance") or 0.0)), 2),
                    })
            if matched_cnt > 0:
                port_sum["active_loans"] = matched_cnt
                port_sum["total_portfolio"] = round(tot_port_ov, 2)
                port_sum["total_overdue"] = round(tot_ov_amt, 2)
                port_sum["par_percentage"] = round((tot_ov_amt / tot_ac_ov * 100.0), 2) if tot_ac_ov > 0 else 0.0
                if not df_officer_rep.empty:
                    for idx_r, r_o in df_officer_rep.iterrows():
                        if str(r_o.get("Status", "")).strip().lower() not in {"active", "approved", "disbursed", "defaulter"}:
                            continue
                        k_cp = (str(r_o.get("Client ID", "")), str(r_o.get("Product", "")))
                        bucket = snap_by_client_prod.get(k_cp)
                        if bucket:
                            sm_row = bucket.pop(0)
                            df_officer_rep.at[idx_r, "Active Credit"] = sm_row["active_credit"]
                            df_officer_rep.at[idx_r, "Paid to Loan"] = sm_row["paid_to_loan"]
                            df_officer_rep.at[idx_r, "Loan Balance"] = sm_row["remaining_balance"]
                            df_officer_rep.at[idx_r, "Overdue"] = sm_row["overdue_amount"]
    except Exception:
        pass

    officer_records = []
    if not df_officer_rep.empty:
        for _, r in df_officer_rep.iterrows():
            officer_records.append(OfficerPerformanceRow(
                client_id=str(r.get("Client ID", "")),
                client_name=str(r.get("Client Name", "")),
                phone=str(r.get("Phone", "")),
                group=str(r.get("Group", "")),
                product=str(r.get("Product", "")),
                active_credit=float(r.get("Active Credit", 0.0)),
                loan_repay=float(r.get("Loan Repay", 0.0)),
                paid_to_loan=float(r.get("Paid to Loan", 0.0)),
                loan_balance=float(r.get("Loan Balance", 0.0)),
                savings=float(r.get("Savings", 0.0)),
                overdue=float(r.get("Overdue", 0.0)),
                status=str(r.get("Status", "Active"))
            ))

    # Risk Rating distribution across the full authorized branch/area/institution scope (no FP-001 arbitrary branch fallback)
    if isinstance(resolved_branch_id, str) and resolved_branch_id:
        risk_target_branch: Any = resolved_branch_id
    elif isinstance(resolved_branch_id, list):
        risk_target_branch = resolved_branch_id
    elif scope_level == "BRANCH" and current_user.branch_id:
        risk_target_branch = current_user.branch_id
    else:
        risk_target_branch = list(branch_name_to_id.values()) or None
    try:
        risk_dist = ClientRiskRatingService.get_branch_risk_distribution(uow, risk_target_branch)
    except Exception:
        risk_dist = {"EXCELLENT": 0, "GOOD": 0, "FAIR": 0, "RISKY": 0, "HIGH_RISK": 0}

    return PortfolioPerformanceResponse(
        active_loans=port_sum.get("active_loans", 0),
        total_portfolio=float(port_sum.get("total_portfolio", 0.0)),
        par_percentage=float(port_sum.get("par_percentage", 0.0)),
        officers_list=officers_list,
        officer_records=officer_records,
        risk_distribution=risk_dist
    )


# -----------------------------------------------------------------------------
# 6. Area Manager Branch Comparison (AM Exclusive)
# -----------------------------------------------------------------------------
@router.get("/area-comparison", response_model=AreaComparisonResponse)
def get_area_comparison(
    product_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Side-by-side comparative matrix of all branches under regional supervision."""
    _check_reports_permission(current_user)
    role = (current_user.role or "").strip()
    if role not in ["AM", "Area Manager", "Admin", "Super Admin", "Director"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Area Branches Comparison is exclusive to Area Managers and Executives."
        )

    _, resolved_ids, _, _ = _resolve_scope_and_branches(current_user, uow)
    if isinstance(resolved_ids, str):
        assigned_branch_ids = [resolved_ids]
    elif isinstance(resolved_ids, list):
        assigned_branch_ids = resolved_ids
    else:
        # Institutional scope: all active operational branch IDs
        from config.roles import is_operational_branch_row
        res_b = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).execute()
        assigned_branch_ids = [b["branch_id"] for b in (res_b.data or []) if b.get("branch_id") and is_operational_branch_row(b)]

    # Head Office roles inspect all operational branches directly without blocking on AM sign-off

    area_dict = ReportService.get_area_branch_comparison(
        uow=uow,
        assigned_branch_ids=assigned_branch_ids,
        start_date=start_date,
        end_date=end_date,
        as_of_date=as_of_date,
        product_name=product_name if product_name != "All Products" else None
    )

    rows = []
    df_area = area_dict.get("dataframe")

    def _to_float(val, default=0.0):
        if val is None:
            return default
        if isinstance(val, (int, float)):
            return float(val)
        if isinstance(val, str):
            try:
                return float(val.replace("%", "").strip())
            except Exception:
                return default
        return default

    if df_area is not None and not df_area.empty:
        for _, r in df_area.iterrows():
            rows.append(AreaBranchRow(
                branch=str(r.get("Branch", "")),
                people_on_loan=int(r.get("No. of People on Loan", 0)),
                active_loans=int(r.get("Active Loans", 0)),
                active_savers=int(r.get("No. of Active Savers", 0)),
                total_savings=_to_float(r.get("Total Savings", 0.0)),
                collections_received=_to_float(r.get("Collections Received", 0.0)),
                expected_collections=_to_float(r.get("Expected Collections", 0.0)),
                collection_efficiency=_to_float(r.get("_raw_eff", r.get("Collection Efficiency", 0.0))),
                outstanding_portfolio=_to_float(r.get("Outstanding Portfolio", 0.0)),
                par_percentage=_to_float(r.get("_raw_par", r.get("PAR %", 0.0))),
                status=str(r.get("Status", "INACTIVE")),
                overdue_amount=_to_float(r.get("_raw_overdue", 0.0)),
                overdue_recovered=_to_float(r.get("_raw_recovered", 0.0)),
                recovery_rate_pct=_to_float(r.get("_raw_recovery_rate", 0.0)),
            ))

    return AreaComparisonResponse(
        total_branches=area_dict.get("total_branches", 0),
        total_people_on_loan=area_dict.get("total_people_on_loan", 0),
        total_active_loans=area_dict.get("total_active_loans", 0),
        total_active_savers=area_dict.get("total_active_savers", 0),
        total_area_collections=float(area_dict.get("total_area_collections", 0.0)),
        total_area_expected=float(area_dict.get("total_area_expected", 0.0)),
        overall_efficiency=float(area_dict.get("overall_efficiency", 0.0)),
        total_area_savings=float(area_dict.get("total_area_savings", 0.0)),
        total_area_portfolio=float(area_dict.get("total_area_portfolio", 0.0)),
        overall_par=float(area_dict.get("overall_par", 0.0)),
        total_area_overdue=float(area_dict.get("total_area_overdue", 0.0)),
        total_area_recovered=float(area_dict.get("total_area_recovered", 0.0)),
        overall_recovery_rate_pct=float(area_dict.get("overall_recovery_rate_pct", 0.0)),
        rows=rows
    )


# -----------------------------------------------------------------------------
# 7. Excel Consolidated Export
# -----------------------------------------------------------------------------
@router.get("/export/excel")
def export_excel(
    branch_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    officer_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Generates and streams multi-tab consolidated Excel workbook."""
    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, branch_name_to_id = _resolve_scope_and_branches(current_user, uow, branch_name)

    tb_dict = ReportService.get_trial_balance(uow, branch_id=resolved_branch_id, as_of_date=as_of_date, start_date=start_date, end_date=end_date)
    sav_dict = ReportService.get_savings_summary(uow, branch_id=resolved_branch_id, start_date=start_date, end_date=end_date, as_of_date=as_of_date, officer_name=officer_name if officer_name != "All Officers" else None, product_name=product_name if product_name != "All Products" else None)
    rep_dict = ReportService.get_repayment_summary(uow, branch_id=resolved_branch_id, start_date=start_date, end_date=end_date, as_of_date=as_of_date, product_name=product_name if product_name != "All Products" else None, officer_name=officer_name if officer_name != "All Officers" else None)

    all_loans = _load_loans_df(uow)
    all_reps = _load_repayments_df(uow)
    filtered_loans = all_loans.copy()
    if scope_level == "BRANCH":
        bm_branch = current_user.branch
        if "Branch" in filtered_loans.columns:
            filtered_loans = filtered_loans[filtered_loans["Branch"] == bm_branch]
    elif scope_level == "AREA":
        if branch_name and branch_name not in ["All Assigned Branches (Consolidated Area View)", "All Branches", "All"]:
            filtered_loans = filtered_loans[filtered_loans["Branch"] == branch_name] if "Branch" in filtered_loans.columns else filtered_loans
        else:
            filtered_loans = filtered_loans[filtered_loans["Branch"].isin(branch_names)] if "Branch" in filtered_loans.columns else filtered_loans
    else:
        if branch_name and branch_name not in ["All Branches (Consolidated)", "All Branches", "All"]:
            filtered_loans = filtered_loans[filtered_loans["Branch"] == branch_name] if "Branch" in filtered_loans.columns else filtered_loans
        elif _is_executive_admin(current_user) and "Branch" in filtered_loans.columns:
            filtered_loans = filtered_loans[filtered_loans["Branch"].isin(branch_names)]

    port_sum = generate_portfolio_summary(filtered_loans, all_reps)

    area_df = None
    if scope_level == "AREA" or current_user.role in ["AM", "Area Manager", "Admin", "Super Admin", "Director"]:
        if isinstance(resolved_branch_id, list):
            assigned_ids = resolved_branch_id
        elif isinstance(resolved_branch_id, str) and resolved_branch_id:
            assigned_ids = [resolved_branch_id]
        else:
            assigned_ids = list(branch_name_to_id.values())
        area_dict = ReportService.get_area_branch_comparison(uow, assigned_branch_ids=assigned_ids, start_date=start_date, end_date=end_date, as_of_date=as_of_date)
        area_df = area_dict.get("dataframe")

    dep_df = None
    credit_df = None
    target_bid = resolved_branch_id if isinstance(resolved_branch_id, str) else (resolved_branch_id[0] if isinstance(resolved_branch_id, list) and len(resolved_branch_id) == 1 else None)
    if target_bid:
        ref_date = as_of_date or end_date or datetime.now().date()
        dep_dict = ReportService.get_monthly_deposit_statement(uow, branch_id=target_bid, year=ref_date.year, month=ref_date.month)
        credit_dict = ReportService.get_monthly_credit_statement(uow, branch_id=target_bid, year=ref_date.year, month=ref_date.month)
        dep_df = pd.DataFrame(dep_dict.get("rows", [])) if dep_dict.get("rows") else None
        credit_df = pd.DataFrame(credit_dict.get("rows", [])) if credit_dict.get("rows") else None

    excel_bytes = export_consolidated_report_to_excel(
        trial_balance_df=tb_dict.get("dataframe"),
        savings_df=sav_dict.get("savers_dataframe"),
        repayments_df=rep_dict.get("repayments_dataframe"),
        loans_df=filtered_loans,
        portfolio_summary=port_sum,
        area_comparison_df=area_df,
        deposit_statement_df=dep_df,
        credit_statement_df=credit_df
    )

    filename = f"icare_master_report_{datetime.now().strftime('%Y%m%d_%H%M%S')}.xlsx"
    return StreamingResponse(
        io.BytesIO(excel_bytes),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


# -----------------------------------------------------------------------------
# 8. CSV Single Table Export
# -----------------------------------------------------------------------------
@router.get("/export/csv")
def export_csv(
    report_type: str = Query(..., description="trial_balance | savings | repayments | loans | area_comparison"),
    branch_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    officer_name: Optional[str] = Query(None),
    as_of_date: Optional[date] = Query(None),
    start_date: Optional[date] = Query(None),
    end_date: Optional[date] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Generates and streams individual CSV reports."""
    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, branch_name_to_id = _resolve_scope_and_branches(current_user, uow, branch_name)

    if report_type == "trial_balance":
        tb_dict = ReportService.get_trial_balance(uow, branch_id=resolved_branch_id, as_of_date=as_of_date, start_date=start_date, end_date=end_date)
        df = tb_dict.get("dataframe", pd.DataFrame())
        filename = f"trial_balance_{datetime.now().strftime('%Y%m%d')}.csv"
    elif report_type == "savings":
        sav_dict = ReportService.get_savings_summary(uow, branch_id=resolved_branch_id, start_date=start_date, end_date=end_date, as_of_date=as_of_date, officer_name=officer_name if officer_name != "All Officers" else None, product_name=product_name if product_name != "All Products" else None)
        df = sav_dict.get("savers_dataframe", pd.DataFrame())
        filename = f"savings_summary_{datetime.now().strftime('%Y%m%d')}.csv"
    elif report_type == "repayments":
        rep_dict = ReportService.get_repayment_summary(uow, branch_id=resolved_branch_id, start_date=start_date, end_date=end_date, as_of_date=as_of_date, product_name=product_name if product_name != "All Products" else None, officer_name=officer_name if officer_name != "All Officers" else None)
        df = rep_dict.get("repayments_dataframe", pd.DataFrame())
        filename = f"repayments_summary_{datetime.now().strftime('%Y%m%d')}.csv"
    elif report_type == "loans":
        all_loans = _load_loans_df(uow)
        df = all_loans
        if scope_level == "BRANCH":
            df = df[df["Branch"] == current_user.branch] if "Branch" in df.columns else df
        elif scope_level == "AREA":
            if branch_name and branch_name not in ["All Assigned Branches (Consolidated Area View)", "All Branches", "All"]:
                df = df[df["Branch"] == branch_name] if "Branch" in df.columns else df
            else:
                df = df[df["Branch"].isin(branch_names)] if "Branch" in df.columns else df
        else:
            if branch_name and branch_name not in ["All Branches (Consolidated)", "All Branches", "All"]:
                df = df[df["Branch"] == branch_name] if "Branch" in df.columns else df
            elif _is_executive_admin(current_user) and "Branch" in df.columns:
                df = df[df["Branch"].isin(branch_names)]
        filename = f"raw_loans_{datetime.now().strftime('%Y%m%d')}.csv"
    elif report_type == "area_comparison":
        if isinstance(resolved_branch_id, list):
            assigned_ids = resolved_branch_id
        elif isinstance(resolved_branch_id, str) and resolved_branch_id:
            assigned_ids = [resolved_branch_id]
        else:
            assigned_ids = list(branch_name_to_id.values())
        area_dict = ReportService.get_area_branch_comparison(uow, assigned_branch_ids=assigned_ids, start_date=start_date, end_date=end_date, as_of_date=as_of_date)
        df = area_dict.get("dataframe", pd.DataFrame())
        filename = f"area_branch_comparison_{datetime.now().strftime('%Y%m%d')}.csv"
    else:
        raise HTTPException(status_code=400, detail=f"Unsupported report_type '{report_type}'.")

    csv_bytes = df.to_csv(index=False).encode('utf-8') if not df.empty else b""
    return StreamingResponse(
        io.BytesIO(csv_bytes),
        media_type="text/csv",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


# -----------------------------------------------------------------------------
# 9. Monthly Executive Parity Matrix & Financial Statements Suite
# -----------------------------------------------------------------------------

@router.get("/monthly-parity", response_model=MonthlyParityResponse)
def get_monthly_parity(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns the authoritative 14-metric Credit Officers Monthly Summary (Parity Matrix)
    comparing each Credit Officer side-by-side with Branch Total.
    Supports filtering by officer and product.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)

    result = ReportService.get_monthly_parity_matrix(uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name)
    return result


@router.get("/official-statements", response_model=MonthlyExecutiveStatementsResponse)
def get_official_statements(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns the Official Executive Trial Balance & Receipts/Payments Account
    modeled directly after the official paper reporting templates.
    Supports filtering by officer and product.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)

    result = ReportService.get_official_trial_balance_and_receipts_payments(
        uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name
    )
    return result


@router.get("/deposit-statement", response_model=DepositStatementData)
def get_deposit_statement(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns Statement A: Monthly Deposit Statement with cycle breakdown.
    Fully automated rollover from M-1 closing balances and M operational transactions.
    Supports filtering by officer and product.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)

    return ReportService.get_monthly_deposit_statement(
        uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name
    )


@router.get("/credit-statement", response_model=CreditStatementData)
def get_credit_statement(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns Statement B: Monthly Credit Statement with cycle breakdown.
    Fully automated rollover from M-1 closing balances and M operational transactions.
    Supports filtering by officer and product.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)

    return ReportService.get_monthly_credit_statement(
        uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name
    )


@router.get("/annex-1", response_model=Annex1ReportResponse)
def get_annex_1(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns Annex-1: Detailed Sundry Receipts and Operational Expenses breakdown.
    Direct statutory parity with Paper Images 4 & 8.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)

    return ReportService.get_annex_1_details(uow, branch_id=bid, year=year, month=month)


@router.get("/monthly-reconciliation")
def get_monthly_reconciliation(
    branch_name: Optional[str] = Query(None),
    branch_id: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Retrieves user-entered monthly bank statement reconciliation and treasury adjustments.
    Zero hardcoding.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_validated_branch_id(scope_level, resolved_branch_id, branch_id, uow)
    if not bid:
        raise HTTPException(status_code=400, detail="Unable to resolve branch.")

    data = ReportService.get_monthly_statement_reconciliation(uow, branch_id=bid, year=year, month=month)
    return {
        "branch_id": bid,
        "year": year,
        "month": month,
        "data": data
    }


@router.post("/monthly-reconciliation")
def save_monthly_reconciliation(
    payload: MonthlyReconciliationPayload,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Saves monthly bank statement reconciliation.
    - Branch Manager (1A): MAY ONLY enter external commercial bank statement fields
      (closing balance, bank charges, bank interest) during DRAFT/RETURNED. Any B/F,
      overdue, expense, or equity field returns HTTP 403.
    - Area Manager (unless ADMIN_LOCKED) & Admin / Super Admin: full reconciliation authority.
    - Operational override fields are always stripped so live GL & operational tables stay untampered.
    """
    _check_bf_reconciliation_write_permission(current_user, allow_bm_bank_statement=True)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)

    bid = _resolve_validated_branch_id(scope_level, resolved_branch_id, payload.branch_id, uow)
    if not bid:
        raise HTTPException(status_code=400, detail="Valid branch_id required.")

    # Lock & Role-Granularity Check
    norm_role = RBACScopeService.normalize_role(current_user.role)
    sub_state = MonthlyReportWorkflowService.get_submission_status(uow, bid, payload.year, payload.month)
    wf_status = str(sub_state.get("status") or "DRAFT").upper()
    if wf_status == "ADMIN_LOCKED" and norm_role != "Admin":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Period is locked by Head Office Administration and cannot be modified."
        )

    if norm_role == "Branch Manager":
        sanitized_data = _sanitize_bm_bank_statement_payload(
            uow,
            bid,
            payload.year,
            payload.month,
            dict(payload.data or {}),
            wf_status,
        )
    else:
        # Strip operational override fields so live ledger/operational tables remain untampered
        sanitized_data = dict(payload.data or {})
        for forbidden_key in (
            "disbursed_principal", "upfront_fees", "savings_deposits",
            "collections", "total_collections", "total_disbursed",
        ):
            sanitized_data.pop(forbidden_key, None)

    success = ReportService.save_monthly_statement_reconciliation(
        uow, branch_id=bid, year=payload.year, month=payload.month, data=sanitized_data
    )
    if not success:
        raise HTTPException(status_code=500, detail="Failed to save statement reconciliation.")

    # Return updated statements immediately (drop raw DataFrames / non-finite floats before JSON encoding)
    import math as _math
    updated_stmts = ReportService.get_official_trial_balance_and_receipts_payments(
        uow, branch_id=bid, year=payload.year, month=payload.month
    )

    def _json_safe(node: Any) -> Any:
        if isinstance(node, dict):
            return {k: _json_safe(v) for k, v in node.items() if k != "dataframe"}
        if isinstance(node, list):
            return [_json_safe(v) for v in node]
        if isinstance(node, float) and (_math.isnan(node) or _math.isinf(node)):
            return 0.0
        return node

    return {
        "status": "success",
        "message": "Monthly reconciliation saved successfully.",
        "statements": _json_safe(updated_stmts)
    }


@router.get("/export/monthly-parity-excel")
def export_monthly_parity_excel(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Exports a multi-sheet official executive financial report:
    Sheet 1: CO Monthly Summary
    Sheet 2: Official Trial Balance
    Sheet 3: Receipts & Payments
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)
    matrix_res = ReportService.get_monthly_parity_matrix(uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name)
    stmts_res = ReportService.get_official_trial_balance_and_receipts_payments(uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name)

    df_parity = matrix_res.get("dataframe", pd.DataFrame())
    df_tb = stmts_res.get("trial_balance", {}).get("dataframe", pd.DataFrame())
    df_rp = stmts_res.get("receipts_and_payments", {}).get("dataframe", pd.DataFrame())
    dep_rows = stmts_res.get("deposit_statement", {}).get("rows", [])
    df_dep = pd.DataFrame(dep_rows) if dep_rows else pd.DataFrame()
    credit_rows = stmts_res.get("credit_statement", {}).get("rows", [])
    df_credit = pd.DataFrame(credit_rows) if credit_rows else pd.DataFrame()

    annex1_res = ReportService.get_annex_1_details(uow, branch_id=bid, year=year, month=month)
    annex_rows = []
    for g in annex1_res.get("sundry_receipts_groups", []):
        for item in g.get("items", []):
            annex_rows.append({"Type": "Receipts", "Category": g["category_name"], "Code": item["code"], "Item": item["name"], "Amount": item["amount"]})
    if not annex_rows:
        for r in annex1_res.get("sundry_receipts", []):
            annex_rows.append({"Type": "Receipts", "Category": "Sundry Receipts", "Code": r["code"], "Item": r["name"], "Amount": r["amount"]})
    for g in annex1_res.get("sundry_payments_groups", []):
        for item in g.get("items", []):
            annex_rows.append({"Type": "Payments", "Category": g["category_name"], "Code": item["code"], "Item": item["name"], "Amount": item["amount"]})
    df_annex = pd.DataFrame(annex_rows) if annex_rows else pd.DataFrame()

    from api.routes.bm.cashbook import _build_monthly_ledger_dataframe, COL_RENAME_EXCEL
    b_label_raw = matrix_res.get("branch_name", "Branch")
    df_cb = _build_monthly_ledger_dataframe(uow, b_label_raw, month, year)
    df_cb_renamed = df_cb.rename(columns=COL_RENAME_EXCEL) if not df_cb.empty else pd.DataFrame()

    output = io.BytesIO()
    with pd.ExcelWriter(output, engine="openpyxl") as writer:
        if not df_dep.empty:
            df_dep.to_excel(writer, sheet_name="Deposit_Statement", index=False)
        if not df_credit.empty:
            df_credit.to_excel(writer, sheet_name="Credit_Statement", index=False)
        if not df_rp.empty:
            df_rp.to_excel(writer, sheet_name="Receipts_and_Payments", index=False)
        if not df_annex.empty:
            df_annex.to_excel(writer, sheet_name="Annex_1_Sundry", index=False)
        if not df_tb.empty:
            df_tb.to_excel(writer, sheet_name="Official_Trial_Balance", index=False)
        if not df_parity.empty:
            df_parity.to_excel(writer, sheet_name="CO_Monthly_Summary", index=False)
        if not df_cb_renamed.empty:
            df_cb_renamed.to_excel(writer, sheet_name="Monthly_Master_Cashbook", index=False)

    excel_bytes = output.getvalue()
    b_name = matrix_res.get("branch_name", "Branch").replace(" ", "_")
    filename = f"Executive_Monthly_Report_{b_name}_{year}_{month:02d}.xlsx"

    return StreamingResponse(
        io.BytesIO(excel_bytes),
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


@router.get("/export/monthly-parity-csv")
def export_monthly_parity_csv(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Exports the Monthly Parity Matrix table to CSV."""
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, year, month)
    matrix_res = ReportService.get_monthly_parity_matrix(uow, branch_id=bid, year=year, month=month, officer_name=officer_name, product_name=product_name)
    df_parity = matrix_res.get("dataframe", pd.DataFrame())

    csv_bytes = df_parity.to_csv(index=False).encode('utf-8') if not df_parity.empty else b""
    b_name = matrix_res.get("branch_name", "Branch").replace(" ", "_")
    filename = f"CO_Monthly_Summary_{b_name}_{year}_{month:02d}.csv"

    return StreamingResponse(
        io.BytesIO(csv_bytes),
        media_type="text/csv",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )



@router.get("/export/monthly-parity-pdf")
def export_monthly_parity_pdf(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    officer_name: Optional[str] = Query(None),
    product_name: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Exports an official paper-grade executive monthly financial statement PDF
    generated via PyMuPDF (fitz) matching statutory requirements.
    """
    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    y = year or datetime.now().year
    m = month or datetime.now().month
    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, y, m)

    pdf_bytes = ReportService.generate_monthly_executive_pdf(
        uow, branch_id=bid, year=y, month=m, officer_name=officer_name, product_name=product_name
    )

    matrix_res = ReportService.get_monthly_parity_matrix(uow, branch_id=bid, year=y, month=m, officer_name=officer_name, product_name=product_name)
    b_name = matrix_res.get("branch_name", "Branch").replace(" ", "_")
    filename = f"Official_Executive_Financial_Statement_{b_name}_{y}_{m:02d}.pdf"

    return StreamingResponse(
        io.BytesIO(pdf_bytes),
        media_type="application/pdf",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


@router.get("/export/monthly-cashbook-pdf")
def export_monthly_master_cashbook_pdf(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Exports printable Landscape A4 Monthly Master Cashbook PDF."""
    _check_reports_permission(current_user)
    _, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)
    y = year or datetime.now().year
    m = month or datetime.now().month
    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, y, m)

    pdf_bytes = ReportService.generate_monthly_master_cashbook_pdf(uow, branch_id=bid, year=y, month=m)
    res_b = uow.client.table("branches").select("name").eq("branch_id", bid).limit(1).execute()
    b_name = (res_b.data[0]["name"] if res_b.data else "Branch").replace(" ", "_")
    filename = f"Monthly_Master_Cashbook_{b_name}_{y}_{m:02d}.pdf"

    return StreamingResponse(
        io.BytesIO(pdf_bytes),
        media_type="application/pdf",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


@router.get("/export/monthly-cashbook-excel")
def export_monthly_master_cashbook_excel(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Exports Monthly Master Cashbook (.xlsx) cleanly for BM, AM, and Admin."""
    _check_reports_permission(current_user)
    _, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)
    y = year or datetime.now().year
    m = month or datetime.now().month
    bid = _resolve_admin_branch_for_period(uow, current_user, branch_name, resolved_branch_id, y, m)
    res_b = uow.client.table("branches").select("name").eq("branch_id", bid).limit(1).execute()
    selected_branch = res_b.data[0]["name"] if res_b.data else (branch_name or current_user.branch)

    from api.routes.bm.cashbook import _build_monthly_ledger_dataframe, COL_RENAME_EXCEL
    display_df = _build_monthly_ledger_dataframe(uow, selected_branch, m, y)
    display_df_renamed = display_df.rename(columns=COL_RENAME_EXCEL)
    if not display_df.empty:
        total_row = {}
        for col in display_df_renamed.columns:
            if col == "Date":
                total_row[col] = "MONTH TOTAL"
            elif col == "Opening Balance":
                total_row[col] = float(display_df["opening_balance"].iloc[0])
            elif col == "Closing Balance":
                total_row[col] = float(display_df["closing_balance"].iloc[-1])
            elif col == "Total Inflows":
                total_row[col] = float(display_df["opening_balance"].iloc[0]) + float(
                    (display_df["total_inflows"] - display_df["opening_balance"]).sum()
                )
            else:
                total_row[col] = float(display_df_renamed[col].sum())
        display_df_renamed = pd.concat([display_df_renamed, pd.DataFrame([total_row])], ignore_index=True)

    output = io.BytesIO()
    with pd.ExcelWriter(output, engine="openpyxl") as writer:
        display_df_renamed.to_excel(writer, sheet_name="Monthly_Master_Cashbook", index=False)
    output.seek(0)
    filename = f"Monthly_Master_Cashbook_{selected_branch.replace(' ', '_')}_{y}_{m:02d}.xlsx"

    return StreamingResponse(
        output,
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f"attachment; filename={filename}"}
    )


@router.post("/bank-reconciliation/post-bank-item")
def post_bank_reconciliation_item(
    payload: BankItemQuickPostRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Posts Bank Interest or Bank Charges directly to the General Ledger from Bank Reconciliation."""
    from services.idempotency_service import IdempotencyService
    _check_bf_reconciliation_write_permission(current_user, allow_bm_bank_statement=True)
    scope_level, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)
    bid = _resolve_validated_branch_id(scope_level, resolved_branch_id, payload.branch_id, uow)
    if not bid:
        raise HTTPException(status_code=400, detail="Valid branch is required.")

    try:
        tx_date = date.fromisoformat(str(payload.date)[:10])
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid date format. Use YYYY-MM-DD.")

    norm_role = RBACScopeService.normalize_role(current_user.role)
    sub_state = MonthlyReportWorkflowService.get_submission_status(uow, bid, tx_date.year, tx_date.month)
    wf_status = str(sub_state.get("status") or "DRAFT").upper()
    if wf_status == "ADMIN_LOCKED" and norm_role != "Admin":
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Period is locked and cannot be modified.")
    if norm_role == "Branch Manager" and wf_status not in ("DRAFT", "RETURNED", "RETURNED_FOR_CORRECTION", ""):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Monthly statement is submitted or locked.")

    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    res_b = uow.client.table("branches").select("name").eq("branch_id", bid).limit(1).execute()
    b_name = res_b.data[0]["name"] if res_b.data else (payload.branch_name or current_user.branch)

    from services.branch_treasury_request_service import BranchTreasuryRequestService
    req_payload = {
        "branch_id": bid,
        "date": tx_date.isoformat(),
        "entry_type": payload.entry_type,
        "amount": payload.amount,
        "bank_account_code": payload.bank_account_code,
        "reason": payload.reason,
        "reference": payload.reference,
    }

    def _run() -> Dict[str, Any]:
        tx_id = BranchTreasuryRequestService.post_bank_interest_or_charge(
            uow=uow,
            branch_id=bid,
            branch_name=b_name,
            posting_date=tx_date,
            entry_type=payload.entry_type,
            amount=payload.amount,
            bank_account_code=payload.bank_account_code,
            reason=payload.reason,
            actor_username=current_user.username,
            actor_role=current_user.role,
            reference=payload.reference,
            idempotency_key=idem_key,
        )
        return {
            "success": True,
            "treasury_id": tx_id,
            "message": f"{payload.entry_type.replace('_', ' ').title()} of NGN {payload.amount:,.2f} posted to General Ledger.",
        }

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bank_rec_post_item",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=bid,
        handler_fn=_run,
    )


@router.get("/fiscal-year-close/status")
def get_fiscal_year_close_status(
    branch_name: Optional[str] = Query(None),
    branch_id: Optional[str] = Query(None),
    fiscal_year: int = Query(...),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Returns Fiscal Year-End Close status for a branch/year."""
    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, branch_name)
    bid = _resolve_validated_branch_id(scope_level, resolved_branch_id, branch_id, uow)
    if not bid:
        raise HTTPException(status_code=400, detail="Valid branch is required.")
    from services.fiscal_close_service import FiscalCloseService
    return FiscalCloseService.get_fiscal_close_status(uow, bid, fiscal_year)


@router.post("/fiscal-year-close")
def execute_fiscal_year_close(
    payload: FiscalYearCloseRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Admin / Super Admin only: Closes Income & Expense accounts into Retained Earnings for a fiscal year."""
    _check_reports_write_permission(current_user)
    if (current_user.role or "").strip() not in ("Admin", "Super Admin"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access Denied: Only Head Office Administrators can execute Fiscal Year-End Close."
        )
    scope_level, resolved_branch_id, _, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)
    bid = _resolve_validated_branch_id(scope_level, resolved_branch_id, payload.branch_id, uow)
    if not bid:
        raise HTTPException(status_code=400, detail="Valid branch is required.")
    from services.fiscal_close_service import FiscalCloseService
    try:
        return FiscalCloseService.execute_fiscal_year_close(
            uow=uow,
            branch_id=bid,
            fiscal_year=payload.fiscal_year,
            actor_id=current_user.id,
            notes=payload.notes,
        )
    except ValueError as ve:
        raise HTTPException(status_code=400, detail=str(ve))
    except Exception as ex:
        raise HTTPException(status_code=500, detail=f"Fiscal year-end close failed: {ex}")


# -----------------------------------------------------------------------------
# 13. Three-Tier Month-End Report Workflow (BM -> AM -> Admin)
# -----------------------------------------------------------------------------

@router.get("/monthly-workflow/status", response_model=MonthlyWorkflowStatusResponse)
def get_monthly_workflow_status(
    branch_name: Optional[str] = Query(None),
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Retrieves month-end submission status, certified snapshot, and verification audit trail."""
    year = year or datetime.now().year
    month = month or datetime.now().month

    _check_reports_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, branch_name)

    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if not bid:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Branch not found.")

    res = MonthlyReportWorkflowService.get_submission_status(uow, bid, year, month)
    return MonthlyWorkflowStatusResponse(**res)


@router.post("/monthly-workflow/submit")
def submit_monthly_workflow(
    payload: MonthlyWorkflowSubmitRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Tier 1: Branch Manager verifies and submits the monthly report to the Area Manager."""
    _check_reports_write_permission(current_user)
    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)

    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if not bid:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Branch not found.")

    try:
        return MonthlyReportWorkflowService.submit_by_bm(
            uow=uow,
            bm_user_id=current_user.id,
            branch_id=bid,
            year=payload.year,
            month=payload.month,
            notes=payload.notes
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/monthly-workflow/endorse")
def endorse_monthly_workflow(
    payload: MonthlyWorkflowEndorseRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Tier 2: Area Manager reviews and endorses branch monthly report."""
    _check_reports_write_permission(current_user)
    role = (current_user.role or "").strip()
    if role not in ["AM", "Area Manager", "Admin", "Super Admin"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access Denied: Only Area Managers or Admins can endorse monthly reports.")

    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)
    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if not bid:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Branch not found.")

    try:
        return MonthlyReportWorkflowService.endorse_by_am(
            uow=uow,
            am_user_id=current_user.id,
            branch_id=bid,
            year=payload.year,
            month=payload.month,
            notes=payload.notes
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/monthly-workflow/return")
def return_monthly_workflow(
    payload: MonthlyWorkflowReturnRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Tier 2: Area Manager returns report to Branch Manager with audit query notes."""
    _check_reports_write_permission(current_user)
    role = (current_user.role or "").strip()
    if role not in ["AM", "Area Manager", "Admin", "Super Admin"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access Denied: Only Area Managers or Admins can query monthly reports.")

    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)
    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if not bid:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Branch not found.")

    try:
        return MonthlyReportWorkflowService.return_by_am(
            uow=uow,
            am_user_id=current_user.id,
            branch_id=bid,
            year=payload.year,
            month=payload.month,
            query_notes=payload.query_notes
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/monthly-workflow/seal-area")
def seal_area_monthly_workflow(
    payload: MonthlyWorkflowSealAreaRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Tier 2: Area Manager seals regional package once all assigned branches are endorsed."""
    _check_reports_write_permission(current_user)
    role = (current_user.role or "").strip()
    if role not in ["AM", "Area Manager", "Admin", "Super Admin"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access Denied: Only Area Managers or Admins can seal area monthly packages.")

    try:
        return MonthlyReportWorkflowService.seal_area_monthly_package(
            uow=uow,
            am_user_id=current_user.id,
            area_name=payload.area_name,
            year=payload.year,
            month=payload.month,
            notes=payload.notes
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.post("/monthly-workflow/lock")
def lock_monthly_workflow(
    payload: MonthlyWorkflowLockRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """Tier 3: Executive Admin locks and archives monthly report in institutional records."""
    _check_reports_write_permission(current_user)
    role = (current_user.role or "").strip()
    if role not in ["Admin", "Super Admin"]:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access Denied: Only Administrators can execute institutional lock.")

    scope_level, resolved_branch_id, branch_names, _ = _resolve_scope_and_branches(current_user, uow, payload.branch_name)
    bid = _resolve_single_branch_id(resolved_branch_id, uow)
    if not bid:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Branch not found.")

    try:
        return MonthlyReportWorkflowService.lock_by_admin(
            uow=uow,
            admin_user_id=current_user.id,
            branch_id=bid,
            year=payload.year,
            month=payload.month,
            notes=payload.notes
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.get("/monthly-workflow/pending-am", response_model=List[MonthlyWorkflowPendingBranchItem])
def get_pending_am_monthly_submissions(
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Fetches branch monthly submission statuses across all supervised branches.
    Head Office Admin/Executive users see all operational branches with live metrics and status badges.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    norm_role = RBACScopeService.normalize_role_or_none(current_user.role)
    if norm_role not in ("Area Manager", "Admin", "Director", "Auditor", "Account Manager"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Access Denied: Only Area Managers or Head Office roles can access supervised submissions.")

    try:
        items = MonthlyReportWorkflowService.get_pending_am_submissions(
            uow=uow,
            am_user_id=current_user.id,
            year=year,
            month=month,
            only_am_signed=False,
        )
        return [MonthlyWorkflowPendingBranchItem(**item) for item in items]
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


@router.get("/monthly-workflow/admin-signed", response_model=List[MonthlyWorkflowPendingBranchItem])
def get_admin_signed_monthly_submissions(
    year: Optional[int] = Query(None),
    month: Optional[int] = Query(None),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Head Office Executive Reports queue: returns all operational branches for the period
    (both workflow-submitted/signed and live DRAFT previews) so HO controls all branch reporting.
    """
    year = year or datetime.now().year
    month = month or datetime.now().month

    norm_role = RBACScopeService.normalize_role_or_none(current_user.role)
    if norm_role not in ("Admin", "Director", "Auditor", "Account Manager"):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Access Denied: Executive role required to inspect Head Office submissions.",
        )

    try:
        items = MonthlyReportWorkflowService.get_admin_signed_submissions(
            uow=uow,
            admin_user_id=current_user.id,
            year=year,
            month=month,
        )
        return [MonthlyWorkflowPendingBranchItem(**item) for item in items]
    except Exception as e:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(e))


