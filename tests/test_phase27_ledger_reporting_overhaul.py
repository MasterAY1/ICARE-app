"""
tests/test_phase27_ledger_reporting_overhaul.py

Pure-backend verification suite for BIA-PHASE27-LEDGER-SOT:
- ZERO live Supabase access (uses faithful in-memory double-entry ledger mock).
- Exercises real FinancialPostingEngine, CoCashbookProjectionBuilder,
  MasterCashbookProjectionBuilder, OverdueReclassificationService,
  OverdueMetricsService, FiscalCloseService, and ReportService.
"""
from __future__ import annotations

import copy
import re
import uuid
from datetime import date, timedelta
from decimal import Decimal
from types import SimpleNamespace
from typing import Any, Dict, List, Optional

import fitz
import pytest

from domain.entities.event_store import DomainEvent
from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
from services.fiscal_close_service import FiscalCloseService
from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
from services.overdue_metrics_service import OverdueMetricsService
from services.overdue_reclassification_service import OverdueReclassificationService
from services.posting_engine import FinancialPostingEngine
from services.report_service import ReportService


# -----------------------------------------------------------------------------
# In-memory Supabase / UoW double-entry ledger mock
# -----------------------------------------------------------------------------

def _cmp_val(actual: Any, target: Any) -> tuple[Any, Any]:
    if actual is None:
        return None, target
    if isinstance(actual, (int, float)) and isinstance(target, (int, float)):
        return float(actual), float(target)
    return str(actual), str(target)


class _FakeQuery:
    def __init__(self, db: "_FakeDB", table: str):
        self.db = db
        self.table = table
        self._op = "select"
        self._select_expr = "*"
        self._filters: List[Any] = []
        self._order_col: Optional[str] = None
        self._order_desc = False
        self._limit: Optional[int] = None
        self._range: Optional[tuple[int, int]] = None
        self._payload: Any = None
        self._on_conflict: Optional[str] = None

    def select(self, expr: str = "*", *args, **kwargs):
        self._op = "select"
        self._select_expr = expr or "*"
        return self

    def insert(self, data: Any):
        self._op = "insert"
        self._payload = data
        return self

    def upsert(self, data: Any, on_conflict: Optional[str] = None):
        self._op = "upsert"
        self._payload = data
        self._on_conflict = on_conflict
        return self

    def update(self, data: Any):
        self._op = "update"
        self._payload = data
        return self

    def delete(self):
        self._op = "delete"
        return self

    def eq(self, col: str, val: Any):
        self._filters.append(("eq", col, val))
        return self

    def neq(self, col: str, val: Any):
        self._filters.append(("neq", col, val))
        return self

    def in_(self, col: str, vals: Any):
        self._filters.append(("in", col, list(vals or [])))
        return self

    def gte(self, col: str, val: Any):
        self._filters.append(("gte", col, val))
        return self

    def lte(self, col: str, val: Any):
        self._filters.append(("lte", col, val))
        return self

    def gt(self, col: str, val: Any):
        self._filters.append(("gt", col, val))
        return self

    def lt(self, col: str, val: Any):
        self._filters.append(("lt", col, val))
        return self

    def is_(self, col: str, val: Any):
        self._filters.append(("is", col, val))
        return self

    def order(self, col: str, desc: bool = False):
        self._order_col = col
        self._order_desc = bool(desc)
        return self

    def limit(self, n: int):
        self._limit = int(n)
        return self

    def range(self, start: int, end: int):
        self._range = (int(start), int(end))
        return self

    def _hydrate(self, row: dict) -> dict:
        out = copy.deepcopy(row)
        expr = self._select_expr or ""
        if self.table == "financial_ledger_entries" and "financial_transactions" in expr:
            tx = self.db.tx_by_id.get(str(out.get("transaction_id") or ""))
            if tx is not None:
                tx_copy = copy.deepcopy(tx)
                if "event_store" in expr:
                    ev = self.db.ev_by_id.get(str(tx_copy.get("event_id") or ""))
                    tx_copy["event_store"] = copy.deepcopy(ev) if ev is not None else None
                out["financial_transactions"] = tx_copy
            else:
                out["financial_transactions"] = None
        elif self.table == "financial_transactions":
            if "event_store" in expr:
                ev = self.db.ev_by_id.get(str(out.get("event_id") or ""))
                out["event_store"] = copy.deepcopy(ev) if ev is not None else None
            if "financial_ledger_entries" in expr:
                tid = str(out.get("transaction_id") or "")
                out["financial_ledger_entries"] = [
                    copy.deepcopy(e)
                    for e in self.db.tables["financial_ledger_entries"]
                    if str(e.get("transaction_id") or "") == tid
                ]
        elif self.table == "user_roles":
            if "roles" in expr:
                role = self.db.roles_by_id.get(str(out.get("role_id") or ""))
                out["roles"] = copy.deepcopy(role) if role is not None else {}
            if "app_users" in expr:
                usr = self.db.users_by_id.get(str(out.get("user_id") or ""))
                out["app_users"] = copy.deepcopy(usr) if usr is not None else {}
        elif self.table == "loans" and "loan_products" in expr:
            lp = self.db.products_by_id.get(str(out.get("product_id") or ""))
            out["loan_products"] = copy.deepcopy(lp) if lp is not None else {}
        return out

    @staticmethod
    def _extract_path(row: dict, path: str) -> Any:
        cur: Any = row
        for part in path.split("."):
            if isinstance(cur, list):
                cur = cur[0] if cur else None
            if not isinstance(cur, dict):
                return None
            cur = cur.get(part)
        return cur

    def _matches(self, row: dict) -> bool:
        for op, col, val in self._filters:
            actual = self._extract_path(row, col)
            if op == "eq":
                a, b = _cmp_val(actual, val)
                if a != b:
                    return False
            elif op == "neq":
                a, b = _cmp_val(actual, val)
                if a == b:
                    return False
            elif op == "is":
                if val in ("null", None):
                    if actual is not None:
                        return False
                elif actual != val:
                    return False
            elif op == "in":
                if actual is None or str(actual) not in {str(v) for v in val}:
                    return False
            elif op in ("gte", "lte", "gt", "lt"):
                if actual is None:
                    return False
                a, b = _cmp_val(actual, val)
                if op == "gte" and not (a >= b):
                    return False
                if op == "lte" and not (a <= b):
                    return False
                if op == "gt" and not (a > b):
                    return False
                if op == "lt" and not (a < b):
                    return False
        return True

    def execute(self):
        tbl = self.db.tables.setdefault(self.table, [])
        if self._op == "insert":
            recs = self._payload if isinstance(self._payload, list) else [self._payload]
            inserted = []
            for r in recs:
                rc = copy.deepcopy(r)
                self.db.append_row(self.table, rc)
                inserted.append(rc)
            return SimpleNamespace(data=inserted)

        if self._op == "upsert":
            recs = self._payload if isinstance(self._payload, list) else [self._payload]
            conflict_cols = [c.strip() for c in (self._on_conflict or "").split(",") if c.strip()]
            out = []
            for r in recs:
                rc = copy.deepcopy(r)
                existing_idx = None
                if conflict_cols:
                    for i, cur in enumerate(tbl):
                        if all(str(cur.get(c)) == str(rc.get(c)) for c in conflict_cols):
                            existing_idx = i
                            break
                if existing_idx is not None:
                    tbl[existing_idx].update(rc)
                    self.db._reindex(self.table, tbl[existing_idx])
                    out.append(copy.deepcopy(tbl[existing_idx]))
                else:
                    self.db.append_row(self.table, rc)
                    out.append(rc)
            return SimpleNamespace(data=out)

        if self._op == "update":
            updated = []
            for row in tbl:
                if self._matches(row):
                    row.update(copy.deepcopy(self._payload))
                    self.db._reindex(self.table, row)
                    updated.append(copy.deepcopy(row))
            return SimpleNamespace(data=updated)

        if self._op == "delete":
            kept, removed = [], []
            for row in tbl:
                if self._matches(row):
                    removed.append(copy.deepcopy(row))
                else:
                    kept.append(row)
            self.db.tables[self.table] = kept
            return SimpleNamespace(data=removed)

        # SELECT
        hydrated = [self._hydrate(r) for r in tbl]
        if self.table == "financial_ledger_entries" and "financial_transactions!inner" in self._select_expr:
            hydrated = [r for r in hydrated if isinstance(r.get("financial_transactions"), dict)]
        if self.table == "financial_transactions" and "event_store!inner" in self._select_expr:
            hydrated = [r for r in hydrated if isinstance(r.get("event_store"), dict)]
        if self.table == "user_roles" and "app_users!inner" in self._select_expr:
            hydrated = [r for r in hydrated if r.get("app_users")]
        rows = [r for r in hydrated if self._matches(r)]
        if self._order_col:
            rows.sort(key=lambda r: str(r.get(self._order_col) or ""), reverse=self._order_desc)
        if self._range is not None:
            s, e = self._range
            rows = rows[s : e + 1]
        elif self._limit is not None:
            rows = rows[: self._limit]
        return SimpleNamespace(data=rows)


