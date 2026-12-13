"""
tests/test_bia_sys_rpo_001.py
Comprehensive verification suite for BIA-SYS-RPO-001 (Rev 2):
1. Weekly holiday shift (+7 days to same open meeting weekday) vs Daily/Monthly
2. General Ledger Single Source of Truth in ReportService & 6-Way Audit fix
3. Decision 1A Lean Bank Statement Reconciliation RBAC (BM bank-only vs 403 B/F)
4. Decision 2A HO Warehouse GRN intake & IN_TRANSIT transfer waybills
5. 5-Stage Tamper-Proof Branch Onboarding + CO Opening Cash B/F Allocation (DR == CR)
6. Static UI Governance Scan (Zero emojis, zero internal rule codes/GL codes in UI, Director nav)
"""
from datetime import date, datetime, timezone
from decimal import Decimal
import os
from pathlib import Path
import re
import sys
from types import SimpleNamespace
import uuid
from unittest.mock import MagicMock, patch

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from api.dependencies import get_current_user, get_uow
from api.main import app
from auth.authorization import PERMISSIONS
from domain.entities.ledger import FinancialTransaction, LedgerEntry
from domain.entities.loan import Loan
from domain.enums import LoanStatus
from models.user import CurrentUser
from services.financial_reconciliation_service import FinancialReconciliationService
from services.report_service import ReportService
from services.schedule_service import ScheduleService


ROOT_DIR = Path(__file__).resolve().parent.parent
client = TestClient(app)


# =============================================================================
# Local In-Memory Supabase & Ledger UnitOfWork Harness
# =============================================================================

class _InMemQuery:
    def __init__(self, tables: dict[str, list[dict]], table_name: str):
        self._tables = tables
        self._table_name = table_name
        self._select_cols = "*"
        self._filters: list[tuple[str, str, object]] = []
        self._or_expr: str | None = None
        self._order_col: str | None = None
        self._order_desc: bool = False
        self._limit: int | None = None
        self._range: tuple[int, int] | None = None
        self._op: str = "select"
        self._payload = None
        self._on_conflict: str | None = None

    def select(self, cols: str = "*", *args, **kwargs):
        self._op = "select"
        self._select_cols = cols
        return self

    def insert(self, payload):
        self._op = "insert"
        self._payload = payload
        return self

    def upsert(self, payload, on_conflict: str | None = None):
        self._op = "upsert"
        self._payload = payload
        self._on_conflict = on_conflict
        return self

    def update(self, payload):
        self._op = "update"
        self._payload = payload
        return self

    def delete(self):
        self._op = "delete"
        return self

    def eq(self, col: str, val):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col: str, val):
        self._filters.append(("neq", col, val))
        return self

    def ilike(self, col: str, val):
        self._filters.append(("ilike", col, str(val)))
        return self

    def is_(self, col: str, val):
        self._filters.append(("is", col, val))
        return self

    def in_(self, col: str, vals):
        self._filters.append(("in", col, {str(v) for v in (vals or [])}))
        return self

    def gte(self, col: str, val):
        self._filters.append(("gte", col, str(val)))
        return self

    def lte(self, col: str, val):
        self._filters.append(("lte", col, str(val)))
        return self

    def lt(self, col: str, val):
        self._filters.append(("lt", col, str(val)))
        return self

    def gt(self, col: str, val):
        self._filters.append(("gt", col, val))
        return self

    def or_(self, expr: str):
        self._or_expr = expr
        return self

    def order(self, col: str, desc: bool = False):
        self._order_col = col
        self._order_desc = desc
        return self

    def limit(self, n: int):
        self._limit = n
        return self

    def range(self, start: int, end: int):
        self._range = (start, end)
        return self

    def _enrich_row(self, row: dict) -> dict:
        out = dict(row)
        if self._table_name == "financial_ledger_entries" and "financial_transactions" in self._select_cols:
            tx_id = out.get("transaction_id")
            tx = next(
                (t for t in self._tables.get("financial_transactions", []) if str(t.get("transaction_id")) == str(tx_id)),
                None,
            )
            if tx:
                tx_copy = dict(tx)
                if "event_store" in self._select_cols:
                    ev_id = tx.get("event_id")
                    ev = next(
                        (e for e in self._tables.get("event_store", []) if str(e.get("event_id")) == str(ev_id)),
                        None,
                    )
                    if ev:
                        tx_copy["event_store"] = dict(ev)
                out["financial_transactions"] = tx_copy
        elif self._table_name == "financial_transactions" and "financial_ledger_entries(" in self._select_cols:
            tx_id = out.get("transaction_id")
            out["financial_ledger_entries"] = [
                dict(e)
                for e in self._tables.get("financial_ledger_entries", [])
                if str(e.get("transaction_id")) == str(tx_id)
            ]
        elif self._table_name == "user_roles" and "roles(" in self._select_cols:
            rid = out.get("role_id")
            role = next((r for r in self._tables.get("roles", []) if str(r.get("role_id")) == str(rid)), None)
            if role:
                out["roles"] = dict(role)
        elif self._table_name == "loans" and "loan_products(" in self._select_cols:
            pid = out.get("product_id")
            prod = next((p for p in self._tables.get("loan_products", []) if str(p.get("product_id")) == str(pid)), None)
            if prod and "loan_products" not in out:
                out["loan_products"] = dict(prod)
        return out

    @staticmethod
    def _resolve_field(row: dict, col: str):
        if "." in col:
            parts = col.split(".")
            cur = row
            for p in parts:
                if isinstance(cur, dict):
                    cur = cur.get(p)
                else:
                    return None
            return cur
        return row.get(col)

    def _matches(self, row: dict) -> bool:
        for op, col, val in self._filters:
            rv = self._resolve_field(row, col)
            rv_s = "" if rv is None else str(rv)
            if op == "eq" and rv_s != str(val):
                return False
            if op == "neq" and rv_s == str(val):
                return False
            if op == "ilike" and rv_s.lower() != str(val).lower():
                return False
            if op == "is":
                if str(val).lower() == "null" and rv is not None:
                    return False
            if op == "in" and rv_s not in val:
                return False
            if op == "gte" and rv_s[:len(str(val))] < str(val) and rv_s < str(val):
                return False
            if op == "lte" and rv_s > str(val) and not rv_s.startswith(str(val)):
                return False
            if op == "lt" and rv_s >= str(val):
                return False
            if op == "gt":
                try:
                    if float(rv or 0) <= float(val):
                        return False
                except Exception:
                    if rv_s <= str(val):
                        return False
        if self._or_expr:
            clauses = [c.strip() for c in self._or_expr.split(",") if c.strip()]
            ok = False
            for cl in clauses:
                parts = cl.split(".", 2)
                if len(parts) == 3:
                    col, op, target = parts
                    rv = row.get(col)
                    if op == "is" and target == "null" and rv is None:
                        ok = True
                    elif op == "eq" and str(rv or "") == target:
                        ok = True
                    elif op == "ilike" and str(rv or "").lower() == target.lower():
                        ok = True
            if not ok:
                return False
        return True

    def execute(self):
        rows = self._tables.setdefault(self._table_name, [])
        if self._op == "insert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            inserted = []
            for item in items:
                copy_item = dict(item)
                rows.append(copy_item)
                inserted.append(copy_item)
            return SimpleNamespace(data=inserted)

        if self._op == "upsert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            conflict_cols = [c.strip() for c in (self._on_conflict or "").split(",") if c.strip()]
            out = []
            for item in items:
                copy_item = dict(item)
                matched = False
                if conflict_cols:
                    for existing in rows:
                        if all(str(existing.get(c)) == str(copy_item.get(c)) for c in conflict_cols):
                            existing.update(copy_item)
                            out.append(dict(existing))
                            matched = True
                            break
                if not matched:
                    rows.append(copy_item)
                    out.append(copy_item)
            return SimpleNamespace(data=out)

        if self._op == "update":
            updated = []
            for existing in rows:
                if self._matches(existing):
                    existing.update(self._payload or {})
                    updated.append(dict(existing))
            return SimpleNamespace(data=updated)

        if self._op == "delete":
            kept = []
            removed = []
            for existing in rows:
                if self._matches(existing):
                    removed.append(dict(existing))
                else:
                    kept.append(existing)
            self._tables[self._table_name] = kept
            return SimpleNamespace(data=removed)

        enriched = [self._enrich_row(r) for r in rows]
        matched_rows = [r for r in enriched if self._matches(r)]
        if self._order_col:
            matched_rows.sort(
                key=lambda x: str(x.get(self._order_col) or ""),
                reverse=self._order_desc,
            )
        if self._range is not None:
            start, end = self._range
            matched_rows = matched_rows[start : end + 1]
        if self._limit is not None:
            matched_rows = matched_rows[: self._limit]
        return SimpleNamespace(data=matched_rows)


