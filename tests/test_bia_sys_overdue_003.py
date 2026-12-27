"""
Verification suite for BIA-SYS-OVERDUE-003:
1. Unified daily overdue automation sweep end-to-end & strict idempotency
   (schedule -> Overdue, >=3 missed -> Defaulter, collection_performance NOT_PAID,
   zero synthetic repayments, DR 1210 / CR 1200, Vault Cash 1000 untouched, audit_logs).
2. Dry-run preview produces exact counts/deltas with zero mutations.
3. Negative-1200 safety shield protects un-cutover legacy branch while healthy branch posts.
4. EOD Close immediately reclassifies posting_date misses on posting_date (no 1-day lag).
5. Delayed loan approval replaces provisional Pending schedule rows via delete_pending (no duplicates).
6. Audit Center collection performance reconciles unlogged elapsed schedule misses without duplicates or future dates.
7. Cron failsafe endpoint (503/401/200) and Super Admin batch/history RBAC (403 vs 200).
"""
from __future__ import annotations

import copy
from datetime import date
import os
import sys
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
import uuid

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from api.dependencies import get_current_user, get_uow
from api.routes.admin.system import router as admin_system_router
from api.routes.overdues import router as overdues_router
from database.repositories.audit_view_repository import SupabaseAuditViewRepository
from models.user import CurrentUser
from services.business_date_service import BusinessDateService
from services.client_status_service import ClientStatusService
from services.overdue_automation_service import OverdueAutomationService
from services.overdue_reclassification_service import OverdueReclassificationService
from services.schedule_service import ScheduleService


ON_LOAN_STATUS_ID = "11111111-1111-1111-1111-111111110002"
DEFAULTER_STATUS_ID = "11111111-1111-1111-1111-111111110009"


class _Resp:
    def __init__(self, data: Any, count: Optional[int] = None):
        self.data = data
        self.count = count


