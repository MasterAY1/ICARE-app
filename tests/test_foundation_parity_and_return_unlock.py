"""
Regression suite for Foundation Fix Pack:
1. BM return unlock on RETURNED_FOR_CORRECTION (save bank statement & quick-post bank items),
   while keeping BM_SUBMITTED / AM_VERIFIED / AREA_SEALED / ADMIN_LOCKED strictly blocked (403).
2. Single-bank default and dual-bank month-end sweep unified 3-way bank reconciliation parity,
   plus unposted bank charges/interest diff reporting.
3. Period-matched month-end GL bank cutoff in FinanceDashboardService (period="today" mid-month)
   and AuditCommandService (prior month vs all-time RPC).
4. Paginated 1050/1051/1052 aggregation in DashboardService (Director liquidity & BM cash position)
   and BM Master Cashbook route (>1000 rows).
5. Read-only GET purity: CO dashboard, BM dashboard, and OverdueMonitorService never invoke
   ScheduleService.maybe_sync_overdue_states.
"""
from __future__ import annotations

import copy
from datetime import date
import os
import sys
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from api.dependencies import get_current_user, get_uow
from api.routes.bm.cashbook import router as bm_cashbook_router
from api.routes.bm.dashboard import router as bm_dashboard_router
from api.routes.co.dashboard import router as co_dashboard_router
from api.routes.reports import router as reports_router
from models.user import CurrentUser
from services.audit_command_service import AuditCommandService
from services.dashboard_service import DashboardService
from services.finance_dashboard_service import FinanceDashboardService
from services.overdue_monitor_service import OverdueMonitorService
from services.report_service import ReportService


class _Resp:
    def __init__(self, data: Any):
        self.data = data


class _MemQuery:
    def __init__(self, db: "_MemClient", table: str):
        self.db = db
        self.table = table
        self._op = "select"
        self._select = "*"
        self._payload: Any = None
        self._filters: List[tuple] = []
        self._orders: List[tuple] = []
        self._range: Optional[tuple] = None
        self._limit: Optional[int] = None
        self._on_conflict: Optional[str] = None

    def select(self, expr: str = "*", **kwargs):
        self._op = "select"
        self._select = expr or "*"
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

    def eq(self, col: str, val: Any):
        self._filters.append(("eq", col, val))
        return self

    def in_(self, col: str, vals: Any):
        self._filters.append(("in", col, list(vals or [])))
        return self

    def lte(self, col: str, val: Any):
        self._filters.append(("lte", col, val))
        return self

    def gte(self, col: str, val: Any):
        self._filters.append(("gte", col, val))
        return self

    def lt(self, col: str, val: Any):
        self._filters.append(("lt", col, val))
        return self

    def order(self, col: str, desc: bool = False):
        self._orders.append((col, bool(desc)))
        return self

    def limit(self, n: int):
        self._limit = int(n)
        return self

    def range(self, start: int, end: int):
        self._range = (int(start), int(end))
        return self

    def _hydrate(self, row: dict) -> dict:
        out = copy.deepcopy(row)
        if self.table == "financial_ledger_entries" and "financial_transactions" in self._select:
            tx_id = str(out.get("transaction_id") or "")
            tx = self.db.tx_by_id.get(tx_id)
            if tx is not None:
                tx_copy = copy.deepcopy(tx)
                if "event_store" in self._select and tx_copy.get("event_id"):
                    ev = self.db.ev_by_id.get(str(tx_copy["event_id"]))
                    if ev is not None:
                        tx_copy["event_store"] = copy.deepcopy(ev)
                out["financial_transactions"] = tx_copy
        return out

    @staticmethod
    def _field_val(row: dict, col: str) -> Any:
        if "." in col:
            cur: Any = row
            for part in col.split("."):
                if isinstance(cur, dict):
                    cur = cur.get(part)
                else:
                    return None
            return cur
        return row.get(col)

    def _match(self, row: dict) -> bool:
        for op, col, val in self._filters:
            rv = self._field_val(row, col)
            if op == "eq":
                if str(rv) != str(val):
                    return False
            elif op == "in":
                if str(rv) not in {str(v) for v in val}:
                    return False
            elif op == "lte":
                if rv is None or str(rv)[:10] > str(val)[:10]:
                    return False
            elif op == "gte":
                if rv is None or str(rv)[:10] < str(val)[:10]:
                    return False
            elif op == "lt":
                if rv is None or str(rv)[:10] >= str(val)[:10]:
                    return False
        return True

    def execute(self):
        if self._op == "upsert":
            rows = self.db.tables.setdefault(self.table, [])
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            keys = [k.strip() for k in (self._on_conflict or "").split(",") if k.strip()]
            for item in items:
                rec = copy.deepcopy(item)
                replaced = False
                if keys:
                    for idx, existing in enumerate(rows):
                        if all(str(existing.get(k)) == str(rec.get(k)) for k in keys):
                            rows[idx] = rec
                            replaced = True
                            break
                if not replaced:
                    rows.append(rec)
            return _Resp(copy.deepcopy(items))

        if self._op == "insert":
            rows = self.db.tables.setdefault(self.table, [])
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            for item in items:
                rows.append(copy.deepcopy(item))
            return _Resp(copy.deepcopy(items))

        if self._op == "update":
            rows = self.db.tables.get(self.table, [])
            updated = []
            for r in rows:
                if self._match(r):
                    r.update(copy.deepcopy(self._payload))
                    updated.append(copy.deepcopy(r))
            return _Resp(updated)

        src = self.db.tables.get(self.table, [])
        hydrated = [self._hydrate(r) for r in src]
        matched = [r for r in hydrated if self._match(r)]
        for col, desc in reversed(self._orders):
            matched.sort(key=lambda r: (r.get(col) is None, str(r.get(col) or "")), reverse=desc)

        if self._range is not None:
            s, e = self._range
            matched = matched[s : e + 1]
        elif self._limit is not None:
            matched = matched[: self._limit]
        else:
            # Simulate Supabase PostgREST 1,000-row cap on unpaginated .execute()
            matched = matched[:1000]
        return _Resp(matched)