class _InMemClient:
    def __init__(self, tables: dict[str, list[dict]]):
        self.tables = tables

    def table(self, name: str):
        return _InMemQuery(self.tables, name)


class _InMemEventStore:
    def __init__(self, tables: dict[str, list[dict]]):
        self.tables = tables

    def append(self, event):
        self.tables.setdefault("event_store", []).append({
            "event_id": event.event_id,
            "aggregate_id": event.aggregate_id,
            "aggregate_type": event.aggregate_type,
            "event_type": event.event_type,
            "version": getattr(event, "version", 1),
            "payload": event.payload,
        })

    def is_processed(self, event_id: str, consumer: str) -> bool:
        return any(
            p.get("event_id") == event_id and p.get("consumer") == consumer
            for p in self.tables.setdefault("processed_events", [])
        )

    def mark_processing(self, event_id: str, consumer: str):
        self.tables.setdefault("processed_events", []).append({
            "event_id": event_id,
            "consumer": consumer,
            "status": "processing",
        })

    def mark_posted(self, event_id: str, consumer: str):
        for p in self.tables.setdefault("processed_events", []):
            if p.get("event_id") == event_id and p.get("consumer") == consumer:
                p["status"] = "posted"

    def mark_failed(self, event_id: str, consumer: str, reason: str = ""):
        for p in self.tables.setdefault("processed_events", []):
            if p.get("event_id") == event_id and p.get("consumer") == consumer:
                p["status"] = "failed"
                p["error"] = reason