class _FakeRPC:
    def __init__(self, db: "_FakeDB", fn_name: str, params: dict):
        self.db = db
        self.fn_name = fn_name
        self.params = params or {}

    def execute(self):
        if self.fn_name in ("atomic_execute_branch_treasury_ops", "atomic_execute_operations"):
            ops = self.params.get("p_operations") or []
            for op in ops:
                op_type = op.get("type")
                table = op.get("table")
                rec = copy.deepcopy(op.get("record") or {})
                if op_type == "insert" and table:
                    if table == "fiscal_year_closes":
                        for cur in self.db.tables.setdefault("fiscal_year_closes", []):
                            if (
                                str(cur.get("branch_id")) == str(rec.get("branch_id"))
                                and int(cur.get("fiscal_year")) == int(rec.get("fiscal_year"))
                            ):
                                raise ValueError("duplicate key violates unique constraint fiscal_year_closes")
                    self.db.append_row(table, rec)
                elif op_type == "post_financial_transaction":
                    hdr = copy.deepcopy(rec.get("header_payload") or {})
                    ents = copy.deepcopy(rec.get("entries_payload") or [])
                    dr = sum(Decimal(str(e["amount"])) for e in ents if str(e.get("side")).lower() == "debit")
                    cr = sum(Decimal(str(e["amount"])) for e in ents if str(e.get("side")).lower() == "credit")
                    assert dr == cr, f"Unbalanced RPC journal entry: DR {dr} != CR {cr}"
                    tid = str(hdr.get("transaction_id") or uuid.uuid4())
                    hdr["transaction_id"] = tid
                    self.db.append_row("financial_transactions", hdr)
                    for e in ents:
                        e["entry_id"] = str(uuid.uuid4())
                        e["transaction_id"] = tid
                        e["amount"] = float(e["amount"])
                        self.db.append_row("financial_ledger_entries", e)
            return SimpleNamespace(data={"success": True})
        if self.fn_name == "get_account_1050_bank_balance":
            bid = str(self.params.get("p_branch_id") or "")
            bal = Decimal("0.00")
            for e in self.db.tables.get("financial_ledger_entries", []):
                if bid and str(e.get("branch_id")) != bid:
                    continue
                if str(e.get("account_code")) in ("1050", "1051", "1052"):
                    amt = Decimal(str(e.get("amount")))
                    bal += amt if str(e.get("side")).lower() == "debit" else -amt
            return SimpleNamespace(data=float(bal))
        return SimpleNamespace(data=None)


class _FakeDB:
    def __init__(self):
        self.tables: Dict[str, List[dict]] = {
            "branches": [],
            "areas": [],
            "app_users": [],
            "roles": [],
            "user_roles": [],
            "loan_products": [],
            "groups": [],
            "clients": [],
            "loans": [],
            "loan_schedule": [],
            "repayments": [],
            "individual_savings": [],
            "group_savings": [],
            "loan_payoff_excess_records": [],
            "loan_overdue_recovery_records": [],
            "event_store": [],
            "financial_transactions": [],
            "financial_ledger_entries": [],
            "co_cashbooks": [],
            "master_cashbook": [],
            "monthly_statement_reconciliations": [],
            "fiscal_year_closes": [],
            "audit_logs": [],
            "treasury_transactions": [],
            "branch_treasury_requests": [],
            "business_dates": [],
            "holidays": [],
        }
        self.tx_by_id: Dict[str, dict] = {}
        self.ev_by_id: Dict[str, dict] = {}
        self.roles_by_id: Dict[str, dict] = {}
        self.users_by_id: Dict[str, dict] = {}
        self.products_by_id: Dict[str, dict] = {}

    def _reindex(self, table: str, row: dict):
        if table == "financial_transactions" and row.get("transaction_id"):
            self.tx_by_id[str(row["transaction_id"])] = row
        elif table == "event_store" and row.get("event_id"):
            self.ev_by_id[str(row["event_id"])] = row
        elif table == "roles" and row.get("id"):
            self.roles_by_id[str(row["id"])] = row
        elif table == "app_users" and row.get("id"):
            self.users_by_id[str(row["id"])] = row
        elif table == "loan_products" and row.get("product_id"):
            self.products_by_id[str(row["product_id"])] = row

    def append_row(self, table: str, row: dict):
        self.tables.setdefault(table, []).append(row)
        self._reindex(table, row)

    def table(self, name: str) -> _FakeQuery:
        return _FakeQuery(self, name)

    def rpc(self, fn_name: str, params: Optional[dict] = None) -> _FakeRPC:
        return _FakeRPC(self, fn_name, params or {})


class _FakeLedgerRepo:
    def __init__(self, db: _FakeDB):
        self.db = db

    def create_transaction(self, tx, entries) -> str:
        tid = str(uuid.uuid4())
        dr = sum(Decimal(str(e.amount)) for e in entries if str(e.side).lower() == "debit")
        cr = sum(Decimal(str(e.amount)) for e in entries if str(e.side).lower() == "credit")
        assert dr == cr, f"Ledger transaction unbalanced: DR {dr} != CR {cr}"
        hdr = {
            "transaction_id": tid,
            "event_id": tx.event_id,
            "posting_date": tx.posting_date.isoformat() if isinstance(tx.posting_date, date) else str(tx.posting_date)[:10],
            "branch_id": str(tx.branch_id),
            "officer_id": str(tx.officer_id) if tx.officer_id else None,
            "narration": tx.narration,
            "reference": tx.reference,
            "status": tx.status or "Posted",
            "reversal_of": tx.reversal_of,
            "currency_code": "NGN",
        }
        self.db.append_row("financial_transactions", hdr)
        for e in entries:
            self.db.append_row(
                "financial_ledger_entries",
                {
                    "entry_id": str(uuid.uuid4()),
                    "transaction_id": tid,
                    "branch_id": str(e.branch_id),
                    "account_code": str(e.account_code),
                    "side": str(e.side),
                    "amount": float(e.amount),
                    "aggregate_type": e.aggregate_type,
                    "aggregate_id": e.aggregate_id,
                },
            )
        return tid


