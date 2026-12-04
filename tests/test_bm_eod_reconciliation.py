"""
tests/test_bm_eod_reconciliation.py
Unit and Contract Verification Suite for Branch Manager (BM) Master Cashbook
Reconciliation, EOD Day Close, and Account 1000 Vault Cash Alignment.
"""
import unittest
from unittest.mock import MagicMock, patch
from datetime import date, timedelta
from fastapi import HTTPException

from services.business_date_service import BusinessDateService
from services.area_manager_service import AreaManagerService
from services.financial_reconciliation_service import FinancialReconciliationService
from api.routes.bm.cashbook import execute_eod_day_close
from api.schemas.master_cashbook import EodCloseRequest
from models.user import CurrentUser


class TestBmEodReconciliation(unittest.TestCase):

    def setUp(self):
        self.mock_uow = MagicMock()
        self.branch_id = "00000000-0000-0000-0000-000000000001"
        self.branch_name = "Ikeja Main"
        self.test_date = date(2026, 11, 2)  # Monday

    def test_close_business_date_workflow_and_acct_1000_alignment(self):
        """Verifies complete EOD close workflow: freezes cashbooks, advances date, and derives Account 1000 vault cash."""
        table_mock = MagicMock()
        self.mock_uow.client.table.return_value = table_mock

        builders = {}
        for t in ["app_users", "master_cashbook", "co_cashbooks", "financial_ledger_entries", "area_eod_confirmations", "branch_closures"]:
            b = MagicMock()
            b.select.return_value = b
            b.eq.return_value = b
            b.lte.return_value = b
            b.gte.return_value = b
            b.or_.return_value = b
            b.update.return_value = b
            b.upsert.return_value = b
            b.execute.return_value = MagicMock(data=[])
            builders[t] = b

        builders["app_users"].execute.return_value = MagicMock(data=[{"id": "u_bm_uuid"}])
        builders["master_cashbook"].execute.return_value = MagicMock(data=[{"closing_balance": 250000.0}])
        builders["financial_ledger_entries"].execute.return_value = MagicMock(data=[
            {"amount": 400000.0, "side": "Debit"},
            {"amount": 150000.0, "side": "Credit"}
        ])

        self.mock_uow.client.table.side_effect = lambda t: builders.get(t, MagicMock())

        # Execute Day Close
        success = BusinessDateService.close_business_date(
            uow=self.mock_uow,
            branch_id=self.branch_id,
            posting_date=self.test_date,
            closed_by="bm_ikeja",
            notes="End of Day Balanced"
        )

        self.assertTrue(success)

        # 1. Verify Master Cashbook frozen with Closed status
        mc_builder = builders["master_cashbook"]
        mc_builder.update.assert_called()
        update_args = mc_builder.update.call_args[0][0]
        self.assertEqual(update_args["status"], "Closed")
        self.assertEqual(update_args["verified_by"], "u_bm_uuid")

        # 2. Verify CO Cashbooks frozen with Closed status
        co_builder = builders["co_cashbooks"]
        co_builder.update.assert_called_with({"status": "Closed"})

        # 3. Verify tomorrow's Master Cashbook initialized with carried forward opening balance (₦250,000)
        mc_upsert_args = mc_builder.upsert.call_args[0][0]
        self.assertEqual(mc_upsert_args["opening_balance"], 250000.0)
        self.assertEqual(mc_upsert_args["status"], "Open")

        # 4. Verify Account 1000 queried using financial_transactions.posting_date (for catch-up accuracy)
        fle_builder = builders["financial_ledger_entries"]
        fle_builder.lte.assert_called_with("financial_transactions.posting_date", "2026-11-02")
        fle_builder.eq.assert_any_call("account_code", "1000")

        # 5. Verify area_eod_confirmations auto-populated with zero cash variance (250k - 250k = 0)
        eod_builder = builders["area_eod_confirmations"]
        eod_upsert_args = eod_builder.upsert.call_args[0][0]
        self.assertEqual(eod_upsert_args["status"], "PENDING")
        self.assertEqual(eod_upsert_args["acct_1000_balance"], 250000.0)
        self.assertEqual(eod_upsert_args["cash_variance"], 0.0)

    def test_close_business_date_captures_variance_when_vault_differs(self):
        """When physical Account 1000 vault differs from cashbook closing balance, variance is recorded accurately."""
        self.mock_uow.client.table.side_effect = None
        table_mock = MagicMock()
        self.mock_uow.client.table.return_value = table_mock

        executed_queries = {}

        def table_router(table_name):
            builder = MagicMock()
            builder.select.return_value = builder
            builder.eq.return_value = builder
            builder.lte.return_value = builder
            builder.update.return_value = builder
            builder.upsert.return_value = builder

            if table_name == "app_users":
                builder.execute.return_value = MagicMock(data=[{"id": "u_bm_uuid"}])
            elif table_name == "master_cashbook":
                # Cashbook says closing balance is ₦300,000
                builder.execute.return_value = MagicMock(data=[{"closing_balance": 300000.0}])
            elif table_name == "financial_ledger_entries":
                # Account 1000 physical vault only has ₦280,000
                builder.execute.return_value = MagicMock(data=[
                    {"amount": 280000.0, "side": "Debit"}
                ])
            else:
                builder.execute.return_value = MagicMock(data=[])

            executed_queries[table_name] = builder
            return builder

        self.mock_uow.client.table.side_effect = table_router

        BusinessDateService.close_business_date(
            uow=self.mock_uow,
            branch_id=self.branch_id,
            posting_date=self.test_date,
            closed_by="bm_ikeja"
        )

        eod_builder = executed_queries["area_eod_confirmations"]
        eod_upsert_args = eod_builder.upsert.call_args[0][0]
        # Cashbook 300,000 - Vault 280,000 = Variance of 20,000
        self.assertEqual(eod_upsert_args["acct_1000_balance"], 280000.0)
        self.assertEqual(eod_upsert_args["cash_variance"], 20000.0)

    def test_financial_reconciliation_zero_emoji_and_badge(self):
        """Verifies FinancialReconciliationService produces status_badge and zero emoji characters."""
        table_mock = MagicMock()
        self.mock_uow.client.table.return_value = table_mock

        def table_router(table_name):
            builder = MagicMock()
            builder.select.return_value = builder
            builder.eq.return_value = builder
            builder.gte.return_value = builder
            builder.lte.return_value = builder
            builder.in_.return_value = builder
            builder.execute.return_value = MagicMock(data=[{"amount": 50000.0}])
            return builder

        self.mock_uow.client.table.side_effect = table_router

        result = FinancialReconciliationService.verify_6way_financial_integrity(
            uow=self.mock_uow,
            branch_id=self.branch_id,
            posting_date=self.test_date
        )

        self.assertIn("status_badge", result)
        self.assertIn(result["status_badge"], ["BALANCED", "VARIANCE_DETECTED"])
        self.assertNotIn("status_emoji", result)

    def test_execute_eod_day_close_authorization_guard(self):
        """BM cannot execute EOD close on an unauthorized branch."""
        bm_user = CurrentUser(
            id="bm_u1",
            username="bm_ikeja",
            role="Branch Manager",
            branch="Ikeja Main",
            branch_id=self.branch_id,
            permissions=["execute_eod"]
        )

        self.mock_uow.cashbook._resolve_branch_id.return_value = "00000000-0000-0000-0000-000000000099"  # Other branch

        payload = EodCloseRequest(
            date="2026-11-02",
            branch="Epe Outlet",
            branch_id="00000000-0000-0000-0000-000000000099"
        )

        with self.assertRaises(HTTPException) as ctx:
            execute_eod_day_close(
                payload=payload,
                current_user=bm_user,
                uow=self.mock_uow
            )
        self.assertEqual(ctx.exception.status_code, 403)

    def test_past_day_catch_up_close_preserves_existing_next_day_and_cascades_forward(self):
        """Catch-up closing a past date must NOT overwrite existing next-day inflows/outflows, must cascade forward, and must not rewind business_date."""
        friday_date = date(2026, 11, 27)
        wednesday_today = date(2026, 12, 2)
        mc_upserts = []
        mc_updates = []
        branch_updates = []
        eod_upserts = []

        class _SmartTable:
            def __init__(self, table_name):
                self._table_name = table_name
                self._eq = {}
                self._gt = {}
                self._lte = {}
                self._op = "select"
                self._payload = None

            def select(self, *args, **kwargs):
                self._op = "select"
                return self

            def eq(self, k, v):
                self._eq[k] = v
                return self

            def gt(self, k, v):
                self._gt[k] = v
                return self

            def gte(self, *args, **kwargs):
                return self

            def lte(self, k, v):
                self._lte[k] = v
                return self

            def order(self, *args, **kwargs):
                return self

            def is_(self, *args, **kwargs):
                return self

            def or_(self, *args, **kwargs):
                return self

            def update(self, payload):
                self._op = "update"
                self._payload = payload
                return self

            def upsert(self, payload, **kwargs):
                self._op = "upsert"
                self._payload = payload
                return self

            def execute(self):
                if self._table_name == "app_users":
                    return MagicMock(data=[{"id": "u_bm_uuid"}])
                if self._table_name == "branches":
                    if self._op == "update":
                        branch_updates.append(self._payload)
                        return MagicMock(data=[{"branch_id": self.branch_id if False else "b"}])
                    return MagicMock(data=[{"branch_id": "00000000-0000-0000-0000-000000000001", "cashbook_defaults": {"business_date": "2026-11-27"}}])
                if self._table_name == "master_cashbook":
                    if self._op == "upsert":
                        mc_upserts.append(self._payload)
                        return MagicMock(data=[self._payload])
                    if self._op == "update":
                        mc_updates.append((dict(self._eq), self._payload))
                        return MagicMock(data=[self._payload])
                    if self._eq.get("date") == "2026-11-27":
                        return MagicMock(data=[{"closing_balance": 9000.0}])
                    if self._eq.get("date") == "2026-11-30":
                        return MagicMock(data=[{"date": "2026-11-30", "status": "Open"}])
                    if self._gt.get("date") == "2026-11-27":
                        return MagicMock(data=[
                            {"date": "2026-11-30", "status": "Open"},
                            {"date": "2026-12-02", "status": "Open"},
                        ])
                    return MagicMock(data=[])
                if self._table_name == "financial_ledger_entries":
                    return MagicMock(data=[{"amount": 9000.0, "side": "Debit"}])
                if self._table_name == "area_eod_confirmations":
                    if self._op == "upsert":
                        eod_upserts.append(self._payload)
                    return MagicMock(data=[])
                return MagicMock(data=[])

        self.mock_uow.client.table.side_effect = lambda t: _SmartTable(t)

        rebuilt_dates = []
        with patch("services.business_date_service.BusinessDateService.get_nigeria_today", return_value=wednesday_today), \
             patch(
                 "services.master_cashbook_projection_builder.MasterCashbookProjectionBuilder.rebuild_master_projection",
                 side_effect=lambda uow, b_id, d: rebuilt_dates.append(d) or {"closing_balance": 9000.0},
             ):
            success = BusinessDateService.close_business_date(
                uow=self.mock_uow,
                branch_id=self.branch_id,
                posting_date=friday_date,
                closed_by="bm_ikeja",
                notes="Catch-up close",
            )

        self.assertTrue(success)
        # 1. Existing 2026-11-30 row must NOT be wiped by blind zeroed upsert
        self.assertEqual(mc_upserts, [])
        # 2. Target day and subsequent open working days must be rebuilt in chronological order
        self.assertEqual(rebuilt_dates, [date(2026, 11, 27), date(2026, 11, 30), date(2026, 12, 2)])
        # 3. Business date must stay aligned with today_wat (2026-12-02), not rewind to 2026-11-30
        self.assertTrue(any(u.get("cashbook_defaults", {}).get("business_date") == "2026-12-02" for u in branch_updates))
        # 4. EOD confirmation recorded for the actual closed date (2026-11-27)
        self.assertEqual(eod_upserts[0]["closure_date"], "2026-11-27")
        self.assertEqual(eod_upserts[0]["acct_1000_balance"], 9000.0)


if __name__ == "__main__":
    unittest.main()
