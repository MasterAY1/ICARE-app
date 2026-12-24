"""
Regression tests for PostgREST PGRST201 multi-FK relationship disambiguation
and fail-closed Client 360 Dossier UUID lookup hardening.
"""
import ast
from datetime import date
import os
import pathlib
import re
import sys
from unittest.mock import MagicMock, patch
import uuid

import pytest
from fastapi import HTTPException

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))

from api.routes.co.collections import (
    get_collection_sheet,
    get_collections_history,
    get_single_client_options,
)
from api.routes.co.portfolio import get_client_dossier
from auth.authorization import PERMISSIONS
from models.user import CurrentUser
from services.portfolio_service import PortfolioService
from services.rbac_scope_service import RBACScope


REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent

# Every multi-FK table pair confirmed in live Postgres information_schema.
MULTI_FK_PAIRS = {
    ("clients", "groups"): "clients_group_id_fkey",
    ("groups", "clients"): "groups_leader_client_id_fkey",
    ("clients", "app_users"): "clients_officer_id_fkey",
    ("asset_stock_movements", "branches"): "asset_stock_movements_branch_id_fkey",
    ("stock_dispatches", "branches"): "stock_dispatches_source_branch_id_fkey",
    ("stock_dispatches", "app_users"): "stock_dispatches_requested_by_id_fkey",
    ("stock_restock_requisitions", "app_users"): "stock_restock_requisitions_requested_by_id_fkey",
    ("stock_adjustment_requests", "app_users"): "stock_adjustment_requests_requested_by_id_fkey",
    ("branch_monthly_stock_reports", "app_users"): "branch_monthly_stock_reports_bm_submitted_by_id_fkey",
    ("branch_treasury_requests", "app_users"): "branch_treasury_requests_requested_by_fkey",
    ("client_profile_update_requests", "app_users"): "client_profile_update_requests_requested_by_fkey",
    ("correction_requests", "app_users"): "correction_requests_requested_by_fkey",
    ("hr_branch_transfer_history", "app_users"): "hr_branch_transfer_history_user_id_fkey",
    ("hr_branch_transfer_history", "branches"): "hr_branch_transfer_history_from_branch_id_fkey",
    ("hr_branch_transfer_history", "head_office_units"): "hr_branch_transfer_history_from_ho_unit_id_fkey",
    ("hr_staff_profiles", "app_users"): "hr_staff_profiles_user_id_fkey",
    ("client_transfers", "app_users"): "client_transfers_from_officer_id_fkey",
    ("client_transfers", "branches"): "client_transfers_from_branch_id_fkey",
    ("client_transfers", "groups"): "client_transfers_from_group_id_fkey",
    ("client_status_history", "client_statuses"): "client_status_history_new_status_id_fkey",
    ("monthly_report_submissions", "app_users"): "monthly_report_submissions_bm_user_id_fkey",
    ("branch_onboarding_sessions", "app_users"): "branch_onboarding_sessions_created_by_fkey",
    ("posting_rules", "chart_of_accounts"): "posting_rules_debit_account_fkey",
    ("branch_bf_cutovers", "financial_transactions"): "branch_bf_cutovers_vault_transaction_id_fkey",
    ("branch_treasury_requests", "chart_of_accounts"): "branch_treasury_requests_sub_account_code_fkey",
    ("treasury_transactions", "chart_of_accounts"): "treasury_transactions_sub_account_code_fkey",
}


