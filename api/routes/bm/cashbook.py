"""
Branch Manager Master Cashbook route adapter.
Provides full 1:1 Streamlit Parity for Master Cashbook (app.py L11187-12191).
Backed directly by Account 1000 journal projection and MasterCashbookProjectionBuilder.
"""
from typing import Optional, List, Dict, Any
from datetime import date, datetime, timedelta
from calendar import monthrange
from concurrent.futures import ThreadPoolExecutor
import json
import io
from fastapi import APIRouter, Depends, Header, Query, HTTPException, status
from fastapi.responses import StreamingResponse
import pandas as pd

from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, require_role, check_branch_access
from models.user import CurrentUser
from domain.queries import CashbookFilter
from mappers.base_mappers import CashbookMapper
from services.business_date_service import BusinessDateService
from services.treasury_service import TreasuryService
from services.branch_treasury_request_service import BranchTreasuryRequestService
from services.correction_service import CorrectionService
from services.financial_reconciliation_service import FinancialReconciliationService
from services.rbac_scope_service import RBACScopeService

from api.schemas.master_cashbook import (
    MasterCashbookDailyResponse,
    MasterCashbookInflows,
    MasterCashbookOutflows,
    BranchReconciliationTally,
    TallyNotPaidClient,
    PendingReversalItem,
    TreasuryTransactionOption,
    BranchTreasuryRequestItem,
    UnclosedPreviousDateItem,
    BankDepositCreateRequest,
    CashExpenseDirectCreateRequest,
    BankFundingInCreateRequest,
    BranchBankWithdrawalCreateRequest,
    TreasuryRequestReviewRequest,
    MasterCashbookManualInputsRequest,
    CoAggregationResponse,
    OfficerOption,
    EodCloseRequest,
    MonthlyLedgerResponse,
    MonthlyLedgerRow,
    ReversalActionRequest,
    TreasuryReversalRequestInput
)

router = APIRouter(prefix="/api/v1/bm/cashbook", tags=["Master Cashbook"])


def _is_legacy_loan(val: Any) -> bool:
    if isinstance(val, dict):
        return val.get("is_legacy") is True
    elif isinstance(val, str):
        try:
            d = json.loads(val)
            return isinstance(d, dict) and d.get("is_legacy") is True
        except Exception:
            return False
    return False


