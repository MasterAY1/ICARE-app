"""
services/branch_treasury_request_service.py
Governed Branch Treasury Workflow Service:
1. Manual Branch-Level Bank Withdrawals (BM submits with reason -> AM approves/rejects -> CR 1050).
2. Local Physical Cash Expenses (CO submits request for BM approval, OR BM posts directly with authority -> DR 4000 / CR 1000).
3. Direct Append-Only Vault-to-Bank Deposits & Bank Funding Receipts.
All ledger-impacting operations execute atomically via atomic_execute_branch_treasury_ops.
"""
from datetime import date, datetime
from typing import Any, Dict, List, Optional
import uuid

from database.repositories.unit_of_work import SupabaseUnitOfWork
from domain.entities.event_store import DomainEvent
from services.business_date_service import BusinessDateService
from services.posting_engine import FinancialPostingEngine
from services.treasury_service import TreasuryService


CATEGORY_LABELS: Dict[str, str] = {
    "OFFICE_EXPENSE": "Local Cash Expense (Field Cash)",
    "BANK_OFFICE_EXPENSE": "Branch Office Expense (Bank)",
    "STAFF_SALARY": "Staff Salaries (Bank)",
    "HO_TRANSFER_OUT": "Transfer to Head Office (Main)",
    "INTER_BRANCH_OUT": "Transfer to Branch Office",
    "INTER_AREA_OUT": "Transfer to Other Area",
    "INTERNAL_FUND_OUT": "Transfer to Internal Fund",
    "ASSET_PROGRAM": "Remittance to Head Office (Asset)",
    "CONTINGENCY_REMITTANCE": "Monthly Contingency Remittance to Head Office",
    "OTHER_BANK_WITHDRAWAL": "Other Approved Bank Outflow",
    "BANK_DEPOSIT": "Vault Cash Deposit to Bank",
    "BANK_WITHDRAWAL": "Bank Withdrawal",
    "BANK_INTEREST": "Bank Interest Income",
    "BANK_CHARGES": "Bank Charges",
    "SALARY": "Staff Salaries (Bank)",
    "HO_TRANSFER_IN": "Funding from Head Office (Main)",
    "ASSET_PROGRAM_IN": "Funding from Head Office (Asset)",
    "INTER_BRANCH_IN": "Funding from Branch Office",
    "INTER_AREA_IN": "Funding from Other Area",
    "INTERNAL_FUND_IN": "Funding from Internal Fund",
    "SUNDRY_RECEIPT": "Sundry Receipt",
    "FLOAT": "Vault Float Adjustment",
    "VAULT_ADJUSTMENT": "Vault Cash Adjustment",
}

STATUS_LABELS: Dict[str, str] = {
    "PENDING_AM": "Pending Area Manager",
    "PENDING_BM": "Pending Branch Manager",
    "APPROVED": "Approved & Posted",
    "REJECTED": "Rejected",
}

BANK_WITHDRAWAL_CATEGORIES = {
    "BANK_OFFICE_EXPENSE",
    "STAFF_SALARY",
    "HO_TRANSFER_OUT",
    "INTER_BRANCH_OUT",
    "INTER_AREA_OUT",
    "INTERNAL_FUND_OUT",
    "ASSET_PROGRAM",
    "CONTINGENCY_REMITTANCE",
    "OTHER_BANK_WITHDRAWAL",
}

BANK_FUNDING_IN_TYPES = {
    "HO_TRANSFER_IN",
    "ASSET_PROGRAM_IN",
    "INTER_BRANCH_IN",
    "INTER_AREA_IN",
    "INTERNAL_FUND_IN",
}