def _find_ambiguous_embeds(select_str: str, parent_table: str):
    """Recursively checks PostgREST select embeds for unqualified multi-FK hops."""
    issues = []
    i = 0
    n = len(select_str)
    while i < n:
        match = re.match(
            r"\s*(?:([a-zA-Z0-9_]+)\s*:\s*)?([a-zA-Z0-9_]+)(![a-zA-Z0-9_]+)?\s*\(",
            select_str[i:],
        )
        if match:
            child_table = match.group(2)
            fk_hint = match.group(3)
            start = i + match.end()
            depth = 1
            j = start
            while j < n and depth > 0:
                if select_str[j] == "(":
                    depth += 1
                elif select_str[j] == ")":
                    depth -= 1
                j += 1
            inner = select_str[start : j - 1]
            if not fk_hint and (parent_table, child_table) in MULTI_FK_PAIRS:
                issues.append((parent_table, child_table, MULTI_FK_PAIRS[(parent_table, child_table)], select_str[i:j].strip()))
            issues.extend(_find_ambiguous_embeds(inner, child_table))
            i = j
        else:
            comma_idx = select_str.find(",", i)
            if comma_idx == -1:
                break
            i = comma_idx + 1
    return issues


def _extract_table_name(node):
    cur = node
    while isinstance(cur, ast.Call):
        if isinstance(cur.func, ast.Attribute):
            if cur.func.attr == "table" and cur.args:
                if isinstance(cur.args[0], ast.Constant) and isinstance(cur.args[0].value, str):
                    return cur.args[0].value
            cur = cur.func.value
        else:
            break
    return None


def test_no_ambiguous_multi_fk_postgrest_embeds():
    """
    All backend PostgREST .table(...).select(...) chains (including nested embeds)
    must explicitly disambiguate every multi-FK table relationship with !<fkey>.
    """
    roots = ["api", "services", "database", "domain", "auth", "utils"]
    violations = []
    for root in roots:
        root_path = REPO_ROOT / root
        if not root_path.exists():
            continue
        for py_file in root_path.rglob("*.py"):
            src = py_file.read_text(encoding="utf-8", errors="ignore")
            try:
                tree = ast.parse(src)
            except SyntaxError:
                continue
            for node in ast.walk(tree):
                if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == "select":
                    if node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
                        tbl = _extract_table_name(node.func.value)
                        if tbl:
                            for pt, ct, expected_fk, frag in _find_ambiguous_embeds(node.args[0].value, tbl):
                                rel_path = py_file.relative_to(REPO_ROOT)
                                violations.append(
                                    f"{rel_path}:{node.lineno} [{pt} -> {ct} missing !{expected_fk}] in {frag}"
                                )
    assert not violations, "Unqualified multi-FK PostgREST embeds found:\n" + "\n".join(sorted(violations))


CLIENT_UUID = "ecf58bf5-c180-41f1-997d-8bd1a1fb4e06"
GROUP_UUID = "59b2e5eb-bee4-43a0-8074-521da10c1521"
BRANCH_UUID = "997d504e-7f5c-4772-887d-fdd5a4c1183b"
OFFICER_UUID = "573eca5f-958a-4ad4-950a-4108b0a798dc"


class _StrictPostgrestQuery:
    """
    Simulates Supabase PostgREST PGRST201 and Postgres 22P02 UUID errors
    so tests fail immediately if an unqualified multi-FK embed or non-UUID
    UUID-column filter slips back in.
    """

    def __init__(self, table_name: str, resolver, recorded_queries: list):
        self.table_name = table_name
        self.resolver = resolver
        self.recorded_queries = recorded_queries
        self.select_expr = "*"
        self.filters = []

    def select(self, expr: str):
        self.select_expr = expr
        return self

    def eq(self, col: str, val):
        self.filters.append(("eq", col, val))
        return self

    def is_(self, col: str, val):
        self.filters.append(("is", col, val))
        return self

    def in_(self, col: str, vals):
        self.filters.append(("in", col, list(vals)))
        return self

    def gte(self, col: str, val):
        self.filters.append(("gte", col, val))
        return self

    def lte(self, col: str, val):
        self.filters.append(("lte", col, val))
        return self

    def lt(self, col: str, val):
        self.filters.append(("lt", col, val))
        return self

    def like(self, col: str, val):
        self.filters.append(("like", col, val))
        return self

    def order(self, *args, **kwargs):
        return self

    def limit(self, *args, **kwargs):
        return self

    def range(self, start: int, end: int):
        self._range = (start, end)
        return self

    def execute(self):
        self.recorded_queries.append((self.table_name, self.select_expr, list(self.filters)))
        ambiguous = _find_ambiguous_embeds(self.select_expr, self.table_name)
        if ambiguous:
            pt, ct, _, _ = ambiguous[0]
            raise RuntimeError(
                f"PGRST201: Could not embed because more than one relationship was found for '{pt}' and '{ct}'"
            )
        if self.table_name == "clients":
            for op, col, val in self.filters:
                if op == "eq" and col == "client_id":
                    try:
                        uuid.UUID(str(val))
                    except ValueError:
                        raise RuntimeError(f'22P02: invalid input syntax for type uuid: "{val}"')
        res = MagicMock()
        data = self.resolver(self.table_name, self.select_expr, self.filters)
        rng = getattr(self, "_range", None)
        if rng is not None and isinstance(data, list):
            start, end = rng
            data = data[start : end + 1]
        res.data = data
        return res


