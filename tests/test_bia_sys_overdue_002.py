"""
Verification suite for BIA-SYS-OVERDUE-002:
- Strict after-close overdue cutoffs (Daily/Weekly: eval_date > due_date; Monthly: eval_date > month_end)
- Automatic Pending -> Overdue schedule transitions & >= 3 missed -> Defaulter escalation
- Zero manual NOT_PAID dependency across InstitutionPerformanceService, OverdueMonitorService,
  DashboardService, PortfolioService, ReportService, and BusinessDateService.close_business_date
"""

from datetime import date
from types import SimpleNamespace
from typing import Any, Dict, List, Optional
import copy
import os
import sys

import pytest

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from models.user import CurrentUser
from services.schedule_service import ScheduleService
from services.overdue_metrics_service import OverdueMetricsService
from services.overdue_monitor_service import OverdueMonitorService
from services.institution_performance_service import InstitutionPerformanceService
from services.dashboard_service import DashboardService
from services.portfolio_service import PortfolioService
from services.report_service import ReportService
from services.business_date_service import BusinessDateService
from services.client_status_service import ClientStatusService


DEFAULTER_STATUS_ID = "11111111-1111-1111-1111-111111110009"
ON_LOAN_STATUS_ID = "11111111-1111-1111-1111-111111110002"


class _Resp:
    def __init__(self, data: Any, count: Optional[int] = None):
        self.data = data
        self.count = count


class _InMemQuery:
    def __init__(self, db: "_InMemClient", table_name: str):
        self._db = db
        self._table = table_name
        self._op = "select"
        self._select_cols = "*"
        self._filters: List[Any] = []
        self._payload: Any = None
        self._order_specs: List[tuple] = []
        self._limit: Optional[int] = None
        self._range: Optional[tuple] = None
        self._count_mode: Optional[str] = None
        self._single = False

    def select(self, *args, **kwargs):
        self._op = "select"
        if args:
            self._select_cols = str(args[0])
        self._count_mode = kwargs.get("count")
        return self

    def insert(self, payload: Any, **kwargs):
        self._op = "insert"
        self._payload = payload
        return self

    def update(self, payload: Dict[str, Any], **kwargs):
        self._op = "update"
        self._payload = payload
        return self

    def upsert(self, payload: Any, **kwargs):
        self._op = "upsert"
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

    def in_(self, col: str, vals: List[Any]):
        self._filters.append(("in", col, list(vals or [])))
        return self

    def is_(self, col: str, val: Any):
        self._filters.append(("is", col, val))
        return self

    def ilike(self, col: str, pattern: str):
        self._filters.append(("ilike", col, pattern))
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

    @staticmethod
    def _matches(row: Dict[str, Any], op: str, col: str, val: Any) -> bool:
        rv = row.get(col)
        if op == "eq":
            if isinstance(rv, bool) or isinstance(val, bool):
                return rv == val
            return str(rv) == str(val)
        if op == "neq":
            return rv != val
        if op == "in":
            return rv in val or str(rv) in [str(x) for x in val]
        if op == "is":
            if val is None or str(val).lower() == "null":
                return rv is None
            return rv is val
        if op == "ilike":
            needle = str(val or "").strip("%").lower()
            return needle in str(rv or "").lower()
        if rv is None:
            return False
        s_rv = str(rv)
        s_val = str(val)
        if op == "lt":
            return s_rv < s_val
        if op == "lte":
            return s_rv <= s_val
        if op == "gt":
            return s_rv > s_val
        if op == "gte":
            return s_rv >= s_val
        return True

    def _row_ok(self, row: Dict[str, Any]) -> bool:
        return all(self._matches(row, op, col, val) for op, col, val in self._filters)

    def _hydrate_joins(self, row: Dict[str, Any]) -> Dict[str, Any]:
        cols = self._select_cols or ""
        if "loan_products(" in cols and row.get("product_id"):
            for lp in self._db.tables.get("loan_products", []):
                if str(lp.get("product_id")) == str(row.get("product_id")):
                    row["loan_products"] = copy.deepcopy(lp)
                    break
        if "clients(" in cols and row.get("client_id"):
            for cli in self._db.tables.get("clients", []):
                if str(cli.get("client_id")) == str(row.get("client_id")):
                    row["clients"] = copy.deepcopy(cli)
                    break
        if "groups(" in cols and row.get("group_id"):
            for grp in self._db.tables.get("groups", []):
                gid = grp.get("id") or grp.get("group_id")
                if str(gid) == str(row.get("group_id")):
                    row["groups"] = copy.deepcopy(grp)
                    break
        return row

    def execute(self):
        rows = self._db.tables.setdefault(self._table, [])

        if self._op == "insert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            inserted = []
            for item in items:
                rec = copy.deepcopy(item)
                if "id" not in rec:
                    rec["id"] = f"{self._table}-{len(rows) + 1}"
                rows.append(rec)
                inserted.append(copy.deepcopy(rec))
            return _Resp(inserted)

        if self._op == "upsert":
            items = self._payload if isinstance(self._payload, list) else [self._payload]
            for item in items:
                rows.append(copy.deepcopy(item))
            return _Resp(copy.deepcopy(items))

        if self._op == "update":
            updated = []
            for row in rows:
                if self._row_ok(row):
                    row.update(copy.deepcopy(self._payload))
                    updated.append(copy.deepcopy(row))
            return _Resp(updated)

        if self._op == "delete":
            kept = []
            deleted = []
            for row in rows:
                if self._row_ok(row):
                    deleted.append(copy.deepcopy(row))
                else:
                    kept.append(row)
            self._db.tables[self._table] = kept
            return _Resp(deleted)

        matched = [self._hydrate_joins(copy.deepcopy(r)) for r in rows if self._row_ok(r)]
        for col, desc in reversed(self._order_specs):
            matched.sort(key=lambda r: (r.get(col) is None, str(r.get(col) or "")), reverse=desc)

        total_count = len(matched)
        if self._range is not None:
            s, e = self._range
            matched = matched[s : e + 1]
        elif self._limit is not None:
            matched = matched[: self._limit]

        if self._single:
            return _Resp(matched[0] if matched else None, count=total_count if self._count_mode else None)
        return _Resp(matched, count=total_count if self._count_mode else None)