class _FakeEventStoreRepo:
    def __init__(self, db: _FakeDB):
        self.db = db

    def is_processed(self, event_id: str, consumer: str = "") -> bool:
        ev = self.db.ev_by_id.get(str(event_id))
        return bool(ev and ev.get("status") == "Completed")

    def save_event(self, event: DomainEvent):
        if str(event.event_id) not in self.db.ev_by_id:
            self.db.append_row(
                "event_store",
                {
                    "event_id": str(event.event_id),
                    "aggregate_id": str(event.aggregate_id),
                    "aggregate_type": event.aggregate_type,
                    "event_type": event.event_type,
                    "version": event.version,
                    "payload": copy.deepcopy(event.payload or {}),
                    "status": "Pending",
                },
            )

    def mark_processing(self, event_id: str, worker: str = ""):
        ev = self.db.ev_by_id.get(str(event_id))
        if ev:
            ev["status"] = "Processing"

    def mark_completed(self, event_id: str, worker: str = ""):
        ev = self.db.ev_by_id.get(str(event_id))
        if ev:
            ev["status"] = "Completed"

    def mark_posted(self, event_id: str, worker: str = ""):
        ev = self.db.ev_by_id.get(str(event_id))
        if ev:
            ev["status"] = "Completed"

    def mark_failed(self, event_id: str, worker: str = "", error: str = ""):
        ev = self.db.ev_by_id.get(str(event_id))
        if ev:
            ev["status"] = "Failed"
            ev["error"] = error


class _FakePostingRulesRepo:
    """Explicit standard core rules; Phase 27 extended rules fall through to FinancialPostingEngine._synthetic_rules."""

    _BASE_RULES = {
        "LoanDisbursed": ("1200", "1050"),
        "RepaymentReceived": ("1000", "1200"),
        "RepaymentReversed": ("1200", "1000"),
        "SavingsDeposited": ("1000", "2000"),
        "SavingsWithdrawn": ("2000", "1050"),
        "FeeCharged": ("1000", "3000"),
        "ExpenseRecorded": ("4000", "1000"),
        "SalaryPaid": ("4100", "1050"),
        "BankDeposited": ("1050", "1000"),
        "BankWithdrawn": ("1000", "1050"),
        "CashTransferred_HO_In": ("1050", "3100"),
        "CashTransferred_HO_Out": ("3100", "1050"),
        "AssetSoldCash": ("1000", "3200"),
        "LapsTransferred": ("2000", "2030"),
        "LapsPaidOut": ("2030", "1050"),
    }

    def get_rule(self, event_type: str, version: int = 1):
        pair = self._BASE_RULES.get(event_type)
        if not pair:
            return None
        return SimpleNamespace(
            debit_account=pair[0],
            credit_account=pair[1],
            version=version,
            enabled=True,
        )


class _FakeCashbookRepo:
    def rebuild_projection(self, uow, branch_id, posting_date):
        return None


class _FakeUoW:
    def __init__(self):
        self.client = _FakeDB()
        self.ledger = _FakeLedgerRepo(self.client)
        self.event_store = _FakeEventStoreRepo(self.client)
        self.posting_rules = _FakePostingRulesRepo()
        self.cashbook = _FakeCashbookRepo()


def _seed_branch(uow: _FakeUoW, branch_id: str, name: str, officer_id: str, officer_name: str, area_name: str = "Area 1"):
    FinancialPostingEngine._rules_cache.clear()
    role_co = "role-co"
    role_bm = "role-bm"
    if role_co not in uow.client.roles_by_id:
        uow.client.append_row("roles", {"id": role_co, "name": "Credit Officer"})
        uow.client.append_row("roles", {"id": role_bm, "name": "Branch Manager"})
    uow.client.append_row("branches", {"branch_id": branch_id, "name": name, "area_name": area_name})
    uow.client.append_row(
        "app_users",
        {"id": officer_id, "username": f"co_{name.lower()[:4]}", "full_name": officer_name, "branch_id": branch_id, "is_active": True},
    )
    uow.client.append_row("user_roles", {"user_id": officer_id, "role_id": role_co})


def _post(
    uow: _FakeUoW,
    branch_id: str,
    officer_id: str,
    event_type: str,
    amount: float,
    posting_date: str,
    extra_payload: Optional[dict] = None,
    aggregate_type: str = "Treasury",
) -> str:
    payload = {
        "branch": branch_id,
        "branch_id": branch_id,
        "officer": officer_id,
        "officer_id": officer_id,
        "amount": float(amount),
        "date": posting_date,
        "posting_date": posting_date,
        "narration": f"{event_type} {amount}",
    }
    if extra_payload:
        payload.update(extra_payload)
    ev = DomainEvent(
        event_id=str(uuid.uuid4()),
        aggregate_id=str(uuid.uuid4()),
        aggregate_type=aggregate_type,
        event_type=event_type,
        payload=payload,
    )
    uow.event_store.save_event(ev)
    return FinancialPostingEngine.post_event(uow, ev)


def _gl_net_dr(uow: _FakeUoW, branch_id: str, account_code: str, up_to: Optional[str] = None) -> float:
    dr = Decimal("0.00")
    cr = Decimal("0.00")
    for e in uow.client.tables["financial_ledger_entries"]:
        if str(e.get("branch_id")) != str(branch_id):
            continue
        if str(e.get("account_code")) != str(account_code):
            continue
        tx = uow.client.tx_by_id.get(str(e.get("transaction_id") or ""))
        if up_to and tx and str(tx.get("posting_date") or "")[:10] > up_to:
            continue
        amt = Decimal(str(e["amount"]))
        if str(e["side"]).lower() == "debit":
            dr += amt
        else:
            cr += amt
    return float(dr - cr)


# -----------------------------------------------------------------------------
# Test 1: Ogijo Nov/Dec Paper Replay Benchmark (Zero Variance)
# -----------------------------------------------------------------------------

