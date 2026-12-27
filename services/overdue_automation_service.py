"""
services/overdue_automation_service.py
Unified Daily Overdue Automation & Failsafe Sweep Engine (BIA-SYS-OVERDUE-003).

Orchestrates per active operational branch:
1. ScheduleService.sync_overdue_and_defaulter_states (marks past-due Pending/Partial -> Overdue,
   escalates >= 3 missed installments to Defaulter, logs missed meetings to collection_performance,
   and detects open loans lacking loan_schedule rows without writing synthetic repayments rows).
2. OverdueReclassificationService.reclassify_branch_overdue_principal (moves net overdue delta
   between Performing Loans 1200 and Overdue Loans Receivable 1210, guarded by the negative-1200
   safety shield and Adjustment #4 idempotency checks; never touches physical cash 1000/105x).
3. Persists a single non-sensitive audit summary entry into public.audit_logs when dry_run=False.
"""
from __future__ import annotations

from datetime import date, datetime, timezone
import re
from typing import Any, Dict, List, Optional
import uuid

from config.roles import is_operational_branch_row
from interfaces.unit_of_work import UnitOfWork
from services.business_date_service import BusinessDateService
from services.overdue_reclassification_service import OverdueReclassificationService
from services.schedule_service import ScheduleService


class OverdueAutomationService:
    """Central idempotent overdue evaluation, missed-meeting logging, and GL reclassification runner."""

    SWEEP_AUDIT_ACTION = "OVERDUE_AUTOMATION_SWEEP"
    _TRIGGER_PREFIX_RE = re.compile(r"^\[([^\]]+)\]\s*(.*)$")

    @staticmethod
    def _is_valid_uuid(val: Optional[str]) -> bool:
        if not val:
            return False
        try:
            return uuid.UUID(str(val).strip()).int != 0
        except Exception:
            return False

    @classmethod
    def _resolve_target_branches(
        cls,
        uow: UnitOfWork,
        branch_id: Optional[str] = None,
    ) -> List[Dict[str, str]]:
        """Resolves active operational branches (or a single validated target branch)."""
        target_bid = str(branch_id).strip() if branch_id and str(branch_id).strip().upper() != "ALL" else None

        res = (
            uow.client.table("branches")
            .select("branch_id, name, code, is_active, is_operational")
            .execute()
        )
        raw_rows = getattr(res, "data", None) or []
        branches: List[Dict[str, str]] = []
        for row in raw_rows:
            if not isinstance(row, dict):
                continue
            b_id = str(row.get("branch_id") or "").strip()
            if not b_id:
                continue
            if row.get("is_active", True) is False:
                continue
            try:
                is_op = is_operational_branch_row(row)
            except Exception:
                b_name_low = str(row.get("name") or "").strip().lower()
                is_op = b_name_low not in {"head office", "headquarters", "headoffice"}
            if not is_op:
                continue
            branches.append({
                "branch_id": b_id,
                "name": str(row.get("name") or "Branch"),
                "code": str(row.get("code") or ""),
            })

        branches.sort(key=lambda b: b["name"].lower())

        if target_bid:
            matched = [b for b in branches if b["branch_id"] == target_bid]
            if not matched:
                raise ValueError(f"Operational branch '{target_bid}' not found or inactive.")
            return matched

        return branches

    @classmethod
    def run_daily_overdue_sweep(
        cls,
        uow: UnitOfWork,
        *,
        branch_id: Optional[str] = None,
        evaluation_date: Optional[Any] = None,
        posting_date: Optional[Any] = None,
        actor_id: Optional[str] = None,
        trigger_source: str = "MANUAL_ADMIN",
        dry_run: bool = False,
        include_gl_reclassification: bool = True,
    ) -> Dict[str, Any]:
        """Executes (or previews when dry_run=True) an idempotent overdue sweep across operational branches."""
        eval_date = ScheduleService._parse_date(evaluation_date) or BusinessDateService.get_nigeria_today()
        gl_post_date = ScheduleService._parse_date(posting_date) or eval_date
        target_branches = cls._resolve_target_branches(uow, branch_id=branch_id)
        scope_label = target_branches[0]["name"] if (branch_id and str(branch_id).strip().upper() != "ALL" and target_branches) else "ALL_BRANCHES"
        record_scope = target_branches[0]["branch_id"] if (branch_id and str(branch_id).strip().upper() != "ALL" and target_branches) else "ALL_BRANCHES"
        clean_trigger = str(trigger_source or "MANUAL_ADMIN").strip().upper()
        actor_uuid = str(actor_id).strip() if cls._is_valid_uuid(actor_id) else None

        branch_results: List[Dict[str, Any]] = []
        warnings: List[Dict[str, Any]] = []

        loans_evaluated = 0
        overdue_schedules_marked = 0
        new_defaulters_count = 0
        collection_performance_logged = 0
        loans_without_schedule_count = 0
        gl_reclassified_branches = 0
        gl_reclassified_net_delta = 0.0
        gl_warnings_count = 0

        for br in target_branches:
            bid = br["branch_id"]
            bname = br["name"]

            sync_res = ScheduleService.sync_overdue_and_defaulter_states(
                uow=uow,
                branch_id=bid,
                evaluation_date=eval_date,
                actor_id=actor_uuid,
                force=True,
                dry_run=dry_run,
                sync_collection_performance=True,
            )
            br_loans = int(sync_res.get("evaluated_count") or 0)
            br_marked = int(sync_res.get("overdue_schedules_marked") or 0)
            br_defs = int(sync_res.get("new_defaulters_count") or 0)
            br_cp = int(sync_res.get("collection_performance_logged") or 0)
            br_missing_sched_ids = list(sync_res.get("loans_without_schedule") or [])
            br_missing_sched = len(br_missing_sched_ids)

            loans_evaluated += br_loans
            overdue_schedules_marked += br_marked
            new_defaulters_count += br_defs
            collection_performance_logged += br_cp
            loans_without_schedule_count += br_missing_sched

            if br_missing_sched > 0:
                warnings.append({
                    "branch_id": bid,
                    "branch_name": bname,
                    "code": "missing_schedule",
                    "message": (
                        f"{bname}: {br_missing_sched} open loan(s) have no repayment schedule rows "
                        f"and need schedule verification."
                    ),
                })

            gl_res: Optional[Dict[str, Any]] = None
            if include_gl_reclassification:
                gl_res = OverdueReclassificationService.reclassify_branch_overdue_principal(
                    uow=uow,
                    branch_id=bid,
                    posting_date=gl_post_date,
                    actor_id=actor_uuid,
                    is_month_end_guard=True,
                    evaluation_date=eval_date,
                    dry_run=dry_run,
                    enforce_1200_headroom=True,
                )
                delta_val = float(gl_res.get("delta") or 0.0)
                if gl_res.get("posted") or gl_res.get("would_post"):
                    gl_reclassified_branches += 1
                    gl_reclassified_net_delta += delta_val
                elif gl_res.get("reason") == "insufficient_1200_headroom":
                    gl_warnings_count += 1
                    warn_msg = str(
                        gl_res.get("warning")
                        or "Skipped overdue ledger reclassification: performing loan balance requires opening cutover."
                    )
                    warnings.append({
                        "branch_id": bid,
                        "branch_name": bname,
                        "code": "insufficient_performing_balance",
                        "message": f"{bname}: {warn_msg}",
                    })

            branch_results.append({
                "branch_id": bid,
                "branch_name": bname,
                "evaluated_loans": br_loans,
                "overdue_schedules_marked": br_marked,
                "new_defaulters_count": br_defs,
                "collection_performance_logged": br_cp,
                "loans_without_schedule_count": br_missing_sched,
                "loans_without_schedule": br_missing_sched_ids,
                "gl_reclassification": gl_res,
            })

        gl_reclassified_net_delta = round(gl_reclassified_net_delta, 2)
        prefix = "Preview — " if dry_run else ""
        warning_suffix = f" ({len(warnings)} warning(s))" if warnings else ""
        message = (
            f"{prefix}Evaluated {loans_evaluated} open loan(s) across {len(target_branches)} branch(es): "
            f"{overdue_schedules_marked} overdue installment(s) {'to mark' if dry_run else 'marked'}, "
            f"{new_defaulters_count} new defaulter(s), "
            f"{collection_performance_logged} missed meeting(s) {'to log' if dry_run else 'logged'}, "
            f"₦{gl_reclassified_net_delta:,.2f} ledger reclassification{warning_suffix}."
        )

        audit_logged = False
        if not dry_run:
            try:
                uow.client.table("audit_logs").insert({
                    "id": str(uuid.uuid4()),
                    "user_id": actor_uuid,
                    "action": cls.SWEEP_AUDIT_ACTION,
                    "table_name": "loan_schedule",
                    "record_id": record_scope,
                    "description": f"[{clean_trigger}] {message}",
                    "created_at": datetime.now(timezone.utc).isoformat(),
                }).execute()
                audit_logged = True
            except Exception:
                audit_logged = False

        return {
            "success": True,
            "dry_run": dry_run,
            "trigger_source": clean_trigger,
            "scope": scope_label,
            "evaluation_date": eval_date.isoformat(),
            "posting_date": gl_post_date.isoformat(),
            "branches_evaluated": len(target_branches),
            "loans_evaluated": loans_evaluated,
            "overdue_schedules_marked": overdue_schedules_marked,
            "new_defaulters_count": new_defaulters_count,
            "collection_performance_logged": collection_performance_logged,
            "loans_without_schedule_count": loans_without_schedule_count,
            "gl_reclassified_branches": gl_reclassified_branches,
            "gl_reclassified_net_delta": gl_reclassified_net_delta,
            "gl_warnings_count": gl_warnings_count,
            "warnings": warnings,
            "branches": branch_results,
            "audit_logged": audit_logged,
            "message": message,
        }

    @classmethod
    def get_recent_sweep_runs(cls, uow: UnitOfWork, limit: int = 10) -> List[Dict[str, Any]]:
        """Reads recent overdue automation sweep audit logs. Returns [] when empty or unavailable."""
        if not uow or not getattr(uow, "client", None):
            return []
        try:
            res = (
                uow.client.table("audit_logs")
                .select("id, user_id, record_id, description, created_at")
                .eq("action", cls.SWEEP_AUDIT_ACTION)
                .order("created_at", desc=True)
                .limit(int(limit))
                .execute()
            )
            rows = getattr(res, "data", None) or []
            items: List[Dict[str, Any]] = []
            for r in rows:
                if not isinstance(r, dict):
                    continue
                desc = str(r.get("description") or "")
                trigger_src = "MANUAL_ADMIN"
                summary = desc
                m = cls._TRIGGER_PREFIX_RE.match(desc)
                if m:
                    trigger_src = m.group(1).strip()
                    summary = m.group(2).strip()
                items.append({
                    "id": str(r.get("id") or ""),
                    "ran_at": str(r.get("created_at") or ""),
                    "trigger_source": trigger_src,
                    "scope": str(r.get("record_id") or "ALL_BRANCHES"),
                    "summary": summary,
                    "user_id": r.get("user_id"),
                })
            return items
        except Exception:
            return []