class _StrictPostgrestClient:
    def __init__(self, resolver):
        self.resolver = resolver
        self.recorded_queries = []

    def table(self, name: str):
        return _StrictPostgrestQuery(name, self.resolver, self.recorded_queries)


def test_client_360_drilldown_uses_qualified_group_fk_and_resolves_dossier():
    client_row = {
        "client_id": CLIENT_UUID,
        "client_code": "OGI-04-005",
        "name": "Afusat Saheed",
        "nickname": "Afusat",
        "status": "Registered",
        "status_id": "11111111-1111-1111-1111-111111110001",
        "branch_id": BRANCH_UUID,
        "officer_id": OFFICER_UUID,
        "group_id": GROUP_UUID,
        "phone": "08012345678",
        "address": "Ogijo",
        "groups": {"name": "Irepodun"},
        "client_statuses": {"name": "Registered", "color_code": "#10B981", "icon": "check"},
    }

    def resolver(table_name, select_expr, filters):
        if any(op == "lt" for op, _, _ in filters):
            return []
        if table_name == "clients":
            for _, col, val in filters:
                if col == "client_code" and val == "OGI-04-005":
                    return [client_row]
                if col == "client_id" and val == CLIENT_UUID:
                    return [client_row]
            return []
        if table_name == "branches":
            return [{"branch_id": BRANCH_UUID, "name": "Ogijo"}]
        if table_name == "app_users":
            return [{"id": OFFICER_UUID, "username": "OGI_CO1", "full_name": "Mrs. Dorcas"}]
        return []

    strict_client = _StrictPostgrestClient(resolver)
    mock_uow = MagicMock()
    mock_uow.client = strict_client
    mock_uow.collection_performance = None
    mock_uow.audit_view = None

    scope = RBACScope(
        user_id=OFFICER_UUID,
        username="OGI_CO1",
        role="Credit Officer",
        branch_id=BRANCH_UUID,
        branch_name="Ogijo",
        scope_level="OFFICER",
    )

    with patch("services.portfolio_service.BusinessDateService.get_business_date", return_value=date(2026, 12, 7)), \
         patch("api.routes.co.portfolio.ClientStatusService.get_client_history", return_value=[]):
        dossier_raw = PortfolioService.get_client_360_drilldown(
            uow=mock_uow,
            client_id="OGI-04-005",
            scope=scope,
        )
        assert dossier_raw["customer_info"]["client_id"] == CLIENT_UUID
        assert dossier_raw["customer_info"]["groups"] == {"name": "Irepodun"}

        resp = get_client_dossier(client_code="OGI-04-005", scope=scope, uow=mock_uow)
        assert resp.customer_info["client_id"] == CLIENT_UUID
        assert resp.customer_info["client_code"] == "OGI-04-005"
        assert resp.customer_info["group_name"] == "Irepodun"
        assert resp.customer_info["branch_name"] == "Ogijo"
        assert resp.customer_info["officer_name"] == "Mrs. Dorcas"