class _InMemClient:
    def __init__(self, tables: Dict[str, List[Dict[str, Any]]]):
        self.tables = copy.deepcopy(tables)

    def table(self, name: str) -> _InMemQuery:
        return _InMemQuery(self, name)

    def rpc(self, fn_name: str, params: Optional[Dict[str, Any]] = None):
        if fn_name == "atomic_execute_operations":
            ops = (params or {}).get("p_operations") or []
            for op in ops:
                op_type = op.get("type")
                tbl = op.get("table")
                rec = op.get("record") or {}
                match = op.get("match") or {}
                if not tbl:
                    continue
                target_rows = self.tables.setdefault(tbl, [])
                if op_type == "update":
                    for row in target_rows:
                        if all(str(row.get(k)) == str(v) for k, v in match.items()):
                            row.update(copy.deepcopy(rec))
                elif op_type == "insert":
                    target_rows.append(copy.deepcopy(rec))
            return SimpleNamespace(execute=lambda: _Resp({"ok": True}))
        return SimpleNamespace(execute=lambda: _Resp(None))


class _InMemUoW:
    def __init__(self, tables: Dict[str, List[Dict[str, Any]]]):
        self.client = _InMemClient(tables)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc_val, exc_tb):
        return False


def _base_tables() -> Dict[str, List[Dict[str, Any]]]:
    u_co1 = {
        "id": "u-co1",
        "username": "co_sag1",
        "full_name": "Ada Okafor",
        "role": "Credit Officer",
        "branch_id": "br-sag",
        "branch": "Sagamu 1",
        "status": "Active",
        "is_active": True,
    }
    u_co2 = {
        "id": "u-co2",
        "username": "co_kol1",
        "full_name": "Bola Ade",
        "role": "Credit Officer",
        "branch_id": "br-kol",
        "branch": "Kola",
        "status": "Active",
        "is_active": True,
    }
    u_bm1 = {
        "id": "10000000-0000-0000-0000-000000000001",
        "username": "bm_sag1",
        "full_name": "Sagamu BM",
        "role": "Branch Manager",
        "branch_id": "br-sag",
        "branch": "Sagamu 1",
        "status": "Active",
        "is_active": True,
    }
    return {
        "branches": [
            {"branch_id": "br-sag", "name": "Sagamu 1", "branch_name": "Sagamu 1", "code": "SAG1", "status": "Active", "is_operational": True, "is_active": True},
            {"branch_id": "br-kol", "name": "Kola", "branch_name": "Kola", "code": "KOL1", "status": "Active", "is_operational": True, "is_active": True},
        ],
        "users": [u_co1, u_co2, u_bm1],
        "app_users": [u_co1, u_co2, u_bm1],
        "user_roles": [
            {"user_id": u_co1["id"], "roles": {"name": "CO"}, "app_users": u_co1},
            {"user_id": u_co2["id"], "roles": {"name": "CO"}, "app_users": u_co2},
            {"user_id": u_bm1["id"], "roles": {"name": "BM"}, "app_users": u_bm1},
        ],
        "client_statuses": [
            {"status_id": ON_LOAN_STATUS_ID, "name": "On Loan"},
            {"status_id": DEFAULTER_STATUS_ID, "name": "Defaulter"},
        ],
        "loan_products": [
            {"product_id": "prod-w", "name": "Weekly Business Loan", "category": "Microcredit", "repayment_cycle": "Weekly", "installments": 20},
            {"product_id": "prod-m", "name": "Monthly SME Loan", "category": "SME", "repayment_cycle": "Monthly", "installments": 6},
        ],
        "clients": [
            {
                "client_id": "c-1",
                "client_code": "SAG-01-001",
                "name": "Tunde Bakare",
                "full_name": "Tunde Bakare",
                "branch_id": "br-sag",
                "officer_id": "u-co1",
                "group_id": "grp-1",
                "status_id": ON_LOAN_STATUS_ID,
                "status": "On Loan",
                "created_at": "2026-11-15T09:00:00Z",
                "is_deleted": False,
            },
            {
                "client_id": "c-2",
                "client_code": "KOL-01-001",
                "name": "Grace Ojo",
                "full_name": "Grace Ojo",
                "branch_id": "br-kol",
                "officer_id": "u-co2",
                "group_id": "grp-2",
                "status_id": ON_LOAN_STATUS_ID,
                "status": "On Loan",
                "created_at": "2026-11-01T09:00:00Z",
                "is_deleted": False,
            },
        ],
        "groups": [
            {"id": "grp-1", "group_id": "grp-1", "name": "Unity Women", "branch_id": "br-sag", "officer_id": "u-co1", "meeting_day": "Tuesday"},
            {"id": "grp-2", "group_id": "grp-2", "name": "Progressive SME", "branch_id": "br-kol", "officer_id": "u-co2", "meeting_day": "Monday"},
        ],
        "client_memberships": [
            {"client_id": "c-1", "group_id": "grp-1"},
            {"client_id": "c-2", "group_id": "grp-2"},
        ],
        "loans": [],
        "loan_schedule": [],
        "repayments": [],
        "client_status_history": [],
        "branch_closures": [],
        "bank_holidays": [],
        "system_business_dates": [
            {"branch_id": "br-sag", "current_business_date": "2026-12-15", "is_closed": False},
            {"branch_id": "br-kol", "current_business_date": "2026-12-15", "is_closed": False},
        ],
        "master_cashbook": [
            {"branch_id": "br-sag", "date": "2026-12-15", "opening_balance": 0.0, "total_inflows": 0.0, "total_outflows": 0.0, "closing_balance": 0.0, "status": "Open"},
        ],
        "co_cashbooks": [],
        "branch_treasury_requests": [],
        "savings_transactions": [],
        "savings_accounts": [],
        "assets_inventory": [],
        "asset_sales": [],
        "loan_payoff_excess_records": [],
    }


