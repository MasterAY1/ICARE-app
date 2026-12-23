"""
services/fiscal_close_service.py
Fiscal Year-End Close Engine (Account 3900 Retained Earnings).

Governance: BIA-PHASE27-LEDGER-SOT (Phase 4.1).
- Zeroes all cumulative Revenue & Expense sub-accounts into Retained Earnings (3900)
  as of December 31 of the closed fiscal year using exact Decimal arithmetic.
- Assets, Liabilities, Equity, and Inter-Entity Fund accounts roll forward untouched.
- Strictly idempotent via UNIQUE (branch_id, fiscal_year) in public.fiscal_year_closes.
"""
from datetime import date
from decimal import Decimal
from typing import Any, Dict, List, Optional
import uuid

from database.query_utils import fetch_all_paginated
from domain.entities.event_store import DomainEvent
from interfaces.unit_of_work import UnitOfWork
from services.coa_catalog import (
    ALL_EXPENSE_CODES,
    ALL_REVENUE_CODES,
    RETAINED_EARNINGS_CODE,
)
from services.posting_engine import FinancialPostingEngine
from core.money import to_decimal


class FiscalCloseService:
    """Executes and queries idempotent branch Fiscal Year-End closing entries."""

    @staticmethod
    def get_fiscal_close_status(
        uow: UnitOfWork,
        branch_id: str,
        fiscal_year: int,
    ) -> Dict[str, Any]:
        """Returns fiscal year close state for a branch/year."""
        try:
            res = (
                uow.client.table("fiscal_year_closes")
                .select("*")
                .eq("branch_id", str(branch_id))
                .eq("fiscal_year", int(fiscal_year))
                .limit(1)
                .execute()
            )
            rows = getattr(res, "data", None) or []
            if rows and isinstance(rows[0], dict):
                r = rows[0]
                return {
                    "is_closed": True,
                    "branch_id": str(branch_id),
                    "fiscal_year": int(fiscal_year),
                    "closing_date": str(r.get("closing_date") or f"{fiscal_year:04d}-12-31")[:10],
                    "transaction_id": str(r["transaction_id"]) if r.get("transaction_id") else None,
                    "net_income": round(float(r.get("net_income") or 0.0), 2),
                    "closed_by": str(r["closed_by"]) if r.get("closed_by") else None,
                    "closed_at": str(r["closed_at"]) if r.get("closed_at") else None,
                    "notes": r.get("notes"),
                }
        except Exception:
            pass
        return {
            "is_closed": False,
            "branch_id": str(branch_id),
            "fiscal_year": int(fiscal_year),
            "closing_date": f"{fiscal_year:04d}-12-31",
            "transaction_id": None,
            "net_income": 0.0,
            "closed_by": None,
            "closed_at": None,
            "notes": None,
        }

    @classmethod
    def execute_fiscal_year_close(
        cls,
        uow: UnitOfWork,
        branch_id: str,
        fiscal_year: int,
        actor_id: str,
        notes: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Atomically closes all Income and Expense accounts for fiscal_year into
        Retained Earnings (3900) as of December 31, persisting a fiscal_year_closes
        audit record and preventing duplicate year-end closes.
        """
        fy = int(fiscal_year)
        if fy < 2020 or fy > 2100:
            raise ValueError("Invalid fiscal year.")

        status_info = cls.get_fiscal_close_status(uow, branch_id, fy)
        if status_info.get("is_closed"):
            raise ValueError(f"Fiscal year {fy} is already closed for this branch.")

        end_iso = f"{fy:04d}-12-31"
        closing_date = date(fy, 12, 31)
        target_codes = sorted(ALL_REVENUE_CODES | ALL_EXPENSE_CODES)

        q = (
            uow.client.table("financial_ledger_entries")
            .select("account_code, side, amount, financial_transactions!inner(posting_date)")
            .eq("branch_id", str(branch_id))
            .in_("account_code", target_codes)
            .lte("financial_transactions.posting_date", end_iso)
        )
        rows = fetch_all_paginated(q)

        dr_by_code: Dict[str, Decimal] = {}
        cr_by_code: Dict[str, Decimal] = {}
        for r in (rows or []):
            if not isinstance(r, dict):
                continue
            tx = r.get("financial_transactions")
            if isinstance(tx, list):
                tx = tx[0] if tx and isinstance(tx[0], dict) else {}
            if isinstance(tx, dict):
                p_d = str(tx.get("posting_date") or "")[:10]
                if p_d and p_d > end_iso:
                    continue
            code = str(r.get("account_code") or "").strip()
            if code not in target_codes:
                continue
            amt = to_decimal(r.get("amount"), quantize=True)
            if amt <= Decimal("0.00"):
                continue
            side = str(r.get("side") or "").strip().lower()
            if side == "debit":
                dr_by_code[code] = dr_by_code.get(code, Decimal("0.00")) + amt
            elif side == "credit":
                cr_by_code[code] = cr_by_code.get(code, Decimal("0.00")) + amt

        legs: List[Dict[str, Any]] = []
        total_rev_net_cr = Decimal("0.00")
        total_exp_net_dr = Decimal("0.00")

        for code in sorted(ALL_REVENUE_CODES):
            net_cr = cr_by_code.get(code, Decimal("0.00")) - dr_by_code.get(code, Decimal("0.00"))
            if net_cr > Decimal("0.00"):
                total_rev_net_cr += net_cr
                legs.append({
                    "account_code": code,
                    "side": "Debit",
                    "amount": float(net_cr),
                    "aggregate_type": "FiscalClose",
                    "aggregate_id": branch_id,
                })
            elif net_cr < Decimal("0.00"):
                total_rev_net_cr += net_cr
                legs.append({
                    "account_code": code,
                    "side": "Credit",
                    "amount": float(abs(net_cr)),
                    "aggregate_type": "FiscalClose",
                    "aggregate_id": branch_id,
                })

        for code in sorted(ALL_EXPENSE_CODES):
            net_dr = dr_by_code.get(code, Decimal("0.00")) - cr_by_code.get(code, Decimal("0.00"))
            if net_dr > Decimal("0.00"):
                total_exp_net_dr += net_dr
                legs.append({
                    "account_code": code,
                    "side": "Credit",
                    "amount": float(net_dr),
                    "aggregate_type": "FiscalClose",
                    "aggregate_id": branch_id,
                })
            elif net_dr < Decimal("0.00"):
                total_exp_net_dr += net_dr
                legs.append({
                    "account_code": code,
                    "side": "Debit",
                    "amount": float(abs(net_dr)),
                    "aggregate_type": "FiscalClose",
                    "aggregate_id": branch_id,
                })

        net_income = (total_rev_net_cr - total_exp_net_dr).quantize(Decimal("0.01"))
        if net_income > Decimal("0.00"):
            legs.append({
                "account_code": RETAINED_EARNINGS_CODE,
                "side": "Credit",
                "amount": float(net_income),
                "aggregate_type": "FiscalClose",
                "aggregate_id": branch_id,
            })
        elif net_income < Decimal("0.00"):
            legs.append({
                "account_code": RETAINED_EARNINGS_CODE,
                "side": "Debit",
                "amount": float(abs(net_income)),
                "aggregate_type": "FiscalClose",
                "aggregate_id": branch_id,
            })

        close_id = str(uuid.uuid4())
        clean_notes = (notes or "").strip() or f"Fiscal year-end close {fy}"
        ops: List[Dict[str, Any]] = []
        tx_id: Optional[str] = None

        if len(legs) >= 2:
            ref = f"FYC-{str(branch_id)[:8]}-{fy}"
            narr = f"Fiscal Year-End Close {fy} into Retained Earnings"
            ev = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=str(branch_id),
                aggregate_type="FiscalClose",
                event_type="FiscalYearClosed",
                payload={
                    "branch": str(branch_id),
                    "branch_id": str(branch_id),
                    "officer": str(actor_id),
                    "fiscal_year": fy,
                    "net_income": float(net_income),
                    "date": end_iso,
                    "posting_date": end_iso,
                    "reference": ref,
                    "narration": narr,
                },
            )
            tx_id, post_op = FinancialPostingEngine.build_multi_leg_transaction_op(
                uow=uow,
                event=ev,
                legs=legs,
                narration=narr,
                posting_date=closing_date,
                branch_id_override=str(branch_id),
                officer_id_override=str(actor_id),
                reference=ref,
            )
            ops.append({
                "type": "insert",
                "table": "event_store",
                "record": {
                    "event_id": ev.event_id,
                    "aggregate_id": ev.aggregate_id,
                    "aggregate_type": ev.aggregate_type,
                    "event_type": ev.event_type,
                    "version": ev.version,
                    "payload": ev.payload,
                    "status": "Completed",
                },
            })
            ops.append(post_op)

        ops.append({
            "type": "insert",
            "table": "fiscal_year_closes",
            "record": {
                "id": close_id,
                "branch_id": str(branch_id),
                "fiscal_year": fy,
                "closing_date": end_iso,
                "transaction_id": tx_id,
                "net_income": float(net_income),
                "closed_by": str(actor_id) if actor_id else None,
                "notes": clean_notes,
            },
        })
        ops.append({
            "type": "insert",
            "table": "audit_logs",
            "record": {
                "user_id": str(actor_id) if actor_id else None,
                "action": "FISCAL_YEAR_CLOSE",
                "table_name": "fiscal_year_closes",
                "record_id": close_id,
                "description": (
                    f"Closed fiscal year {fy} for branch {str(branch_id)[:8]} "
                    f"(Net Income: {float(net_income):,.2f}, Closed legs: {len(legs)})."
                ),
            },
        })

        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": ops}).execute()

        return {
            "success": True,
            "branch_id": str(branch_id),
            "fiscal_year": fy,
            "closing_date": end_iso,
            "transaction_id": tx_id,
            "net_income": float(net_income),
            "closed_accounts_count": len(legs),
            "message": f"Fiscal year {fy} closed successfully. Net income rolled into Retained Earnings.",
        }