class _InMemPostingRules:
    _RULES = {
        "OpeningVaultCashBF": ("1000", "3100"),
        "OpeningVaultCashBF_Reversed": ("3100", "1000"),
        "OpeningBankCashBF": ("1050", "3100"),
        "OpeningBankCashBF_Reversed": ("3100", "1050"),
    }

    def get_rule(self, event_type: str, version: int = 1):
        pair = self._RULES.get(event_type)
        if not pair:
            return None
        return SimpleNamespace(debit_account=pair[0], credit_account=pair[1])


class _InMemLedger:
    def __init__(self, tables: dict[str, list[dict]]):
        self.tables = tables

    def create_transaction(self, tx: FinancialTransaction, entries: list[LedgerEntry]) -> str:
        tx_id = tx.transaction_id or str(uuid.uuid4())
        tx.transaction_id = tx_id
        self.tables.setdefault("financial_transactions", []).append({
            "transaction_id": tx_id,
            "event_id": tx.event_id,
            "posting_date": tx.posting_date.isoformat() if isinstance(tx.posting_date, date) else str(tx.posting_date),
            "branch_id": tx.branch_id,
            "officer_id": tx.officer_id,
            "narration": tx.narration,
            "reference": tx.reference,
            "status": tx.status,
            "reversal_of": tx.reversal_of,
            "currency_code": getattr(tx, "currency_code", "NGN"),
        })
        for e in entries:
            eid = e.entry_id or str(uuid.uuid4())
            self.tables.setdefault("financial_ledger_entries", []).append({
                "entry_id": eid,
                "transaction_id": tx_id,
                "branch_id": e.branch_id,
                "account_code": e.account_code,
                "side": e.side,
                "amount": float(e.amount),
                "aggregate_type": e.aggregate_type,
                "aggregate_id": e.aggregate_id,
            })
        return tx_id

    def find_transaction_by_id(self, transaction_id: str) -> FinancialTransaction | None:
        return None

    def get_transaction_entries(self, transaction_id: str) -> list[LedgerEntry]:
        return []


class _InMemUnitOfWork:
    def __init__(self, tables: dict[str, list[dict]]):
        self.client = _InMemClient(tables)
        self.event_store = _InMemEventStore(tables)
        self.posting_rules = _InMemPostingRules()
        self.ledger = _InMemLedger(tables)
        self.cashbook = MagicMock()
        self.cashbook._resolve_branch_id.side_effect = lambda val: next(
            (b["branch_id"] for b in tables.get("branches", []) if b["branch_id"] == val or b["name"] == val),
            val,
        )
        self.loans = MagicMock()
        self.loans._resolve_officer_id.side_effect = lambda val: next(
            (u["id"] for u in tables.get("app_users", []) if u["id"] == val or u["username"] == val),
            val,
        )
        self.users = MagicMock()
        self.users.load_am_assignments.return_value = []
        self.users.find_by_id.return_value = None

    def commit(self):
        return None


def _make_user(
    *,
    uid: str,
    username: str,
    role: str,
    branch: str = "Ogijo",
    branch_id: str | None = None,
    assigned_branch_ids: list[str] | None = None,
    assigned_branches: list[str] | None = None,
) -> CurrentUser:
    return CurrentUser(
        id=uid,
        username=username,
        full_name=username.replace("_", " ").title(),
        role=role,
        branch=branch,
        branch_id=branch_id,
        assigned_branch_ids=assigned_branch_ids or ([branch_id] if branch_id else []),
        assigned_branches=assigned_branches or ([branch] if branch else []),
        permissions=list(PERMISSIONS.get(role, ["*"])),
    )


@pytest.fixture
def override_ctx():
    def _apply(user: CurrentUser, uow):
        app.dependency_overrides[get_current_user] = lambda: user
        app.dependency_overrides[get_uow] = lambda: uow

    yield _apply
    app.dependency_overrides.clear()


# =============================================================================
# 1. Weekly Holiday Shift Rule (+7 Days Same Weekday) vs Daily / Monthly
# =============================================================================