def test_client_360_drilldown_never_passes_client_code_to_uuid_column_when_missing():
    strict_client = _StrictPostgrestClient(lambda table_name, sel, filters: [])
    mock_uow = MagicMock()
    mock_uow.client = strict_client
    mock_uow.collection_performance = None
    mock_uow.audit_view = None

    scope = RBACScope(
        user_id=OFFICER_UUID,
        username="OGI_CO1",
        role="Credit Officer",
        branch_id=BRANCH_UUID,
        branch_name="Ogijo",
        scope_level="OFFICER",
    )

    dd = PortfolioService.get_client_360_drilldown(uow=mock_uow, client_id="OGI-99-999", scope=scope)
    assert dd["customer_info"] == {}
    client_id_queries = [
        f for tbl, _, flts in strict_client.recorded_queries if tbl == "clients"
        for _, col, _ in flts if col == "client_id"
    ]
    assert not client_id_queries, "Non-UUID client code must never be queried against clients.client_id"

    with pytest.raises(HTTPException) as exc_info:
        get_client_dossier(client_code="OGI-99-999", scope=scope, uow=mock_uow)
    assert exc_info.value.status_code == 404


def test_co_collections_sheet_single_and_history_use_qualified_group_fk():
    co_user = CurrentUser(
        id=OFFICER_UUID,
        username="OGI_CO1",
        full_name="Mrs. Dorcas",
        role="Credit Officer",
        branch="Ogijo",
        branch_id=BRANCH_UUID,
        permissions=PERMISSIONS.get("Credit Officer", set()),
    )

    client_row = {
        "client_id": CLIENT_UUID,
        "client_code": "OGI-30-011",
        "name": "Andrew Abah",
        "status": "Registered",
        "status_id": "11111111-1111-1111-1111-111111110001",
        "group_id": GROUP_UUID,
        "groups": {"name": "Irepodun"},
        "client_memberships": [{"group_id": GROUP_UUID, "groups": {"name": "Irepodun"}}],
        "client_statuses": {"name": "Registered"},
    }

    def resolver(table_name, select_expr, filters):
        if any(op == "lt" for op, _, _ in filters):
            return []
        if table_name == "clients":
            return [client_row]
        if table_name == "groups":
            return [{"group_id": GROUP_UUID, "name": "Irepodun", "meeting_day": "Monday", "group_number": "30"}]
        if table_name == "repayments":
            return [{
                "id": "rep-1111-uuid",
                "client_id": CLIENT_UUID,
                "loan_id": None,
                "amount_paid": 2500.0,
                "expected_amount": 2500.0,
                "overdue_amount": 0.0,
                "payment_status": "PAID",
                "transaction_type": "Repayment",
                "date": "2026-12-07T09:00:00",
                "created_at": "2026-12-07T09:00:00Z",
                "note": "Loan",
                "officer_id": OFFICER_UUID,
                "clients": {"name": "Andrew Abah", "client_code": "OGI-30-011", "group_id": GROUP_UUID, "groups": {"name": "Irepodun"}},
                "loans": {},
            }]
        if table_name == "individual_savings":
            return [{
                "id": "sav-1111-uuid",
                "client_id": CLIENT_UUID,
                "deposit_amount": 1000.0,
                "withdrawal_amount": 0.0,
                "posting_date": "2026-12-07",
                "created_at": "2026-12-07T09:05:00Z",
                "reference": "SAV-1",
                "remarks": "Deposit",
                "officer_id": OFFICER_UUID,
                "clients": {"name": "Andrew Abah", "client_code": "OGI-30-011", "group_id": GROUP_UUID, "groups": {"name": "Irepodun"}},
            }]
        return []

    strict_client = _StrictPostgrestClient(resolver)
    mock_uow = MagicMock()
    mock_uow.client = strict_client
    mock_uow.loans._resolve_officer_id.return_value = OFFICER_UUID
    mock_uow.users.find_all.return_value = [co_user]

    with patch("api.routes.co.collections.BusinessDateService.is_operational_open", return_value=(True, "Open")), \
         patch("api.routes.co.collections.BusinessDateService.get_business_date", return_value=date(2026, 12, 7)):
        sheet = get_collection_sheet(group_name=None, date_str="2026-12-07", current_user=co_user, uow=mock_uow)
        assert "Irepodun" in sheet.available_groups
        assert len(sheet.members) == 1
        assert sheet.members[0].client_code == "OGI-30-011"

        single = get_single_client_options(date_str="2026-12-07", current_user=co_user, uow=mock_uow)
        assert len(single.clients) == 1
        assert single.clients[0].client_code == "OGI-30-011"
        assert single.clients[0].group_name == "Irepodun"

        history = get_collections_history(date_str="2026-12-07", officer=None, search=None, current_user=co_user, uow=mock_uow)
        assert history.total_repayments == 2500.0
        assert history.total_savings == 1000.0
        assert len(history.groups) == 1
        assert history.groups[0].group_name == "Irepodun"