class _MemQuery:
    def __init__(self, db: "_MemClient", table: str):
        self.db = db
        self.table = table
        self._op = "select"
        self._select_expr = "*"
        self._payload: Any = None
        self._on_conflict: Optional[str] = None
        self._filters: List[tuple] = []
        self._order_specs: List[tuple] = []
        self._limit: Optional[int] = None
        self._range: Optional[tuple] = None
        self._single = False

    def select(self, expr: str = "*", **kwargs):
        self._op = "select"
        self._select_expr = expr or "*"
        return self

    def insert(self, payload: Any, **kwargs):
        self._op = "insert"
        self._payload = payload
        return self

    def upsert(self, payload: Any, on_conflict: Optional[str] = None):
        self._op = "upsert"
        self._payload = payload
        self._on_conflict = on_conflict
        return self

    def update(self, payload: Dict[str, Any], **kwargs):
        self._op = "update"
        self._payload = payload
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

    def is_(self, col: str, val: Any):
        self._filters.append(("is", col, val))
        return self

    def lt(self, col: str, val: Any):
        self._filters.append(("lt", col, val))
        return self

    def lte(self, col: str, val: Any):
        self._filters.append(("lte", col, val))
        return self

    def gt(self, col: str, val: Any):
        self._filters.append(("gt", col, val))
        return self

    def gte(self, col: str, val: Any):
        self._filters.append(("gte", col, val))
        return self

    def ilike(self, col: str, val: Any):
        self._filters.append(("ilike", col, val))
        return self

    def or_(self, expr: str):
        return self

    def order(self, col: str, desc: bool = False):
        self._order_specs.append((col, bool(desc)))
        return self

    def limit(self, n: int):
        self._limit = int(n)
        return self

    def range(self, start: int, end: int):
        self._range = (int(start), int(end))
        return self

    def single(self):
        self._single = True
        return self

    def maybe_single(self):
        self._single = True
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
        elif self.table == "financial_transactions" and "event_store" in expr:
            ev = self.db.ev_by_id.get(str(out.get("event_id") or ""))
            out["event_store"] = copy.deepcopy(ev) if ev is not None else None
        elif self.table == "loans" and "loan_products" in expr:
            pid = str(out.get("product_id") or "")
            out["loan_products"] = copy.deepcopy(
                next((p for p in self.db.tables.get("loan_products", []) if str(p.get("product_id")) == pid), {})
            )
        elif self.table == "client_memberships" and "groups" in expr:
            gid = str(out.get("group_id") or "")
            out["groups"] = copy.deepcopy(
                next((g for g in self.db.tables.get("groups", []) if str(g.get("group_id")) == gid), {})
            )
        return out

    @staticmethod
    def _extract(row: dict, col: str) -> Any:
        if "." not in col:
            return row.get(col)
        cur: Any = row
        for part in col.split("."):
            if not isinstance(cur, dict):
                return None
            cur = cur.get(part)
        return cur

    def _matches(self, row: dict) -> bool:
        for op, col, val in self._filters:
            rv = self._extract(row, col)
            if op == "eq":
                if isinstance(rv, bool) or isinstance(val, bool):
                    if rv != val:
                        return False
                elif str(rv) != str(val):
                    return False
            elif op == "neq":
                if str(rv) == str(val):
                    return False
            elif op == "in":
                if str(rv) not in [str(x) for x in val]:
                    return False
            elif op == "is":
                if val is None or str(val).lower() == "null":
                    if rv is not None:
                        return False
                elif rv is not val:
                    return False
            elif op == "ilike":
                needle = str(val or "").strip("%*").lower()
                if needle not in str(rv or "").lower():
                    return False
            else:
                if rv is None:
                    return False
                srv, sval = str(rv)[:10] if "date" in col else str(rv), str(val)[:10] if "date" in col else str(val)
                if op == "lt" and not (srv < sval):
                    return False
                if op == "lte" and not (srv <= sval):
                    return False
                if op == "gt" and not (srv > sval):
                    return False
                if op == "gte" and not (srv >= sval):
                    return False
        return True

    def execute(self):
        if self._op == "select":
            rows = self.db.tables.get(self.table, [])
        else:
            rows = self.db.tables.setdefault(self.table, [])
        if self._op == "insert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            inserted = []
            for item in items:
                rec = copy.deepcopy(item)
                if self.table == "financial_transactions":
                    self.db.tx_by_id[str(rec.get("transaction_id"))] = rec
                elif self.table == "event_store":
                    self.db.ev_by_id[str(rec.get("event_id"))] = rec
                rows.append(rec)
                inserted.append(copy.deepcopy(rec))
            return _Resp(inserted)

        if self._op == "upsert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            conflict_cols = [c.strip() for c in (self._on_conflict or "").split(",") if c.strip()]
            out = []
            for item in items:
                rec = copy.deepcopy(item)
                existing = None
                if conflict_cols:
                    for r in rows:
                        if all(str(r.get(c)) == str(rec.get(c)) for c in conflict_cols):
                            existing = r
                            break
                if existing is not None:
                    existing.update(rec)
                    out.append(copy.deepcopy(existing))
                else:
                    if "id" not in rec:
                        rec["id"] = str(uuid.uuid4())
                    rows.append(rec)
                    out.append(copy.deepcopy(rec))
            return _Resp(out)

        if self._op == "update":
            updated = []
            for r in rows:
                if self._matches(self._hydrate(r)):
                    r.update(copy.deepcopy(self._payload))
                    updated.append(copy.deepcopy(r))
            return _Resp(updated)

        if self._op == "delete":
            kept, deleted = [], []
            for r in rows:
                if self._matches(self._hydrate(r)):
                    deleted.append(copy.deepcopy(r))
                else:
                    kept.append(r)
            self.db.tables[self.table] = kept
            return _Resp(deleted)

        matched = [self._hydrate(r) for r in rows]
        matched = [r for r in matched if self._matches(r)]
        for col, desc in reversed(self._order_specs):
            matched.sort(key=lambda r: (r.get(col) is None, str(r.get(col) or "")), reverse=desc)
        if self._range is not None:
            s, e = self._range
            matched = matched[s : e + 1]
        elif self._limit is not None:
            matched = matched[: self._limit]
        if self._single:
            return _Resp(matched[0] if matched else None)
        return _Resp(matched)