def test_weekly_holiday_shifts_same_weekday_plus_7_days_while_daily_monthly_next_working_day():
    b1_id = "11111111-1111-1111-1111-111111111111"
    tables: dict[str, list[dict]] = {
        "branches": [{"branch_id": b1_id, "name": "Ogijo", "code": "OGI", "is_active": True}],
        "branch_closures": [
            # Monday 2026-12-07 is a branch emergency closure
            {"branch_id": b1_id, "start_date": "2026-12-07", "end_date": "2026-12-07", "reason": "Test Closure"},
        ],
        "loan_products": [
            {"product_id": "p-w", "name": "Weekly Business", "repayment_cycle": "Weekly", "installments": 4, "interest_rate": 10.0, "category": "Finance"},
            {"product_id": "p-d", "name": "Daily Quick", "repayment_cycle": "Daily", "installments": 4, "interest_rate": 10.0, "category": "Finance"},
        ],
        "loans": [
            {"loan_id": "lw-1", "branch_id": b1_id, "product_id": "p-w", "product_type": "Weekly Business", "status": "Active", "disbursement_date": "2026-12-07", "extra_fields": {"meeting_day": "Monday"}},
            {"loan_id": "ld-1", "branch_id": b1_id, "product_id": "p-d", "product_type": "Daily Quick", "status": "Active", "disbursement_date": "2026-12-07", "extra_fields": {"meeting_day": "Daily"}},
        ],
        "loan_schedule": [
            {"id": "rs-w1", "loan_id": "lw-1", "installment_number": 1, "due_date": "2026-12-07", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "rs-w2", "loan_id": "lw-1", "installment_number": 2, "due_date": "2026-12-14", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "rs-d1", "loan_id": "ld-1", "installment_number": 1, "due_date": "2026-12-07", "total_due": 2500.0, "paid_amount": 0.0, "status": "Pending"},
        ],
        "loan_repayment_schedule": [],
    }
    uow = _InMemUnitOfWork(tables)

    # 1A. generate_schedule: Monday Weekly loan landing on closed Monday 2026-12-07 advances +7d -> Monday 2026-12-14!
    weekly_loan = Loan(
        id="lw-gen",
        client_id="c-1",
        client_name="Ada Obi",
        product_type="Weekly Business",
        amount=40000.0,
        duration=4,
        frequency="Weekly",
        gap_fee=0.0,
        expected_installment=11000.0,
        total_payable=44000.0,
        status=LoanStatus.ACTIVE,
        branch=b1_id,
        credit_officer="co-1",
        start_date=date(2026, 11, 30),
        branch_id=b1_id,
        officer_id="co-1",
        extra_fields={"branch": b1_id, "meeting_day": "Monday", "loan_repay": 11000.0, "active_credit": 44000.0},
    )
    ScheduleService.generate_schedule(uow, weekly_loan, start_date=date(2026, 12, 7))
    gen_weekly = sorted([r["due_date"] for r in tables["loan_schedule"] if r["loan_id"] == "lw-gen"])
    assert gen_weekly[0] == "2026-12-14"  # Next open Monday (+7d), NOT Tuesday Dec 8!
    assert gen_weekly[1] == "2026-12-21"
    for iso_d in gen_weekly:
        assert date.fromisoformat(iso_d).weekday() == 0  # Every installment stays Monday!

    # 1B. generate_schedule: Daily loan landing on closed Monday 2026-12-07 advances to Tuesday 2026-12-08 (+1 working day)
    daily_loan = Loan(
        id="ld-gen",
        client_id="c-2",
        client_name="Tolu Bello",
        product_type="Daily Quick",
        amount=10000.0,
        duration=4,
        frequency="Daily",
        gap_fee=0.0,
        expected_installment=2750.0,
        total_payable=11000.0,
        status=LoanStatus.ACTIVE,
        branch=b1_id,
        credit_officer="co-1",
        start_date=date(2026, 12, 4),
        branch_id=b1_id,
        officer_id="co-1",
        extra_fields={"branch": b1_id, "meeting_day": "Daily", "loan_repay": 2750.0, "active_credit": 11000.0},
    )
    ScheduleService.generate_schedule(uow, daily_loan, start_date=date(2026, 12, 7))
    gen_daily = sorted([r["due_date"] for r in tables["loan_schedule"] if r["loan_id"] == "ld-gen"])
    assert gen_daily[0] == "2026-12-08"

    # 1C. reschedule_branch_loans_on_closure on Weekly vs Daily
    rescheduled = ScheduleService.reschedule_branch_loans_on_closure(uow, b1_id, date(2026, 12, 7), date(2026, 12, 7))
    assert rescheduled == 2
    w_rows = [r for r in tables["loan_schedule"] if r["loan_id"] == "lw-1"]
    d_rows = [r for r in tables["loan_schedule"] if r["loan_id"] == "ld-1"]
    assert w_rows[0]["due_date"] == "2026-12-14"
    assert w_rows[1]["due_date"] == "2026-12-21"
    assert d_rows[0]["due_date"] == "2026-12-08"


# =============================================================================
# 2. General Ledger Single Source of Truth & 6-Way Audit Integrity Fix
# =============================================================================