def test_client_dossier_populates_occupation_business_type_and_active_banner():
    client_row = {
        "client_id": CLIENT_UUID,
        "client_code": "OGI-04-005",
        "name": "Afusat Saheed",
        "nickname": "Afusat",
        "status": "On Loan",
        "status_id": "11111111-1111-1111-1111-111111110002",
        "branch_id": BRANCH_UUID,
        "officer_id": OFFICER_UUID,
        "group_id": GROUP_UUID,
        "phone": "08012345678",
        "address": "Ogijo",
        "occupation": "Trader",
        "business_type": "Provision Store",
        "groups": {"name": "Anuoluwapo"},
        "client_statuses": {"name": "On Loan", "color_code": "#2563EB", "icon": "briefcase"},
    }
    loan_row = {
        "loan_id": "loan-active-1111",
        "client_id": CLIENT_UUID,
        "branch_id": BRANCH_UUID,
        "loan_amount": 100000.0,
        "active_credit": 120000.0,
        "total_due": 120000.0,
        "loan_repay": 6000.0,
        "status": "Active",
        "product_category": "Finance",
        "date": "2026-11-01",
        "loan_products": {"name": "Weekly Micro Loan"},
    }
    rep_row = {
        "id": "rep-active-1111",
        "loan_id": "loan-active-1111",
        "client_id": CLIENT_UUID,
        "amount_paid": 30000.0,
        "expected_amount": 30000.0,
        "payment_status": "PAID",
        "transaction_type": "Repayment",
        "date": "2026-11-15",
        "note": "Scheduled",
    }

    def resolver(table_name, select_expr, filters):
        if any(op == "lt" for op, _, _ in filters):
            return []
        if table_name == "clients":
            return [client_row]
        if table_name == "loans":
            return [loan_row]
        if table_name == "repayments":
            return [rep_row]
        if table_name == "branches":
            return [{"branch_id": BRANCH_UUID, "name": "Ogijo"}]
        if table_name == "app_users":
            return [{"id": OFFICER_UUID, "username": "OGI_CO1", "full_name": "Mrs. Dorcas"}]
        return []

    strict_client = _StrictPostgrestClient(resolver)
    mock_uow = MagicMock()
    mock_uow.client = strict_client
    mock_uow.collection_performance = None
    mock_uow.audit_view = None

    scope = RBACScope(
        user_id=OFFICER_UUID,
        username="OGI_CO1",
        role="Credit Officer",
        branch_id=BRANCH_UUID,
        branch_name="Ogijo",
        scope_level="OFFICER",
    )

    with patch("services.portfolio_service.BusinessDateService.get_business_date", return_value=date(2026, 12, 7)), \
         patch("api.routes.co.portfolio.ClientStatusService.get_client_history", return_value=[]):
        resp = get_client_dossier(client_code="OGI-04-005", scope=scope, uow=mock_uow)

    assert resp.customer_info["occupation"] == "Trader"
    assert resp.customer_info["business_type"] == "Provision Store"
    assert resp.executive_banner["total_active_credit"] == 120000.0
    assert resp.executive_banner["outstanding_balance"] == 90000.0
