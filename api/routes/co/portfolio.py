"""
CO Portfolio & 360° Client Dossier Route Adapter.
Authoritative endpoints for hierarchical portfolio analytics and client drilldown (app.py L12192–13178).
"""
import calendar
from typing import Optional, Dict, Any, List
from datetime import date, datetime, timedelta
import pandas as pd
from fastapi import APIRouter, Depends, Query, HTTPException, status
from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, get_current_scope, CurrentUser, check_branch_access
from api.schemas.portfolio import (
    PortfolioOverviewResponse,
    ClientDossierResponse,
    ChangeClientStatusRequest,
    DossierReversalRequest,
    TransferClientRequest,
    TransferClientResponse,
    AcceptTransferRequest,
    IncomingTransferItem,
    FilterOptions,
    PortfolioMetrics,
    GroupPortfolioItem,
    ClientPortfolioItem
)
from services.rbac_scope_service import RBACScope, RBACScopeService
from services.portfolio_service import PortfolioService, STATUS_UUID_TO_NAME
from services.client_status_service import ClientStatusService
from services.client_service import ClientService
from services.correction_service import CorrectionService
from services.business_date_service import BusinessDateService
from services.client_risk_rating_service import ClientRiskRatingService

router = APIRouter(prefix="/api/v1/co/portfolio", tags=["CO Portfolio"])


