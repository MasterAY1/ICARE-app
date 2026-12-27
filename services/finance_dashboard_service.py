"""
services/finance_dashboard_service.py
Dedicated Read-Only Aggregation Service for the Finance Manager (Account Manager / HO-FIN) Workspace.

Sources of Truth:
- Liquidity & 3-Way Bank Position: `financial_ledger_entries` (Accounts 1000, 1050, 1051, 1052)
- Cashbook Closing Variance: `master_cashbook` vs Ledger Account 1000
- Bank Statement Variance: `monthly_statement_reconciliations` vs Ledger Accounts 1050/1051/1052
- Head Office & Inter-Entity Flows: `financial_ledger_entries` (3100-3140, 2040, expense/salary sub-accounts)
- Bonus Qualification: `InstitutionPerformanceService` (exclusive to HO-FIN / Admin)
- Monthly Close Tracker: `monthly_report_submissions` + bulk unclosed prior EOD check

Strict Governance:
- Zero mutation side effects in read paths.
- Zero hardcoded or simulated financial metrics.
- Zero emojis or raw GL codes in user-facing labels.
"""
import calendar
from collections import defaultdict
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Set, Tuple

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from interfaces.unit_of_work import UnitOfWork
from services.business_date_service import BusinessDateService
from services.coa_catalog import (
    ALL_EXPENSE_CODES,
    BANK1_CODES,
    BANK2_CODES,
    BANK_ACCOUNT_CODES,
    CASHBOOK_SALARY_ACCOUNTS,
    CONTINGENCY_RESERVE_CODE,
    FUND_ACCOUNT_CODES,
)
from services.institution_performance_service import InstitutionPerformanceService


_CUTOVER_EVENTS: Set[str] = {
    "OpeningVaultCashBF",
    "OpeningVaultCashBF_Reversed",
    "OpeningBankCashBF",
    "OpeningBankCashBF_Reversed",
    "FiscalYearClosed",
}

_FUND_IN_REVERSED_EVENTS: Set[str] = {
    "CashTransferred_HO_In_Reversed",
    "AssetFundReceived_Reversed",
    "BranchFundReceived_Reversed",
    "AreaFundReceived_Reversed",
    "InternalFundReceived_Reversed",
    "AssetInventoryAllocatedFromHO_Reversed",
    "AssetInventoryAllocationReversed",
    "CashAndCarryClearedToAssetFund_Reversed",
    "CashAndCarryClearedReversed",
}

_FUND_OUT_REVERSED_EVENTS: Set[str] = {
    "CashTransferred_HO_Out_Reversed",
    "AssetFundRemitted_Reversed",
    "BranchFundTransferred_Reversed",
    "AreaFundTransferred_Reversed",
    "InternalFundTransferred_Reversed",
}

_CONTINGENCY_REMIT_EVENTS: Set[str] = {
    "ContingencyRemitted",
    "ContingencyRemittedReversed",
    "ContingencyRemitted_Reversed",
}

_BANK_EXPENSE_EVENTS: Set[str] = {
    "BankExpenseRecorded",
    "BankExpenseReversed",
    "BankChargesRecorded",
    "BankChargesReversed",
}

_FUND_CHANNEL_META: List[Tuple[str, str, str]] = [
    ("3100", "ho_main", "Head Office (Main)"),
    ("3110", "ho_asset", "Head Office (Asset)"),
    ("3120", "branch_office", "Branch Office"),
    ("3130", "other_area", "Other Area"),
    ("3140", "internal", "Internal Fund"),
]

_CLOSE_STATUS_LABELS: Dict[str, str] = {
    "DRAFT": "Draft",
    "BM_SUBMITTED": "Submitted by BM",
    "RETURNED_FOR_CORRECTION": "Returned for Correction",
    "AM_VERIFIED": "Endorsed by AM",
    "AREA_SEALED": "Area Sealed",
    "ADMIN_LOCKED": "Locked",
}


def _extract_tx_meta(row: Dict[str, Any]) -> Tuple[str, str]:
    """Returns (posting_date, event_type) from a joined ledger entry row."""
    tx = row.get("financial_transactions")
    if isinstance(tx, list):
        tx = tx[0] if tx and isinstance(tx[0], dict) else {}
    elif not isinstance(tx, dict):
        tx = {}
    p_date = str(tx.get("posting_date") or "")[:10]
    ev = tx.get("event_store")
    if isinstance(ev, list):
        ev = ev[0] if ev and isinstance(ev[0], dict) else {}
    elif not isinstance(ev, dict):
        ev = {}
    ev_type = str(ev.get("event_type") or "")
    return p_date, ev_type


