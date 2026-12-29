"""
services/area_manager_service.py
Authoritative Domain Service for Area Manager (AM) Operations & Regional Governance.

Capabilities:
1. Regional Executive Summary & KPIs (Area 1 Aggregation: Ogijo, Ikorodu, Kola).
2. Branch Comparative Performance Matrix with Account 1000 Vault Positions.
3. Area Governance Approvals Hub (High-Value Loans > ₦300k, Inter-Branch Transfers, Branch EODs).
4. Two-Tier End-of-Day (EOD) Sign-off (Branch Confirmation + Area 1 Closure Lock).
5. Branch Handover & Reports Hub (Read-only branch report inspection & downloads).
6. Branch Supervisory Drill-Down & Inspection Data.
7. Multi-Tab Regional Excel Workbook Export.
"""
from typing import Dict, Any, List, Optional
from datetime import date, datetime
import io
import pandas as pd
from openpyxl import Workbook
from openpyxl.styles import Font, PatternFill, Alignment, Border, Side
from openpyxl.utils import get_column_letter

from interfaces.unit_of_work import UnitOfWork
from services.dashboard_service import DashboardService
from services.savings_service import SavingsService
from services.collection_performance_service import CollectionPerformanceService
from services.business_date_service import BusinessDateService, get_nigerian_holidays
from domain.enums import LoanStatus, ClientStatus