@router.get("", response_model=PortfolioOverviewResponse)
@router.get("/", response_model=PortfolioOverviewResponse)
def get_portfolio_overview(
    branch: Optional[str] = Query(None, description="Branch filter"),
    officer: Optional[str] = Query(None, description="Credit officer filter"),
    group: Optional[str] = Query(None, description="Solidarity group filter"),
    product: Optional[str] = Query(None, description="Loan product filter"),
    time_period: Optional[str] = Query("Current Month", description="Time period preset"),
    start_date_param: Optional[str] = Query(None, alias="start_date"),
    end_date_param: Optional[str] = Query(None, alias="end_date"),
    current_user: CurrentUser = Depends(get_current_user),
    scope: RBACScope = Depends(get_current_scope),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns role-scoped portfolio intelligence, category breakdown, group matrix,
    client list, group summary, and filter options (1:1 with app.py L12192–12716).
    """
    sel_branch = branch if branch and branch != "All" else None
    b_date_scope = None
    if sel_branch:
        try:
            b_date_scope = uow.loans._resolve_branch_id(sel_branch) or sel_branch
        except Exception:
            b_date_scope = sel_branch
    elif getattr(scope, "branch_id", None) or getattr(current_user, "branch_id", None):
        b_date_scope = getattr(scope, "branch_id", None) or getattr(current_user, "branch_id", None)

    today = BusinessDateService.get_business_date(uow, b_date_scope) if b_date_scope else date.today()
    start_date = today
    end_date = today

    period = time_period or "Current Month"
    if period == "Today":
        start_date = today
        end_date = today
    elif period == "Yesterday":
        yesterday = today - timedelta(days=1)
        start_date = yesterday
        end_date = yesterday
    elif period == "Current Month":
        start_date = today.replace(day=1)
        _, last_day = calendar.monthrange(today.year, today.month)
        end_date = today.replace(day=last_day)
    elif period == "Last Month":
        first = today.replace(day=1)
        last_month = first - timedelta(days=1)
        start_date = last_month.replace(day=1)
        end_date = last_month
    elif period == "Custom Date Range":
        if start_date_param:
            try: start_date = date.fromisoformat(start_date_param)
            except ValueError: pass
        if end_date_param:
            try: end_date = date.fromisoformat(end_date_param)
            except ValueError: pass

    # Resolve Scope & Filters
    sel_officer = officer if officer and officer != "All" else None
    sel_group = group if group and group != "All" else None
    sel_product = product if product and product != "All" else None

    # Load Scoped Data via authoritative PortfolioService
    p_data = PortfolioService.get_portfolio_data_for_scope(
        uow=uow,
        scope=scope,
        selected_branch=sel_branch,
        selected_officer=sel_officer,
        selected_group=sel_group,
        selected_product=sel_product,
        start_date=start_date,
        end_date=end_date
    )

    p_sum = p_data.get("summary", {})
    cat_sum = p_data.get("category_summary", {})
    
    # Convert DataFrames to clean records
    def _df_to_records(df):
        if isinstance(df, pd.DataFrame):
            if df.empty: return []
            return df.fillna("").to_dict(orient="records")
        if isinstance(df, list): return df
        return []

    group_matrix_records = _df_to_records(p_data.get("group_matrix"))
    client_table_records = _df_to_records(p_data.get("client_table"))
    group_table_records = _df_to_records(p_data.get("group_table"))
    payoff_excess_records = _df_to_records(p_data.get("payoff_excess_table"))
    overdue_recovery_records = _df_to_records(p_data.get("overdue_recovery_table"))
    client_codes = p_data.get("client_codes", [])
    client_lookup = p_data.get("client_lookup", {})

    # Extract Filter Options matching Streamlit L12235–12433
    available_branches = ["All"]
    available_officers = [{"label": "All", "username": "All", "id": ""}]
    allowed_products = ["All"]
    available_groups = ["All"]

    try:
        # Branches
        if scope.scope_level in ("OFFICER", "BRANCH"):
            available_branches = [scope.branch_name] if scope.branch_name else ([current_user.branch] if current_user.branch else [])
        elif scope.scope_level == "REGION":
            available_branches = ["All"] + sorted([b for b in scope.assigned_branch_names if b])
        else:
            from config.roles import is_operational_branch_row
            res_b = uow.client.table("branches").select("name, code, is_operational").execute()
            b_names = sorted(list(set(b["name"] for b in (res_b.data or []) if b.get("name") and is_operational_branch_row(b))))
            available_branches += b_names
    except Exception:
        pass

    try:
        # Officers
        if scope.scope_level == "OFFICER":
            co_name = scope.username or current_user.username
            co_display = f"{co_name} — {current_user.full_name}" if current_user.full_name else co_name
            available_officers = [{"label": co_display, "username": co_name, "id": str(scope.user_id or current_user.id or "")}]
        else:
            q_off = uow.client.table("user_roles") \
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)") \
                .eq("roles.name", "Credit Officer") \
                .eq("app_users.is_active", True)
            if scope.scope_level == "BRANCH" and scope.branch_id:
                q_off = q_off.eq("app_users.branch_id", scope.branch_id)
            elif scope.scope_level == "REGION":
                if scope.assigned_branch_ids:
                    q_off = q_off.in_("app_users.branch_id", scope.assigned_branch_ids)
                else:
                    q_off = q_off.eq("app_users.branch_id", "00000000-0000-0000-0000-000000000000")
            elif scope.scope_level == "BRANCH":
                q_off = q_off.eq("app_users.branch_id", "00000000-0000-0000-0000-000000000000")
            res_off = q_off.execute()
            for r in (res_off.data or []):
                o = r.get("app_users") or {}
                u_name = o.get("username")
                f_name = o.get("full_name")
                u_id = o.get("id")
                if u_name:
                    lbl = f"{u_name} — {f_name}" if f_name else u_name
                    available_officers.append({"label": lbl, "username": u_name, "id": str(u_id or "")})
    except Exception:
        pass

    try:
        # Resolve target officer to filter assigned products (Streamlit app.py L12384-12400)
        target_username = sel_officer if (sel_officer and sel_officer != "All") else (scope.username if scope.role in ["CO", "Credit Officer", "Officer"] else None)
        allowed_p = []
        if target_username:
            u_res = uow.client.table("app_users").select("extra_fields").eq("username", target_username).execute()
            if u_res.data:
                extra = u_res.data[0].get("extra_fields") or {}
                allowed_p = extra.get("allowed_products", [])

        # Products
        p_res = uow.client.table("loan_products").select("name").execute()
        prods = sorted(list(set(p["name"] for p in (p_res.data or []) if p.get("name"))))
        if allowed_p and isinstance(allowed_p, list) and len(allowed_p) > 0:
            prods = [p for p in prods if p in allowed_p]
        allowed_products += prods
    except Exception:
        pass

    try:
        # Groups (fail-closed)
        g_q = uow.client.table("groups").select("group_id, name, group_number, meeting_day, officer_id, branch_id")
        g_q = RBACScopeService.apply_scope_to_query(g_q, scope, branch_col="branch_id", officer_col="officer_id")
        g_res = g_q.execute()
        g_list = g_res.data or []
        for g in g_list:
            gn = g.get("name")
            if gn and gn not in available_groups:
                available_groups.append(gn)
    except Exception:
        pass

    # Build transfer options strictly according to RBAC scope (no cross-branch leakage)
    transfer_branches = []
    transfer_officers = []
    transfer_groups = []

    if scope.scope_level != "OFFICER":
        try:
            from config.roles import is_operational_branch_row
            res_tb = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).order("name").execute()
            for b in (res_tb.data or []):
                b_uid = str(b.get("branch_id") or "")
                if not (b.get("name") and is_operational_branch_row(b)):
                    continue
                if scope.scope_level == "BRANCH" and scope.branch_id and b_uid != str(scope.branch_id):
                    continue
                if scope.scope_level == "REGION" and scope.assigned_branch_ids and b_uid not in scope.assigned_branch_ids:
                    continue
                transfer_branches.append({
                    "branch_id": b_uid,
                    "name": str(b.get("name")),
                    "code": str(b.get("code") or "")
                })
        except Exception:
            pass

        try:
            q_toff = uow.client.table("user_roles") \
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)") \
                .eq("roles.name", "Credit Officer") \
                .eq("app_users.is_active", True)
            if scope.scope_level == "BRANCH" and scope.branch_id:
                q_toff = q_toff.eq("app_users.branch_id", scope.branch_id)
            elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                q_toff = q_toff.in_("app_users.branch_id", scope.assigned_branch_ids)
            res_toff = q_toff.execute()
            for r in (res_toff.data or []):
                u = r.get("app_users") or {}
                uid = u.get("id")
                if uid:
                    fn = u.get("full_name") or u.get("username") or "Officer"
                    transfer_officers.append({
                        "officer_id": str(uid),
                        "name": fn,
                        "username": u.get("username") or "",
                        "branch_id": str(u.get("branch_id") or "")
                    })
        except Exception:
            pass

        try:
            g_q_t = uow.client.table("groups").select("group_id, name, branch_id, officer_id")
            if scope.scope_level == "BRANCH" and scope.branch_id:
                g_q_t = g_q_t.eq("branch_id", scope.branch_id)
            elif scope.scope_level == "REGION" and scope.assigned_branch_ids:
                g_q_t = g_q_t.in_("branch_id", scope.assigned_branch_ids)
            g_all_res = g_q_t.execute()
            for g in (g_all_res.data or []):
                gid = g.get("group_id")
                if gid:
                    transfer_groups.append({
                        "group_id": str(gid),
                        "name": str(g.get("name") or "Group"),
                        "branch_id": str(g.get("branch_id") or ""),
                        "officer_id": str(g.get("officer_id") or "")
                    })
        except Exception:
            pass

    # Build backward-compatible items
    group_items = []
    for g in group_table_records:
        group_items.append(GroupPortfolioItem(
            group_name=str(g.get("Group Name") or "Ungrouped"),
            total_clients=int(g.get("Total Clients") or 0),
            total_savings_balance=float(g.get("Total Savings Balance") or 0.0),
            total_active_loan=float(g.get("Total Active Loan") or 0.0),
            total_outstanding_balance=float(g.get("Total Outstanding Balance") or 0.0),
            total_fixed_repayment=float(g.get("Total Fixed Repayment") or 0.0),
            total_paid=float(g.get("Total Paid") or 0.0)
        ))

    client_items = []
    for c in client_table_records:
        client_items.append(ClientPortfolioItem(
            client_id=str(c.get("Client ID") or ""),
            client_code=str(c.get("Client Code") or ""),
            client_name=str(c.get("Client Name") or "Unknown"),
            group_name=str(c.get("Group") or "Ungrouped"),
            savings_balance=float(c.get("Savings Balance") or 0.0),
            active_loan=float(c.get("Active Loan") or 0.0),
            outstanding_balance=float(c.get("Outstanding Balance") or 0.0),
            status=str(c.get("Status") or "Unknown")
        ))

    return PortfolioOverviewResponse(
        summary=p_sum,
        category_summary=cat_sum,
        group_matrix=group_matrix_records,
        client_table=client_table_records,
        group_table=group_table_records,
        payoff_excess_table=payoff_excess_records,
        overdue_recovery_table=overdue_recovery_records,
        client_codes=client_codes,
        client_lookup=client_lookup,
        filter_options=FilterOptions(
            available_branches=available_branches,
            available_officers=available_officers,
            allowed_products=allowed_products,
            available_products=allowed_products,
            available_groups=available_groups,
            time_periods=["Today", "Yesterday", "Current Month", "Last Month", "Custom Date Range"]
        ),
        transfer_options={
            "branches": transfer_branches,
            "officers": transfer_officers,
            "groups": transfer_groups
        },
        metrics=PortfolioMetrics(
            total_clients=int(p_sum.get("total_clients") or (p_data.get("metrics", {}).get("total_clients") if isinstance(p_data.get("metrics"), dict) else 0) or 0),
            total_active_credit=float(p_sum.get("total_active_credit") or (p_data.get("metrics", {}).get("total_active_credit") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            total_outstanding=float(p_sum.get("total_outstanding_balance") or (p_data.get("metrics", {}).get("total_outstanding") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            total_fixed_repayment=float(p_sum.get("total_expected_repayment") or (p_data.get("metrics", {}).get("total_fixed_repayment") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            total_paid=float(p_sum.get("total_savings_deposit") or (p_data.get("metrics", {}).get("total_paid") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            collection_rate=float((p_data.get("metrics", {}).get("collection_rate") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            par_30_amount=float(p_sum.get("overdue", {}).get("amount") or (p_data.get("metrics", {}).get("par_30_amount") if isinstance(p_data.get("metrics"), dict) else 0.0) or 0.0),
            par_30_count=int(p_sum.get("overdue", {}).get("count") or (p_data.get("metrics", {}).get("par_30_count") if isinstance(p_data.get("metrics"), dict) else 0) or 0)
        ),
        groups=group_items,
        clients=client_items
    )


@router.get("/dossier", response_model=ClientDossierResponse)
def get_client_dossier(
    client_code: str = Query(..., description="Client code to inspect"),
    scope: RBACScope = Depends(get_current_scope),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns 360° authorized client dossier drilldown across 7 dimensions (app.py L12717–13178):
    Customer profile, Guarantor, Loan history, Repayment ledger, Savings ledger with running balance,
    Collection compliance history, Lifecycle status with manual transition history, and Audit log.
    """
    dd = PortfolioService.get_client_360_drilldown(uow=uow, client_id=client_code, scope=scope)
    c_info = dd.get("customer_info", {})
    if not c_info or not (c_info.get("client_id") or c_info.get("id")):
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"Client '{client_code}' not found.")

    # Authorize client dossier access according to scope boundaries
    client_branch_id = c_info.get("branch_id")
    client_officer_id = c_info.get("officer_id")

    if scope.scope_level == "OFFICER":
        if scope.user_id and client_officer_id and str(scope.user_id) != str(client_officer_id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Forbidden: You can only view dossiers for clients assigned to your portfolio."
            )
    elif scope.scope_level == "BRANCH":
        if scope.branch_id and client_branch_id and str(scope.branch_id) != str(client_branch_id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Forbidden: You cannot view dossiers for clients belonging to another branch."
            )
    elif scope.scope_level == "REGION":
        if client_branch_id and str(client_branch_id) not in scope.assigned_branch_ids:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Forbidden: You cannot view dossiers for clients outside your supervisory area."
            )

    cur_cid = c_info.get("client_id") or c_info.get("id") or client_code
    l_hist = dd.get("loan_history", pd.DataFrame())
    r_hist = dd.get("repayment_history", pd.DataFrame())
    s_hist = dd.get("savings_history", pd.DataFrame())
    c_perf = dd.get("collection_history", pd.DataFrame())
    a_hist = dd.get("audit_history", pd.DataFrame())
    l_sched = dd.get("loan_schedule", pd.DataFrame())

    # 1. Executive Banner Metrics (BR-CLI-005: exclude settled zero-balance loans)
    c_active_credit = 0.0
    c_remaining_balance = 0.0
    c_total_paid = 0.0
    primary_loan_id = None
    latest_loan_id = None
    if isinstance(l_hist, pd.DataFrame) and not l_hist.empty:
        for _, l_row in l_hist.iterrows():
            lid = str(l_row.get("loan_id", ""))
            if not latest_loan_id and lid:
                latest_loan_id = lid
            if str(l_row.get("status", "")).upper() in ["ACTIVE", "APPROVED", "DISBURSED", "DEFAULTER"]:
                a_cred = float(l_row.get("active_credit") or 0.0)
                t_due = float(l_row.get("total_due") if l_row.get("total_due") is not None else a_cred)
                p_paid = 0.0
                if isinstance(r_hist, pd.DataFrame) and not r_hist.empty and "loan_id" in r_hist.columns:
                    p_paid = float(r_hist[r_hist["loan_id"].astype(str) == lid]["amount_paid"].sum())
                elif isinstance(r_hist, pd.DataFrame) and not r_hist.empty and "amount_paid" in r_hist.columns:
                    p_paid = float(r_hist["amount_paid"].sum())
                rem = max(0.0, t_due - p_paid)
                if rem > 0.0:
                    c_active_credit += a_cred
                    c_remaining_balance += rem
                    if not primary_loan_id and lid:
                        primary_loan_id = lid
                c_total_paid += ((a_cred - t_due) + p_paid)

    # Deduplicate legacy rows when OPENING-SAVINGS-BF exists, then compute chronological running balance
    filtered_savings_recs = []
    if isinstance(s_hist, pd.DataFrame) and not s_hist.empty:
        raw_sav_recs = s_hist.to_dict(orient="records")
        has_opening_bf = any(str(r.get("reference") or "") == "OPENING-SAVINGS-BF" for r in raw_sav_recs)
        for s_r in raw_sav_recs:
            ref = str(s_r.get("reference") or "")
            rem_s = str(s_r.get("remarks") or "").lower()
            p_dt = str(s_r.get("posting_date") or "")[:10]
            if has_opening_bf and (
                ref.startswith("ONBOARDING")
                or "onboarding" in rem_s
                or p_dt == "1970-01-01"
                or (ref != "OPENING-SAVINGS-BF" and p_dt < "2026-08-31")
            ):
                continue
            filtered_savings_recs.append(s_r)

    c_savings_balance = sum(
        float(r.get("deposit_amount") or 0.0) - float(r.get("withdrawal_amount") or 0.0)
        for r in filtered_savings_recs
    )

    c_status_label = "Active Loan" if c_remaining_balance > 0 else ("Fully Settled" if (isinstance(l_hist, pd.DataFrame) and not l_hist.empty) else "No Active Loans")

    # 2. Guarantor Info (Streamlit L12782–12862)
    g_name = "N/A"
    g_phone = "N/A"
    g_rel = "N/A"
    g_pic = ""
    if isinstance(l_hist, pd.DataFrame) and not l_hist.empty:
        for _, l_row in l_hist.iterrows():
            ext = l_row.get("extra_fields") or {}
            if isinstance(ext, str):
                import json
                try: ext = json.loads(ext)
                except: ext = {}
            if ext.get("guarantor_name"):
                g_name = ext.get("guarantor_name", "N/A")
                g_phone = ext.get("guarantor_phone", "N/A")
                g_rel = ext.get("guarantor_relationship", "Guarantor")
                g_pic = l_row.get("guarantor_passport_url", "")
                break

    if g_name == "N/A" and c_info.get("next_of_kin"):
        nok = c_info.get("next_of_kin")
        if isinstance(nok, dict):
            g_name = str(nok.get("name") or "N/A")
            g_phone = str(nok.get("phone") or "N/A")
            g_rel = str(nok.get("relationship") or "Next of Kin")

    # 3. Formatted Loan History (Streamlit L12864–12906)
    loan_history_rows = []
    if isinstance(l_hist, pd.DataFrame) and not l_hist.empty:
        paid_map = {}
        if isinstance(r_hist, pd.DataFrame) and not r_hist.empty and "loan_id" in r_hist.columns:
            paid_map = r_hist.groupby("loan_id")["amount_paid"].sum().to_dict()

        for _, row in l_hist.iterrows():
            lid = str(row.get("loan_id", ""))
            a_cred = float(row.get("active_credit") or 0.0)
            t_due = float(row.get("total_due") if row.get("total_due") is not None else a_cred)
            p_paid = float(paid_map.get(row.get("loan_id"), 0.0))
            rem_bal = max(0.0, t_due - p_paid)
            prod = row.get("loan_products", {}).get("name", "Standard") if isinstance(row.get("loan_products"), dict) else "Standard"

            loan_history_rows.append({
                "loan_id": lid,
                "disbursement_date": str(row.get("date") or row.get("disbursement_date") or "")[:10],
                "product": prod,
                "product_name": prod,
                "category": str(row.get("product_category") or "Standard"),
                "principal": float(row.get("loan_amount") or 0.0),
                "loan_principal": float(row.get("loan_amount") or 0.0),
                "active_credit": a_cred,
                "expected_installment": float(row.get("loan_repay") or 0.0),
                "remaining_balance": rem_bal,
                "status": str(row.get("status") or "Unknown")
            })

    # 4. Formatted Repayment Ledger (Streamlit L12908–12962)
    repayment_rows = []
    if isinstance(r_hist, pd.DataFrame) and not r_hist.empty:
        reversed_targets = set()
        for _, row in r_hist.iterrows():
            note_str = str(row.get("note") or "")
            amt = float(row.get("amount_paid") or 0.0)
            if amt < 0 or "REVERSAL of" in note_str:
                if "REVERSAL of " in note_str:
                    try:
                        target_id = note_str.split("REVERSAL of ")[1].split(".")[0].split(" ")[0].strip()
                        if target_id:
                            reversed_targets.add(target_id)
                    except Exception:
                        pass

        for _, row in r_hist.iterrows():
            rid = str(row.get("id") or "")
            amt = float(row.get("amount_paid") or 0.0)
            note_str = str(row.get("note") or "")
            is_rev = (amt < 0) or ("REVERSAL of" in note_str) or (rid in reversed_targets)
            repayment_rows.append({
                "id": rid,
                "repayment_id": rid,
                "date": str(row.get("date") or "")[:10],
                "amount_collected": amt,
                "status": "REVERSED" if is_rev else str(row.get("payment_status") or "UNRECORDED"),
                "transaction_type": str(row.get("transaction_type") or "Repayment"),
                "notes": note_str,
                "is_reversed": is_rev
            })

    # 5. Formatted Savings Ledger with true chronological Running Balance (newest-first display)
    savings_rows = []
    if filtered_savings_recs:
        reversed_sav_targets = set()
        for row in filtered_savings_recs:
            rem_str = str(row.get("remarks") or "")
            dep = float(row.get("deposit_amount") or 0.0)
            if dep < 0 or "REVERSAL of" in rem_str:
                if "REVERSAL of " in rem_str:
                    try:
                        target_id = rem_str.split("REVERSAL of ")[1].split(".")[0].split(" ")[0].strip()
                        if target_id:
                            reversed_sav_targets.add(target_id)
                    except Exception:
                        pass

        chrono_sav = sorted(
            filtered_savings_recs,
            key=lambda x: (
                str(x.get("posting_date") or "")[:10],
                str(x.get("created_at") or ""),
                str(x.get("id") or ""),
            ),
        )
        running_bal = 0.0
        chrono_rows = []
        for row in chrono_sav:
            dep = float(row.get("deposit_amount") or 0.0)
            wth = float(row.get("withdrawal_amount") or 0.0)
            rem_str = str(row.get("remarks") or "")
            sid = str(row.get("id") or "")
            is_rev = (dep < 0) or ("REVERSAL of" in rem_str) or (sid in reversed_sav_targets)
            running_bal += (dep - wth)
            chrono_rows.append({
                "id": sid,
                "date": str(row.get("posting_date") or "")[:10],
                "deposit": dep,
                "withdrawal": wth,
                "net_balance": running_bal,
                "remarks": rem_str,
                "is_reversed": is_rev
            })
        savings_rows = list(reversed(chrono_rows))

    eval_date = date.today()
    if client_branch_id:
        try:
            eval_date = BusinessDateService.get_business_date(uow, str(client_branch_id))
        except Exception:
            eval_date = date.today()
    eval_date_str = eval_date.isoformat()
    target_rating_loan_id = primary_loan_id or latest_loan_id

    # 6. Meeting Collection History & Compliance (Streamlit L12991–13081)
    coll_metrics = {"total_expected": 0.0, "total_collected": 0.0, "variance": 0.0, "collection_variance": 0.0, "compliance_rate": 0.0}
    coll_rows = []
    if isinstance(c_perf, pd.DataFrame) and not c_perf.empty:
        for _, row in c_perf.iterrows():
            exp_val = float(row.get("expected_amount") or row.get("Expected") or 0.0)
            paid_val = float(row.get("amount_paid") or row.get("collected_amount") or row.get("Paid") or 0.0)
            raw_st = str(row.get("status") or row.get("collection_status") or "").upper()
            st_badge = "PAID" if (raw_st in ["PAID", "COMPLETE"] or (exp_val > 0 and paid_val >= exp_val)) else ("PART PAYMENT" if (raw_st in ["PART_PAYMENT", "PARTIAL"] or (paid_val > 0 and paid_val < exp_val)) else "NOT PAID")
            
            coll_rows.append({
                "meeting_date": str(row.get("meeting_date") or row.get("date") or "")[:10],
                "expected": exp_val,
                "expected_amount": exp_val,
                "collected": paid_val,
                "amount_paid": paid_val,
                "variance": max(0.0, exp_val - paid_val),
                "compliance_status": st_badge,
                "officer_name": str(row.get("officer_name") or c_info.get("officer_name") or "Unassigned"),
                "remarks": str(row.get("remarks") or row.get("note") or "Meeting collection")
            })

    # Authoritative fallback to repayments if collection performance table yielded no records
    if not coll_rows and isinstance(r_hist, pd.DataFrame) and not r_hist.empty:
        for _, row in r_hist.iterrows():
            paid_val = float(row.get("amount_paid") or 0.0)
            exp_val = float(row.get("expected_amount") or 0.0)
            raw_st = str(row.get("payment_status") or "").upper()
            st_badge = "PAID" if (raw_st in ["PAID", "COMPLETE"] or (exp_val > 0 and paid_val >= exp_val)) else ("PART PAYMENT" if (raw_st in ["PART_PAYMENT", "PARTIAL"] or (paid_val > 0 and paid_val < exp_val)) else "NOT PAID")
            coll_rows.append({
                "meeting_date": str(row.get("date") or row.get("created_at") or "")[:10],
                "expected": exp_val,
                "expected_amount": exp_val,
                "collected": paid_val,
                "amount_paid": paid_val,
                "variance": max(0.0, exp_val - paid_val),
                "compliance_status": st_badge,
                "officer_name": str(c_info.get("officer_name") or "Unassigned"),
                "remarks": str(row.get("note") or row.get("transaction_type") or "Meeting collection")
            })

    # Reconcile elapsed loan_schedule installments that were never logged in collection_performance
    if isinstance(l_sched, pd.DataFrame) and not l_sched.empty:
        sched_for_comp = l_sched
        if target_rating_loan_id and "loan_id" in l_sched.columns:
            filtered_sched = l_sched[l_sched["loan_id"].astype(str) == str(target_rating_loan_id)]
            if not filtered_sched.empty:
                sched_for_comp = filtered_sched
        recorded_dates = {str(r.get("meeting_date") or "")[:10] for r in coll_rows if r.get("meeting_date")}
        for _, s_row in sched_for_comp.iterrows():
            due_dt_str = str(s_row.get("due_date") or "").split("T")[0][:10]
            if not due_dt_str or due_dt_str >= eval_date_str or due_dt_str in recorded_dates:
                continue
            t_due = float(s_row.get("total_due") or 0.0)
            p_amt = float(s_row.get("paid_amount") or 0.0)
            if t_due > 0 and p_amt >= (t_due - 0.01):
                st_badge = "PAID"
                rem_txt = "Scheduled installment settled"
            elif p_amt > 0.01:
                st_badge = "PART PAYMENT"
                rem_txt = "Partial payment on scheduled installment"
            else:
                st_badge = "NOT PAID"
                rem_txt = "Missed scheduled installment"
            recorded_dates.add(due_dt_str)
            coll_rows.append({
                "meeting_date": due_dt_str,
                "expected": t_due,
                "expected_amount": t_due,
                "collected": p_amt,
                "amount_paid": p_amt,
                "variance": max(0.0, t_due - p_amt),
                "compliance_status": st_badge,
                "officer_name": str(c_info.get("officer_name") or "Unassigned"),
                "remarks": rem_txt,
            })

    coll_rows.sort(key=lambda x: str(x.get("meeting_date") or ""), reverse=True)

    tot_exp = sum(r["expected"] for r in coll_rows)
    tot_paid = sum(r["collected"] for r in coll_rows)
    tot_var = max(0.0, tot_exp - tot_paid)
    comp_pct = (tot_paid / tot_exp * 100.0) if tot_exp > 0 else 0.0

    coll_metrics = {
        "total_expected": tot_exp,
        "total_collected": tot_paid,
        "variance": tot_var,
        "collection_variance": tot_var,
        "compliance_rate": round(comp_pct, 1)
    }

    # 7. Lifecycle Status & Audit History (Streamlit L13083–13176)
    curr_status_res = uow.client.table("clients").select("status, status_id, status_changed_at, status_note, client_statuses(name, color_code, icon)").eq("client_id", cur_cid).execute()
    curr_rec = curr_status_res.data[0] if curr_status_res.data else {}
    cs_dict = curr_rec.get("client_statuses") or {}
    raw_status_name = cs_dict.get("name") or curr_rec.get("status") or "Unknown"
    resolved_curr_status = STATUS_UUID_TO_NAME.get(raw_status_name, raw_status_name)

    history_records = ClientStatusService.get_client_history(uow, str(cur_cid))
    h_rows = []
    for h in (history_records or []):
        old_st = h.get("old_status_name") or (h.get("old_status") or {}).get("name", "Initial")
        new_st = h.get("new_status_name") or (h.get("new_status") or {}).get("name", "N/A")
        changer_name = (h.get("changer") or {}).get("full_name") or "System / Officer"
        dt_str = str(h.get("changed_at", ""))[:19].replace("T", " ")
        h_rows.append({
            "date_time": dt_str,
            "changed_at": dt_str,
            "previous_status": old_st,
            "from_status": old_st,
            "new_status": new_st,
            "to_status": new_st,
            "trigger": h.get("trigger_type", "MANUAL"),
            "reason": h.get("reason", "N/A"),
            "changed_by": changer_name
        })

    audit_records = []
    if isinstance(a_hist, pd.DataFrame) and not a_hist.empty:
        for _, a_row in a_hist.iterrows():
            ts = str(a_row.get("created_at") or a_row.get("timestamp") or "")[:19].replace("T", " ")
            audit_records.append({
                "timestamp": ts,
                "created_at": ts,
                "action": str(a_row.get("action") or "Audit Log"),
                "entity": str(a_row.get("entity") or a_row.get("table_name") or "Client"),
                "performed_by": str(a_row.get("performed_by") or a_row.get("user_id") or "System"),
                "details": str(a_row.get("details") or a_row.get("description") or a_row.get("notes") or "Logged event")
            })

    # Build Loan Schedule rows across client's loans (active / most recent first)
    loan_schedule_rows = []
    if isinstance(l_sched, pd.DataFrame) and not l_sched.empty:
        loan_prod_map = {}
        if isinstance(l_hist, pd.DataFrame) and not l_hist.empty:
            for _, lr in l_hist.iterrows():
                lid_m = str(lr.get("loan_id") or "")
                lp_m = lr.get("loan_products", {}).get("name", "Loan") if isinstance(lr.get("loan_products"), dict) else "Loan"
                if lid_m:
                    loan_prod_map[lid_m] = lp_m
        for _, s_row in l_sched.iterrows():
            lid_s = str(s_row.get("loan_id") or "")
            t_due = float(s_row.get("total_due") or 0.0)
            p_amt = float(s_row.get("paid_amount") or 0.0)
            due_dt_str = str(s_row.get("due_date") or "").split("T")[0][:10]
            p_due = float(s_row.get("principal") if s_row.get("principal") is not None else (s_row.get("principal_due") or 0.0))
            i_due = float(s_row.get("interest") if s_row.get("interest") is not None else (s_row.get("interest_due") or 0.0))
            if t_due > 0 and p_amt >= (t_due - 0.01):
                row_status = "Paid"
            elif due_dt_str and due_dt_str < eval_date_str and t_due > (p_amt + 0.01):
                row_status = "Overdue"
            elif p_amt > 0.01 and p_amt < (t_due - 0.01):
                row_status = "Partial"
            else:
                row_status = str(s_row.get("status") or "Pending")
            loan_schedule_rows.append({
                "id": str(s_row.get("id") or s_row.get("schedule_id") or ""),
                "loan_id": lid_s,
                "product_name": loan_prod_map.get(lid_s, "Loan"),
                "installment_number": int(s_row.get("installment_number") or 0),
                "due_date": due_dt_str,
                "principal_due": p_due,
                "interest_due": i_due,
                "total_due": t_due,
                "paid_amount": p_amt,
                "remaining_due": max(0.0, t_due - p_amt),
                "status": row_status,
            })

    # Compute Risk Rating (emoji-free) and permanent borrower credit & recovery history
    risk_rating_payload: Dict[str, Any] = {}
    if target_rating_loan_id:
        try:
            risk_rating_payload = ClientRiskRatingService.compute_risk_rating(
                uow, str(cur_cid), str(target_rating_loan_id), evaluation_date=eval_date
            )
        except Exception:
            risk_rating_payload = {}

    credit_history_payload: Dict[str, Any] = (
        risk_rating_payload.get("credit_history")
        if isinstance(risk_rating_payload.get("credit_history"), dict)
        else {}
    )
    if not credit_history_payload:
        try:
            credit_history_payload = ClientRiskRatingService.compute_permanent_credit_history(
                uow, str(cur_cid), evaluation_date=eval_date
            )
        except Exception:
            credit_history_payload = {}

    overdue_recovery_history: List[Dict[str, Any]] = []
    try:
        from database.query_utils import fetch_all_paginated
        rec_rows = fetch_all_paginated(
            uow.client.table("loan_overdue_recovery_records")
            .select("id, loan_id, repayment_id, recovery_date, recovery_timestamp, recovered_amount, overdue_before, overdue_after, total_repayment_amount, recovery_type, notes")
            .eq("client_id", str(cur_cid))
            .order("recovery_date", desc=True)
        )
        overdue_recovery_history = [r for r in rec_rows if isinstance(r, dict)]
    except Exception:
        overdue_recovery_history = []

    return ClientDossierResponse(
        client_code=client_code,
        customer_info={
            "client_id": str(cur_cid),
            "client_code": str(c_info.get("client_code") or client_code),
            "name": str(c_info.get("name") or "Unknown"),
            "nickname": c_info.get("nickname") or "",
            "status": resolved_curr_status,
            "group_name": c_info.get("groups", {}).get("name", "Individual") if isinstance(c_info.get("groups"), dict) else (c_info.get("group_name") or "Individual"),
            "phone": str(c_info.get("phone") or "N/A"),
            "phone_number": str(c_info.get("phone") or "N/A"),
            "address": str(c_info.get("address") or "N/A"),
            "residential_address": str(c_info.get("address") or "N/A"),
            "occupation": str(c_info.get("occupation") or ""),
            "business_type": str(c_info.get("business_type") or ""),
            "registration_date": str(c_info.get("registration_date") or c_info.get("created_at") or "N/A")[:10],
            "created_at": str(c_info.get("registration_date") or c_info.get("created_at") or "N/A")[:10],
            "officer_name": str(c_info.get("officer_name") or "Unassigned"),
            "branch_name": str(c_info.get("branch_name") or "Unassigned"),
            "branch_id": str(c_info.get("branch_id")) if c_info.get("branch_id") else None,
            "officer_id": str(c_info.get("officer_id")) if c_info.get("officer_id") else None,
            "passport_url": c_info.get("passport_url") or ""
        },
        guarantor_info={
            "name": g_name,
            "relationship": g_rel,
            "phone": g_phone,
            "passport_url": g_pic,
            "is_verified": bool(g_name != "N/A")
        },
        executive_banner={
            "total_active_credit": c_active_credit,
            "outstanding_balance": c_remaining_balance,
            "savings_balance": c_savings_balance,
            "account_status": c_status_label
        },
        loan_history=loan_history_rows,
        repayment_ledger=repayment_rows,
        savings_ledger=savings_rows,
        collection_compliance={
            "total_expected": tot_exp,
            "total_collected": tot_paid,
            "collection_variance": tot_var,
            "compliance_rate": round(comp_pct, 1),
            "compliance_table": coll_rows,
            "metrics": coll_metrics,
            "rows": coll_rows
        },
        lifecycle_status={
            "current_status": resolved_curr_status,
            "color_code": cs_dict.get("color_code", "#9CA3AF"),
            "last_changed": str(curr_rec.get("status_changed_at") or "Initial Onboarding")[:19],
            "status_note": curr_rec.get("status_note") or "None",
            "note": curr_rec.get("status_note") or "None",
            "history": h_rows
        },
        loan_schedule=loan_schedule_rows,
        risk_rating=risk_rating_payload,
        credit_history=credit_history_payload,
        overdue_recovery_history=overdue_recovery_history,
        status_history=h_rows,
        audit_history=audit_records,
        audit_trail=audit_records
    )