def test_1_daily_weekly_same_day_cutoff_and_next_day_overdue():
    """Same-day unpaid weekly dues are 0 overdue until the day closes; next day they become overdue with 0 NOT_PAID rows."""
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-W1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-12-08",
            "disbursement_date": "2026-12-08",
            "loan_amount": 50000.0,
            "active_credit": 60000.0,
            "loan_repay": 60000.0,
            "total_due": 60000.0,
            "status": "Active",
            "product_category": "Microcredit",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].append(
        {
            "id": "sch-w1",
            "loan_id": "L-W1",
            "installment_number": 1,
            "due_date": "2026-12-15",
            "principal": 2500.0,
            "interest": 500.0,
            "fees": 0.0,
            "total_due": 3000.0,
            "paid_amount": 0.0,
            "status": "Pending",
        }
    )
    uow = _InMemUoW(tables)

    assert ScheduleService.is_installment_overdue(date(2026, 12, 15), date(2026, 12, 15), "Weekly") is False
    assert ScheduleService.is_installment_overdue(date(2026, 12, 15), date(2026, 12, 16), "Weekly") is True
    assert ScheduleService.is_installment_overdue(date(2026, 12, 15), date(2026, 12, 15), "Daily") is False
    assert ScheduleService.is_installment_overdue(date(2026, 12, 15), date(2026, 12, 16), "Daily") is True

    snap_same_day = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_id="br-sag",
        evaluation_date=date(2026, 12, 15),
    )
    assert snap_same_day["total_overdue_amount"] == 0.0
    assert snap_same_day["overdue_loans_count"] == 0

    snap_next_day = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_id="br-sag",
        evaluation_date=date(2026, 12, 16),
    )
    assert snap_next_day["total_overdue_amount"] == 3000.0
    assert snap_next_day["overdue_loans_count"] == 1
    assert snap_next_day["par_pct"] == pytest.approx(5.0)


def test_2_monthly_month_end_grace_rule():
    """Monthly due on 2026-11-27 is NOT overdue on 2026-11-30, and IS overdue on 2026-12-01."""
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-M1",
            "client_id": "c-2",
            "product_id": "prod-m",
            "branch_id": "br-kol",
            "officer_id": "u-co2",
            "date": "2026-10-27",
            "disbursement_date": "2026-10-27",
            "loan_amount": 200000.0,
            "active_credit": 240000.0,
            "loan_repay": 240000.0,
            "total_due": 240000.0,
            "status": "Active",
            "product_category": "SME",
            "is_deleted": False,
            "extra_fields": {"cycle": "Monthly"},
        }
    )
    tables["loan_schedule"].append(
        {
            "id": "sch-m1",
            "loan_id": "L-M1",
            "installment_number": 1,
            "due_date": "2026-11-27",
            "principal": 40000.0,
            "interest": 10000.0,
            "fees": 0.0,
            "total_due": 50000.0,
            "paid_amount": 0.0,
            "status": "Pending",
        }
    )
    uow = _InMemUoW(tables)

    assert ScheduleService.overdue_deadline(date(2026, 11, 27), "Monthly") == date(2026, 11, 30)
    assert ScheduleService.is_installment_overdue(date(2026, 11, 27), date(2026, 11, 30), "Monthly") is False
    assert ScheduleService.is_installment_overdue(date(2026, 11, 27), date(2026, 12, 1), "Monthly") is True

    snap_nov30 = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_id="br-kol",
        evaluation_date=date(2026, 11, 30),
    )
    assert snap_nov30["total_overdue_amount"] == 0.0
    assert snap_nov30["overdue_loans_count"] == 0

    snap_dec1 = OverdueMetricsService.compute_overdue_and_par_snapshot(
        uow,
        branch_id="br-kol",
        evaluation_date=date(2026, 12, 1),
    )
    assert snap_dec1["total_overdue_amount"] == 50000.0
    assert snap_dec1["overdue_loans_count"] == 1


