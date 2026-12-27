"""
services/audit_command_service.py
Dedicated Read-Only Internal Audit & Controls Command Center Service.

Sources of Truth:
- Branch GL balances: `public.get_branch_control_gl_balances()` RPC (NO full-table Python scans)
- Institutional GL tie-out: `public.get_ledger_integrity_summary()` RPC
- Cashbook closing balance: `master_cashbook`
- Bank statement reconciliation: `monthly_statement_reconciliations`
- Loan subledger principal balance: non-deleted Active/Defaulter `loans` minus `repayments`
- Savings & LAPS subledgers: `individual_savings`, `group_savings`, `internal_savings`, `laps_savings`
- Reversal / error correction register: `correction_requests`
- EOD & Monthly close compliance: `area_eod_confirmations`, `branch_closures`, `monthly_report_submissions`

Strict Governance:
- Zero mutation side effects in read paths.
- Zero hardcoded or simulated metrics.
- Zero emojis or raw GL codes / internal rule IDs in user-facing labels.
"""
from __future__ import annotations

import calendar
from collections import defaultdict
from datetime import date, timedelta
from typing import Any, Dict, List, Optional, Set, Tuple

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from interfaces.unit_of_work import UnitOfWork
from services.business_date_service import BusinessDateService
from services.institution_performance_service import InstitutionPerformanceService


_CLOSE_STATUS_LABELS: Dict[str, str] = {
    "DRAFT": "Draft",
    "BM_SUBMITTED": "Submitted by BM",
    "RETURNED_FOR_CORRECTION": "Returned for Correction",
    "AM_VERIFIED": "Endorsed by AM",
    "AREA_SEALED": "Area Sealed",
    "ADMIN_LOCKED": "Locked",
}

_SEVERITY_ORDER: Dict[str, int] = {"Critical": 0, "Warning": 1, "Info": 2}