class _MemClient:
    def __init__(self, tables: Dict[str, List[dict]], rpc_data: Optional[Dict[str, Any]] = None):
        self.tables = copy.deepcopy(tables)
        self.rpc_data = copy.deepcopy(rpc_data or {})
        self.tx_by_id = {
            str(t["transaction_id"]): t
            for t in self.tables.get("financial_transactions", [])
            if t.get("transaction_id")
        }
        self.ev_by_id = {
            str(e["event_id"]): e
            for e in self.tables.get("event_store", [])
            if e.get("event_id")
        }

    def table(self, name: str) -> _MemQuery:
        return _MemQuery(self, name)

    def rpc(self, fn_name: str, params: Optional[dict] = None):
        return SimpleNamespace(execute=lambda: _Resp(copy.deepcopy(self.rpc_data.get(fn_name, []))))


class _MemUoW:
    def __init__(self, tables: Dict[str, List[dict]], rpc_data: Optional[Dict[str, Any]] = None):
        self.client = _MemClient(tables, rpc_data=rpc_data)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        return False


def _add_tx_leg(
    tables: Dict[str, List[dict]],
    tx_id: str,
    branch_id: str,
    posting_date: str,
    account_code: str,
    side: str,
    amount: float,
    event_type: str = "",
):
    ev_id = f"ev-{tx_id}"
    if not any(t.get("transaction_id") == tx_id for t in tables["financial_transactions"]):
        if event_type:
            tables["event_store"].append({"event_id": ev_id, "event_type": event_type, "payload": {}})
        tables["financial_transactions"].append({
            "transaction_id": tx_id,
            "branch_id": branch_id,
            "posting_date": posting_date,
            "event_id": ev_id if event_type else None,
        })
    tables["financial_ledger_entries"].append({
        "transaction_id": tx_id,
        "branch_id": branch_id,
        "account_code": account_code,
        "side": side,
        "amount": amount,
    })


