"""
Regression tests for Overdues, Recoveries, Schedule Status Derivation, Risk Rating Reconciliation,
and PostgREST schema column integrity across ICARE services and routes.
"""
from datetime import date
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from api.routes.co.portfolio import get_client_dossier
from services.client_risk_rating_service import ClientRiskRatingService
from services.institution_performance_service import InstitutionPerformanceService
from services.portfolio_service import PortfolioService
from services.rbac_scope_service import RBACScope
from services.repayment_service import RepaymentService


class _SchemaAwareTableMock:
    """In-memory PostgREST table mock that records requested select columns and supports chaining."""

    def __init__(self, table_name, rows, select_log):
        self._table_name = table_name
        self._all_rows = list(rows or [])
        self._select_log = select_log
        self._filters = []
        self._order_col = None
        self._order_desc = False
        self._range = None
        self._limit = None

    def select(self, cols="*", *args, **kwargs):
        self._select_log.append((self._table_name, cols))
        return self

    def eq(self, col, val):
        self._filters.append(("eq", col, val))
        return self

    def in_(self, col, vals):
        self._filters.append(("in", col, {str(v) for v in (vals or [])}))
        return self

    def gte(self, col, val):
        self._filters.append(("gte", col, str(val)))
        return self

    def lte(self, col, val):
        self._filters.append(("lte", col, str(val)))
        return self

    def lt(self, col, val):
        self._filters.append(("lt", col, str(val)))
        return self

    def gt(self, col, val):
        self._filters.append(("gt", col, val))
        return self

    def order(self, col, desc=False):
        self._order_col = col
        self._order_desc = desc
        return self

    def limit(self, n):
        self._limit = n
        return self

    def range(self, start, end):
        self._range = (start, end)
        return self

    def execute(self):
        out = []
        for row in self._all_rows:
            ok = True
            for op, col, val in self._filters:
                rv = row.get(col)
                rv_s = "" if rv is None else str(rv)
                if op == "eq" and rv_s != str(val):
                    ok = False
                    break
                elif op == "in" and rv_s not in val:
                    ok = False
                    break
                elif op == "gte" and rv_s[: len(val)] < val:
                    ok = False
                    break
                elif op == "lte" and rv_s[:10] > val[:10]:
                    ok = False
                    break
                elif op == "lt" and rv_s[:10] >= val[:10]:
                    ok = False
                    break
                elif op == "gt":
                    try:
                        if float(rv or 0) <= float(val):
                            ok = False
                            break
                    except Exception:
                        ok = False
                        break
            if ok:
                out.append(dict(row))

        if self._order_col:
            out.sort(key=lambda r: (r.get(self._order_col) is None, str(r.get(self._order_col) or "")), reverse=self._order_desc)

        if self._range is not None:
            s, e = self._range
            out = out[s : e + 1]
        elif self._limit is not None:
            out = out[: self._limit]

        return SimpleNamespace(data=out)


def _split_top_level_cols(select_str: str):
    return [tok.strip() for tok in select_str.split(",") if tok.strip()]


