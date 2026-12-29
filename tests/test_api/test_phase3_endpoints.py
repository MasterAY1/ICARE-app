"""
Tests for Phase 3 Atomic Financial Writes & Ledger Postings.
"""
import sys
import os
sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "../..")))

import pytest
from fastapi.testclient import TestClient
from unittest.mock import MagicMock, patch
from api.main import app
from api.dependencies import get_uow, get_current_user
from auth.session import generate_session_token
from models.user import CurrentUser
from auth.authorization import PERMISSIONS

client = TestClient(app)

TOKEN = generate_session_token("a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11", "co_ayomide")
HEADERS = {"Authorization": f"Bearer {TOKEN}"}


@pytest.fixture(autouse=True)
def setup_dependencies():
    mock_uow = MagicMock()
    mock_user = CurrentUser(
        id="a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11",
        username="co_ayomide",
        full_name="Mr. Ayomide",
        role="Credit Officer",
        branch="Ogijo",
        branch_id="b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22",
        permissions=PERMISSIONS.get("Credit Officer", set())
    )

    app.dependency_overrides[get_uow] = lambda: mock_uow
    app.dependency_overrides[get_current_user] = lambda: mock_user

    yield mock_uow, mock_user

    app.dependency_overrides.clear()


def test_batch_collections_closed_date(setup_dependencies):
    mock_uow, mock_user = setup_dependencies
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(False, "Branch Holiday")):
        payload = {
            "group_name": "Market Group",
            "idempotency_key": "IDEM-PHASE3-CLOSED-001",
            "collections": [
                {
                    "client_id": "c-1",
                    "client_name": "Balogun Kudirat",
                    "loan_repayment_amount": 5000.0
                }
            ]
        }
        res = client.post("/api/v1/co/collections/batch-submit", json=payload, headers=HEADERS)
        assert res.status_code == 403
        assert "Cannot submit new collections today" in res.json()["detail"]


def test_batch_collections_empty(setup_dependencies):
    mock_uow, mock_user = setup_dependencies
    mock_uow.client.rpc.return_value.execute.return_value.data = {"action": "PROCEED", "status": "NEW"}
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")):
        payload = {
            "group_name": "Market Group",
            "idempotency_key": "IDEM-PHASE3-EMPTY-001",
            "collections": []
        }
        res = client.post("/api/v1/co/collections/batch-submit", json=payload, headers=HEADERS)
        assert res.status_code == 422


def test_batch_collections_success(setup_dependencies):
    mock_uow, mock_user = setup_dependencies
    mock_uow.client.rpc.return_value.execute.return_value.data = {"action": "PROCEED", "status": "NEW"}
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.collection_batch_service.save_repayment") as mock_save_rep:
        mock_uow.cashbook._resolve_branch_id.return_value = "b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22"
        mock_uow.loans._resolve_officer_id.return_value = "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"

        payload = {
            "group_name": "Market Group",
            "idempotency_key": "IDEM-PHASE3-SUCCESS-001",
            "collections": [
                {
                    "client_id": "c-1",
                    "client_name": "Balogun Kudirat",
                    "loan_product": "Daily 60 Days",
                    "loan_repayment_amount": 5000.0,
                    "savings_deposit_amount": 1000.0,
                    "app_fee": 500.0,
                    "expected_amount": 5000.0
                },
                {
                    "client_id": "c-2",
                    "client_name": "Adeola Funke",
                    "loan_product": "Daily 60 Days",
                    "loan_repayment_amount": 0.0,
                    "mark_not_paid": True,
                    "expected_amount": 3000.0
                }
            ],
            "group_savings_deposit": 2000.0
        }

        res = client.post("/api/v1/co/collections/batch-submit", json=payload, headers=HEADERS)
        assert res.status_code == 200
        data = res.json()
        assert data["success"] is True
        assert data["total_repayments"] == 5000.0
        assert data["total_savings"] == 3000.0  # 1000 individual + 2000 group
        assert data["total_cash_in"] == 8500.0  # 5000 + 1000 + 500 + 2000
        assert mock_save_rep.call_count == 3   # 2 clients + 1 group meeting
        mock_uow.cashbook.rebuild_projection.assert_called_once()


def test_eod_adjustments_closed_date(setup_dependencies):
    mock_uow, mock_user = setup_dependencies
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(False, "Sunday Closure")):
        payload = {
            "office_expenses": 2000.0,
            "idempotency_key": "p3-closed-1",
        }
        res = client.post("/api/v1/co/cashbook/eod-adjustments", json=payload, headers=HEADERS)
        assert res.status_code == 403


_EOD_CURRENT_CB = {
    "opening_balance": 10000.0,
    "office_expenses": 500.0,
    "bank_deposit": 0.0,
}


def _prime_eod_mocks(mock_uow):
    mock_uow.cashbook._resolve_branch_id.return_value = "b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22"
    mock_uow.loans._resolve_officer_id.return_value = "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"
    mock_uow.client.table().select().eq().eq().eq().execute.return_value = MagicMock(data=[dict(_EOD_CURRENT_CB)])