def test_3_sync_overdue_and_defaulter_states_idempotent():
    """Sync marks past-due Pending rows Overdue, keeps today Pending, escalates >=3 missed to Defaulter, and is idempotent."""
    ClientStatusService._status_cache = {}
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-S1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-11-20",
            "disbursement_date": "2026-11-20",
            "loan_amount": 40000.0,
            "active_credit": 48000.0,
            "loan_repay": 48000.0,
            "total_due": 48000.0,
            "status": "Active",
            "product_category": "Microcredit",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].extend(
        [
            {"id": "s1", "loan_id": "L-S1", "installment_number": 1, "due_date": "2026-12-01", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s2", "loan_id": "L-S1", "installment_number": 2, "due_date": "2026-12-08", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s3", "loan_id": "L-S1", "installment_number": 3, "due_date": "2026-12-10", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s4", "loan_id": "L-S1", "installment_number": 4, "due_date": "2026-12-15", "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)

    res1 = ScheduleService.sync_overdue_and_defaulter_states(
        uow,
        branch_id="br-sag",
        evaluation_date=date(2026, 12, 15),
        force=True,
    )
    assert res1["success"] is True
    assert res1["overdue_schedules_marked"] == 3
    assert res1["new_defaulters_count"] == 1

    sched_by_id = {r["id"]: r for r in uow.client.tables["loan_schedule"]}
    assert sched_by_id["s1"]["status"] == "Overdue"
    assert sched_by_id["s2"]["status"] == "Overdue"
    assert sched_by_id["s3"]["status"] == "Overdue"
    assert sched_by_id["s4"]["status"] == "Pending"

    assert uow.client.tables["loans"][0]["status"] == "Defaulter"
    assert uow.client.tables["clients"][0]["status_id"] == DEFAULTER_STATUS_ID
    assert len(uow.client.tables["client_status_history"]) == 1
    assert uow.client.tables["client_status_history"][0]["trigger_type"] == "SYSTEM"

    # Repeat invocation must be strictly idempotent
    res2 = ScheduleService.sync_overdue_and_defaulter_states(
        uow,
        branch_id="br-sag",
        evaluation_date=date(2026, 12, 15),
        force=True,
    )
    assert res2["overdue_schedules_marked"] == 0
    assert res2["new_defaulters_count"] == 0
    assert len(uow.client.tables["client_status_history"]) == 1


def test_4_institution_performance_today_vs_month_and_zero_manual_marks():
    """Today period_new_overdues is 0 for today-due unpaid schedules while cumulative overdue_amount stays intact; Month captures past-due."""
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-P1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-11-25",
            "disbursement_date": "2026-11-25",
            "loan_amount": 30000.0,
            "active_credit": 36000.0,
            "loan_repay": 36000.0,
            "total_due": 36000.0,
            "status": "Active",
            "product_category": "Microcredit",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].extend(
        [
            {"id": "p1", "loan_id": "L-P1", "installment_number": 1, "due_date": "2026-12-08", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "p2", "loan_id": "L-P1", "installment_number": 2, "due_date": "2026-12-15", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)

    perf_today = InstitutionPerformanceService.compute_institution_performance(
        uow,
        year=2026,
        month=12,
        period="today",
        business_date="2026-12-15",
    )
    sag_today = next(b for b in perf_today["branch_performance"]["rankings"] if b["branch_id"] == "br-sag")
    assert sag_today["expected_repayment"] == 3000.0
    assert sag_today["period_new_overdues"] == 0.0
    assert sag_today["overdue_amount"] == 3000.0

    perf_month = InstitutionPerformanceService.compute_institution_performance(
        uow,
        year=2026,
        month=12,
        period="month",
        business_date="2026-12-15",
    )
    sag_month = next(b for b in perf_month["branch_performance"]["rankings"] if b["branch_id"] == "br-sag")
    assert sag_month["expected_repayment"] == 6000.0
    assert sag_month["period_new_overdues"] == 3000.0
    assert sag_month["overdue_amount"] == 3000.0


def test_5_overdue_monitor_active_credit_outstanding_and_clients_count():
    """OverdueMonitorService exposes exact active_credit, outstanding_balance, overdue_clients_count, missed_installments, and Monthly grace days_overdue."""
    tables = _base_tables()
    tables["loans"].extend(
        [
            {
                "loan_id": "L-OM1",
                "client_id": "c-1",
                "product_id": "prod-w",
                "branch_id": "br-sag",
                "officer_id": "u-co1",
                "date": "2026-11-20",
                "disbursement_date": "2026-11-20",
                "loan_amount": 50000.0,
                "active_credit": 60000.0,
                "loan_repay": 60000.0,
                "total_due": 60000.0,
                "status": "Active",
                "product_category": "Microcredit",
                "is_deleted": False,
                "extra_fields": {"cycle": "Weekly"},
            },
            {
                "loan_id": "L-OM2",
                "client_id": "c-2",
                "product_id": "prod-m",
                "branch_id": "br-kol",
                "officer_id": "u-co2",
                "date": "2026-10-27",
                "disbursement_date": "2026-10-27",
                "loan_amount": 100000.0,
                "active_credit": 120000.0,
                "loan_repay": 120000.0,
                "total_due": 120000.0,
                "status": "Active",
                "product_category": "SME",
                "is_deleted": False,
                "extra_fields": {"cycle": "Monthly"},
            },
        ]
    )
    tables["loan_schedule"].extend(
        [
            {"id": "om-s1", "loan_id": "L-OM1", "installment_number": 1, "due_date": "2026-12-01", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "om-s2", "loan_id": "L-OM1", "installment_number": 2, "due_date": "2026-12-08", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "om-s3", "loan_id": "L-OM1", "installment_number": 3, "due_date": "2026-12-15", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "om-s4", "loan_id": "L-OM2", "installment_number": 1, "due_date": "2026-11-27", "total_due": 20000.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)
    admin_user = CurrentUser(id="u-adm", username="admin", role="Admin", branch="Head Office")

    overview = OverdueMonitorService.get_monitor_overview(
        uow,
        admin_user,
        period="month",
        year=2026,
        month=12,
        business_date="2026-12-15",
    )
    assert overview["client_details_included"] is False
    assert overview["clients"] == []
    assert overview["summary"]["overdue_loans_count"] == 2
    assert overview["summary"]["total_overdue_amount"] == 26000.0

    sag_row = next(b for b in overview["branches"] if b["branch_id"] == "br-sag")
    assert sag_row["active_credit"] == 60000.0
    assert sag_row["outstanding_balance"] == 60000.0
    assert sag_row["overdue_clients_count"] == 1
    assert sag_row["overdue_amount"] == 6000.0

    sag_officer = next(o for o in overview["officers"] if o["officer_id"] == "u-co1")
    assert sag_officer["active_credit"] == 60000.0
    assert sag_officer["outstanding_balance"] == 60000.0
    assert sag_officer["overdue_clients_count"] == 1

    # Verify BM-level client dossier metrics (Monthly grace + missed_installments count)
    bm_sag = CurrentUser(id="bm-sag", username="bm_sag1", role="Branch Manager", branch="Sagamu 1", branch_id="br-sag")
    sag_mon = OverdueMonitorService.get_monitor_overview(
        uow, bm_sag, period="month", year=2026, month=12, business_date="2026-12-15",
    )
    assert sag_mon["client_details_included"] is True
    assert sag_mon["clients"][0]["missed_installments"] == 2

    bm_kol = CurrentUser(id="bm-kol", username="bm_kol1", role="Branch Manager", branch="Kola", branch_id="br-kol")
    kol_mon = OverdueMonitorService.get_monitor_overview(
        uow, bm_kol, period="month", year=2026, month=12, business_date="2026-12-15",
    )
    # Monthly 2026-11-27 has deadline 2026-11-30 -> 15 days overdue as of 2026-12-15
    assert kol_mon["clients"][0]["days_overdue"] == 15


def test_6_dashboard_payment_breakdown_includes_defaulter_and_disbursed(monkeypatch):
    """DashboardService._calculate_payment_breakdown computes schedule metrics for Defaulter and Disbursed loans too."""
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))
    tables = _base_tables()
    tables["loans"].extend(
        [
            {
                "loan_id": "L-D1",
                "client_id": "c-1",
                "product_id": "prod-w",
                "branch_id": "br-sag",
                "officer_id": "u-co1",
                "date": "2026-11-20",
                "loan_amount": 50000.0,
                "active_credit": 60000.0,
                "loan_repay": 60000.0,
                "total_due": 60000.0,
                "status": "Defaulter",
                "is_deleted": False,
                "extra_fields": {"cycle": "Weekly"},
            },
            {
                "loan_id": "L-D2",
                "client_id": "c-2",
                "product_id": "prod-w",
                "branch_id": "br-sag",
                "officer_id": "u-co1",
                "date": "2026-12-08",
                "loan_amount": 25000.0,
                "active_credit": 30000.0,
                "loan_repay": 30000.0,
                "total_due": 30000.0,
                "status": "Disbursed",
                "is_deleted": False,
                "extra_fields": {"cycle": "Weekly"},
            },
        ]
    )
    tables["loan_schedule"].extend(
        [
            {"id": "d1-s1", "loan_id": "L-D1", "installment_number": 1, "due_date": "2026-12-08", "total_due": 3000.0, "paid_amount": 0.0, "status": "Overdue"},
            {"id": "d1-s2", "loan_id": "L-D1", "installment_number": 2, "due_date": "2026-12-15", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "d2-s1", "loan_id": "L-D2", "installment_number": 1, "due_date": "2026-12-15", "total_due": 1500.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)

    breakdown = DashboardService._calculate_payment_breakdown(
        uow,
        target_date=date(2026, 12, 15),
        branch_id="br-sag",
    )
    assert breakdown["not_paid"]["count"] == 2
    assert breakdown["not_paid"]["amount"] == 7500.0
    assert breakdown["overdue_arrears"]["count"] == 1
    assert breakdown["overdue_arrears"]["amount"] == 3000.0


def test_7_reports_repayment_summary_and_monthly_credit_statement(monkeypatch):
    """ReportService computes schedule-based expected & overdue shortfall without repayments rows and exposes Overdue Arrears Balance in Statement B."""
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-R1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-11-24",
            "disbursement_date": "2026-11-24",
            "loan_amount": 50000.0,
            "active_credit": 60000.0,
            "loan_repay": 60000.0,
            "total_due": 60000.0,
            "status": "Active",
            "product_category": "Microcredit",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].extend(
        [
            {"id": "r1-s1", "loan_id": "L-R1", "installment_number": 1, "due_date": "2026-12-01", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "r1-s2", "loan_id": "L-R1", "installment_number": 2, "due_date": "2026-12-08", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "r1-s3", "loan_id": "L-R1", "installment_number": 3, "due_date": "2026-12-15", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)

    rep_summary = ReportService.get_repayment_summary(
        uow,
        branch_id="br-sag",
        start_date=date(2026, 12, 1),
        end_date=date(2026, 12, 15),
        as_of_date=date(2026, 12, 15),
    )
    assert rep_summary["total_expected"] == 9000.0
    assert rep_summary["total_collected"] == 0.0
    assert rep_summary["total_overdue_shortfall"] == 6000.0
    assert rep_summary["status_counts"]["OVERDUE"] == 2

    stmt = ReportService.get_monthly_credit_statement(
        uow,
        branch_id="br-sag",
        year=2026,
        month=12,
    )
    rows = stmt["rows"]
    overdue_row = next(r for r in rows if r.get("item") == "Overdue Arrears Balance (₦)")
    assert overdue_row["weekly"] == 6000.0
    assert overdue_row["total"] == 6000.0


def test_8_close_business_date_triggers_after_close_overdue_sync(monkeypatch):
    """Closing a business date automatically triggers ScheduleService.sync_overdue_and_defaulter_states for posting_date + 1 day."""
    tables = _base_tables()
    uow = _InMemUoW(tables)

    captured_calls: List[Dict[str, Any]] = []

    def _fake_sync(uow=None, branch_id=None, evaluation_date=None, actor_id=None, force=False):
        captured_calls.append(
            {
                "branch_id": branch_id,
                "evaluation_date": evaluation_date,
                "actor_id": actor_id,
                "force": force,
            }
        )
        return {"success": True, "overdue_schedules_marked": 1, "new_defaulters_count": 0}

    monkeypatch.setattr(ScheduleService, "sync_overdue_and_defaulter_states", classmethod(lambda cls, *a, **kw: _fake_sync(*a, **kw)))
    monkeypatch.setattr(BusinessDateService, "is_operational_open", classmethod(lambda cls, *a, **kw: True))
    monkeypatch.setattr(BusinessDateService, "get_branch_closures", classmethod(lambda cls, *a, **kw: []))
    monkeypatch.setattr(BusinessDateService, "set_business_date", classmethod(lambda cls, *a, **kw: True))
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))

    ok = BusinessDateService.close_business_date(
        uow,
        branch_id="br-sag",
        posting_date=date(2026, 12, 15),
        closed_by="bm_sag1",
    )
    assert ok is True
    assert len(captured_calls) == 1
    assert captured_calls[0]["branch_id"] == "br-sag"
    assert captured_calls[0]["evaluation_date"] == date(2026, 12, 16)
    assert captured_calls[0]["force"] is True



def test_9_maybe_sync_clamps_future_date_to_today_and_no_cache_poison_on_error(monkeypatch):
    """Future query dates are clamped to WAT today when force=False, and fetch errors do not stamp the throttle cache."""
    from database.repositories.unit_of_work import SupabaseUnitOfWork

    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-FUT1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-12-08",
            "loan_amount": 50000.0,
            "active_credit": 60000.0,
            "total_due": 60000.0,
            "status": "Active",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].append(
        {
            "id": "sch-fut1",
            "loan_id": "L-FUT1",
            "installment_number": 1,
            "due_date": "2026-12-22",
            "total_due": 3000.0,
            "paid_amount": 0.0,
            "status": "Pending",
        }
    )

    live_uow = SupabaseUnitOfWork.__new__(SupabaseUnitOfWork)
    live_uow.client = _InMemClient(tables)

    ScheduleService._last_overdue_sync_by_scope.clear()
    monkeypatch.setattr(ScheduleService, "_get_wat_today", staticmethod(lambda: date(2026, 12, 15)))

    res = ScheduleService.maybe_sync_overdue_states(
        live_uow,
        branch_id="br-sag",
        evaluation_date=date(2027, 1, 31),
        force=False,
    )
    assert res is not None
    assert res["evaluation_date"] == "2026-12-15"
    assert res["overdue_schedules_marked"] == 0
    assert live_uow.client.tables["loan_schedule"][0]["status"] == "Pending"

    # Simulate DB error during loans fetch: TTL cache must NOT be stamped
    class _FailingClient(_InMemClient):
        def table(self, name: str):
            if name == "loans":
                class _BadQuery:
                    def select(self, *a, **kw): return self
                    def in_(self, *a, **kw): return self
                    def eq(self, *a, **kw): return self
                    def range(self, *a, **kw): return self
                    def execute(self): raise RuntimeError("transient connection drop")
                return _BadQuery()
            return super().table(name)

    ScheduleService._last_overdue_sync_by_scope.clear()
    err_uow = SupabaseUnitOfWork.__new__(SupabaseUnitOfWork)
    err_uow.client = _FailingClient(tables)

    res_err = ScheduleService.sync_overdue_and_defaulter_states(
        err_uow,
        branch_id="br-sag",
        evaluation_date=date(2026, 12, 15),
        force=False,
    )
    assert res_err["success"] is True
    assert ("br-sag", "2026-12-15") not in ScheduleService._last_overdue_sync_by_scope


def test_10_co_dashboard_zero_overdue_does_not_fallback_to_stale_count(monkeypatch):
    """When OverdueMetricsService reports 0 overdue loans/clients, CO dashboard must preserve 0 (never fallback to stale counts)."""
    tables = _base_tables()
    uow = _InMemUoW(tables)

    monkeypatch.setattr(BusinessDateService, "is_operational_open", staticmethod(lambda *a, **kw: (True, "")))
    monkeypatch.setattr(
        DashboardService,
        "_calculate_payment_breakdown",
        classmethod(
            lambda cls, *a, **kw: {
                "full_payments": {"count": 0, "amount": 0.0},
                "normal_payments": {"count": 0, "amount": 0.0},
                "excess_payments": {"count": 0, "amount": 0.0},
                "part_payments": {"count": 0, "amount": 0.0},
                "not_paid": {"count": 0, "amount": 0.0},
                "overdue_arrears": {"count": 4, "amount": 12000.0},
            }
        ),
    )
    monkeypatch.setattr(
        OverdueMetricsService,
        "compute_overdue_and_par_snapshot",
        classmethod(
            lambda cls, *a, **kw: {
                "total_overdue_recovered": 0.0,
                "recovery_events_count": 0,
                "full_recoveries_count": 0,
                "partial_recoveries_count": 0,
                "recovery_rate_pct": 0.0,
                "par_pct": 0.0,
                "par_band": {"tier": "HEALTHY", "label": "Healthy", "color_key": "green"},
                "total_overdue_amount": 0.0,
                "overdue_loans_count": 0,
                "overdue_clients_count": 0,
            }
        ),
    )

    data = DashboardService.get_co_dashboard_data(
        uow=uow,
        branch_name="Sagamu 1",
        officer_name="co_sag1",
        officer_id="u-co1",
        branch_id="br-sag",
        target_date=date(2026, 12, 15),
    )
    assert data["repayment_status"]["overdue_arrears"]["count"] == 0
    assert data["repayment_status"]["overdue_arrears"]["amount"] == 0.0
    assert data["overdue_portfolio"]["overdue_clients_count"] == 0


def test_11_repayment_summary_respects_open_ended_start_date(monkeypatch):
    """Open-ended start_date (end_date=None) still excludes schedule installments prior to start_date."""
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-OPEN1",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-11-24",
            "loan_amount": 50000.0,
            "active_credit": 60000.0,
            "total_due": 60000.0,
            "status": "Active",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    tables["loan_schedule"].extend(
        [
            {"id": "op-1", "loan_id": "L-OPEN1", "installment_number": 1, "due_date": "2026-12-01", "total_due": 3000.0, "paid_amount": 0.0, "status": "Overdue"},
            {"id": "op-2", "loan_id": "L-OPEN1", "installment_number": 2, "due_date": "2026-12-08", "total_due": 3000.0, "paid_amount": 0.0, "status": "Overdue"},
            {"id": "op-3", "loan_id": "L-OPEN1", "installment_number": 3, "due_date": "2026-12-15", "total_due": 3000.0, "paid_amount": 0.0, "status": "Pending"},
        ]
    )
    uow = _InMemUoW(tables)
    monkeypatch.setattr(BusinessDateService, "get_nigeria_today", staticmethod(lambda: date(2026, 12, 15)))

    summary = ReportService.get_repayment_summary(
        uow,
        branch_id="br-sag",
        start_date=date(2026, 12, 8),
        end_date=None,
        as_of_date=date(2026, 12, 15),
    )
    assert summary["total_expected"] == 6000.0
    assert summary["total_overdue_shortfall"] == 3000.0
    assert summary["status_counts"]["OVERDUE"] == 1


def test_12_defaulter_loans_preserved_in_portfolio_dossier_and_origination_guard(monkeypatch):
    """Defaulter loans are counted in Portfolio disbursement_summary, legacy report active_loans, Client Dossier banner, and CO duplicate origination guard."""
    import pandas as pd
    from fastapi import HTTPException
    from services.rbac_scope_service import RBACScope
    from utils.reports import generate_portfolio_summary
    from api.routes.co import portfolio as co_portfolio_route
    from api.routes.co import origination as co_origination_route
    from api.schemas.origination import ApplyLoanInput

    # A. PortfolioService.get_portfolio_data_for_scope disbursement_summary includes Defaulter loans
    tables = _base_tables()
    tables["loans"].append(
        {
            "loan_id": "L-PORT-DEF",
            "client_id": "c-1",
            "product_id": "prod-w",
            "branch_id": "br-sag",
            "officer_id": "u-co1",
            "date": "2026-12-02",
            "disbursement_date": "2026-12-02",
            "start_date": "2026-12-02",
            "loan_amount": 50000.0,
            "active_credit": 60000.0,
            "total_due": 60000.0,
            "loan_repay": 3000.0,
            "status": "Defaulter",
            "product_category": "Finance",
            "is_deleted": False,
            "extra_fields": {"cycle": "Weekly"},
        }
    )
    uow = _InMemUoW(tables)
    scope = RBACScope(
        scope_level="BRANCH",
        user_id="u-bm1",
        role="BM",
        branch_id="br-sag",
        branch_name="Sagamu 1",
    )
    pdata = PortfolioService.get_portfolio_data_for_scope(
        uow,
        scope,
        start_date=date(2026, 12, 1),
        end_date=date(2026, 12, 15),
    )
    assert pdata["summary"]["disbursement_summary"]["count"] == 1
    assert pdata["summary"]["disbursement_summary"]["amount"] == 50000.0

    # B. Legacy utils.reports.generate_portfolio_summary includes Defaulter & Disbursed
    loans_df = pd.DataFrame(
        [
            {"Status": "Defaulter", "Loan Repay": 3000.0, "Active Credit": 60000.0, "Total Due": 60000.0, "Loan Product": "24 Weeks", "Date": "2026-12-01"},
            {"Status": "Disbursed", "Loan Repay": 1500.0, "Active Credit": 30000.0, "Total Due": 30000.0, "Loan Product": "12 Weeks", "Date": "2026-12-08"},
        ]
    )
    reps_df = pd.DataFrame(columns=["Amount Paid"])
    legacy_sum = generate_portfolio_summary(loans_df, reps_df)
    assert legacy_sum["active_loans"] == 2
    assert legacy_sum["total_portfolio"] == 90000.0

    # C. Client Dossier route reflects Defaulter loan balance & active credit
    monkeypatch.setattr(
        PortfolioService,
        "get_client_360_drilldown",
        staticmethod(
            lambda uow, client_id, scope: {
                "customer_info": {"client_id": "c-1", "client_code": "SAG-01-001", "name": "Tunde Bakare", "branch_id": "br-sag", "officer_id": "u-co1", "status": "Defaulter"},
                "loan_history": pd.DataFrame([
                    {"loan_id": "L-PORT-DEF", "status": "Defaulter", "active_credit": 60000.0, "total_due": 60000.0, "loan_amount": 50000.0, "loan_repay": 3000.0, "disbursement_date": "2026-12-02", "loan_products": {"name": "Weekly Business Loan"}},
                ]),
                "repayment_history": pd.DataFrame(),
                "savings_history": pd.DataFrame(),
                "collection_history": pd.DataFrame(),
                "audit_history": pd.DataFrame(),
                "loan_schedule": pd.DataFrame(),
            }
        ),
    )
    dossier = co_portfolio_route.get_client_dossier(client_code="SAG-01-001", scope=scope, uow=uow)
    assert dossier.executive_banner["total_active_credit"] == 60000.0
    assert dossier.executive_banner["outstanding_balance"] == 60000.0

    # D. Origination guard blocks duplicate Finance loan while client holds an open Defaulter loan
    uow.client.tables["individual_savings"] = [{"client_id": "c-1", "deposit_amount": 20000.0, "withdrawal_amount": 0.0}]
    uow.clients = SimpleNamespace(find_by_id=lambda cid: SimpleNamespace(id=cid, client_id=cid, branch_id="br-sag", officer_id="u-co1", full_name="Tunde Bakare"))
    monkeypatch.setattr(co_origination_route, "_verify_client_ownership", lambda *a, **kw: None)
    monkeypatch.setattr(co_origination_route.RenewalService, "check_eligibility", lambda *a, **kw: (True, [], []))
    monkeypatch.setattr(
        co_origination_route.LoanProductEngine,
        "calculate_loan_setup",
        lambda amt, ptype, pcat, uow=None: {"interest": 5000.0, "duration": 20, "freq": "Weekly", "is_one_time": False},
    )

    co_user = CurrentUser(id="u-co1", username="co_sag1", role="CO", branch="Sagamu 1", branch_id="br-sag")
    req = ApplyLoanInput(client_id="c-1", product_category="Finance", product_type="Weekly Business Loan", requested_amount=50000.0)
    with pytest.raises(HTTPException) as exc_info:
        co_origination_route.apply_for_loan(payload=req, current_user=co_user, uow=uow)
    assert exc_info.value.status_code == 400
    assert "already has an Active or Pending" in exc_info.value.detail