def test_gl_single_source_of_truth_and_financial_reconciliation_service():
    b1_id = "11111111-1111-1111-1111-111111111111"
    co_id = "c0000000-0000-0000-0000-000000000001"
    co_role_id = "r0000000-0000-0000-0000-000000000001"
    tables: dict[str, list[dict]] = {
        "branches": [{"branch_id": b1_id, "name": "Ogijo", "code": "OGI", "is_active": True}],
        "roles": [{"role_id": co_role_id, "name": "Credit Officer"}],
        "user_roles": [{"user_id": co_id, "role_id": co_role_id}],
        "app_users": [{"id": co_id, "username": "ogi_co1", "full_name": "CO One", "branch_id": b1_id, "is_active": True}],
        "event_store": [
            {"event_id": "ev-v", "event_type": "OpeningVaultCashBF", "payload": {"amount": 150000.0}},
            {"event_id": "ev-b", "event_type": "OpeningBankCashBF", "payload": {"amount": 600000.0}},
            {"event_id": "ev-s", "event_type": "SalaryExpenseRecorded", "payload": {"amount": 25000.0}},
            {"event_id": "ev-bd", "event_type": "BankDeposited", "payload": {"amount": 50000.0}},
        ],
        "financial_transactions": [
            {"transaction_id": "tx-v", "event_id": "ev-v", "branch_id": b1_id, "posting_date": "2026-12-01", "status": "Posted"},
            {"transaction_id": "tx-b", "event_id": "ev-b", "branch_id": b1_id, "posting_date": "2026-12-01", "status": "Posted"},
            {"transaction_id": "tx-s", "event_id": "ev-s", "branch_id": b1_id, "posting_date": "2026-12-05", "status": "Posted"},
            {"transaction_id": "tx-bd", "event_id": "ev-bd", "branch_id": b1_id, "posting_date": "2026-12-06", "status": "Posted"},
        ],
        "financial_ledger_entries": [
            {"entry_id": "e1", "transaction_id": "tx-v", "branch_id": b1_id, "account_code": "1000", "side": "Debit", "amount": 150000.0},
            {"entry_id": "e2", "transaction_id": "tx-v", "branch_id": b1_id, "account_code": "3100", "side": "Credit", "amount": 150000.0},
            {"entry_id": "e3", "transaction_id": "tx-b", "branch_id": b1_id, "account_code": "1050", "side": "Debit", "amount": 600000.0},
            {"entry_id": "e4", "transaction_id": "tx-b", "branch_id": b1_id, "account_code": "3100", "side": "Credit", "amount": 600000.0},
            {"entry_id": "e5", "transaction_id": "tx-s", "branch_id": b1_id, "account_code": "4100", "side": "Debit", "amount": 25000.0},
            {"entry_id": "e6", "transaction_id": "tx-s", "branch_id": b1_id, "account_code": "1000", "side": "Credit", "amount": 25000.0},
            {"entry_id": "e7", "transaction_id": "tx-bd", "branch_id": b1_id, "account_code": "1050", "side": "Debit", "amount": 50000.0},
            {"entry_id": "e8", "transaction_id": "tx-bd", "branch_id": b1_id, "account_code": "1000", "side": "Credit", "amount": 50000.0},
        ],
        # Empty master_cashbook proves ReportService no longer relies on master_cashbook!
        "master_cashbook": [],
        "co_cashbooks": [{"branch_id": b1_id, "officer_id": co_id, "date": "2026-12-06", "closing_balance": 75000.0}],
        "monthly_statement_reconciliations": [
            {
                "branch_id": b1_id,
                "year": 2026,
                "month": 12,
                "data": {
                    "banks": [{"bank_name": "Zenith", "account_number": "101010", "opening_balance": 600000.0, "closing_balance": 650000.0, "bank_charges": 0.0, "bank_interest": 0.0}],
                    "cash_in_hand_bf": 150000.0,
                },
            }
        ],
        "branch_bf_cutovers": [],
        "loans": [],
        "loan_schedule": [],
        "loan_repayment_schedule": [],
        "repayments": [],
        "individual_savings": [],
        "group_savings": [],
        "internal_savings": [],
        "laps_savings": [],
    }
    uow = _InMemUnitOfWork(tables)

    with patch("services.overdue_metrics_service.OverdueMetricsService.compute_overdue_and_par_snapshot", return_value={"total_overdue_amount": 12000.0}):
        recon = ReportService.get_monthly_statement_reconciliation(uow, b1_id, 2026, 12)

    assert recon["data_source"] == "financial_ledger_entries"
    assert recon["book_vault_balance"] == pytest.approx(75000.0, abs=0.01)  # 150k - 25k - 50k
    assert recon["book_bank_balance"] == pytest.approx(650000.0, abs=0.01)  # 600k + 50k
    assert recon["bank_variance"] == pytest.approx(0.0, abs=0.01)
    assert recon["live_overdue_cf"] == pytest.approx(12000.0, abs=0.01)
    assert recon["ledger_salaries_month"] == pytest.approx(25000.0, abs=0.01)
    assert recon["ledger_bank_deposits_month"] == pytest.approx(50000.0, abs=0.01)

    # 6-way integrity audit must run cleanly without app_users.role error & compute DR == CR + Bank 1050
    tables["treasury_transactions"] = [
        {"branch_id": b1_id, "posting_date": "2026-12-06", "amount": 50000.0, "transaction_type": "BANK_DEPOSIT", "payment_channel": "CASH", "is_reversal": False, "reference": "BD-1"}
    ]
    tables["co_cashbooks"] = [
        {"branch_id": b1_id, "officer_id": co_id, "date": "2026-12-06", "opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 50000.0, "closing_balance": -50000.0}
    ]
    tables["master_cashbook"] = [
        {"branch_id": b1_id, "date": "2026-12-06", "opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 50000.0, "closing_balance": -50000.0}
    ]
    tables["fees"] = []
    tables["audit_logs"] = []
    audit = FinancialReconciliationService.verify_6way_financial_integrity(uow, b1_id, date(2026, 12, 6))
    assert audit["gl_balanced"] is True
    assert audit["gl_total_debits"] == pytest.approx(50000.0, abs=0.01)
    assert audit["gl_total_credits"] == pytest.approx(50000.0, abs=0.01)
    assert audit["bank_ledger_total"] == pytest.approx(50000.0, abs=0.01)
    assert audit["is_balanced"] is True

    # Introduce unbalanced ledger entry -> gl_balanced & is_balanced become False
    tables["financial_ledger_entries"].append(
        {"entry_id": "bad", "transaction_id": "tx-bd", "branch_id": b1_id, "account_code": "1000", "side": "Debit", "amount": 500.0}
    )
    audit_bad = FinancialReconciliationService.verify_6way_financial_integrity(uow, b1_id, date(2026, 12, 6))
    assert audit_bad["gl_balanced"] is False
    assert audit_bad["is_balanced"] is False


# =============================================================================
# 3. Decision 1A Lean Bank Statement Reconciliation RBAC
# =============================================================================

def test_decision_1a_bm_commercial_bank_statement_vs_403_bf_lock(override_ctx):
    b1_id = "11111111-1111-1111-1111-111111111111"
    tables = {
        "branches": [{"branch_id": b1_id, "name": "Ogijo", "code": "OGI", "is_active": True}],
        "monthly_report_submissions": [
            {"id": "sub-1", "branch_id": b1_id, "year": 2026, "month": 12, "status": "DRAFT"}
        ],
        "monthly_statement_reconciliations": [
            {
                "branch_id": b1_id,
                "year": 2026,
                "month": 12,
                "data": {
                    "banks": [{"bank_name": "First Bank", "account_number": "201020", "opening_balance": 100000.0, "bank_charges": 0.0, "bank_interest": 0.0, "closing_balance": 100000.0}],
                    "cash_in_hand_bf": 40000.0,
                },
            }
        ],
        "financial_ledger_entries": [],
        "financial_transactions": [],
        "event_store": [],
        "branch_bf_cutovers": [],
    }
    uow = _InMemUnitOfWork(tables)

    bm = _make_user(uid="bm-1", username="bm_ogijo", role="Branch Manager", branch="Ogijo", branch_id=b1_id)
    co = _make_user(uid="co-1", username="co_ogijo", role="CO", branch="Ogijo", branch_id=b1_id)
    director = _make_user(uid="dir-1", username="dir_ho", role="Director", branch="All Branches")

    # BM can save external commercial bank closing balance while DRAFT
    override_ctx(bm, uow)
    r_ok = client.post(
        "/api/v1/reports/monthly-reconciliation",
        json={
            "branch_name": "Ogijo",
            "year": 2026,
            "month": 12,
            "data": {
                "banks": [{"bank_name": "First Bank", "account_number": "201020", "opening_balance": 100000.0, "bank_charges": 1500.0, "bank_interest": 0.0, "closing_balance": 125000.0}],
                "statement_reference": "FBN-DEC-001",
                "reconciliation_notes": "Closing balance updated",
            },
        },
    )
    assert r_ok.status_code == 200

    # BM attempting to tamper with bank opening_balance rollover -> 403
    r_open_tamper = client.post(
        "/api/v1/reports/monthly-reconciliation",
        json={
            "branch_name": "Ogijo",
            "year": 2026,
            "month": 12,
            "data": {
                "banks": [{"bank_name": "First Bank", "account_number": "201020", "opening_balance": 999999.0, "closing_balance": 125000.0}],
            },
        },
    )
    assert r_open_tamper.status_code == 403

    # BM attempting to pass B/F or GL override keys -> 403
    r_bf_tamper = client.post(
        "/api/v1/reports/monthly-reconciliation",
        json={"branch_name": "Ogijo", "year": 2026, "month": 12, "data": {"overdue_bf": 1000.0}},
    )
    assert r_bf_tamper.status_code == 403

    # BM blocked when submitted or locked, allowed again when RETURNED
    tables["monthly_report_submissions"][0]["status"] = "BM_SUBMITTED"
    assert client.post(
        "/api/v1/reports/monthly-reconciliation",
        json={"branch_name": "Ogijo", "year": 2026, "month": 12, "data": {"banks": [{"bank_name": "First Bank", "account_number": "201020", "opening_balance": 100000.0, "closing_balance": 130000.0}]}},
    ).status_code == 403

    tables["monthly_report_submissions"][0]["status"] = "RETURNED"
    assert client.post(
        "/api/v1/reports/monthly-reconciliation",
        json={"branch_name": "Ogijo", "year": 2026, "month": 12, "data": {"banks": [{"bank_name": "First Bank", "account_number": "201020", "opening_balance": 100000.0, "closing_balance": 130000.0}]}},
    ).status_code == 200

    # CO & Director remain blocked (403)
    for blocked in (co, director):
        override_ctx(blocked, uow)
        assert client.post(
            "/api/v1/reports/monthly-reconciliation",
            json={"branch_name": "Ogijo", "year": 2026, "month": 12, "data": {"banks": []}},
        ).status_code == 403


# =============================================================================
# 4. Decision 2A HO Central Warehouse GRN & IN_TRANSIT Transfer Dispatch
# =============================================================================

def test_decision_2a_ho_warehouse_grn_and_in_transit_transfer_dispatch(override_ctx):
    b1_id = "11111111-1111-1111-1111-111111111111"
    b2_id = "22222222-2222-2222-2222-222222222222"
    uow = _InMemUnitOfWork({"audit_logs": []})
    po = _make_user(uid="po-1", username="proc_ho", role="Procurement Officer", branch="Head Office")
    override_ctx(po, uow)

    # Direct branch GRN must fail with 400
    r_bad_grn = client.post(
        "/api/v1/procurement/receive-stock",
        json={
            "destination_type": "BRANCH",
            "branch_id": b1_id,
            "supplier_name": "Vendor X",
            "items": [{"item_id": "itm-1", "quantity_received": 5, "unit_cost_price": 10000.0}],
        },
    )
    assert r_bad_grn.status_code == 400

    # HO Central Warehouse GRN succeeds cleanly
    with patch("api.routes.procurement.AssetInventoryService.receive_stock_batch", return_value={
        "success": True,
        "destination_type": "HO_WAREHOUSE",
        "location_name": "Head Office Central Warehouse",
        "reference_code": "GRN-001",
        "items_count": 1,
        "total_units_received": 5,
        "total_cost_value": 50000.0,
    }) as mock_grn:
        r_good_grn = client.post(
            "/api/v1/procurement/receive-stock",
            json={
                "destination_type": "HO_WAREHOUSE",
                "supplier_name": "Vendor X",
                "items": [{"item_id": "itm-1", "quantity_received": 5, "unit_cost_price": 10000.0}],
            },
        )
    assert r_good_grn.status_code == 200
    assert mock_grn.call_args.kwargs["destination_type"] == "HO_WAREHOUSE"
    assert mock_grn.call_args.kwargs["branch_id"] is None

    # Inter-branch transfer must route through IN_TRANSIT dispatch waybill
    with patch("api.routes.procurement.BranchStockService.request_inter_branch_transfer", return_value={
        "success": True,
        "dispatch_id": "disp-1",
        "waybill_code": "TRF-001",
        "status": "IN_TRANSIT",
        "source_branch_name": "Ogijo",
        "destination_branch_name": "Ikorodu",
        "lines": [{"item_id": "itm-1", "sku_code": "SKU-1", "item_name": "Solar Inverter", "quantity": 2}],
    }) as mock_trf:
        r_trf = client.post(
            "/api/v1/procurement/transfer-stock",
            json={
                "from_branch_id": b1_id,
                "to_branch_id": b2_id,
                "item_id": "itm-1",
                "quantity": 2,
                "remarks": "Rebalance inventory",
            },
        )
    assert r_trf.status_code == 200
    body_trf = r_trf.json()
    assert body_trf["status"] == "IN_TRANSIT"
    assert body_trf["waybill_code"] == "TRF-001"
    assert mock_trf.call_args.kwargs["payload"]["auto_dispatch"] is True


# =============================================================================
# 5. 5-Stage Onboarding + CO Opening Cash B/F Allocation & Double-Entry Seal
# =============================================================================

def test_five_stage_onboarding_and_co_bf_allocation_double_entry(override_ctx):
    tables: dict[str, list[dict]] = {
        "branches": [],
        "branch_onboarding_sessions": [],
        "loan_products": [{"product_id": "p-w", "name": "Weekly Business", "repayment_cycle": "Weekly", "installments": 22, "interest_rate": 10.0}],
        "app_users": [],
        "roles": [
            {"role_id": "r-co", "name": "Credit Officer"},
            {"role_id": "r-bm", "name": "Branch Manager"},
        ],
        "user_roles": [],
        "groups": [],
        "group_savings": [],
        "clients": [],
        "client_memberships": [],
        "client_statuses": [{"id": "st-loan", "name": "On Loan"}, {"id": "st-reg", "name": "Registered"}],
        "individual_savings": [],
        "internal_savings": [],
        "laps_savings": [],
        "loans": [],
        "loan_schedule": [],
        "co_cashbooks": [],
        "master_cashbook": [],
        "monthly_statement_reconciliations": [],
        "branch_bf_cutovers": [],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
        "processed_events": [],
    }
    uow = _InMemUnitOfWork(tables)
    am = _make_user(
        uid="88888888-8888-8888-8888-888888880001",
        username="am_ogun",
        role="Area Manager",
        branch="Ibadan",
        assigned_branch_ids=[],
        assigned_branches=["Ibadan Branch"],
    )

    # Stage 1: AM creates onboarding session with locked B/F
    override_ctx(am, uow)
    r_create = client.post(
        "/api/v1/onboarding/admin/sessions/create",
        json={
            "branch_name": "Ibadan Branch",
            "branch_code": "IBD",
            "contact_person": "Mrs Bamidele",
            "contact_phone": "08030001122",
            "am_locked_bf": {
                "vault_cash_bf": 250000.0,
                "bank_cash_bf": 500000.0,
                "misc_savings_bf": 15000.0,
                "laps_savings_bf": 10000.0,
                "overdue_bf": 20000.0,
                "cutover_date": "2026-12-07",
            },
        },
    )
    assert r_create.status_code == 200
    sess = r_create.json()["session"]
    token = sess["token"]
    sess_id = sess["id"]
    assert sess["payload"]["am_locked_bf"]["vault_cash_bf"] == pytest.approx(250000.0)

    # Stage 2: BM provisions 2 Credit Officers -> receives isolated CO tokens
    app.dependency_overrides[get_uow] = lambda: uow
    app.dependency_overrides.pop(get_current_user, None)
    r_co1 = client.post(f"/api/v1/onboarding/session/{token}/officers", json={"name": "Tunde Alabi", "is_misc_savings_manager": True})
    r_co2 = client.post(f"/api/v1/onboarding/session/{token}/officers", json={"name": "Ngozi Okafor", "is_misc_savings_manager": False})
    assert r_co1.status_code == 200
    assert r_co2.status_code == 200
    co1_tok = r_co1.json()["co_token"]
    co2_tok = r_co2.json()["co_token"]

    # Stage 3: Isolated CO token saves own Groups & Members (200), but B/F keys are blocked (403)
    r_co_ok = client.post(
        f"/api/v1/onboarding/officer/{co1_tok}/save-draft",
        json={
            "payload": {
                "groups": [{"group_reference": "GRP-01", "group_name": "Unity Women", "meeting_day": "Monday", "group_savings": 5000.0}],
                "members": [{"full_name": "Sadia Bello", "group_reference": "GRP-01", "savings_balance": 12000.0, "active_credit": 55000.0, "current_credit_balance": 25000.0, "loan_type": "Weekly Business"}],
            }
        },
    )
    assert r_co_ok.status_code == 200

    r_co_tamper = client.post(
        f"/api/v1/onboarding/officer/{co1_tok}/save-draft",
        json={"payload": {"groups": [], "members": [], "vault_cash_bf": 99999.0}},
    )
    assert r_co_tamper.status_code == 403

    r_co2_ok = client.post(
        f"/api/v1/onboarding/officer/{co2_tok}/save-draft",
        json={
            "payload": {
                "groups": [{"group_reference": "GRP-02", "group_name": "Victory Men", "meeting_day": "Tuesday", "group_savings": 0.0}],
                "members": [{"full_name": "Musa Danjuma", "group_reference": "GRP-02", "savings_balance": 8000.0, "active_credit": 0.0, "current_credit_balance": 0.0}],
            }
        },
    )
    assert r_co2_ok.status_code == 200

    # Stage 4: BM confirms combined totals & submits to AM (locked am_locked_bf stays intact)
    r_bm_sub = client.post(f"/api/v1/onboarding/session/{token}/bm-submit", json={"contact_person": "Mrs Bamidele"})
    assert r_bm_sub.status_code == 200

    # Stage 5: AM approves; mismatched CO cash allocation rejected (400), balanced allocation succeeds (200)
    override_ctx(am, uow)
    r_bad_alloc = client.post(
        f"/api/v1/onboarding/admin/sessions/{sess_id}/approve",
        json={
            "cutover_date": "2026-12-07",
            "co_opening_balances": [
                {"officer_name": "Tunde Alabi", "opening_balance": 100000.0},
                {"officer_name": "Ngozi Okafor", "opening_balance": 50000.0},
            ],
        },
    )
    assert r_bad_alloc.status_code == 400

    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 7)), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=None), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection", return_value=None), \
         patch("services.report_service.ReportService.save_monthly_statement_reconciliation", return_value={}):
        r_approve = client.post(
            f"/api/v1/onboarding/admin/sessions/{sess_id}/approve",
            json={
                "approval_notes": "Balanced onboarding B/F verified",
                "cutover_date": "2026-12-07",
                "co_opening_balances": [
                    {"officer_name": "Tunde Alabi", "opening_balance": 150000.0},
                    {"officer_name": "Ngozi Okafor", "opening_balance": 100000.0},
                ],
            },
        )
    assert r_approve.status_code == 200
    app_data = r_approve.json()
    assert app_data["vault_cash_bf_posted"] == pytest.approx(250000.0)
    assert app_data["bank_cash_bf_posted"] == pytest.approx(500000.0)
    assert app_data["co_opening_balances_count"] == 2

    # Verify Double-Entry DR == CR & Account 1000 / 1050 totals
    total_dr = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Debit")
    total_cr = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Credit")
    assert total_dr == pytest.approx(total_cr, abs=0.01)
    assert total_dr == pytest.approx(750000.0, abs=0.01)

    acct_1000 = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["account_code"] == "1000" and e["side"] == "Debit")
    acct_1050 = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["account_code"] == "1050" and e["side"] == "Debit")
    assert acct_1000 == pytest.approx(250000.0, abs=0.01)
    assert acct_1050 == pytest.approx(500000.0, abs=0.01)
    assert len(tables["branch_bf_cutovers"]) == 1
    assert tables["branch_bf_cutovers"][0]["status"] == "AM_SEALED"
    assert len(tables["co_cashbooks"]) == 2
    assert sum(float(cb["opening_balance"]) for cb in tables["co_cashbooks"]) == pytest.approx(250000.0, abs=0.01)