class _MemClient:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.tables = copy.deepcopy(tables)
        self.tx_by_id: Dict[str, dict] = {
            str(t.get("transaction_id")): t for t in self.tables.get("financial_transactions", []) if t.get("transaction_id")
        }
        self.ev_by_id: Dict[str, dict] = {
            str(e.get("event_id")): e for e in self.tables.get("event_store", []) if e.get("event_id")
        }

    def table(self, name: str) -> _MemQuery:
        return _MemQuery(self, name)

    def _apply_atomic_op(self, op: dict) -> None:
        op_type = op.get("type")
        if op_type == "post_financial_transaction":
            rec = op.get("record") or {}
            header = copy.deepcopy(rec.get("header_payload") or {})
            entries = copy.deepcopy(rec.get("entries_payload") or [])
            tx_id = str(header.get("transaction_id") or uuid.uuid4())
            header["transaction_id"] = tx_id
            ev_id = str(header.get("event_id") or "")
            if ev_id and ev_id not in self.ev_by_id and header.get("event_type"):
                ev = {
                    "event_id": ev_id,
                    "event_type": header["event_type"],
                    "payload": copy.deepcopy(header.get("payload") or {}),
                }
                self.tables.setdefault("event_store", []).append(ev)
                self.ev_by_id[ev_id] = ev
            self.tables.setdefault("financial_transactions", []).append(header)
            self.tx_by_id[tx_id] = header
            for e in entries:
                entry = copy.deepcopy(e)
                entry.setdefault("entry_id", str(uuid.uuid4()))
                entry["transaction_id"] = tx_id
                entry.setdefault("branch_id", header.get("branch_id"))
                self.tables.setdefault("financial_ledger_entries", []).append(entry)
            return

        tbl = op.get("table")
        if not tbl:
            return
        rows = self.tables.setdefault(tbl, [])
        rec = copy.deepcopy(op.get("record") or {})
        match = op.get("match") or {}
        if op_type in ("delete", "delete_pending") and tbl == "loan_schedule":
            lid = str(match.get("loan_id") or rec.get("loan_id") or "")
            self.tables["loan_schedule"] = [
                r for r in rows if not (str(r.get("loan_id")) == lid and str(r.get("status")) != "Paid")
            ]
        elif op_type == "insert":
            if tbl == "event_store" and rec.get("event_id"):
                self.ev_by_id[str(rec["event_id"])] = rec
            rows.append(rec)
        elif op_type == "update":
            for r in rows:
                if all(str(r.get(k)) == str(v) for k, v in match.items()):
                    r.update(rec)

    def rpc(self, fn_name: str, params: Optional[dict] = None):
        params = params or {}
        if fn_name in ("atomic_execute_operations", "atomic_execute_branch_treasury_ops"):
            for op in params.get("p_operations") or []:
                self._apply_atomic_op(op)
            return SimpleNamespace(execute=lambda: _Resp({"ok": True}))
        if fn_name == "post_financial_transaction":
            self._apply_atomic_op({
                "type": "post_financial_transaction",
                "record": {
                    "header_payload": params.get("p_header") or {},
                    "entries_payload": params.get("p_entries") or [],
                },
            })
            return SimpleNamespace(execute=lambda: _Resp({"ok": True}))
        return SimpleNamespace(execute=lambda: _Resp(None))


class _MemUoW:
    def __init__(self, tables: Dict[str, List[dict]]):
        self.client = _MemClient(tables)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        return False


def _gl_net_dr(uow: _MemUoW, branch_id: str, account_code: str) -> float:
    dr = 0.0
    cr = 0.0
    for e in uow.client.tables.get("financial_ledger_entries", []):
        if str(e.get("branch_id")) == str(branch_id) and str(e.get("account_code")) == str(account_code):
            amt = float(e.get("amount") or 0.0)
            if str(e.get("side") or "").lower() == "debit":
                dr += amt
            else:
                cr += amt
    return round(dr - cr, 2)


def _seed_gl_pair(uow: _MemUoW, branch_id: str, posting_date: str, event_type: str, dr_acct: str, cr_acct: str, amt: float):
    ev_id = str(uuid.uuid4())
    tx_id = str(uuid.uuid4())
    ev = {"event_id": ev_id, "event_type": event_type, "payload": {"branch_id": branch_id, "amount": amt}}
    tx = {"transaction_id": tx_id, "event_id": ev_id, "branch_id": branch_id, "posting_date": posting_date, "status": "Posted"}
    uow.client.tables.setdefault("event_store", []).append(ev)
    uow.client.ev_by_id[ev_id] = ev
    uow.client.tables.setdefault("financial_transactions", []).append(tx)
    uow.client.tx_by_id[tx_id] = tx
    uow.client.tables.setdefault("financial_ledger_entries", []).extend([
        {"entry_id": str(uuid.uuid4()), "transaction_id": tx_id, "branch_id": branch_id, "account_code": dr_acct, "side": "Debit", "amount": amt},
        {"entry_id": str(uuid.uuid4()), "transaction_id": tx_id, "branch_id": branch_id, "account_code": cr_acct, "side": "Credit", "amount": amt},
    ])