def test_01_ogijo_nov_dec_paper_replay_zero_variance():
    uow = _FakeUoW()
    b_id = str(uuid.uuid4())
    o_id = str(uuid.uuid4())
    _seed_branch(uow, b_id, "Ogijo", o_id, "Officer One", area_name="Area 1")

    # Opening Cutover B/F (isolated into 3910, NOT 3100)
    _post(uow, b_id, o_id, "OpeningVaultCashBF", 120_000.0, "2026-11-02")
    _post(uow, b_id, o_id, "OpeningBankCashBF", 1_500_000.0, "2026-11-02", {"bank_account_code": "1051"})

    # Inter-Entity Funds IN (all 5 dedicated accounts)
    _post(uow, b_id, o_id, "CashTransferred_HO_In", 2_000_000.0, "2026-11-05", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "AssetFundReceived", 500_000.0, "2026-11-05", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "BranchFundReceived", 300_000.0, "2026-11-06", {"bank_account_code": "1052"})
    _post(uow, b_id, o_id, "AreaFundReceived", 200_000.0, "2026-11-06", {"bank_account_code": "1052"})
    _post(uow, b_id, o_id, "InternalFundReceived", 100_000.0, "2026-11-06", {"bank_account_code": "1051"})

    # Finance loans + markups (3011-3014) + Asset loan (delta 1300 == 0) + Cash & Carry (symmetrical)
    _post(uow, b_id, o_id, "LoanDisbursed", 1_000_000.0, "2026-11-10", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "AssetInventoryAllocatedFromHO", 400_000.0, "2026-11-10")
    _post(uow, b_id, o_id, "LoanDisbursed", 400_000.0, "2026-11-10", {"product_category": "asset"})
    _post(uow, b_id, o_id, "AssetSoldCash", 150_000.0, "2026-11-12")
    _post(uow, b_id, o_id, "CashAndCarryClearedToAssetFund", 150_000.0, "2026-11-12")

    # Markups & Sundry Receipts (RA-RD)
    _post(uow, b_id, o_id, "FeeCharged", 11_000.0, "2026-11-10", {"sub_account_code": "3011"})
    _post(uow, b_id, o_id, "FeeCharged", 22_000.0, "2026-11-10", {"sub_account_code": "3012"})
    _post(uow, b_id, o_id, "FeeCharged", 40_000.0, "2026-11-10", {"sub_account_code": "3013"})
    _post(uow, b_id, o_id, "FeeCharged", 18_000.0, "2026-11-10", {"sub_account_code": "3014"})
    _post(uow, b_id, o_id, "StaffWarrantyDeposited", 25_000.0, "2026-11-12", {"sub_account_code": "2051"})
    _post(uow, b_id, o_id, "FeeCharged", 3_000.0, "2026-11-12", {"sub_account_code": "3031"})
    _post(uow, b_id, o_id, "FeeCharged", 5_000.0, "2026-11-12", {"sub_account_code": "3041"})
    _post(uow, b_id, o_id, "FeeCharged", 2_500.0, "2026-11-12", {"sub_account_code": "3042"})
    _post(uow, b_id, o_id, "FeeCharged", 10_000.0, "2026-11-12", {"sub_account_code": "3043"})
    _post(uow, b_id, o_id, "FeeCharged", 1_500.0, "2026-11-12", {"sub_account_code": "3051"})
    _post(uow, b_id, o_id, "FeeCharged", 800.0, "2026-11-12", {"sub_account_code": "3052"})
    _post(uow, b_id, o_id, "FeeCharged", 1_200.0, "2026-11-12", {"sub_account_code": "3053"})
    _post(uow, b_id, o_id, "FeeCharged", 900.0, "2026-11-12", {"sub_account_code": "3054"})

    # Savings, Repayments, LAPS & Contingency (1%)
    _post(uow, b_id, o_id, "SavingsDeposited", 600_000.0, "2026-11-12")
    _post(uow, b_id, o_id, "SavingsWithdrawn", 100_000.0, "2026-11-14", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "RepaymentReceived", 250_000.0, "2026-11-12")
    _post(uow, b_id, o_id, "LapsTransferred", 50_000.0, "2026-11-13")
    _post(uow, b_id, o_id, "LapsPaidOut", 20_000.0, "2026-11-14", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "ContingencyCollectedCash", 10_000.0, "2026-11-12")
    _post(uow, b_id, o_id, "ContingencyRemitted", 10_000.0, "2026-11-14", {"bank_account_code": "1051"})

    # Bank Interest & Bank Charges + Vault-to-Bank Deposit
    _post(uow, b_id, o_id, "BankInterestEarned", 4_500.0, "2026-11-15", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "BankChargeRecorded", 1_500.0, "2026-11-15", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "BankDeposited", 400_000.0, "2026-11-12", {"bank_account_code": "1051"})

    # Annex-1 Salaries (PA1-PA5) & Expenses (PB/PC/PD including PD2=4402 Training Expenses)
    for code, amt in [("4101", 80_000), ("4102", 120_000), ("4103", 150_000), ("4104", 20_000), ("4105", 30_000)]:
        _post(uow, b_id, o_id, "SalaryPaid", amt, "2026-11-16", {"sub_account_code": code, "bank_account_code": "1051"})
    for code, amt in [
        ("4201", 15_000), ("4202", 4_000), ("4203", 3_000), ("4204", 2_000), ("4205", 5_000),
        ("4206", 1_500), ("4207", 2_500), ("4208", 1_000), ("4209", 6_000), ("4210", 3_500), ("4211", 4_500),
        ("4301", 7_000), ("4302", 3_000),
        ("4401", 5_000), ("4402", 12_000), ("4403", 2_000), ("4404", 1_000),
    ]:
        _post(uow, b_id, o_id, "ExpenseRecorded", amt, "2026-11-12", {"sub_account_code": code})

    # Verify Asset Inventory delta is strictly zero
    assert _gl_net_dr(uow, b_id, "1300") == 0.0

    # Reports
    annex = ReportService.get_annex_1_details(uow, b_id, 2026, 11)
    stmts = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_id, 2026, 11)
    rp = stmts["receipts_and_payments"]
    tb = stmts["trial_balance"]

    assert rp["variance"] == 0.0, f"R&P variance != 0: {rp['variance']}"
    assert rp["total_receipts"] == rp["total_payments"]
    assert tb["is_balanced"] is True
    assert tb["variance"] == 0.0

    # Cash & Carry symmetrical on both R&P sides
    cc_in = next(r["amount"] for r in rp["receipts"] if r["item"] == "Sales: Cash and Carry")
    cc_out = next(p["amount"] for p in rp["payments"] if p["item"] == "Sales: Cash and Carry")
    assert cc_in == 150_000.0
    assert cc_out == 150_000.0

    # Annex-1 subtotals exact
    pay_groups = {g["category_code"]: g["subtotal"] for g in annex["sundry_payments_groups"]}
    rec_groups = {g["category_code"]: g["subtotal"] for g in annex["sundry_receipts_groups"]}
    assert pay_groups["PA"] == 400_000.0
    assert pay_groups["PB"] == 48_000.0
    assert pay_groups["PC"] == 10_000.0
    assert pay_groups["PD"] == 30_000.0  # Includes 10,000 Contingency Remittance (PD4)
    assert rec_groups["RA"] == 25_000.0
    assert rec_groups["RB"] == 3_000.0
    assert rec_groups["RC"] == 17_500.0
    assert rec_groups["RD"] == 14_400.0  # Includes 10,000 Contingency collected (RD4)

    # Annex-1 totals tie exactly to Monthly R&P other receipts / other payments
    rp_other_in = next(r["amount"] for r in rp["receipts"] if r["item"] == "Received from Other Sources (Annex-1 & Reserves)")
    rp_other_out = next(p["amount"] for p in rp["payments"] if p["item"] == "Paid to Other Sources & Operational Expenses")
    assert annex["total_sundry_receipts"] == rp_other_in
    assert annex["total_sundry_payments"] == rp_other_out

    # Section C separates Deposit Balance, Lapse Deposit, Contingency Reserve, Staff Warranty
    sec_c = {r["item"]: r for r in tb["rows"] if r["section"] == "C. LIABILITY RESERVED"}
    assert sec_c["Deposit Balance"]["credit"] == 450_000.0  # 600k - 100k - 50k
    assert sec_c["Lapse Deposit"]["credit"] == 30_000.0     # 50k - 20k
    assert sec_c["Contingency Reserve"]["credit"] == 0.0    # 10k collected - 10k remitted
    assert sec_c["Staff Warranty Deposit"]["credit"] == 25_000.0

    # Cashbook projection: rebuild prior vault dates sequentially so opening balance rolls forward from GL 1000
    for dt_iso in ("2026-11-02", "2026-11-10"):
        prev_cb = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, b_id, date.fromisoformat(dt_iso))
        if prev_cb:
            uow.client.table("master_cashbook").upsert(prev_cb, on_conflict="branch_id,date").execute()
    mb_row = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, b_id, date(2026, 11, 12))
    assert mb_row is not None
    uow.client.table("master_cashbook").upsert(mb_row, on_conflict="branch_id,date").execute()
    assert mb_row["office_expenses"] == 48_000.0 + 10_000.0 + 5_000.0 + 2_000.0 + 1_000.0
    assert mb_row["staff_salaries"] == 12_000.0  # PD2 Training Expenses
    assert mb_row["contingency"] == 10_000.0
    mb_row_14 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, b_id, date(2026, 11, 14))
    assert mb_row_14 is not None
    assert mb_row_14["contingency_out"] == 10_000.0
    # Account 1000 pure physical cash equals Cashbook cumulative closing on 2026-11-12
    assert round(_gl_net_dr(uow, b_id, "1000", up_to="2026-11-12"), 2) == round(float(mb_row["closing_balance"]), 2)


# -----------------------------------------------------------------------------
# Test 2: Mandatory Adjustment #2 — Strict Reversal Netting on R&P
# -----------------------------------------------------------------------------