def test_portfolio_service_valid_schedule_select_and_business_date_overdue_cutoff():
    select_log = []
    biz_date = date(2026, 12, 3)

    tables = {
        "loans": [
            {
                "loan_id": "loan-1",
                "client_id": "cli-1",
                "branch_id": "br-1",
                "officer_id": "off-1",
                "loan_amount": 100000.0,
                "active_credit": 120000.0,
                "total_due": 60000.0,
                "loan_repay": 2000.0,
                "start_date": "2026-11-28",
                "expected_end_date": "2027-01-15",
                "status": "Active",
                "extra_fields": {"is_legacy": True},
                "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily"},
            }
        ],
        "clients": [
            {
                "client_id": "cli-1",
                "client_code": "SAG-02-001",
                "name": "Badmus Ridan",
                "branch_id": "br-1",
                "officer_id": "off-1",
                "group_id": "grp-1",
                "client_statuses": {"name": "On Loan"},
            }
        ],
        "groups": [{"group_id": "grp-1", "name": "Sagamu Group", "group_number": "2", "meeting_day": "Daily"}],
        "repayments": [
            {"id": "rep-1", "loan_id": "loan-1", "client_id": "cli-1", "branch_id": "br-1", "officer_id": "off-1", "date": "2026-11-30", "amount_paid": 2000.0}
        ],
        "loan_schedule": [
            {"id": "s-1", "loan_id": "loan-1", "installment_number": 1, "due_date": "2026-11-30", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 2000.0, "status": "Paid"},
            {"id": "s-2", "loan_id": "loan-1", "installment_number": 2, "due_date": "2026-12-01", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s-3", "loan_id": "loan-1", "installment_number": 3, "due_date": "2026-12-02", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            # Same day (not overdue yet) and future day (must not inflate overdue in Current Month view)
            {"id": "s-4", "loan_id": "loan-1", "installment_number": 4, "due_date": "2026-12-03", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s-5", "loan_id": "loan-1", "installment_number": 5, "due_date": "2026-12-10", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        ],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)
    uow.loans._resolve_branch_id.return_value = "br-1"
    scope = RBACScope(scope_level="BRANCH", user_id="bm-1", role="BM", branch_id="br-1", branch_name="Sagamu 1")

    with patch("services.portfolio_service.BusinessDateService.get_business_date", return_value=biz_date), \
         patch("services.savings_service.SavingsService.get_branch_misc_savings_officer", return_value=(None, None)):
        result = PortfolioService.get_portfolio_data_for_scope(
            uow,
            scope,
            start_date=date(2026, 12, 1),
            end_date=date(2026, 12, 31),
        )

    sched_selects = [cols for tbl, cols in select_log if tbl == "loan_schedule"]
    assert sched_selects
    for cols in sched_selects:
        assert "expected_amount" not in _split_top_level_cols(cols)

    s = result["summary"]
    assert s["overdue"]["count"] == 1
    assert s["overdue"]["amount"] == 4000.0
    assert s["par"] == "3.33%"
    rows = result["client_table"].to_dict(orient="records")
    assert rows[0]["Missed Meetings"] == 2


def test_risk_rating_reconciles_missed_schedule_meetings_and_overdue_arrears():
    select_log = []
    tables = {
        "loans": [
            {
                "loan_id": "loan-badmus",
                "client_id": "cli-badmus",
                "branch_id": "br-sag",
                "loan_amount": 100000.0,
                "active_credit": 120000.0,
                "total_due": 60000.0,
                "loan_repay": 2000.0,
                "status": "Active",
                "start_date": "2026-11-28",
                "extra_fields": {"is_legacy": True},
                "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
            }
        ],
        "loan_schedule": [
            {"id": "s-1", "loan_id": "loan-badmus", "installment_number": 1, "due_date": "2026-11-30", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 2000.0, "status": "Paid"},
            {"id": "s-2", "loan_id": "loan-badmus", "installment_number": 2, "due_date": "2026-12-01", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s-3", "loan_id": "loan-badmus", "installment_number": 3, "due_date": "2026-12-02", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
            {"id": "s-4", "loan_id": "loan-badmus", "installment_number": 4, "due_date": "2026-12-03", "principal": 2000.0, "interest": 0.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        ],
        "repayments": [
            {"id": "r-1", "loan_id": "loan-badmus", "amount_paid": 2000.0}
        ],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)
    # Only the 1 paid row exists in collection_performance (missed dates were never explicitly marked)
    uow.collection_performance.get_client_compliance_history.return_value = {
        "compliance_pct": 100.0,
        "paid_count": 1,
        "part_payment_count": 0,
        "not_paid_count": 0,
        "consecutive_missed": 0,
        "total_expected": 2000.0,
        "total_paid": 2000.0,
    }
    uow.collection_performance.find_by_client.return_value = [
        {"meeting_date": "2026-11-30", "expected_amount": 2000.0, "amount_paid": 2000.0, "status": "PAID"}
    ]

    rating = ClientRiskRatingService.compute_risk_rating(
        uow,
        client_id="cli-badmus",
        loan_id="loan-badmus",
        evaluation_date=date(2026, 12, 3),
    )

    assert rating["paid_meetings"] == 1
    assert rating["missed_meetings"] == 2
    assert rating["consecutive_missed"] == 2
    assert rating["total_expected"] == 6000.0
    assert rating["total_paid"] == 2000.0
    assert rating["compliance_pct"] == 33.33
    assert rating["adjusted_score"] == 23.33
    assert rating["rating_tier"] == "D"
    assert rating["eligible_for_upgrade"] is False
    # Overdue arrears must be 4,000 (2 missed installments), NOT 118,000 (active_credit - paid)
    assert rating["overdue_balance"] == 4000.0


def test_repayment_overdue_recovery_without_preloaded_loan_queues_record_and_event():
    select_log = []
    loan_uuid = "11111111-1111-1111-1111-111111111111"
    client_uuid = "22222222-2222-2222-2222-222222222222"
    rep_uuid = "33333333-3333-3333-3333-333333333333"
    tables = {
        "loans": [
            {
                "loan_id": loan_uuid,
                "client_id": client_uuid,
                "branch_id": "br-sag",
                "officer_id": "off-sag",
                "loan_amount": 50000.0,
                "active_credit": 60000.0,
                "total_due": 60000.0,
                "loan_repay": 2000.0,
                "status": "Active",
                "start_date": "2026-11-28",
                "extra_fields": {},
                "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
            }
        ],
        "repayments": [
            {"id": "prior-rep", "loan_id": loan_uuid, "amount_paid": 2000.0}
        ],
        "loan_schedule": [
            {"id": "s-1", "loan_id": loan_uuid, "installment_number": 1, "due_date": "2026-11-30", "total_due": 2000.0, "paid_amount": 2000.0},
            {"id": "s-2", "loan_id": loan_uuid, "installment_number": 2, "due_date": "2026-12-01", "total_due": 2000.0, "paid_amount": 0.0},
            {"id": "s-3", "loan_id": loan_uuid, "installment_number": 3, "due_date": "2026-12-02", "total_due": 2000.0, "paid_amount": 0.0},
            {"id": "s-4", "loan_id": loan_uuid, "installment_number": 4, "due_date": "2026-12-03", "total_due": 2000.0, "paid_amount": 0.0},
        ],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)

    repayment = SimpleNamespace(
        id=rep_uuid,
        loan_id=loan_uuid,
        client_id=client_uuid,
        amount_paid=3000.0,
        loan_repayment_amount=3000.0,
        payment_date=date(2026, 12, 3),
        credit_officer="sag_co1",
        branch="Sagamu 1",
        note="Arrears catchup",
    )
    deferred_ops = []

    RepaymentService._record_overdue_recovery_if_applicable(
        uow,
        repayment,
        preloaded_loan=None,
        preloaded_repayments=None,
        defer_operations=deferred_ops,
    )

    loan_selects = [cols for tbl, cols in select_log if tbl == "loans"]
    assert loan_selects
    for cols in loan_selects:
        assert "duration" not in _split_top_level_cols(cols)

    rec_ops = [op for op in deferred_ops if op.get("table") == "loan_overdue_recovery_records"]
    ev_ops = [op for op in deferred_ops if op.get("table") == "event_store"]
    assert len(rec_ops) == 1
    assert rec_ops[0]["record"]["overdue_before"] == 4000.0
    assert rec_ops[0]["record"]["recovered_amount"] == 3000.0
    assert rec_ops[0]["record"]["overdue_after"] == 1000.0
    assert rec_ops[0]["record"]["recovery_type"] == "PARTIAL_RECOVERY"
    assert len(ev_ops) == 1
    assert ev_ops[0]["record"]["event_type"] == "OverdueRecovered"


def test_client_dossier_derives_overdue_schedule_principal_and_compliance():
    select_log = []
    client_rec = {
        "client_id": "cli-badmus",
        "client_code": "SAG-02-001",
        "name": "Badmus Ridan",
        "branch_id": "br-sag",
        "officer_id": "off-sag",
        "status": "On Loan",
        "status_id": "11111111-1111-1111-1111-111111110003",
        "client_statuses": {"name": "On Loan", "color_code": "#22C55E"},
        "groups": {"name": "Sagamu Group"},
    }
    loans_data = [
        {
            "loan_id": "loan-badmus",
            "client_id": "cli-badmus",
            "branch_id": "br-sag",
            "officer_id": "off-sag",
            "loan_amount": 100000.0,
            "active_credit": 120000.0,
            "total_due": 60000.0,
            "loan_repay": 2000.0,
            "status": "Active",
            "start_date": "2026-11-28",
            "disbursement_date": "2026-11-28",
            "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
        }
    ]
    sched_data = [
        {"id": "s-1", "loan_id": "loan-badmus", "installment_number": 1, "due_date": "2026-11-30", "principal": 1800.0, "interest": 200.0, "total_due": 2000.0, "paid_amount": 2000.0, "status": "Paid"},
        {"id": "s-2", "loan_id": "loan-badmus", "installment_number": 2, "due_date": "2026-12-01", "principal": 1800.0, "interest": 200.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "s-3", "loan_id": "loan-badmus", "installment_number": 3, "due_date": "2026-12-02", "principal": 1800.0, "interest": 200.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
        {"id": "s-4", "loan_id": "loan-badmus", "installment_number": 4, "due_date": "2026-12-04", "principal": 1800.0, "interest": 200.0, "total_due": 2000.0, "paid_amount": 0.0, "status": "Pending"},
    ]
    tables = {
        "clients": [client_rec],
        "loans": loans_data,
        "repayments": [{"id": "rep-1", "client_id": "cli-badmus", "loan_id": "loan-badmus", "date": "2026-11-30", "amount_paid": 2000.0, "expected_amount": 2000.0, "payment_status": "PAID"}],
        "loan_schedule": sched_data,
        "branches": [{"branch_id": "br-sag", "name": "Sagamu 1"}],
        "app_users": [{"id": "off-sag", "username": "sag_co1", "full_name": "Sagamu CO"}],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)
    cp_rows = [
        {"meeting_date": "2026-11-30", "expected_amount": 2000.0, "amount_paid": 2000.0, "status": "PAID", "officer_name": "Sagamu CO"}
    ]
    uow.collection_performance.find_by_client.return_value = cp_rows
    uow.collection_performance.get_client_compliance_history.return_value = {
        "compliance_pct": 100.0, "paid_count": 1, "part_payment_count": 0, "not_paid_count": 0,
        "consecutive_missed": 0, "total_expected": 2000.0, "total_paid": 2000.0,
    }
    scope = RBACScope(scope_level="OFFICER", user_id="off-sag", username="sag_co1", role="Credit Officer", branch_id="br-sag")

    with patch("api.routes.co.portfolio.BusinessDateService.get_business_date", return_value=date(2026, 12, 3)), \
         patch("services.client_status_service.ClientStatusService.get_client_history", return_value=[]):
        dossier = get_client_dossier(client_code="SAG-02-001", scope=scope, uow=uow)

    statuses_by_inst = {r["installment_number"]: r["status"] for r in dossier.loan_schedule}
    assert statuses_by_inst == {1: "Paid", 2: "Overdue", 3: "Overdue", 4: "Pending"}
    assert dossier.loan_schedule[1]["principal_due"] == 1800.0
    assert dossier.loan_schedule[1]["interest_due"] == 200.0

    comp_by_date = {r["meeting_date"]: r["compliance_status"] for r in dossier.collection_compliance["compliance_table"]}
    assert comp_by_date == {"2026-11-30": "PAID", "2026-12-01": "NOT PAID", "2026-12-02": "NOT PAID"}
    assert dossier.collection_compliance["compliance_rate"] == 33.3
    assert dossier.risk_rating["rating_tier"] == "D"
    assert dossier.risk_rating["overdue_balance"] == 4000.0


def test_institution_performance_uses_valid_loans_columns_and_schedule_overdue():
    select_log = []
    tables = {
        "branches": [{"branch_id": "br-sag", "name": "Sagamu 1", "code": "SAG"}],
        "app_users": [{"id": "off-sag", "username": "sag_co1", "full_name": "Sagamu CO", "branch_id": "br-sag"}],
        "user_roles": [
            {"user_id": "off-sag", "roles": {"name": "CO"}, "app_users": {"id": "off-sag", "username": "sag_co1", "full_name": "Sagamu CO", "is_active": True, "branch_id": "br-sag"}}
        ],
        "loans": [
            {
                "loan_id": "loan-1",
                "branch_id": "br-sag",
                "client_id": "cli-1",
                "officer_id": "off-sag",
                "loan_amount": 50000.0,
                "active_credit": 60000.0,
                "total_due": 60000.0,
                "disbursement_date": "2026-11-28",
                "start_date": "2026-11-28",
                "expected_end_date": "2027-01-15",
                "status": "Active",
                "extra_fields": {},
            }
        ],
        "loan_schedule": [
            {"loan_id": "loan-1", "due_date": "2026-11-30", "total_due": 2000.0, "paid_amount": 2000.0},
            {"loan_id": "loan-1", "due_date": "2026-12-01", "total_due": 2000.0, "paid_amount": 0.0},
            {"loan_id": "loan-1", "due_date": "2026-12-02", "total_due": 2000.0, "paid_amount": 0.0},
        ],
        "loan_overdue_recovery_records": [],
        "repayments": [],
        "loan_payoff_excess_records": [],
        "master_cashbook": [],
        "individual_savings": [],
        "group_savings": [],
        "internal_savings": [],
        "area_eod_confirmations": [],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)

    branch_res = InstitutionPerformanceService.get_branch_performance_rankings(uow, 2026)
    officer_res = InstitutionPerformanceService.get_officer_performance_rankings(uow, 2026)
    detail_res = InstitutionPerformanceService.get_branch_detail_metrics(uow, "br-sag", business_date="2026-12-03")

    for tbl, cols in select_log:
        if tbl == "loans":
            col_tokens = _split_top_level_cols(cols)
            assert "total_outstanding" not in col_tokens
            assert "end_date" not in col_tokens

    assert branch_res["rankings"][0]["overdue_amount"] == 4000.0
    assert branch_res["rankings"][0]["par_pct"] == 6.67
    assert officer_res["rankings"][0]["overdue_amount"] == 4000.0
    assert officer_res["rankings"][0]["par_pct"] == 6.67
    assert detail_res["overdue_amount"] == 4000.0
    assert detail_res["par_pct"] == 6.67


def test_savings_loan_offset_queues_overdue_recovery_record_and_event():
    from services.posting_engine import FinancialPostingEngine
    from services.savings_service import SavingsService

    FinancialPostingEngine._rules_cache.clear()
    select_log = []
    loan_uuid = "44444444-4444-4444-4444-444444444444"
    client_uuid = "55555555-5555-5555-5555-555555555555"
    tables = {
        "loans": [
            {
                "loan_id": loan_uuid,
                "client_id": client_uuid,
                "branch_id": "br-sag",
                "officer_id": "off-sag",
                "product_category": "Finance",
                "loan_amount": 50000.0,
                "active_credit": 60000.0,
                "total_due": 60000.0,
                "loan_repay": 2000.0,
                "status": "Active",
                "start_date": "2026-11-28",
                "extra_fields": {},
                "loan_products": {"name": "Daily 60 Days", "repayment_cycle": "Daily", "installments": 60},
            }
        ],
        "repayments": [
            {"id": "prior-1", "loan_id": loan_uuid, "amount_paid": 2000.0}
        ],
        "loan_schedule": [
            {"id": "s-1", "loan_id": loan_uuid, "installment_number": 1, "due_date": "2026-11-30", "total_due": 2000.0, "paid_amount": 2000.0},
            {"id": "s-2", "loan_id": loan_uuid, "installment_number": 2, "due_date": "2026-12-01", "total_due": 2000.0, "paid_amount": 0.0},
            {"id": "s-3", "loan_id": loan_uuid, "installment_number": 3, "due_date": "2026-12-02", "total_due": 2000.0, "paid_amount": 0.0},
            {"id": "s-4", "loan_id": loan_uuid, "installment_number": 4, "due_date": "2026-12-03", "total_due": 2000.0, "paid_amount": 0.0},
        ],
    }

    uow = MagicMock()
    uow.client.table.side_effect = lambda t: _SchemaAwareTableMock(t, tables.get(t, []), select_log)
    uow.client.rpc.return_value.execute.return_value = SimpleNamespace(data={"success": True})
    uow.event_store.is_processed.return_value = False
    uow.individual_savings.get_total_balance.return_value = 25000.0

    rule = MagicMock()
    rule.debit_account = "2000"
    rule.credit_account = "1200"
    uow.posting_rules.get_rule.return_value = rule

    try:
        with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
             patch("services.posting_engine.FinancialPostingEngine._resolve_branch_id", return_value="br-sag"), \
             patch("services.posting_engine.FinancialPostingEngine._resolve_officer_id", return_value="off-sag"):
            res = SavingsService.post_loan_offset_from_savings(
                uow=uow,
                client_id=client_uuid,
                client_name="Badmus Ridan",
                loan_id=loan_uuid,
                source_savings_type="IndividualSavings",
                branch="Sagamu 1",
                officer="sag_co1",
                amount=4000.0,
                reference="OFFSET-REC-1",
                remarks="Recover missed installments via savings offset",
                posting_date=date(2026, 12, 3),
            )
    finally:
        FinancialPostingEngine._rules_cache.clear()

    assert res["status"] == "SUCCESS"
    rpc_calls = [c for c in uow.client.rpc.call_args_list if c.args and c.args[0] == "atomic_execute_operations"]
    assert rpc_calls
    ops = rpc_calls[-1].args[1]["p_operations"]
    rec_ops = [op for op in ops if op.get("table") == "loan_overdue_recovery_records"]
    ev_ops = [op for op in ops if op.get("table") == "event_store" and op.get("record", {}).get("event_type") == "OverdueRecovered"]
    assert len(rec_ops) == 1
    assert rec_ops[0]["record"]["overdue_before"] == 4000.0
    assert rec_ops[0]["record"]["recovered_amount"] == 4000.0
    assert rec_ops[0]["record"]["overdue_after"] == 0.0
    assert rec_ops[0]["record"]["recovery_type"] == "FULL_RECOVERY"
    assert len(ev_ops) == 1