def _base_tables() -> Dict[str, List[dict]]:
    ClientStatusService._status_cache = {}
    return {
        "branches": [
            {"branch_id": "br-kol", "name": "Kola", "code": "KOL", "is_active": True, "is_operational": True},
            {"branch_id": "br-sag", "name": "Sagamu 1", "code": "SAG", "is_active": True, "is_operational": True},
            {"branch_id": "br-ho", "name": "Head Office", "code": "HO", "is_active": True, "is_operational": False},
        ],
        "client_statuses": [
            {"status_id": ON_LOAN_STATUS_ID, "name": "On Loan"},
            {"status_id": DEFAULTER_STATUS_ID, "name": "Defaulter"},
        ],
        "loan_products": [
            {"product_id": "p-daily", "name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
            {"product_id": "p-weekly", "name": "Weekly 12W", "repayment_cycle": "Weekly", "installments": 12},
            {"product_id": "p-monthly", "name": "Monthly 3M", "repayment_cycle": "Monthly", "installments": 3},
        ],
        "clients": [
            {"client_id": "c-w", "name": "Weekly Client", "branch_id": "br-kol", "officer_id": "u-co1", "status_id": ON_LOAN_STATUS_ID, "status": "On Loan", "is_deleted": False},
            {"client_id": "c-d", "name": "Daily Client", "branch_id": "br-kol", "officer_id": "u-co1", "status_id": ON_LOAN_STATUS_ID, "status": "On Loan", "is_deleted": False},
            {"client_id": "c-m", "name": "Monthly Client", "branch_id": "br-kol", "officer_id": "u-co1", "status_id": ON_LOAN_STATUS_ID, "status": "On Loan", "is_deleted": False},
            {"client_id": "c-sag", "name": "Sagamu Legacy", "branch_id": "br-sag", "officer_id": "u-co2", "status_id": ON_LOAN_STATUS_ID, "status": "On Loan", "is_deleted": False},
        ],
        "groups": [
            {"group_id": "g-w", "name": "Monday Group", "meeting_day": "Monday", "branch_id": "br-kol"},
            {"group_id": "g-d", "name": "Daily Group", "meeting_day": "Daily", "branch_id": "br-kol"},
            {"group_id": "g-m", "name": "Monthly Group", "meeting_day": "Monthly", "branch_id": "br-kol"},
        ],
        "client_memberships": [
            {"client_id": "c-w", "group_id": "g-w"},
            {"client_id": "c-d", "group_id": "g-d"},
            {"client_id": "c-m", "group_id": "g-m"},
        ],
        "loans": [],
        "loan_schedule": [],
        "repayments": [],
        "collection_performance": [],
        "client_status_history": [],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
        "audit_logs": [],
        "branch_closures": [],
    }


def _seed_kola_healthy_loans(tables: Dict[str, List[dict]]) -> None:
    # Weekly loan with 3 past-due installments (₦10,000 x 3 = ₦30,000 overdue -> Defaulter)
    tables["loans"].append({
        "loan_id": "L-W", "client_id": "c-w", "product_id": "p-weekly", "branch_id": "br-kol", "officer_id": "u-co1",
        "loan_amount": 120000.0, "active_credit": 120000.0, "total_due": 120000.0, "loan_repay": 10000.0,
        "status": "Active", "is_deleted": False, "start_date": "2026-11-02", "extra_fields": {"repayment_cycle": "Weekly"},
    })
    tables["loan_schedule"].extend([
        {"id": "sw-1", "loan_id": "L-W", "installment_number": 1, "due_date": "2026-11-16", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sw-2", "loan_id": "L-W", "installment_number": 2, "due_date": "2026-11-23", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sw-3", "loan_id": "L-W", "installment_number": 3, "due_date": "2026-11-30", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sw-4", "loan_id": "L-W", "installment_number": 4, "due_date": "2026-12-29", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending"},
    ])
    # Monthly loan: Nov 27 is overdue on Dec 15 (past Nov 30), Dec 14 is within Dec grace (NOT overdue)
    tables["loans"].append({
        "loan_id": "L-M", "client_id": "c-m", "product_id": "p-monthly", "branch_id": "br-kol", "officer_id": "u-co1",
        "loan_amount": 150000.0, "active_credit": 150000.0, "total_due": 150000.0, "loan_repay": 50000.0,
        "status": "Active", "is_deleted": False, "start_date": "2026-10-27", "extra_fields": {"repayment_cycle": "Monthly"},
    })
    tables["loan_schedule"].extend([
        {"id": "sm-1", "loan_id": "L-M", "installment_number": 1, "due_date": "2026-11-27", "total_due": 50000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sm-2", "loan_id": "L-M", "installment_number": 2, "due_date": "2026-12-14", "total_due": 50000.0, "paid_amount": 0.0, "status": "Pending"},
    ])
    # Daily loan: 1 overdue (₦2,000) + 1 due today (NOT overdue yet)
    tables["loans"].append({
        "loan_id": "L-D", "client_id": "c-d", "product_id": "p-daily", "branch_id": "br-kol", "officer_id": "u-co1",
        "loan_amount": 60000.0, "active_credit": 60000.0, "total_due": 60000.0, "loan_repay": 2000.0,
        "status": "Active", "is_deleted": False, "start_date": "2026-12-10", "extra_fields": {"repayment_cycle": "Daily"},
    })
    tables["loan_schedule"].extend([
        {"id": "sd-1", "loan_id": "L-D", "installment_number": 1, "due_date": "2026-12-14", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "sd-2", "loan_id": "L-D", "installment_number": 2, "due_date": "2026-12-15", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
    ])


def test_1_daily_overdue_sweep_end_to_end_and_idempotent():
    tables = _base_tables()
    _seed_kola_healthy_loans(tables)
    uow = _MemUoW(tables)
    _seed_gl_pair(uow, "br-kol", "2026-11-01", "CashTransferred_HO_In", "1000", "3100", 500000.0)
    _seed_gl_pair(uow, "br-kol", "2026-11-02", "LoanDisbursed", "1200", "1050", 330000.0)
    vault_before = _gl_net_dr(uow, "br-kol", "1000")

    res1 = OverdueAutomationService.run_daily_overdue_sweep(
        uow,
        branch_id="br-kol",
        evaluation_date=date(2026, 12, 15),
        posting_date=date(2026, 12, 15),
        actor_id="00000000-0000-0000-0000-000000000099",
        trigger_source="NIGHTLY_CRON_FAILSAFE",
    )
    assert res1["success"] is True
    assert res1["branches_evaluated"] == 1
    assert res1["loans_evaluated"] == 3
    assert res1["overdue_schedules_marked"] == 5  # 3 weekly + 1 monthly (Nov 27) + 1 daily (Dec 14)
    assert res1["new_defaulters_count"] == 1
    assert res1["collection_performance_logged"] == 5
    assert res1["gl_reclassified_branches"] == 1
    assert res1["gl_reclassified_net_delta"] == 82000.0  # 30k + 50k + 2k
    assert res1["audit_logged"] is True

    # Verify zero synthetic repayments rows written
    assert len(uow.client.tables["repayments"]) == 0
    # Verify collection_performance rows are NOT_PAID
    assert len(uow.client.tables["collection_performance"]) == 5
    assert all(r["status"] == "NOT_PAID" for r in uow.client.tables["collection_performance"])
    # Verify GL 1210 / 1200 split and untouched Vault Cash 1000
    assert _gl_net_dr(uow, "br-kol", "1210") == 82000.0
    assert _gl_net_dr(uow, "br-kol", "1200") == 248000.0
    assert _gl_net_dr(uow, "br-kol", "1200") + _gl_net_dr(uow, "br-kol", "1210") == 330000.0
    assert _gl_net_dr(uow, "br-kol", "1000") == vault_before
    # Verify Weekly defaulted & Monthly Dec grace row stayed Pending
    sched_map = {r["id"]: r["status"] for r in uow.client.tables["loan_schedule"]}
    assert sched_map["sw-1"] == "Overdue" and sched_map["sw-4"] == "Pending"
    assert sched_map["sm-1"] == "Overdue" and sched_map["sm-2"] == "Pending"
    assert sched_map["sd-1"] == "Overdue" and sched_map["sd-2"] == "Pending"
    # Verify audit history reads back cleanly
    hist = OverdueAutomationService.get_recent_sweep_runs(uow, limit=5)
    assert len(hist) == 1
    assert hist[0]["trigger_source"] == "NIGHTLY_CRON_FAILSAFE"

    # Repeat invocation on same date must make ZERO mutations
    res2 = OverdueAutomationService.run_daily_overdue_sweep(
        uow,
        branch_id="br-kol",
        evaluation_date=date(2026, 12, 15),
        posting_date=date(2026, 12, 15),
        trigger_source="NIGHTLY_CRON_FAILSAFE",
    )
    assert res2["overdue_schedules_marked"] == 0
    assert res2["new_defaulters_count"] == 0
    assert res2["collection_performance_logged"] == 0
    assert res2["gl_reclassified_branches"] == 0
    assert _gl_net_dr(uow, "br-kol", "1210") == 82000.0
    assert len(uow.client.tables["collection_performance"]) == 5


def test_2_daily_sweep_dry_run_makes_zero_mutations():
    tables = _base_tables()
    _seed_kola_healthy_loans(tables)
    uow = _MemUoW(tables)
    _seed_gl_pair(uow, "br-kol", "2026-11-02", "LoanDisbursed", "1200", "1050", 330000.0)
    before_snapshot = copy.deepcopy(uow.client.tables)

    res = OverdueAutomationService.run_daily_overdue_sweep(
        uow,
        branch_id="br-kol",
        evaluation_date=date(2026, 12, 15),
        posting_date=date(2026, 12, 15),
        dry_run=True,
    )
    assert res["dry_run"] is True
    assert res["overdue_schedules_marked"] == 5
    assert res["new_defaulters_count"] == 1
    assert res["collection_performance_logged"] == 5
    assert res["gl_reclassified_branches"] == 1
    assert res["gl_reclassified_net_delta"] == 82000.0
    assert res["audit_logged"] is False
    # Every table remains byte-for-byte unchanged
    assert uow.client.tables == before_snapshot


def test_3_negative_1200_safety_shield_protects_uncutover_branch():
    tables = _base_tables()
    _seed_kola_healthy_loans(tables)
    # Seed Sagamu 1 un-cutover legacy loan with ₦65,700 overdue
    tables["loans"].append({
        "loan_id": "L-SAG", "client_id": "c-sag", "product_id": "p-daily", "branch_id": "br-sag", "officer_id": "u-co2",
        "loan_amount": 100000.0, "active_credit": 99000.0, "total_due": 90750.0, "loan_repay": 65700.0,
        "status": "Active", "is_deleted": False, "start_date": "2026-11-28", "extra_fields": {"repayment_cycle": "Daily"},
    })
    tables["loan_schedule"].append({
        "id": "ss-1", "loan_id": "L-SAG", "installment_number": 1, "due_date": "2026-12-01",
        "total_due": 65700.0, "paid_amount": 0.0, "status": "Pending",
    })
    uow = _MemUoW(tables)
    # Healthy Kola GL 1200 = 330,000; Sagamu GL 1200 = -3,650 (no B/F cutover!)
    _seed_gl_pair(uow, "br-kol", "2026-11-02", "LoanDisbursed", "1200", "1050", 330000.0)
    _seed_gl_pair(uow, "br-sag", "2026-11-30", "RepaymentReceived", "1000", "1200", 3650.0)

    res = OverdueAutomationService.run_daily_overdue_sweep(
        uow,
        evaluation_date=date(2026, 12, 15),
        posting_date=date(2026, 12, 15),
    )
    assert res["branches_evaluated"] == 2  # Head Office excluded
    assert res["gl_reclassified_branches"] == 1
    assert res["gl_warnings_count"] == 1
    assert any(w["code"] == "insufficient_performing_balance" and w["branch_id"] == "br-sag" for w in res["warnings"])
    # Healthy Kola posted cleanly
    assert _gl_net_dr(uow, "br-kol", "1210") == 82000.0
    assert _gl_net_dr(uow, "br-kol", "1200") == 248000.0
    # Sagamu protected from going further negative!
    assert _gl_net_dr(uow, "br-sag", "1210") == 0.0
    assert _gl_net_dr(uow, "br-sag", "1200") == -3650.0
    sag_branch = next(b for b in res["branches"] if b["branch_id"] == "br-sag")
    assert sag_branch["gl_reclassification"]["reason"] == "insufficient_1200_headroom"


def test_4_eod_close_reclassifies_closed_day_immediately(monkeypatch):
    tables = _base_tables()
    tables["master_cashbook"] = [
        {"branch_id": "br-kol", "date": "2026-12-15", "opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 0.0, "closing_balance": 0.0, "status": "Open"},
    ]
    tables["loans"].append({
        "loan_id": "L-EOD", "client_id": "c-d", "product_id": "p-daily", "branch_id": "br-kol", "officer_id": "u-co1",
        "loan_amount": 50000.0, "active_credit": 50000.0, "total_due": 50000.0, "loan_repay": 2000.0,
        "status": "Active", "is_deleted": False, "start_date": "2026-12-15", "extra_fields": {"repayment_cycle": "Daily"},
    })
    tables["loan_schedule"].append({
        "id": "seod-1", "loan_id": "L-EOD", "installment_number": 1, "due_date": "2026-12-15",
        "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending",
    })
    uow = _MemUoW(tables)
    _seed_gl_pair(uow, "br-kol", "2026-12-01", "LoanDisbursed", "1200", "1050", 50000.0)

    monkeypatch.setattr(BusinessDateService, "is_operational_open", classmethod(lambda cls, *a, **kw: True))
    monkeypatch.setattr(BusinessDateService, "get_branch_closures", classmethod(lambda cls, *a, **kw: []))
    monkeypatch.setattr(BusinessDateService, "set_business_date", classmethod(lambda cls, *a, **kw: True))
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))

    ok = BusinessDateService.close_business_date(
        uow,
        branch_id="br-kol",
        posting_date=date(2026, 12, 15),
        closed_by="00000000-0000-0000-0000-000000000099",
    )
    assert ok is True
    # Dec 15's unpaid ₦2,000 installment is immediately reclassified onto Dec 15!
    assert _gl_net_dr(uow, "br-kol", "1210") == 2000.0
    assert _gl_net_dr(uow, "br-kol", "1200") == 48000.0
    assert uow.client.tables["loan_schedule"][0]["status"] == "Overdue"


def test_5_delayed_approval_replaces_provisional_schedule_without_duplicates(monkeypatch):
    from services import loan_product_engine

    tables = _base_tables()
    tables["loans"].append({
        "loan_id": "L-PEND", "client_id": "c-w", "product_id": "p-weekly", "branch_id": "br-kol", "officer_id": "u-co1",
        "loan_amount": 120000.0, "active_credit": 120000.0, "total_due": 120000.0, "loan_repay": 10000.0,
        "status": "Pending", "is_deleted": False, "start_date": "2026-12-08", "extra_fields": {"repayment_cycle": "Weekly"},
    })
    # 12 stale provisional Pending rows (3 past due)
    for i in range(1, 13):
        tables["loan_schedule"].append({
            "id": f"old-{i}", "loan_id": "L-PEND", "installment_number": i,
            "due_date": f"2026-12-{min(i, 28):02d}", "total_due": 10000.0, "paid_amount": 0.0, "status": "Pending",
        })
    uow = _MemUoW(tables)

    # First confirm Pending loans are excluded from the overdue automation sweep
    sweep_res = OverdueAutomationService.run_daily_overdue_sweep(
        uow, branch_id="br-kol", evaluation_date=date(2026, 12, 27), posting_date=date(2026, 12, 27)
    )
    assert sweep_res["loans_evaluated"] == 0
    assert sweep_res["overdue_schedules_marked"] == 0

    monkeypatch.setattr(
        loan_product_engine.LoanProductEngine,
        "calculate_loan_setup",
        staticmethod(lambda *a, **kw: {"freq": "Weekly", "duration": 12, "loan_repayment": 10000.0}),
    )

    ops: List[dict] = []
    loan_obj = SimpleNamespace(
        id="L-PEND", client_id="c-w", branch_id="br-kol", amount=120000.0,
        product_type="Weekly 12W", product_category="Finance", duration=12,
        loan_repay=10000.0, active_credit=120000.0, is_asset=False, extra_fields={},
    )
    ScheduleService.generate_schedule(uow, loan_obj, date(2026, 12, 29), defer_operations=ops)

    # delete_pending MUST precede all insert ops
    assert ops[0]["type"] == "delete_pending"
    assert ops[0]["table"] == "loan_schedule"
    assert ops[0]["match"] == {"loan_id": "L-PEND"}
    assert len([o for o in ops if o["type"] == "insert"]) == 12

    # Execute atomic ops -> exactly 12 clean future rows, zero duplicates
    uow.client.rpc("atomic_execute_operations", {"p_operations": ops}).execute()
    final_rows = uow.client.tables["loan_schedule"]
    assert len(final_rows) == 12
    assert all(str(r["due_date"]) > "2026-12-29" for r in final_rows)


def test_6_audit_collection_performance_reconciles_elapsed_schedule_misses(monkeypatch):
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))
    tables = _base_tables()
    _seed_kola_healthy_loans(tables)
    # Only sw-1 (2026-11-16) is already logged in collection_performance
    tables["collection_performance"].append({
        "id": "cp-existing", "client_id": "c-w", "loan_id": "L-W", "officer_id": "u-co1",
        "meeting_date": "2026-11-16", "expected_amount": 10000.0, "amount_paid": 0.0, "status": "NOT_PAID",
        "remarks": "Existing mark",
    })
    uow = _MemUoW(tables)
    repo = SupabaseAuditViewRepository(uow.client)

    rows = repo.get_collection_performance(
        branch_id="br-kol",
        date_from=date(2026, 11, 1),
        date_to=date(2026, 12, 31),
        limit=100,
    )
    keys = [(r["loan_id"], r["meeting_date"]) for r in rows]
    # No duplicate for 2026-11-16
    assert keys.count(("L-W", "2026-11-16")) == 1
    # Unlogged elapsed misses merged: sw-2, sw-3, sm-1, sd-1
    assert ("L-W", "2026-11-23") in keys
    assert ("L-W", "2026-11-30") in keys
    assert ("L-M", "2026-11-27") in keys
    assert ("L-D", "2026-12-14") in keys
    # Today/grace/future dates MUST NOT appear as missed
    assert ("L-W", "2026-12-29") not in keys
    assert ("L-M", "2026-12-14") not in keys
    assert ("L-D", "2026-12-15") not in keys