def test_02_rp_reversal_netting_adjustment_2():
    uow = _FakeUoW()
    b_id = str(uuid.uuid4())
    o_id = str(uuid.uuid4())
    _seed_branch(uow, b_id, "ReversalTest", o_id, "Officer Two")

    pairs = [
        ("SavingsDeposited", "SavingsDepositReversed", 50_000.0, {}),
        ("SavingsWithdrawn", "SavingsWithdrawalReversed", 20_000.0, {"bank_account_code": "1051"}),
        ("RepaymentReceived", "RepaymentReversed", 30_000.0, {}),
        ("ExpenseRecorded", "ExpenseReversed", 5_000.0, {"sub_account_code": "4203"}),
        ("BankExpenseRecorded", "BankExpenseReversed", 8_000.0, {"sub_account_code": "4201", "bank_account_code": "1051"}),
        ("SalaryPaid", "SalaryReversed", 100_000.0, {"sub_account_code": "4103", "bank_account_code": "1051"}),
        ("LapsPaidOut", "LapsPaidOutReversed", 15_000.0, {"bank_account_code": "1051"}),
        ("ContingencyCollectedCash", "ContingencyCollectedReversed", 2_000.0, {}),
        ("ContingencyRemitted", "ContingencyRemittedReversed", 2_000.0, {"bank_account_code": "1051"}),
        ("CashTransferred_HO_In", "CashTransferred_HO_In_Reversed", 500_000.0, {"bank_account_code": "1051"}),
        ("CashTransferred_HO_Out", "CashTransferred_HO_Out_Reversed", 200_000.0, {"bank_account_code": "1051"}),
        ("BranchFundReceived", "BranchFundReceived_Reversed", 75_000.0, {"bank_account_code": "1052"}),
        ("BranchFundTransferred", "BranchFundTransferred_Reversed", 25_000.0, {"bank_account_code": "1052"}),
        ("AreaFundReceived", "AreaFundReceived_Reversed", 40_000.0, {"bank_account_code": "1051"}),
        ("AreaFundTransferred", "AreaFundTransferred_Reversed", 10_000.0, {"bank_account_code": "1051"}),
        ("AssetFundReceived", "AssetFundReceived_Reversed", 60_000.0, {"bank_account_code": "1051"}),
        ("AssetFundRemitted", "AssetFundRemitted_Reversed", 15_000.0, {"bank_account_code": "1051"}),
        ("InternalFundReceived", "InternalFundReceived_Reversed", 35_000.0, {"bank_account_code": "1051"}),
        ("InternalFundTransferred", "InternalFundTransferred_Reversed", 12_000.0, {"bank_account_code": "1051"}),
        ("BankInterestEarned", "BankInterestReversed", 1_000.0, {"bank_account_code": "1051"}),
        ("BankChargeRecorded", "BankChargeReversed", 500.0, {"bank_account_code": "1051"}),
    ]
    for orig_ev, rev_ev, amt, extra in pairs:
        _post(uow, b_id, o_id, orig_ev, amt, "2026-11-10", extra)
        _post(uow, b_id, o_id, rev_ev, amt, "2026-11-11", extra)

    stmts = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_id, 2026, 11)
    rp = stmts["receipts_and_payments"]
    tb = stmts["trial_balance"]

    for line in rp["receipts"] + rp["payments"]:
        assert line["amount"] == 0.0, f"Reversal failed to net on '{line['item']}': {line['amount']}"
    assert rp["total_receipts"] == 0.0
    assert rp["total_payments"] == 0.0
    assert rp["variance"] == 0.0
    assert tb["is_balanced"] is True
    assert tb["variance"] == 0.0


# -----------------------------------------------------------------------------
# Test 3: Dynamic Section D Fund Sign & B/F Isolation (Adjustment #3)
# -----------------------------------------------------------------------------

def test_03_dynamic_section_d_fund_sign_and_bf_isolation_adjustment_3():
    uow = _FakeUoW()
    b_a = str(uuid.uuid4())
    b_b = str(uuid.uuid4())
    o_a = str(uuid.uuid4())
    o_b = str(uuid.uuid4())
    _seed_branch(uow, b_a, "NewBranch", o_a, "Officer A")
    _seed_branch(uow, b_b, "PeerBranch", o_b, "Officer B")

    # 1. Opening B/F posts to 3910 (NOT 3100)
    _post(uow, b_a, o_a, "OpeningVaultCashBF", 250_000.0, "2026-11-01")
    _post(uow, b_a, o_a, "OpeningBankCashBF", 750_000.0, "2026-11-01", {"bank_account_code": "1051"})
    assert _gl_net_dr(uow, b_a, "3100") == 0.0
    assert _gl_net_dr(uow, b_a, "3910") == -1_000_000.0

    # 2. Legacy pre-Phase-27 OpeningVaultCashBF directly on 3100 is isolated out of Section D into Section A
    legacy_ev = DomainEvent(
        event_id=str(uuid.uuid4()),
        aggregate_id=str(uuid.uuid4()),
        aggregate_type="OpeningBF",
        event_type="OpeningVaultCashBF",
        payload={"branch_id": b_a, "officer_id": o_a, "amount": 100_000.0, "date": "2026-11-01"},
    )
    uow.event_store.save_event(legacy_ev)
    FinancialPostingEngine.post_multi_leg_transaction(
        uow,
        legacy_ev,
        legs=[
            {"account_code": "1000", "side": "Debit", "amount": 100_000.0},
            {"account_code": "3100", "side": "Credit", "amount": 100_000.0},
        ],
        posting_date=date(2026, 11, 1),
        branch_id_override=b_a,
        officer_id_override=o_a,
    )

    # 3. New branch receives 10M from HO Main -> Section D Head Office (Main) Credit 10M
    _post(uow, b_a, o_a, "CashTransferred_HO_In", 10_000_000.0, "2026-11-02", {"bank_account_code": "1051"})
    tb_new = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_a, 2026, 11)["trial_balance"]
    sec_a_new = {r["item"]: r for r in tb_new["rows"] if r["section"] == "A. INCOME"}
    sec_d_new = {r["item"]: r for r in tb_new["rows"] if r["section"] == "D. FUND (CASH)"}
    assert sec_a_new["Opening Balance Cutover Equity"]["credit"] == 1_100_000.0
    assert sec_d_new["Head Office (Main)"]["debit"] == 0.0
    assert sec_d_new["Head Office (Main)"]["credit"] == 10_000_000.0
    assert tb_new["is_balanced"] is True

    # 4. Mature branch remits 15M to HO Main -> flips automatically to Debit 5M (never negative)
    _post(uow, b_a, o_a, "CashTransferred_HO_Out", 15_000_000.0, "2026-11-10", {"bank_account_code": "1051"})
    tb_mat = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_a, 2026, 11)["trial_balance"]
    sec_d_mat = {r["item"]: r for r in tb_mat["rows"] if r["section"] == "D. FUND (CASH)"}
    assert sec_d_mat["Head Office (Main)"]["debit"] == 5_000_000.0
    assert sec_d_mat["Head Office (Main)"]["credit"] == 0.0
    for row in tb_mat["rows"]:
        assert row["debit"] >= 0.0 and row["credit"] >= 0.0

    # 5. Inter-branch transfer 2M (Branch A -> Branch B) nets to 0.00 on consolidation
    _post(uow, b_a, o_a, "BranchFundTransferred", 2_000_000.0, "2026-11-12", {"bank_account_code": "1051"})
    _post(uow, b_b, o_b, "BranchFundReceived", 2_000_000.0, "2026-11-12", {"bank_account_code": "1051"})
    tb_a = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_a, 2026, 11)["trial_balance"]
    tb_b = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_b, 2026, 11)["trial_balance"]
    row_a = next(r for r in tb_a["rows"] if r["item"] == "Branch Office")
    row_b = next(r for r in tb_b["rows"] if r["item"] == "Branch Office")
    assert row_a["debit"] == 2_000_000.0 and row_a["credit"] == 0.0
    assert row_b["debit"] == 0.0 and row_b["credit"] == 2_000_000.0
    assert (row_a["debit"] - row_a["credit"]) + (row_b["debit"] - row_b["credit"]) == 0.0