@router.get("/daily", response_model=MasterCashbookDailyResponse)
def get_daily_master_cashbook(
    date_str: Optional[str] = Query(None, alias="date", description="Target ISO date (YYYY-MM-DD)"),
    branch: Optional[str] = Query(None, description="Branch name override for regional/admin roles"),
    force_rebuild: bool = Query(False, description="Force recomputation of projections"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns live Master Cashbook daily projection backed by Account 1000,
    along with Branch Reconciliation Tally and Pending Reversals.
    """
    from config.roles import is_non_branch_label

    # 1. Resolve Target Branch & Guard
    norm_role = RBACScopeService.normalize_role_or_none(current_user.role)
    can_override_branch = norm_role in ("Area Manager", "Admin", "Director", "Auditor", "Account Manager")
    target_branch = branch if (branch and can_override_branch) else current_user.branch
    if is_non_branch_label(target_branch):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Please select an operational branch to view the Master Cashbook.")
    branch_id = uow.cashbook._resolve_branch_id(target_branch)
    check_branch_access(current_user, branch_id, "view master cashbook")

    # 2. Resolve Target Date
    if date_str:
        try:
            target_date = date.fromisoformat(date_str)
        except ValueError:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid date format. Use YYYY-MM-DD.")
    else:
        target_date = BusinessDateService.get_business_date(uow, target_branch)

    iso_date = target_date.isoformat()
    is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
    closures = BusinessDateService.get_branch_closures(uow, branch_id)
    target_is_work, _ = BusinessDateService.is_working_day(target_date, custom_closures=closures)
    eod_allowed, _, _ = BusinessDateService.can_execute_eod_close(uow, branch_id, target_date)

    # 3. Read Projected Row from master_cashbook (rebuild on open working day or force_rebuild; avoid ghost rows on non-working days)
    from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
    from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder

    cb_dict = None
    cb_entry = uow.cashbook.find_by_date_and_branch(iso_date, target_branch)
    if (not cb_entry and target_is_work) or force_rebuild or (is_open and target_is_work):
        try:
            cb_dict = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, target_date)
            cb_entry = uow.cashbook.find_by_date_and_branch(iso_date, target_branch)
        except Exception as ex:
            print(f"Error rebuilding projection: {ex}")

    def _cb_val(field: str, default: float = 0.0) -> float:
        if isinstance(cb_dict, dict) and cb_dict.get(field) is not None:
            return float(cb_dict.get(field) or 0.0)
        if cb_entry is not None:
            return float(getattr(cb_entry, field, 0.0) or 0.0)
        return default

    auto_rep_60d = _cb_val("rep_daily")
    auto_rep_120d = _cb_val("rep_120_days")
    auto_rep_12w = _cb_val("rep_12_weeks")
    auto_rep_24w = _cb_val("rep_24_weeks")
    auto_rep_mth = _cb_val("rep_monthly")
    auto_savings = _cb_val("savings_deposit") + _cb_val("misc_fees")
    auto_laps_res = _cb_val("laps_reserve")
    auto_daily_11 = _cb_val("daily_11_pct")
    auto_daily_20 = _cb_val("daily_20_pct")
    auto_weekly_11 = _cb_val("weekly_11_pct")
    auto_weekly_20 = _cb_val("weekly_20_pct")
    auto_monthly_markup = _cb_val("risk_premium_returns")
    auto_passbook = _cb_val("passbook")
    auto_app_fee = _cb_val("app_fee") + _cb_val("credit_form")
    auto_asset_cr_sales = _cb_val("asset_credit_sales")
    auto_cash_carry = _cb_val("cash_and_carry")
    auto_loan_rec_asset = _cb_val("loan_received_asset")
    auto_contingency = _cb_val("contingency")
    auto_credit_form_dmg = _cb_val("credit_form_damage")
    auto_bonus = _cb_val("bonus")
    auto_bank_wd = _cb_val("bank_withdrawal")

    auto_savings_wd = _cb_val("savings_withdrawal")
    auto_prod_wd = max(_cb_val("product_withdrawal"), auto_savings_wd)
    auto_cont_out = _cb_val("contingency_out")
    auto_expenses = _cb_val("office_expenses")
    auto_laps_ret = _cb_val("laps_returns")
    auto_bank_dep = _cb_val("bank_deposit")
    auto_adj_in = _cb_val("adjustment_in")
    auto_adj_out = _cb_val("adjustment_out")
    auto_adj_reason = str(
        (cb_dict.get("adjustment_reason") if isinstance(cb_dict, dict) and cb_dict.get("adjustment_reason") is not None else getattr(cb_entry, "adjustment_reason", ""))
        or ""
    )
    cb_status = str(
        (cb_dict.get("status") if isinstance(cb_dict, dict) and cb_dict.get("status") is not None else getattr(cb_entry, "status", "Open"))
        or "Open"
    )

    funds_ho = _cb_val("funds_received_ho")
    funds_branch = _cb_val("funds_received_other_branch")
    funds_area = _cb_val("funds_received_other_area")
    xfer_branch = _cb_val("fund_transferred_other_branch")
    xfer_ho = _cb_val("fund_transferred_ho")
    xfer_area = _cb_val("fund_to_other_area")
    manual_fund_asset = _cb_val("fund_to_asset_program")
    auto_fund_finance = _cb_val("fund_to_product_finance")
    salaries = _cb_val("staff_salaries")
    auto_disb_60d = _cb_val("disb_60d")
    auto_disb_120d = _cb_val("disb_120d")
    auto_disb_12w = _cb_val("disb_12w")
    auto_disb_24w = _cb_val("disb_24w")
    auto_disb_mth = _cb_val("disb_mth")

    # 5-10. Concurrently Fetch Reconciliation Tally, Pending Reversals, Treasury Transactions, Unclosed Dates, and Governance Queues
    def _fetch_tally():
        try:
            return FinancialReconciliationService.get_daily_collection_arrears_tally(
                uow=uow,
                branch_id=branch_id,
                posting_date=target_date,
                officer_id=None
            )
        except Exception as ex_tally:
            print(f"Error getting reconciliation tally: {ex_tally}")
            return None

    def _fetch_pending_reversals():
        try:
            q_pending = uow.client.table("correction_requests") \
                .select("*, app_users!correction_requests_requested_by_fkey(username, full_name)") \
                .eq("status", "Pending") \
                .eq("branch_id", branch_id) \
                .order("created_at", desc=False) \
                .execute()
            return q_pending.data or []
        except Exception as ex_rev:
            print(f"Error fetching pending reversals: {ex_rev}")
            return []

    def _fetch_treasury_tx():
        try:
            res_tx = uow.client.table("treasury_transactions") \
                .select("*") \
                .eq("branch_id", branch_id) \
                .eq("posting_date", iso_date) \
                .order("created_at", desc=True) \
                .limit(50) \
                .execute()
            rows_day = res_tx.data or []
            if rows_day:
                return rows_day
            res_recent = uow.client.table("treasury_transactions") \
                .select("*") \
                .eq("branch_id", branch_id) \
                .order("created_at", desc=True) \
                .limit(25) \
                .execute()
            return res_recent.data or []
        except Exception as ex_tx:
            print(f"Error fetching treasury transactions: {ex_tx}")
            return []

    def _fetch_unclosed_dates():
        try:
            return BusinessDateService.get_unclosed_previous_dates(uow, branch_id) if branch_id else []
        except Exception:
            return []

    def _fetch_branch_users():
        try:
            res_u = uow.client.table("app_users").select("id, username, full_name, role").eq("branch_id", branch_id).execute()
            return res_u.data or []
        except Exception:
            return []

    def _fetch_eod_status():
        try:
            res_e = uow.client.table("area_eod_confirmations") \
                .select("status, notes") \
                .eq("branch_id", branch_id) \
                .eq("closure_date", iso_date) \
                .limit(1) \
                .execute()
            return res_e.data[0] if res_e.data else None
        except Exception:
            return None

    with ThreadPoolExecutor(max_workers=6) as cb_exec:
        fut_tally = cb_exec.submit(_fetch_tally)
        fut_rev = cb_exec.submit(_fetch_pending_reversals)
        fut_tx = cb_exec.submit(_fetch_treasury_tx)
        fut_unclosed = cb_exec.submit(_fetch_unclosed_dates)
        fut_users = cb_exec.submit(_fetch_branch_users)
        fut_eod = cb_exec.submit(_fetch_eod_status)

        raw_tally = fut_tally.result()
        raw_pending_rev = fut_rev.result()
        raw_treasury_tx = fut_tx.result()
        raw_unclosed_dates = fut_unclosed.result()
        raw_branch_users = fut_users.result()
        raw_eod_row = fut_eod.result()

    user_name_by_id = {
        str(u.get("id")): str(u.get("full_name") or u.get("username") or "Staff")
        for u in (raw_branch_users or [])
        if isinstance(u, dict) and u.get("id")
    }
    officer_options: List[OfficerOption] = [
        OfficerOption(
            username=str(u.get("username") or ""),
            full_name=str(u.get("full_name") or u.get("username") or ""),
            display=(
                f"{u.get('full_name')} ({u.get('username')})"
                if u.get("full_name")
                else str(u.get("username") or "")
            ),
        )
        for u in (raw_branch_users or [])
        if MasterCashbookProjectionBuilder._is_credit_officer_user(u)
    ]

    pending_co_expenses_raw = BranchTreasuryRequestService.list_requests(
        uow=uow,
        branch_ids=[branch_id],
        status_filter="PENDING_BM",
        request_kind="CO_CASH_EXPENSE",
    )
    branch_withdrawals_raw = BranchTreasuryRequestService.list_requests(
        uow=uow,
        branch_ids=[branch_id],
        posting_date=target_date,
        request_kind="BRANCH_BANK_WITHDRAWAL",
    )
    # Also surface any PENDING_AM branch withdrawals from other open dates so nothing goes unseen
    pending_am_other = [
        r for r in BranchTreasuryRequestService.list_requests(
            uow=uow,
            branch_ids=[branch_id],
            status_filter="PENDING_AM",
            request_kind="BRANCH_BANK_WITHDRAWAL",
        )
        if r.get("posting_date") != iso_date
    ]
    seen_w_ids = {r["id"] for r in branch_withdrawals_raw}
    for extra_w in pending_am_other:
        if extra_w["id"] not in seen_w_ids:
            branch_withdrawals_raw.append(extra_w)

    # 6. Opening Balance Resolution (preserve negative carry-forward unless projection had no prior lookup)
    auto_opening = _cb_val("opening_balance")
    if auto_opening == 0.0 and not cb_dict:
        prev_date = (target_date - timedelta(days=1)).isoformat()
        try:
            prev_entry = uow.cashbook.find_by_date_and_branch(prev_date, target_branch)
            if prev_entry and prev_entry.closing_balance is not None:
                auto_opening = float(prev_entry.closing_balance)
        except Exception:
            auto_opening = 0.0

    # 7. Total Inflows and Outflows Calculation (product_withdrawal already equals max(product_withdrawal, savings_withdrawal))
    total_inflows = (
        auto_opening + auto_savings + auto_rep_60d + auto_rep_120d + auto_rep_12w + auto_rep_24w + auto_rep_mth +
        auto_laps_res + funds_ho + funds_branch + funds_area +
        auto_asset_cr_sales + auto_cash_carry + auto_loan_rec_asset + auto_fund_finance +
        auto_daily_11 + auto_daily_20 + auto_weekly_11 + auto_weekly_20 + auto_monthly_markup +
        auto_contingency + auto_credit_form_dmg + auto_bonus + auto_app_fee + auto_passbook + auto_bank_wd +
        auto_adj_in
    )

    total_outflows = (
        auto_prod_wd +
        auto_disb_60d + auto_disb_120d + auto_disb_12w + auto_disb_24w + auto_disb_mth +
        manual_fund_asset + auto_fund_finance +
        xfer_branch + xfer_ho + xfer_area +
        salaries + auto_expenses + auto_laps_ret + auto_bank_dep + auto_cont_out +
        auto_adj_out
    )

    closing_balance = total_inflows - total_outflows

    # 8. Branch Collection & Arrears Reconciliation Tally (app.py L11335-11350)
    tally_model: Optional[BranchReconciliationTally] = None
    if raw_tally:
        np_clients = [
            TallyNotPaidClient(
                name=c.get("name", "Unknown"),
                code=c.get("code", ""),
                expected=float(c.get("expected") or 0.0),
                shortfall=float(c.get("shortfall") or 0.0),
                is_partial=bool(c.get("is_partial", False))
            )
            for c in (raw_tally.get("not_paid_clients") or [])
        ]
        tally_model = BranchReconciliationTally(
            scheduled_expected=float(raw_tally.get("scheduled_expected") or 0.0),
            not_paid_amount=float(raw_tally.get("not_paid_amount") or 0.0),
            not_paid_count=int(raw_tally.get("not_paid_count") or 0),
            not_paid_clients=np_clients,
            excess_amount=float(raw_tally.get("excess_amount") or 0.0),
            excess_count=int(raw_tally.get("excess_count") or 0),
            actual_repayments=float(raw_tally.get("actual_repayments") or 0.0),
            actual_savings=float(raw_tally.get("actual_savings") or 0.0),
            actual_cash_collected=float(raw_tally.get("actual_cash_collected") or 0.0),
            bank_deposited=float(raw_tally.get("bank_deposited") or 0.0),
            closing_cash_balance=float(raw_tally.get("closing_cash_balance") or 0.0),
            is_cash_balanced=bool(raw_tally.get("is_cash_balanced", True)),
            arrears_float=float(raw_tally.get("arrears_float") or 0.0),
            total_reps_count=int(raw_tally.get("total_reps_count") or 0)
        )

    # 9. Pending Branch Reversal Requests (app.py L11591-11609)
    # Batch enrich pending reversals with amount and client details
    r_rep_ids = [str(r["record_id"]) for r in raw_pending_rev if r.get("record_type") in ["Repayment", "Loan"]]
    r_sav_ids = [
        str(r["record_id"])
        for r in raw_pending_rev
        if r.get("record_type") in [
            "Savings", "SavingsDeposit", "individual_savings",
            "GroupSavings", "group_savings",
            "InternalSavings", "internal_savings",
            "LapsSavings", "laps_savings",
        ]
    ]
    r_try_ids = [str(r["record_id"]) for r in raw_pending_rev if r.get("record_type") in ["Treasury", "TreasuryTransaction", "Expense", "Salary", "Fee", "FeeCharged"]]

    r_rep_meta = {}
    if r_rep_ids:
        try:
            r_res = uow.client.table("repayments").select("id, amount_paid, clients(name, client_code)").in_("id", r_rep_ids).execute()
            for r in (r_res.data or []):
                c_info = r.get("clients") or {} if isinstance(r.get("clients"), dict) else {}
                r_rep_meta[str(r["id"])] = {
                    "amount": float(r.get("amount_paid") or 0.0),
                    "client_name": c_info.get("name") or "Member",
                    "client_code": c_info.get("client_code") or ""
                }
        except Exception:
            pass

    r_sav_meta = {}
    if r_sav_ids:
        for sav_tbl, rel_expr, tag_label in (
            ("individual_savings", "clients(name, client_code)", "Individual Savings"),
            ("group_savings", "groups(name)", "Group Savings"),
            ("internal_savings", "clients(name, client_code)", "Internal Savings"),
            ("laps_savings", "clients(name, client_code)", "LAPS Savings"),
        ):
            try:
                s_res = uow.client.table(sav_tbl).select(f"id, deposit_amount, withdrawal_amount, {rel_expr}").in_("id", r_sav_ids).execute()
                for s in (s_res.data or []):
                    rel_obj = s.get("groups") if sav_tbl == "group_savings" else s.get("clients")
                    c_info = rel_obj if isinstance(rel_obj, dict) else {}
                    r_sav_meta[str(s["id"])] = {
                        "amount": float(s.get("deposit_amount") or s.get("withdrawal_amount") or 0.0),
                        "client_name": c_info.get("name") or tag_label,
                        "client_code": c_info.get("client_code") or tag_label
                    }
            except Exception:
                pass

    r_try_meta = {}
    if r_try_ids:
        try:
            t_res = uow.client.table("treasury_transactions").select("id, amount, remarks, transaction_type, payment_channel, category").in_("id", r_try_ids).execute()
            for t in (t_res.data or []):
                type_lbl = BranchTreasuryRequestService.format_treasury_type_label(
                    t.get("transaction_type"),
                    payment_channel=t.get("payment_channel"),
                    category=t.get("category"),
                )
                r_try_meta[str(t["id"])] = {
                    "amount": float(t.get("amount") or 0.0),
                    "client_name": str(t.get("remarks") or type_lbl),
                    "client_code": type_lbl,
                }
        except Exception:
            pass

    pending_reversals: List[PendingReversalItem] = []
    for req in raw_pending_rev:
        u_data = req.get("app_users")
        req_user = (u_data.get("full_name") or u_data.get("username")) if isinstance(u_data, dict) else "Officer"
        rec_id_str = str(req.get("record_id") or "")
        meta = r_rep_meta.get(rec_id_str) or r_sav_meta.get(rec_id_str) or r_try_meta.get(rec_id_str) or {}

        pending_reversals.append(PendingReversalItem(
            id=str(req.get("id")),
            record_id=rec_id_str,
            record_type=str(req.get("record_type")),
            reason=str(req.get("reason") or ""),
            requested_by=str(req.get("requested_by") or ""),
            requested_by_name=req_user,
            amount=meta.get("amount", 0.0),
            client_name=meta.get("client_name"),
            client_code=meta.get("client_code"),
            created_at=str(req.get("created_at") or ""),
            status=str(req.get("status") or "Pending")
        ))

    # 10. Treasury Transactions Activity & Flagging Options (clean corporate labels)
    treasury_tx_options: List[TreasuryTransactionOption] = []
    for t in raw_treasury_tx:
        t_id = str(t.get("id", ""))
        t_type = str(t.get("transaction_type") or "")
        t_chan = str(t.get("payment_channel") or "")
        t_cat = str(t.get("category") or "")
        t_is_rev = bool(t.get("is_reversal")) or str(t.get("reference") or "").startswith("REV-")
        t_amt = float(t.get("amount") or 0.0)
        t_dt = str(t.get("posting_date") or t.get("created_at") or "")[:10]
        t_rem = str(t.get("remarks") or "")
        t_ref = str(t.get("reference") or "")
        off_id = str(t.get("officer_id") or "")
        off_name = user_name_by_id.get(off_id) if off_id else None
        cat_lbl = BranchTreasuryRequestService.format_treasury_type_label(
            t_type,
            payment_channel=t_chan,
            category=t_cat,
            is_reversal=t_is_rev,
        )
        rem_short = (t_rem[:36] + "...") if len(t_rem) > 36 else t_rem
        lbl = f"{cat_lbl} • {t_dt} • ₦{t_amt:,.2f}" + (f" ({rem_short})" if rem_short else "")
        treasury_tx_options.append(TreasuryTransactionOption(
            id=t_id,
            transaction_type=t_type,
            amount=t_amt,
            posting_date=t_dt,
            remarks=t_rem,
            label=lbl,
            officer_name=off_name,
            reference=t_ref or None,
            payment_channel=t_chan or None,
            is_reversal=t_is_rev,
            category_label=cat_lbl,
        ))

    inflows = MasterCashbookInflows(
        opening_balance=auto_opening,
        savings_deposit=auto_savings,
        rep_daily=auto_rep_60d,
        rep_120_days=auto_rep_120d,
        rep_12_weeks=auto_rep_12w,
        rep_24_weeks=auto_rep_24w,
        rep_monthly=auto_rep_mth,
        laps_reserve=auto_laps_res,
        funds_received_ho=funds_ho,
        funds_received_other_branch=funds_branch,
        funds_received_other_area=funds_area,
        asset_credit_sales=auto_asset_cr_sales,
        cash_and_carry=auto_cash_carry,
        loan_received_asset=auto_loan_rec_asset,
        loan_received_finance=auto_fund_finance,
        daily_11_pct=auto_daily_11,
        daily_20_pct=auto_daily_20,
        weekly_11_pct=auto_weekly_11,
        weekly_20_pct=auto_weekly_20,
        risk_premium_returns=auto_monthly_markup,
        contingency=auto_contingency,
        credit_form_damage=auto_credit_form_dmg,
        bonus=auto_bonus,
        app_fee=auto_app_fee,
        passbook=auto_passbook,
        bank_withdrawal=auto_bank_wd,
        adjustment_in=auto_adj_in
    )

    outflows = MasterCashbookOutflows(
        disb_60d=auto_disb_60d,
        disb_120d=auto_disb_120d,
        disb_12w=auto_disb_12w,
        disb_24w=auto_disb_24w,
        disb_mth=auto_disb_mth,
        fund_transferred_other_branch=xfer_branch,
        fund_transferred_ho=xfer_ho,
        fund_to_other_area=xfer_area,
        fund_to_asset_program=manual_fund_asset,
        fund_to_product_finance=auto_fund_finance,
        product_withdrawal=auto_prod_wd,
        savings_withdrawal=auto_savings_wd,
        staff_salaries=salaries,
        office_expenses=auto_expenses,
        laps_returns=auto_laps_ret,
        bank_deposit=auto_bank_dep,
        contingency_out=auto_cont_out,
        adjustment_out=auto_adj_out
    )

    # Compute live Branch Bank Balance (Accounts 1050/1051/1052 Net up to iso_date)
    bank_balance_val = 0.0
    try:
        q_bank = uow.client.table("financial_ledger_entries") \
            .select("amount, side, financial_transactions!inner(posting_date)") \
            .eq("branch_id", branch_id) \
            .in_("account_code", ["1050", "1051", "1052"]) \
            .lte("financial_transactions.posting_date", iso_date)
        bank_rows = q_bank.execute().data or [] if hasattr(q_bank, "assert_called") else fetch_all_paginated(q_bank)
        for r_b in (bank_rows or []):
            amt_b = float(r_b.get("amount") or 0.0)
            s_b = str(r_b.get("side") or "").strip().lower()
            bank_balance_val += amt_b if s_b == "debit" else -amt_b
        bank_balance_val = round(bank_balance_val, 2)
    except Exception:
        bank_balance_val = 0.0

    return MasterCashbookDailyResponse(
        date=iso_date,
        branch=target_branch,
        is_open=is_open,
        open_reason=open_reason,
        status=cb_status,
        eod_confirmation_status=(
            str(raw_eod_row.get("status"))
            if isinstance(raw_eod_row, dict) and raw_eod_row.get("status")
            else None
        ),
        eod_notes=(
            str(raw_eod_row.get("notes"))
            if isinstance(raw_eod_row, dict) and raw_eod_row.get("notes")
            else None
        ),
        can_close_day=bool(
            eod_allowed
            and cb_status.lower() not in {"closed", "verified"}
            and current_user.role in {"BM", "Branch Manager", "Admin", "Super Admin"}
        ),
        inflows=inflows,
        outflows=outflows,
        total_inflows=total_inflows,
        total_outflows=total_outflows,
        closing_balance=closing_balance,
        bank_balance=bank_balance_val,
        tally=tally_model,
        pending_reversals=pending_reversals,
        treasury_transactions=treasury_tx_options,
        officers=officer_options,
        pending_co_expenses=[BranchTreasuryRequestItem(**item) for item in pending_co_expenses_raw],
        branch_withdrawal_requests=[BranchTreasuryRequestItem(**item) for item in branch_withdrawals_raw],
        adjustment_reason=auto_adj_reason,
        unclosed_previous_dates=[UnclosedPreviousDateItem(**item) for item in (raw_unclosed_dates or [])]
    )


def _resolve_bm_treasury_target(
    current_user: CurrentUser,
    uow: SupabaseUnitOfWork,
    branch: Optional[str],
    date_str: str,
    action_label: str,
) -> tuple[str, str, date, str]:
    from config.roles import is_non_branch_label

    norm_role = RBACScopeService.normalize_role_or_none(current_user.role)
    can_override_branch = norm_role in ("Area Manager", "Admin", "Director", "Auditor", "Account Manager")
    target_branch = branch if (branch and can_override_branch) else current_user.branch
    if is_non_branch_label(target_branch):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"Please select an operational branch to {action_label}.")
    branch_id = uow.cashbook._resolve_branch_id(target_branch)
    check_branch_access(current_user, branch_id, action_label)
    try:
        target_date = date.fromisoformat(date_str[:10])
    except ValueError:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid date format. Use YYYY-MM-DD.")
    actor_user_id = current_user.id or TreasuryService._resolve_officer_id(uow, current_user.username)
    return target_branch, branch_id, target_date, str(actor_user_id)


@router.post("/daily/manual-entries")
def save_master_cashbook_manual_entries(
    payload: MasterCashbookManualInputsRequest,
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Retired bulk-overwrite endpoint. Preserved cleanly with explicit guidance so every
    treasury movement routes through governed append-only audit actions.
    """
    raise HTTPException(
        status_code=status.HTTP_400_BAD_REQUEST,
        detail=(
            "Bulk overwriting of Master Cashbook totals has been retired. Use the governed "
            "Treasury & Bank Operations actions (Bank Funding In or Area Manager Bank Withdrawal Request) "
            "so every movement carries full audit attribution. Physical cash deposits and local field "
            "cash expenses are initiated strictly from Credit Officer Daily Cashbook."
        ),
    )


@router.get("/expense-categories")
def get_treasury_expense_categories(
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"])),
):
    """Returns grouped Annex-1 categories and commercial bank options with clean corporate labels."""
    from services.coa_catalog import list_expense_categories_for_ui
    del current_user
    return list_expense_categories_for_ui()


@router.post("/treasury/bank-deposit")
def post_master_bank_deposit(
    payload: BankDepositCreateRequest,
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Retired direct BM vault-to-bank deposit route: physical cash custody belongs strictly to Credit Officers."""
    del payload, branch, current_user, uow
    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail=(
            "Direct bank deposits cannot be posted from Master Cashbook. "
            "Physical cash collections belong to Credit Officer custody; record the bank deposit on Credit Officer Daily Cashbook."
        ),
    )


@router.post("/treasury/cash-expense")
def post_master_local_cash_expense(
    payload: CashExpenseDirectCreateRequest,
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Retired direct BM local cash expense route: CO submits request on Daily Cashbook, BM approves here."""
    del payload, branch, current_user, uow
    raise HTTPException(
        status_code=status.HTTP_403_FORBIDDEN,
        detail=(
            "Direct local cash expenses cannot be posted from Master Cashbook. "
            "Credit Officers must submit cash expense requests on Daily Cashbook for Branch Manager approval."
        ),
    )


@router.post("/treasury/bank-funding-in")
def post_master_bank_funding_in(
    payload: BankFundingInCreateRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Records branch bank funding received from Head Office, Other Branch, or Other Area."""
    from services.idempotency_service import IdempotencyService
    target_branch, branch_id, target_date, _ = _resolve_bm_treasury_target(
        current_user, uow, branch, payload.date, "record bank funding receipt"
    )
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "date": target_date.isoformat(),
        "source_type": payload.source_type,
        "amount": payload.amount,
        "reason": payload.reason,
        "reference": payload.reference,
        "bank_account_code": payload.bank_account_code,
    }

    def _run():
        tx_id = BranchTreasuryRequestService.post_direct_bank_funding_in(
            uow=uow,
            branch_name=target_branch,
            branch_id=branch_id,
            posting_date=target_date,
            source_type=payload.source_type,
            amount=payload.amount,
            reason=payload.reason,
            actor_username=current_user.username,
            actor_role=current_user.role,
            reference=payload.reference,
            bank_account_code=payload.bank_account_code,
            idempotency_key=idem_key,
        )
        return {
            "success": True,
            "treasury_id": tx_id,
            "message": f"Bank funding receipt (₦{payload.amount:,.2f}) recorded.",
        }

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_bank_funding_in",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=_run,
    )


@router.post("/treasury/withdrawal-request")
def submit_branch_bank_withdrawal_request(
    payload: BranchBankWithdrawalCreateRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Submits a manual branch-level bank withdrawal request requiring Area Manager approval."""
    from services.idempotency_service import IdempotencyService
    _, branch_id, target_date, actor_user_id = _resolve_bm_treasury_target(
        current_user, uow, branch, payload.date, "submit branch bank withdrawal request"
    )
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "date": target_date.isoformat(),
        "category": payload.category,
        "amount": payload.amount,
        "reason": payload.reason,
        "beneficiary": payload.beneficiary,
        "reference": payload.reference,
        "sub_account_code": payload.sub_account_code,
        "bank_account_code": payload.bank_account_code,
    }
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_withdrawal_request",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=lambda: BranchTreasuryRequestService.submit_branch_bank_withdrawal(
            uow=uow,
            branch_id=branch_id,
            posting_date=target_date,
            category=payload.category,
            amount=payload.amount,
            reason=payload.reason,
            requested_by_id=actor_user_id,
            reference=payload.reference,
            beneficiary=payload.beneficiary,
            sub_account_code=payload.sub_account_code,
            bank_account_code=payload.bank_account_code,
            idempotency_key=idem_key,
        ),
    )


@router.post("/treasury/co-expenses/approve")
def approve_co_cash_expense_request(
    payload: TreasuryRequestReviewRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Branch Manager approves a pending CO local field cash expense and posts DR 4000 / CR 1000."""
    from services.idempotency_service import IdempotencyService
    _, branch_id, _, actor_user_id = _resolve_bm_treasury_target(
        current_user, uow, branch, BusinessDateService.get_nigeria_today().isoformat(), "approve CO cash expense"
    )
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "request_id": payload.request_id,
        "notes": payload.notes,
        "action": "approve_co_cash_expense",
    }
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_approve_co_expense",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=lambda: BranchTreasuryRequestService.approve_co_cash_expense(
            uow=uow,
            request_id=payload.request_id,
            bm_user_id=actor_user_id,
            branch_id=branch_id,
            review_notes=payload.notes,
            idempotency_key=idem_key,
        ),
    )


@router.post("/treasury/co-expenses/reject")
def reject_co_cash_expense_request(
    payload: TreasuryRequestReviewRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    branch: Optional[str] = Query(None, description="Target branch name for multi-branch roles"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "Admin", "Super Admin", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow),
):
    """Branch Manager rejects a pending CO local field cash expense request."""
    from services.idempotency_service import IdempotencyService
    _, branch_id, _, actor_user_id = _resolve_bm_treasury_target(
        current_user, uow, branch, BusinessDateService.get_nigeria_today().isoformat(), "reject CO cash expense"
    )
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "request_id": payload.request_id,
        "notes": payload.notes or "",
        "action": "reject_co_cash_expense",
    }
    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_reject_co_expense",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=lambda: BranchTreasuryRequestService.reject_co_cash_expense(
            uow=uow,
            request_id=payload.request_id,
            bm_user_id=actor_user_id,
            branch_id=branch_id,
            review_notes=payload.notes or "",
        ),
    )


@router.get("/co-aggregation", response_model=CoAggregationResponse)
def get_co_aggregation(
    date_str: Optional[str] = Query(None, alias="date", description="Target ISO date (YYYY-MM-DD)"),
    officer: Optional[str] = Query(None, description="Target Credit Officer username"),
    branch: Optional[str] = Query(None, description="Branch name override for regional/admin roles"),
    force_rebuild: bool = Query(False, description="Force recomputation of officer projection"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns individual Credit Officer Daily Cashbook Ledger for BM/AM verification (app.py L11694-11870).
    """
    from config.roles import is_non_branch_label

    target_branch = branch if (branch and current_user.role in ["AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"]) else current_user.branch
    if is_non_branch_label(target_branch):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Please select an operational branch to view officer cashbook aggregation.")
    branch_id = uow.cashbook._resolve_branch_id(target_branch)
    check_branch_access(current_user, branch_id, "view co aggregation")

    if date_str:
        try:
            target_date = date.fromisoformat(date_str)
        except ValueError:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid date format. Use YYYY-MM-DD.")
    else:
        target_date = BusinessDateService.get_business_date(uow, target_branch)

    iso_date = target_date.isoformat()
    is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)

    # Resolve Branch Officers (strictly scoped to target branch)
    branch_cos = []
    try:
        all_users = uow.users.find_all()
        branch_cos = [
            u for u in all_users
            if u.role in ["CO", "Officer", "Credit Officer", "CREDIT_OFFICER"] and (u.branch_id == branch_id or (target_branch and u.branch_name == target_branch))
        ]
    except Exception:
        branch_cos = []

    officer_options: List[OfficerOption] = [
        OfficerOption(
            username=u.username,
            full_name=u.full_name or u.username,
            display=f"{u.full_name} ({u.username})" if u.full_name else u.username
        )
        for u in branch_cos
    ]

    target_co = officer or (officer_options[0].username if officer_options else current_user.username)
    officer_uuid = uow.loans._resolve_officer_id(target_co)

    # Rebuild & fetch CO cashbook projection
    bf_cash = t_sav = t_r12w = t_r24w = t_r60d = t_r120d = t_rmth = t_cont = t_bwd = t_asale = t_app = t_pb = t_bon = t_cfd = 0.0
    t_d11 = t_d20 = t_w11 = t_w20 = t_mm = t_misc = t_pwd = t_exp = t_bdep = t_lres = t_ltrans = t_cc = 0.0
    d_act = d_act_120d = w_act_12 = w_act_24 = m_act = 0.0
    left_total = right_total = closing_bal = 0.0

    if officer_uuid and branch_id:
        try:
            from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
            c = {}
            if force_rebuild or is_open:
                c = CoCashbookProjectionBuilder.rebuild_co_projection(uow, branch_id, officer_uuid, target_date) or {}
            if not c:
                res_co = uow.client.table("co_cashbooks").select("*").eq("date", iso_date).eq("branch_id", branch_id).eq("officer_id", officer_uuid).execute()
                if not res_co.data:
                    c = CoCashbookProjectionBuilder.rebuild_co_projection(uow, branch_id, officer_uuid, target_date) or {}
                    if not c:
                        res_co = uow.client.table("co_cashbooks").select("*").eq("date", iso_date).eq("branch_id", branch_id).eq("officer_id", officer_uuid).execute()
                        c = res_co.data[0] if res_co.data else {}
                else:
                    c = res_co.data[0]
            if c:
                bf_cash = float(c.get("opening_balance") or 0)
                t_sav = float(c.get("savings_deposit") or 0)
                t_lres = float(c.get("laps_reserve") or 0)
                t_r60d = float(c.get("rep_daily") or 0)
                t_r120d = float(c.get("rep_120_days") or 0)
                t_r12w = float(c.get("rep_12_weeks") or 0)
                t_r24w = float(c.get("rep_24_weeks") or 0)
                t_rmth = float(c.get("rep_monthly") or 0)
                t_d11 = float(c.get("daily_11_pct") or 0)
                t_d20 = float(c.get("daily_20_pct") or 0)
                t_w11 = float(c.get("weekly_11_pct") or 0)
                t_w20 = float(c.get("weekly_20_pct") or 0)
                t_mm = float(c.get("risk_premium_returns") or 0)
                t_cont = float(c.get("contingency") or 0)
                t_app = float(c.get("app_fee") or 0) + float(c.get("credit_form") or 0)
                t_cfd = float(c.get("credit_form_damage") or 0)
                t_pb = float(c.get("passbook") or 0)
                t_bon = float(c.get("bonus") or 0)
                t_misc = float(c.get("misc_fees") or 0)
                t_cc = float(c.get("cash_and_carry") or 0)
                t_asale = float(c.get("asset_credit_sales") or 0)
                t_bwd = float(c.get("bank_withdrawal") or 0)
                t_pwd = float(c.get("product_withdrawal") or 0)
                t_exp = float(c.get("office_expenses") or 0)
                t_bdep = float(c.get("bank_deposit") or 0)
                t_ltrans = float(c.get("laps_returns") or 0)
                d_act = float(c.get("disb_60d") or 0)
                d_act_120d = float(c.get("disb_120d") or 0)
                w_act_12 = float(c.get("disb_12w") or 0)
                w_act_24 = float(c.get("disb_24w") or 0)
                m_act = float(c.get("disb_mth") or 0)
                left_total = float(c.get("total_inflows") or 0)
                right_total = float(c.get("total_outflows") or 0)
                closing_bal = float(c.get("closing_balance") or 0)
        except Exception as e:
            print(f"Error loading CO projection: {e}")

    if left_total == 0 and right_total == 0:
        left_total = (
            bf_cash + t_lres + t_sav + t_r60d + t_r120d + t_r12w + t_r24w + t_rmth +
            t_d11 + t_d20 + t_w11 + t_w20 + t_mm + t_cont + t_app + t_cfd + t_pb + t_bon + t_misc +
            t_asale + t_cc + t_bwd
        )
        right_total = (
            d_act + d_act_120d + w_act_12 + w_act_24 + m_act +
            t_pwd + t_exp + t_ltrans + t_bdep
        )
        closing_bal = left_total - right_total

    inflow_dict = {
        "Opening Balance": bf_cash,
        "Savings Deposit": t_sav + t_misc,
        "Credit Rep (Daily)": t_r60d,
        "Credit Rep (120 Days)": t_r120d,
        "Credit Rep (12 Weeks)": t_r12w,
        "Credit Rep (24 Weeks)": t_r24w,
        "Credit Rep (Monthly)": t_rmth,
        "Laps Reserve": t_lres,
        "Asset Credit Sales": t_asale,
        "Cash & Carry": t_cc,
        "Daily 11% Markup": t_d11,
        "Daily 20% Markup": t_d20,
        "Weekly 11% Markup": t_w11,
        "Weekly 20% Markup": t_w20,
        "Monthly / 20% Markup": t_mm,
        "Contingency (1%)": t_cont,
        "Credit Form / App Fee": t_app,
        "Credit Form Damage": t_cfd,
        "Pass Book": t_pb,
        "Bonus": t_bon,
        "Bank Withdrawal": t_bwd,
    }

    outflow_dict = {
        "Active Loan (Daily)": d_act,
        "Active Loan (120 Days)": d_act_120d,
        "Active Loan (12 Weeks)": w_act_12,
        "Active Loan (24 Weeks)": w_act_24,
        "Active Loan (Monthly)": m_act,
        "Product / Savings Withdrawal": t_pwd,
        "Office Expenses": t_exp,
        "LAPS Returns / Payouts": t_ltrans,
        "Bank Deposit": t_bdep,
    }

    can_close_day = is_open and "closed" not in open_reason.lower()

    return CoAggregationResponse(
        date=iso_date,
        branch=target_branch,
        officer=target_co,
        officers=officer_options,
        opening_balance=bf_cash,
        inflows=inflow_dict,
        outflows=outflow_dict,
        total_inflows=left_total,
        total_outflows=right_total,
        closing_balance=closing_bal,
        is_open=is_open,
        open_reason=open_reason,
        can_close_day=can_close_day
    )


@router.post("/eod-close")
def execute_eod_day_close(
    payload: EodCloseRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Finalizes daily cashbook and advances branch business date to next working day.
    """
    from services.idempotency_service import IdempotencyService
    target_branch = payload.branch or (current_user.branch if current_user.role in ["BM", "Branch Manager"] else None)
    if payload.branch_id:
        branch_id = payload.branch_id
    elif target_branch:
        branch_id = uow.cashbook._resolve_branch_id(target_branch)
    else:
        branch_id = uow.cashbook._resolve_branch_id(current_user.branch)

    check_branch_access(current_user, branch_id, "execute EOD day close")

    try:
        target_date = date.fromisoformat(payload.date)
    except ValueError:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid date format. Use YYYY-MM-DD.")

    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "date": payload.date,
        "reason_tag": payload.reason_tag,
        "notes": payload.notes,
    }

    def _run():
        eod_allowed, eod_reason, eod_already_closed = BusinessDateService.can_execute_eod_close(uow, branch_id, target_date)
        if eod_already_closed:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"EOD Day Close Already Executed for {payload.date}."
            )
        elif not eod_allowed:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Cannot execute Day Close ({eod_reason})."
            )

        combined_notes = None
        if payload.reason_tag and payload.notes:
            combined_notes = f"[{payload.reason_tag}] {payload.notes.strip()}"
        elif payload.reason_tag:
            combined_notes = f"[{payload.reason_tag}]"
        elif payload.notes:
            combined_notes = payload.notes.strip()

        success = BusinessDateService.close_business_date(
            uow,
            branch_id,
            target_date,
            closed_by=current_user.username,
            notes=combined_notes
        )
        if success:
            today_wat = BusinessDateService.get_nigeria_today()
            if target_date < today_wat:
                msg = (
                    f"Successfully executed Catch-Up Day Close for {payload.date}! "
                    f"Balances carried forward to active operations ({today_wat.isoformat()})."
                )
            else:
                msg = f"Successfully executed Day Close for {payload.date}! Operational date advanced to next working day."
            return {"success": True, "message": msg}
        raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail="Failed to execute EOD day close.")

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_eod_close",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=_run,
    )


COL_RENAME_EXCEL = {
    "date": "Date",
    "opening_balance": "Opening Balance",
    "savings_deposit": "Savings Deposit (Amount)",
    "rep_daily": "Credit Repayment (60 days)",
    "rep_120_days": "Credit Repayment (120 days)",
    "rep_12_weeks": "Credit Repayment (12 weeks)",
    "rep_24_weeks": "Credit Repayment (24 weeks)",
    "rep_monthly": "Credit Repayment (Monthly)",
    "laps_reserve": "Laps Reserve",
    "funds_received_ho": "Funds Received from Head Office",
    "funds_received_other_branch": "Funds Received from Branch Office",
    "funds_received_other_area": "Funds Received from Other Areas",
    "asset_credit_sales": "Asset Credit Sales",
    "cash_and_carry": "Cash & Carry",
    "loan_received_asset": "Funds Received from Asset",
    "loan_received_finance": "Funds from Finance",
    "daily_11_pct": "Daily 11%",
    "daily_20_pct": "Daily 20%",
    "weekly_11_pct": "Weekly 11%",
    "weekly_20_pct": "Weekly 20%",
    "risk_premium_returns": "Monthly 11%/20%",
    "contingency": "Contingency (1%)",
    "credit_form_damage": "Credit form damage",
    "bonus": "Bonus",
    "app_fee": "Credit form/App fee",
    "passbook": "Pass book",
    "bank_withdrawal": "Bank withdrawal",
    "adjustment_in": "Adjustment In",
    "total_inflows": "Total Inflows",
    "disb_60d": "60 days",
    "disb_120d": "120 days",
    "disb_12w": "12 weeks",
    "disb_24w": "24 weeks",
    "disb_mth": "Monthly",
    "fund_transferred_other_branch": "Branch Office",
    "fund_transferred_ho": "Head office",
    "fund_to_other_area": "Other Areas",
    "fund_to_asset_program": "Fund To Assets",
    "fund_to_product_finance": "Fund to Finance",
    "product_withdrawal": "Product/Savings withdrawals",
    "staff_salaries": "Staff Salaries",
    "office_expenses": "Office Expenses",
    "laps_returns": "Laps Return",
    "bank_deposit": "Bank Deposit",
    "contingency_out": "Contingency Out",
    "adjustment_out": "Adjustment Out",
    "total_outflows": "Total Outflows",
    "closing_balance": "Closing Balance"
}


def _build_monthly_ledger_dataframe(uow: SupabaseUnitOfWork, selected_branch: str, month: int, year: int) -> pd.DataFrame:
    """
    Builds the monthly master cashbook dataframe with all 46 Excel columns A-AS and dynamic loan disbursements
    (app.py L11960-12098).
    """
    display_cols = [
        # Left Side (Inflows: Cols A–AA)
        "date", "opening_balance", "savings_deposit",
        "rep_daily", "rep_120_days", "rep_12_weeks", "rep_24_weeks", "rep_monthly",
        "laps_reserve",
        "funds_received_ho", "funds_received_other_branch", "funds_received_other_area",
        "asset_credit_sales", "cash_and_carry", "loan_received_asset", "loan_received_finance",
        "daily_11_pct", "daily_20_pct", "weekly_11_pct", "weekly_20_pct", "risk_premium_returns",
        "contingency", "credit_form_damage", "bonus", "app_fee", "passbook", "bank_withdrawal",
        "adjustment_in",
        "total_inflows",
        # Right Side (Outflows: Cols AC–AS)
        "disb_60d", "disb_120d", "disb_12w", "disb_24w", "disb_mth",
        "fund_transferred_other_branch", "fund_transferred_ho", "fund_to_other_area",
        "fund_to_asset_program", "fund_to_product_finance",
        "product_withdrawal", "staff_salaries", "office_expenses",
        "laps_returns", "bank_deposit", "contingency_out",
        "adjustment_out",
        "total_outflows", "closing_balance"
    ]

    from config.roles import is_non_branch_label

    if is_non_branch_label(selected_branch):
        return pd.DataFrame(columns=display_cols)

    _, last_day = monthrange(year, month)
    start_date = f"{year}-{month:02d}-01"
    end_date = f"{year}-{month:02d}-{last_day:02d}"

    filters = CashbookFilter()
    filters.branch = selected_branch
    filters.start_date = start_date
    filters.end_date = end_date
    entries = uow.cashbook.find_range(filters)

    result_data = [CashbookMapper.to_database(e) for e in entries] if entries else []

    if not result_data:
        return pd.DataFrame(columns=display_cols)

    ledger_df = pd.DataFrame(result_data)
    ledger_df["date"] = pd.to_datetime(ledger_df["date"], errors='coerce').dt.strftime("%Y-%m-%d")
    ledger_df.sort_values(by="date", ascending=True, inplace=True)
    ledger_df.reset_index(drop=True, inplace=True)

    for c in display_cols:
        if c not in ledger_df.columns:
            ledger_df[c] = 0.0
        elif c != "date":
            ledger_df[c] = pd.to_numeric(ledger_df[c], errors='coerce').fillna(0.0)

    return ledger_df[display_cols].copy()


def _resolve_available_branches(current_user: CurrentUser, uow: SupabaseUnitOfWork) -> List[str]:
    from config.roles import is_non_branch_label, is_operational_branch_row

    scope = RBACScopeService.resolve_scope(current_user.to_dict() if hasattr(current_user, 'to_dict') else {
        "id": current_user.id, "username": current_user.username, "role": current_user.role,
        "branch": current_user.branch, "branch_id": current_user.branch_id, "assigned_branches": getattr(current_user, "assigned_branches", [])
    })

    all_operational_branches: List[str] = []
    try:
        res_br = uow.client.table("branches").select("branch_id, name, code, is_operational").eq("is_active", True).execute()
        if res_br.data:
            all_operational_branches = sorted(list(set(
                b["name"] for b in res_br.data
                if b.get("name") and is_operational_branch_row(b)
            )))
    except Exception:
        all_operational_branches = []

    if scope.scope_level == "INSTITUTION" or current_user.role in ["Admin", "Super Admin", "Director", "Auditor", "Internal Auditor", "Account Manager", "Accountant"]:
        return all_operational_branches
    elif scope.scope_level == "REGION" or current_user.role in ["Area Manager", "AM"]:
        return [b for b in (scope.assigned_branch_names or []) if b in all_operational_branches]
    else:
        return [current_user.branch] if not is_non_branch_label(current_user.branch) else []


@router.get("/monthly", response_model=MonthlyLedgerResponse)
def get_monthly_ledger(
    month: int = Query(..., ge=1, le=12, description="Month 1-12"),
    year: int = Query(..., ge=2024, le=2030, description="Year 2024-2030"),
    branch: Optional[str] = Query(None, description="Branch filter"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns monthly tabular ledger reordered strictly to match official Excel
    Credit_Cash_Book_Ledger.xlsx (Columns A-AS), plus monthly summary KPIs (app.py L11900-12191).
    """
    available_branches = _resolve_available_branches(current_user, uow)
    selected_branch = branch if (branch and branch in available_branches) else (available_branches[0] if available_branches else current_user.branch)

    display_df = _build_monthly_ledger_dataframe(uow, selected_branch, month, year)

    if display_df.empty:
        return MonthlyLedgerResponse(
            month=month,
            year=year,
            branch=selected_branch,
            rows=[],
            month_opening=0.0,
            total_month_inflows=0.0,
            total_month_outflows=0.0,
            month_closing=0.0,
            available_branches=available_branches
        )

    # Calculate Monthly KPIs (app.py L12101-12104)
    month_opening = float(display_df.iloc[0]["opening_balance"]) if not display_df.empty else 0.0
    month_inflows = float((display_df["total_inflows"] - display_df["opening_balance"]).sum()) if not display_df.empty else 0.0
    month_outflows = float(display_df["total_outflows"].sum()) if not display_df.empty else 0.0
    month_closing = float(display_df.iloc[-1]["closing_balance"]) if not display_df.empty else 0.0

    rows: List[MonthlyLedgerRow] = []
    for _, r in display_df.iterrows():
        rows.append(MonthlyLedgerRow(
            date=str(r["date"]),
            opening_balance=float(r["opening_balance"]),
            savings_deposit=float(r["savings_deposit"]),
            rep_daily=float(r["rep_daily"]),
            rep_120_days=float(r["rep_120_days"]),
            rep_12_weeks=float(r["rep_12_weeks"]),
            rep_24_weeks=float(r["rep_24_weeks"]),
            rep_monthly=float(r["rep_monthly"]),
            laps_reserve=float(r["laps_reserve"]),
            funds_received_ho=float(r["funds_received_ho"]),
            funds_received_other_branch=float(r["funds_received_other_branch"]),
            funds_received_other_area=float(r["funds_received_other_area"]),
            asset_credit_sales=float(r["asset_credit_sales"]),
            cash_and_carry=float(r["cash_and_carry"]),
            loan_received_asset=float(r["loan_received_asset"]),
            loan_received_finance=float(r["loan_received_finance"]),
            daily_11_pct=float(r["daily_11_pct"]),
            daily_20_pct=float(r["daily_20_pct"]),
            weekly_11_pct=float(r["weekly_11_pct"]),
            weekly_20_pct=float(r["weekly_20_pct"]),
            risk_premium_returns=float(r["risk_premium_returns"]),
            contingency=float(r["contingency"]),
            credit_form_damage=float(r["credit_form_damage"]),
            bonus=float(r["bonus"]),
            app_fee=float(r["app_fee"]),
            passbook=float(r["passbook"]),
            bank_withdrawal=float(r["bank_withdrawal"]),
            adjustment_in=float(r["adjustment_in"]),
            total_inflows=float(r["total_inflows"]),
            disb_60d=float(r["disb_60d"]),
            disb_120d=float(r["disb_120d"]),
            disb_12w=float(r["disb_12w"]),
            disb_24w=float(r["disb_24w"]),
            disb_mth=float(r["disb_mth"]),
            fund_transferred_other_branch=float(r["fund_transferred_other_branch"]),
            fund_transferred_ho=float(r["fund_transferred_ho"]),
            fund_to_other_area=float(r["fund_to_other_area"]),
            fund_to_asset_program=float(r["fund_to_asset_program"]),
            fund_to_product_finance=float(r["fund_to_product_finance"]),
            product_withdrawal=float(r["product_withdrawal"]),
            staff_salaries=float(r["staff_salaries"]),
            office_expenses=float(r["office_expenses"]),
            laps_returns=float(r["laps_returns"]),
            bank_deposit=float(r["bank_deposit"]),
            contingency_out=float(r["contingency_out"]),
            adjustment_out=float(r["adjustment_out"]),
            total_outflows=float(r["total_outflows"]),
            closing_balance=float(r["closing_balance"])
        ))

    return MonthlyLedgerResponse(
        month=month,
        year=year,
        branch=selected_branch,
        rows=rows,
        month_opening=month_opening,
        total_month_inflows=month_inflows,
        total_month_outflows=month_outflows,
        month_closing=month_closing,
        available_branches=available_branches
    )


@router.get("/monthly/export-excel")
def export_monthly_ledger_excel(
    month: int = Query(..., ge=1, le=12, description="Month 1-12"),
    year: int = Query(..., ge=2024, le=2030, description="Year 2024-2030"),
    branch: Optional[str] = Query(None, description="Branch filter"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin", "Director", "Executive", "Auditor", "Internal Auditor", "Account Manager", "Accountant"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Exports monthly tabular ledger as an Excel (.xlsx) file with sheet name 'Ledger Data',
    matching Streamlit's official Excel export (app.py L12173-12185).
    """
    available_branches = _resolve_available_branches(current_user, uow)
    selected_branch = branch if (branch and branch in available_branches) else (available_branches[0] if available_branches else current_user.branch)

    display_df = _build_monthly_ledger_dataframe(uow, selected_branch, month, year)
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
        display_df_renamed = pd.concat(
            [display_df_renamed, pd.DataFrame([total_row])],
            ignore_index=True,
        )

    output = io.BytesIO()
    with pd.ExcelWriter(output, engine='openpyxl') as writer:
        display_df_renamed.to_excel(writer, sheet_name='Ledger Data', index=False)
    output.seek(0)

    month_str = datetime(year, month, 1).strftime('%B_%Y')
    filename = f"ICARE_Master_Cashbook_{selected_branch}_{month_str}.xlsx"

    return StreamingResponse(
        output,
        media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'}
    )


@router.post("/reversals/approve")
def approve_correction(
    payload: ReversalActionRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    from services.idempotency_service import IdempotencyService
    res = uow.client.table("correction_requests").select("branch_id").eq("id", payload.request_id).execute()
    if not res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Correction request not found.")
    req_branch_id = res.data[0].get("branch_id")
    check_branch_access(current_user, req_branch_id, "approve correction requests")
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "branch_id": req_branch_id, "action": "approve_reversal"}

    def _run():
        approver = current_user.id or current_user.username
        CorrectionService.approve_correction(uow, payload.request_id, approved_by=approver)
        return {"success": True, "message": "Reversal approved and executed atomically!"}

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_approve_reversal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=req_branch_id,
        handler_fn=_run,
    )


@router.post("/reversals/reject")
def reject_correction(
    payload: ReversalActionRequest,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Rejects pending correction request (app.py L11640-11648).
    """
    from services.idempotency_service import IdempotencyService
    res = uow.client.table("correction_requests").select("branch_id").eq("id", payload.request_id).execute()
    if not res.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Correction request not found.")
    req_branch_id = res.data[0].get("branch_id")
    check_branch_access(current_user, req_branch_id, "reject correction requests")
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {"request_id": payload.request_id, "branch_id": req_branch_id, "action": "reject_reversal"}

    def _run():
        approver = current_user.id or current_user.username
        CorrectionService.reject_correction(uow, payload.request_id, approved_by=approver)
        return {"success": True, "message": "Reversal rejected successfully."}

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_reject_reversal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=req_branch_id,
        handler_fn=_run,
    )


@router.post("/reversals/flag-treasury")
def flag_treasury_for_reversal(
    payload: TreasuryReversalRequestInput,
    x_idempotency_key: Optional[str] = Header(default=None, alias="X-Idempotency-Key"),
    current_user: CurrentUser = Depends(require_role(["BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Submits a branch treasury transaction reversal request for approval (app.py L11675-11688).
    """
    from services.idempotency_service import IdempotencyService
    if not payload.reason.strip():
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Please provide a reason for the reversal request.")

    branch_id = uow.cashbook._resolve_branch_id(current_user.branch)
    idem_key = IdempotencyService.resolve_key(payload.idempotency_key, x_idempotency_key)
    req_payload = {
        "branch_id": branch_id,
        "transaction_id": payload.transaction_id,
        "reason": payload.reason.strip(),
    }

    def _run():
        res_t = uow.client.table("treasury_transactions") \
            .select("id, is_reversal, reference") \
            .eq("id", payload.transaction_id) \
            .eq("branch_id", branch_id) \
            .limit(1) \
            .execute()
        if not res_t.data:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Treasury transaction not found for your branch.")
        t_row = res_t.data[0]
        if t_row.get("is_reversal") or str(t_row.get("reference") or "").startswith("REV-"):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="A reversal entry cannot be reversed again.")
        res_already = uow.client.table("treasury_transactions").select("id").eq("reversal_of", payload.transaction_id).limit(1).execute()
        if res_already.data:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="This treasury transaction has already been reversed.")

        req_id = CorrectionService.request_correction(
            uow=uow,
            record_id=payload.transaction_id,
            record_type="Treasury",
            reason=payload.reason.strip(),
            requested_by=current_user.id or current_user.username,
            branch_id=branch_id,
            idempotency_key=idem_key,
        )
        return {"success": True, "request_id": req_id, "message": f"Treasury reversal request submitted! (Ref: #{req_id[:8]})"}

    return IdempotencyService.execute_idempotent(
        uow=uow,
        key=idem_key,
        scope="bm_cashbook_flag_treasury_reversal",
        payload=req_payload,
        user_id=current_user.id,
        branch_id=branch_id,
        handler_fn=_run,
    )