class BranchTreasuryRequestService:
    """Orchestrates auditable branch bank withdrawals, local cash expenses, and bank deposits."""

    @staticmethod
    def format_treasury_type_label(
        tx_type: Optional[str],
        payment_channel: Optional[str] = None,
        category: Optional[str] = None,
        is_reversal: bool = False,
    ) -> str:
        """Converts backend treasury metadata into clean corporate banking terminology."""
        cat_u = str(category or "").strip().upper()
        tx_u = str(tx_type or "").strip().upper()
        ch_u = str(payment_channel or "").strip().upper()

        base = None
        if cat_u and cat_u in CATEGORY_LABELS:
            base = CATEGORY_LABELS[cat_u]
        elif tx_u == "OFFICE_EXPENSE" and ch_u == "BANK":
            base = CATEGORY_LABELS["BANK_OFFICE_EXPENSE"]
        elif tx_u in CATEGORY_LABELS:
            base = CATEGORY_LABELS[tx_u]
        else:
            base = tx_u.replace("_", " ").title() if tx_u else "Treasury Entry"

        return f"Reversal: {base}" if is_reversal else base

    @staticmethod
    def _coerce_date(val: Any) -> date:
        if isinstance(val, datetime):
            return val.date()
        if isinstance(val, date):
            return val
        return date.fromisoformat(str(val)[:10])

    @staticmethod
    def _validate_reason(reason: Optional[str], min_len: int = 5) -> str:
        clean = (reason or "").strip()
        if len(clean) < min_len:
            raise ValueError(f"A clear operational reason (at least {min_len} characters) is required.")
        return clean

    @staticmethod
    def _rebuild_branch_projections(
        uow: SupabaseUnitOfWork,
        branch_id: str,
        target_date: date,
        officer_id: Optional[str] = None,
    ) -> None:
        from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
        from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder

        if officer_id:
            try:
                res_u = uow.client.table("app_users").select("id, role, username").eq("id", officer_id).execute()
                if res_u.data and MasterCashbookProjectionBuilder._is_credit_officer_user(res_u.data[0]):
                    CoCashbookProjectionBuilder.rebuild_co_projection(uow, branch_id, officer_id, target_date)
            except Exception:
                pass
        MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, target_date)
        if target_date < BusinessDateService.get_nigeria_today():
            BusinessDateService.rebuild_subsequent_open_cashbooks(uow, branch_id, after_date=target_date)

    @classmethod
    def _resolve_branch_id_and_name(cls, uow: SupabaseUnitOfWork, branch_name_or_id: str) -> tuple[str, str]:
        bid = TreasuryService._resolve_branch_id(uow, branch_name_or_id)
        try:
            res_b = uow.client.table("branches").select("name").eq("branch_id", bid).limit(1).execute()
            if res_b.data:
                return bid, str(res_b.data[0].get("name") or branch_name_or_id)
        except Exception:
            pass
        return bid, str(branch_name_or_id)

    @classmethod
    def _resolve_user_name(cls, uow: SupabaseUnitOfWork, user_id: str) -> str:
        try:
            res = uow.client.table("app_users").select("full_name, username").eq("id", user_id).limit(1).execute()
            if res.data:
                return str(res.data[0].get("full_name") or res.data[0].get("username") or user_id)
        except Exception:
            pass
        return str(user_id)

    @classmethod
    def submit_branch_bank_withdrawal(
        cls,
        uow: SupabaseUnitOfWork,
        branch_id: str,
        posting_date: Any,
        category: str,
        amount: float,
        reason: str,
        requested_by_id: str,
        reference: Optional[str] = None,
        beneficiary: Optional[str] = None,
        sub_account_code: Optional[str] = None,
        bank_account_code: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Submits a manual branch-level bank withdrawal request requiring Area Manager approval."""
        from services.coa_catalog import (
            normalize_bank_account_code,
            validate_sub_account_for_category,
        )

        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Withdrawal amount must be greater than zero.")

        cat_u = str(category or "").strip().upper()
        if cat_u not in BANK_WITHDRAWAL_CATEGORIES:
            raise ValueError("Unsupported branch bank withdrawal category.")

        validated_sub = validate_sub_account_for_category(cat_u, sub_account_code)
        eff_bank_code = normalize_bank_account_code(bank_account_code)
        clean_reason = cls._validate_reason(reason, min_len=5)
        target_date = cls._coerce_date(posting_date)
        p_date_str = target_date.isoformat()

        is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
        if not is_open:
            raise ValueError(f"Operational Restriction: Cannot submit request ({open_reason}).")

        req_id = str(uuid.uuid4())
        operations = [
            {
                "type": "insert",
                "table": "branch_treasury_requests",
                "record": {
                    "id": req_id,
                    "branch_id": branch_id,
                    "posting_date": p_date_str,
                    "request_kind": "BRANCH_BANK_WITHDRAWAL",
                    "category": cat_u,
                    "amount": amt,
                    "reason": clean_reason,
                    "reference": (reference or "").strip() or None,
                    "beneficiary": (beneficiary or "").strip() or None,
                    "officer_id": None,
                    "requested_by": requested_by_id,
                    "status": "PENDING_AM",
                    "sub_account_code": validated_sub,
                    "bank_account_code": eff_bank_code,
                    **({"idempotency_key": str(idempotency_key).strip()} if idempotency_key and str(idempotency_key).strip() else {}),
                },
            },
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": requested_by_id,
                    "action": "REQUEST_BRANCH_BANK_WITHDRAWAL",
                    "description": (
                        f"Submitted {CATEGORY_LABELS.get(cat_u, cat_u)} request of ₦{amt:,.2f} "
                        f"for {p_date_str}: {clean_reason}"
                    ),
                    "table_name": "branch_treasury_requests",
                    "record_id": req_id,
                },
            },
        ]
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        return {
            "success": True,
            "request_id": req_id,
            "status": "PENDING_AM",
            "message": f"Branch bank withdrawal request (₦{amt:,.2f}) submitted for Area Manager approval.",
        }

    @classmethod
    def approve_branch_bank_withdrawal(
        cls,
        uow: SupabaseUnitOfWork,
        request_id: str,
        am_user_id: str,
        assigned_branch_ids: List[str],
        review_notes: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Area Manager approves a branch bank withdrawal request and atomically posts CR 1050."""
        res = (
            uow.client.table("branch_treasury_requests")
            .select("*")
            .eq("id", request_id)
            .limit(1)
            .execute()
        )
        rows = getattr(res, "data", None) or []
        if not rows:
            raise ValueError("Branch bank withdrawal request not found.")
        req = rows[0]

        if req.get("request_kind") != "BRANCH_BANK_WITHDRAWAL":
            raise ValueError("Invalid request type for Area Manager bank withdrawal approval.")
        if req.get("status") != "PENDING_AM":
            raise ValueError(f"Request cannot be approved (current status: {STATUS_LABELS.get(str(req.get('status')), req.get('status'))}).")

        branch_id = str(req.get("branch_id") or "")
        if assigned_branch_ids and branch_id not in assigned_branch_ids:
            raise ValueError("Forbidden: Target branch is outside your assigned supervisory area.")

        target_date = cls._coerce_date(req.get("posting_date"))
        p_date_str = target_date.isoformat()
        is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
        if not is_open:
            raise ValueError(f"Cannot approve withdrawal: Operational date {p_date_str} is closed ({open_reason}).")

        cat_u = str(req.get("category") or "").strip().upper()
        amt = round(float(req.get("amount") or 0.0), 2)
        if amt <= 0:
            raise ValueError("Invalid withdrawal amount on request.")

        from services.coa_catalog import (
            normalize_bank_account_code,
            validate_sub_account_for_category,
        )
        req_sub = validate_sub_account_for_category(cat_u, req.get("sub_account_code"))
        req_bank = normalize_bank_account_code(req.get("bank_account_code"))

        bank_event_map = {
            "BANK_OFFICE_EXPENSE": ("OFFICE_EXPENSE", "BankExpenseRecorded"),
            "OTHER_BANK_WITHDRAWAL": ("OFFICE_EXPENSE", "BankExpenseRecorded"),
            "STAFF_SALARY": ("SALARY", "SalaryPaid"),
            "HO_TRANSFER_OUT": ("HO_TRANSFER_OUT", "CashTransferred_HO_Out"),
            "ASSET_PROGRAM": ("ASSET_PROGRAM", "AssetFundRemitted"),
            "INTER_BRANCH_OUT": ("INTER_BRANCH_OUT", "BranchFundTransferred"),
            "INTER_AREA_OUT": ("INTER_AREA_OUT", "AreaFundTransferred"),
            "INTERNAL_FUND_OUT": ("INTERNAL_FUND_OUT", "InternalFundTransferred"),
            "CONTINGENCY_REMITTANCE": ("CONTINGENCY_REMITTANCE", "ContingencyRemitted"),
        }
        db_tx_type, event_type = bank_event_map.get(cat_u, (cat_u, "CashTransferred_HO_Out"))

        tx_rec_id = str(uuid.uuid4())
        evt_id = str(uuid.uuid4())
        am_name = cls._resolve_user_name(uow, am_user_id)
        beneficiary = str(req.get("beneficiary") or "").strip()
        ref_str = str(req.get("reference") or "").strip() or f"BTR-{request_id[:8]}"
        clean_notes = (review_notes or "").strip() or None
        ben_part = f" | Beneficiary: {beneficiary}" if beneficiary else ""
        full_remarks = f"{req.get('reason')}{ben_part} (AM Approved: {am_name})"

        event = DomainEvent(
            event_id=evt_id,
            aggregate_id=tx_rec_id,
            aggregate_type="Treasury",
            event_type=event_type,
            payload={
                "branch": branch_id,
                "branch_id": branch_id,
                "officer": str(req.get("requested_by")),
                "officer_id": str(req.get("requested_by")),
                "amount": amt,
                "reference": ref_str,
                "narration": full_remarks,
                "transaction_type": db_tx_type,
                "category": cat_u,
                "classification": event_type,
                "payment_channel": "BANK",
                "cash_paid": False,
                "sub_account_code": req_sub,
                "bank_account_code": req_bank,
                "request_id": request_id,
                "approved_by_am": am_user_id,
                "beneficiary": beneficiary,
                "date": p_date_str,
                "posting_date": p_date_str,
            },
        )
        _, post_op = FinancialPostingEngine.post_event(uow, event, defer_commit=True)

        now_iso = datetime.now().isoformat()
        operations = [
            {
                "type": "insert",
                "table": "treasury_transactions",
                "record": {
                    "id": tx_rec_id,
                    "posting_date": p_date_str,
                    "branch_id": branch_id,
                    "officer_id": str(req.get("requested_by")),
                    "transaction_type": db_tx_type,
                    "amount": amt,
                    "reference": ref_str,
                    "remarks": full_remarks,
                    "payment_channel": "BANK",
                    "is_reversal": False,
                    "category": cat_u,
                    "sub_account_code": req_sub,
                    "bank_account_code": req_bank,
                    **({"idempotency_key": str(idempotency_key).strip()} if idempotency_key and str(idempotency_key).strip() else {}),
                },
            },
            {
                "type": "update",
                "table": "branch_treasury_requests",
                "match": {"id": request_id, "branch_id": branch_id, "status": "PENDING_AM"},
                "record": {
                    "status": "APPROVED",
                    "reviewed_by": am_user_id,
                    "reviewed_at": now_iso,
                    "review_notes": clean_notes,
                    "posted_treasury_id": tx_rec_id,
                },
            },
            {
                "type": "insert",
                "table": "event_store",
                "record": {
                    "event_id": event.event_id,
                    "aggregate_id": event.aggregate_id,
                    "aggregate_type": event.aggregate_type,
                    "event_type": event.event_type,
                    "version": event.version,
                    "payload": event.payload,
                    "status": "Completed",
                },
            },
            post_op,
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": am_user_id,
                    "action": "APPROVE_BRANCH_BANK_WITHDRAWAL",
                    "description": (
                        f"AM {am_name} approved {CATEGORY_LABELS.get(cat_u, cat_u)} of ₦{amt:,.2f} "
                        f"(Request {request_id[:8]}) -> Bank Account 1050 debited."
                    ),
                    "table_name": "branch_treasury_requests",
                    "record_id": request_id,
                },
            },
        ]

        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        cls._rebuild_branch_projections(uow, branch_id, target_date)

        return {
            "success": True,
            "request_id": request_id,
            "treasury_id": tx_rec_id,
            "message": f"Branch bank withdrawal (₦{amt:,.2f}) approved and posted to bank ledger.",
        }

    @classmethod
    def reject_branch_bank_withdrawal(
        cls,
        uow: SupabaseUnitOfWork,
        request_id: str,
        am_user_id: str,
        assigned_branch_ids: List[str],
        review_notes: str,
    ) -> Dict[str, Any]:
        """Area Manager rejects a branch bank withdrawal request without touching financial ledgers."""
        clean_notes = cls._validate_reason(review_notes, min_len=3)
        res = (
            uow.client.table("branch_treasury_requests")
            .select("id, branch_id, request_kind, status, amount")
            .eq("id", request_id)
            .limit(1)
            .execute()
        )
        rows = getattr(res, "data", None) or []
        if not rows:
            raise ValueError("Branch bank withdrawal request not found.")
        req = rows[0]

        if req.get("request_kind") != "BRANCH_BANK_WITHDRAWAL":
            raise ValueError("Invalid request type for Area Manager rejection.")
        if req.get("status") != "PENDING_AM":
            raise ValueError("Only pending requests can be rejected.")

        branch_id = str(req.get("branch_id") or "")
        if assigned_branch_ids and branch_id not in assigned_branch_ids:
            raise ValueError("Forbidden: Target branch is outside your assigned supervisory area.")

        operations = [
            {
                "type": "update",
                "table": "branch_treasury_requests",
                "match": {"id": request_id, "branch_id": branch_id, "status": "PENDING_AM"},
                "record": {
                    "status": "REJECTED",
                    "reviewed_by": am_user_id,
                    "reviewed_at": datetime.now().isoformat(),
                    "review_notes": clean_notes,
                },
            },
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": am_user_id,
                    "action": "REJECT_BRANCH_BANK_WITHDRAWAL",
                    "description": f"Rejected branch bank withdrawal {request_id[:8]}: {clean_notes}",
                    "table_name": "branch_treasury_requests",
                    "record_id": request_id,
                },
            },
        ]
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        return {"success": True, "request_id": request_id, "message": "Branch bank withdrawal request rejected."}

    @classmethod
    def submit_co_cash_expense(
        cls,
        uow: SupabaseUnitOfWork,
        branch_id: str,
        posting_date: Any,
        officer_id: str,
        amount: float,
        reason: str,
        requested_by_id: str,
        reference: Optional[str] = None,
        sub_account_code: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Credit Officer submits an itemized physical field cash expense for Branch Manager approval."""
        from services.coa_catalog import validate_sub_account_for_category

        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Expense amount must be greater than zero.")

        validated_sub = validate_sub_account_for_category("OFFICE_EXPENSE", sub_account_code)
        clean_reason = cls._validate_reason(reason, min_len=5)
        target_date = cls._coerce_date(posting_date)
        p_date_str = target_date.isoformat()

        is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
        if not is_open:
            raise ValueError(f"Operational Restriction: Cannot submit cash expense ({open_reason}).")

        req_id = str(uuid.uuid4())
        operations = [
            {
                "type": "insert",
                "table": "branch_treasury_requests",
                "record": {
                    "id": req_id,
                    "branch_id": branch_id,
                    "posting_date": p_date_str,
                    "request_kind": "CO_CASH_EXPENSE",
                    "category": "OFFICE_EXPENSE",
                    "amount": amt,
                    "reason": clean_reason,
                    "reference": (reference or "").strip() or None,
                    "beneficiary": None,
                    "officer_id": officer_id,
                    "requested_by": requested_by_id,
                    "status": "PENDING_BM",
                    "sub_account_code": validated_sub,
                    "bank_account_code": None,
                    **({"idempotency_key": str(idempotency_key).strip()} if idempotency_key and str(idempotency_key).strip() else {}),
                },
            },
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": requested_by_id,
                    "action": "REQUEST_CO_CASH_EXPENSE",
                    "description": (
                        f"Submitted local cash expense of ₦{amt:,.2f} for {p_date_str}: {clean_reason}"
                    ),
                    "table_name": "branch_treasury_requests",
                    "record_id": req_id,
                },
            },
        ]
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        return {
            "success": True,
            "request_id": req_id,
            "status": "PENDING_BM",
            "message": f"Cash expense request (₦{amt:,.2f}) submitted for Branch Manager approval.",
        }

    @classmethod
    def approve_co_cash_expense(
        cls,
        uow: SupabaseUnitOfWork,
        request_id: str,
        bm_user_id: str,
        branch_id: str,
        review_notes: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Branch Manager approves a CO cash expense and posts DR 4000 / CR 1000 atomically."""
        res = (
            uow.client.table("branch_treasury_requests")
            .select("*")
            .eq("id", request_id)
            .limit(1)
            .execute()
        )
        rows = getattr(res, "data", None) or []
        if not rows:
            raise ValueError("Cash expense request not found.")
        req = rows[0]

        if req.get("request_kind") != "CO_CASH_EXPENSE":
            raise ValueError("Invalid request type for Branch Manager cash expense approval.")
        if str(req.get("branch_id") or "") != str(branch_id):
            raise ValueError("Forbidden: Cash expense request belongs to a different branch.")
        if req.get("status") != "PENDING_BM":
            raise ValueError("Only pending cash expense requests can be approved.")

        target_date = cls._coerce_date(req.get("posting_date"))
        p_date_str = target_date.isoformat()
        is_open, open_reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
        if not is_open:
            raise ValueError(f"Cannot approve expense: Operational date {p_date_str} is closed ({open_reason}).")

        amt = round(float(req.get("amount") or 0.0), 2)
        if amt <= 0:
            raise ValueError("Invalid expense amount.")

        officer_id = str(req.get("officer_id") or req.get("requested_by"))
        tx_rec_id = str(uuid.uuid4())
        evt_id = str(uuid.uuid4())
        bm_name = cls._resolve_user_name(uow, bm_user_id)
        officer_name = cls._resolve_user_name(uow, officer_id)
        ref_str = str(req.get("reference") or "").strip() or f"EXP-{request_id[:8]}"
        clean_notes = (review_notes or "").strip() or None
        full_remarks = f"{req.get('reason')} (Officer: {officer_name} | Authorized by {bm_name})"
        from services.coa_catalog import validate_sub_account_for_category
        req_sub = validate_sub_account_for_category("OFFICE_EXPENSE", req.get("sub_account_code"))

        event = DomainEvent(
            event_id=evt_id,
            aggregate_id=tx_rec_id,
            aggregate_type="Treasury",
            event_type="ExpenseRecorded",
            payload={
                "branch": branch_id,
                "branch_id": branch_id,
                "officer": officer_id,
                "officer_id": officer_id,
                "amount": amt,
                "reference": ref_str,
                "narration": full_remarks,
                "transaction_type": "OFFICE_EXPENSE",
                "category": "OFFICE_EXPENSE",
                "classification": "ExpenseRecorded",
                "payment_channel": "VAULT",
                "cash_paid": True,
                "sub_account_code": req_sub,
                "request_id": request_id,
                "authorized_by": bm_user_id,
                "date": p_date_str,
                "posting_date": p_date_str,
            },
        )
        _, post_op = FinancialPostingEngine.post_event(uow, event, defer_commit=True)

        operations = [
            {
                "type": "insert",
                "table": "treasury_transactions",
                "record": {
                    "id": tx_rec_id,
                    "posting_date": p_date_str,
                    "branch_id": branch_id,
                    "officer_id": officer_id,
                    "transaction_type": "OFFICE_EXPENSE",
                    "amount": amt,
                    "reference": ref_str,
                    "remarks": full_remarks,
                    "payment_channel": "VAULT",
                    "is_reversal": False,
                    "category": "OFFICE_EXPENSE",
                    "sub_account_code": req_sub,
                    "bank_account_code": None,
                    **({"idempotency_key": str(idempotency_key).strip()} if idempotency_key and str(idempotency_key).strip() else {}),
                },
            },
            {
                "type": "update",
                "table": "branch_treasury_requests",
                "match": {"id": request_id, "branch_id": branch_id, "status": "PENDING_BM"},
                "record": {
                    "status": "APPROVED",
                    "reviewed_by": bm_user_id,
                    "reviewed_at": datetime.now().isoformat(),
                    "review_notes": clean_notes,
                    "posted_treasury_id": tx_rec_id,
                },
            },
            {
                "type": "insert",
                "table": "event_store",
                "record": {
                    "event_id": event.event_id,
                    "aggregate_id": event.aggregate_id,
                    "aggregate_type": event.aggregate_type,
                    "event_type": event.event_type,
                    "version": event.version,
                    "payload": event.payload,
                    "status": "Completed",
                },
            },
            post_op,
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": bm_user_id,
                    "action": "APPROVE_CO_CASH_EXPENSE",
                    "description": (
                        f"BM {bm_name} approved ₦{amt:,.2f} field cash expense for {officer_name}: "
                        f"{req.get('reason')}"
                    ),
                    "table_name": "branch_treasury_requests",
                    "record_id": request_id,
                },
            },
        ]

        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        cls._rebuild_branch_projections(uow, branch_id, target_date, officer_id=officer_id)

        return {
            "success": True,
            "request_id": request_id,
            "treasury_id": tx_rec_id,
            "message": f"Cash expense (₦{amt:,.2f}) approved and posted for {officer_name}.",
        }

    @classmethod
    def reject_co_cash_expense(
        cls,
        uow: SupabaseUnitOfWork,
        request_id: str,
        bm_user_id: str,
        branch_id: str,
        review_notes: str,
    ) -> Dict[str, Any]:
        """Branch Manager rejects a pending CO cash expense request."""
        clean_notes = cls._validate_reason(review_notes, min_len=3)
        res = (
            uow.client.table("branch_treasury_requests")
            .select("id, branch_id, request_kind, status")
            .eq("id", request_id)
            .limit(1)
            .execute()
        )
        rows = getattr(res, "data", None) or []
        if not rows:
            raise ValueError("Cash expense request not found.")
        req = rows[0]

        if req.get("request_kind") != "CO_CASH_EXPENSE":
            raise ValueError("Invalid request type for cash expense rejection.")
        if str(req.get("branch_id") or "") != str(branch_id):
            raise ValueError("Forbidden: Cash expense request belongs to a different branch.")
        if req.get("status") != "PENDING_BM":
            raise ValueError("Only pending cash expense requests can be rejected.")

        operations = [
            {
                "type": "update",
                "table": "branch_treasury_requests",
                "match": {"id": request_id, "branch_id": branch_id, "status": "PENDING_BM"},
                "record": {
                    "status": "REJECTED",
                    "reviewed_by": bm_user_id,
                    "reviewed_at": datetime.now().isoformat(),
                    "review_notes": clean_notes,
                },
            },
            {
                "type": "insert",
                "table": "audit_logs",
                "record": {
                    "user_id": bm_user_id,
                    "action": "REJECT_CO_CASH_EXPENSE",
                    "description": f"Rejected CO cash expense {request_id[:8]}: {clean_notes}",
                    "table_name": "branch_treasury_requests",
                    "record_id": request_id,
                },
            },
        ]
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
        return {"success": True, "request_id": request_id, "message": "Cash expense request rejected."}

    @classmethod
    def post_direct_vault_bank_deposit(
        cls,
        uow: SupabaseUnitOfWork,
        branch_name: str,
        branch_id: str,
        posting_date: Any,
        officer_username: str,
        amount: float,
        reason: str,
        actor_username: str,
        actor_role: str,
        reference: Optional[str] = None,
        bank_account_code: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> str:
        """Posts an explicit append-only Vault-to-Bank cash deposit (DR Bank / CR Vault)."""
        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Deposit amount must be greater than zero.")
        clean_reason = cls._validate_reason(reason, min_len=3)
        target_date = cls._coerce_date(posting_date)
        officer_id = TreasuryService._resolve_officer_id(uow, officer_username)
        remarks = (
            f"{clean_reason} (Recorded by {actor_username})"
            if actor_username and actor_username != officer_username
            else clean_reason
        )
        tx_id = TreasuryService.post_treasury_transaction(
            uow=uow,
            tx_type="BANK_DEPOSIT",
            amount=amt,
            branch=branch_name,
            officer=officer_username,
            reference=(reference or "").strip() or None,
            remarks=remarks,
            posting_date=target_date,
            actor_role=actor_role,
            extra_payload={"recorded_by": actor_username},
            bank_account_code=bank_account_code,
            idempotency_key=idempotency_key,
        )
        cls._rebuild_branch_projections(uow, branch_id, target_date, officer_id=officer_id)
        return tx_id

    @classmethod
    def post_direct_local_cash_expense(
        cls,
        uow: SupabaseUnitOfWork,
        branch_name: str,
        branch_id: str,
        posting_date: Any,
        officer_username: str,
        amount: float,
        reason: str,
        bm_username: str,
        actor_role: str,
        reference: Optional[str] = None,
        sub_account_code: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> str:
        """Directly posts a BM-authorized physical field cash expense (DR Expense Sub-Account / CR Vault)."""
        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Expense amount must be greater than zero.")
        clean_reason = cls._validate_reason(reason, min_len=5)
        target_date = cls._coerce_date(posting_date)
        officer_id = TreasuryService._resolve_officer_id(uow, officer_username)
        remarks = f"{clean_reason} (Authorized by {bm_username})"
        tx_id = TreasuryService.post_treasury_transaction(
            uow=uow,
            tx_type="OFFICE_EXPENSE",
            amount=amt,
            branch=branch_name,
            officer=officer_username,
            reference=(reference or "").strip() or None,
            remarks=remarks,
            posting_date=target_date,
            actor_role=actor_role,
            extra_payload={"authorized_by": bm_username},
            sub_account_code=sub_account_code,
            idempotency_key=idempotency_key,
        )
        cls._rebuild_branch_projections(uow, branch_id, target_date, officer_id=officer_id)
        return tx_id

    @classmethod
    def post_direct_bank_funding_in(
        cls,
        uow: SupabaseUnitOfWork,
        branch_name: str,
        branch_id: str,
        posting_date: Any,
        source_type: str,
        amount: float,
        reason: str,
        actor_username: str,
        actor_role: str,
        reference: Optional[str] = None,
        bank_account_code: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> str:
        """Records explicit append-only Bank funding received into the dedicated Inter-Entity Fund account."""
        src_u = str(source_type or "").strip().upper()
        if src_u not in BANK_FUNDING_IN_TYPES:
            raise ValueError("Unsupported funding source. Choose Head Office, Asset, Branch Office, Other Area, or Internal Fund.")
        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Funding amount must be greater than zero.")
        clean_reason = cls._validate_reason(reason, min_len=3)
        target_date = cls._coerce_date(posting_date)
        tx_id = TreasuryService.post_treasury_transaction(
            uow=uow,
            tx_type=src_u,
            amount=amt,
            branch=branch_name,
            officer=actor_username,
            reference=(reference or "").strip() or None,
            remarks=f"{clean_reason} (Recorded by {actor_username})",
            posting_date=target_date,
            actor_role=actor_role,
            bank_account_code=bank_account_code,
            idempotency_key=idempotency_key,
        )
        cls._rebuild_branch_projections(uow, branch_id, target_date)
        return tx_id

    @classmethod
    def post_bank_interest_or_charge(
        cls,
        uow: SupabaseUnitOfWork,
        branch_id: str,
        branch_name: str,
        posting_date: Any,
        entry_type: str,
        amount: float,
        bank_account_code: Optional[str],
        reason: str,
        actor_username: str,
        actor_role: str,
        reference: Optional[str] = None,
        idempotency_key: Optional[str] = None,
    ) -> str:
        """Posts Bank Interest (DR Bank / CR Bank Interest Income) or Bank Charges (DR Bank Charges / CR Bank)."""
        et_u = str(entry_type or "").strip().upper()
        if et_u not in ("BANK_INTEREST", "BANK_CHARGES"):
            raise ValueError("entry_type must be BANK_INTEREST or BANK_CHARGES.")
        amt = round(float(amount or 0.0), 2)
        if amt <= 0:
            raise ValueError("Amount must be greater than zero.")
        clean_reason = cls._validate_reason(reason, min_len=3)
        target_date = cls._coerce_date(posting_date)
        tx_id = TreasuryService.post_treasury_transaction(
            uow=uow,
            tx_type=et_u,
            amount=amt,
            branch=branch_name,
            officer=actor_username,
            reference=(reference or "").strip() or None,
            remarks=f"{clean_reason} (Posted via Bank Reconciliation by {actor_username})",
            posting_date=target_date,
            actor_role=actor_role,
            bank_account_code=bank_account_code,
            idempotency_key=idempotency_key,
        )
        cls._rebuild_branch_projections(uow, branch_id, target_date)
        return tx_id

    @classmethod
    def list_requests(
        cls,
        uow: SupabaseUnitOfWork,
        branch_ids: List[str],
        posting_date: Optional[Any] = None,
        status_filter: Optional[str] = None,
        request_kind: Optional[str] = None,
        officer_id: Optional[str] = None,
    ) -> List[Dict[str, Any]]:
        """Lists enriched branch treasury / CO cash expense requests for governance queues & logs."""
        if not branch_ids:
            return []
        try:
            q = (
                uow.client.table("branch_treasury_requests")
                .select("*")
                .in_("branch_id", branch_ids)
                .order("created_at", desc=True)
            )
            if posting_date is not None:
                q = q.eq("posting_date", cls._coerce_date(posting_date).isoformat())
            if status_filter:
                q = q.eq("status", status_filter)
            if request_kind:
                q = q.eq("request_kind", request_kind)
            if officer_id:
                q = q.eq("officer_id", officer_id)
            res = q.execute()
            rows = getattr(res, "data", None)
            if not isinstance(rows, list) or not rows:
                return []
        except Exception:
            return []

        branch_map: Dict[str, str] = {}
        user_map: Dict[str, str] = {}
        try:
            b_res = uow.client.table("branches").select("branch_id, name").in_("branch_id", branch_ids).execute()
            for b in (getattr(b_res, "data", None) or []):
                branch_map[str(b.get("branch_id"))] = str(b.get("name") or "Branch")
        except Exception:
            pass

        u_ids = set()
        for r in rows:
            for k in ("officer_id", "requested_by", "reviewed_by"):
                if r.get(k):
                    u_ids.add(str(r[k]))
        if u_ids:
            try:
                u_res = uow.client.table("app_users").select("id, username, full_name").in_("id", list(u_ids)).execute()
                for u in (getattr(u_res, "data", None) or []):
                    user_map[str(u.get("id"))] = str(u.get("full_name") or u.get("username") or "Staff")
            except Exception:
                pass

        from services.coa_catalog import get_bank_account_label, get_sub_account_label

        enriched: List[Dict[str, Any]] = []
        for r in rows:
            cat_u = str(r.get("category") or "")
            st_u = str(r.get("status") or "")
            bid = str(r.get("branch_id") or "")
            oid = str(r["officer_id"]) if r.get("officer_id") else None
            req_by = str(r.get("requested_by") or "")
            rev_by = str(r["reviewed_by"]) if r.get("reviewed_by") else None
            sub_code = str(r["sub_account_code"]) if r.get("sub_account_code") else None
            bank_code = str(r["bank_account_code"]) if r.get("bank_account_code") else None
            enriched.append({
                "id": str(r.get("id") or ""),
                "branch_id": bid,
                "branch_name": branch_map.get(bid, "Assigned Branch"),
                "posting_date": str(r.get("posting_date") or "")[:10],
                "request_kind": str(r.get("request_kind") or ""),
                "category": cat_u,
                "category_label": CATEGORY_LABELS.get(cat_u, cat_u.replace("_", " ").title()),
                "amount": float(r.get("amount") or 0.0),
                "reason": str(r.get("reason") or ""),
                "reference": str(r["reference"]) if r.get("reference") else None,
                "beneficiary": str(r["beneficiary"]) if r.get("beneficiary") else None,
                "officer_id": oid,
                "officer_name": user_map.get(oid, "Branch") if oid else None,
                "requested_by": req_by,
                "requested_by_name": user_map.get(req_by, "Officer"),
                "status": st_u,
                "status_label": STATUS_LABELS.get(st_u, st_u.replace("_", " ").title()),
                "reviewed_by": rev_by,
                "reviewed_by_name": user_map.get(rev_by, "Reviewer") if rev_by else None,
                "reviewed_at": str(r["reviewed_at"]) if r.get("reviewed_at") else None,
                "review_notes": str(r["review_notes"]) if r.get("review_notes") else None,
                "posted_treasury_id": str(r["posted_treasury_id"]) if r.get("posted_treasury_id") else None,
                "sub_account_code": sub_code,
                "sub_account_label": get_sub_account_label(sub_code),
                "bank_account_code": bank_code,
                "bank_account_label": get_bank_account_label(bank_code) if bank_code else None,
                "created_at": str(r.get("created_at") or ""),
            })
        return enriched