# -----------------------------------------------------------------------------
# Test 4: Overdue 1210 Reclassification, Split Recovery, Guard & Historical Snapshot
# -----------------------------------------------------------------------------

def test_04_overdue_1210_reclassification_split_recovery_guard_and_historical_snapshot():
    uow = _FakeUoW()
    b_id = str(uuid.uuid4())
    o_id = str(uuid.uuid4())
    l_id = str(uuid.uuid4())
    c_id = str(uuid.uuid4())
    p_id = str(uuid.uuid4())
    _seed_branch(uow, b_id, "OverdueBranch", o_id, "Officer OV")

    uow.client.append_row("loan_products", {"product_id": p_id, "name": "12 Weeks Weekly", "repayment_cycle": "Weekly", "installments": 12})
    uow.client.append_row("clients", {"client_id": c_id, "branch_id": b_id, "officer_id": o_id, "full_name": "Jane Doe"})
    uow.client.append_row(
        "loans",
        {
            "loan_id": l_id,
            "client_id": c_id,
            "branch_id": b_id,
            "officer_id": o_id,
            "product_id": p_id,
            "loan_amount": 100_000.0,
            "active_credit": 100_000.0,
            "total_due": 100_000.0,
            "remaining_balance": 100_000.0,
            "status": "Active",
            "start_date": "2026-11-02",
            "disbursement_date": "2026-11-02",
            "created_at": "2026-11-02T09:00:00",
        },
    )
    # 2 missed installments of 10,000 each before 2026-11-30 => 20,000 overdue on 2026-11-30
    uow.client.append_row(
        "loan_schedule",
        {"id": str(uuid.uuid4()), "loan_id": l_id, "installment_number": 1, "due_date": "2026-11-16", "total_due": 10_000.0, "paid_amount": 0.0, "status": "Pending"},
    )
    uow.client.append_row(
        "loan_schedule",
        {"id": str(uuid.uuid4()), "loan_id": l_id, "installment_number": 2, "due_date": "2026-11-23", "total_due": 10_000.0, "paid_amount": 0.0, "status": "Pending"},
    )
    uow.client.append_row(
        "loan_schedule",
        {"id": str(uuid.uuid4()), "loan_id": l_id, "installment_number": 3, "due_date": "2026-12-07", "total_due": 80_000.0, "paid_amount": 0.0, "status": "Pending"},
    )

    _post(uow, b_id, o_id, "LoanDisbursed", 100_000.0, "2026-11-02", {"cash_paid": True})
    vault_before = _gl_net_dr(uow, b_id, "1000")

    res_reclass = OverdueReclassificationService.reclassify_branch_overdue_principal(
        uow, b_id, date(2026, 11, 30), actor_id=o_id, is_month_end_guard=True
    )
    assert res_reclass["posted"] is True
    assert res_reclass["delta"] == 20_000.0
    assert _gl_net_dr(uow, b_id, "1210") == 20_000.0
    assert _gl_net_dr(uow, b_id, "1200") == 80_000.0
    assert _gl_net_dr(uow, b_id, "1200") + _gl_net_dr(uow, b_id, "1210") == 100_000.0
    assert _gl_net_dr(uow, b_id, "1000") == vault_before  # pure cash untouched

    # Re-running on same date is skipped
    res_dup = OverdueReclassificationService.reclassify_branch_overdue_principal(
        uow, b_id, date(2026, 11, 30), actor_id=o_id, is_month_end_guard=True
    )
    assert res_dup["skipped"] is True
    assert res_dup["reason"] == "already_reclassified_for_date"

    # Split repayment of 25,000 on 2026-12-02: CR 1210 (20,000) + CR 1200 (5,000)
    legs, cr_1210, cr_1200 = OverdueReclassificationService.compute_split_principal_legs(
        uow,
        branch_id=b_id,
        loan_id=l_id,
        principal_amt=25_000.0,
        eval_date=date(2026, 12, 2),
        debit_account_code="1000",
    )
    assert cr_1210 == 20_000.0
    assert cr_1200 == 5_000.0
    rep_ev = DomainEvent(
        event_id=str(uuid.uuid4()),
        aggregate_id=l_id,
        aggregate_type="Loan",
        event_type="RepaymentReceived",
        payload={"branch_id": b_id, "officer_id": o_id, "amount": 25_000.0, "date": "2026-12-02"},
    )
    FinancialPostingEngine.post_multi_leg_transaction(
        uow,
        rep_ev,
        legs=legs,
        posting_date=date(2026, 12, 2),
        branch_id_override=b_id,
        officer_id_override=o_id,
    )
    assert _gl_net_dr(uow, b_id, "1210") == 0.0
    assert _gl_net_dr(uow, b_id, "1200") == 75_000.0
    assert _gl_net_dr(uow, b_id, "1200") + _gl_net_dr(uow, b_id, "1210") == 75_000.0

    # Adjustment #4 guard blocks backdated reclass prior to subsequent 1210 activity
    res_guard = OverdueReclassificationService.reclassify_branch_overdue_principal(
        uow, b_id, date(2026, 11, 29), actor_id=o_id, is_month_end_guard=True
    )
    assert res_guard["skipped"] is True
    assert res_guard["reason"] == "subsequent_1210_activity_exists"

    # Historical snapshot immutability: repay remaining balance & mark Completed on 2026-12-10
    uow.client.tables["repayments"].append(
        {"id": str(uuid.uuid4()), "loan_id": l_id, "branch_id": b_id, "officer_id": o_id, "amount_paid": 25_000.0, "date": "2026-12-02T11:00:00+01:00"}
    )
    uow.client.tables["repayments"].append(
        {"id": str(uuid.uuid4()), "loan_id": l_id, "branch_id": b_id, "officer_id": o_id, "amount_paid": 75_000.0, "date": "2026-12-10T11:00:00+01:00"}
    )
    uow.client.tables["loans"][0]["status"] = "Completed"
    uow.client.tables["loans"][0]["remaining_balance"] = 0.0

    hist_snap = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow, branch_id=b_id, evaluation_date=date(2026, 11, 30)
    )
    assert hist_snap["total_overdue_amount"] == 20_000.0


# -----------------------------------------------------------------------------
# Test 5: Fiscal Year-End Close into Retained Earnings (3900) & Idempotency
# -----------------------------------------------------------------------------