class AreaManagerService:

    @classmethod
    def get_assigned_branches(cls, uow: UnitOfWork, am_user_id: str) -> List[Dict[str, str]]:
        """
        Loads the authoritative list of branches assigned to an Area Manager.
        Returns list of {"branch_id": str, "name": str}.
        """
        assignments = uow.users.load_am_assignments(am_user_id)
        if not assignments:
            # Fallback check if user has a primary branch
            user = uow.users.find_by_id(am_user_id)
            if user and user.branch_id:
                b_name = str(user.branch_name or "Assigned Branch")
                return [{"branch_id": str(user.branch_id), "name": b_name}]
            return []
        normalized: List[Dict[str, str]] = []
        for item in assignments:
            if not isinstance(item, dict):
                continue
            bid = item.get("branch_id")
            if not bid:
                continue
            entry = dict(item)
            entry["branch_id"] = str(bid)
            entry["name"] = str(item.get("name") or "Assigned Branch")
            normalized.append(entry)
        return normalized

    @classmethod
    def resolve_area_name(
        cls,
        uow: UnitOfWork,
        am_user_id: Optional[str] = None,
        branch_id: Optional[str] = None,
    ) -> str:
        """
        Dynamically resolves the operational area name from persisted regional records,
        user metadata, or branch assignments without hardcoding any fixed zone name.
        """
        import re

        def _extract_from_user(user_obj: Any) -> Optional[str]:
            if not user_obj:
                return None
            ef = getattr(user_obj, "extra_fields", None)
            if isinstance(ef, dict):
                area_val = str(ef.get("area_name") or "").strip()
                if area_val:
                    return area_val
            for raw in (getattr(user_obj, "username", None), getattr(user_obj, "full_name", None)):
                txt = str(raw or "").strip()
                m = re.search(r"\barea[_\s-]*([a-z0-9]+)\b", txt, flags=re.IGNORECASE)
                if m:
                    return f"Area {m.group(1).title()}"
            return None

        # 1. Explicit area metadata on branch workflow/EOD tables
        if branch_id and hasattr(uow, "client") and uow.client is not None:
            for tbl in ("monthly_report_submissions", "area_eod_confirmations"):
                try:
                    res = (
                        uow.client.table(tbl)
                        .select("area_name")
                        .eq("branch_id", branch_id)
                        .order("updated_at", desc=True)
                        .limit(5)
                        .execute()
                    )
                    for row in (getattr(res, "data", None) or []):
                        val = str(row.get("area_name") or "").strip()
                        if val:
                            return val
                except Exception:
                    pass

        # 2. Assigned Area Manager user metadata
        if am_user_id and hasattr(uow, "users"):
            try:
                am_user = uow.users.find_by_id(am_user_id)
                extracted = _extract_from_user(am_user)
                if extracted:
                    return extracted
            except Exception:
                pass
            try:
                assigned = cls.get_assigned_branches(uow, am_user_id)
                bids = [b.get("branch_id") for b in assigned if b.get("branch_id")]
                if bids and hasattr(uow, "client") and uow.client is not None:
                    for tbl in ("area_eod_confirmations", "monthly_report_submissions"):
                        res = (
                            uow.client.table(tbl)
                            .select("area_name")
                            .in_("branch_id", bids)
                            .limit(5)
                            .execute()
                        )
                        for row in (getattr(res, "data", None) or []):
                            val = str(row.get("area_name") or "").strip()
                            if val:
                                return val
            except Exception:
                pass

        # 3. Lookup supervising AM user for the branch via assignments
        if branch_id and hasattr(uow, "client") and uow.client is not None:
            try:
                res_asg = (
                    uow.client.table("user_branch_assignments")
                    .select("user_id")
                    .eq("branch_id", branch_id)
                    .limit(5)
                    .execute()
                )
                for row in (getattr(res_asg, "data", None) or []):
                    uid = row.get("user_id")
                    if uid and hasattr(uow, "users"):
                        extracted = _extract_from_user(uow.users.find_by_id(uid))
                        if extracted:
                            return extracted
            except Exception:
                pass
            try:
                res_br = uow.client.table("branches").select("name").eq("branch_id", branch_id).limit(1).execute()
                if getattr(res_br, "data", None):
                    b_name = str(res_br.data[0].get("name") or "").strip()
                    if b_name:
                        return f"{b_name} Zone"
            except Exception:
                pass

        return "Assigned Region"

    @classmethod
    def get_area_period_rankings(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        *,
        period: str = "today",
        year: Optional[int] = None,
        month: Optional[int] = None,
        business_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Computes Area-scoped Branch and Credit Officer rankings using the 6-pillar
        peer scorecard (25/25/20/15/10/5, Client Compliance lowest).
        Salary-linked bonus target fields are strictly stripped.
        """
        from services.institution_performance_service import InstitutionPerformanceService

        _BONUS_KEYS = (
            "disbursement_target",
            "monthly_target",
            "target_achievement_pct",
            "bonus_qualified",
            "months_bonus_met",
        )
        assigned = cls.get_assigned_branches(uow, am_user_id)
        assigned_bids = {str(b["branch_id"]) for b in assigned if b.get("branch_id")}
        resolved_area = cls.resolve_area_name(
            uow,
            am_user_id=am_user_id,
            branch_id=next(iter(assigned_bids), None),
        )
        p_win = InstitutionPerformanceService.resolve_period_window(
            period=period,
            year=year,
            month=month,
            business_date=business_date,
        )
        if not assigned_bids:
            return {
                "area_name": resolved_area,
                "period": p_win["period"],
                "period_label": p_win["label"],
                "branch_rankings": [],
                "officer_rankings": [],
                "show_bonus_targets": False,
            }

        b_res = InstitutionPerformanceService.get_branch_performance_rankings(
            uow,
            year=p_win["year"],
            month=p_win["month"],
            period=p_win["period"],
            business_date=business_date,
        )
        o_res = InstitutionPerformanceService.get_officer_performance_rankings(
            uow,
            year=p_win["year"],
            month=p_win["month"],
            period=p_win["period"],
            business_date=business_date,
        )

        # Scope strictly to AM's assigned branches and re-rank #1..N within the Area
        raw_branches = [
            {k: v for k, v in b.items() if k not in _BONUS_KEYS}
            for b in (b_res.get("rankings") or [])
            if isinstance(b, dict) and str(b.get("branch_id") or "") in assigned_bids
        ]
        max_b_disb = max([float(b.get("disb_principal") or 0.0) for b in raw_branches] or [0.0])
        max_b_col = max([float(b.get("collected_amount") or 0.0) for b in raw_branches] or [0.0])
        max_b_growth = max([max(0, int(b.get("net_member_growth") or 0)) for b in raw_branches] or [0])
        max_b_sav = max([max(0.0, float(b.get("period_net_savings") or 0.0)) for b in raw_branches] or [0.0])
        max_b_assets = max([float(b.get("assets_sold_value") or 0.0) for b in raw_branches] or [0.0])
        for b in raw_branches:
            prev_sc = b.get("scorecard") or {}
            sc = InstitutionPerformanceService._compute_six_pillar_scorecard(
                disb_principal=float(b.get("disb_principal") or 0.0),
                max_disb=max_b_disb,
                overdue_recovery_score=float(prev_sc.get("overdue_recovery_score") or prev_sc.get("par_recovery_score") or 0.0),
                par_sub_score=float(prev_sc.get("par_score") or 0.0),
                collected_amount=float(b.get("collected_amount") or 0.0),
                expected_repayment=float(b.get("expected_repayment") or 0.0),
                max_collected=max_b_col,
                net_member_growth=int(b.get("net_member_growth") or 0),
                max_pos_growth=max_b_growth,
                period_net_savings=float(b.get("period_net_savings") or 0.0),
                max_pos_savings=max_b_sav,
                assets_sold_value=float(b.get("assets_sold_value") or 0.0),
                max_assets_val=max_b_assets,
                compliance_pct=float(b.get("compliance_pct") or 0.0),
            )
            b["scorecard"] = sc
            b["composite_score"] = sc["composite_score"]
        raw_branches.sort(
            key=lambda x: (
                float(x.get("composite_score") or 0.0),
                1 if x.get("zero_overdue_champion") else 0,
                1 if x.get("prevention_tier") == "FULLY_RECOVERED" else 0,
                float(x.get("disb_principal") or 0.0),
            ),
            reverse=True,
        )
        for i, b in enumerate(raw_branches, start=1):
            b["rank"] = i

        raw_officers = [
            {k: v for k, v in o.items() if k not in _BONUS_KEYS}
            for o in (o_res.get("rankings") or [])
            if isinstance(o, dict) and str(o.get("branch_id") or "") in assigned_bids
        ]
        max_o_disb = max([float(o.get("disb_principal") or 0.0) for o in raw_officers] or [0.0])
        max_o_col = max([float(o.get("collected_amount") or 0.0) for o in raw_officers] or [0.0])
        max_o_growth = max([max(0, int(o.get("net_member_growth") or 0)) for o in raw_officers] or [0])
        max_o_sav = max([max(0.0, float(o.get("period_net_savings") or 0.0)) for o in raw_officers] or [0.0])
        max_o_assets = max([float(o.get("assets_sold_value") or 0.0) for o in raw_officers] or [0.0])
        for o in raw_officers:
            prev_sc = o.get("scorecard") or {}
            sc = InstitutionPerformanceService._compute_six_pillar_scorecard(
                disb_principal=float(o.get("disb_principal") or 0.0),
                max_disb=max_o_disb,
                overdue_recovery_score=float(prev_sc.get("overdue_recovery_score") or prev_sc.get("par_recovery_score") or 0.0),
                par_sub_score=float(prev_sc.get("par_score") or 0.0),
                collected_amount=float(o.get("collected_amount") or 0.0),
                expected_repayment=float(o.get("expected_repayment") or 0.0),
                max_collected=max_o_col,
                net_member_growth=int(o.get("net_member_growth") or 0),
                max_pos_growth=max_o_growth,
                period_net_savings=float(o.get("period_net_savings") or 0.0),
                max_pos_savings=max_o_sav,
                assets_sold_value=float(o.get("assets_sold_value") or 0.0),
                max_assets_val=max_o_assets,
                compliance_pct=float(o.get("compliance_pct") or 0.0),
            )
            o["scorecard"] = sc
            o["composite_score"] = sc["composite_score"]
        raw_officers.sort(
            key=lambda x: (
                float(x.get("composite_score") or 0.0),
                1 if x.get("zero_overdue_champion") else 0,
                1 if x.get("prevention_tier") == "FULLY_RECOVERED" else 0,
                float(x.get("disb_principal") or 0.0),
            ),
            reverse=True,
        )
        for i, o in enumerate(raw_officers, start=1):
            o["rank"] = i

        return {
            "area_name": resolved_area,
            "period": p_win["period"],
            "period_label": p_win["label"],
            "branch_rankings": raw_branches,
            "officer_rankings": raw_officers,
            "show_bonus_targets": False,
        }

    @classmethod
    def get_regional_summary(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        target_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Calculates aggregated regional KPIs across all branches assigned to the Area Manager.
        """
        if not target_date:
            target_date = date.today()

        assigned = cls.get_assigned_branches(uow, am_user_id)
        branch_ids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        branch_names = [b["name"] for b in assigned if b.get("name")]
        resolved_area = cls.resolve_area_name(
            uow,
            am_user_id=am_user_id,
            branch_id=branch_ids[0] if branch_ids else None,
        )

        if not branch_ids:
            return {
                "area_name": resolved_area,
                "business_date": target_date.isoformat(),
                "branches_count": 0,
                "open_branches_count": 0,
                "active_clients": 0,
                "active_credit": 0.0,
                "outstanding_portfolio": 0.0,
                "total_savings": 0.0,
                "today_expected": 0.0,
                "today_collected": 0.0,
                "compliance_pct": 0.0,
                "vault_cash_acct_1000": 0.0,
                "par": "0.0%",
                "defaulters_count": 0,
                "assigned_branches": []
            }

        ng_holidays = get_nigerian_holidays(years=[target_date.year])
        is_weekend = (target_date.weekday() >= 5)
        date_str = target_date.isoformat()

        # 1. Consolidated Operational Closure Check (Batch query across assigned branches)
        closed_branch_ids = set()
        if is_weekend or (target_date in ng_holidays):
            closed_branch_ids.update(branch_ids)
        else:
            try:
                bids_filter = ",".join(branch_ids)
                q_cl = uow.client.table("branch_closures").select("branch_id") \
                    .lte("start_date", date_str) \
                    .gte("end_date", date_str) \
                    .or_(f"branch_id.is.null,branch_id.in.({bids_filter})") \
                    .execute()
                for cl in (q_cl.data or []):
                    b_closure_id = cl.get("branch_id")
                    if b_closure_id is None:
                        closed_branch_ids.update(branch_ids)
                    else:
                        closed_branch_ids.add(b_closure_id)
            except Exception:
                pass

        open_branch_ids = [bid for bid in branch_ids if bid not in closed_branch_ids]
        open_branches_count = len(open_branch_ids)

        # 2. Consolidated Loans & Portfolio (Active + Defaulter open loans, soft-deletes excluded)
        total_active_clients = 0
        total_active_credit = 0.0
        total_defaulters = 0
        try:
            ac_res = (
                uow.client.table("loans")
                .select("loan_id, client_id, branch_id, active_credit, loan_amount, status, is_deleted")
                .in_("branch_id", branch_ids)
                .in_("status", ["ACTIVE", "Active", "Approved", "Disbursed", "DEFAULTER", "Defaulter"])
                .execute()
            )

            branch_active_clients = {bid: set() for bid in branch_ids}
            for l in (ac_res.data or []):
                if l.get("is_deleted"):
                    continue
                st = str(l.get("status") or "").strip().upper()
                bid = l.get("branch_id")
                cid = l.get("client_id")
                if bid in branch_active_clients and cid:
                    branch_active_clients[bid].add(cid)
                total_active_credit += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
                if st == "DEFAULTER":
                    total_defaulters += 1
            total_active_clients = sum(len(cids) for cids in branch_active_clients.values())
        except Exception:
            pass

        # 3. Consolidated Account 1000 Physical Vault Cash (strictly by posting_date)
        total_vault_cash = 0.0
        try:
            res_leg = uow.client.table("financial_ledger_entries") \
                .select("branch_id, amount, side, financial_transactions!inner(posting_date)") \
                .in_("branch_id", branch_ids) \
                .eq("account_code", "1000") \
                .lte("financial_transactions.posting_date", date_str) \
                .execute()

            branch_vault_totals = {bid: 0.0 for bid in branch_ids}
            for r in (res_leg.data or []):
                bid = r.get("branch_id")
                if bid in branch_vault_totals:
                    amt = float(r.get("amount") or 0.0)
                    if r.get("side") == "Debit":
                        branch_vault_totals[bid] += amt
                    elif r.get("side") == "Credit":
                        branch_vault_totals[bid] -= amt
            total_vault_cash = sum(max(0.0, net) for net in branch_vault_totals.values())
        except Exception:
            pass

        # 4. Branch Collections Today & Active Savings
        total_expected_today = 0.0
        total_collected_today = 0.0
        total_savings = 0.0

        for b in assigned:
            bid = b["branch_id"]
            bname = b["name"]

            # Branch Collections Today (only if branch is open)
            if bid in open_branch_ids:
                try:
                    summary = CollectionPerformanceService.get_branch_meeting_summary(uow, bid, target_date)
                    total_collected_today += float(summary.get("total_collected", 0.0))
                    total_expected_today += float(summary.get("total_expected", 0.0))
                except Exception:
                    pass

            # Active Savings
            try:
                b_sav = SavingsService.get_branch_totals(uow, bname).get("total_active_savings", 0.0)
                total_savings += float(b_sav)
            except Exception:
                pass

        # Regional Option A weighted PAR% & Overdue Recoveries (strictly scoped to AM branch_ids!)
        regional_par = "0.0%"
        reg_par_pct = 0.0
        reg_par_band = {"tier": "HEALTHY", "label": "Healthy", "color_key": "green"}
        reg_overdue_amt = 0.0
        reg_overdue_recovered = 0.0
        reg_recovery_events = 0
        reg_recovery_rate = 0.0
        try:
            from services.overdue_metrics_service import OverdueMetricsService
            reg_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_ids=branch_ids,
                evaluation_date=target_date,
                recovery_start_date=target_date.replace(day=1),
                recovery_end_date=target_date,
            )
            regional_par = str(reg_snap.get("par_str") or "0.0%")
            reg_par_pct = float(reg_snap.get("par_pct") or 0.0)
            reg_par_band = reg_snap.get("par_band") or reg_par_band
            reg_overdue_amt = float(reg_snap.get("total_overdue_amount") or 0.0)
            reg_overdue_recovered = float(reg_snap.get("total_overdue_recovered") or 0.0)
            reg_recovery_events = int(reg_snap.get("recovery_events_count") or 0)
            reg_recovery_rate = float(reg_snap.get("recovery_rate_pct") or 0.0)
            if total_active_credit <= 0 and float(reg_snap.get("total_active_credit") or 0.0) > 0:
                total_active_credit = float(reg_snap["total_active_credit"])
            if total_defaulters == 0 and int(reg_snap.get("defaulters_count") or 0) > 0:
                total_defaulters = int(reg_snap["defaulters_count"])
        except Exception:
            regional_par = "0.0%"

        compliance_pct = round((total_collected_today / total_expected_today * 100), 1) if total_expected_today > 0 else 0.0

        return {
            "area_name": resolved_area,
            "business_date": date_str,
            "branches_count": len(assigned),
            "open_branches_count": open_branches_count,
            "active_clients": total_active_clients,
            "active_credit": total_active_credit,
            "outstanding_portfolio": total_active_credit,
            "total_savings": total_savings,
            "today_expected": total_expected_today,
            "today_collected": total_collected_today,
            "compliance_pct": compliance_pct,
            "vault_cash_acct_1000": total_vault_cash,
            "par": regional_par,
            "defaulters_count": total_defaulters,
            "assigned_branches": branch_names,
            "overdue_amount": reg_overdue_amt,
            "overdue_recovered": reg_overdue_recovered,
            "recovery_events_count": reg_recovery_events,
            "recovery_rate_pct": reg_recovery_rate,
            "par_pct": reg_par_pct,
            "par_band": reg_par_band,
        }

    @classmethod
    def get_branch_performance_matrix(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        target_date: Optional[date] = None,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None
    ) -> List[Dict[str, Any]]:
        """
        Builds side-by-side branch comparison matrix for Area 1 branches (Ogijo, Ikorodu, Kola).
        Includes capital deployment (Principal Disbursed) and Active Loan Book Dynamics
        (Active Credit vs Closed Members Full Payments).
        Optimized with multi-branch batch queries to prevent N+1 query degradation.
        """
        if not target_date:
            target_date = date.today()

        s_date = start_date or target_date.replace(day=1)
        e_date = end_date or target_date
        s_str = s_date.isoformat()
        e_str = e_date.isoformat()

        assigned = cls.get_assigned_branches(uow, am_user_id)
        if not assigned:
            return []

        assigned_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        ng_holidays = get_nigerian_holidays(years=[target_date.year])
        is_weekend = (target_date.weekday() >= 5)
        date_str = target_date.isoformat()

        # -------------------------------------------------------------
        # BATCH PRE-FETCH PHASE: Execute multi-branch batch queries
        # -------------------------------------------------------------
        
        # 1. Branch Managers by branch
        bms_by_branch = {}
        try:
            users = uow.users.find_by_branch_ids(assigned_bids)
            for u in users:
                if u.role in ["BM", "Branch Manager"] and u.branch_id:
                    bms_by_branch[str(u.branch_id)] = u.full_name or u.username
        except Exception:
            pass

        # 2. Branch closures
        closed_branches_map = {}
        if is_weekend or (target_date in ng_holidays):
            reason = ng_holidays.get(target_date) if (target_date in ng_holidays) else "Weekend"
            for bid in assigned_bids:
                closed_branches_map[bid] = reason
        else:
            try:
                bids_filter = ",".join(assigned_bids)
                q_cl = uow.client.table("branch_closures").select("*") \
                    .lte("start_date", date_str) \
                    .gte("end_date", date_str) \
                    .or_(f"branch_id.is.null,branch_id.in.({bids_filter})") \
                    .execute()
                for cl in (q_cl.data or []):
                    c_bid = cl.get("branch_id")
                    reason = cl.get("reason") or "Branch Closure"
                    if c_bid is None:
                        for b_id in assigned_bids:
                            closed_branches_map[b_id] = reason
                    else:
                        closed_branches_map[str(c_bid)] = reason
            except Exception:
                pass

        # 3. Vault Cash (Account 1000 by posting_date) batch query
        vault_cash_by_branch = {}
        try:
            res_leg = uow.client.table("financial_ledger_entries") \
                .select("branch_id, amount, side, financial_transactions!inner(posting_date)") \
                .in_("branch_id", assigned_bids) \
                .eq("account_code", "1000") \
                .lte("financial_transactions.posting_date", date_str) \
                .execute()
            for r in (res_leg.data or []):
                bid_k = str(r.get("branch_id"))
                amt = float(r.get("amount") or 0.0)
                if r.get("side") == "Debit":
                    vault_cash_by_branch[bid_k] = vault_cash_by_branch.get(bid_k, 0.0) + amt
                elif r.get("side") == "Credit":
                    vault_cash_by_branch[bid_k] = vault_cash_by_branch.get(bid_k, 0.0) - amt
        except Exception:
            pass

        # 4. Defaulters & Option A Overdue/PAR/Recovery Regional Snapshot
        defaulters_by_branch = {}
        try:
            d_res = (
                uow.client.table("loans")
                .select("branch_id, loan_id, is_deleted")
                .in_("branch_id", assigned_bids)
                .in_("status", ["DEFAULTER", "Defaulter"])
                .execute()
            )
            for d in (d_res.data or []):
                if d.get("is_deleted"):
                    continue
                bid_k = str(d.get("branch_id"))
                defaulters_by_branch[bid_k] = defaulters_by_branch.get(bid_k, 0) + 1
        except Exception:
            pass

        matrix_ov_by_branch: Dict[str, Dict[str, Any]] = {}
        try:
            from services.overdue_metrics_service import OverdueMetricsService
            rec_s_dt = start_date or target_date.replace(day=1)
            rec_e_dt = end_date or target_date
            m_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_ids=assigned_bids,
                evaluation_date=target_date,
                recovery_start_date=rec_s_dt,
                recovery_end_date=rec_e_dt,
            )
            matrix_ov_by_branch = m_snap.get("by_branch") or {}
        except Exception:
            matrix_ov_by_branch = {}

        # 5. Area EOD confirmations batch query
        eod_by_branch = {}
        try:
            eod_q = uow.client.table("area_eod_confirmations").select("branch_id, status, cash_variance") \
                .in_("branch_id", assigned_bids) \
                .eq("closure_date", date_str) \
                .execute()
            for e in (eod_q.data or []):
                eod_by_branch[str(e.get("branch_id"))] = e
        except Exception:
            pass

        # 6. Master cashbook status batch query
        mc_by_branch = {}
        try:
            mc_q = uow.client.table("master_cashbook").select("branch_id, status, closing_balance") \
                .in_("branch_id", assigned_bids) \
                .eq("date", date_str) \
                .execute()
            for m in (mc_q.data or []):
                mc_by_branch[str(m.get("branch_id"))] = m
        except Exception:
            pass

        # 7. Correction requests count batch query
        rev_by_branch = {}
        try:
            res_rv = uow.client.table("correction_requests") \
                .select("branch_id, id") \
                .in_("branch_id", assigned_bids) \
                .gte("approval_date", f"{date_str}T00:00:00") \
                .lte("approval_date", f"{date_str}T23:59:59") \
                .eq("status", "Approved") \
                .execute()
            for rv in (res_rv.data or []):
                bid_k = str(rv.get("branch_id"))
                rev_by_branch[bid_k] = rev_by_branch.get(bid_k, 0) + 1
        except Exception:
            pass

        # 8. Capital deployment (disbursements) batch query
        disb_by_branch = {}
        try:
            q_disb = uow.client.table("loans") \
                .select("branch_id, loan_id, loan_amount, active_credit, extra_fields, disbursement_date, start_date, status") \
                .in_("branch_id", assigned_bids) \
                .gte("disbursement_date", s_str) \
                .lte("disbursement_date", e_str) \
                .execute()
            disb_rows = q_disb.data or []
            if not disb_rows:
                q_disb_fb = uow.client.table("loans") \
                    .select("branch_id, loan_id, loan_amount, active_credit, extra_fields, disbursement_date, start_date, status") \
                    .in_("branch_id", assigned_bids) \
                    .gte("start_date", s_str) \
                    .lte("start_date", e_str) \
                    .execute()
                disb_rows = q_disb_fb.data or []
            for l in disb_rows:
                bid_k = str(l.get("branch_id"))
                disb_by_branch.setdefault(bid_k, []).append(l)
        except Exception:
            pass

        # 9. Payoff excess records batch query
        payoff_by_branch = {}
        try:
            q_pay = uow.client.table("loan_payoff_excess_records") \
                .select("branch_id, loan_id, active_credit_settled, record_type") \
                .in_("branch_id", assigned_bids) \
                .gte("date", s_str) \
                .lte("date", e_str) \
                .in_("record_type", ["FULL_PAYOFF", "FULL_PAYOFF_AND_EXCESS", "FULL_PAYOFF_WITH_EXCESS"]) \
                .execute()
            for p in (q_pay.data or []):
                bid_k = str(p.get("branch_id"))
                payoff_by_branch.setdefault(bid_k, []).append(p)
        except Exception:
            pass

        # -------------------------------------------------------------
        # MATRIX ASSEMBLY PHASE: O(1) in-memory resolution per branch
        # -------------------------------------------------------------
        matrix = []

        for b in assigned:
            bid = b["branch_id"]
            bname = b["name"]
            bid_s = str(bid)

            # 1. BM Name
            bm_name = bms_by_branch.get(bid_s, "Unassigned")

            # 2. Closure check
            is_b_closed = bid in closed_branches_map or bid_s in closed_branches_map
            closure_reason = closed_branches_map.get(bid, closed_branches_map.get(bid_s, ""))

            # 3. Collections & Compliance
            exp = 0.0
            coll = 0.0
            comp = 0.0
            if not is_b_closed:
                try:
                    summary = CollectionPerformanceService.get_branch_meeting_summary(uow, bid, target_date)
                    coll = float(summary.get("total_collected", 0.0))
                    exp = float(summary.get("total_expected", 0.0))
                    comp = round((coll / exp) * 100.0, 1) if exp > 0 else 0.0
                except Exception:
                    comp = 0.0

            # 4. Vault Cash (Account 1000)
            vault_cash = max(0.0, vault_cash_by_branch.get(bid_s, 0.0))

            # 5. PAR & Defaulters (from regional Option A snapshot)
            b_ov = matrix_ov_by_branch.get(bid_s, {})
            if b_ov:
                b_par = str(b_ov.get("par_str") or "0.0%")
                b_par_pct = float(b_ov.get("par_pct") or 0.0)
                b_par_band = b_ov.get("par_band")
                b_ov_amt = float(b_ov.get("overdue_amount") or 0.0)
                b_ov_rec = float(b_ov.get("overdue_recovered") or 0.0)
                b_rec_cnt = int(b_ov.get("recovery_events_count") or 0)
                b_rec_rate = float(b_ov.get("recovery_rate_pct") or 0.0)
            else:
                b_par = "0.0%"
                b_par_pct = 0.0
                b_par_band = {"tier": "HEALTHY", "label": "Healthy", "color_key": "green"}
                b_ov_amt = 0.0
                b_ov_rec = 0.0
                b_rec_cnt = 0
                b_rec_rate = 0.0

            b_defaulters = defaulters_by_branch.get(bid_s, int(b_ov.get("defaulters_count") or 0) if b_ov else 0)

            # 6. EOD & Cashbook Status
            eod_status = "PENDING"
            cash_diff = 0.0
            if bid_s in eod_by_branch:
                e_rec = eod_by_branch[bid_s]
                eod_status = str(e_rec.get("status") or "PENDING")
                cash_diff = float(e_rec.get("cash_variance") or 0.0)
            elif bid_s in mc_by_branch:
                m_rec = mc_by_branch[bid_s]
                mc_stat = m_rec.get("status")
                mc_closing = float(m_rec.get("closing_balance") or 0.0)
                cash_diff = round(mc_closing - float(vault_cash_by_branch.get(bid_s, 0.0)), 2)
                if mc_stat in ["Closed", "Verified"]:
                    eod_status = "READY_FOR_REVIEW"

            # Operational Status label
            if is_b_closed:
                op_status = f"Closed ({closure_reason})"
            elif cash_diff != 0.0:
                op_status = "Cash Variance Alert"
            elif comp < 85.0:
                op_status = "Requires Attention"
            else:
                op_status = "Normal"

            # 7. Error Reversals & Corrections Count
            b_rev_cnt = rev_by_branch.get(bid_s, 0)

            # 8. Capital Deployment & Active Loan Book Dynamics
            loans_disbursed_count = 0
            principal_disbursed_amount = 0.0
            active_credit_disbursed_amount = 0.0
            for l in disb_by_branch.get(bid_s, []):
                st = str(l.get("status") or "").upper()
                if st not in ["ACTIVE", "APPROVED", "COMPLETED", "CLOSED"]:
                    continue
                ef = l.get("extra_fields")
                if isinstance(ef, dict) and ef.get("is_legacy") is True:
                    continue
                loans_disbursed_count += 1
                principal_disbursed_amount += float(l.get("loan_amount") or 0.0)
                active_credit_disbursed_amount += float(l.get("active_credit") or l.get("loan_amount") or 0.0)

            # Full payments from payoff records
            full_payments_active_credit = 0.0
            settled_lids = set()
            for p in payoff_by_branch.get(bid_s, []):
                lid_s = str(p.get("loan_id") or "")
                if lid_s and lid_s not in settled_lids:
                    settled_lids.add(lid_s)
                    full_payments_active_credit += float(p.get("active_credit_settled") or 0.0)

            full_payments_count = len(settled_lids)
            net_loan_book_growth = round(active_credit_disbursed_amount - full_payments_active_credit, 2)
            outstanding_today = round(max(0.0, exp - coll), 2)
            net_loan_count = loans_disbursed_count - full_payments_count

            matrix.append({
                "branch_id": str(bid),
                "branch_name": str(bname or "Branch"),
                "bm_name": str(bm_name or "Unassigned"),
                "operational_status": op_status,
                "is_closed": is_b_closed,
                "closure_reason": str(closure_reason) if closure_reason else None,
                "expected_collection": exp,
                "collected": coll,
                "outstanding_today": outstanding_today,
                "compliance_pct": comp,
                "vault_cash_acct_1000": vault_cash,
                "par": str(b_par or "0.0%"),
                "defaulters_count": b_defaulters,
                "reversals_count": b_rev_cnt,
                "eod_status": eod_status,
                "cash_variance": cash_diff,
                "loans_disbursed_count": loans_disbursed_count,
                "principal_disbursed_amount": principal_disbursed_amount,
                "active_credit_disbursed_amount": active_credit_disbursed_amount,
                "full_payments_count": full_payments_count,
                "full_payments_active_credit": full_payments_active_credit,
                "net_loan_count": net_loan_count,
                "net_loan_book_growth": net_loan_book_growth,
                "net_active_credit_volume": net_loan_book_growth,
                "overdue_amount": b_ov_amt,
                "overdue_recovered": b_ov_rec,
                "recovery_events_count": b_rec_cnt,
                "recovery_rate_pct": b_rec_rate,
                "par_pct": b_par_pct,
                "par_band": b_par_band,
            })

        return matrix

    @classmethod
    def get_branch_officer_productivity(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        start_date: Optional[date] = None,
        end_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Retrieves officer productivity metrics for Credit Officers within an assigned branch:
        - Active clients count & active loan portfolio
        - Capital deployment: Principal Loan Disbursed (physical cash)
        - Active loan book dynamics: Active Credit Disbursed vs Closed Members Full Payments
        - Net Loan Progress (Count & Active Credit volume)
        - Collection Compliance % and PAR Delinquency %
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_branch_ids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if branch_id not in valid_branch_ids:
            raise ValueError(f"Unauthorized access: Branch {branch_id} is not assigned to this Area Manager.")

        branch_name = "Branch"
        for b in assigned:
            if b.get("branch_id") == branch_id:
                branch_name = b.get("name") or "Branch"
                break

        today = date.today()
        s_date = start_date or today.replace(day=1)
        e_date = end_date or today
        s_str = s_date.isoformat()
        e_str = e_date.isoformat()

        officers_list = []
        try:
            users = uow.users.find_by_branch_id(branch_id)
            cos = [u for u in users if u.role in ["CO", "Credit Officer", "Officer"]]
        except Exception:
            cos = []

        branch_ov_by_officer: Dict[str, Dict[str, Any]] = {}
        try:
            from services.overdue_metrics_service import OverdueMetricsService
            b_snap_off = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id,
                evaluation_date=e_date,
                recovery_start_date=s_date,
                recovery_end_date=e_date,
            )
            branch_ov_by_officer = b_snap_off.get("by_officer") or {}
        except Exception:
            branch_ov_by_officer = {}

        for co in cos:
            co_id = str(co.id)
            co_uname = co.username or "Unknown"
            co_fname = co.full_name or co_uname

            # 1. Active & Defaulter Open Loans Portfolio
            active_clients_count = 0
            active_portfolio = 0.0
            total_active_credit = 0.0

            try:
                res_act = (
                    uow.client.table("loans")
                    .select("loan_id, client_id, active_credit, loan_amount, total_due, status, is_deleted")
                    .eq("officer_id", co_id)
                    .in_("status", ["ACTIVE", "Active", "Approved", "Disbursed", "Defaulter", "DEFAULTER"])
                    .execute()
                )
                act_loans = [r for r in (res_act.data or []) if not r.get("is_deleted")]
                cids = set()
                for l in act_loans:
                    cid = str(l.get("client_id") or "")
                    if cid:
                        cids.add(cid)
                    ac = float(l.get("active_credit") or l.get("loan_amount") or 0.0)
                    total_active_credit += ac
                    active_portfolio += ac
                active_clients_count = len(cids)
            except Exception:
                pass

            # 2. Disbursements in period (Capital Principal vs Active Credit)
            co_disb_cnt = 0
            co_princ_amt = 0.0
            co_act_amt = 0.0
            try:
                q_d = uow.client.table("loans") \
                    .select("loan_id, loan_amount, active_credit, extra_fields, status") \
                    .eq("officer_id", co_id) \
                    .gte("disbursement_date", s_str) \
                    .lte("disbursement_date", e_str) \
                    .execute()
                co_disb_data = q_d.data or []
                if not co_disb_data:
                    q_d_fb = uow.client.table("loans") \
                        .select("loan_id, loan_amount, active_credit, extra_fields, status") \
                        .eq("officer_id", co_id) \
                        .gte("start_date", s_str) \
                        .lte("start_date", e_str) \
                        .execute()
                    co_disb_data = q_d_fb.data or []

                for l in co_disb_data:
                    st = str(l.get("status") or "").upper()
                    if st not in ["ACTIVE", "APPROVED", "COMPLETED", "CLOSED"]:
                        continue
                    ef = l.get("extra_fields")
                    if isinstance(ef, dict) and ef.get("is_legacy") is True:
                        continue
                    co_disb_cnt += 1
                    co_princ_amt += float(l.get("loan_amount") or 0.0)
                    co_act_amt += float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            except Exception:
                pass

            # 3. Full Payments (Closed Members) in period (BR-DASH-005)
            co_fp_cnt = 0
            co_fp_amt = 0.0
            try:
                q_p = uow.client.table("loan_payoff_excess_records") \
                    .select("loan_id, active_credit_settled, record_type") \
                    .eq("officer_id", co_id) \
                    .gte("date", s_str) \
                    .lte("date", e_str) \
                    .in_("record_type", ["FULL_PAYOFF", "FULL_PAYOFF_AND_EXCESS", "FULL_PAYOFF_WITH_EXCESS"]) \
                    .execute()
                co_pay_data = q_p.data or []
                co_settled_lids = set()
                for p in co_pay_data:
                    lid_s = str(p.get("loan_id") or "")
                    if lid_s and lid_s not in co_settled_lids:
                        co_settled_lids.add(lid_s)
                        co_fp_amt += float(p.get("active_credit_settled") or 0.0)

                # Dynamic check for loans completed in period
                q_comp = uow.client.table("loans") \
                    .select("loan_id, active_credit, loan_amount") \
                    .eq("officer_id", co_id) \
                    .in_("status", ["COMPLETED", "Completed", "Closed", "CLOSED"]) \
                    .execute()
                for cl in (q_comp.data or []):
                    clid_s = str(cl.get("loan_id") or "")
                    if clid_s and clid_s not in co_settled_lids:
                        q_rep = uow.client.table("repayments").select("id") \
                            .eq("loan_id", clid_s) \
                            .gte("date", s_str) \
                            .lte("date", e_str) \
                            .limit(1) \
                            .execute()
                        if q_rep.data:
                            co_settled_lids.add(clid_s)
                            co_fp_amt += float(cl.get("active_credit") or cl.get("loan_amount") or 0.0)

                co_fp_cnt = len(co_settled_lids)
            except Exception:
                pass

            # 4. Compliance & PAR (Live schedule computation — zero hardcoded rates)
            compliance = 0.0
            try:
                from services.institution_performance_service import InstitutionPerformanceService
                q_l = (
                    uow.client.table("loans")
                    .select("loan_id")
                    .eq("officer_id", co_id)
                    .in_(
                        "status",
                        [
                            "ACTIVE", "Active", "ON_LOAN", "On Loan",
                            "DEFAULTED", "DEFAULTER", "Defaulter",
                            "COMPLETED", "Completed",
                        ],
                    )
                    .execute()
                )
                co_loan_ids = [
                    str(r.get("loan_id"))
                    for r in (q_l.data or [])
                    if isinstance(r, dict) and r.get("loan_id")
                ]
                if co_loan_ids:
                    sched_map = InstitutionPerformanceService.compute_schedule_compliance_by_loan(
                        uow,
                        co_loan_ids,
                        start_date=str(s_str)[:10],
                        end_date=str(e_str)[:10],
                    )
                    total_sched_due = sum(v[0] for v in sched_map.values())
                    total_sched_paid = sum(v[1] for v in sched_map.values())
                    if total_sched_due > 0:
                        compliance = round((total_sched_paid / total_sched_due) * 100.0, 1)
            except Exception:
                compliance = 0.0

            o_ov = branch_ov_by_officer.get(co_id, {})
            par_str = str(o_ov.get("par_str") or "0.0%")
            ov_amt_o = float(o_ov.get("overdue_amount") or 0.0)
            ov_rec_o = float(o_ov.get("overdue_recovered") or 0.0)
            rec_rate_o = float(o_ov.get("recovery_rate_pct") or 0.0)
            def_cnt_o = int(o_ov.get("defaulters_count") or 0)
            par_band_o = o_ov.get("par_band") or {"tier": "HEALTHY", "label": "Healthy", "color_key": "green"}

            net_cnt = co_disb_cnt - co_fp_cnt
            net_vol = co_act_amt - co_fp_amt

            officers_list.append({
                "officer_id": co_id,
                "username": co_uname,
                "full_name": co_fname,
                "active_clients_count": active_clients_count,
                "active_portfolio": active_portfolio,
                "loans_disbursed_count": co_disb_cnt,
                "principal_disbursed_amount": co_princ_amt,
                "active_credit_disbursed_amount": co_act_amt,
                "full_payments_count": co_fp_cnt,
                "full_payments_active_credit": co_fp_amt,
                "net_loan_count": net_cnt,
                "net_active_credit_volume": net_vol,
                "compliance_pct": compliance,
                "par_pct": par_str,
                "overdue_amount": ov_amt_o,
                "overdue_recovered": ov_rec_o,
                "recovery_rate_pct": rec_rate_o,
                "defaulters_count": def_cnt_o,
                "par_band": par_band_o,
            })

        officers_list.sort(key=lambda x: x["active_portfolio"], reverse=True)

        return {
            "branch_id": branch_id,
            "branch_name": branch_name,
            "start_date": s_str,
            "end_date": e_str,
            "officers": officers_list
        }

    @classmethod
    def get_pending_area_approvals(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        target_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Gathers all pending approval queues for the Area Manager:
        1. High-Value Loans (> ₦300,000)
        2. Inter-Branch Client Transfers
        3. Branch EOD Daily Confirmations
        """
        if not target_date:
            target_date = date.today()

        assigned = cls.get_assigned_branches(uow, am_user_id)
        assigned_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        date_str = target_date.isoformat()

        # 1. High-Value Loans (> ₦300,000)
        pending_loans = []
        if assigned_bids:
            try:
                res_l = uow.client.table("loans") \
                    .select("loan_id, branch_id, client_id, officer_id, loan_amount, active_credit, date, product_category, loan_products(name), clients(name, client_code), app_users!loans_officer_id_fkey(username, full_name), branches(name)") \
                    .in_("branch_id", assigned_bids) \
                    .in_("status", ["Pending", "PENDING", "Escalated", "Under Review"]) \
                    .gt("loan_amount", 300000) \
                    .order("date", desc=True) \
                    .execute()
                am_hist_cache: Dict[str, Optional[Dict[str, Any]]] = {}
                from services.client_risk_rating_service import ClientRiskRatingService
                for row in (res_l.data or []):
                    c_info = row.get("clients") or {}
                    u_info = row.get("app_users") or {}
                    p_info = row.get("loan_products") or {}
                    b_info = row.get("branches") or {}
                    cid_str = str(row.get("client_id") or "")
                    if cid_str and cid_str not in am_hist_cache:
                        try:
                            am_hist_cache[cid_str] = ClientRiskRatingService.compute_permanent_credit_history(uow, cid_str)
                        except Exception:
                            am_hist_cache[cid_str] = None
                    c_hist = am_hist_cache.get(cid_str)
                    pending_loans.append({
                        "loan_id": str(row.get("loan_id")),
                        "branch_id": str(row.get("branch_id")),
                        "branch_name": b_info.get("name") or "Unknown Branch",
                        "client_id": cid_str,
                        "client_name": c_info.get("name") or "Unknown Client",
                        "client_code": c_info.get("client_code") or "",
                        "officer": u_info.get("full_name") or u_info.get("username") or "Officer",
                        "loan_product": p_info.get("name") or row.get("product_category") or "Standard Loan",
                        "loan_amount": float(row.get("loan_amount") or 0.0),
                        "application_date": str(row.get("date"))[:10] if row.get("date") else date_str,
                        "escalation_reason": f"High-Value loan of ₦{float(row.get('loan_amount') or 0.0):,.0f} exceeds BM approval limit of ₦300,000.",
                        "qualification_action": c_hist.get("qualification_action") if c_hist else None,
                        "risk_grade": c_hist.get("risk_grade") if c_hist else None,
                        "historical_missed_count": int(c_hist.get("historical_missed_count") or 0) if c_hist else 0,
                        "past_defaulter_flags": int(c_hist.get("past_defaulter_flags") or 0) if c_hist else 0,
                        "credit_history": c_hist,
                    })
            except Exception:
                pass

        # 2. Inter-Branch Client Transfers
        pending_transfers = []
        if assigned_bids:
            try:
                res_tr = uow.client.table("client_transfers") \
                    .select("transfer_id, client_id, from_branch_id, to_branch_id, from_officer_id, to_officer_id, reason, status, created_at, clients(name, client_code, savings_balance), sb:branches!client_transfers_from_branch_id_fkey(name), db:branches!client_transfers_to_branch_id_fkey(name)") \
                    .in_("status", ["PENDING_AM_APPROVAL", "PENDING", "Pending"]) \
                    .or_(f"from_branch_id.in.({','.join(assigned_bids)}),to_branch_id.in.({','.join(assigned_bids)})") \
                    .execute()
                for row in (res_tr.data or []):
                    c_info = row.get("clients") or {}
                    sb_info = row.get("sb") or {}
                    db_info = row.get("db") or {}
                    c_id = str(row.get("client_id"))

                    # Compute outstanding balance across active loans
                    outstanding_bal = 0.0
                    try:
                        loans_res = uow.client.table("loans").select("total_due").eq("client_id", c_id).in_("status", ["ACTIVE", "Active", "Approved", "Defaulter"]).execute()
                        for l in (loans_res.data or []):
                            outstanding_bal += float(l.get("total_due") or 0.0)
                    except Exception:
                        pass

                    pending_transfers.append({
                        "transfer_id": str(row.get("transfer_id")),
                        "client_id": c_id,
                        "client_name": c_info.get("name") or "Unknown Client",
                        "client_code": c_info.get("client_code") or "",
                        "source_branch_id": str(row.get("from_branch_id")),
                        "source_branch_name": sb_info.get("name") or "Unknown Branch",
                        "dest_branch_id": str(row.get("to_branch_id")),
                        "dest_branch_name": db_info.get("name") or "Unknown Branch",
                        "outstanding_balance": outstanding_bal,
                        "savings_balance": float(c_info.get("savings_balance") or 0.0),
                        "reason": row.get("reason") or "Inter-branch relocation",
                        "requested_at": str(row.get("created_at"))
                    })
            except Exception:
                pass

        # 3. Branch EOD Daily Confirmations
        pending_eods = []
        for b in assigned:
            bid = b["branch_id"]
            bname = b["name"]

            # Check if confirmed already
            is_confirmed = False
            eod_record = None
            try:
                res_cf = uow.client.table("area_eod_confirmations").select("*").eq("branch_id", bid).eq("closure_date", date_str).execute()
                if res_cf.data:
                    eod_record = res_cf.data[0]
                    if eod_record.get("status") in ["BRANCH_CONFIRMED", "AREA_LOCKED"]:
                        is_confirmed = True
            except Exception:
                pass

            # Check master cashbook status
            mc_status = "Open"
            mc_closing = 0.0
            try:
                res_mc = uow.client.table("master_cashbook").select("status, closing_balance").eq("branch_id", bid).eq("date", date_str).execute()
                if res_mc.data:
                    mc_status = res_mc.data[0].get("status") or "Open"
                    mc_closing = float(res_mc.data[0].get("closing_balance") or 0.0)
            except Exception:
                pass

            eod_variance = float(eod_record.get("cash_variance") or 0.0) if eod_record else 0.0
            eod_vault = float(eod_record.get("acct_1000_balance") or 0.0) if eod_record else mc_closing

            default_eod_status = (
                "PENDING"
                if mc_status in ["Closed", "Verified"]
                else "AWAITING_BM_SUBMISSION"
            )
            pending_eods.append({
                "branch_id": str(bid),
                "branch_name": str(bname or "Branch"),
                "closure_date": date_str,
                "master_cashbook_status": str(mc_status or "Open"),
                "cash_variance": eod_variance,
                "vault_cash": eod_vault,
                "is_confirmed": is_confirmed,
                "status": str((eod_record.get("status") if eod_record else None) or default_eod_status),
                "confirmed_by": str(eod_record["confirmed_by"]) if (eod_record and eod_record.get("confirmed_by") is not None) else None,
                "confirmed_at": str(eod_record["confirmed_at"]) if (eod_record and eod_record.get("confirmed_at") is not None) else None,
                "notes": str(eod_record["notes"]) if (eod_record and eod_record.get("notes") is not None) else None,
            })

        # 4. Branch Treasury & Escalated Reversal Requests (BM-initiated or Treasury)
        pending_reversals = []
        if assigned_bids:
            try:
                res_cor = uow.client.table("correction_requests") \
                    .select("id, record_id, record_type, branch_id, reason, created_at, requested_by, app_users!correction_requests_requested_by_fkey(username, full_name, role), branches(name)") \
                    .in_("branch_id", assigned_bids) \
                    .eq("status", "Pending") \
                    .order("created_at", desc=False) \
                    .execute()

                cor_data = res_cor.data or []
                t_ids = [str(c["record_id"]) for c in cor_data if c.get("record_type") in ["Treasury", "TreasuryTransaction", "Expense", "Salary", "Fee", "FeeCharged"]]
                r_ids = [str(c["record_id"]) for c in cor_data if c.get("record_type") in ["Repayment", "Loan"]]
                s_ids = [str(c["record_id"]) for c in cor_data if c.get("record_type") in ["Savings", "SavingsDeposit", "individual_savings", "GroupSavings", "group_savings", "InternalSavings", "internal_savings", "LapsSavings", "laps_savings"]]

                am_t_meta = {}
                if t_ids:
                    try:
                        tr_res = uow.client.table("treasury_transactions").select("id, amount, remarks, transaction_type").in_("id", t_ids).execute()
                        for t in (tr_res.data or []):
                            am_t_meta[str(t["id"])] = {
                                "amount": float(t.get("amount") or 0.0),
                                "description": f"{t.get('transaction_type') or 'Treasury'}: {t.get('remarks') or ''}"
                            }
                    except Exception:
                        pass

                am_r_meta = {}
                if r_ids:
                    try:
                        rp_res = uow.client.table("repayments").select("id, amount_paid, clients(name)").in_("id", r_ids).execute()
                        for r in (rp_res.data or []):
                            cl_name = (r.get("clients") or {}).get("name") if isinstance(r.get("clients"), dict) else "Member"
                            am_r_meta[str(r["id"])] = {
                                "amount": float(r.get("amount_paid") or 0.0),
                                "description": f"Loan Repayment: {cl_name}"
                            }
                    except Exception:
                        pass

                am_s_meta = {}
                if s_ids:
                    for sav_tbl, rel_expr, lbl in (
                        ("individual_savings", "clients(name)", "Individual Savings"),
                        ("group_savings", "groups(name)", "Group Savings"),
                        ("internal_savings", "clients(name)", "Internal Savings"),
                        ("laps_savings", "clients(name)", "LAPS Savings"),
                    ):
                        try:
                            sp_res = uow.client.table(sav_tbl).select(f"id, deposit_amount, withdrawal_amount, {rel_expr}").in_("id", s_ids).execute()
                            for s in (sp_res.data or []):
                                rel_obj = s.get("groups") if sav_tbl == "group_savings" else s.get("clients")
                                cl_name = rel_obj.get("name") if isinstance(rel_obj, dict) else "Member"
                                s_amt = float(s.get("deposit_amount") or s.get("withdrawal_amount") or 0.0)
                                am_s_meta[str(s["id"])] = {
                                    "amount": s_amt,
                                    "description": f"{lbl}: {cl_name}"
                                }
                        except Exception:
                            pass

                for c in cor_data:
                    u_info = c.get("app_users") or {} if isinstance(c.get("app_users"), dict) else {}
                    b_info = c.get("branches") or {} if isinstance(c.get("branches"), dict) else {}
                    r_type = c.get("record_type") or "Transaction"
                    rec_id = str(c.get("record_id") or "")
                    m_info = am_t_meta.get(rec_id) or am_r_meta.get(rec_id) or am_s_meta.get(rec_id) or {}

                    pending_reversals.append({
                        "request_id": str(c["id"]),
                        "branch_id": str(c.get("branch_id") or ""),
                        "branch_name": b_info.get("name") or "Assigned Branch",
                        "record_id": rec_id,
                        "record_type": r_type,
                        "amount": m_info.get("amount", 0.0),
                        "description": m_info.get("description") or f"{r_type} #{rec_id[:8]}",
                        "requested_by": u_info.get("full_name") or u_info.get("username") or "Staff",
                        "reason": str(c.get("reason") or ""),
                        "created_at": str(c.get("created_at") or "")
                    })
            except Exception:
                pass

        # 5. Manual Branch-Level Bank Withdrawal Requests awaiting AM Approval
        pending_branch_withdrawals = []
        if assigned_bids:
            try:
                from services.branch_treasury_request_service import BranchTreasuryRequestService
                pending_branch_withdrawals = BranchTreasuryRequestService.list_requests(
                    uow=uow,
                    branch_ids=assigned_bids,
                    status_filter="PENDING_AM",
                    request_kind="BRANCH_BANK_WITHDRAWAL",
                )
            except Exception:
                pending_branch_withdrawals = []

        return {
            "pending_high_value_loans": pending_loans,
            "pending_branch_transfers": pending_transfers,
            "pending_branch_eods": pending_eods,
            "pending_branch_reversals": pending_reversals,
            "pending_branch_withdrawals": pending_branch_withdrawals,
            "can_lock_area": all(e["is_confirmed"] for e in pending_eods) if pending_eods else False
        }

    @classmethod
    def approve_branch_withdrawal(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        request_id: str,
        notes: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Area Manager approves a manual branch bank withdrawal request (CR 1050)."""
        from services.branch_treasury_request_service import BranchTreasuryRequestService
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        return BranchTreasuryRequestService.approve_branch_bank_withdrawal(
            uow=uow,
            request_id=request_id,
            am_user_id=am_user_id,
            assigned_branch_ids=valid_bids,
            review_notes=notes,
            idempotency_key=idempotency_key,
        )

    @classmethod
    def reject_branch_withdrawal(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        request_id: str,
        reason: str
    ) -> Dict[str, Any]:
        """Area Manager rejects a manual branch bank withdrawal request."""
        from services.branch_treasury_request_service import BranchTreasuryRequestService
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        return BranchTreasuryRequestService.reject_branch_bank_withdrawal(
            uow=uow,
            request_id=request_id,
            am_user_id=am_user_id,
            assigned_branch_ids=valid_bids,
            review_notes=reason,
        )

    @classmethod
    def approve_branch_reversal(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        request_id: str
    ) -> Dict[str, Any]:
        """
        Area Manager signs off on a branch-level correction / treasury reversal (BR-ERR-001).
        """
        from services.correction_service import CorrectionService
        res_req = uow.client.table("correction_requests").select("branch_id").eq("id", request_id).execute()
        if not res_req.data:
            raise ValueError(f"Correction request {request_id} not found.")
        bid = res_req.data[0].get("branch_id")
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if bid and bid not in valid_bids:
            raise ValueError("Forbidden: Correction request belongs to a branch outside your supervisory area.")

        user = uow.users.find_by_id(am_user_id)
        approver_ident = user.username if user else am_user_id
        CorrectionService.approve_correction(uow, request_id, approved_by=approver_ident)
        return {"success": True, "message": "Branch reversal approved and executed atomically by Area Manager."}

    @classmethod
    def reject_branch_reversal(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        request_id: str,
        reason: str
    ) -> Dict[str, Any]:
        """
        Area Manager rejects a branch-level reversal request.
        """
        from services.correction_service import CorrectionService
        res_req = uow.client.table("correction_requests").select("branch_id").eq("id", request_id).execute()
        if not res_req.data:
            raise ValueError(f"Correction request {request_id} not found.")
        bid = res_req.data[0].get("branch_id")
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if bid and bid not in valid_bids:
            raise ValueError("Forbidden: Correction request belongs to a branch outside your supervisory area.")

        user = uow.users.find_by_id(am_user_id)
        approver_ident = user.username if user else am_user_id
        CorrectionService.reject_correction(uow, request_id, approved_by=approver_ident)
        return {"success": True, "message": "Branch reversal rejected by Area Manager."}

    @classmethod
    def confirm_branch_eod(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        closure_date: date,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Area Manager signs off on an individual branch's EOD reconciliation.
        Requires the Branch Manager to have closed the Master Cashbook first.
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned]
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Target branch is outside your assigned supervisory area.")

        user = uow.users.find_by_id(am_user_id)
        am_name = user.full_name or user.username if user else "Area Manager"
        date_str = closure_date.isoformat()

        # Verify Master Cashbook has been closed by BM first
        res_mc = uow.client.table("master_cashbook").select("status, closing_balance").eq("branch_id", branch_id).eq("date", date_str).execute()
        if not res_mc.data or str(res_mc.data[0].get("status") or "") not in ("Closed", "Verified"):
            raise ValueError("Branch Manager must close the Master Cashbook before Area Manager EOD confirmation.")
        mc_closing = float(res_mc.data[0].get("closing_balance") or 0.0)

        # Derive Account 1000 Vault cash & cash variance strictly by posting_date (unclamped)
        vault_cash = 0.0
        try:
            res_leg = uow.client.table("financial_ledger_entries") \
                .select("amount, side, financial_transactions!inner(posting_date)") \
                .eq("branch_id", branch_id) \
                .eq("account_code", "1000") \
                .lte("financial_transactions.posting_date", date_str) \
                .execute()
            leg_rows = res_leg.data or []
            deb = sum(float(r["amount"]) for r in leg_rows if r.get("side") == "Debit")
            crd = sum(float(r["amount"]) for r in leg_rows if r.get("side") == "Credit")
            vault_cash = round(deb - crd, 2)
        except Exception:
            pass

        cash_variance = round(mc_closing - vault_cash, 2)

        # Check existing notes to preserve BM note
        existing = uow.client.table("area_eod_confirmations").select("id, notes").eq("branch_id", branch_id).eq("closure_date", date_str).execute()
        prior_note = existing.data[0].get("notes") if existing.data else None
        final_notes = notes or (f"{prior_note} • Confirmed by AM {am_name}." if prior_note else f"Confirmed by AM {am_name} with Primary Vault Ledger balance of ₦{vault_cash:,.2f}.")

        # Upsert area_eod_confirmations
        resolved_area = cls.resolve_area_name(uow, am_user_id=am_user_id, branch_id=branch_id)
        payload = {
            "area_name": resolved_area,
            "branch_id": branch_id,
            "closure_date": date_str,
            "status": "BRANCH_CONFIRMED",
            "confirmed_by": am_name,
            "acct_1000_balance": vault_cash,
            "cash_variance": cash_variance,
            "notes": final_notes,
            "confirmed_at": datetime.now().isoformat()
        }

        if existing.data:
            rec_id = existing.data[0]["id"]
            uow.client.table("area_eod_confirmations").update(payload).eq("id", rec_id).execute()
        else:
            uow.client.table("area_eod_confirmations").insert(payload).execute()

        # Mark branch Master & CO cashbooks as Verified
        try:
            uow.client.table("master_cashbook").update({"status": "Verified"}).eq("branch_id", branch_id).eq("date", date_str).execute()
            uow.client.table("co_cashbooks").update({"status": "Verified"}).eq("branch_id", branch_id).eq("date", date_str).execute()
        except Exception:
            pass

        BusinessDateService.invalidate_operational_cache(branch_name_or_id=branch_id, target_date=closure_date)

        return {
            "success": True,
            "branch_id": branch_id,
            "closure_date": date_str,
            "status": "BRANCH_CONFIRMED",
            "confirmed_by": am_name,
            "vault_cash": vault_cash,
            "message": f"Branch EOD successfully confirmed for {date_str}."
        }

    @classmethod
    def reject_branch_eod(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        closure_date: date,
        reason: str
    ) -> Dict[str, Any]:
        """
        Area Manager returns/rejects a branch EOD submission with notes for BM correction
        and reopens both master_cashbook and co_cashbooks so corrections can be posted.
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned]
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Target branch is outside your assigned supervisory area.")

        if not reason or not reason.strip():
            raise ValueError("Supervisory notes/reason are required when returning branch EOD.")

        user = uow.users.find_by_id(am_user_id)
        am_name = user.full_name or user.username if user else "Area Manager"
        date_str = closure_date.isoformat()
        resolved_area = cls.resolve_area_name(uow, am_user_id=am_user_id, branch_id=branch_id)

        payload = {
            "area_name": resolved_area,
            "branch_id": branch_id,
            "closure_date": date_str,
            "status": "REJECTED",
            "confirmed_by": am_name,
            "notes": f"Returned by AM {am_name}: {reason.strip()}",
            "confirmed_at": datetime.now().isoformat()
        }

        existing = uow.client.table("area_eod_confirmations").select("id").eq("branch_id", branch_id).eq("closure_date", date_str).execute()
        if existing.data:
            rec_id = existing.data[0]["id"]
            uow.client.table("area_eod_confirmations").update(payload).eq("id", rec_id).execute()
        else:
            uow.client.table("area_eod_confirmations").insert(payload).execute()

        # Reopen Master & CO cashbooks so BM is never locked out from correcting returned EOD
        try:
            uow.client.table("master_cashbook").update({
                "status": "Open",
                "verified_by": None,
                "verified_at": None,
            }).eq("branch_id", branch_id).eq("date", date_str).execute()
            uow.client.table("co_cashbooks").update({"status": "COMPLETED"}).eq("branch_id", branch_id).eq("date", date_str).execute()
        except Exception:
            pass

        BusinessDateService.invalidate_operational_cache(branch_name_or_id=branch_id, target_date=closure_date)

        return {
            "success": True,
            "branch_id": branch_id,
            "closure_date": date_str,
            "status": "REJECTED",
            "returned_by": am_name,
            "message": f"Branch EOD returned to Branch Manager for correction."
        }

    @classmethod
    def confirm_area_closure(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        area_name: str,
        closure_date: date
    ) -> Dict[str, Any]:
        """
        Master closure sign-off: Area Manager locks daily operations for the entire Area once
        all assigned operational branches have been confirmed.
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        assigned_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        date_str = closure_date.isoformat()

        # Check that every assigned branch is BRANCH_CONFIRMED
        q_conf = uow.client.table("area_eod_confirmations").select("branch_id, status").in_("branch_id", assigned_bids).eq("closure_date", date_str).execute()
        confirmed_bids = [r["branch_id"] for r in (q_conf.data or []) if r.get("status") in ["BRANCH_CONFIRMED", "AREA_LOCKED"]]

        missing = set(assigned_bids) - set(confirmed_bids)
        if missing:
            raise ValueError(f"Cannot lock {area_name}: {len(missing)} branch(es) have not yet been confirmed by the Area Manager.")

        user = uow.users.find_by_id(am_user_id)
        am_name = user.full_name or user.username if user else "Area Manager"

        # Update all assigned branches to AREA_LOCKED
        uow.client.table("area_eod_confirmations").update({
            "status": "AREA_LOCKED",
            "confirmed_by": am_name,
            "notes": f"{area_name} Daily Operations Locked and Sealed by AM {am_name}."
        }).in_("branch_id", assigned_bids).eq("closure_date", date_str).execute()

        for bid in assigned_bids:
            BusinessDateService.invalidate_operational_cache(branch_name_or_id=bid, target_date=closure_date)

        return {
            "success": True,
            "area_name": area_name,
            "closure_date": date_str,
            "status": "AREA_LOCKED",
            "locked_branches_count": len(assigned_bids),
            "message": f"{area_name} daily operations successfully sealed and locked for {date_str}."
        }

    @classmethod
    def get_branch_handover_summary(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        target_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Returns the digital handover package for a branch (matching physical paper reports):
        Daily Collections Workbook, Master Cashbook Ledger, Monthly Executive Parity, and Officer Breakdown.
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = {b["branch_id"]: b["name"] for b in assigned}
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Branch is outside your assigned supervisory area.")

        bname = valid_bids[branch_id]
        if not target_date:
            target_date = BusinessDateService.get_business_date(uow, branch_id or bname)
        date_str = target_date.isoformat()

        # BM details
        bm_name = "Branch Manager"
        try:
            users = uow.users.find_by_branch_id(branch_id)
            bms = [u for u in users if u.role in ["BM", "Branch Manager"]]
            if bms:
                bm_name = bms[0].full_name or bms[0].username
        except Exception:
            pass

        # Check master cashbook closure
        mc_closed = False
        mc_diff = 0.0
        try:
            res_eod = uow.client.table("area_eod_confirmations").select("status, cash_variance").eq("branch_id", branch_id).eq("closure_date", date_str).execute()
            if res_eod.data:
                mc_closed = res_eod.data[0].get("status") in ["BRANCH_CONFIRMED", "AREA_LOCKED", "PENDING"]
                mc_diff = float(res_eod.data[0].get("cash_variance") or 0.0)
            else:
                res_mc = uow.client.table("master_cashbook").select("status, closing_balance").eq("branch_id", branch_id).eq("date", date_str).execute()
                if res_mc.data:
                    mc_closed = (res_mc.data[0].get("status") in ["Closed", "Verified"])
        except Exception:
            pass

        return {
            "branch_id": branch_id,
            "branch_name": bname,
            "bm_name": bm_name,
            "target_date": date_str,
            "is_cashbook_closed": mc_closed,
            "cash_variance": mc_diff,
            "available_reports": [
                {
                    "title": "Master Cashbook & Monthly Ledger",
                    "format": "Excel (.xlsx)",
                    "report_type": "master_cashbook_ledger",
                    "description": "45-column official financial cashbook showing vault inflows, outflows, and closing positions.",
                    "is_ready": mc_closed
                },
                {
                    "title": "Executive Parity & Trial Balance",
                    "format": "Excel (.xlsx)",
                    "report_type": "executive_parity",
                    "description": "Monthly receipts & payments, bank treasury reconciliation, and general ledger trial balance.",
                    "is_ready": True
                },
                {
                    "title": "Credit Officer Portfolio Breakdown",
                    "format": "Excel (.xlsx)",
                    "report_type": "officer_portfolio",
                    "description": "Individual officer collection efficiency, scheduled group lists, and PAR rankings.",
                    "is_ready": True
                }
            ]
        }

    @classmethod
    def get_branch_inspection_data(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        target_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Returns full supervisory drill-down details for an individual branch (equivalent to BM console).
        """
        assigned = cls.get_assigned_branches(uow, am_user_id)
        valid_bids = {b["branch_id"]: b["name"] for b in assigned}
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Branch is outside your assigned supervisory area.")

        bname = valid_bids[branch_id]
        if not target_date:
            target_date = BusinessDateService.get_business_date(uow, branch_id or bname)
        bm_data = DashboardService.get_bm_dashboard_data(uow, bname, branch_id=branch_id, target_date=target_date)

        # Convert officer DataFrame to list of dicts
        off_list = []
        off_df = bm_data.get("officer_collection_status")
        if isinstance(off_df, pd.DataFrame) and not off_df.empty:
            off_list = off_df.to_dict(orient="records")

        return {
            "branch_id": branch_id,
            "branch_name": bname,
            "business_date": target_date.isoformat(),
            "branch_summary": bm_data.get("branch_summary", {}),
            "branch_cash_position": bm_data.get("branch_cash_position", {}),
            "branch_closure": bm_data.get("branch_closure", {}),
            "officer_collection_status": off_list,
            "branch_alerts": bm_data.get("branch_alerts", [])
        }

    @classmethod
    def generate_area_excel_workbook(
        cls,
        uow: UnitOfWork,
        am_user_id: str,
        target_date: Optional[date] = None
    ) -> io.BytesIO:
        """
        Generates comprehensive multi-tab Excel workbook for Area 1:
        Sheet 1: Area Executive Summary
        Sheet 2: Branch Comparison Matrix
        Sheet 3: Officer Breakdown
        Sheet 4: PAR & Delinquency Tracking
        """
        if not target_date:
            target_date = date.today()

        reg = cls.get_regional_summary(uow, am_user_id, target_date)
        matrix = cls.get_branch_performance_matrix(uow, am_user_id, target_date)

        wb = Workbook()
        # Define styles
        header_fill = PatternFill(start_color="064E3B", end_color="064E3B", fill_type="solid")
        header_font = Font(name="Calibri", size=11, bold=True, color="FFFFFF")
        title_font = Font(name="Calibri", size=14, bold=True, color="064E3B")
        bold_font = Font(name="Calibri", size=11, bold=True)
        regular_font = Font(name="Calibri", size=11)
        thin_border = Border(
            left=Side(style='thin', color='E2E8F0'),
            right=Side(style='thin', color='E2E8F0'),
            top=Side(style='thin', color='E2E8F0'),
            bottom=Side(style='thin', color='E2E8F0')
        )

        # ----------------------------------------------------
        # Sheet 1: Area Executive Summary
        # ----------------------------------------------------
        ws1 = wb.active
        area_label = str(reg.get("area_name") or "Regional").strip()
        ws1.title = f"{area_label} Executive Summary"[:31]
        ws1.views.sheetView[0].showGridLines = True

        ws1.cell(row=1, column=1, value="ICARE MICROFINANCE — REGIONAL OPERATIONS REPORT").font = title_font
        ws1.cell(row=2, column=1, value=f"Area: {area_label} | Date: {reg['business_date']} | Supervised Branches: {', '.join(reg['assigned_branches'])}").font = bold_font

        kpi_rows = [
            ("Total Supervised Branches", reg["branches_count"]),
            ("Active Operational Branches", reg["open_branches_count"]),
            ("Active Borrowers Count", reg["active_clients"]),
            ("Active Credit Portfolio (₦)", f"₦{reg['active_credit']:,.2f}"),
            ("Total Active Savings (₦)", f"₦{reg['total_savings']:,.2f}"),
            ("Today's Expected Collection (₦)", f"₦{reg['today_expected']:,.2f}"),
            ("Today's Actual Collections (₦)", f"₦{reg['today_collected']:,.2f}"),
            ("Regional Collection Compliance (%)", f"{reg['compliance_pct']}%"),
            ("Physical Vault Cash Position (₦)", f"₦{reg['vault_cash_acct_1000']:,.2f}"),
            ("Regional Portfolio at Risk (PAR %)", reg["par"]),
            ("Overdue Arrears (₦)", f"₦{reg.get('overdue_amount', 0.0):,.2f}"),
            ("Overdue Recovered MTD (₦)", f"₦{reg.get('overdue_recovered', 0.0):,.2f}"),
            ("Overdue Recovery Rate (%)", f"{reg.get('recovery_rate_pct', 0.0)}%"),
            ("Clients with Defaulter Status", reg["defaulters_count"]),
        ]

        ws1.cell(row=4, column=1, value="Regional Metric").font = header_font
        ws1.cell(row=4, column=1).fill = header_fill
        ws1.cell(row=4, column=2, value="Current Value").font = header_font
        ws1.cell(row=4, column=2).fill = header_fill

        for idx, (k, v) in enumerate(kpi_rows, start=5):
            ws1.cell(row=idx, column=1, value=k).font = regular_font
            ws1.cell(row=idx, column=2, value=str(v)).font = bold_font
            ws1.cell(row=idx, column=1).border = thin_border
            ws1.cell(row=idx, column=2).border = thin_border

        # ----------------------------------------------------
        # Sheet 2: Branch Comparative Performance Matrix
        # ----------------------------------------------------
        ws2 = wb.create_sheet(title="Branch Performance Matrix")
        ws2.views.sheetView[0].showGridLines = True

        cols = [
            "Branch Name", "Branch Manager", "Expected Repayment (₦)", "Actual Collection (₦)",
            "Outstanding (₦)", "Compliance %", "Vault Cash Acct 1000 (₦)", "PAR %",
            "Overdue Arrears (₦)", "Overdue Recovered (₦)", "Recovery Rate (%)",
            "Defaulters", "Cash Variance (₦)", "EOD Status", "Operational Status"
        ]
        for col_idx, col_name in enumerate(cols, start=1):
            cell = ws2.cell(row=1, column=col_idx, value=col_name)
            cell.font = header_font
            cell.fill = header_fill

        for row_idx, b in enumerate(matrix, start=2):
            ws2.cell(row=row_idx, column=1, value=b["branch_name"]).font = bold_font
            ws2.cell(row=row_idx, column=2, value=b["bm_name"]).font = regular_font
            ws2.cell(row=row_idx, column=3, value=b["expected_collection"]).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=4, value=b["collected"]).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=5, value=b["outstanding_today"]).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=6, value=f"{b['compliance_pct']}%").font = regular_font
            ws2.cell(row=row_idx, column=7, value=b["vault_cash_acct_1000"]).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=8, value=b["par"]).font = regular_font
            ws2.cell(row=row_idx, column=9, value=b.get("overdue_amount", 0.0)).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=10, value=b.get("overdue_recovered", 0.0)).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=11, value=f"{b.get('recovery_rate_pct', 0.0)}%").font = regular_font
            ws2.cell(row=row_idx, column=12, value=b["defaulters_count"]).font = regular_font
            ws2.cell(row=row_idx, column=13, value=b["cash_variance"]).number_format = '#,##0.00'
            ws2.cell(row=row_idx, column=14, value=b["eod_status"]).font = bold_font
            ws2.cell(row=row_idx, column=15, value=b["operational_status"]).font = regular_font

            for c in range(1, 13):
                ws2.cell(row=row_idx, column=c).border = thin_border

        # Auto-adjust column widths
        for ws in [ws1, ws2]:
            for col in ws.columns:
                max_len = max(len(str(cell.value or '')) for cell in col)
                col_letter = get_column_letter(col[0].column)
                ws.column_dimensions[col_letter].width = max(max_len + 3, 14)

        output = io.BytesIO()
        wb.save(output)
        output.seek(0)
        return output