class FinanceDashboardService:
    """Read-only institutional treasury, payroll bonus qualification, and monthly close service."""

    @classmethod
    def build_finance_dashboard(
        cls,
        uow: UnitOfWork,
        *,
        period: str = "today",
        year: Optional[int] = None,
        month: Optional[int] = None,
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        p_win = InstitutionPerformanceService.resolve_period_window(
            period=period,
            year=year,
            month=month,
            business_date=business_date,
        )
        s_date: str = p_win["start_str"]
        e_date: str = p_win["end_str"]
        ref_date: date = p_win["ref_date"]
        ref_date_str: str = ref_date.isoformat()
        close_year: int = int(p_win["year"])
        close_month: int = int(p_win["month"] or ref_date.month)

        # 1. Operational branches + Area directory
        branches: List[Dict[str, Any]] = []
        try:
            q_b = uow.client.table("branches").select(
                "branch_id, name, code, zone_id, is_active, is_operational"
            )
            for b in fetch_all_paginated(q_b):
                if (
                    isinstance(b, dict)
                    and b.get("branch_id")
                    and b.get("is_active") is not False
                    and is_operational_branch_row(b)
                ):
                    branches.append(b)
        except Exception:
            branches = []
        branches.sort(key=lambda r: str(r.get("name") or "").lower())
        branch_ids = [str(b["branch_id"]) for b in branches]
        branch_id_set = set(branch_ids)

        branch_area_map, _, _ = InstitutionPerformanceService._load_branch_area_directory(uow, branches)

        # 2. Liquidity & 3-Way Bank Position (Ledger SOT, cumulative up to e_date)
        liquidity_data = cls._compute_liquidity_and_reconciliation(
            uow=uow,
            branches=branches,
            branch_id_set=branch_id_set,
            branch_area_map=branch_area_map,
            e_date=e_date,
            ref_date_str=ref_date_str,
            close_year=close_year,
            close_month=close_month,
        )

        # 3. Head Office & Inter-Entity Treasury Flows (period [s_date, e_date])
        treasury_flows = cls._compute_treasury_flows(
            uow=uow,
            branch_id_set=branch_id_set,
            s_date=s_date,
            e_date=e_date,
        )

        # 4. Salary-Linked Disbursement Bonus Qualification (EXCLUSIVE to HO-FIN / Admin)
        bonus_qualification = cls._compute_bonus_qualification(
            uow=uow,
            p_win=p_win,
            ref_date_str=ref_date_str,
            branch_area_map=branch_area_map,
        )

        # 5. Monthly Financial Close & Statutory Sign-Off Tracker
        monthly_close = cls._compute_monthly_close_tracker(
            uow=uow,
            branches=branches,
            branch_id_set=branch_id_set,
            branch_area_map=branch_area_map,
            close_year=close_year,
            close_month=close_month,
            ref_date=ref_date,
        )

        return {
            "period": p_win["period"],
            "period_meta": {
                "period": p_win["period"],
                "start_date": s_date,
                "end_date": e_date,
                "eval_cutoff": p_win["eval_cutoff_str"],
                "label": p_win["label"],
                "elapsed_months": p_win["elapsed_months"],
                "year": close_year,
                "month": close_month,
                "business_date": ref_date_str,
            },
            "liquidity_summary": liquidity_data["summary"],
            "branch_liquidity": liquidity_data["branches"],
            "treasury_flows": treasury_flows,
            "bonus_qualification": bonus_qualification,
            "monthly_close": monthly_close,
        }

    @classmethod
    def _compute_liquidity_and_reconciliation(
        cls,
        *,
        uow: UnitOfWork,
        branches: List[Dict[str, Any]],
        branch_id_set: Set[str],
        branch_area_map: Dict[str, str],
        e_date: str,
        ref_date_str: str,
        close_year: int,
        close_month: int,
    ) -> Dict[str, Any]:
        vault_by_b: Dict[str, float] = defaultdict(float)
        bank1_raw_by_b: Dict[str, float] = defaultdict(float)
        legacy_bank_by_b: Dict[str, float] = defaultdict(float)
        bank2_by_b: Dict[str, float] = defaultdict(float)
        month_end_bank_by_b: Dict[str, float] = defaultdict(float)

        month_end_str = f"{close_year:04d}-{close_month:02d}-{calendar.monthrange(close_year, close_month)[1]:02d}"
        query_upper = max(e_date, month_end_str)

        try:
            q_liq = (
                uow.client.table("financial_ledger_entries")
                .select("branch_id, account_code, side, amount, financial_transactions!inner(posting_date)")
                .in_("account_code", ["1000", *BANK_ACCOUNT_CODES])
                .lte("financial_transactions.posting_date", query_upper)
            )
            for row in fetch_all_paginated(q_liq):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                if not bid or (branch_id_set and bid not in branch_id_set):
                    continue
                tx = row.get("financial_transactions")
                if isinstance(tx, list):
                    tx = tx[0] if tx and isinstance(tx[0], dict) else {}
                elif not isinstance(tx, dict):
                    tx = {}
                p_date = str(tx.get("posting_date") or "")[:10]
                code = str(row.get("account_code") or "").strip()
                side_l = str(row.get("side") or "").strip().lower()
                amt = float(row.get("amount") or 0.0)
                signed = amt if side_l == "debit" else -amt
                if (not p_date) or (p_date <= e_date):
                    if code == "1000":
                        vault_by_b[bid] += signed
                    elif code == "1051":
                        bank1_raw_by_b[bid] += signed
                    elif code == "1050":
                        legacy_bank_by_b[bid] += signed
                    elif code == "1052":
                        bank2_by_b[bid] += signed
                if code in BANK_ACCOUNT_CODES and ((not p_date) or (p_date <= month_end_str)):
                    month_end_bank_by_b[bid] += signed
        except Exception:
            pass

        # Latest master_cashbook row on or before e_date per branch + row on ref_date_str
        latest_cb_by_b: Dict[str, Dict[str, Any]] = {}
        ref_cb_by_b: Dict[str, Dict[str, Any]] = {}
        try:
            q_cb = (
                uow.client.table("master_cashbook")
                .select("branch_id, date, closing_balance, total_inflows, total_outflows, opening_balance, status")
                .lte("date", e_date)
                .order("date", desc=False)
            )
            for row in fetch_all_paginated(q_cb):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                d_str = str(row.get("date") or "")[:10]
                if not bid or (branch_id_set and bid not in branch_id_set) or not d_str:
                    continue
                prev = latest_cb_by_b.get(bid)
                if prev is None or d_str >= str(prev.get("date") or "")[:10]:
                    latest_cb_by_b[bid] = row
                if d_str == ref_date_str:
                    ref_cb_by_b[bid] = row
        except Exception:
            pass

        # Saved bank statement reconciliations for (close_year, close_month)
        recon_by_b: Dict[str, Dict[str, Any]] = {}
        try:
            q_rec = (
                uow.client.table("monthly_statement_reconciliations")
                .select("branch_id, data")
                .eq("year", close_year)
                .eq("month", close_month)
            )
            for row in fetch_all_paginated(q_rec):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                data = row.get("data")
                if bid and isinstance(data, dict):
                    recon_by_b[bid] = data
        except Exception:
            pass

        # EOD confirmation status on ref_date_str
        eod_by_b: Dict[str, str] = {}
        try:
            q_eod = (
                uow.client.table("area_eod_confirmations")
                .select("branch_id, closure_date, status")
                .eq("closure_date", ref_date_str)
            )
            for row in fetch_all_paginated(q_eod):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                if bid:
                    eod_by_b[bid] = str(row.get("status") or "").strip().upper()
        except Exception:
            pass

        branch_rows: List[Dict[str, Any]] = []
        tot_vault = 0.0
        tot_bank1 = 0.0
        tot_bank1_raw = 0.0
        tot_legacy = 0.0
        tot_bank2 = 0.0
        variance_count = 0
        reconciled_count = 0
        eod_closed_count = 0

        for b in branches:
            bid = str(b["branch_id"])
            bname = str(b.get("name") or b.get("code") or "Branch")
            area_name = branch_area_map.get(bid, "Assigned Region")

            v_cash = round(vault_by_b.get(bid, 0.0), 2)
            b1_raw = round(bank1_raw_by_b.get(bid, 0.0), 2)
            b_leg = round(legacy_bank_by_b.get(bid, 0.0), 2)
            b1 = round(b1_raw + b_leg, 2)
            b2 = round(bank2_by_b.get(bid, 0.0), 2)
            b_tot = round(b1 + b2, 2)
            tot_cb = round(v_cash + b_tot, 2)

            cb_row = latest_cb_by_b.get(bid)
            if cb_row is not None:
                cb_close = round(float(cb_row.get("closing_balance") or 0.0), 2)
                cb_var = round(cb_close - v_cash, 2)
            else:
                cb_close = 0.0
                cb_var = 0.0 if abs(v_cash) < 0.01 else round(0.0 - v_cash, 2)

            rec_data = recon_by_b.get(bid)
            stmt_entered = False
            stmt_closing: Optional[float] = None
            stmt_variance: Optional[float] = None
            if isinstance(rec_data, dict):
                banks_list = [x for x in (rec_data.get("banks") or []) if isinstance(x, dict)]
                ref_text = str(rec_data.get("statement_reference") or "").strip()
                entered_sum = round(sum(float(x.get("closing_balance") or 0.0) for x in banks_list), 2)
                has_stmt_amount = any(abs(float(x.get("closing_balance") or 0.0)) > 0.001 for x in banks_list)
                if has_stmt_amount or ref_text:
                    stmt_entered = True
                    stmt_closing = entered_sum
                    month_end_b_tot = round(month_end_bank_by_b.get(bid, 0.0), 2)
                    stmt_variance = round(entered_sum - month_end_b_tot, 2)

            has_cash_var = abs(cb_var) > 0.01
            has_bank_var = bool(stmt_entered and stmt_variance is not None and abs(stmt_variance) > 0.01)
            has_variance = has_cash_var or has_bank_var
            if has_variance:
                var_status = "VARIANCE"
                var_label = "Variance Detected"
                variance_count += 1
            elif stmt_entered:
                var_status = "RECONCILED"
                var_label = "Statement Matched"
                reconciled_count += 1
            else:
                var_status = "LEDGER_MATCHED"
                var_label = "Ledger Balanced"

            # EOD status on ref_date_str
            eod_st = eod_by_b.get(bid, "")
            ref_cb = ref_cb_by_b.get(bid)
            cb_st = str((ref_cb or {}).get("status") or "").strip().upper()
            if eod_st == "AREA_LOCKED":
                eod_status = "AREA_LOCKED"
                eod_label = "Area Locked"
                eod_closed_count += 1
            elif eod_st == "BRANCH_CONFIRMED" or cb_st in ("CLOSED", "VERIFIED"):
                eod_status = "CLOSED"
                eod_label = "Closed"
                eod_closed_count += 1
            elif ref_cb is not None:
                has_act = any(
                    abs(float(ref_cb.get(k) or 0.0)) > 0.01
                    for k in ("total_inflows", "total_outflows")
                )
                if has_act:
                    eod_status = "EOD_PENDING"
                    eod_label = "EOD Pending"
                else:
                    eod_status = "OPEN"
                    eod_label = "Open"
            else:
                eod_status = "OPEN"
                eod_label = "Open"

            tot_vault += v_cash
            tot_bank1 += b1
            tot_bank1_raw += b1_raw
            tot_legacy += b_leg
            tot_bank2 += b2

            branch_rows.append({
                "branch_id": bid,
                "branch_name": bname,
                "area_name": area_name,
                "vault_cash": v_cash,
                "bank_1_balance": b1,
                "bank_1_raw_balance": b1_raw,
                "legacy_bank_balance": b_leg,
                "bank_2_balance": b2,
                "total_bank_balance": b_tot,
                "total_cash_and_bank": tot_cb,
                "cashbook_closing_balance": cb_close,
                "cashbook_variance": cb_var,
                "bank_statement_entered": stmt_entered,
                "bank_statement_closing": stmt_closing,
                "bank_statement_variance": stmt_variance,
                "has_variance": has_variance,
                "variance_status": var_status,
                "variance_label": var_label,
                "eod_status": eod_status,
                "eod_label": eod_label,
            })

        total_bank_all = round(tot_bank1 + tot_bank2, 2)
        return {
            "summary": {
                "total_vault_cash": round(tot_vault, 2),
                "total_bank_1": round(tot_bank1, 2),
                "total_bank_1_raw": round(tot_bank1_raw, 2),
                "total_legacy_bank": round(tot_legacy, 2),
                "total_bank_2": round(tot_bank2, 2),
                "total_bank_balances": total_bank_all,
                "total_cash_and_bank": round(tot_vault + total_bank_all, 2),
                "branches_count": len(branch_rows),
                "branches_with_variance": variance_count,
                "branches_statement_reconciled": reconciled_count,
                "branches_eod_closed": eod_closed_count,
            },
            "branches": branch_rows,
        }

    @classmethod
    def _compute_treasury_flows(
        cls,
        *,
        uow: UnitOfWork,
        branch_id_set: Set[str],
        s_date: str,
        e_date: str,
    ) -> Dict[str, Any]:
        target_codes = sorted(
            {"1000", *BANK_ACCOUNT_CODES, CONTINGENCY_RESERVE_CODE, *FUND_ACCOUNT_CODES, *ALL_EXPENSE_CODES}
        )
        entries: List[Dict[str, Any]] = []
        try:
            q_tx = (
                uow.client.table("financial_ledger_entries")
                .select(
                    "transaction_id, branch_id, account_code, side, amount, "
                    "financial_transactions!inner(posting_date, event_store(event_type))"
                )
                .in_("account_code", target_codes)
                .gte("financial_transactions.posting_date", s_date)
                .lte("financial_transactions.posting_date", e_date)
            )
            entries = [r for r in fetch_all_paginated(q_tx) if isinstance(r, dict)]
        except Exception:
            entries = []

        # Pass 1: determine cash vs bank channels touched by each transaction_id
        tx_channels: Dict[str, Set[str]] = defaultdict(set)
        for row in entries:
            tx_id = str(row.get("transaction_id") or "")
            code = str(row.get("account_code") or "").strip()
            if not tx_id:
                continue
            if code == "1000":
                tx_channels[tx_id].add("CASH")
            elif code in BANK_ACCOUNT_CODES or code in BANK1_CODES or code in BANK2_CODES:
                tx_channels[tx_id].add("BANK")

        fund_in: Dict[str, float] = {code: 0.0 for code, _, _ in _FUND_CHANNEL_META}
        fund_out: Dict[str, float] = {code: 0.0 for code, _, _ in _FUND_CHANNEL_META}
        contingency_remitted = 0.0
        contingency_collected = 0.0
        salaries_paid = 0.0
        cash_op_expenses = 0.0
        bank_op_expenses = 0.0
        bank_charges = 0.0

        # Pass 2: aggregate flows with Phase 27 reversal netting
        for row in entries:
            bid = str(row.get("branch_id") or "")
            if bid and branch_id_set and bid not in branch_id_set:
                continue
            code = str(row.get("account_code") or "").strip()
            side_l = str(row.get("side") or "").strip().lower()
            amt = float(row.get("amount") or 0.0)
            if amt == 0.0:
                continue
            _, ev_type = _extract_tx_meta(row)
            if ev_type in _CUTOVER_EVENTS:
                continue

            dr = amt if side_l == "debit" else 0.0
            cr = amt if side_l == "credit" else 0.0
            net_dr = dr - cr
            net_cr = cr - dr

            if code in fund_in:
                if ev_type in _FUND_IN_REVERSED_EVENTS:
                    fund_in[code] += net_cr  # debit reduces IN
                elif ev_type in _FUND_OUT_REVERSED_EVENTS:
                    fund_out[code] += net_dr  # credit reduces OUT
                elif cr > 0:
                    fund_in[code] += cr
                elif dr > 0:
                    fund_out[code] += dr
            elif code == CONTINGENCY_RESERVE_CODE:
                if ev_type in _CONTINGENCY_REMIT_EVENTS:
                    contingency_remitted += net_dr
                else:
                    contingency_collected += net_cr
            elif code in CASHBOOK_SALARY_ACCOUNTS:
                salaries_paid += net_dr
            elif code in ALL_EXPENSE_CODES:
                tx_id = str(row.get("transaction_id") or "")
                chans = tx_channels.get(tx_id, set())
                is_bank_exp = ("BANK" in chans) or (ev_type in _BANK_EXPENSE_EVENTS) or (code == "4010")
                if code == "4010":
                    bank_charges += net_dr
                if is_bank_exp:
                    bank_op_expenses += net_dr
                else:
                    cash_op_expenses += net_dr

        channels: List[Dict[str, Any]] = []
        for code, key, label in _FUND_CHANNEL_META:
            in_amt = round(fund_in[code], 2)
            out_amt = round(fund_out[code], 2)
            channels.append({
                "key": key,
                "label": label,
                "received_in": in_amt,
                "transferred_out": out_amt,
                "net_flow": round(out_amt - in_amt, 2),
            })

        ho_sent = round(fund_in["3100"] + fund_in["3110"], 2)
        cont_remit_r = round(contingency_remitted, 2)
        ho_remit = round(fund_out["3100"] + fund_out["3110"] + cont_remit_r, 2)
        sal_r = round(salaries_paid, 2)
        cash_exp_r = round(cash_op_expenses, 2)
        bank_exp_r = round(bank_op_expenses, 2)
        total_op_exp = round(cash_exp_r + bank_exp_r, 2)

        return {
            "total_funds_sent_to_branches": ho_sent,
            "total_remittances_received": ho_remit,
            "net_ho_fund_flow": round(ho_remit - ho_sent, 2),
            "contingency_remittances": cont_remit_r,
            "contingency_collected": round(contingency_collected, 2),
            "salaries_paid": sal_r,
            "cash_operating_expenses": cash_exp_r,
            "bank_operating_expenses": bank_exp_r,
            "bank_charges": round(bank_charges, 2),
            "total_operating_expenses": total_op_exp,
            "total_salaries_and_expenses": round(sal_r + total_op_exp, 2),
            "channels": channels,
        }

    @classmethod
    def _compute_bonus_qualification(
        cls,
        *,
        uow: UnitOfWork,
        p_win: Dict[str, Any],
        ref_date_str: str,
        branch_area_map: Dict[str, str],
    ) -> Dict[str, Any]:
        targets = InstitutionPerformanceService.get_disbursement_targets(uow)
        b_monthly = float(targets["branch_monthly_target"])
        c_monthly = float(targets["co_monthly_target"])
        scale = float(p_win["target_scale"])
        b_period_target = round(b_monthly * scale, 2)
        c_period_target = round(c_monthly * scale, 2)

        branch_rows: List[Dict[str, Any]] = []
        officer_rows: List[Dict[str, Any]] = []
        try:
            perf = InstitutionPerformanceService.compute_institution_performance(
                uow,
                year=p_win["year"],
                month=p_win["month"],
                period=p_win["period"],
                business_date=ref_date_str,
            )
            for b in (perf.get("branch_rankings") or []):
                if not isinstance(b, dict):
                    continue
                qualified = bool(b.get("bonus_qualified", False))
                bid = str(b.get("branch_id") or "")
                branch_rows.append({
                    "id": bid,
                    "branch_id": bid,
                    "name": str(b.get("branch_name") or "Branch"),
                    "branch_name": str(b.get("branch_name") or "Branch"),
                    "area_name": str(b.get("area_name") or branch_area_map.get(bid, "Assigned Region")),
                    "manager_name": str(b.get("manager_name") or "Unassigned"),
                    "disbursed_amount": round(float(b.get("disb_principal") or 0.0), 2),
                    "disb_count": int(b.get("disb_count") or 0),
                    "target_amount": round(float(b.get("disbursement_target") or b_period_target), 2),
                    "monthly_target": round(float(b.get("monthly_target") or b_monthly), 2),
                    "attainment_pct": round(float(b.get("target_achievement_pct") or 0.0), 1),
                    "bonus_qualified": qualified,
                    "months_qualified_ytd": int(b.get("months_bonus_met") or 0),
                    "par_pct": round(float(b.get("par_pct") or 0.0), 2),
                    "overdue_amount": round(float(b.get("overdue_amount") or 0.0), 2),
                    "defaulters_count": int(b.get("defaulters_count") or 0),
                    "prevention_tier": str(b.get("prevention_tier") or ""),
                    "qualification_status": "Qualified" if qualified else "In Progress",
                })

            for o in (perf.get("officer_rankings") or []):
                if not isinstance(o, dict):
                    continue
                qualified = bool(o.get("bonus_qualified", False))
                bid = str(o.get("branch_id") or "")
                officer_rows.append({
                    "id": str(o.get("officer_id") or ""),
                    "officer_id": str(o.get("officer_id") or ""),
                    "name": str(o.get("officer_name") or "Officer"),
                    "officer_username": str(o.get("officer_username") or ""),
                    "branch_id": bid,
                    "branch_name": str(o.get("branch_name") or "Branch"),
                    "area_name": branch_area_map.get(bid, "Assigned Region"),
                    "disbursed_amount": round(float(o.get("disb_principal") or 0.0), 2),
                    "disb_count": int(o.get("disb_count") or 0),
                    "target_amount": round(float(o.get("disbursement_target") or c_period_target), 2),
                    "monthly_target": round(float(o.get("monthly_target") or c_monthly), 2),
                    "attainment_pct": round(float(o.get("target_achievement_pct") or 0.0), 1),
                    "bonus_qualified": qualified,
                    "months_qualified_ytd": int(o.get("months_bonus_met") or 0),
                    "par_pct": round(float(o.get("par_pct") or 0.0), 2),
                    "overdue_amount": round(float(o.get("overdue_amount") or 0.0), 2),
                    "defaulters_count": int(o.get("defaulters_count") or 0),
                    "prevention_tier": str(o.get("prevention_tier") or ""),
                    "qualification_status": "Qualified" if qualified else "In Progress",
                })
        except Exception:
            pass

        branch_rows.sort(key=lambda r: (1 if r["bonus_qualified"] else 0, r["attainment_pct"], r["disbursed_amount"]), reverse=True)
        officer_rows.sort(key=lambda r: (1 if r["bonus_qualified"] else 0, r["attainment_pct"], r["disbursed_amount"]), reverse=True)

        return {
            "targets": {
                "branch_monthly_target": round(b_monthly, 2),
                "co_monthly_target": round(c_monthly, 2),
                "branch_period_target": b_period_target,
                "co_period_target": c_period_target,
                "elapsed_months": int(p_win["elapsed_months"]),
                "period": p_win["period"],
            },
            "branches_qualified_count": sum(1 for r in branch_rows if r["bonus_qualified"]),
            "branches_total_count": len(branch_rows),
            "officers_qualified_count": sum(1 for r in officer_rows if r["bonus_qualified"]),
            "officers_total_count": len(officer_rows),
            "branches": branch_rows,
            "officers": officer_rows,
        }

    @classmethod
    def _compute_monthly_close_tracker(
        cls,
        *,
        uow: UnitOfWork,
        branches: List[Dict[str, Any]],
        branch_id_set: Set[str],
        branch_area_map: Dict[str, str],
        close_year: int,
        close_month: int,
        ref_date: date,
    ) -> Dict[str, Any]:
        # 1. Monthly report submissions for (close_year, close_month)
        sub_by_b: Dict[str, Dict[str, Any]] = {}
        try:
            q_sub = (
                uow.client.table("monthly_report_submissions")
                .select("*")
                .eq("year", close_year)
                .eq("month", close_month)
            )
            for row in fetch_all_paginated(q_sub):
                if isinstance(row, dict) and row.get("branch_id"):
                    sub_by_b[str(row["branch_id"])] = row
        except Exception:
            pass

        # 2. Bulk unclosed prior EOD dates across all operational branches (last 60 days < today_wat)
        from services.business_date_service import ng_holidays

        today_wat = BusinessDateService.get_nigeria_today()
        cutoff_str = min(today_wat, ref_date).isoformat()
        start_str = (date.fromisoformat(cutoff_str) - timedelta(days=60)).isoformat()

        global_closures: List[Tuple[date, date]] = []
        branch_closures: Dict[str, List[Tuple[date, date]]] = defaultdict(list)
        try:
            q_cls = (
                uow.client.table("branch_closures")
                .select("branch_id, start_date, end_date")
                .lte("start_date", cutoff_str)
                .gte("end_date", start_str)
            )
            for r in fetch_all_paginated(q_cls):
                if not isinstance(r, dict) or not r.get("start_date"):
                    continue
                try:
                    s_obj = date.fromisoformat(str(r["start_date"])[:10])
                    e_obj = date.fromisoformat(str(r.get("end_date") or r["start_date"])[:10])
                except ValueError:
                    continue
                b_id = str(r.get("branch_id") or "")
                if b_id:
                    branch_closures[b_id].append((s_obj, e_obj))
                else:
                    global_closures.append((s_obj, e_obj))
        except Exception:
            pass

        eod_confirmed_by_b: Dict[str, Set[str]] = defaultdict(set)
        try:
            q_eod = (
                uow.client.table("area_eod_confirmations")
                .select("branch_id, closure_date, status")
                .gte("closure_date", start_str)
                .lt("closure_date", cutoff_str)
            )
            for r in fetch_all_paginated(q_eod):
                if not isinstance(r, dict):
                    continue
                bid = str(r.get("branch_id") or "")
                d_s = str(r.get("closure_date") or "")[:10]
                st_u = str(r.get("status") or "").strip().upper()
                if bid and d_s and st_u in ("BRANCH_CONFIRMED", "AREA_LOCKED"):
                    eod_confirmed_by_b[bid].add(d_s)
        except Exception:
            pass

        unclosed_by_b: Dict[str, List[str]] = defaultdict(list)
        try:
            q_cb = (
                uow.client.table("master_cashbook")
                .select("branch_id, date, status, opening_balance, total_inflows, total_outflows, closing_balance")
                .gte("date", start_str)
                .lt("date", cutoff_str)
                .order("date", desc=False)
            )
            for row in fetch_all_paginated(q_cb):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                d_s = str(row.get("date") or "")[:10]
                if not bid or not d_s or (branch_id_set and bid not in branch_id_set):
                    continue
                row_st = str(row.get("status") or "Open").strip().upper()
                if row_st in ("CLOSED", "VERIFIED") or d_s in eod_confirmed_by_b.get(bid, set()):
                    continue
                try:
                    d_obj = date.fromisoformat(d_s)
                except ValueError:
                    continue
                # Skip weekends, public holidays, and closure windows without per-branch queries
                if d_obj.weekday() >= 5 or d_obj in ng_holidays:
                    continue
                if any(cs <= d_obj <= ce for cs, ce in global_closures):
                    continue
                if any(cs <= d_obj <= ce for cs, ce in branch_closures.get(bid, [])):
                    continue
                op = float(row.get("opening_balance") or 0.0)
                inf = float(row.get("total_inflows") or 0.0)
                out = float(row.get("total_outflows") or 0.0)
                cls_b = float(row.get("closing_balance") or 0.0)
                if abs(op) < 0.01 and abs(inf) < 0.01 and abs(out) < 0.01 and abs(cls_b) < 0.01:
                    continue
                unclosed_by_b[bid].append(d_s)
        except Exception:
            pass

        counts = {
            "draft": 0,
            "submitted_by_bm": 0,
            "returned": 0,
            "endorsed_by_am": 0,
            "area_sealed": 0,
            "locked": 0,
            "total_branches": len(branches),
            "branches_with_unclosed_eod": 0,
            "total_unclosed_eod_dates": 0,
        }
        items: List[Dict[str, Any]] = []
        month_name = date(close_year, close_month, 1).strftime("%B %Y")

        for b in branches:
            bid = str(b["branch_id"])
            bname = str(b.get("name") or b.get("code") or "Branch")
            sub = sub_by_b.get(bid)
            raw_status = str((sub or {}).get("status") or "DRAFT").strip().upper()
            if raw_status not in _CLOSE_STATUS_LABELS:
                raw_status = "DRAFT"

            if raw_status == "DRAFT":
                counts["draft"] += 1
            elif raw_status == "BM_SUBMITTED":
                counts["submitted_by_bm"] += 1
            elif raw_status == "RETURNED_FOR_CORRECTION":
                counts["returned"] += 1
            elif raw_status == "AM_VERIFIED":
                counts["endorsed_by_am"] += 1
            elif raw_status == "AREA_SEALED":
                counts["area_sealed"] += 1
            elif raw_status == "ADMIN_LOCKED":
                counts["locked"] += 1

            unclosed_dates = sorted(set(unclosed_by_b.get(bid, [])))
            if unclosed_dates:
                counts["branches_with_unclosed_eod"] += 1
                counts["total_unclosed_eod_dates"] += len(unclosed_dates)

            bm_submitted = raw_status in ("BM_SUBMITTED", "AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED")
            am_endorsed = raw_status in ("AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED")
            area_sealed = raw_status in ("AREA_SEALED", "ADMIN_LOCKED")
            admin_locked = raw_status == "ADMIN_LOCKED"

            items.append({
                "branch_id": bid,
                "branch_name": bname,
                "area_name": str((sub or {}).get("area_name") or branch_area_map.get(bid, "Assigned Region")),
                "status": raw_status,
                "status_label": _CLOSE_STATUS_LABELS[raw_status],
                "bm_submitted": bm_submitted,
                "bm_name": (sub or {}).get("bm_name"),
                "bm_submitted_at": str((sub or {}).get("bm_submitted_at") or "")[:19] or None,
                "am_endorsed": am_endorsed,
                "am_name": (sub or {}).get("am_name"),
                "am_verified_at": str((sub or {}).get("am_verified_at") or "")[:19] or None,
                "area_sealed": area_sealed,
                "area_sealed_at": str((sub or {}).get("area_sealed_at") or "")[:19] or None,
                "admin_locked": admin_locked,
                "admin_locked_at": str((sub or {}).get("admin_locked_at") or "")[:19] or None,
                "is_gl_balanced": bool((sub or {}).get("is_gl_balanced", True)),
                "gl_variance": round(float((sub or {}).get("gl_variance") or 0.0), 2),
                "unclosed_eod_count": len(unclosed_dates),
                "unclosed_eod_dates": unclosed_dates,
            })

        return {
            "year": close_year,
            "month": close_month,
            "period_label": month_name,
            "counts": counts,
            "branches": items,
        }