def test_05_fiscal_year_end_close_3900_and_idempotency():
    uow = _FakeUoW()
    b_id = str(uuid.uuid4())
    o_id = str(uuid.uuid4())
    _seed_branch(uow, b_id, "YearEndBranch", o_id, "Admin User")

    _post(uow, b_id, o_id, "CashTransferred_HO_In", 1_000_000.0, "2026-06-01", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "LoanDisbursed", 400_000.0, "2026-06-05", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "SavingsDeposited", 150_000.0, "2026-06-06")
    # Revenues: 3012 (50k) + 3020 (10k) + 3041 (5k) = 65k
    _post(uow, b_id, o_id, "FeeCharged", 50_000.0, "2026-06-10", {"sub_account_code": "3012"})
    _post(uow, b_id, o_id, "BankInterestEarned", 10_000.0, "2026-06-15", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "FeeCharged", 5_000.0, "2026-06-18", {"sub_account_code": "3041"})
    # Expenses: 4102 (20k) + 4201 (12k) + 4010 (3k) = 35k -> Net Income = 30k
    _post(uow, b_id, o_id, "SalaryPaid", 20_000.0, "2026-06-25", {"sub_account_code": "4102", "bank_account_code": "1051"})
    _post(uow, b_id, o_id, "ExpenseRecorded", 12_000.0, "2026-06-26", {"sub_account_code": "4201"})
    _post(uow, b_id, o_id, "BankChargeRecorded", 3_000.0, "2026-06-28", {"bank_account_code": "1051"})

    assert FiscalCloseService.get_fiscal_close_status(uow, b_id, 2026)["is_closed"] is False
    res = FiscalCloseService.execute_fiscal_year_close(uow, b_id, 2026, actor_id=o_id, notes="FY2026 close")
    assert res["success"] is True
    assert res["net_income"] == 30_000.0
    assert _gl_net_dr(uow, b_id, "3900") == -30_000.0

    # All Income & Expense accounts net to 0 on Jan 1, 2027
    for c in ("3012", "3020", "3041", "4102", "4201", "4010"):
        assert _gl_net_dr(uow, b_id, c, up_to="2027-01-01") == 0.0

    # Balance sheet / Fund accounts roll forward untouched
    assert _gl_net_dr(uow, b_id, "1200", up_to="2027-01-01") == 400_000.0
    assert _gl_net_dr(uow, b_id, "2000", up_to="2027-01-01") == -150_000.0
    assert _gl_net_dr(uow, b_id, "3100", up_to="2027-01-01") == -1_000_000.0

    tb_2027 = ReportService.get_official_trial_balance_and_receipts_payments(uow, b_id, 2027, 1)["trial_balance"]
    assert tb_2027["is_balanced"] is True
    assert tb_2027["variance"] == 0.0

    # Idempotency guard
    assert FiscalCloseService.get_fiscal_close_status(uow, b_id, 2026)["is_closed"] is True
    with pytest.raises(ValueError, match="already closed"):
        FiscalCloseService.execute_fiscal_year_close(uow, b_id, 2026, actor_id=o_id)


# -----------------------------------------------------------------------------
# Test 6: Multi-Page Executive PDF & Landscape Cashbook PDF Governance
# -----------------------------------------------------------------------------

def test_06_multipage_executive_pdf_and_landscape_cashbook_pdf_governance():
    uow = _FakeUoW()
    b_id = str(uuid.uuid4())
    o_id = str(uuid.uuid4())
    _seed_branch(uow, b_id, "Ogijo", o_id, "Officer PDF", area_name="Area 1")

    _post(uow, b_id, o_id, "CashTransferred_HO_In", 1_000_000.0, "2026-11-02", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "SavingsDeposited", 200_000.0, "2026-11-03")
    _post(uow, b_id, o_id, "BankDeposited", 150_000.0, "2026-11-03", {"bank_account_code": "1051"})
    _post(uow, b_id, o_id, "SalaryPaid", 80_000.0, "2026-11-04", {"sub_account_code": "4103", "bank_account_code": "1051"})
    _post(uow, b_id, o_id, "ExpenseRecorded", 12_000.0, "2026-11-04", {"sub_account_code": "4203"})
    mb_row = MasterCashbookProjectionBuilder.rebuild_master_projection(uow, b_id, date(2026, 11, 3))
    if mb_row:
        uow.client.table("master_cashbook").upsert(mb_row, on_conflict="branch_id,date").execute()

    exec_bytes = ReportService.generate_monthly_executive_pdf(uow, b_id, 2026, 11)
    exec_doc = fitz.open(stream=exec_bytes, filetype="pdf")
    assert len(exec_doc) >= 4
    full_text = "\n".join(p.get_text() for p in exec_doc)
    assert "Monthly Report on Receipts & Payments Account" in full_text
    assert "OVERDUE MOVEMENT MEMO" in full_text
    assert "Annex-1" in full_text
    assert "Official Cumulative Trial Balance" in full_text
    assert "MONTHLY MASTER CASHBOOK SUMMARY" in full_text
    assert "Bank Withdrawals: NGN 0.00" not in full_text
    assert not re.search(r"Account\s+(1000|1050|1200|1210|3100|3900)|GL\s+3100|\b(BR|SOT|FP)-[A-Z0-9-]+", full_text)
    assert not re.search(r"[\u2600-\u27BF]|[\U0001F300-\U0001FAFF]", full_text)

    cb_bytes = ReportService.generate_monthly_master_cashbook_pdf(uow, b_id, 2026, 11)
    cb_doc = fitz.open(stream=cb_bytes, filetype="pdf")
    assert len(cb_doc) >= 1
    assert cb_doc[0].rect.width > cb_doc[0].rect.height
    cb_text = "\n".join(p.get_text() for p in cb_doc)
    assert "MONTH TOT" in cb_text
    assert "Branch Manager Signature" in cb_text
    assert "Area Manager Verification" in cb_text
    assert not re.search(r"[\u2600-\u27BF]|[\U0001F300-\U0001FAFF]", cb_text)


# -----------------------------------------------------------------------------
# Test 7: Nov 26 Contingency Remittance Pairing, No Fabricated Daily Outflow,
#         Cross-Month R&P/Annex-1, and Full Master Cashbook Channel Matrix
# -----------------------------------------------------------------------------

