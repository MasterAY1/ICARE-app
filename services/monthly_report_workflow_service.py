"""
MonthlyReportWorkflowService — Phase 8.9 Three-Tier Month-End Financial Report Workflow.
Governs multi-tier sign-offs:
Tier 1: Branch Manager (BM) Verification & Submission
Tier 2: Area Manager (AM) Supervisory Endorsement & Regional Package Seal
Tier 3: Executive Admin Institutional Archival & Period Lock
Enforces Account 1000 vault cash invariants (Rule 1) and ledger immutability (Rule 4).
"""
from typing import Dict, Any, List, Optional
from datetime import datetime, date, timedelta
import uuid
from interfaces.unit_of_work import UnitOfWork
from services.report_service import ReportService
from services.area_manager_service import AreaManagerService


class MonthlyReportWorkflowService:
    ADMIN_SIGNED_STATUSES = ("AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED")

    @staticmethod
    def _card_val(cards: Any, key: str, default: Any = 0.0) -> Any:
        if cards is None:
            return default
        if isinstance(cards, dict):
            val = cards.get(key, default)
            return default if val is None else val
        val = getattr(cards, key, default)
        return default if val is None else val

    @staticmethod
    def _resolve_vault_cash_acct_1000(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
        cards: Any = None,
    ) -> float:
        explicit = MonthlyReportWorkflowService._card_val(cards, "vault_cash_acct_1000", None)
        if explicit is not None:
            return float(explicit)
        try:
            import calendar
            from utils.db_pagination import fetch_all_paginated
            _, last_day = calendar.monthrange(year, month)
            end_str = f"{year:04d}-{month:02d}-{last_day:02d}"
            q = (
                uow.client.table("financial_ledger_entries")
                .select("side, amount, financial_transactions!inner(posting_date)")
                .eq("account_code", "1000")
                .eq("branch_id", branch_id)
                .lte("financial_transactions.posting_date", end_str)
            )
            entries = fetch_all_paginated(q)
            debits = sum(float(e.get("amount") or 0.0) for e in entries if e.get("side") == "Debit")
            credits = sum(float(e.get("amount") or 0.0) for e in entries if e.get("side") == "Credit")
            return round(max(0.0, debits - credits), 2)
        except Exception:
            return 0.0

    @staticmethod
    def _get_supervised_branches_for_user(uow: UnitOfWork, user_id: str) -> List[Dict[str, Any]]:
        from services.rbac_scope_service import RBACScopeService
        user = uow.users.find_by_id(user_id)
        norm_role = RBACScopeService.normalize_role_or_none(user.role if user else None)
        if norm_role in ("Admin", "Director", "Auditor", "Account Manager"):
            from config.roles import is_operational_branch_row
            res = uow.client.table("branches").select("branch_id, name, code, is_operational").execute()
            return [
                b for b in (res.data or [])
                if b.get("branch_id") and is_operational_branch_row(b)
            ]
        return AreaManagerService.get_assigned_branches(uow, user_id)

    @staticmethod
    def _month_window(year: int, month: int) -> tuple[date, date, date]:
        from services.schedule_service import ScheduleService
        m_start = date(year, month, 1)
        m_end = ScheduleService.month_end_date(m_start)
        eval_d = min(m_end, ScheduleService._get_wat_today())
        return m_start, m_end, eval_d

    @staticmethod
    def get_submission_status(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int
    ) -> Dict[str, Any]:
        """
        Retrieves the month-end submission state and certified snapshot for a branch.
        If no submission has been made, returns DRAFT with live preview metrics.
        Enriches dynamically with live Option A PAR%, overdue arrears, and monthly overdue recoveries.
        """
        m_start, m_end, eval_d = MonthlyReportWorkflowService._month_window(year, month)
        ov_metrics = {
            "overdue_amount": 0.0,
            "par_pct": 0.0,
            "overdue_recovered": 0.0,
            "recovery_count": 0,
            "recovery_rate_pct": 0.0,
            "defaulters_count": 0,
        }
        try:
            from services.overdue_metrics_service import OverdueMetricsService
            snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_id=branch_id,
                evaluation_date=eval_d,
                recovery_start_date=m_start,
                recovery_end_date=m_end,
            )
            ov_metrics = {
                "overdue_amount": float(snap.get("total_overdue_amount") or 0.0),
                "par_pct": float(snap.get("par_pct") or 0.0),
                "overdue_recovered": float(snap.get("total_overdue_recovered") or 0.0),
                "recovery_count": int(snap.get("recovery_events_count") or 0),
                "recovery_rate_pct": float(snap.get("recovery_rate_pct") or 0.0),
                "defaulters_count": int(snap.get("defaulters_count") or 0),
            }
        except Exception:
            pass

        res = uow.client.table("monthly_report_submissions") \
            .select("*") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        if res.data:
            rec = res.data[0]
            resolved_area = rec.get("area_name") or AreaManagerService.resolve_area_name(uow, branch_id=branch_id)
            return {
                "id": rec["id"],
                "branch_id": rec["branch_id"],
                "area_name": resolved_area,
                "year": rec["year"],
                "month": rec["month"],
                "status": rec["status"],
                "disbursed_principal": float(rec.get("disbursed_principal") or 0.0),
                "upfront_fees": float(rec.get("upfront_fees") or 0.0),
                "net_active_credit": float(rec.get("net_active_credit") or 0.0),
                "collections": float(rec.get("collections") or 0.0),
                "closing_credit": float(rec.get("closing_credit") or 0.0),
                "closing_savings": float(rec.get("closing_savings") or 0.0),
                "vault_cash_acct_1000": float(rec.get("vault_cash_acct_1000") or 0.0),
                "bank_deposits_acct_1050": float(rec.get("bank_deposits_acct_1050") or 0.0),
                "is_gl_balanced": bool(rec.get("is_gl_balanced", False)),
                "gl_variance": float(rec.get("gl_variance") or 0.0),
                "bm_name": rec.get("bm_name"),
                "bm_notes": rec.get("bm_notes"),
                "bm_submitted_at": rec.get("bm_submitted_at"),
                "am_name": rec.get("am_name"),
                "am_notes": rec.get("am_notes"),
                "am_endorsed_at": rec.get("am_endorsed_at"),
                "am_query_notes": rec.get("am_query_notes"),
                "admin_name": rec.get("admin_name"),
                "admin_notes": rec.get("admin_notes"),
                "admin_locked_at": rec.get("admin_locked_at"),
                **ov_metrics,
            }

        # Otherwise compute live preview metrics
        live_matrix = ReportService.get_monthly_parity_matrix(uow, branch_id=branch_id, year=year, month=month)
        cards = live_matrix.get("summary_cards")
        cv = MonthlyReportWorkflowService._card_val
        vault_cash = MonthlyReportWorkflowService._resolve_vault_cash_acct_1000(uow, branch_id, year, month, cards)

        return {
            "id": None,
            "branch_id": branch_id,
            "area_name": AreaManagerService.resolve_area_name(uow, branch_id=branch_id),
            "year": year,
            "month": month,
            "status": "DRAFT",
            "disbursed_principal": float(cv(cards, "disbursed_principal", 0.0)),
            "upfront_fees": float(cv(cards, "upfront_fees", 0.0)),
            "net_active_credit": float(cv(cards, "net_active_credit", 0.0)),
            "collections": float(cv(cards, "collections", 0.0)),
            "closing_credit": float(cv(cards, "closing_credit", 0.0)),
            "closing_savings": float(cv(cards, "closing_savings", 0.0)),
            "vault_cash_acct_1000": vault_cash,
            "bank_deposits_acct_1050": float(cv(cards, "bank_deposits", 0.0)),
            "is_gl_balanced": bool(cv(cards, "is_gl_balanced", False)),
            "gl_variance": float(cv(cards, "gl_diff", 0.0)),
            "bm_name": None,
            "bm_notes": None,
            "bm_submitted_at": None,
            "am_name": None,
            "am_notes": None,
            "am_endorsed_at": None,
            "am_query_notes": None,
            "admin_name": None,
            "admin_notes": None,
            "admin_locked_at": None,
            **ov_metrics,
        }

    @staticmethod
    def submit_by_bm(
        uow: UnitOfWork,
        bm_user_id: str,
        branch_id: str,
        year: int,
        month: int,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Tier 1: Branch Manager verifies and submits the monthly report to the Area Manager.
        Takes an immutable financial snapshot of Account 1000, Trial Balance, and Portfolios.
        """
        # 1. Fetch user identity
        user = uow.users.find_by_id(bm_user_id)
        bm_name = user.full_name or user.username if user else "Branch Manager"

        # 2. Check current status
        existing = uow.client.table("monthly_report_submissions") \
            .select("id, status") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        if existing.data:
            curr_status = existing.data[0].get("status")
            if curr_status in ["AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED"]:
                raise ValueError(f"Cannot submit: Month {year}-{month:02d} is already {curr_status} and locked.")

        # 2.5 Idempotent Month-End Overdue GL Reclassification (guarded against already-closed EOD or subsequent 1210 recoveries)
        try:
            from services.overdue_reclassification_service import OverdueReclassificationService
            _, m_end_date, _ = MonthlyReportWorkflowService._month_window(year, month)
            OverdueReclassificationService.reclassify_branch_overdue_principal(
                uow=uow,
                branch_id=branch_id,
                posting_date=m_end_date,
                actor_id=bm_user_id,
                is_month_end_guard=True,
                evaluation_date=m_end_date + timedelta(days=1),
            )
        except Exception:
            pass

        # 3. Compute live financial snapshot
        matrix = ReportService.get_monthly_parity_matrix(uow, branch_id=branch_id, year=year, month=month)
        cards = matrix.get("summary_cards")
        cv = MonthlyReportWorkflowService._card_val
        vault_cash = MonthlyReportWorkflowService._resolve_vault_cash_acct_1000(uow, branch_id, year, month, cards)

        # Get branch details
        res_b = uow.client.table("branches").select("name").eq("branch_id", branch_id).execute()
        branch_name = res_b.data[0]["name"] if res_b.data else "Branch"

        now_str = datetime.now().isoformat()
        resolved_area = AreaManagerService.resolve_area_name(uow, branch_id=branch_id)
        payload = {
            "branch_id": branch_id,
            "area_name": resolved_area,
            "year": year,
            "month": month,
            "status": "BM_SUBMITTED",
            "disbursed_principal": float(cv(cards, "disbursed_principal", 0.0)),
            "upfront_fees": float(cv(cards, "upfront_fees", 0.0)),
            "net_active_credit": float(cv(cards, "net_active_credit", 0.0)),
            "collections": float(cv(cards, "collections", 0.0)),
            "closing_credit": float(cv(cards, "closing_credit", 0.0)),
            "closing_savings": float(cv(cards, "closing_savings", 0.0)),
            "vault_cash_acct_1000": vault_cash,
            "bank_deposits_acct_1050": float(cv(cards, "bank_deposits", 0.0)),
            "is_gl_balanced": bool(cv(cards, "is_gl_balanced", False)),
            "gl_variance": float(cv(cards, "gl_diff", 0.0)),
            "bm_user_id": bm_user_id,
            "bm_name": bm_name,
            "bm_notes": notes or f"Verified and submitted by BM {bm_name} on {date.today().isoformat()}.",
            "bm_submitted_at": now_str,
            "updated_at": now_str,
        }

        if existing.data:
            rec_id = existing.data[0]["id"]
            uow.client.table("monthly_report_submissions").update(payload).eq("id", rec_id).execute()
        else:
            payload["created_at"] = now_str
            uow.client.table("monthly_report_submissions").insert(payload).execute()

        return {
            "success": True,
            "branch_id": branch_id,
            "branch_name": branch_name,
            "year": year,
            "month": month,
            "status": "BM_SUBMITTED",
            "message": f"Monthly report for {branch_name} ({year}-{month:02d}) successfully submitted to Area Manager."
        }

    @staticmethod
    def endorse_by_am(
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        year: int,
        month: int,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Tier 2: Area Manager reviews and endorses the branch's monthly report.
        """
        # Validate supervisory access
        assigned = MonthlyReportWorkflowService._get_supervised_branches_for_user(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Branch is outside your assigned supervisory area.")

        user = uow.users.find_by_id(am_user_id)
        am_name = user.full_name or user.username if user else "Area Manager"

        existing = uow.client.table("monthly_report_submissions") \
            .select("id, status") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        if not existing.data:
            raise ValueError("Cannot endorse: Branch Manager has not yet submitted month-end reports.")

        curr_status = existing.data[0].get("status")
        if curr_status not in ["BM_SUBMITTED", "RETURNED_FOR_CORRECTION"]:
            raise ValueError(f"Cannot endorse: Report status is currently {curr_status}.")

        now_str = datetime.now().isoformat()
        uow.client.table("monthly_report_submissions").update({
            "status": "AM_VERIFIED",
            "am_user_id": am_user_id,
            "am_name": am_name,
            "am_notes": notes or f"Endorsed by AM {am_name} with verified Trial Balance & Vault Cash.",
            "am_endorsed_at": now_str,
            "am_query_notes": None,
            "updated_at": now_str,
        }).eq("id", existing.data[0]["id"]).execute()

        res_b = uow.client.table("branches").select("name").eq("branch_id", branch_id).execute()
        b_name = res_b.data[0]["name"] if res_b.data else "Branch"

        return {
            "success": True,
            "branch_id": branch_id,
            "branch_name": b_name,
            "year": year,
            "month": month,
            "status": "AM_VERIFIED",
            "message": f"Monthly report for {b_name} successfully endorsed by Area Manager."
        }

    @staticmethod
    def return_by_am(
        uow: UnitOfWork,
        am_user_id: str,
        branch_id: str,
        year: int,
        month: int,
        query_notes: str
    ) -> Dict[str, Any]:
        """
        Area Manager returns report to Branch Manager with audit query notes.
        """
        assigned = MonthlyReportWorkflowService._get_supervised_branches_for_user(uow, am_user_id)
        valid_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if branch_id not in valid_bids:
            raise ValueError("Forbidden: Branch is outside your assigned supervisory area.")

        existing = uow.client.table("monthly_report_submissions") \
            .select("id, status") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        if not existing.data:
            raise ValueError("Cannot return: Branch Manager has not submitted month-end reports.")

        now_str = datetime.now().isoformat()
        uow.client.table("monthly_report_submissions").update({
            "status": "RETURNED_FOR_CORRECTION",
            "am_query_notes": query_notes,
            "updated_at": now_str,
        }).eq("id", existing.data[0]["id"]).execute()

        return {
            "success": True,
            "branch_id": branch_id,
            "year": year,
            "month": month,
            "status": "RETURNED_FOR_CORRECTION",
            "message": "Report returned to Branch Manager with audit query notes."
        }

    @staticmethod
    def seal_area_monthly_package(
        uow: UnitOfWork,
        am_user_id: str,
        area_name: str,
        year: int,
        month: int,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Area Manager seals the entire regional month-end package once all assigned branches are AM_VERIFIED.
        """
        assigned = MonthlyReportWorkflowService._get_supervised_branches_for_user(uow, am_user_id)
        assigned_bids = [b["branch_id"] for b in assigned if b.get("branch_id")]
        if not assigned_bids:
            raise ValueError("No branches assigned to your supervisory area.")

        # Check all branches
        q = uow.client.table("monthly_report_submissions") \
            .select("branch_id, status") \
            .in_("branch_id", assigned_bids) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        verified_bids = [r["branch_id"] for r in (q.data or []) if r.get("status") in ["AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED"]]
        missing = set(assigned_bids) - set(verified_bids)
        if missing:
            raise ValueError(f"Cannot seal {area_name}: {len(missing)} branch(es) have not yet been endorsed by the Area Manager.")

        user = uow.users.find_by_id(am_user_id)
        am_name = user.full_name or user.username if user else "Area Manager"
        now_str = datetime.now().isoformat()

        uow.client.table("monthly_report_submissions").update({
            "status": "AREA_SEALED",
            "am_notes": notes or f"Regional month-end package sealed by AM {am_name} on {date.today().isoformat()}.",
            "updated_at": now_str,
        }).in_("branch_id", assigned_bids).eq("year", year).eq("month", month).execute()

        return {
            "success": True,
            "area_name": area_name,
            "year": year,
            "month": month,
            "status": "AREA_SEALED",
            "sealed_branches_count": len(assigned_bids),
            "message": f"{area_name} monthly report package sealed and forwarded to Executive Admin."
        }

    @staticmethod
    def seal_area_by_am(
        uow: UnitOfWork,
        am_user_id: str,
        area_name: str,
        year: int,
        month: int,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        return MonthlyReportWorkflowService.seal_area_monthly_package(
            uow,
            am_user_id=am_user_id,
            area_name=area_name,
            year=year,
            month=month,
            notes=notes,
        )

    @staticmethod
    def lock_by_admin(
        uow: UnitOfWork,
        admin_user_id: str,
        branch_id: str,
        year: int,
        month: int,
        notes: Optional[str] = None
    ) -> Dict[str, Any]:
        """
        Tier 3: Executive Admin locks and archives the monthly report into the permanent institutional archive.
        Requires prior Area Manager review and signature (AM_VERIFIED or AREA_SEALED).
        """
        user = uow.users.find_by_id(admin_user_id)
        admin_name = user.full_name or user.username if user else "Administrator"

        existing = uow.client.table("monthly_report_submissions") \
            .select("id, status") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        if not existing.data:
            raise ValueError("Report record does not exist.")

        curr_status = existing.data[0].get("status")
        if curr_status not in MonthlyReportWorkflowService.ADMIN_SIGNED_STATUSES:
            raise ValueError("Cannot lock: Report must be reviewed and signed by the Area Manager first.")

        now_str = datetime.now().isoformat()
        uow.client.table("monthly_report_submissions").update({
            "status": "ADMIN_LOCKED",
            "admin_user_id": admin_user_id,
            "admin_name": admin_name,
            "admin_notes": notes or f"Archived and locked by {admin_name} on {date.today().isoformat()}.",
            "admin_locked_at": now_str,
            "updated_at": now_str,
        }).eq("id", existing.data[0]["id"]).execute()

        return {
            "success": True,
            "branch_id": branch_id,
            "year": year,
            "month": month,
            "status": "ADMIN_LOCKED",
            "message": "Report permanently locked and archived in institutional records."
        }

    @staticmethod
    def reopen_by_super_admin(
        uow: UnitOfWork,
        submission_id: str,
        admin_user_id: str,
        admin_username: str,
        reason: str,
    ) -> Dict[str, Any]:
        """
        Super Admin audited override: reopens a locked or endorsed monthly report back to
        RETURNED_FOR_CORRECTION so authorized branch/area adjustments can proceed.
        """
        clean_reason = (reason or "").strip()
        if len(clean_reason) < 10:
            raise ValueError("A detailed justification (at least 10 characters) is required to reopen a monthly report.")

        res = uow.client.table("monthly_report_submissions").select("*").eq("id", submission_id).limit(1).execute()
        if not getattr(res, "data", None):
            raise ValueError("Monthly report submission not found.")

        row = res.data[0]
        prev_status = str(row.get("status") or "").strip()
        allowed_from = {"ADMIN_LOCKED", "AREA_SEALED", "AM_VERIFIED", "BM_SUBMITTED"}
        if prev_status not in allowed_from:
            raise ValueError(f"Monthly report in status '{prev_status}' cannot be reopened.")

        now_iso = datetime.now().isoformat()
        prior_notes = str(row.get("admin_notes") or "").strip()
        note_line = f"[Reopened by {admin_username} on {date.today().isoformat()}: {clean_reason}]"
        merged_notes = f"{prior_notes}\n{note_line}".strip() if prior_notes else note_line

        uow.client.table("monthly_report_submissions").update({
            "status": "RETURNED_FOR_CORRECTION",
            "admin_locked_at": None,
            "admin_user_id": admin_user_id if admin_user_id else row.get("admin_user_id"),
            "admin_name": admin_username,
            "admin_notes": merged_notes,
            "am_query_notes": clean_reason,
            "updated_at": now_iso,
        }).eq("id", submission_id).execute()

        try:
            uow.client.table("audit_logs").insert({
                "id": str(uuid.uuid4()),
                "user_id": admin_user_id if admin_user_id and len(str(admin_user_id)) == 36 else None,
                "action": "SUPERADMIN_MONTHLY_REPORT_REOPEN",
                "description": f"[System Control · {admin_username}] Reopened monthly report {submission_id} ({prev_status} -> RETURNED_FOR_CORRECTION): {clean_reason}",
                "table_name": "monthly_report_submissions",
                "record_id": submission_id,
            }).execute()
        except Exception:
            pass

        return {
            "success": True,
            "submission_id": submission_id,
            "branch_id": row.get("branch_id"),
            "year": row.get("year"),
            "month": row.get("month"),
            "previous_status": prev_status,
            "status": "RETURNED_FOR_CORRECTION",
            "message": f"Monthly report reopened from {prev_status} to RETURNED_FOR_CORRECTION.",
        }

    @staticmethod
    def _build_submission_item(
        bid: str,
        bname: str,
        year: int,
        month: int,
        sub: Optional[Dict[str, Any]],
    ) -> Dict[str, Any]:
        if sub:
            return {
                "branch_id": bid,
                "branch_name": bname,
                "area_name": sub.get("area_name"),
                "year": year,
                "month": month,
                "status": sub.get("status", "DRAFT"),
                "disbursed_principal": float(sub.get("disbursed_principal") or 0.0),
                "upfront_fees": float(sub.get("upfront_fees") or 0.0),
                "net_active_credit": float(sub.get("net_active_credit") or 0.0),
                "collections": float(sub.get("collections") or 0.0),
                "closing_credit": float(sub.get("closing_credit") or 0.0),
                "closing_savings": float(sub.get("closing_savings") or 0.0),
                "vault_cash": float(sub.get("vault_cash_acct_1000") or 0.0),
                "bank_deposits": float(sub.get("bank_deposits_acct_1050") or 0.0),
                "is_gl_balanced": bool(sub.get("is_gl_balanced", False)),
                "gl_variance": float(sub.get("gl_variance") or 0.0),
                "bm_name": sub.get("bm_name") or "Branch Manager",
                "bm_notes": sub.get("bm_notes"),
                "submitted_at": sub.get("bm_submitted_at"),
                "am_name": sub.get("am_name"),
                "am_notes": sub.get("am_notes"),
                "am_endorsed_at": sub.get("am_endorsed_at"),
                "am_query_notes": sub.get("am_query_notes"),
                "admin_name": sub.get("admin_name"),
                "admin_notes": sub.get("admin_notes"),
                "admin_locked_at": sub.get("admin_locked_at"),
            }
        return {
            "branch_id": bid,
            "branch_name": bname,
            "area_name": None,
            "year": year,
            "month": month,
            "status": "DRAFT",
            "disbursed_principal": 0.0,
            "upfront_fees": 0.0,
            "net_active_credit": 0.0,
            "collections": 0.0,
            "closing_credit": 0.0,
            "closing_savings": 0.0,
            "vault_cash": 0.0,
            "bank_deposits": 0.0,
            "is_gl_balanced": False,
            "gl_variance": 0.0,
            "bm_name": "Branch Manager",
            "bm_notes": None,
            "submitted_at": None,
            "am_name": None,
            "am_notes": None,
            "am_endorsed_at": None,
            "am_query_notes": None,
            "admin_name": None,
            "admin_notes": None,
            "admin_locked_at": None,
        }

    @staticmethod
    def get_pending_am_submissions(
        uow: UnitOfWork,
        am_user_id: str,
        year: int,
        month: int,
        only_am_signed: bool = False,
    ) -> List[Dict[str, Any]]:
        """
        Fetches supervised/operational branches and their monthly report submission status.
        For unsubmitted DRAFT branches, enriches live financial preview figures so HO/AM
        views always show current operational numbers across all branches.
        """
        assigned = MonthlyReportWorkflowService._get_supervised_branches_for_user(uow, am_user_id)
        assigned_map = {b["branch_id"]: b["name"] for b in assigned if b.get("branch_id")}
        bids = list(assigned_map.keys())

        if not bids:
            return []

        q = uow.client.table("monthly_report_submissions") \
            .select("*") \
            .in_("branch_id", bids) \
            .eq("year", year) \
            .eq("month", month) \
            .execute()

        sub_map = {r["branch_id"]: r for r in (q.data or [])}

        # Batch live branch metrics via InstitutionPerformanceService so DRAFT branches reflect live totals without N+1 latency
        live_by_branch: Dict[str, Dict[str, Any]] = {}
        try:
            from services.institution_performance_service import InstitutionPerformanceService
            b_perf = InstitutionPerformanceService.get_branch_performance_rankings(
                uow, year=year, month=month, period="month"
            )
            for row in (b_perf.get("rankings") or []):
                rbid = str(row.get("branch_id") or "")
                if rbid:
                    live_by_branch[rbid] = row
        except Exception:
            live_by_branch = {}

        ov_by_branch: Dict[str, Dict[str, Any]] = {}
        try:
            from services.overdue_metrics_service import OverdueMetricsService
            m_start, m_end, eval_d = MonthlyReportWorkflowService._month_window(year, month)
            snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
                uow,
                branch_ids=bids,
                evaluation_date=eval_d,
                recovery_start_date=m_start,
                recovery_end_date=m_end,
            )
            ov_by_branch = snap.get("by_branch") or {}
        except Exception:
            ov_by_branch = {}

        results = []
        for bid, bname in assigned_map.items():
            sub = sub_map.get(bid)
            if only_am_signed:
                if not sub or sub.get("status") not in MonthlyReportWorkflowService.ADMIN_SIGNED_STATUSES:
                    continue
            item = MonthlyReportWorkflowService._build_submission_item(bid, bname, year, month, sub)
            if not sub:
                b_live = live_by_branch.get(bid, {})
                if b_live:
                    item["area_name"] = b_live.get("area_name")
                    item["bm_name"] = b_live.get("bm_name") or "Branch Manager"
                    item["disbursed_principal"] = float(b_live.get("disb_principal") or 0.0)
                    item["net_active_credit"] = float(b_live.get("active_credit_book") or 0.0)
                    item["collections"] = float(b_live.get("collected_amount") or 0.0)
                    item["closing_credit"] = float(b_live.get("open_remaining_balance") or 0.0)
                    item["closing_savings"] = float(b_live.get("net_savings_balance") or 0.0)
                    item["vault_cash"] = float(b_live.get("vault_cash") or 0.0)
                    item["bank_deposits"] = float(b_live.get("bank_cash") or 0.0)
                    item["gl_variance"] = float(b_live.get("cash_variance") or 0.0)
                    item["is_gl_balanced"] = abs(item["gl_variance"]) < 0.01
            b_ov = ov_by_branch.get(bid, {})
            item["overdue_amount"] = float(b_ov.get("overdue_amount") or 0.0)
            item["par_pct"] = float(b_ov.get("par_pct") or 0.0)
            item["overdue_recovered"] = float(b_ov.get("overdue_recovered") or 0.0)
            item["recovery_count"] = int(b_ov.get("recovery_events_count") or 0)
            item["recovery_rate_pct"] = float(b_ov.get("recovery_rate_pct") or 0.0)
            item["defaulters_count"] = int(b_ov.get("defaulters_count") or 0)
            results.append(item)

        priority = {"ADMIN_LOCKED": 0, "AREA_SEALED": 1, "AM_VERIFIED": 2, "BM_SUBMITTED": 3, "RETURNED_FOR_CORRECTION": 4, "DRAFT": 5}
        results.sort(key=lambda r: (priority.get(r["status"], 9), r["branch_name"].lower()))
        return results

    @staticmethod
    def get_admin_signed_submissions(
        uow: UnitOfWork,
        admin_user_id: str,
        year: int,
        month: int,
    ) -> List[Dict[str, Any]]:
        """
        Head Office control view: returns ALL operational branch monthly reports (signed & live DRAFT)
        so Head Office has full visibility and reporting authority across every branch.
        """
        return MonthlyReportWorkflowService.get_pending_am_submissions(
            uow=uow,
            am_user_id=admin_user_id,
            year=year,
            month=month,
            only_am_signed=False,
        )

    @staticmethod
    def get_admin_signed_branch_ids(
        uow: UnitOfWork,
        year: int,
        month: int,
    ) -> List[str]:
        """Returns branch_ids that have AM-signed/reviewed submissions for (year, month)."""
        q = uow.client.table("monthly_report_submissions") \
            .select("branch_id, status") \
            .eq("year", year) \
            .eq("month", month) \
            .in_("status", list(MonthlyReportWorkflowService.ADMIN_SIGNED_STATUSES)) \
            .execute()
        return [r["branch_id"] for r in (q.data or []) if r.get("branch_id")]

    @staticmethod
    def is_branch_am_signed(
        uow: UnitOfWork,
        branch_id: str,
        year: int,
        month: int,
    ) -> bool:
        """Returns True iff (branch_id, year, month) has been signed/endorsed by an AM."""
        q = uow.client.table("monthly_report_submissions") \
            .select("status") \
            .eq("branch_id", branch_id) \
            .eq("year", year) \
            .eq("month", month) \
            .limit(1) \
            .execute()
        if not q.data:
            return False
        return q.data[0].get("status") in MonthlyReportWorkflowService.ADMIN_SIGNED_STATUSES