class AuditCommandService:
    """Bounded read-only audit oversight aggregator for Auditor, Admin, Super Admin, and Director."""

    @classmethod
    def get_command_summary(
        cls,
        uow: UnitOfWork,
        *,
        period: str = "today",
        year: Optional[int] = None,
        month: Optional[int] = None,
        business_date: Optional[str] = None,
        branch_id: Optional[str] = None,
        area_name: Optional[str] = None,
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

        # 1. Operational branches & Area directory
        all_branches: List[Dict[str, Any]] = []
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
                    all_branches.append(b)
        except Exception:
            all_branches = []
        all_branches.sort(key=lambda r: str(r.get("name") or "").lower())

        branch_area_map, _, _ = InstitutionPerformanceService._load_branch_area_directory(
            uow, all_branches
        )
        area_options = sorted(
            {str(branch_area_map.get(str(b["branch_id"]), "Assigned Region")) for b in all_branches}
        )
        branch_options = [
            {
                "branch_id": str(b["branch_id"]),
                "name": str(b.get("name") or b.get("code") or "Branch"),
                "area_name": branch_area_map.get(str(b["branch_id"]), "Assigned Region"),
            }
            for b in all_branches
        ]

        # Apply optional Area / Branch filters
        clean_bid = str(branch_id or "").strip()
        if clean_bid.upper() in ("", "ALL", "ALL BRANCHES"):
            clean_bid = ""
        clean_area = str(area_name or "").strip()
        if clean_area.upper() in ("", "ALL", "ALL AREAS"):
            clean_area = ""

        branches: List[Dict[str, Any]] = []
        for b in all_branches:
            bid = str(b["branch_id"])
            b_area = branch_area_map.get(bid, "Assigned Region")
            if clean_bid and bid != clean_bid:
                continue
            if clean_area and b_area.lower() != clean_area.lower():
                continue
            branches.append(b)

        branch_ids = [str(b["branch_id"]) for b in branches]
        branch_id_set: Set[str] = set(branch_ids)
        branch_name_by_id = {
            str(b["branch_id"]): str(b.get("name") or b.get("code") or "Branch")
            for b in all_branches
        }

        # 2. Fast SQL RPC GL balances per branch (NO full-table Python scan)
        gl_dr_by_b_acct: Dict[str, Dict[str, float]] = defaultdict(lambda: defaultdict(float))
        gl_cr_by_b_acct: Dict[str, Dict[str, float]] = defaultdict(lambda: defaultdict(float))
        gl_tot_dr_by_b: Dict[str, float] = defaultdict(float)
        gl_tot_cr_by_b: Dict[str, float] = defaultdict(float)
        try:
            rpc_res = uow.client.rpc("get_branch_control_gl_balances").execute()
            for r in (getattr(rpc_res, "data", None) or []):
                if not isinstance(r, dict):
                    continue
                bid = str(r.get("branch_id") or "")
                acct = str(r.get("account_code") or "").strip()
                if not bid or not acct:
                    continue
                dr = float(r.get("total_debit") or 0.0)
                cr = float(r.get("total_credit") or 0.0)
                gl_dr_by_b_acct[bid][acct] += dr
                gl_cr_by_b_acct[bid][acct] += cr
                gl_tot_dr_by_b[bid] += dr
                gl_tot_cr_by_b[bid] += cr
        except Exception:
            pass

        inst_gl_balanced = True
        inst_gl_variance = 0.0
        try:
            sum_res = uow.client.rpc("get_ledger_integrity_summary").execute()
            sum_rows = getattr(sum_res, "data", None) or []
            row0 = sum_rows[0] if isinstance(sum_rows, list) and sum_rows else (sum_rows if isinstance(sum_rows, dict) else None)
            if isinstance(row0, dict):
                tot_dr = float(row0.get("total_debits") or row0.get("total_debit") or 0.0)
                tot_cr = float(row0.get("total_credits") or row0.get("total_credit") or 0.0)
                inst_gl_variance = round(abs(tot_dr - tot_cr), 2)
                inst_gl_balanced = bool(row0.get("is_balanced", inst_gl_variance < 0.01))
        except Exception:
            inst_dr = sum(gl_tot_dr_by_b.values())
            inst_cr = sum(gl_tot_cr_by_b.values())
            inst_gl_variance = round(abs(inst_dr - inst_cr), 2)
            inst_gl_balanced = inst_gl_variance < 0.01

        # 3. Latest master_cashbook closing balance & bank statement reconciliations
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
                d_s = str(row.get("date") or "")[:10]
                if not bid or not d_s or (branch_id_set and bid not in branch_id_set):
                    continue
                prev = latest_cb_by_b.get(bid)
                if prev is None or d_s >= str(prev.get("date") or "")[:10]:
                    latest_cb_by_b[bid] = row
                if d_s == ref_date_str:
                    ref_cb_by_b[bid] = row
        except Exception:
            pass

        recon_by_b: Dict[str, Dict[str, Any]] = {}
        try:
            q_rec = (
                uow.client.table("monthly_statement_reconciliations")
                .select("branch_id, data")
                .eq("year", close_year)
                .eq("month", close_month)
            )
            for row in fetch_all_paginated(q_rec):
                if isinstance(row, dict) and row.get("branch_id") and isinstance(row.get("data"), dict):
                    recon_by_b[str(row["branch_id"])] = row["data"]
        except Exception:
            pass

        month_end_str = f"{close_year:04d}-{close_month:02d}-{calendar.monthrange(close_year, close_month)[1]:02d}"
        entered_bids: List[str] = []
        for r_bid, r_data in recon_by_b.items():
            if branch_id_set and r_bid not in branch_id_set:
                continue
            b_list = [x for x in (r_data.get("banks") or []) if isinstance(x, dict)]
            has_amt = any(abs(float(x.get("closing_balance") or 0.0)) > 0.001 for x in b_list)
            if has_amt or str(r_data.get("statement_reference") or "").strip():
                entered_bids.append(r_bid)

        month_end_gl_bank_by_b: Dict[str, float] = defaultdict(float)
        has_period_gl_by_b: Set[str] = set()
        if entered_bids:
            try:
                q_mb = (
                    uow.client.table("financial_ledger_entries")
                    .select("branch_id, account_code, side, amount, financial_transactions!inner(posting_date)")
                    .in_("branch_id", entered_bids)
                    .in_("account_code", ["1050", "1051", "1052"])
                    .lte("financial_transactions.posting_date", month_end_str)
                )
                for row in fetch_all_paginated(q_mb):
                    if not isinstance(row, dict):
                        continue
                    bid_m = str(row.get("branch_id") or "")
                    if not bid_m:
                        continue
                    tx = row.get("financial_transactions")
                    if isinstance(tx, list):
                        tx = tx[0] if tx and isinstance(tx[0], dict) else {}
                    elif not isinstance(tx, dict):
                        tx = {}
                    p_date = str(tx.get("posting_date") or "")[:10]
                    if p_date and p_date > month_end_str:
                        continue
                    side_l = str(row.get("side") or "").strip().lower()
                    amt = float(row.get("amount") or 0.0)
                    has_period_gl_by_b.add(bid_m)
                    month_end_gl_bank_by_b[bid_m] += amt if side_l == "debit" else -amt
            except Exception:
                pass

        # 4. Loan subledger (Active/Defaulter non-deleted principal minus repayments) + approved-not-disbursed + defaulters
        loan_principal_by_b: Dict[str, float] = defaultdict(float)
        loan_branch_by_lid: Dict[str, str] = {}
        approved_pending_by_b: Dict[str, List[float]] = defaultdict(list)
        defaulter_exposure_by_b: Dict[str, float] = defaultdict(float)
        defaulter_count_by_b: Dict[str, int] = defaultdict(int)
        try:
            q_loans = (
                uow.client.table("loans")
                .select("loan_id, branch_id, loan_amount, active_credit, status, is_deleted")
                .in_("status", ["Active", "Defaulter", "Approved"])
            )
            for ln in fetch_all_paginated(q_loans):
                if not isinstance(ln, dict) or ln.get("is_deleted") is True:
                    continue
                bid = str(ln.get("branch_id") or "")
                if not bid or (branch_id_set and bid not in branch_id_set):
                    continue
                st = str(ln.get("status") or "").strip().upper()
                amt = float(ln.get("loan_amount") or 0.0)
                act_cred = float(ln.get("active_credit") or amt)
                lid = str(ln.get("loan_id") or "")
                if st == "APPROVED":
                    approved_pending_by_b[bid].append(amt)
                elif st in ("ACTIVE", "DEFAULTER"):
                    loan_principal_by_b[bid] += amt
                    if lid:
                        loan_branch_by_lid[lid] = bid
                    if st == "DEFAULTER":
                        defaulter_exposure_by_b[bid] += act_cred
                        defaulter_count_by_b[bid] += 1
        except Exception:
            pass

        if loan_branch_by_lid:
            try:
                open_lids = list(loan_branch_by_lid.keys())
                for i in range(0, len(open_lids), 100):
                    chunk = open_lids[i:i + 100]
                    res_r = (
                        uow.client.table("repayments")
                        .select("loan_id, amount_paid")
                        .in_("loan_id", chunk)
                        .execute()
                    )
                    for r in (getattr(res_r, "data", None) or []):
                        if not isinstance(r, dict):
                            continue
                        lid = str(r.get("loan_id") or "")
                        bid = loan_branch_by_lid.get(lid)
                        if bid:
                            loan_principal_by_b[bid] -= float(r.get("amount_paid") or 0.0)
            except Exception:
                pass

        # 5. Savings & LAPS subledgers + negative balance detection
        sav_net_by_b: Dict[str, float] = defaultdict(float)
        laps_net_by_b: Dict[str, float] = defaultdict(float)
        neg_savings_by_b: Dict[str, float] = defaultdict(float)
        neg_savings_count_by_b: Dict[str, int] = defaultdict(int)

        for tbl, key_col, is_laps in (
            ("individual_savings", "client_id", False),
            ("group_savings", "group_id", False),
            ("internal_savings", "branch_id", False),
            ("laps_savings", "client_id", True),
        ):
            try:
                q_s = uow.client.table(tbl).select(
                    f"{key_col}, branch_id, deposit_amount, withdrawal_amount"
                )
                acct_bal: Dict[Tuple[str, str], float] = defaultdict(float)
                for r in fetch_all_paginated(q_s):
                    if not isinstance(r, dict):
                        continue
                    bid = str(r.get("branch_id") or "")
                    if not bid or (branch_id_set and bid not in branch_id_set):
                        continue
                    net = float(r.get("deposit_amount") or 0.0) - float(r.get("withdrawal_amount") or 0.0)
                    if is_laps:
                        laps_net_by_b[bid] += net
                    else:
                        sav_net_by_b[bid] += net
                    acct_k = str(r.get(key_col) or bid)
                    acct_bal[(bid, acct_k)] += net
                for (bid, _acct_k), bal in acct_bal.items():
                    if bal < -0.01:
                        neg_savings_by_b[bid] += abs(bal)
                        neg_savings_count_by_b[bid] += 1
            except Exception:
                pass

        # 6. Reversal / Error Correction Register (`correction_requests`, bounded limit)
        user_name_map: Dict[str, str] = {}
        try:
            res_u = uow.client.table("app_users").select("id, full_name, username").limit(500).execute()
            for u in (getattr(res_u, "data", None) or []):
                if isinstance(u, dict) and u.get("id"):
                    user_name_map[str(u["id"])] = str(u.get("full_name") or u.get("username") or "Staff")
        except Exception:
            pass

        recent_reversals: List[Dict[str, Any]] = []
        pending_rev_by_b: Dict[str, int] = defaultdict(int)
        rev_counts = {"total": 0, "pending": 0, "approved": 0, "rejected": 0}
        try:
            q_rev = (
                uow.client.table("correction_requests")
                .select("id, record_id, record_type, requested_by, branch_id, reason, status, approved_by, approval_date, created_at")
                .order("created_at", desc=True)
                .limit(100)
            )
            res_rev = q_rev.execute()
            for r in (getattr(res_rev, "data", None) or []):
                if not isinstance(r, dict):
                    continue
                bid = str(r.get("branch_id") or "")
                if branch_id_set and bid and bid not in branch_id_set:
                    continue
                st_raw = str(r.get("status") or "PENDING").strip().upper()
                created_s = str(r.get("created_at") or "")[:10]
                is_pending = st_raw == "PENDING"
                in_period = (not created_s) or (s_date <= created_s <= e_date)
                if not (in_period or is_pending):
                    continue
                rev_counts["total"] += 1
                if is_pending:
                    rev_counts["pending"] += 1
                    if bid:
                        pending_rev_by_b[bid] += 1
                elif st_raw in ("APPROVED", "EXECUTED", "COMPLETED"):
                    rev_counts["approved"] += 1
                elif st_raw in ("REJECTED", "DECLINED"):
                    rev_counts["rejected"] += 1

                recent_reversals.append({
                    "id": str(r.get("id") or ""),
                    "branch_id": bid,
                    "branch_name": branch_name_by_id.get(bid, "Branch" if bid else "Head Office"),
                    "record_id": str(r.get("record_id") or ""),
                    "record_type": str(r.get("record_type") or "Transaction").replace("_", " ").title(),
                    "reason": str(r.get("reason") or ""),
                    "status": st_raw,
                    "requested_by": user_name_map.get(str(r.get("requested_by") or ""), "Staff"),
                    "reviewed_by": user_name_map.get(str(r.get("approved_by") or ""), None) if r.get("approved_by") else None,
                    "approval_date": str(r.get("approval_date") or "")[:19] or None,
                    "created_at": str(r.get("created_at") or "")[:19],
                })
        except Exception:
            pass

        # 7. EOD & Monthly Close Compliance
        from services.business_date_service import ng_holidays

        today_wat = BusinessDateService.get_nigeria_today()
        cutoff_str = min(today_wat, ref_date).isoformat()
        start_eod_str = (date.fromisoformat(cutoff_str) - timedelta(days=60)).isoformat()

        global_closures: List[Tuple[date, date]] = []
        branch_closures: Dict[str, List[Tuple[date, date]]] = defaultdict(list)
        try:
            res_cls = (
                uow.client.table("branch_closures")
                .select("branch_id, start_date, end_date")
                .lte("start_date", cutoff_str)
                .gte("end_date", start_eod_str)
                .execute()
            )
            for r in (getattr(res_cls, "data", None) or []):
                if not isinstance(r, dict) or not r.get("start_date"):
                    continue
                try:
                    so = date.fromisoformat(str(r["start_date"])[:10])
                    eo = date.fromisoformat(str(r.get("end_date") or r["start_date"])[:10])
                except ValueError:
                    continue
                bid = str(r.get("branch_id") or "")
                if bid:
                    branch_closures[bid].append((so, eo))
                else:
                    global_closures.append((so, eo))
        except Exception:
            pass

        eod_confirmed_by_b: Dict[str, Set[str]] = defaultdict(set)
        eod_ref_status_by_b: Dict[str, str] = {}
        try:
            q_eod = (
                uow.client.table("area_eod_confirmations")
                .select("branch_id, closure_date, status")
                .gte("closure_date", start_eod_str)
                .lte("closure_date", ref_date_str)
            )
            for r in fetch_all_paginated(q_eod):
                if not isinstance(r, dict):
                    continue
                bid = str(r.get("branch_id") or "")
                ds = str(r.get("closure_date") or "")[:10]
                stu = str(r.get("status") or "").strip().upper()
                if bid and ds:
                    if ds == ref_date_str:
                        eod_ref_status_by_b[bid] = stu
                    if ds < cutoff_str and stu in ("BRANCH_CONFIRMED", "AREA_LOCKED"):
                        eod_confirmed_by_b[bid].add(ds)
        except Exception:
            pass

        unclosed_by_b: Dict[str, List[str]] = defaultdict(list)
        try:
            q_cb_eod = (
                uow.client.table("master_cashbook")
                .select("branch_id, date, status, opening_balance, total_inflows, total_outflows, closing_balance")
                .gte("date", start_eod_str)
                .lt("date", cutoff_str)
            )
            for row in fetch_all_paginated(q_cb_eod):
                if not isinstance(row, dict):
                    continue
                bid = str(row.get("branch_id") or "")
                ds = str(row.get("date") or "")[:10]
                if not bid or not ds or (branch_id_set and bid not in branch_id_set):
                    continue
                rst = str(row.get("status") or "Open").strip().upper()
                if rst in ("CLOSED", "VERIFIED") or ds in eod_confirmed_by_b.get(bid, set()):
                    continue
                try:
                    d_obj = date.fromisoformat(ds)
                except ValueError:
                    continue
                if d_obj.weekday() >= 5 or d_obj in ng_holidays:
                    continue
                if any(cs <= d_obj <= ce for cs, ce in global_closures):
                    continue
                if any(cs <= d_obj <= ce for cs, ce in branch_closures.get(bid, [])):
                    continue
                vals = [abs(float(row.get(k) or 0.0)) for k in ("opening_balance", "total_inflows", "total_outflows", "closing_balance")]
                if max(vals) < 0.01:
                    continue
                unclosed_by_b[bid].append(ds)
        except Exception:
            pass

        monthly_sub_by_b: Dict[str, Dict[str, Any]] = {}
        try:
            res_ms = (
                uow.client.table("monthly_report_submissions")
                .select("branch_id, status")
                .eq("year", close_year)
                .eq("month", close_month)
                .execute()
            )
            for row in (getattr(res_ms, "data", None) or []):
                if isinstance(row, dict) and row.get("branch_id"):
                    monthly_sub_by_b[str(row["branch_id"])] = row
        except Exception:
            pass

        # 8. Assemble per-branch 6-Way Control Matrix & Exception Alerts
        branch_matrix: List[Dict[str, Any]] = []
        exception_alerts: List[Dict[str, Any]] = []
        balanced_branches = 0
        unbalanced_branches = 0
        total_variance_exposure = 0.0
        total_unclosed_prior_days = 0
        branches_with_unclosed_eod = 0

        def _push_alert(
            severity: str,
            category: str,
            bid: str,
            bname: str,
            title: str,
            detail: str,
            amount: float = 0.0,
            count: int = 1,
        ) -> None:
            exception_alerts.append({
                "severity": severity,
                "category": category,
                "branch_id": bid,
                "branch_name": bname,
                "title": title,
                "detail": detail,
                "amount": round(float(amount), 2),
                "count": int(count),
            })

        for b in branches:
            bid = str(b["branch_id"])
            bname = str(b.get("name") or b.get("code") or "Branch")
            b_area = branch_area_map.get(bid, "Assigned Region")

            dr_map = gl_dr_by_b_acct.get(bid, {})
            cr_map = gl_cr_by_b_acct.get(bid, {})

            gl_vault = round(dr_map.get("1000", 0.0) - cr_map.get("1000", 0.0), 2)
            gl_bank = round(
                sum(dr_map.get(c, 0.0) - cr_map.get(c, 0.0) for c in ("1050", "1051", "1052")),
                2,
            )
            gl_loan = round(
                sum(dr_map.get(c, 0.0) - cr_map.get(c, 0.0) for c in ("1200", "1210")),
                2,
            )
            gl_sav = round(
                sum(cr_map.get(c, 0.0) - dr_map.get(c, 0.0) for c in ("2000", "2010", "2020")),
                2,
            )
            gl_laps = round(cr_map.get("2030", 0.0) - dr_map.get("2030", 0.0), 2)
            tb_var = round(abs(gl_tot_dr_by_b.get(bid, 0.0) - gl_tot_cr_by_b.get(bid, 0.0)), 2)

            cb_row = latest_cb_by_b.get(bid)
            mc_close = round(float((cb_row or {}).get("closing_balance") or 0.0), 2)
            vault_var = round(mc_close - gl_vault, 2)

            rec_data = recon_by_b.get(bid)
            bank_stmt_var = 0.0
            bank_stmt_entered = False
            if isinstance(rec_data, dict):
                banks_list = [x for x in (rec_data.get("banks") or []) if isinstance(x, dict)]
                entered_sum = round(sum(float(x.get("closing_balance") or 0.0) for x in banks_list), 2)
                has_amt = any(abs(float(x.get("closing_balance") or 0.0)) > 0.001 for x in banks_list)
                if has_amt or str(rec_data.get("statement_reference") or "").strip():
                    bank_stmt_entered = True
                    period_gl_bank = (
                        round(month_end_gl_bank_by_b[bid], 2)
                        if bid in has_period_gl_by_b
                        else gl_bank
                    )
                    bank_stmt_var = round(entered_sum - period_gl_bank, 2)

            ops_loan = round(loan_principal_by_b.get(bid, 0.0), 2)
            ops_sav = round(sav_net_by_b.get(bid, 0.0), 2)
            ops_laps = round(laps_net_by_b.get(bid, 0.0), 2)

            loan_var = round(ops_loan - gl_loan, 2)
            sav_var = round(ops_sav - gl_sav, 2)
            laps_var = round(ops_laps - gl_laps, 2)

            chk_vault = abs(vault_var) < 0.01
            chk_bank = (abs(bank_stmt_var) < 0.01) if bank_stmt_entered else (gl_bank >= -0.01)
            chk_tb = tb_var < 0.01
            chk_loan = abs(loan_var) < 0.01
            chk_sav = abs(sav_var) < 0.01
            chk_laps = abs(laps_var) < 0.01

            checks = {
                "vault_vs_cashbook": chk_vault,
                "bank_vs_position": chk_bank,
                "trial_balance_balanced": chk_tb,
                "loan_subledger_vs_gl": chk_loan,
                "savings_subledger_vs_gl": chk_sav,
                "laps_subledger_vs_gl": chk_laps,
            }
            checks_passed = sum(1 for v in checks.values() if v)
            is_balanced = checks_passed == 6
            if is_balanced:
                balanced_branches += 1
            else:
                unbalanced_branches += 1

            cash_bank_var = round(abs(vault_var) + (abs(bank_stmt_var) if bank_stmt_entered else 0.0), 2)
            ledger_var_exp = round(
                tb_var + abs(vault_var) + (abs(bank_stmt_var) if bank_stmt_entered else 0.0) + abs(loan_var) + abs(sav_var) + abs(laps_var),
                2,
            )
            total_variance_exposure += ledger_var_exp

            b_crit = 0
            b_warn = 0
            b_info = 0

            if not chk_tb:
                b_crit += 1
                _push_alert("Critical", "Trial Balance", bid, bname, "Unbalanced branch ledger postings", "Debit and credit totals diverge for this branch.", tb_var, 1)
            if not chk_vault:
                b_crit += 1
                _push_alert("Critical", "Vault Cash", bid, bname, "Vault cash vs master cashbook mismatch", "Physical vault ledger balance differs from latest cashbook closing balance.", abs(vault_var), 1)
            if not chk_loan:
                b_crit += 1
                _push_alert("Critical", "Loan Subledger", bid, bname, "Loan subledger vs ledger mismatch", "Open loan principal balance differs from ledger receivable balance.", abs(loan_var), 1)
            if not chk_sav:
                b_crit += 1
                _push_alert("Critical", "Savings Subledger", bid, bname, "Savings subledger vs ledger mismatch", "Net operational savings differs from ledger savings control balance.", abs(sav_var), 1)
            if not chk_laps:
                b_crit += 1
                _push_alert("Critical", "Lapse Reserve", bid, bname, "Lapse reserve subledger mismatch", "Net lapse deposits differ from ledger lapse reserve balance.", abs(laps_var), 1)
            if neg_savings_count_by_b.get(bid, 0) > 0:
                cnt_ns = neg_savings_count_by_b[bid]
                b_crit += cnt_ns
                _push_alert("Critical", "Negative Savings", bid, bname, "Negative savings balance detected", f"{cnt_ns} account(s) show a net negative balance.", neg_savings_by_b[bid], cnt_ns)
            if approved_pending_by_b.get(bid):
                ap_list = approved_pending_by_b[bid]
                b_crit += len(ap_list)
                _push_alert("Critical", "Disbursement Queue", bid, bname, "Approved loans awaiting disbursement", f"{len(ap_list)} approved loan(s) have not been disbursed yet.", sum(ap_list), len(ap_list))

            if not chk_bank:
                b_warn += 1
                _push_alert("Warning", "Bank Reconciliation", bid, bname, "Bank statement variance detected", "Submitted bank statement closing balance differs from ledger bank position.", abs(bank_stmt_var) if bank_stmt_entered else abs(gl_bank), 1)

            unclosed_list = sorted(set(unclosed_by_b.get(bid, [])))
            unclosed_cnt = len(unclosed_list)
            if unclosed_cnt > 0:
                branches_with_unclosed_eod += 1
                total_unclosed_prior_days += unclosed_cnt
                b_warn += 1
                _push_alert("Warning", "EOD Compliance", bid, bname, "Unclosed prior business days", f"{unclosed_cnt} prior operational date(s) remain unclosed.", 0.0, unclosed_cnt)

            p_revs = pending_rev_by_b.get(bid, 0)
            if p_revs > 0:
                b_warn += p_revs
                _push_alert("Warning", "Reversals", bid, bname, "Pending correction requests", f"{p_revs} reversal or correction request(s) await review.", 0.0, p_revs)

            def_cnt = defaulter_count_by_b.get(bid, 0)
            if def_cnt > 0:
                b_warn += 1
                _push_alert("Warning", "Credit Risk", bid, bname, "Defaulter loan exposure", f"{def_cnt} loan account(s) flagged in defaulter status.", defaulter_exposure_by_b[bid], def_cnt)

            ms_raw = str((monthly_sub_by_b.get(bid) or {}).get("status") or "DRAFT").strip().upper()
            if ms_raw not in _CLOSE_STATUS_LABELS:
                ms_raw = "DRAFT"
            if ms_raw in ("DRAFT", "BM_SUBMITTED", "RETURNED_FOR_CORRECTION"):
                b_info += 1
                _push_alert("Info", "Monthly Close", bid, bname, f"Monthly close { _CLOSE_STATUS_LABELS[ms_raw].lower() }", f"{date(close_year, close_month, 1).strftime('%B %Y')} package is not yet endorsed.", 0.0, 1)

            eod_ref_st = eod_ref_status_by_b.get(bid, "")
            ref_cb_st = str((ref_cb_by_b.get(bid) or {}).get("status") or "").strip().upper()
            if eod_ref_st in ("AREA_LOCKED", "BRANCH_CONFIRMED") or ref_cb_st in ("CLOSED", "VERIFIED"):
                eod_status = "CLOSED"
                eod_label = "Area Locked" if eod_ref_st == "AREA_LOCKED" else "Closed"
            else:
                eod_status = "OPEN"
                eod_label = "Open"

            branch_matrix.append({
                "branch_id": bid,
                "branch_name": bname,
                "area_name": b_area,
                "six_way_status": "BALANCED" if is_balanced else "VARIANCE",
                "checks_passed": checks_passed,
                "checks_total": 6,
                "checks": checks,
                "vault_variance": vault_var,
                "bank_variance": bank_stmt_var if bank_stmt_entered else 0.0,
                "loan_variance": loan_var,
                "savings_variance": sav_var,
                "laps_variance": laps_var,
                "trial_balance_variance": tb_var,
                "cash_bank_variance": cash_bank_var,
                "ledger_variance_exposure": ledger_var_exp,
                "open_exceptions": b_crit + b_warn + b_info,
                "critical_exceptions": b_crit,
                "warning_exceptions": b_warn,
                "pending_reversals": p_revs,
                "eod_status": eod_status,
                "eod_label": eod_label,
                "unclosed_prior_days": unclosed_cnt,
                "monthly_close_status": ms_raw,
                "monthly_close_label": _CLOSE_STATUS_LABELS[ms_raw],
            })

        # Sort anomalies strictly to the top
        branch_matrix.sort(
            key=lambda r: (
                r["six_way_status"] == "BALANCED",
                -r["critical_exceptions"],
                -abs(r["cash_bank_variance"]),
                -r["unclosed_prior_days"],
                -r["pending_reversals"],
                r["branch_name"].lower(),
            )
        )

        exception_alerts.sort(
            key=lambda a: (_SEVERITY_ORDER.get(a["severity"], 9), -abs(a["amount"]), a["branch_name"].lower())
        )
        crit_total = sum(1 for a in exception_alerts if a["severity"] == "Critical")
        warn_total = sum(1 for a in exception_alerts if a["severity"] == "Warning")
        info_total = sum(1 for a in exception_alerts if a["severity"] == "Info")
        exp_total_amt = round(sum(abs(a["amount"]) for a in exception_alerts if a["severity"] in ("Critical", "Warning")), 2)

        return {
            "period": p_win["period"],
            "period_meta": {
                "period": p_win["period"],
                "start_date": s_date,
                "end_date": e_date,
                "label": p_win["label"],
                "year": close_year,
                "month": close_month,
                "business_date": ref_date_str,
            },
            "filters": {
                "areas": area_options,
                "branches": branch_options,
                "selected_area": clean_area or None,
                "selected_branch_id": clean_bid or None,
            },
            "six_way_watch": {
                "total_branches": len(branches),
                "balanced_branches": balanced_branches,
                "unbalanced_branches": unbalanced_branches,
                "institution_gl_balanced": inst_gl_balanced,
                "institution_gl_variance": inst_gl_variance,
                "ledger_variance_exposure": round(total_variance_exposure, 2),
            },
            "exceptions_summary": {
                "total_open": crit_total + warn_total + info_total,
                "critical_count": crit_total,
                "warning_count": warn_total,
                "info_count": info_total,
                "total_exposure": exp_total_amt,
            },
            "reversals_summary": rev_counts,
            "eod_compliance": {
                "branches_with_unclosed_eod": branches_with_unclosed_eod,
                "total_unclosed_prior_eod_days": total_unclosed_prior_days,
                "total_branches": len(branches),
            },
            "branch_matrix": branch_matrix,
            "exception_alerts": exception_alerts[:25],
            "recent_reversals": recent_reversals[:40],
        }