@router.post("/status-change")
def update_client_lifecycle_status(
    req: ChangeClientStatusRequest,
    current_user: CurrentUser = Depends(get_current_user),
    scope: RBACScope = Depends(get_current_scope),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Manual Client Lifecycle Status Transition (BR-CLI-004).
    Validates ownership, allowed transitions, reason, and logs atomically to client_status_history.
    """
    if not req.reason.strip():
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Reason for status change is required.")

    res_c = uow.client.table("clients").select("branch_id, officer_id").eq("client_id", req.client_id).execute()
    if not res_c.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Client not found.")

    c_row = res_c.data[0]
    check_branch_access(current_user, c_row.get("branch_id"), "change client status")
    if scope.scope_level == "OFFICER" and scope.user_id and str(c_row.get("officer_id") or "") != str(scope.user_id):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: You can only update lifecycle status for clients assigned to your portfolio."
        )

    try:
        success = ClientStatusService.transition_status(
            uow=uow,
            client_id=req.client_id,
            new_status_name=req.target_status,
            changed_by=current_user.id,
            reason=req.reason.strip(),
            trigger_type="MANUAL"
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))

    if not success:
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail="Failed to transition status.")

    return {"status": "success", "message": f"Client lifecycle status transitioned to {req.target_status}."}


@router.post("/reversal-request")
def submit_dossier_reversal_request(
    req: DossierReversalRequest,
    current_user: CurrentUser = Depends(get_current_user),
    scope: RBACScope = Depends(get_current_scope),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Submits a repayment correction/reversal request directly from Client Dossier (Streamlit L12927–12961).
    """
    if not req.reason.strip():
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Reason for reversal is required.")

    rep_res = uow.client.table("repayments").select("id, client_id, branch_id, officer_id").eq("id", req.record_id).execute()
    if not rep_res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Repayment record not found.")

    rep_row = rep_res.data[0]
    rec_branch_id = rep_row.get("branch_id") or current_user.branch_id
    if rec_branch_id:
        check_branch_access(current_user, rec_branch_id, "request repayment reversal")

    if scope.scope_level == "OFFICER" and scope.user_id:
        owner_oid = rep_row.get("officer_id")
        if rep_row.get("client_id"):
            try:
                c_res = uow.client.table("clients").select("officer_id, branch_id").eq("client_id", rep_row["client_id"]).execute()
                if c_res.data:
                    owner_oid = c_res.data[0].get("officer_id") or owner_oid
                    if c_res.data[0].get("branch_id"):
                        check_branch_access(current_user, c_res.data[0].get("branch_id"), "request repayment reversal")
            except Exception:
                pass
        if owner_oid and str(owner_oid) != str(scope.user_id):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Forbidden: You can only flag repayments belonging to clients in your portfolio."
            )

    try:
        req_id = CorrectionService.request_correction(
            uow=uow,
            record_id=req.record_id,
            record_type="Repayment",
            reason=req.reason.strip(),
            requested_by=current_user.username,
            branch_id=rec_branch_id
        )
    except ValueError as ve:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(ve))

    return {"status": "success", "request_id": req_id, "message": f"Reversal request #{req_id[:8]} submitted to Branch Manager."}