def test_07_contingency_remittance_nov26_pairing_and_cross_month_rp():
    # --- Subtest A: No fabricated daily contingency_out on loan origination ---
    uow_a = _FakeUoW()
    b_a = str(uuid.uuid4())
    o_a = str(uuid.uuid4())
    _seed_branch(uow_a, b_a, "OgijoAddendum", o_a, "Officer Addendum")

    _post(uow_a, b_a, o_a, "ContingencyReservedFromSavings", 193_960.0, "2026-11-10", aggregate_type="Loan")
    co_10 = CoCashbookProjectionBuilder.rebuild_co_projection(uow_a, b_a, o_a, date(2026, 11, 10))
    mb_10 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_a, b_a, date(2026, 11, 10))
    assert co_10["contingency"] == 193_960.0
    assert co_10["product_withdrawal"] == 193_960.0
    assert "contingency_out" not in co_10
    assert co_10["closing_balance"] == 0.0
    assert mb_10["contingency"] == 193_960.0
    assert mb_10["product_withdrawal"] == 193_960.0
    assert mb_10["contingency_out"] == 0.0
    assert mb_10["closing_balance"] == 0.0

    # FeeOffsetFromSavings (contingency) & ContingencyReservedReversed net cleanly with zero contingency_out
    _post(uow_a, b_a, o_a, "FeeOffsetFromSavings", 5_000.0, "2026-11-11", {"fee_type": "contingency", "sub_account_code": "2040"})
    co_11_pre = CoCashbookProjectionBuilder.rebuild_co_projection(uow_a, b_a, o_a, date(2026, 11, 11))
    assert co_11_pre["contingency"] == 5_000.0
    assert co_11_pre["product_withdrawal"] == 5_000.0
    assert "contingency_out" not in co_11_pre
    assert co_11_pre["closing_balance"] == 0.0
    _post(uow_a, b_a, o_a, "ContingencyReservedReversed", 5_000.0, "2026-11-11")
    co_11_post = CoCashbookProjectionBuilder.rebuild_co_projection(uow_a, b_a, o_a, date(2026, 11, 11))
    assert co_11_post["contingency"] == 0.0
    assert co_11_post["product_withdrawal"] == 0.0
    assert "contingency_out" not in co_11_post
    assert co_11_post["closing_balance"] == 0.0

    # --- Subtest B: Exact Nov 26 Paper Cashbook Pairing (193,960 + 826,980 = 1,020,940) ---
    _post(uow_a, b_a, o_a, "ContingencyRemitted", 193_960.0, "2026-11-26", {"bank_account_code": "1051"})
    _post(uow_a, b_a, o_a, "SalaryPaid", 826_980.0, "2026-11-26", {"sub_account_code": "4103", "bank_account_code": "1051"})
    co_26 = CoCashbookProjectionBuilder.rebuild_co_projection(uow_a, b_a, o_a, date(2026, 11, 26))
    assert "contingency_out" not in co_26
    assert co_26["closing_balance"] == 0.0
    from api.schemas.cashbook import CashbookOutflows
    assert "contingency_out" not in CashbookOutflows.model_fields
    mb_26 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_a, b_a, date(2026, 11, 26))
    assert mb_26["bank_withdrawal"] == 1_020_940.0
    assert mb_26["contingency_out"] == 193_960.0
    assert mb_26["staff_salaries"] == 826_980.0
    assert mb_26["closing_balance"] == 0.0
    tb_26 = ReportService.get_official_trial_balance_and_receipts_payments(uow_a, b_a, 2026, 11)["trial_balance"]
    cont_row_26 = next(r for r in tb_26["rows"] if r["item"] == "Contingency Reserve")
    assert cont_row_26["debit"] == 0.0 and cont_row_26["credit"] == 0.0

    # Reversal using underscore alias restores 2040 credit and zeroes contingency_out
    _post(uow_a, b_a, o_a, "ContingencyRemitted_Reversed", 193_960.0, "2026-11-26", {"bank_account_code": "1051"})
    mb_26_rev = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_a, b_a, date(2026, 11, 26))
    assert mb_26_rev["contingency_out"] == 0.0
    assert mb_26_rev["bank_withdrawal"] == 826_980.0
    assert mb_26_rev["closing_balance"] == 0.0
    assert _gl_net_dr(uow_a, b_a, "2040") == -193_960.0

    # --- Subtest C: Cross-Month Contingency Remittance (Nov collect -> Dec remit) ---
    uow_c = _FakeUoW()
    b_c = str(uuid.uuid4())
    o_c = str(uuid.uuid4())
    _seed_branch(uow_c, b_c, "CrossMonth", o_c, "Officer CM")
    _post(uow_c, b_c, o_c, "CashTransferred_HO_In", 500_000.0, "2026-11-02", {"bank_account_code": "1051"})
    _post(uow_c, b_c, o_c, "SavingsDeposited", 200_000.0, "2026-11-03")
    _post(uow_c, b_c, o_c, "ContingencyReservedFromSavings", 193_960.0, "2026-11-10")
    _post(uow_c, b_c, o_c, "ContingencyRemitted", 193_960.0, "2026-12-03", {"bank_account_code": "1051"})

    nov_annex = ReportService.get_annex_1_details(uow_c, b_c, 2026, 11)
    nov_stmts = ReportService.get_official_trial_balance_and_receipts_payments(uow_c, b_c, 2026, 11)
    nov_rd4 = next(i["amount"] for i in nov_annex["sundry_receipts"] if i["code"] == "RD4")
    nov_pd4 = next(i["amount"] for g in nov_annex["sundry_payments_groups"] for i in g["items"] if i["code"] == "PD4")
    assert nov_rd4 == 193_960.0 and nov_pd4 == 0.0
    assert nov_stmts["receipts_and_payments"]["variance"] == 0.0
    nov_cont_tb = next(r for r in nov_stmts["trial_balance"]["rows"] if r["item"] == "Contingency Reserve")
    assert nov_cont_tb["debit"] == 0.0 and nov_cont_tb["credit"] == 193_960.0

    dec_annex = ReportService.get_annex_1_details(uow_c, b_c, 2026, 12)
    dec_stmts = ReportService.get_official_trial_balance_and_receipts_payments(uow_c, b_c, 2026, 12)
    dec_rd4 = next(i["amount"] for i in dec_annex["sundry_receipts"] if i["code"] == "RD4")
    dec_pd4 = next(i["amount"] for g in dec_annex["sundry_payments_groups"] for i in g["items"] if i["code"] == "PD4")
    assert dec_rd4 == 0.0 and dec_pd4 == 193_960.0
    assert dec_stmts["receipts_and_payments"]["variance"] == 0.0
    dec_cont_tb = next(r for r in dec_stmts["trial_balance"]["rows"] if r["item"] == "Contingency Reserve")
    assert dec_cont_tb["debit"] == 0.0 and dec_cont_tb["credit"] == 0.0

    # --- Subtest D: Full Master Cashbook Channel Pairing Matrix & Stale Adjustment Reset ---
    uow_d = _FakeUoW()
    b_d = str(uuid.uuid4())
    o_d = str(uuid.uuid4())
    bm_d = str(uuid.uuid4())
    _seed_branch(uow_d, b_d, "MatrixBranch", o_d, "Officer Matrix")
    uow_d.client.append_row(
        "app_users",
        {"id": bm_d, "username": "bm_matrix", "full_name": "BM Matrix", "branch_id": b_d, "is_active": True},
    )
    uow_d.client.append_row("user_roles", {"user_id": bm_d, "role_id": "role-bm"})

    dt = "2026-11-20"
    # All 5 Fund IN events (DR 1051 -> pair with bank_deposit, Net Vault = 0)
    _post(uow_d, b_d, bm_d, "CashTransferred_HO_In", 100_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "AssetFundReceived", 80_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "BranchFundReceived", 60_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "AreaFundReceived", 40_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "InternalFundReceived", 20_000.0, dt, {"bank_account_code": "1051"})
    # All 5 Fund OUT events + SavingsWithdrawn + LapsPaidOut + BankExpenseRecorded (CR 1051 -> pair with bank_withdrawal)
    _post(uow_d, b_d, bm_d, "CashTransferred_HO_Out", 50_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "AssetFundRemitted", 40_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "BranchFundTransferred", 30_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "AreaFundTransferred", 20_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "InternalFundTransferred", 10_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "SavingsWithdrawn", 25_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "LapsPaidOut", 15_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "BankExpenseRecorded", 5_000.0, dt, {"sub_account_code": "4202", "bank_account_code": "1051"})

    mb_d1 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_d, b_d, date(2026, 11, 20))
    assert mb_d1["bank_deposit"] == 300_000.0
    assert mb_d1["bank_withdrawal"] == 195_000.0
    assert mb_d1["adjustment_in"] == 20_000.0
    assert mb_d1["adjustment_out"] == 10_000.0
    assert mb_d1["closing_balance"] == 0.0

    # Local physical cash expense NEVER touches bank_withdrawal and reduces Vault Cash directly
    _post(uow_d, b_d, bm_d, "ExpenseRecorded", 15_000.0, dt, {"sub_account_code": "4301"})
    mb_d2 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_d, b_d, date(2026, 11, 20))
    assert mb_d2["office_expenses"] == 20_000.0
    assert mb_d2["bank_withdrawal"] == 195_000.0
    assert mb_d2["closing_balance"] == -15_000.0
    assert round(_gl_net_dr(uow_d, b_d, "1000", up_to=dt), 2) == -15_000.0

    # Same-day reversal of Internal Fund IN & OUT resets adjustment_in & adjustment_out to 0.0 (no stale residual)
    _post(uow_d, b_d, bm_d, "InternalFundReceived_Reversed", 20_000.0, dt, {"bank_account_code": "1051"})
    _post(uow_d, b_d, bm_d, "InternalFundTransferred_Reversed", 10_000.0, dt, {"bank_account_code": "1051"})
    mb_d3 = MasterCashbookProjectionBuilder.rebuild_master_projection(uow_d, b_d, date(2026, 11, 20))
    assert mb_d3["adjustment_in"] == 0.0
    assert mb_d3["adjustment_out"] == 0.0
    assert mb_d3["bank_deposit"] == 280_000.0
    assert mb_d3["bank_withdrawal"] == 185_000.0
    assert mb_d3["closing_balance"] == -15_000.0