def test_1_bm_return_for_correction_unlocks_bank_statement_and_quick_post():
    bid = "11111111-1111-1111-1111-111111111111"
    tables: Dict[str, List[dict]] = {
        "branches": [{"branch_id": bid, "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True}],
        "monthly_report_submissions": [
            {"id": "sub-1", "branch_id": bid, "year": 2026, "month": 11, "status": "RETURNED_FOR_CORRECTION"}
        ],
        "monthly_statement_reconciliations": [
            {
                "branch_id": bid,
                "year": 2026,
                "month": 11,
                "data": {
                    "banks": [
                        {
                            "bank_name": "First Bank",
                            "account_number": "2010203040",
                            "opening_balance": 100000.0,
                            "bank_charges": 0.0,
                            "bank_interest": 0.0,
                            "closing_balance": 100000.0,
                        }
                    ],
                    "statement_reference": "FBN-NOV-01",
                },
            }
        ],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
    }
    uow = _MemUoW(tables)
    bm = CurrentUser(id="bm-1", username="bm_ogijo", role="Branch Manager", branch="Ogijo", branch_id=bid)

    test_app = FastAPI()
    test_app.include_router(reports_router)
    test_app.dependency_overrides[get_current_user] = lambda: bm
    test_app.dependency_overrides[get_uow] = lambda: uow
    client = TestClient(test_app)

    bank_payload = {
        "branch_name": "Ogijo",
        "year": 2026,
        "month": 11,
        "data": {
            "banks": [
                {
                    "bank_name": "First Bank",
                    "account_number": "2010203040",
                    "opening_balance": 100000.0,
                    "bank_charges": 500.0,
                    "bank_interest": 0.0,
                    "closing_balance": 120000.0,
                }
            ],
            "statement_reference": "FBN-NOV-02",
            "reconciliation_notes": "Updated per AM query",
        },
    }
    item_payload = {
        "branch_name": "Ogijo",
        "date": "2026-11-30",
        "entry_type": "BANK_CHARGES",
        "amount": 500.0,
        "bank_account_code": "1051",
        "reason": "Monthly SMS alert charge",
    }

    with patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_bank_interest_or_charge", return_value="tr-ok") as mock_post, \
         patch("services.idempotency_service.IdempotencyService.acquire_lock", return_value={"action": "PROCEED"}):
        for unlocked_status in ("DRAFT", "RETURNED", "RETURNED_FOR_CORRECTION"):
            uow.client.tables["monthly_report_submissions"][0]["status"] = unlocked_status
            assert client.post("/api/v1/reports/monthly-reconciliation", json=bank_payload).status_code == 200
            assert client.post(
                "/api/v1/reports/bank-reconciliation/post-bank-item",
                json={**item_payload, "idempotency_key": f"bank-item-{unlocked_status}"},
            ).status_code == 200
        assert mock_post.call_count == 3

        for locked_status in ("BM_SUBMITTED", "AM_VERIFIED", "AREA_SEALED", "ADMIN_LOCKED"):
            uow.client.tables["monthly_report_submissions"][0]["status"] = locked_status
            assert client.post("/api/v1/reports/monthly-reconciliation", json=bank_payload).status_code == 403
            assert client.post(
                "/api/v1/reports/bank-reconciliation/post-bank-item",
                json={**item_payload, "idempotency_key": f"bank-item-locked-{locked_status}"},
            ).status_code == 403


def test_2_single_bank_and_swept_dual_bank_unified_reconciliation_parity():
    b_single = "11111111-1111-1111-1111-111111111101"
    b_swept = "11111111-1111-1111-1111-111111111102"
    tables: Dict[str, List[dict]] = {
        "branches": [
            {"branch_id": b_single, "name": "SingleBankBranch", "code": "SBB", "is_active": True, "is_operational": True},
            {"branch_id": b_swept, "name": "SweptDualBranch", "code": "SDB", "is_active": True, "is_operational": True},
        ],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
        "monthly_statement_reconciliations": [
            {
                "branch_id": b_single,
                "year": 2026,
                "month": 11,
                "data": {
                    "banks": [
                        {
                            "bank_name": "First Bank",
                            "account_number": "1111",
                            "opening_balance": 0.0,
                            "bank_charges": 750.0,
                            "bank_interest": 1200.0,
                            "closing_balance": 250000.0,
                        }
                    ],
                    "statement_reference": "SBB-NOV",
                },
            },
            {
                "branch_id": b_swept,
                "year": 2026,
                "month": 11,
                "data": {
                    "banks": [
                        {
                            "bank_name": "Primary Bank",
                            "account_number": "2222",
                            "opening_balance": 0.0,
                            "bank_charges": 300.0,
                            "bank_interest": 0.0,
                            "closing_balance": 400000.0,
                        }
                    ],
                    "statement_reference": "SDB-NOV-UNIFIED",
                },
            },
        ],
    }
    # Single-bank branch: 250,000 in Primary Bank (1051), 500 bank charges posted (250 unposted diff), 0 interest posted (1200 unposted diff)
    _add_tx_leg(tables, "tx-s1", b_single, "2026-11-10", "1051", "Debit", 250000.0, "BankDeposited")
    _add_tx_leg(tables, "tx-s2", b_single, "2026-11-28", "4010", "Debit", 500.0, "BankChargeRecorded")
    # Swept dual-bank branch: 150,000 deposited to Secondary Bank (1052), 250,000 in Primary Bank (1051), swept at month-end to 1051
    _add_tx_leg(tables, "tx-d1", b_swept, "2026-11-05", "1051", "Debit", 250000.0, "BankDeposited")
    _add_tx_leg(tables, "tx-d2", b_swept, "2026-11-08", "1052", "Debit", 150000.0, "BankDeposited")
    _add_tx_leg(tables, "tx-d3", b_swept, "2026-11-30", "1051", "Debit", 150000.0, "BankTransfer")
    _add_tx_leg(tables, "tx-d3", b_swept, "2026-11-30", "1052", "Credit", 150000.0, "BankTransfer")
    _add_tx_leg(tables, "tx-d4", b_swept, "2026-11-30", "4010", "Debit", 300.0, "BankChargeRecorded")

    uow = _MemUoW(tables)
    with patch("services.overdue_metrics_service.OverdueMetricsService.compute_overdue_and_par_snapshot", return_value={"total_overdue_amount": 0.0}):
        rec_single = ReportService.get_monthly_statement_reconciliation(uow, b_single, 2026, 11)
        rec_swept = ReportService.get_monthly_statement_reconciliation(uow, b_swept, 2026, 11)

    assert rec_single["bank_variance"] == pytest.approx(0.0)
    assert rec_single["bank1_book_balance"] == pytest.approx(250000.0)
    assert rec_single["bank2_book_balance"] == pytest.approx(0.0)
    assert rec_single["unposted_bank_charges_diff"] == pytest.approx(250.0)
    assert rec_single["unposted_bank_interest_diff"] == pytest.approx(1200.0)

    assert rec_swept["bank_variance"] == pytest.approx(0.0)
    assert rec_swept["book_bank_balance"] == pytest.approx(400000.0)
    assert rec_swept["bank2_book_balance"] == pytest.approx(0.0)
    assert rec_swept["unposted_bank_charges_diff"] == pytest.approx(0.0)


def test_3_finance_and_audit_match_bank_statement_to_month_end_gl_balance():
    bid = "11111111-1111-1111-1111-111111111111"
    tables: Dict[str, List[dict]] = {
        "branches": [{"branch_id": bid, "name": "Kola", "code": "KOL", "is_active": True, "is_operational": True}],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
        "master_cashbook": [
            {"branch_id": bid, "date": "2026-11-30", "closing_balance": 0.0, "status": "CLOSED"},
            {"branch_id": bid, "date": "2026-12-10", "closing_balance": 0.0, "status": "CLOSED"},
        ],
        "monthly_statement_reconciliations": [
            {
                "branch_id": bid,
                "year": 2026,
                "month": 11,
                "data": {
                    "banks": [{"bank_name": "First Bank", "account_number": "1010", "closing_balance": 100000.0}],
                    "statement_reference": "NOV-STMT",
                },
            },
            {
                "branch_id": bid,
                "year": 2026,
                "month": 12,
                "data": {
                    "banks": [{"bank_name": "First Bank", "account_number": "1010", "closing_balance": 180000.0}],
                    "statement_reference": "DEC-STMT",
                },
            },
        ],
        "area_eod_confirmations": [],
        "monthly_report_submissions": [],
        "branch_closures": [],
        "loans": [],
        "repayments": [],
        "individual_savings": [],
        "group_savings": [],
        "internal_savings": [],
        "laps_savings": [],
        "correction_requests": [],
    }
    # Nov total bank = 100,000; Dec 5 = +50,000 (150k mid-month); Dec 20 = +30,000 (180k month-end)
    _add_tx_leg(tables, "tx-n1", bid, "2026-11-15", "1051", "Debit", 100000.0)
    _add_tx_leg(tables, "tx-d1", bid, "2026-12-05", "1051", "Debit", 50000.0)
    _add_tx_leg(tables, "tx-d2", bid, "2026-12-20", "1052", "Debit", 30000.0)

    # All-time RPC total is 180,000 (includes Dec entries), which previously caused false variance on Nov!
    rpc_data = {
        "get_branch_control_gl_balances": [
            {"branch_id": bid, "account_code": "1051", "total_debit": 150000.0, "total_credit": 0.0},
            {"branch_id": bid, "account_code": "1052", "total_debit": 30000.0, "total_credit": 0.0},
        ],
        "get_ledger_integrity_summary": [{"total_debits": 180000.0, "total_credits": 180000.0, "is_balanced": True}],
    }
    uow = _MemUoW(tables, rpc_data=rpc_data)

    with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=date(2026, 12, 10)), \
         patch("services.overdue_metrics_service.ScheduleService._get_wat_today", return_value=date(2026, 12, 10)):
        fin = FinanceDashboardService.build_finance_dashboard(uow, period="today", business_date="2026-12-10")
        b_fin = fin["branch_liquidity"][0]
        # Mid-month live balance reflects Dec 10 (150k), while Dec statement (180k) compares to Dec 31 GL (180k) -> 0 variance!
        assert b_fin["total_bank_balance"] == pytest.approx(150000.0)
        assert b_fin["bank_statement_variance"] == pytest.approx(0.0)
        assert b_fin["variance_status"] == "RECONCILED"

        aud = AuditCommandService.get_command_summary(uow, period="month", year=2026, month=11)
        b_aud = aud["branch_matrix"][0]
        # Nov statement (100k) compares to Nov 30 GL (100k), NOT all-time RPC (180k) -> 0 variance!
        assert b_aud["bank_variance"] == pytest.approx(0.0)
        assert b_aud["checks"]["bank_vs_position"] is True


def test_4_executive_liquidity_and_bm_cashbook_paginate_all_bank_accounts():
    bid = "11111111-1111-1111-1111-111111111111"
    tables: Dict[str, List[dict]] = {
        "branches": [{"branch_id": bid, "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True}],
        "financial_transactions": [],
        "financial_ledger_entries": [],
        "event_store": [],
        "master_cashbook": [
            {"branch_id": bid, "date": "2026-12-15", "opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 0.0, "closing_balance": 0.0, "status": "Open"}
        ],
    }
    # Insert 1,050 ledger rows across 1050, 1051, 1052 (exceeds PostgREST 1,000-row single-call cap)
    for i in range(1050):
        acct = "1050" if i < 350 else ("1051" if i < 700 else "1052")
        _add_tx_leg(tables, f"tx-{i}", bid, "2026-12-10", acct, "Debit", 100.0)

    uow = _MemUoW(tables)
    with patch("services.savings_service.SavingsService.get_branch_totals", return_value={"total_active_savings": 105000.0}), \
         patch("services.overdue_metrics_service.OverdueMetricsService.compute_overdue_and_par_snapshot", return_value={}):
        exec_data = DashboardService.get_director_dashboard_data(uow, target_date=date(2026, 12, 15))
    # 1,050 rows * 100 = 105,000 -> 100.0% coverage (would be <100% if truncated or missing 1051/1052)
    assert "100.0%" in exec_data["strategic_alerts"][1]

    uow.cashbook = SimpleNamespace(
        _resolve_branch_id=lambda b: bid,
        find_by_date_and_branch=lambda d, b: None,
    )
    bm_user = CurrentUser(id="bm-1", username="bm_ogijo", role="Branch Manager", branch="Ogijo", branch_id=bid)
    test_app = FastAPI()
    test_app.include_router(bm_cashbook_router)
    test_app.dependency_overrides[get_current_user] = lambda: bm_user
    test_app.dependency_overrides[get_uow] = lambda: uow
    client = TestClient(test_app)

    with patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection", return_value={"opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 0.0, "closing_balance": 0.0, "status": "Open"}), \
         patch("services.financial_reconciliation_service.FinancialReconciliationService.get_daily_collection_arrears_tally", return_value={}), \
         patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
         patch("services.business_date_service.BusinessDateService.get_unclosed_previous_dates", return_value=[]):
        resp = client.get("/api/v1/bm/cashbook/daily?branch_name=Ogijo&date=2026-12-15")
    assert resp.status_code == 200, resp.text
    assert resp.json()["bank_balance"] == pytest.approx(105000.0)


def test_5_readonly_get_purity_zero_maybe_sync_calls():
    bid = "11111111-1111-1111-1111-111111111111"
    uow = _MemUoW({
        "branches": [{"branch_id": bid, "name": "Ogijo", "code": "OGI", "is_active": True, "is_operational": True}],
        "loans": [],
        "withdrawal_requests": [],
        "correction_requests": [],
    })
    co = CurrentUser(id="co-1", username="co_ogijo", role="CO", branch="Ogijo", branch_id=bid)
    bm = CurrentUser(id="bm-1", username="bm_ogijo", role="Branch Manager", branch="Ogijo", branch_id=bid)
    auditor = CurrentUser(id="aud-1", username="auditor_ho", role="Auditor", branch="Head Office")

    test_app = FastAPI()
    test_app.include_router(co_dashboard_router)
    test_app.include_router(bm_dashboard_router)
    test_app.dependency_overrides[get_uow] = lambda: uow
    client = TestClient(test_app)

    with patch("services.schedule_service.ScheduleService.maybe_sync_overdue_states") as mock_sync, \
         patch("services.dashboard_service.DashboardService.get_co_dashboard_data", return_value={"welcome": {"officer_name": "co_ogijo", "branch_name": "Ogijo", "date_str": "15 Dec 2026", "date_iso": "2026-12-15", "meeting_day": "Tuesday", "time_str": "09:00"}, "branch_closure": {"is_closed": False, "reason": None}, "repayment_summary": {}, "savings": {}, "repayment_status": {}, "meeting_portfolio": [], "attention_list": [], "cash_position": {}}), \
         patch("services.dashboard_service.DashboardService.get_bm_dashboard_data", return_value={"branch_summary": {}, "branch_cash_position": {}, "officer_collection_status": [], "pending_loans": [], "branch_name": "Ogijo", "business_date": "2026-12-15", "meeting_day": "Tuesday", "is_closed": False, "closure_reason": ""}), \
         patch("services.business_date_service.BusinessDateService.get_unclosed_previous_dates", return_value=[]):
        test_app.dependency_overrides[get_current_user] = lambda: co
        r_co = client.get("/api/v1/co/dashboard?date=2026-12-15")
        assert r_co.status_code == 200, r_co.text

        test_app.dependency_overrides[get_current_user] = lambda: bm
        r_bm = client.get("/api/v1/bm/dashboard?date=2026-12-15")
        assert r_bm.status_code == 200, r_bm.text

        OverdueMonitorService.get_monitor_overview(
            uow, auditor, period="month", year=2026, month=12, business_date="2026-12-15"
        )
        assert mock_sync.call_count == 0