# =============================================================================
# 6. UI Zero Emoji, Zero Internal Codes, & Director Asset & Procurement Nav
# =============================================================================

def test_ui_governance_zero_emojis_zero_internal_codes_and_director_nav():
    emoji_re = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")
    internal_re = re.compile(r"BR-SAV-|BR-DASH-|FP-00|Account 1000|Account 1050")
    ui_dirs = [
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "reports",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "procurement",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "onboarding",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "admin",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "shared" / "presentation",
    ]
    for d in ui_dirs:
        for path in sorted(d.rglob("*.dart")):
            for line_no, line in enumerate(path.read_text(encoding="utf-8", errors="ignore").splitlines(), start=1):
                stripped = line.strip()
                if stripped.startswith("//") or stripped.startswith("///"):
                    continue
                assert not emoji_re.search(line), f"Forbidden emoji in {path}:{line_no} -> {stripped}"
                assert not internal_re.search(line), f"Forbidden internal identifier in {path}:{line_no} -> {stripped}"

    scaffold_txt = (ROOT_DIR / "frontend_flutter" / "lib" / "features" / "shared" / "presentation" / "co_app_scaffold.dart").read_text(encoding="utf-8")
    m = re.search(r"\} else if \(isDirector\) \{\s*navItems = \[(.*?)\];", scaffold_txt, re.S)
    assert m is not None
    assert "'Asset & Procurement'" in m.group(1)
