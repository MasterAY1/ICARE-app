import uuid
from datetime import date, datetime
from typing import Optional, Any
from database.repositories.unit_of_work import SupabaseUnitOfWork
from domain.entities.event_store import DomainEvent
from services.posting_engine import FinancialPostingEngine

class TreasuryService:
    @staticmethod
    def _resolve_branch_id(uow: SupabaseUnitOfWork, branch_name: str) -> str:
        if not branch_name:
            raise ValueError("Branch name is required but was not provided.")
        import uuid
        try:
            uuid.UUID(str(branch_name))
            return str(branch_name)
        except ValueError:
            pass
        try:
            res = uow.client.table("branches").select("branch_id").eq("name", branch_name).execute()
            if res.data:
                return res.data[0]["branch_id"]
        except Exception as e:
            raise ValueError(f"Failed to resolve branch '{branch_name}': {str(e)}")
        raise ValueError(f"Branch '{branch_name}' not found.")

    @staticmethod
    def _resolve_officer_id(uow: SupabaseUnitOfWork, username: str) -> str:
        if not username:
            raise ValueError("Officer username is required but was not provided.")
        try:
            uuid.UUID(str(username))
            return str(username)
        except ValueError:
            pass
        try:
            res = uow.client.table("app_users").select("id").eq("username", username).execute()
            if res.data:
                return res.data[0]["id"]
        except Exception as e:
            raise ValueError(f"Failed to resolve officer '{username}': {str(e)}")
        raise ValueError(f"Officer '{username}' not found.")

    @classmethod
    def post_treasury_transaction(
        cls,
        uow: SupabaseUnitOfWork,
        tx_type: str,
        amount: float,
        branch: str,
        officer: str,
        reference: str = None,
        remarks: str = None,
        posting_date: Optional[Any] = None,
        actor_role: str = "Branch Manager",
        extra_payload: Optional[dict] = None,
    ) -> str:
        if amount <= 0:
            raise ValueError("Amount must be greater than zero.")

        branch_id = cls._resolve_branch_id(uow, branch)
        officer_id = cls._resolve_officer_id(uow, officer)
        record_id = str(uuid.uuid4())

        target_date = posting_date if posting_date else date.today()
        if hasattr(target_date, 'date') and callable(target_date.date):
            target_date = target_date.date()
        elif isinstance(target_date, str):
            target_date = date.fromisoformat(target_date[:10])
        p_date_str = target_date.isoformat()

        # Check Business Date Freeze & Working Day (BR-DATE-002)
        from services.business_date_service import BusinessDateService
        is_open, reason = BusinessDateService.is_operational_open(uow, branch_id, target_date)
        if not is_open:
            raise ValueError(f"Operational Restriction: Cannot post treasury transaction. {reason}.")

        # Resolve event type, DB transaction_type (check-constrained), and Bank vs Vault channel
        mapping = {
            "HO_TRANSFER_IN": "CashTransferred_HO_In",
            "HO_TRANSFER_OUT": "CashTransferred_HO_Out",
            "BANK_DEPOSIT": "BankDeposited",
            "BANK_WITHDRAWAL": "BankWithdrawn",
            "OFFICE_EXPENSE": "ExpenseRecorded",
            "BANK_OFFICE_EXPENSE": "BankExpenseRecorded",
            "OTHER_BANK_WITHDRAWAL": "BankExpenseRecorded",
            "SALARY": "SalaryPaid",
            "STAFF_SALARY": "SalaryPaid",
            "FLOAT": "VaultAdjusted_In",
            "VAULT_ADJUSTMENT": "ExpenseRecorded",
            "INTER_BRANCH_IN": "CashTransferred_HO_In",
            "INTER_BRANCH_OUT": "CashTransferred_HO_Out",
            "INTER_AREA_IN": "CashTransferred_HO_In",
            "INTER_AREA_OUT": "CashTransferred_HO_Out",
            "ASSET_PROGRAM": "CashTransferred_HO_Out",
        }
        db_tx_type_map = {
            "BANK_OFFICE_EXPENSE": "OFFICE_EXPENSE",
            "OTHER_BANK_WITHDRAWAL": "OFFICE_EXPENSE",
            "STAFF_SALARY": "SALARY",
        }
        event_type = mapping.get(tx_type, "ExpenseRecorded")
        db_tx_type = db_tx_type_map.get(tx_type, tx_type)
        bank_channel_events = {
            "CashTransferred_HO_In",
            "CashTransferred_HO_Out",
            "SalaryPaid",
            "BankExpenseRecorded",
        }
        is_bank_channel = event_type in bank_channel_events
        payment_channel = "BANK" if is_bank_channel else "VAULT"
        evt_id = str(uuid.uuid4())

        payload_dict = {
            "branch": branch,
            "branch_id": branch_id,
            "officer": officer,
            "officer_id": officer_id,
            "amount": amount,
            "reference": reference or record_id,
            "narration": remarks or f"Treasury {tx_type} transaction.",
            "transaction_type": db_tx_type,
            "category": tx_type,
            "classification": event_type,
            "payment_channel": payment_channel,
            "cash_paid": not is_bank_channel,
            "date": p_date_str,
            "posting_date": p_date_str,
        }
        if isinstance(extra_payload, dict):
            payload_dict.update(extra_payload)

        event = DomainEvent(
            event_id=evt_id,
            aggregate_id=record_id,
            aggregate_type="Treasury",
            event_type=event_type,
            payload=payload_dict,
        )

        operations = []

        # 1. Operational Write: treasury_transactions
        operations.append({
            "type": "insert",
            "table": "treasury_transactions",
            "record": {
                "id": record_id,
                "posting_date": p_date_str,
                "branch_id": branch_id,
                "officer_id": officer_id,
                "transaction_type": db_tx_type,
                "amount": amount,
                "reference": reference or "",
                "remarks": remarks or "",
                "payment_channel": payment_channel,
                "is_reversal": False,
                "category": tx_type,
            }
        })

        # 2. Event Store Write
        operations.append({
            "type": "insert",
            "table": "event_store",
            "record": {
                "event_id": event.event_id,
                "aggregate_id": event.aggregate_id,
                "aggregate_type": event.aggregate_type,
                "event_type": event.event_type,
                "version": event.version,
                "payload": event.payload,
                "status": "Completed"
            }
        })

        # 3. Deferred Financial Posting
        tx_id, post_op = FinancialPostingEngine.post_event(uow, event, defer_commit=True)
        operations.append(post_op)

        # 4. Atomic Audit Log Entry
        operations.append({
            "type": "insert",
            "table": "audit_logs",
            "record": {
                "user_id": officer_id,
                "action": f"TREASURY_{tx_type}",
                "description": (
                    f"{tx_type} (₦{amount:,.2f}, channel={payment_channel}) on {p_date_str}: "
                    f"{remarks or 'No remarks'}"
                ),
                "table_name": "treasury_transactions",
                "record_id": record_id,
            }
        })

        # Execute all accumulated operations atomically
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()

        # Supplementary User Audit Trail
        try:
            uow.audit.log_action(
                user=officer,
                role=actor_role,
                action=f"Treasury Transaction: {tx_type}",
                table_name="treasury_transactions",
                record_id=record_id,
                old_value=None,
                new_value={"amount": amount, "payment_channel": payment_channel, "category": tx_type}
            )
        except Exception:
            pass

        # Rebuild projection
        try:
            uow.cashbook.rebuild_projection(uow, branch_id, target_date)
        except Exception as ex:
            print(f"[SAVINGS TRACE] Deferred cashbook rebuild failed: {ex}")

        return record_id

    @staticmethod
    def _detect_original_cash_account(uow: SupabaseUnitOfWork, reference_or_event_id: str) -> str:
        """Inspect original financial_ledger_entries so reversals match the original account (1000 vs 1050)."""
        if not reference_or_event_id:
            return "1050"
        try:
            res_tx = (
                uow.client.table("financial_transactions")
                .select("transaction_id, financial_ledger_entries(account_code)")
                .eq("event_id", str(reference_or_event_id))
                .execute()
            )
            rows = getattr(res_tx, "data", None) or []
            if not rows:
                res_tx = (
                    uow.client.table("financial_transactions")
                    .select("transaction_id, financial_ledger_entries(account_code)")
                    .eq("reference", str(reference_or_event_id))
                    .execute()
                )
                rows = getattr(res_tx, "data", None) or []
            for tx_r in rows:
                for leg in (tx_r.get("financial_ledger_entries") or []):
                    acc = str(leg.get("account_code") or "").strip()
                    if acc in ("1000", "1050"):
                        return acc
        except Exception:
            pass
        return "1050"

    @classmethod
    def reverse_treasury_transaction(
        cls,
        uow: SupabaseUnitOfWork,
        original_tx_id: str,
        reason: str,
        reversed_by: str,
        posting_date: Optional[date] = None,
    ) -> str:
        """
        Executes a compensating reversing entry for an erroneous treasury/manual transaction (BR-ERR-002).
        """
        res = uow.client.table("treasury_transactions").select("*").eq("id", original_tx_id).execute()
        if not res.data:
            # Also check event_store for direct events if not in treasury_transactions
            res_ev = uow.client.table("event_store").select("*").eq("event_id", original_tx_id).execute()
            if not res_ev.data:
                res_ev = uow.client.table("event_store").select("*").eq("aggregate_id", original_tx_id).execute()
            if not res_ev.data:
                raise ValueError(f"Transaction {original_tx_id} not found in treasury_transactions or event_store.")
            
            orig_ev = res_ev.data[0]
            orig_payload = orig_ev.get("payload") or {}
            orig_ev_type = orig_ev.get("event_type")
            orig_tx_type = orig_payload.get("transaction_type")
            orig_acc = cls._detect_original_cash_account(uow, orig_ev.get("event_id") or original_tx_id)
            amount = float(orig_payload.get("amount") or 0.0)
            branch_val = orig_payload.get("branch") or orig_payload.get("branch_id")
            officer_val = orig_payload.get("officer") or orig_payload.get("officer_id")
            
            reversal_ev_map = {
                "FeeCharged": "FeeReversed",
                "ExpenseRecorded": "ExpenseReversed",
                "BankExpenseRecorded": "BankExpenseReversed",
                "SalaryPaid": "SalaryReversed",
                "BankDeposited": "BankDepositReversed",
                "BankWithdrawn": "BankWithdrawalReversed",
                "CashTransferred_HO_In": "CashTransferred_HO_In_Reversed",
                "CashTransferred_HO_Out": "CashTransferred_HO_Out_Reversed",
                "VaultAdjusted_In": "VaultAdjusted_In_Reversed",
            }
            rev_event_type = reversal_ev_map.get(orig_ev_type, "BankExpenseReversed" if orig_acc == "1050" else "ExpenseReversed")
            
            new_id = str(uuid.uuid4())
            from services.business_date_service import BusinessDateService
            b_id_resolved = (
                cls._resolve_branch_id(uow, str(branch_val))
                if not str(branch_val).startswith("0000") and len(str(branch_val)) < 36
                else str(branch_val or "")
            )
            if posting_date is not None:
                ev_target_date = posting_date if isinstance(posting_date, date) else date.fromisoformat(str(posting_date)[:10])
            elif orig_payload.get("posting_date") or orig_payload.get("date"):
                raw_dt = str(orig_payload.get("posting_date") or orig_payload.get("date"))[:10]
                try:
                    ev_target_date = date.fromisoformat(raw_dt)
                except Exception:
                    ev_target_date = BusinessDateService.get_business_date(uow, b_id_resolved)
            else:
                ev_target_date = BusinessDateService.get_business_date(uow, b_id_resolved)
            if b_id_resolved:
                is_open_ev, reason_ev = BusinessDateService.is_operational_open(uow, b_id_resolved, ev_target_date)
                if not is_open_ev:
                    raise ValueError(f"Reversal rejected: Operational date {ev_target_date.isoformat()} is closed ({reason_ev}).")
            ev_date_str = ev_target_date.isoformat()

            rev_event = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=new_id,
                aggregate_type="Treasury",
                event_type=rev_event_type,
                payload={
                    "branch": branch_val,
                    "officer": officer_val,
                    "amount": amount,
                    "date": ev_date_str,
                    "posting_date": ev_date_str,
                    "transaction_type": orig_tx_type,
                    "original_cash_account": orig_acc,
                    "reference": new_id,
                    "narration": f"REVERSAL of {orig_ev_type} ({original_tx_id}). Reason: {reason} (by {reversed_by})"
                }
            )
            operations = [{
                "type": "insert",
                "table": "event_store",
                "record": {
                    "event_id": rev_event.event_id,
                    "aggregate_id": rev_event.aggregate_id,
                    "aggregate_type": rev_event.aggregate_type,
                    "event_type": rev_event.event_type,
                    "version": rev_event.version,
                    "payload": rev_event.payload,
                    "status": "Completed"
                }
            }]
            tx_id, post_op = FinancialPostingEngine.post_event(uow, rev_event, defer_commit=True)
            operations.append(post_op)
            uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()
            
            try:
                uow.cashbook.rebuild_projection(uow, b_id_resolved, ev_target_date)
            except Exception:
                pass
            return new_id

        orig = res.data[0]
        if orig.get("is_reversal") or str(orig.get("reference") or "").startswith("REV-"):
            raise ValueError("This treasury entry is already a reversal record and cannot be reversed again.")

        # Idempotency guard: prevent duplicate reversal of the same original transaction
        try:
            res_existing_rev = (
                uow.client.table("treasury_transactions")
                .select("id")
                .eq("reversal_of", original_tx_id)
                .limit(1)
                .execute()
            )
            if isinstance(getattr(res_existing_rev, "data", None), list) and res_existing_rev.data:
                raise ValueError("This treasury transaction has already been reversed.")
        except ValueError:
            raise
        except Exception:
            pass

        orig_type = str(orig.get("transaction_type") or "")
        orig_category = str(orig.get("category") or orig_type)
        orig_acc = cls._detect_original_cash_account(uow, orig.get("reference") or original_tx_id)
        bank_only_types = {
            "SALARY",
            "HO_TRANSFER_IN",
            "HO_TRANSFER_OUT",
            "INTER_BRANCH_IN",
            "INTER_BRANCH_OUT",
            "INTER_AREA_IN",
            "INTER_AREA_OUT",
            "ASSET_PROGRAM",
        }
        orig_channel = str(orig.get("payment_channel") or "").strip().upper()
        if orig_channel not in ("BANK", "VAULT"):
            orig_channel = (
                "BANK"
                if (orig_acc == "1050" or orig_type in bank_only_types or orig_category in {"BANK_OFFICE_EXPENSE", "OTHER_BANK_WITHDRAWAL", "STAFF_SALARY"})
                else "VAULT"
            )
        amount = float(orig.get("amount") or 0.0)
        branch_id = orig.get("branch_id")
        officer_id = orig.get("officer_id")

        reversal_map = {
            "HO_TRANSFER_IN": ("HO_TRANSFER_IN", "CashTransferred_HO_In_Reversed"),
            "HO_TRANSFER_OUT": ("HO_TRANSFER_OUT", "CashTransferred_HO_Out_Reversed"),
            "INTER_BRANCH_IN": ("INTER_BRANCH_IN", "CashTransferred_HO_In_Reversed"),
            "INTER_BRANCH_OUT": ("INTER_BRANCH_OUT", "CashTransferred_HO_Out_Reversed"),
            "INTER_AREA_IN": ("INTER_AREA_IN", "CashTransferred_HO_In_Reversed"),
            "INTER_AREA_OUT": ("INTER_AREA_OUT", "CashTransferred_HO_Out_Reversed"),
            "ASSET_PROGRAM": ("ASSET_PROGRAM", "CashTransferred_HO_Out_Reversed"),
            "BANK_DEPOSIT": ("BANK_DEPOSIT", "BankDepositReversed"),
            "BANK_WITHDRAWAL": ("BANK_WITHDRAWAL", "BankWithdrawalReversed"),
            "OFFICE_EXPENSE": (
                "OFFICE_EXPENSE",
                "BankExpenseReversed" if orig_channel == "BANK" else "ExpenseReversed",
            ),
            "SALARY": ("SALARY", "SalaryReversed"),
            "FLOAT": ("FLOAT", "VaultAdjusted_In_Reversed" if orig_acc == "1000" else "CashTransferred_HO_In_Reversed"),
            "VAULT_ADJUSTMENT": ("VAULT_ADJUSTMENT", "ExpenseReversed"),
        }

        comp_tx_type, rev_event_type = reversal_map.get(
            orig_type,
            ("OFFICE_EXPENSE", "BankExpenseReversed" if orig_channel == "BANK" else "ExpenseReversed"),
        )
        new_id = str(uuid.uuid4())
        from services.business_date_service import BusinessDateService
        if posting_date is not None:
            today_date = posting_date if isinstance(posting_date, date) else date.fromisoformat(str(posting_date)[:10])
        else:
            orig_dt_raw = orig.get("posting_date") or orig.get("transaction_date") or orig.get("date")
            if orig_dt_raw:
                try:
                    today_date = date.fromisoformat(str(orig_dt_raw)[:10])
                except Exception:
                    today_date = BusinessDateService.get_business_date(uow, str(branch_id or ""))
            else:
                today_date = BusinessDateService.get_business_date(uow, str(branch_id or ""))
        if branch_id:
            is_open, reason_msg = BusinessDateService.is_operational_open(uow, branch_id, today_date)
            if not is_open:
                raise ValueError(f"Reversal rejected: Operational date {today_date.isoformat()} is closed ({reason_msg}).")
        p_date_str = today_date.isoformat()

        operations = []

        operations.append({
            "type": "insert",
            "table": "treasury_transactions",
            "record": {
                "id": new_id,
                "posting_date": p_date_str,
                "branch_id": branch_id,
                "officer_id": officer_id,
                "transaction_type": comp_tx_type,
                "amount": amount,
                "reference": f"REV-{original_tx_id[:8]}",
                "remarks": f"Reversal of {orig_type} ({original_tx_id[:8]}): {reason} (Approved by {reversed_by})",
                "payment_channel": orig_channel,
                "is_reversal": True,
                "reversal_of": original_tx_id,
                "category": orig_category,
            }
        })

        rev_event = DomainEvent(
            event_id=str(uuid.uuid4()),
            aggregate_id=new_id,
            aggregate_type="Treasury",
            event_type=rev_event_type,
            payload={
                "branch": branch_id,
                "officer": officer_id,
                "amount": amount,
                "date": p_date_str,
                "posting_date": p_date_str,
                "reference": new_id,
                "narration": f"Reversal of Treasury {orig_type} ({original_tx_id}): {reason}",
                "transaction_type": comp_tx_type,
                "category": orig_category,
                "payment_channel": orig_channel,
                "original_cash_account": "1050" if orig_channel == "BANK" else orig_acc,
                "classification": rev_event_type,
            }
        )

        operations.append({
            "type": "insert",
            "table": "event_store",
            "record": {
                "event_id": rev_event.event_id,
                "aggregate_id": rev_event.aggregate_id,
                "aggregate_type": rev_event.aggregate_type,
                "event_type": rev_event.event_type,
                "version": rev_event.version,
                "payload": rev_event.payload,
                "status": "Completed"
            }
        })

        tx_id, post_op = FinancialPostingEngine.post_event(uow, rev_event, defer_commit=True)
        operations.append(post_op)

        operations.append({
            "type": "insert",
            "table": "audit_logs",
            "record": {
                "user_id": officer_id,
                "action": f"TREASURY_REVERSAL_{orig_type}",
                "description": f"Reversed treasury {orig_type} ({original_tx_id}) for ₦{amount:,.2f}: {reason}",
                "table_name": "treasury_transactions",
                "record_id": new_id,
            }
        })

        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": operations}).execute()

        try:
            uow.cashbook.rebuild_projection(uow, branch_id, today_date)
        except Exception:
            pass

        return new_id