def test_7_cron_failsafe_and_admin_endpoints_security(monkeypatch):
    tables = _base_tables()
    _seed_kola_healthy_loans(tables)
    uow = _MemUoW(tables)
    _seed_gl_pair(uow, "br-kol", "2026-11-02", "LoanDisbursed", "1200", "1050", 330000.0)

    test_app = FastAPI()
    test_app.include_router(overdues_router)
    test_app.include_router(admin_system_router)
    test_app.dependency_overrides[get_uow] = lambda: uow
    client = TestClient(test_app)

    # A. Cron endpoint fails closed when secret unset or too short
    monkeypatch.delenv("ICARE_CRON_SECRET", raising=False)
    assert client.post("/api/v1/overdues/cron/daily-sweep").status_code == 503
    monkeypatch.setenv("ICARE_CRON_SECRET", "short")
    assert client.post("/api/v1/overdues/cron/daily-sweep").status_code == 503

    # B. Cron endpoint rejects missing/wrong secret
    secret = "icare-nightly-cron-secret-value-2026"
    monkeypatch.setenv("ICARE_CRON_SECRET", secret)
    assert client.post("/api/v1/overdues/cron/daily-sweep").status_code == 401
    assert client.post("/api/v1/overdues/cron/daily-sweep", headers={"X-ICARE-Cron-Secret": "wrong"}).status_code == 401

    # C. Cron endpoint accepts matching secret
    r_cron = client.post(
        "/api/v1/overdues/cron/daily-sweep?branch_id=br-kol&dry_run=true&evaluation_date=2026-12-15",
        headers={"X-ICARE-Cron-Secret": secret},
    )
    assert r_cron.status_code == 200
    assert r_cron.json()["trigger_source"] == "NIGHTLY_CRON_FAILSAFE"
    assert r_cron.json()["dry_run"] is True

    # D. Super Admin endpoints block Regular Admin and CO (403) and allow Super Admin (200)
    for denied_role in ("Admin", "CO"):
        test_app.dependency_overrides[get_current_user] = lambda role=denied_role: CurrentUser(
            id="u-x", username="u_x", role=role, branch="Head Office"
        )
        assert client.post("/api/v1/admin/system/technical/batch/overdue-sweep").status_code == 403
        assert client.get("/api/v1/admin/system/technical/batch/overdue-sweep/history").status_code == 403

    test_app.dependency_overrides[get_current_user] = lambda: CurrentUser(
        id="00000000-0000-0000-0000-000000000001",
        username="Master",
        role="Super Admin",
        branch="Head Office",
    )
    r_admin = client.post(
        "/api/v1/admin/system/technical/batch/overdue-sweep?branch_id=br-kol&evaluation_date=2026-12-15"
    )
    assert r_admin.status_code == 200
    assert r_admin.json()["trigger_source"] == "SUPER_ADMIN_MANUAL"
    assert r_admin.json()["gl_reclassified_net_delta"] == 82000.0

    r_hist = client.get("/api/v1/admin/system/technical/batch/overdue-sweep/history?limit=5")
    assert r_hist.status_code == 200
    assert len(r_hist.json()["items"]) == 1
