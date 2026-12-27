"""
services/overdue_reclassification_service.py
Controlled GL Reclassification Engine for Performing Loans (1200) vs Overdue Loans Receivable (1210).

Governance: BIA-PHASE27-LEDGER-SOT (Phase 3 + Mandatory Adjustment #4).
- NEVER called from GET endpoints or maybe_sync_overdue_states.
- Triggered strictly inside controlled EOD Close (business_date_service.py)
  and Month-End Close submission (monthly_report_workflow_service.py with is_month_end_guard=True).
- NEVER touches physical cash accounts (1000 / 1050 / 1051 / 1052).
- Ensures 1200 + 1210 always equals exact active outstanding principal with zero double-counting.
"""
from datetime import date, datetime
from decimal import Decimal
from typing import Any, Dict, List, Optional, Tuple
import uuid

from database.query_utils import fetch_all_paginated
from domain.entities.event_store import DomainEvent
from interfaces.unit_of_work import UnitOfWork
from services.coa_catalog import OVERDUE_LOAN_ACCOUNT, PERFORMING_LOAN_ACCOUNT
from services.posting_engine import FinancialPostingEngine
from services.schedule_service import ScheduleService


class OverdueReclassificationService:
    """Manages idempotent GL net-delta reclassifications between 1200 and 1210."""

    @staticmethod
    def _coerce_date(val: Any) -> date:
        if isinstance(val, datetime):
            return val.date()
        if isinstance(val, date):
            return val
        return date.fromisoformat(str(val)[:10])

    @staticmethod
    def get_current_gl_1210_balance(
        uow: UnitOfWork,
        branch_id: str,
        as_of_date: Optional[Any] = None,
    ) -> float:
        """Returns net Debit - Credit GL balance on Overdue Loans Receivable (1210) for a branch."""
        if not uow or not getattr(uow, "client", None) or not branch_id:
            return 0.0
        try:
            q = (
                uow.client.table("financial_ledger_entries")
                .select("side, amount, financial_transactions!inner(posting_date)")
                .eq("branch_id", str(branch_id))
                .eq("account_code", OVERDUE_LOAN_ACCOUNT)
            )
            if as_of_date is not None:
                d_iso = OverdueReclassificationService._coerce_date(as_of_date).isoformat()
                q = q.lte("financial_transactions.posting_date", d_iso)
            rows = fetch_all_paginated(q)
            if not isinstance(rows, list):
                return 0.0
            dr = sum(float(r.get("amount") or 0.0) for r in rows if str(r.get("side") or "").strip().lower() == "debit")
            cr = sum(float(r.get("amount") or 0.0) for r in rows if str(r.get("side") or "").strip().lower() == "credit")
            return round(dr - cr, 2)
        except Exception:
            return 0.0

    @staticmethod
    def get_current_gl_1200_balance(
        uow: UnitOfWork,
        branch_id: str,
        as_of_date: Optional[Any] = None,
    ) -> float:
        """Returns net Debit - Credit GL balance on Performing Loan Portfolio (1200) for a branch."""
        if not uow or not getattr(uow, "client", None) or not branch_id:
            return 0.0
        try:
            q = (
                uow.client.table("financial_ledger_entries")
                .select("side, amount, financial_transactions!inner(posting_date)")
                .eq("branch_id", str(branch_id))
                .eq("account_code", PERFORMING_LOAN_ACCOUNT)
            )
            if as_of_date is not None:
                d_iso = OverdueReclassificationService._coerce_date(as_of_date).isoformat()
                q = q.lte("financial_transactions.posting_date", d_iso)
            rows = fetch_all_paginated(q)
            if not isinstance(rows, list):
                return 0.0
            dr = sum(float(r.get("amount") or 0.0) for r in rows if str(r.get("side") or "").strip().lower() == "debit")
            cr = sum(float(r.get("amount") or 0.0) for r in rows if str(r.get("side") or "").strip().lower() == "credit")
            return round(dr - cr, 2)
        except Exception:
            return 0.0

    @staticmethod
    def _has_existing_reclassification(uow: UnitOfWork, branch_id: str, p_date_str: str) -> bool:
        """Checks if OverdueReclassified or OverdueReclassificationReversed already posted on (branch_id, posting_date)."""
        try:
            res = (
                uow.client.table("financial_transactions")
                .select("transaction_id, event_store!inner(event_type)")
                .eq("branch_id", str(branch_id))
                .eq("posting_date", p_date_str)
                .in_("event_store.event_type", ["OverdueReclassified", "OverdueReclassificationReversed"])
                .limit(1)
                .execute()
            )
            rows = getattr(res, "data", None)
            return isinstance(rows, list) and len(rows) > 0
        except Exception:
            return False

    @staticmethod
    def _has_subsequent_1210_activity(uow: UnitOfWork, branch_id: str, p_date_str: str) -> bool:
        """Guard against posting a backdated 1210 delta when later-dated 1210 entries already exist."""
        try:
            res = (
                uow.client.table("financial_ledger_entries")
                .select("entry_id, financial_transactions!inner(posting_date)")
                .eq("branch_id", str(branch_id))
                .eq("account_code", OVERDUE_LOAN_ACCOUNT)
                .gt("financial_transactions.posting_date", p_date_str)
                .limit(1)
                .execute()
            )
            rows = getattr(res, "data", None)
            return isinstance(rows, list) and len(rows) > 0
        except Exception:
            return False

    @classmethod
    def reclassify_branch_overdue_principal(
        cls,
        uow: UnitOfWork,
        branch_id: str,
        posting_date: Any,
        actor_id: Optional[str] = None,
        is_month_end_guard: bool = True,
        evaluation_date: Optional[Any] = None,
        dry_run: bool = False,
        enforce_1200_headroom: bool = True,
    ) -> Dict[str, Any]:
        """
        Computes net-delta between target overdue arrears as of evaluation_date (defaults to posting_date)
        and current GL 1210 balance as of posting_date.
        Posts DR 1210 / CR 1200 (OverdueReclassified) or DR 1200 / CR 1210 (OverdueReclassificationReversed).
        Enforces idempotency guard (Adjustment #4) and negative-1200 safety shield so un-cutover legacy
        branches never go negative on Performing Loans.
        """
        target_date = cls._coerce_date(posting_date)
        eval_target = cls._coerce_date(evaluation_date) if evaluation_date is not None else target_date
        p_date_str = target_date.isoformat()
        e_date_str = eval_target.isoformat()

        if is_month_end_guard:
            if cls._has_existing_reclassification(uow, branch_id, p_date_str):
                return {
                    "posted": False,
                    "skipped": True,
                    "reason": "already_reclassified_for_date",
                    "posting_date": p_date_str,
                    "evaluation_date": e_date_str,
                    "delta": 0.0,
                    "dry_run": dry_run,
                }
            if cls._has_subsequent_1210_activity(uow, branch_id, p_date_str):
                return {
                    "posted": False,
                    "skipped": True,
                    "reason": "subsequent_1210_activity_exists",
                    "posting_date": p_date_str,
                    "evaluation_date": e_date_str,
                    "delta": 0.0,
                    "dry_run": dry_run,
                }

        from services.overdue_metrics_service import OverdueMetricsService
        snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
            uow,
            branch_id=branch_id,
            evaluation_date=eval_target,
        )
        target_overdue = round(max(0.0, float(snap.get("total_overdue_amount") or 0.0)), 2)
        current_gl_1210 = cls.get_current_gl_1210_balance(uow, branch_id, as_of_date=target_date)
        current_gl_1200 = cls.get_current_gl_1200_balance(uow, branch_id, as_of_date=target_date)
        delta = round(target_overdue - current_gl_1210, 2)

        if abs(delta) < 0.01:
            return {
                "posted": False,
                "skipped": False,
                "reason": "in_sync",
                "posting_date": p_date_str,
                "evaluation_date": e_date_str,
                "target_overdue": target_overdue,
                "current_gl_1210": current_gl_1210,
                "current_gl_1200": current_gl_1200,
                "delta": 0.0,
                "dry_run": dry_run,
            }

        # Negative-Balance Safety Shield: never drive Performing Loans (1200) below 0
        if delta > 0 and enforce_1200_headroom and (current_gl_1200 - delta) < -0.01:
            return {
                "posted": False,
                "skipped": True,
                "reason": "insufficient_1200_headroom",
                "warning": (
                    f"Skipped overdue ledger reclassification: performing loan balance "
                    f"(₦{current_gl_1200:,.2f}) is below required reclassification (₦{delta:,.2f}). "
                    f"Post branch opening loan balance cutover before reclassifying."
                ),
                "posting_date": p_date_str,
                "evaluation_date": e_date_str,
                "target_overdue": target_overdue,
                "current_gl_1210": current_gl_1210,
                "current_gl_1200": current_gl_1200,
                "delta": delta,
                "dry_run": dry_run,
            }

        amt = round(abs(delta), 2)
        if delta > 0:
            ev_type = "OverdueReclassified"
            legs = [
                {"account_code": OVERDUE_LOAN_ACCOUNT, "side": "Debit", "amount": amt, "aggregate_type": "OverdueReclass", "aggregate_id": branch_id},
                {"account_code": PERFORMING_LOAN_ACCOUNT, "side": "Credit", "amount": amt, "aggregate_type": "OverdueReclass", "aggregate_id": branch_id},
            ]
            narr = f"EOD overdue principal reclassification (+{amt:,.2f} to Overdue Loans Receivable)"
        else:
            ev_type = "OverdueReclassificationReversed"
            legs = [
                {"account_code": PERFORMING_LOAN_ACCOUNT, "side": "Debit", "amount": amt, "aggregate_type": "OverdueReclass", "aggregate_id": branch_id},
                {"account_code": OVERDUE_LOAN_ACCOUNT, "side": "Credit", "amount": amt, "aggregate_type": "OverdueReclass", "aggregate_id": branch_id},
            ]
            narr = f"EOD overdue principal reclassification adjustment (-{amt:,.2f} to Performing Loans)"

        if dry_run:
            return {
                "posted": False,
                "would_post": True,
                "skipped": False,
                "reason": "dry_run_preview",
                "event_type": ev_type,
                "posting_date": p_date_str,
                "evaluation_date": e_date_str,
                "target_overdue": target_overdue,
                "prior_gl_1210": current_gl_1210,
                "current_gl_1200": current_gl_1200,
                "delta": delta,
                "dry_run": True,
            }

        evt_id = str(uuid.uuid4())
        ref = f"OVRECLASS-{branch_id[:8]}-{p_date_str}"
        event = DomainEvent(
            event_id=evt_id,
            aggregate_id=branch_id,
            aggregate_type="OverdueReclass",
            event_type=ev_type,
            payload={
                "branch": branch_id,
                "branch_id": branch_id,
                "officer": actor_id or "",
                "amount": amt,
                "delta": delta,
                "target_overdue": target_overdue,
                "prior_gl_1210": current_gl_1210,
                "prior_gl_1200": current_gl_1200,
                "date": p_date_str,
                "posting_date": p_date_str,
                "evaluation_date": e_date_str,
                "reference": ref,
                "narration": narr,
            },
        )
        tx_id = FinancialPostingEngine.post_multi_leg_transaction(
            uow=uow,
            event=event,
            legs=legs,
            narration=narr,
            posting_date=target_date,
            branch_id_override=branch_id,
            officer_id_override=actor_id,
            reference=ref,
        )
        return {
            "posted": True,
            "skipped": False,
            "transaction_id": tx_id,
            "event_type": ev_type,
            "posting_date": p_date_str,
            "evaluation_date": e_date_str,
            "target_overdue": target_overdue,
            "prior_gl_1210": current_gl_1210,
            "current_gl_1200": current_gl_1200,
            "delta": delta,
            "dry_run": False,
        }

    @classmethod
    def compute_split_principal_legs(
        cls,
        uow: UnitOfWork,
        branch_id: str,
        loan_id: Optional[str],
        principal_amt: float,
        eval_date: Any,
        debit_account_code: str,
        aggregate_type: str = "Repayment",
        aggregate_id: str = "",
        preloaded_loan: Optional[dict] = None,
        preloaded_repayments: Optional[list] = None,
    ) -> Tuple[List[Dict[str, Any]], float, float]:
        """
        Splits a loan principal repayment across Overdue Loans Receivable (1210) and
        Performing Loan Portfolio (1200). Caps CR 1210 at current GL 1210 balance so
        1210 never goes negative and 1200 + 1210 == exact active credit.
        Returns (legs, cr_1210, cr_1200).
        """
        total = round(float(principal_amt or 0.0), 2)
        if total <= 0.0 or not loan_id or not branch_id:
            return [], 0.0, total

        gl_1210_bal = cls.get_current_gl_1210_balance(uow, branch_id)
        if gl_1210_bal < 0.01:
            return [], 0.0, total

        overdue_before = 0.0
        try:
            loan_row = preloaded_loan
            if not isinstance(loan_row, dict):
                l_res = (
                    uow.client.table("loans")
                    .select(
                        "loan_id, client_id, active_credit, total_due, loan_amount, loan_repay, "
                        "branch_id, officer_id, status, start_date, extra_fields, "
                        "loan_products(name, repayment_cycle, installments)"
                    )
                    .eq("loan_id", loan_id)
                    .limit(1)
                    .execute()
                )
                l_rows = getattr(l_res, "data", None)
                if isinstance(l_rows, list) and l_rows:
                    loan_row = l_rows[0]
            if isinstance(loan_row, dict):
                if preloaded_repayments is not None:
                    prior_paid = sum(float(r.get("amount_paid") or 0.0) for r in preloaded_repayments if isinstance(r, dict))
                else:
                    r_res = uow.client.table("repayments").select("amount_paid").eq("loan_id", loan_id).execute()
                    r_rows = getattr(r_res, "data", None)
                    prior_paid = sum(float(r.get("amount_paid") or 0.0) for r in (r_rows if isinstance(r_res, object) and isinstance(r_rows, list) else []))
                d_eval = cls._coerce_date(eval_date)
                due_before = ScheduleService.calculate_total_due(
                    uow,
                    loan_id=loan_id,
                    evaluation_date=d_eval,
                    loan_data=loan_row,
                    total_paid_sch=prior_paid,
                )
                overdue_before = max(0.0, float(due_before.get("overdue_arrears") or 0.0))
        except Exception:
            overdue_before = 0.0

        cr_1210 = float(Decimal(str(round(min(total, overdue_before, gl_1210_bal), 2))))
        cr_1200 = float(Decimal(str(total)) - Decimal(str(cr_1210)))

        if cr_1210 < 0.01:
            return [], 0.0, total

        legs: List[Dict[str, Any]] = [
            {
                "account_code": debit_account_code,
                "side": "Debit",
                "amount": total,
                "aggregate_type": aggregate_type,
                "aggregate_id": aggregate_id or loan_id,
            },
            {
                "account_code": OVERDUE_LOAN_ACCOUNT,
                "side": "Credit",
                "amount": cr_1210,
                "aggregate_type": aggregate_type,
                "aggregate_id": aggregate_id or loan_id,
            },
        ]
        if cr_1200 >= 0.01:
            legs.append({
                "account_code": PERFORMING_LOAN_ACCOUNT,
                "side": "Credit",
                "amount": cr_1200,
                "aggregate_type": aggregate_type,
                "aggregate_id": aggregate_id or loan_id,
            })
        return legs, cr_1210, cr_1200