@router.get("/transfer-options")
def get_transfer_options(
    branch_id: Optional[str] = Query(None, description="Optional branch filter to scope local officers and groups"),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns available operational branches, active credit officers, and solidarity groups.
    CRITICAL SECURITY PRIVACY: When called by a Branch Manager or Credit Officer, officers and groups
    are strictly scoped to the user's assigned branch to prevent inter-branch operational data leakage.
    """
    transfer_branches = []
    transfer_officers = []
    transfer_groups = []

    # Determine branch scoping strictly to prevent cross-branch privacy leaks
    norm_role = RBACScopeService.normalize_role_or_none(current_user.role)
    is_branch_scoped = norm_role in ("Branch Manager", "CO")
    is_region_scoped = norm_role == "Area Manager"
    if is_branch_scoped:
        if not current_user.branch_id:
            return {"branches": [], "officers": [], "groups": []}
        effective_branch_id = current_user.branch_id
    else:
        effective_branch_id = branch_id or current_user.branch_id
    allowed_region_ids = list(getattr(current_user, "assigned_branch_ids", None) or [])

    try:
        from config.roles import is_operational_branch_row
        res_tb = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).order("name").execute()
        for b in (res_tb.data or []):
            b_uid = str(b.get("branch_id") or "")
            if not (b.get("name") and is_operational_branch_row(b)):
                continue
            if is_region_scoped and allowed_region_ids and b_uid not in allowed_region_ids and b_uid != effective_branch_id:
                continue
            transfer_branches.append({
                "branch_id": b_uid,
                "name": str(b.get("name")),
                "code": str(b.get("code") or "")
            })
    except Exception:
        pass

    try:
        q_toff = uow.client.table("user_roles") \
            .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)") \
            .eq("roles.name", "Credit Officer") \
            .eq("app_users.is_active", True)
        if is_branch_scoped:
            q_toff = q_toff.eq("app_users.branch_id", effective_branch_id)
        elif is_region_scoped:
            if branch_id and branch_id in allowed_region_ids:
                q_toff = q_toff.eq("app_users.branch_id", branch_id)
            elif allowed_region_ids:
                q_toff = q_toff.in_("app_users.branch_id", allowed_region_ids)
            else:
                q_toff = q_toff.eq("app_users.branch_id", "00000000-0000-0000-0000-000000000000")
        elif branch_id:
            q_toff = q_toff.eq("app_users.branch_id", branch_id)
        res_toff = q_toff.execute()
        for r in (res_toff.data or []):
            u = r.get("app_users") or {}
            uid = u.get("id")
            if uid:
                fn = u.get("full_name") or u.get("username") or "Officer"
                transfer_officers.append({
                    "officer_id": str(uid),
                    "name": fn,
                    "username": u.get("username") or "",
                    "branch_id": str(u.get("branch_id") or "")
                })
    except Exception:
        pass

    try:
        q_grp = uow.client.table("groups").select("group_id, name, branch_id, officer_id")
        if is_branch_scoped:
            q_grp = q_grp.eq("branch_id", effective_branch_id)
        elif is_region_scoped:
            if branch_id and branch_id in allowed_region_ids:
                q_grp = q_grp.eq("branch_id", branch_id)
            elif allowed_region_ids:
                q_grp = q_grp.in_("branch_id", allowed_region_ids)
            else:
                q_grp = q_grp.eq("branch_id", "00000000-0000-0000-0000-000000000000")
        elif branch_id:
            q_grp = q_grp.eq("branch_id", branch_id)
        g_all_res = q_grp.execute()
        for g in (g_all_res.data or []):
            gid = g.get("group_id")
            if gid:
                transfer_groups.append({
                    "group_id": str(gid),
                    "name": str(g.get("name") or "Group"),
                    "branch_id": str(g.get("branch_id") or ""),
                    "officer_id": str(g.get("officer_id") or "")
                })
    except Exception:
        pass

    return {
        "branches": transfer_branches,
        "officers": transfer_officers,
        "groups": transfer_groups
    }


@router.post("/transfer-client", response_model=TransferClientResponse)
def transfer_client_portfolio(
    req: TransferClientRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Executes or initiates a multi-level client transfer:
    - Intra-branch: Officer A -> Officer B within same branch (Executed directly by BM).
    - Inter-branch: Branch A -> Branch B (Initiated by Source BM -> AM Sign-off -> Dest BM Acceptance & Assignment).
    RBAC ENFORCEMENT: Credit Officers are strictly forbidden from initiating transfers.
    """
    user_role = (current_user.role or "").strip().lower()
    if user_role in ["co", "credit officer"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Credit Officers are not permitted to transfer clients. Only Branch Managers can initiate client transfers."
        )

    c_res = uow.client.table("clients").select("branch_id").eq("client_id", req.client_id).limit(1).execute()
    if not c_res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Client not found.")
    check_branch_access(current_user, c_res.data[0].get("branch_id"), "transfer client")

    res = ClientService.transfer_client(
        uow=uow,
        client_id=req.client_id,
        to_branch_id=req.to_branch_id,
        to_officer_id=req.to_officer_id,
        to_group_id=req.to_group_id,
        reason=req.reason,
        transferred_by=current_user.id or current_user.username
    )

    return TransferClientResponse(
        success=True,
        transfer_id=res["transfer_id"],
        transfer_type=res["transfer_type"],
        client_id=res["client_id"],
        client_name=res["client_name"],
        new_branch=res["new_branch"],
        new_officer=res["new_officer"],
        status=res["status"],
        message=res["message"]
    )


@router.get("/incoming-transfers", response_model=List[IncomingTransferItem])
def get_incoming_transfers(
    branch_id: Optional[str] = Query(None, description="Branch ID (defaults to user's assigned branch)"),
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Retrieves pending inter-branch client transfers awaiting acceptance and local
    assignment by the destination Branch Manager.
    """
    target_branch_id = branch_id or current_user.branch_id
    if not target_branch_id:
        return []
    check_branch_access(current_user, target_branch_id, "view incoming transfers")
    return ClientService.get_incoming_transfers(uow, str(target_branch_id))


@router.post("/accept-transfer")
def accept_incoming_transfer(
    req: AcceptTransferRequest,
    current_user: CurrentUser = Depends(get_current_user),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Receiving Branch Manager accepts an incoming inter-branch client transfer
    and assigns the client to a local Credit Officer and Solidarity Group.
    """
    user_role = (current_user.role or "").strip().lower()
    if user_role in ["co", "credit officer"]:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Credit Officers cannot accept or assign incoming transfers."
        )

    tr_res = uow.client.table("client_transfers").select("to_branch_id").eq("transfer_id", req.transfer_id).limit(1).execute()
    if not tr_res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Transfer request not found.")
    check_branch_access(current_user, tr_res.data[0].get("to_branch_id"), "accept incoming client transfer")

    res = ClientService.accept_incoming_transfer(
        uow=uow,
        transfer_id=req.transfer_id,
        to_officer_id=req.to_officer_id,
        to_group_id=req.to_group_id,
        accepted_by=current_user.id or current_user.username
    )
    return res

