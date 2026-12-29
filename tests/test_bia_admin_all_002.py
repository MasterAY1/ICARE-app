"""
tests/test_bia_admin_all_002.py
Comprehensive verification suite for BIA-ADMIN-ALL-002:
1. Admin / Director Operations & Period Filtering (today, month, ytd) + BR-SAV-001/002 + Bonus Targets
2. 5-Pillar Ranking Rubric (Zero-Overdue Champion 35/35 priority, Net Member Growth, Compliance, Assets Sold, Targets)
3. Tamper-Proof B/F Governance RBAC Lockdown (CO/BM 403, AM assigned / Admin 200, Double-Entry DR == CR, Negative Carry-Forward, Admin Reversal)
4. 4-Tier Overdue & Recovery Monitor Privacy (CO client view, BM drilldown, AM & Admin strict zero-client-PII)
5. Governance Static Scans (Zero "Early Payoff", Zero internal rule codes or Account 1000/1050 in UI strings)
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
from models.user import CurrentUser
from services.bf_migration_service import BfMigrationService
from services.institution_performance_service import InstitutionPerformanceService
from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
from services.overdue_monitor_service import OverdueMonitorService


ROOT_DIR = Path(__file__).resolve().parent.parent
client = TestClient(app)


# =============================================================================
# Local Deterministic In-Memory Supabase & Ledger UnitOfWork Helper
# =============================================================================

class _InMemQuery:
    def __init__(self, tables: dict[str, list[dict]], table_name: str):
        self._tables = tables
        self._table_name = table_name
        self._filters: list[tuple[str, str, object]] = []
        self._order_col: str | None = None
        self._order_desc: bool = False
        self._limit: int | None = None
        self._range: tuple[int, int] | None = None
        self._op: str = "select"
        self._payload = None
        self._on_conflict: str | None = None

    def select(self, cols: str = "*", *args, **kwargs):
        self._op = "select"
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

    def eq(self, col: str, val):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col: str, val):
        self._filters.append(("neq", col, val))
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

    @staticmethod
    def _matches(row: dict, filters: list) -> bool:
        for op, col, val in filters:
            rv = row.get(col)
            rv_s = "" if rv is None else str(rv)
            if op == "eq" and rv_s != str(val):
                return False
            if op == "neq" and rv_s == str(val):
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
                if self._matches(existing, self._filters):
                    existing.update(self._payload or {})
                    updated.append(dict(existing))
            return SimpleNamespace(data=updated)

        matched_rows = [dict(r) for r in rows if self._matches(r, self._filters)]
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
        for idx, e in enumerate(entries):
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
        for row in self.tables.get("financial_transactions", []):
            if str(row.get("transaction_id")) == str(transaction_id):
                return FinancialTransaction(
                    transaction_id=row["transaction_id"],
                    event_id=row.get("event_id") or "",
                    posting_date=date.fromisoformat(str(row.get("posting_date"))[:10]),
                    branch_id=row.get("branch_id") or "",
                    officer_id=row.get("officer_id"),
                    narration=row.get("narration") or "",
                    reference=row.get("reference") or "",
                    status=row.get("status") or "Posted",
                    reversal_of=row.get("reversal_of"),
                    currency_code=row.get("currency_code") or "NGN",
                )
        return None

    def get_transaction_entries(self, transaction_id: str) -> list[LedgerEntry]:
        out = []
        for r in self.tables.get("financial_ledger_entries", []):
            if str(r.get("transaction_id")) == str(transaction_id):
                out.append(LedgerEntry(
                    entry_id=r.get("entry_id"),
                    transaction_id=transaction_id,
                    branch_id=r.get("branch_id") or "",
                    account_code=str(r.get("account_code")),
                    side=r["side"],
                    amount=Decimal(str(r["amount"])),
                    aggregate_type=r.get("aggregate_type") or "",
                    aggregate_id=r.get("aggregate_id") or "",
                ))
        return out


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
        full_name=f"{role} User",
        role=role,
        branch=branch,
        branch_id=branch_id,
        assigned_branch_ids=assigned_branch_ids or [],
        assigned_branches=assigned_branches or [],
        permissions=PERMISSIONS.get(role, set()) or PERMISSIONS.get("Admin", set()),
    )


def _seed_institution_tables() -> tuple[dict[str, list[dict]], dict[str, str]]:
    b1_id = "11111111-1111-1111-1111-111111110101"
    b2_id = "11111111-1111-1111-1111-111111110102"
    b3_id = "11111111-1111-1111-1111-111111110103"
    co1_id = "22222222-2222-2222-2222-222222220101"
    co2_id = "22222222-2222-2222-2222-222222220102"
    co3_id = "22222222-2222-2222-2222-222222220103"
    bm1_id = "22222222-2222-2222-2222-222222220201"
    c1_id = "33333333-3333-3333-3333-333333330101"
    c2_id = "33333333-3333-3333-3333-333333330102"
    c3_id = "33333333-3333-3333-3333-333333330103"
    c_closed_id = "33333333-3333-3333-3333-333333330104"
    l1_id = "44444444-4444-4444-4444-444444440101"
    l2_id = "44444444-4444-4444-4444-444444440102"
    l3_id = "44444444-4444-4444-4444-444444440103"
    a1_id = "55555555-5555-5555-5555-555555550101"
    a2_id = "55555555-5555-5555-5555-555555550102"

    ids = {
        "b1": b1_id,
        "b2": b2_id,
        "b3": b3_id,
        "co1": co1_id,
        "co2": co2_id,
        "co3": co3_id,
        "bm1": bm1_id,
        "c1": c1_id,
        "c2": c2_id,
        "c3": c3_id,
        "c_closed": c_closed_id,
        "l1": l1_id,
        "l2": l2_id,
        "l3": l3_id,
    }

    tables = {
        "settings": [
            {"key": "monthly_disbursement_target_co", "value": "5000000"},
            {"key": "monthly_disbursement_target_branch", "value": "20000000"},
        ],
        "branches": [
            {"branch_id": b1_id, "name": "Ogijo", "code": "OGI", "is_operational": True, "is_active": True},
            {"branch_id": b2_id, "name": "Ikorodu", "code": "IKD", "is_operational": True, "is_active": True},
            {"branch_id": b3_id, "name": "Idle Branch", "code": "IDL", "is_operational": True, "is_active": True},
            {"branch_id": "99999999-9999-9999-9999-999999999999", "name": "Head Office", "code": "HO", "is_operational": False, "is_active": True},
        ],
        "areas": [
            {"area_id": a1_id, "name": "Ogun East Area"},
            {"area_id": a2_id, "name": "Lagos North Area"},
        ],
        "area_branches": [
            {"area_id": a1_id, "branch_id": b1_id},
            {"area_id": a2_id, "branch_id": b2_id},
            {"area_id": a2_id, "branch_id": b3_id},
        ],
        "app_users": [
            {"id": co1_id, "username": "co_zero", "full_name": "Ada ZeroOverdue", "branch_id": b1_id, "is_active": True},
            {"id": co2_id, "username": "co_recov", "full_name": "Bola Recovered", "branch_id": b2_id, "is_active": True},
            {"id": co3_id, "username": "co_idle", "full_name": "Chidi Idle", "branch_id": b3_id, "is_active": True},
            {"id": bm1_id, "username": "bm_ogijo", "full_name": "BM Ogijo", "branch_id": b1_id, "is_active": True},
        ],
        "user_roles": [
            {"user_id": co1_id, "roles": {"name": "CO"}, "app_users": {"id": co1_id, "username": "co_zero", "full_name": "Ada ZeroOverdue", "branch_id": b1_id, "is_active": True}},
            {"user_id": co2_id, "roles": {"name": "CO"}, "app_users": {"id": co2_id, "username": "co_recov", "full_name": "Bola Recovered", "branch_id": b2_id, "is_active": True}},
            {"user_id": co3_id, "roles": {"name": "CO"}, "app_users": {"id": co3_id, "username": "co_idle", "full_name": "Chidi Idle", "branch_id": b3_id, "is_active": True}},
            {"user_id": bm1_id, "roles": {"name": "Branch Manager"}, "app_users": {"id": bm1_id, "username": "bm_ogijo", "full_name": "BM Ogijo", "branch_id": b1_id, "is_active": True}},
        ],
        "client_statuses": [
            {"status_id": "11111111-1111-1111-1111-111111110002", "name": "On Loan"},
            {"status_id": "11111111-1111-1111-1111-111111110007", "name": "Closed"},
            {"status_id": "11111111-1111-1111-1111-111111110009", "name": "Defaulter"},
        ],
        "clients": [
            {"client_id": c1_id, "client_code": "OGI-01-001", "name": "Kudirat Clean", "phone": "08011111111", "branch_id": b1_id, "officer_id": co1_id, "status_id": "11111111-1111-1111-1111-111111110002", "registration_date": "2026-12-07", "created_at": "2026-12-07T09:00:00Z", "is_deleted": False, "groups": {"name": "Star Group"}},
            {"client_id": c2_id, "client_code": "IKD-01-001", "name": "Musa PastOverdue", "phone": "08022222222", "branch_id": b2_id, "officer_id": co2_id, "status_id": "11111111-1111-1111-1111-111111110002", "registration_date": "2026-12-02", "created_at": "2026-12-02T09:00:00Z", "is_deleted": False, "groups": {"name": "Moon Group"}},
            {"client_id": c3_id, "client_code": "IKD-01-002", "name": "Sadiq OpenArrears", "phone": "08033333333", "branch_id": b2_id, "officer_id": co2_id, "status_id": "11111111-1111-1111-1111-111111110009", "registration_date": "2026-06-10", "created_at": "2026-06-10T09:00:00Z", "is_deleted": False, "groups": {"name": "Moon Group"}},
            {"client_id": c_closed_id, "client_code": "IKD-01-003", "name": "Closed Member", "phone": "08044444444", "branch_id": b2_id, "officer_id": co2_id, "status_id": "11111111-1111-1111-1111-111111110007", "registration_date": "2026-01-15", "created_at": "2026-01-15T09:00:00Z", "is_deleted": False, "groups": {"name": "Moon Group"}},
        ],
        "client_status_history": [
            {"client_id": c_closed_id, "new_status_id": "11111111-1111-1111-1111-111111110007", "changed_at": "2026-12-07T11:00:00Z"},
            {"client_id": c3_id, "new_status_id": "11111111-1111-1111-1111-111111110009", "changed_at": "2026-12-05T11:00:00Z"},
        ],
        "loans": [
            {
                "loan_id": l1_id,
                "branch_id": b1_id,
                "client_id": c1_id,
                "officer_id": co1_id,
                "loan_amount": 20000000.0,
                "active_credit": 22000000.0,
                "total_due": 22000000.0,
                "loan_repay": 1000000.0,
                "status": "Active",
                "disbursement_date": "2026-12-07",
                "start_date": "2026-12-07",
                "expected_end_date": "2027-06-07",
                "extra_fields": {"asset_name": "Deep Freezer"},
                "is_deleted": False,
                "loan_products": {"name": "Weekly Asset", "repayment_cycle": "Weekly", "installments": 22},
            },
            {
                "loan_id": l2_id,
                "branch_id": b2_id,
                "client_id": c2_id,
                "officer_id": co2_id,
                "loan_amount": 20000000.0,
                "active_credit": 22000000.0,
                "total_due": 22000000.0,
                "loan_repay": 1000000.0,
                "status": "Active",
                "disbursement_date": "2026-12-02",
                "start_date": "2026-12-02",
                "expected_end_date": "2027-06-02",
                "extra_fields": {},
                "is_deleted": False,
                "loan_products": {"name": "Weekly Business", "repayment_cycle": "Weekly", "installments": 22},
            },
            {
                "loan_id": l3_id,
                "branch_id": b2_id,
                "client_id": c3_id,
                "officer_id": co2_id,
                "loan_amount": 100000.0,
                "active_credit": 110000.0,
                "total_due": 110000.0,
                "loan_repay": 10000.0,
                "status": "Defaulter",
                "disbursement_date": "2026-11-01",
                "start_date": "2026-11-01",
                "expected_end_date": "2027-01-01",
                "extra_fields": {},
                "is_deleted": False,
                "loan_products": {"name": "Weekly Business", "repayment_cycle": "Weekly", "installments": 11},
            },
        ],
        "loan_repayment_schedule": [
            # B1 / l1: Due on Dec 7, fully paid on time -> 0 overdue
            {"id": "sch-1", "loan_id": l1_id, "installment_no": 1, "due_date": "2026-12-07", "expected_amount": 1000000.0, "paid_amount": 1000000.0, "status": "Paid"},
            # B2 / l2: Due on Dec 5, fully paid via recovery
            {"id": "sch-2", "loan_id": l2_id, "installment_no": 1, "due_date": "2026-12-05", "expected_amount": 1000000.0, "paid_amount": 1000000.0, "status": "Paid"},
            # B2 / l3: Due Nov 20 (past overdue > 16 days!) and Dec 7 -> 20,000 overdue
            {"id": "sch-3", "loan_id": l3_id, "installment_no": 1, "due_date": "2026-11-20", "expected_amount": 10000.0, "paid_amount": 0.0, "status": "Overdue"},
            {"id": "sch-4", "loan_id": l3_id, "installment_no": 2, "due_date": "2026-12-07", "expected_amount": 10000.0, "paid_amount": 0.0, "status": "Overdue"},
        ],
        "repayments": [
            {"id": "rep-1", "loan_id": l1_id, "branch_id": b1_id, "officer_id": co1_id, "amount_paid": 1000000.0, "date": "2026-12-07", "transaction_type": "STANDARD", "note": "On-time"},
            {"id": "rep-2", "loan_id": l2_id, "branch_id": b2_id, "officer_id": co2_id, "amount_paid": 1000000.0, "date": "2026-12-06", "transaction_type": "OVERDUE_RECOVERY", "note": "Recovered"},
        ],
        "loan_overdue_recovery_records": [
            {
                "id": "rec-1",
                "loan_id": l2_id,
                "client_id": c2_id,
                "officer_id": co2_id,
                "branch_id": b2_id,
                "recovery_date": "2026-12-06",
                "recovered_amount": 1000000.0,
                "overdue_before": 1000000.0,
                "overdue_after": 0.0,
                "recovery_type": "FULL",
            }
        ],
        "loan_payoff_excess_records": [],
        # BR-SAV-001/002: Ind(+50k -10k) + Grp(+30k -0) + Misc(+20k -5k) = 85k. LAPS (+500k -100k) MUST BE EXCLUDED!
        "individual_savings": [
            {"branch_id": b1_id, "posting_date": "2026-12-07", "deposit_amount": 50000.0, "withdrawal_amount": 10000.0},
            {"branch_id": b2_id, "posting_date": "2026-05-10", "deposit_amount": 20000.0, "withdrawal_amount": 0.0},
        ],
        "group_savings": [
            {"branch_id": b1_id, "posting_date": "2026-12-07", "deposit_amount": 30000.0, "withdrawal_amount": 0.0},
        ],
        "internal_savings": [
            {"branch_id": b1_id, "posting_date": "2026-12-07", "deposit_amount": 20000.0, "withdrawal_amount": 5000.0},
        ],
        "laps_savings": [
            {"branch_id": b1_id, "posting_date": "2026-12-07", "deposit_amount": 500000.0, "withdrawal_amount": 100000.0},
        ],
        "financial_ledger_entries": [
            {"entry_id": "le-1", "transaction_id": "tx-1", "branch_id": b1_id, "account_code": "1000", "side": "Debit", "amount": 150000.0},
            {"entry_id": "le-2", "transaction_id": "tx-1", "branch_id": b1_id, "account_code": "3100", "side": "Credit", "amount": 150000.0},
            {"entry_id": "le-3", "transaction_id": "tx-2", "branch_id": b1_id, "account_code": "1050", "side": "Debit", "amount": 600000.0},
            {"entry_id": "le-4", "transaction_id": "tx-2", "branch_id": b1_id, "account_code": "3100", "side": "Credit", "amount": 600000.0},
        ],
        "financial_transactions": [
            {"transaction_id": "tx-1", "branch_id": b1_id, "posting_date": "2026-12-07", "status": "Posted"},
            {"transaction_id": "tx-2", "branch_id": b1_id, "posting_date": "2026-12-07", "status": "Posted"},
        ],
        "branch_asset_inventory": [],
        "asset_sales_orders": [],
        "asset_procurement_orders": [],
        "cash_and_carry_sales": [
            {"id": "cc-1", "branch_id": b1_id, "officer_id": co1_id, "sale_date": "2026-12-07", "total_amount": 85000.0, "quantity": 1}
        ],
        "monthly_report_submissions": [],
        "monthly_statement_reconciliations": [],
        "master_cashbook": [],
        "co_cashbooks": [],
        "audit_logs": [],
        "branch_bf_cutovers": [],
    }
    return tables, ids


@pytest.fixture
def override_ctx():
    def _apply(user: CurrentUser, uow):
        app.dependency_overrides[get_current_user] = lambda: user
        app.dependency_overrides[get_uow] = lambda: uow

    yield _apply
    app.dependency_overrides.clear()


# =============================================================================
# 1. Admin Dashboard Period Windows (today | month | ytd), BR-SAV & Targets
# =============================================================================

def test_admin_operations_period_windows_br_sav_and_targets(override_ctx):
    tables, _ = _seed_institution_tables()
    uow = _InMemUnitOfWork(tables)
    admin = _make_user(uid="90000000-0000-0000-0000-000000000001", username="admin_ho", role="Admin", branch="All Branches")
    override_ctx(admin, uow)

    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 7)), \
         patch("services.business_date_service.BusinessDateService.get_branch_closures", return_value=[]):
        # Today (2026-12-07): LAPS excluded -> Net Savings = (50k-10k) + 30k + (20k-5k) = 85,000
        res_today = client.get("/api/v1/admin/dashboard/operations", params={"period": "today", "business_date": "2026-12-07"})
        assert res_today.status_code == 200
        d_today = res_today.json()
        assert d_today["period_meta"]["period"] == "today"
        assert d_today["period_meta"]["start_date"] == "2026-12-07"
        assert d_today["period_meta"]["end_date"] == "2026-12-07"
        assert d_today["overview"]["net_savings"] == pytest.approx(85000.0, abs=0.01)
        assert d_today["overview"]["vault_cash_balance"] == pytest.approx(150000.0, abs=0.01)
        assert d_today["overview"]["bank_cash_balance"] == pytest.approx(600000.0, abs=0.01)
        assert d_today["overview"]["new_members_registered"] == 1  # c1 registered Dec 7
        assert d_today["overview"]["closed_members"] == 1  # c_closed transitioned Dec 7
        assert d_today["show_bonus_targets"] is False
        assert d_today["bonus_targets"] is None

        # Month (Dec 2026): includes c2 registered Dec 2 -> 2 new members
        res_month = client.get("/api/v1/admin/dashboard/operations", params={"period": "month", "year": 2026, "month": 12, "business_date": "2026-12-07"})
        assert res_month.status_code == 200
        d_month = res_month.json()
        assert d_month["period_meta"]["period"] == "month"
        assert d_month["period_meta"]["start_date"] == "2026-12-01"
        assert d_month["overview"]["new_members_registered"] == 2
        assert d_month["overview"]["net_savings"] == pytest.approx(85000.0, abs=0.01)

        # YTD (Jan 1 - Dec 31, 2026): includes May individual savings (+20k) -> 105,000 & 4 members registered across 2026
        res_ytd = client.get("/api/v1/admin/dashboard/operations", params={"period": "ytd", "year": 2026, "business_date": "2026-12-07"})
        assert res_ytd.status_code == 200
        d_ytd = res_ytd.json()
        assert d_ytd["period_meta"]["period"] == "ytd"
        assert d_ytd["period_meta"]["start_date"] == "2026-01-01"
        assert d_ytd["period_meta"]["end_date"] == "2026-12-31"
        assert d_ytd["overview"]["net_savings"] == pytest.approx(105000.0, abs=0.01)
        assert d_ytd["overview"]["new_members_registered"] == 4

        # Finance Manager / Account Manager (HO-FIN) sees salary-linked bonus targets
        acct_mgr = _make_user(uid="90000000-0000-0000-0000-000000000002", username="finance_ho", role="Account Manager", branch="Head Office")
        override_ctx(acct_mgr, uow)
        res_fin = client.get("/api/v1/admin/dashboard/operations", params={"period": "today", "business_date": "2026-12-07"})
        assert res_fin.status_code == 200
        d_fin = res_fin.json()
        assert d_fin["show_bonus_targets"] is True
        assert d_fin["bonus_targets"]["co_monthly_target"] == pytest.approx(5000000.0, abs=0.01)
        assert d_fin["bonus_targets"]["branch_monthly_target"] == pytest.approx(20000000.0, abs=0.01)


# =============================================================================
# 2. 5-Pillar Ranking Rubric & Zero-Overdue Champion Priority
# =============================================================================

def test_five_pillar_ranking_zero_overdue_champion_and_zero_fallback():
    p1_champ, _, tier_c, _, is_champ = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=0.0,
        overdue_recovered=0.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=20000000.0,
        par_pct=0.0,
    )
    assert is_champ is True
    assert tier_c == "ZERO_OVERDUE_CHAMPION"
    assert p1_champ == 25.0

    # Branch/officer that had overdues and recovered 100% down to ₦0 earns full 25.0 (FULLY_RECOVERED)
    p1_rec, _, tier_r, rec_rate, is_champ_r = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=0.0,
        overdue_recovered=500000.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=20000000.0,
        par_pct=0.0,
    )
    assert is_champ_r is False
    assert tier_r == "FULLY_RECOVERED"
    assert rec_rate == 100.0
    assert p1_rec == 25.0
    assert p1_champ == p1_rec

    # Branch/officer with ANY unpaid overdue remaining is capped at <= 18.0
    p1_open, _, tier_o, _, is_champ_o = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=True,
        overdue_amount=100000.0,
        overdue_recovered=300000.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=5000000.0,
        par_pct=2.0,
    )
    assert is_champ_o is False
    assert tier_o == "RECOVERING"
    assert p1_open <= 18.0

    # Zero-activity entity receives exact 0.0 (zero fabricated baseline score)
    p1_idle, _, tier_idle, _, _ = InstitutionPerformanceService._score_overdue_and_recovery(
        has_portfolio=False,
        overdue_amount=0.0,
        overdue_recovered=0.0,
        defaulters_count=0,
        period_new_overdues=0.0,
        active_credit_book=0.0,
        par_pct=0.0,
    )
    assert p1_idle == 0.0
    assert tier_idle == "INACTIVE"

    # Full branch rankings end-to-end across active branches + idle branch
    tables, ids = _seed_institution_tables()
    uow = _InMemUnitOfWork(tables)
    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 7)):
        b_res = InstitutionPerformanceService.get_branch_performance_rankings(
            uow, year=2026, month=12, period="month", business_date="2026-12-07"
        )
    by_bid = {r["branch_id"]: r for r in b_res["rankings"]}
    assert by_bid[ids["b1"]]["zero_overdue_champion"] is True
    assert by_bid[ids["b1"]]["rank"] == 1
    assert by_bid[ids["b1"]]["scorecard"]["overdue_recovery_score"] == 25.0
    assert by_bid[ids["b2"]]["zero_overdue_champion"] is False
    assert by_bid[ids["b2"]]["scorecard"]["overdue_recovery_score"] <= 18.0
    assert by_bid[ids["b1"]]["composite_score"] > by_bid[ids["b2"]]["composite_score"]
    assert by_bid[ids["b3"]]["composite_score"] == 0.0


# =============================================================================
# 3. Tamper-Proof B/F Governance RBAC Lockdown & Double-Entry Cutover Journal
# =============================================================================

@pytest.mark.parametrize("role_name", ["CO", "Branch Manager"])
def test_bf_rbac_lockdown_blocks_co_and_bm_with_403(override_ctx, role_name):
    tables, ids = _seed_institution_tables()
    uow = _InMemUnitOfWork(tables)
    actor = _make_user(
        uid=ids["bm1"] if role_name == "Branch Manager" else ids["co1"],
        username="locked_actor",
        role=role_name,
        branch="Ogijo",
        branch_id=ids["b1"],
    )
    override_ctx(actor, uow)

    with patch("services.business_date_service.BusinessDateService.get_business_date", return_value=date(2026, 12, 7)), \
         patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")):
        # 1. CO Cashbook EOD opening balance mutation blocked (403)
        tables["co_cashbooks"].append({"branch_id": ids["b1"], "officer_id": ids["co1"], "date": "2026-12-07", "opening_balance": 1000.0, "status": "Open"})
        with patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "PROCEED"}):
            r_cb = client.post(
                "/api/v1/co/cashbook/eod-adjustments",
                json={"date": "2026-12-07", "officer": "co_zero", "opening_balance": 99999.0, "idempotency_key": f"lockdown-{role_name}"},
            )
        assert r_cb.status_code == 403

        # 2. Monthly Reconciliation B/F mutation blocked (403)
        r_rep = client.post(
            "/api/v1/reports/monthly-reconciliation",
            json={"branch_name": "Ogijo", "year": 2026, "month": 12, "data": {"cash_in_hand_bf": 50000.0}},
        )
        assert r_rep.status_code == 403

        # 3. Onboarding B/F Excel upload blocked (403)
        r_onb = client.post(
            "/api/v1/onboarding/session/fake-token/upload-excel",
            files={"file": ("bf.xlsx", b"dummy", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")},
        )
        assert r_onb.status_code == 403

        # 4. B/F Cutover Workbench endpoints blocked (403)
        assert client.get("/api/v1/bf-governance/overview").status_code == 403
        assert client.post("/api/v1/bf-governance/seal", json={"branch_id": ids["b1"], "cutover_date": "2026-12-07", "vault_cash_bf": 5000}).status_code == 403
        assert client.post("/api/v1/bf-governance/cut-1/reverse", json={"reason": "Should fail"}).status_code == 403


def test_bf_cutover_double_entry_negative_carry_forward_and_admin_reversal(override_ctx):
    tables, ids = _seed_institution_tables()
    tables["financial_ledger_entries"] = []
    tables["financial_transactions"] = []
    uow = _InMemUnitOfWork(tables)

    am_user = _make_user(
        uid="88888888-8888-8888-8888-888888880001",
        username="am_ogun",
        role="Area Manager",
        branch="Ogijo",
        branch_id=ids["b1"],
        assigned_branch_ids=[ids["b1"]],
        assigned_branches=["Ogijo"],
    )
    admin_user = _make_user(
        uid="90000000-0000-0000-0000-000000000001",
        username="admin_ho",
        role="Admin",
        branch="All Branches",
    )

    # AM cannot touch unassigned branch b2
    override_ctx(am_user, uow)
    r_unassigned = client.post(
        "/api/v1/bf-governance/seal",
        json={"branch_id": ids["b2"], "cutover_date": "2026-12-07", "vault_cash_bf": 10000.0},
    )
    assert r_unassigned.status_code == 403

    # AM seals assigned branch b1 with negative excess-banked Vault Cash (-45,000) & positive Bank (+350,000)
    with patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=None), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection", return_value=None), \
         patch("services.report_service.ReportService.save_monthly_statement_reconciliation", return_value={}):
        r_seal = client.post(
            "/api/v1/bf-governance/seal",
            json={
                "branch_id": ids["b1"],
                "cutover_date": "2026-12-07",
                "vault_cash_bf": -45000.0,
                "bank_cash_bf": 350000.0,
                "overdue_bf": 12000.0,
                "co_opening_balances": [{"officer_id": ids["co1"], "officer_name": "Ada ZeroOverdue", "opening_balance": 0.0}],
                "notes": "Verified paper cutover",
            },
        )
    assert r_seal.status_code == 200
    cut_id = r_seal.json()["cutover_id"]

    # Double-entry invariant DR == CR & Vault Account 1000 net is -45,000 (negative carry-forward preserved)
    debits = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Debit")
    credits = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Credit")
    assert debits == pytest.approx(credits, abs=0.01)
    assert debits == pytest.approx(395000.0, abs=0.01)
    vault_net = sum(
        float(e["amount"]) if e["side"] == "Debit" else -float(e["amount"])
        for e in tables["financial_ledger_entries"]
        if str(e["account_code"]) == "1000"
    )
    assert vault_net == pytest.approx(-45000.0, abs=0.01)

    # Duplicate active seal on same branch & date is rejected
    r_dup = client.post(
        "/api/v1/bf-governance/seal",
        json={"branch_id": ids["b1"], "cutover_date": "2026-12-07", "vault_cash_bf": 1000.0},
    )
    assert r_dup.status_code == 400

    # AM cannot reverse a sealed cutover (403)
    assert client.post(f"/api/v1/bf-governance/{cut_id}/reverse", json={"reason": "Attempt AM reversal"}).status_code == 403

    # Admin reverses symmetrically -> Account 1000 & 1050 return to 0.0 while DR == CR holds
    override_ctx(admin_user, uow)
    with patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=None), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection", return_value=None):
        r_rev = client.post(f"/api/v1/bf-governance/{cut_id}/reverse", json={"reason": "Correction of paper B/F ledger balance"})
    assert r_rev.status_code == 200
    assert r_rev.json()["status"] == "REVERSED"

    debits_after = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Debit")
    credits_after = sum(float(e["amount"]) for e in tables["financial_ledger_entries"] if e["side"] == "Credit")
    assert debits_after == pytest.approx(credits_after, abs=0.01)
    vault_net_after = sum(
        float(e["amount"]) if e["side"] == "Debit" else -float(e["amount"])
        for e in tables["financial_ledger_entries"]
        if str(e["account_code"]) == "1000"
    )
    assert vault_net_after == pytest.approx(0.0, abs=0.01)

    # Verify MasterCashbookProjectionBuilder preserves negative excess-banked closing balance on next day
    tables["master_cashbook"] = [
        {"branch_id": ids["b1"], "date": "2026-12-04", "opening_balance": 0.0, "total_inflows": 10000.0, "total_outflows": 55000.0, "closing_balance": -45000.0, "status": "Closed"}
    ]
    tables["repayments"] = []
    tables["loans"] = []
    tables["individual_savings"] = []
    tables["group_savings"] = []
    tables["laps_savings"] = []
    tables["financial_ledger_entries"] = []
    tables["financial_transactions"] = []
    with patch("services.business_date_service.BusinessDateService.get_previous_working_day", return_value=date(2026, 12, 4)), \
         patch("services.business_date_service.BusinessDateService.is_working_day", return_value=(True, "Open")):
        proj = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, ids["b1"], date(2026, 12, 7))
    assert proj["opening_balance"] == pytest.approx(-45000.0, abs=0.01)


# =============================================================================
# 4. 4-Tier Overdue & Recovery Monitor Privacy & Scoping
# =============================================================================

def _contains_forbidden_client_keys(node, forbidden_keys: set[str]) -> list[str]:
    found = []
    if isinstance(node, dict):
        for k, v in node.items():
            if k in forbidden_keys:
                found.append(k)
            found.extend(_contains_forbidden_client_keys(v, forbidden_keys))
    elif isinstance(node, list):
        for item in node:
            found.extend(_contains_forbidden_client_keys(item, forbidden_keys))
    return found


def test_overdue_monitor_four_tier_rbac_and_strict_am_admin_privacy(override_ctx):
    tables, ids = _seed_institution_tables()
    uow = _InMemUnitOfWork(tables)

    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 7)):
        # Tier 1: CO -> sees own client/loan rows ONLY (no other officer's clients)
        co2 = _make_user(uid=ids["co2"], username="co_recov", role="CO", branch="Ikorodu", branch_id=ids["b2"])
        override_ctx(co2, uow)
        r_co = client.get("/api/v1/overdues/monitor", params={"period": "month", "year": 2026, "month": 12, "business_date": "2026-12-07"})
        assert r_co.status_code == 200
        d_co = r_co.json()
        assert d_co["granularity"] == "CLIENT"
        assert d_co["client_details_included"] is True
        assert len(d_co["clients"]) >= 1
        assert all(c["officer_id"] == ids["co2"] for c in d_co["clients"])

        # Tier 2: Branch Manager -> BRANCH_OFFICER_CLIENT with branch -> officer -> client breakdown
        bm1 = _make_user(uid=ids["bm1"], username="bm_ogijo", role="Branch Manager", branch="Ogijo", branch_id=ids["b1"])
        override_ctx(bm1, uow)
        r_bm = client.get("/api/v1/overdues/monitor", params={"period": "month", "year": 2026, "month": 12, "business_date": "2026-12-07"})
        assert r_bm.status_code == 200
        d_bm = r_bm.json()
        assert d_bm["granularity"] == "BRANCH_OFFICER_CLIENT"
        assert d_bm["client_details_included"] is True
        assert all(b["branch_id"] == ids["b1"] for b in d_bm["branches"])

        # Tier 3: Area Manager -> BRANCH_OFFICER, zero client PII anywhere
        am = _make_user(
            uid="88888888-8888-8888-8888-888888880001",
            username="am_lagos",
            role="Area Manager",
            branch="Ikorodu",
            assigned_branch_ids=[ids["b2"]],
            assigned_branches=["Ikorodu"],
        )
        override_ctx(am, uow)
        r_am = client.get("/api/v1/overdues/monitor", params={"period": "month", "year": 2026, "month": 12, "business_date": "2026-12-07"})
        assert r_am.status_code == 200
        d_am = r_am.json()
        assert d_am["granularity"] == "BRANCH_OFFICER"
        assert d_am["client_details_included"] is False
        assert d_am["clients"] == []
        assert [b["branch_id"] for b in d_am["branches"]] == [ids["b2"]]
        pii_am = _contains_forbidden_client_keys(
            {"branches": d_am["branches"], "officers": d_am["officers"]},
            {"client_name", "client_code", "phone", "group_name", "loans", "past_defaults_count"},
        )
        assert pii_am == []

        # Tier 4: Admin / Director -> INSTITUTION_BRANCH_OFFICER, all branches -> officers ONLY, zero client PII
        for ho_role in ("Admin", "Director"):
            ho_user = _make_user(uid="90000000-0000-0000-0000-000000000001", username="ho_exec", role=ho_role, branch="All Branches")
            override_ctx(ho_user, uow)
            r_ho = client.get("/api/v1/overdues/monitor", params={"period": "month", "year": 2026, "month": 12, "business_date": "2026-12-07"})
            assert r_ho.status_code == 200
            d_ho = r_ho.json()
            assert d_ho["granularity"] == "INSTITUTION_BRANCH_OFFICER"
            assert d_ho["client_details_included"] is False
            assert d_ho["clients"] == []
            assert len(d_ho["branches"]) == 3
            pii_ho = _contains_forbidden_client_keys(
                {"branches": d_ho["branches"], "officers": d_ho["officers"]},
                {"client_name", "client_code", "phone", "group_name", "loans", "past_defaults_count"},
            )
            assert pii_ho == []


# =============================================================================
# 5. Governance Static Scans (Zero "Early Payoff", Zero Internal UI Leakage)
# =============================================================================

def test_governance_zero_early_payoff_and_no_internal_codes_in_ui():
    payoff_pattern = re.compile(r"(early payoff|early full payoff|early loan payoff|paid off early|active vs payoffs)", re.IGNORECASE)
    checked_paths = [
        ROOT_DIR / "api" / "routes" / "admin" / "dashboard.py",
        ROOT_DIR / "services" / "institution_performance_service.py",
        ROOT_DIR / "services" / "overdue_monitor_service.py",
        ROOT_DIR / "services" / "bf_migration_service.py",
    ]
    admin_dart_dir = ROOT_DIR / "frontend_flutter" / "lib" / "features" / "admin"
    checked_paths.extend(sorted(admin_dart_dir.rglob("*.dart")))

    for path in checked_paths:
        text = path.read_text(encoding="utf-8", errors="ignore")
        assert not payoff_pattern.search(text), f"Forbidden Early Payoff reference found in {path}"

    # UI string literal check: zero BR-SAV-*, BR-DASH-*, FP-00*, Account 1000, Account 1050 in updated UI modules
    ui_leak_pattern = re.compile(r"BR-SAV-|BR-DASH-|FP-00|Account 1000|Account 1050")
    ui_dirs = [
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "admin",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "bm",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "reports",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "shared" / "presentation",
    ]
    ui_files = [
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "co" / "presentation" / "daily_cashbook_screen.dart",
        ROOT_DIR / "frontend_flutter" / "lib" / "features" / "co" / "presentation" / "portfolio_overview_screen.dart",
    ]
    for d in ui_dirs:
        ui_files.extend(sorted(d.rglob("*.dart")))

    for path in ui_files:
        for line_no, line in enumerate(path.read_text(encoding="utf-8", errors="ignore").splitlines(), start=1):
            stripped = line.strip()
            if stripped.startswith("//") or stripped.startswith("///"):
                continue
            assert not ui_leak_pattern.search(line), f"Forbidden internal identifier in UI file {path}:{line_no} -> {stripped}"