def test_eod_adjustments_success(setup_dependencies):
    """Branch Manager may post local cash expense + vault bank deposit deltas via the treasury service."""
    mock_uow, _ = setup_dependencies
    bm_user = CurrentUser(
        id="c0eebc99-9c0b-4ef8-bb6d-6bb9bd380a33",
        username="bm_ogijo",
        full_name="Ogijo Branch Manager",
        role="Branch Manager",
        branch="Ogijo",
        branch_id="b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22",
        permissions=PERMISSIONS.get("Branch Manager", set()),
    )
    app.dependency_overrides[get_current_user] = lambda: bm_user

    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=dict(_EOD_CURRENT_CB)), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection"), \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_local_cash_expense") as mock_expense, \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_vault_bank_deposit") as mock_deposit:
        _prime_eod_mocks(mock_uow)

        payload = {
            "officer": "co_ayomide",
            "office_expenses": 1200.0,   # Delta +700
            "bank_deposit": 5000.0,      # Delta +5000
            "idempotency_key": "p3-bm-ok-1",
        }

        res = client.post("/api/v1/co/cashbook/eod-adjustments", json=payload, headers=HEADERS)
        assert res.status_code == 200, res.text
        data = res.json()
        assert data["success"] is True

        mock_expense.assert_called_once()
        assert mock_expense.call_args.kwargs["amount"] == 700.0
        assert mock_expense.call_args.kwargs["officer_username"] == "co_ayomide"
        assert mock_expense.call_args.kwargs["bm_username"] == "bm_ogijo"

        mock_deposit.assert_called_once()
        assert mock_deposit.call_args.kwargs["amount"] == 5000.0
        assert mock_deposit.call_args.kwargs["officer_username"] == "co_ayomide"

        mock_uow.cashbook.rebuild_projection.assert_called_once()


def test_eod_adjustments_co_blocked_from_direct_local_cash_expense(setup_dependencies):
    """Credit Officers must submit a Cash Expense Request; direct local expense deltas are forbidden."""
    mock_uow, _ = setup_dependencies
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=dict(_EOD_CURRENT_CB)), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection"), \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_local_cash_expense") as mock_expense:
        _prime_eod_mocks(mock_uow)

        res = client.post(
            "/api/v1/co/cashbook/eod-adjustments",
            json={"office_expenses": 1200.0, "idempotency_key": "p3-co-exp-1"},
            headers=HEADERS,
        )
        assert res.status_code == 403
        assert "Branch Manager authorization" in res.json()["detail"]
        mock_expense.assert_not_called()


def test_eod_adjustments_co_can_post_bank_deposit_but_blocked_from_opening_balance(setup_dependencies):
    """Credit Officers may post vault bank deposits, while opening_balance edits are blocked (403)."""
    mock_uow, _ = setup_dependencies
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=dict(_EOD_CURRENT_CB)), \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection"), \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_local_cash_expense") as mock_expense, \
         patch("services.branch_treasury_request_service.BranchTreasuryRequestService.post_direct_vault_bank_deposit") as mock_deposit:
        _prime_eod_mocks(mock_uow)

        res_blocked = client.post(
            "/api/v1/co/cashbook/eod-adjustments",
            json={"opening_balance": 15000.0, "bank_deposit": 5000.0, "idempotency_key": "p3-co-op-1"},
            headers=HEADERS,
        )
        assert res_blocked.status_code == 403
        assert "Opening cashbook balance cannot be edited" in res_blocked.json()["detail"]

        res = client.post(
            "/api/v1/co/cashbook/eod-adjustments",
            json={"bank_deposit": 5000.0, "idempotency_key": "p3-co-dep-1"},
            headers=HEADERS,
        )
        assert res.status_code == 200, res.text
        mock_expense.assert_not_called()
        mock_deposit.assert_called_once()
        assert mock_deposit.call_args.kwargs["amount"] == 5000.0
        mock_uow.cashbook.rebuild_projection.assert_called_once()


def test_eod_adjustments_area_manager_can_update_opening_balance(setup_dependencies):
    """Area Managers (assigned branch) CAN adjust opening_balance and trigger cascade_co_projection."""
    mock_uow, _ = setup_dependencies
    am_user = CurrentUser(
        id="am-001",
        username="am_area1",
        full_name="Area Manager 1",
        role="Area Manager",
        branch="Ogijo",
        branch_id="b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22",
        assigned_branch_ids=["b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22"],
        permissions=PERMISSIONS.get("Area Manager", set()),
    )
    app.dependency_overrides[get_current_user] = lambda: am_user

    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value=dict(_EOD_CURRENT_CB)) as mock_rebuild_co, \
         patch("services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection"):
        _prime_eod_mocks(mock_uow)

        res = client.post(
            "/api/v1/co/cashbook/eod-adjustments",
            json={"officer": "co_ayomide", "opening_balance": 15000.0, "idempotency_key": "p3-am-op-1"},
            headers=HEADERS,
        )
        assert res.status_code == 200, res.text
        assert mock_rebuild_co.call_count >= 2
        mock_uow.cashbook.cascade_co_projection.assert_called_once()


def test_eod_adjustments_rejects_unattributed_fees(setup_dependencies):
    mock_uow, mock_user = setup_dependencies
    with patch("services.business_date_service.BusinessDateService.is_operational_open", return_value=(True, "Working Day")), \
         patch("services.co_cashbook_projection_builder.CoCashbookProjectionBuilder.rebuild_co_projection", return_value={}):
        mock_uow.cashbook._resolve_branch_id.return_value = "b0eebc99-9c0b-4ef8-bb6d-6bb9bd380a22"
        mock_uow.loans._resolve_officer_id.return_value = "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"

        res = client.post("/api/v1/co/cashbook/eod-adjustments", json={"app_fee": 2500.0, "idempotency_key": "p3-fee-1"}, headers=HEADERS)
        assert res.status_code == 400
        assert "Single Client Quick Entry" in res.json()["detail"]
