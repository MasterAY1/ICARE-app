import contextlib
import contextvars
from typing import Optional, List
from datetime import date, datetime
from domain.entities.event_store import DomainEvent
from domain.entities.ledger import FinancialTransaction, LedgerEntry
from interfaces.unit_of_work import UnitOfWork
from decimal import Decimal
from core.exceptions import RepositoryError
from core.money import to_decimal, format_money_str

_defer_projections_ctx: contextvars.ContextVar[bool] = contextvars.ContextVar(
    "icare_defer_projections", default=False
)

class FinancialPostingEngine:
    _branch_cache = {}
    _officer_cache = {}
    _rules_cache = {}

    @classmethod
    def is_projections_deferred(cls) -> bool:
        """Returns True if projection rebuilds are deferred in the current context or legacy flag."""
        return bool(_defer_projections_ctx.get() or getattr(cls, "defer_projections", False))

    @classmethod
    @contextlib.contextmanager
    def deferred_projections(cls):
        """Thread-safe and async-task-safe context manager to defer cashbook projection rebuilds."""
        token = _defer_projections_ctx.set(True)
        try:
            yield
        finally:
            _defer_projections_ctx.reset(token)

    @classmethod
    def _resolve_branch_id(cls, uow: UnitOfWork, branch_name: str) -> str:
        if not branch_name:
            raise ValueError("Branch name is required but was not provided.")
        import uuid
        try:
            uuid.UUID(str(branch_name))
            return str(branch_name)
        except ValueError:
            pass
        
        b_key = str(branch_name).strip().lower()
        if b_key in cls._branch_cache:
            return cls._branch_cache[b_key]

        try:
            res = uow.client.table("branches").select("branch_id").eq("name", branch_name).execute()
            if res.data:
                bid = res.data[0]["branch_id"]
                cls._branch_cache[b_key] = bid
                return bid
        except Exception as e:
            raise ValueError(f"Failed to resolve branch '{branch_name}': {str(e)}")
        raise ValueError(f"Branch '{branch_name}' not found.")

    @classmethod
    def _resolve_officer_id(cls, uow: UnitOfWork, username: str) -> Optional[str]:
        if not username:
            return None
        import uuid
        try:
            uuid.UUID(str(username))
            return str(username)
        except ValueError:
            pass
        
        u_key = str(username).strip().lower()
        if u_key in cls._officer_cache:
            return cls._officer_cache[u_key]

        try:
            res = uow.client.table("app_users").select("id").eq("username", username).execute()
            if res.data:
                oid = res.data[0]["id"]
                cls._officer_cache[u_key] = oid
                return oid
            res_f = uow.client.table("app_users").select("id").eq("full_name", username).execute()
            if res_f.data:
                oid = res_f.data[0]["id"]
                cls._officer_cache[u_key] = oid
                return oid
            res_il = uow.client.table("app_users").select("id").ilike("full_name", f"*{username}*").execute()
            if res_il.data:
                oid = res_il.data[0]["id"]
                cls._officer_cache[u_key] = oid
                return oid
            res_suffix = uow.client.table("app_users").select("id, username").ilike("username", f"*_{username}").execute()
            if res_suffix.data:
                if len(res_suffix.data) == 1:
                    oid = res_suffix.data[0]["id"]
                    cls._officer_cache[u_key] = oid
                    return oid
                raise ValueError(f"Ambiguous officer suffix '{username}'; supply branch-qualified username.")
        except Exception as e:
            raise ValueError(f"Failed to resolve officer '{username}': {str(e)}")
        raise ValueError(f"Officer '{username}' not found.")

    @classmethod
    def post_event(cls, uow: UnitOfWork, event: DomainEvent, defer_commit: bool = False):
        # 1. Check Idempotency (Skip if deferring, as event is not in DB yet)
        if not defer_commit:
            if uow.event_store.is_processed(event.event_id, "posting_engine"):
                try:
                    res = uow.client.table("financial_transactions").select("transaction_id").eq("event_id", event.event_id).execute()
                    if res.data:
                        return res.data[0]["transaction_id"]
                except Exception:
                    pass
                return "ALREADY_POSTED"

            # 2. Mark Processing
            uow.event_store.mark_processing(event.event_id, "posting_engine")

        try:
            # 3. Resolve Posting Rule (Cached in memory)
            rule_key = (event.event_type, event.version)
            if rule_key in cls._rules_cache:
                rule = cls._rules_cache[rule_key]
            else:
                rule = uow.posting_rules.get_rule(event.event_type, event.version)
                if rule:
                    cls._rules_cache[rule_key] = rule

            if not rule:
                _synthetic_rules = {
                    "LapsRestoredToSavings": ("2030", "2000"),
                    "FeeReversed": ("3000", "1000"),
                    "ExpenseReversed": ("1000", "4000"),
                    "BankExpenseRecorded": ("4000", "1050"),
                    "BankExpenseReversed": ("1050", "4000"),
                    "BankDepositReversed": ("1000", "1050"),
                    "BankWithdrawalReversed": ("1050", "1000"),
                    "SalaryReversed": ("1050", "4100"),
                    "SavingsDepositReversed": ("2000", "1000"),
                    "SavingsReversed": ("2000", "1000"),
                    "SavingsWithdrawalReversed": ("1050", "2000"),
                    "CashTransferred_HO_In_Reversed": ("3100", "1050"),
                    "CashTransferred_HO_Out_Reversed": ("1050", "3100"),
                    "AssetFundReceived": ("1050", "3110"),
                    "AssetFundReceived_Reversed": ("3110", "1050"),
                    "AssetFundRemitted": ("3110", "1050"),
                    "AssetFundRemitted_Reversed": ("1050", "3110"),
                    "BranchFundReceived": ("1050", "3120"),
                    "BranchFundReceived_Reversed": ("3120", "1050"),
                    "BranchFundTransferred": ("3120", "1050"),
                    "BranchFundTransferred_Reversed": ("1050", "3120"),
                    "AreaFundReceived": ("1050", "3130"),
                    "AreaFundReceived_Reversed": ("3130", "1050"),
                    "AreaFundTransferred": ("3130", "1050"),
                    "AreaFundTransferred_Reversed": ("1050", "3130"),
                    "InternalFundReceived": ("1050", "3140"),
                    "InternalFundReceived_Reversed": ("3140", "1050"),
                    "InternalFundTransferred": ("3140", "1050"),
                    "InternalFundTransferred_Reversed": ("1050", "3140"),
                    "BankInterestEarned": ("1050", "3020"),
                    "BankInterestReversed": ("3020", "1050"),
                    "BankChargeRecorded": ("4010", "1050"),
                    "BankChargeReversed": ("1050", "4010"),
                    "OverdueReclassified": ("1210", "1200"),
                    "OverdueReclassificationReversed": ("1200", "1210"),
                    "OverduePrincipalRecovered": ("1000", "1210"),
                    "OverduePrincipalRecoveryReversed": ("1210", "1000"),
                    "OverdueOffsetFromSavings": ("2000", "1210"),
                    "CashAndCarryClearedToAssetFund": ("3200", "3110"),
                    "CashAndCarryClearedReversed": ("3110", "3200"),
                    "AssetInventoryAllocatedFromHO": ("1300", "3110"),
                    "AssetInventoryAllocationReversed": ("3110", "1300"),
                    "ContingencyReservedFromSavings": ("2000", "2040"),
                    "ContingencyReservedReversed": ("2040", "2000"),
                    "ContingencyReservedFromSavings_Reversed": ("2040", "2000"),
                    "ContingencyCollectedCash": ("1000", "2040"),
                    "ContingencyCollectedReversed": ("2040", "1000"),
                    "ContingencyCollectedCash_Reversed": ("2040", "1000"),
                    "ContingencyRemitted": ("2040", "1050"),
                    "ContingencyRemittedReversed": ("1050", "2040"),
                    "ContingencyRemitted_Reversed": ("1050", "2040"),
                    "StaffWarrantyDeposited": ("1000", "2051"),
                    "StaffWarrantyReversed": ("2051", "1000"),
                    "OpeningVaultCashBF": ("1000", "3910"),
                    "OpeningVaultCashBF_Reversed": ("3910", "1000"),
                    "OpeningBankCashBF": ("1050", "3910"),
                    "OpeningBankCashBF_Reversed": ("3910", "1050"),
                    "FeeOffsetFromSavings": ("2000", "3000"),
                    "GapFeeOffsetFromSavings": ("2000", "1200"),
                    "VaultAdjusted_In": ("1000", "3100"),
                    "VaultAdjusted_In_Reversed": ("3100", "1000"),
                    "LapsPaidOutReversed": ("1050", "2030"),
                }
                pair = _synthetic_rules.get(event.event_type)
                if pair:
                    class _SyntheticRule:
                        debit_account = pair[0]
                        credit_account = pair[1]
                    rule = _SyntheticRule()
                else:
                    raise ValueError(f"No active posting rule found for event type: {event.event_type} v{event.version}")

            # 4. Extract Amount
            payload = event.payload or {}
            amount = Decimal("0.00")
            for key in ["amount", "deposit_amount", "withdrawal_amount", "amount_paid", "loan_amount", "fee_amount"]:
                if key in payload and payload[key] is not None:
                    amount = to_decimal(payload[key], quantize=True)
                    break

            if amount <= Decimal("0.00"):
                # We skip posting or throw error. For core banking, entries must have positive amount
                raise ValueError("Transaction amount must be greater than zero.")

            # Resolve branch and officer details
            b_name = payload.get("branch", "")
            branch_id = cls._resolve_branch_id(uow, b_name)
            
            o_name = payload.get("officer", payload.get("credit_officer", ""))
            officer_id = cls._resolve_officer_id(uow, o_name)

            p_date = date.today()
            if payload.get("date"):
                try:
                    p_date = date.fromisoformat(payload["date"].split("T")[0])
                except Exception:
                    pass

            # 5. Construct journal entries
            tx = FinancialTransaction(
                transaction_id=None,
                event_id=event.event_id,
                posting_date=p_date,
                branch_id=branch_id,
                officer_id=officer_id,
                narration=payload.get("narration") or f"Event processed: {event.event_type}",
                reference=payload.get("reference") or event.event_id,
                status="Posted"
            )

            debit_acc = rule.debit_account
            credit_acc = rule.credit_account
            payout_lower = str(payload.get("payout_method") or "").lower()
            is_explicit_legacy_cash = (payload.get("cash_paid") is True) and ("bank" not in payout_lower)
            orig_acc = str(payload.get("original_cash_account") or "").strip()
            orig_sub = str(payload.get("original_sub_account") or "").strip()
            req_sub = str(payload.get("sub_account_code") or "").strip()
            req_bank = str(payload.get("bank_account_code") or "").strip()
            from services.coa_catalog import BANK_ACCOUNT_CODES

            if event.event_type == "LoanDisbursed":
                prod_cat = str(payload.get("product_category") or "").lower()
                if "asset" in prod_cat:
                    credit_acc = "1300"  # Asset inventory delivery (non-cash, non-bank)
                elif is_explicit_legacy_cash:
                    credit_acc = "1000"
                else:
                    credit_acc = "1050"  # Bank pays Finance loan principal
            elif event.event_type in ("LapsPaidOut", "SavingsWithdrawn"):
                credit_acc = "1050"  # Option A: Direct Savings & LAPS payouts route strictly via Bank Transfer
            elif event.event_type == "SavingsWithdrawalReversed":
                debit_acc = orig_acc if orig_acc in ("1000", "1050", "1051", "1052") else "1050"
                if payload.get("is_laps"):
                    credit_acc = "2030"  # LAPS payout reversal restores LAPS liability (2030)
            elif event.event_type == "LapsPaidOutReversed":
                debit_acc = orig_acc if orig_acc in ("1000", "1050", "1051", "1052") else "1050"
            elif event.event_type in (
                "CashTransferred_HO_Out_Reversed",
                "SalaryReversed",
                "AssetFundRemitted_Reversed",
                "BranchFundTransferred_Reversed",
                "AreaFundTransferred_Reversed",
                "InternalFundTransferred_Reversed",
                "BankChargeReversed",
                "ContingencyRemittedReversed",
                "ContingencyRemitted_Reversed",
            ):
                debit_acc = orig_acc if orig_acc in ("1000", "1050", "1051", "1052") else "1050"
            elif event.event_type in (
                "CashTransferred_HO_In_Reversed",
                "AssetFundReceived_Reversed",
                "BranchFundReceived_Reversed",
                "AreaFundReceived_Reversed",
                "InternalFundReceived_Reversed",
                "BankInterestReversed",
            ):
                credit_acc = orig_acc if orig_acc in ("1000", "1050", "1051", "1052") else "1050"
            elif event.event_type == "SavingsReversed" and payload.get("is_laps"):
                debit_acc = "2030"
            elif event.event_type == "LapsRestoredToSavings":
                debit_acc = "2030"
                credit_acc = "2000"

            # Apply granular Annex-1 / revenue / warranty sub-account override (preserving exact reversal symmetry)
            eff_sub = orig_sub or req_sub
            if eff_sub:
                if event.event_type in ("ExpenseRecorded", "BankExpenseRecorded"):
                    if debit_acc == "4000":
                        debit_acc = eff_sub
                elif event.event_type in ("ExpenseReversed", "BankExpenseReversed"):
                    if credit_acc == "4000":
                        credit_acc = eff_sub
                elif event.event_type == "SalaryPaid":
                    if debit_acc == "4100":
                        debit_acc = eff_sub
                elif event.event_type == "SalaryReversed":
                    if credit_acc == "4100":
                        credit_acc = eff_sub
                elif event.event_type in ("FeeCharged", "FeeOffsetFromSavings", "PenaltyCharged"):
                    if credit_acc == "3000":
                        credit_acc = eff_sub
                elif event.event_type == "FeeReversed":
                    if debit_acc == "3000":
                        debit_acc = eff_sub
                elif event.event_type == "StaffWarrantyDeposited" and credit_acc == "2051":
                    credit_acc = eff_sub
                elif event.event_type == "StaffWarrantyReversed" and debit_acc == "2051":
                    debit_acc = eff_sub

            # Apply Primary/Secondary Bank account slot override (1051 / 1052) when provided
            target_bank = req_bank if req_bank in BANK_ACCOUNT_CODES else (orig_acc if orig_acc in BANK_ACCOUNT_CODES else "")
            if target_bank:
                if debit_acc == "1050":
                    debit_acc = target_bank
                if credit_acc == "1050":
                    credit_acc = target_bank

            debit = LedgerEntry(
                entry_id=None,
                transaction_id="",
                branch_id=branch_id,
                account_code=debit_acc,
                side="Debit",
                amount=amount,
                aggregate_type=event.aggregate_type,
                aggregate_id=event.aggregate_id
            )

            credit = LedgerEntry(
                entry_id=None,
                transaction_id="",
                branch_id=branch_id,
                account_code=credit_acc,
                side="Credit",
                amount=amount,
                aggregate_type=event.aggregate_type,
                aggregate_id=event.aggregate_id
            )

            # 6. Post double entry to ledger
            if defer_commit:
                import uuid
                tx_id = str(uuid.uuid4())
                tx_data = {
                    "transaction_id": tx_id,
                    "posting_date": tx.posting_date.isoformat() if hasattr(tx.posting_date, "isoformat") else tx.posting_date,
                    "branch_id": tx.branch_id,
                    "officer_id": tx.officer_id,
                    "narration": tx.narration,
                    "reference": tx.reference,
                    "status": tx.status,
                    "reversal_of": tx.reversal_of,
                    "currency_code": tx.currency_code
                }
                if tx.event_id:
                    tx_data["event_id"] = tx.event_id

                entries_data = []
                for e in [debit, credit]:
                    entries_data.append({
                        "branch_id": e.branch_id or tx.branch_id,
                        "account_code": e.account_code,
                        "side": e.side,
                        "amount": format_money_str(e.amount),
                        "aggregate_type": e.aggregate_type,
                        "aggregate_id": e.aggregate_id
                    })

                op = {
                    "type": "post_financial_transaction",
                    "table": "financial_transactions",
                    "record": {
                        "header_payload": tx_data,
                        "entries_payload": entries_data
                    }
                }
                return tx_id, op
            else:
                print(f"[SAVINGS TRACE] Posting double entry event. ID: {event.event_id}, Type: {event.event_type}, Payload: {event.payload}")
                tx_id = uow.ledger.create_transaction(tx, [debit, credit])
                print(f"[SAVINGS TRACE] Ledger transaction created successfully! TxID: {tx_id}")

                try:
                    # 7. Mark Completed
                    uow.event_store.mark_posted(event.event_id, "posting_engine")
                    print(f"[SAVINGS TRACE] Event marked posted in event_store: {event.event_id}")

                    # 8. Trigger Projection Updates
                    if not cls.is_projections_deferred():
                        uow.cashbook.rebuild_projection(uow, branch_id, p_date)
                        print(f"[SAVINGS TRACE] Cashbook projection rebuild completed for branch_id: {branch_id}")
                    else:
                        print(f"[SAVINGS TRACE] Cashbook projection deferred for branch_id: {branch_id}")
                except Exception as inner_ex:
                    # Ledger entries are immutable and must not be deleted.
                    # Projection failure should be handled via retries/eventual consistency.
                    print(f"[SAVINGS TRACE] Cashbook projection failed for TxID: {tx_id}. Ledger entries are retained. Error: {inner_ex}")
                    raise inner_ex

                return tx_id

        except Exception as e:
            uow.event_store.mark_failed(event.event_id, "posting_engine", str(e))
            raise e

    @classmethod
    def reverse_transaction(cls, uow: UnitOfWork, transaction_id: str, narration: str = None, reversal_date: Optional[date] = None) -> str:
        # 1. Fetch original transaction
        original_tx = uow.ledger.find_transaction_by_id(transaction_id)
        if not original_tx:
            raise ValueError(f"Transaction {transaction_id} not found")

        if original_tx.status == "Reversed":
            raise ValueError(f"Transaction {transaction_id} is already reversed")

        try:
            existing_rev = (
                uow.client.table("financial_transactions")
                .select("transaction_id")
                .eq("reversal_of", transaction_id)
                .limit(1)
                .execute()
            )
            if isinstance(getattr(existing_rev, "data", None), list) and existing_rev.data:
                raise ValueError(f"Transaction {transaction_id} is already reversed")
        except ValueError:
            raise
        except Exception:
            pass

        # 2. Fetch original entries
        original_entries = uow.ledger.get_transaction_entries(transaction_id)

        # 3. Create reversing entries
        reversing_entries = []
        for e in original_entries:
            reversing_entries.append(LedgerEntry(
                entry_id=None,
                transaction_id="",
                branch_id=e.branch_id,
                account_code=e.account_code,
                side="Credit" if e.side == "Debit" else "Debit",
                amount=e.amount,
                aggregate_type=e.aggregate_type,
                aggregate_id=e.aggregate_id
            ))

        target_rev_date = reversal_date or date.today()
        if hasattr(target_rev_date, 'date') and callable(target_rev_date.date):
            target_rev_date = target_rev_date.date()
        elif isinstance(target_rev_date, str):
            target_rev_date = date.fromisoformat(target_rev_date[:10])

        import uuid
        rev_evt_id = str(uuid.uuid4())
        rev_event = DomainEvent(
            event_id=rev_evt_id,
            aggregate_id=transaction_id,
            aggregate_type="Ledger",
            event_type="JournalEntryReversed",
            payload={
                "original_transaction_id": transaction_id,
                "branch_id": original_tx.branch_id,
                "date": target_rev_date.isoformat(),
                "narration": narration or f"Offsetting Reversal of {transaction_id}",
            }
        )
        uow.event_store.append(rev_event)

        # 4. Construct reversing transaction header (append-only; original header stays immutable per BR-ACCT-003)
        reversing_tx = FinancialTransaction(
            transaction_id=None,
            event_id=rev_evt_id,
            posting_date=target_rev_date,
            branch_id=original_tx.branch_id,
            officer_id=original_tx.officer_id,
            narration=narration or f"Offsetting Reversal of {transaction_id}",
            reference=original_tx.reference,
            status="Reversed",
            reversal_of=transaction_id,
            currency_code=original_tx.currency_code
        )

        # 5. Insert reversing journal header and entries (no UPDATE on financial_transactions)
        reversal_id = uow.ledger.create_transaction(reversing_tx, reversing_entries)

        # 6. Rebuild Cashbook projection
        uow.cashbook.rebuild_projection(uow, original_tx.branch_id, original_tx.posting_date)
        if original_tx.posting_date != reversing_tx.posting_date:
            uow.cashbook.rebuild_projection(uow, original_tx.branch_id, reversing_tx.posting_date)

        return reversal_id

    @classmethod
    def build_multi_leg_transaction_op(
        cls,
        uow: UnitOfWork,
        event: DomainEvent,
        legs: List[dict],
        narration: Optional[str] = None,
        posting_date: Optional[date] = None,
        branch_id_override: Optional[str] = None,
        officer_id_override: Optional[str] = None,
        reference: Optional[str] = None,
        status: str = "Posted",
    ) -> tuple[str, dict]:
        """
        Builds an atomic multi-leg balanced journal operation (e.g. split repayment
        recovery DR 1000 / CR 1210 + CR 1200, or Fiscal Year-End close).
        Enforces strict exact Decimal SUM(Debit) == SUM(Credit) before emitting.
        """
        import uuid

        if not legs or len(legs) < 2:
            raise ValueError("Multi-leg transaction requires at least two balancing legs.")

        payload = event.payload or {}
        branch_id = branch_id_override or cls._resolve_branch_id(uow, payload.get("branch_id") or payload.get("branch", ""))
        raw_off = officer_id_override if officer_id_override is not None else payload.get("officer_id", payload.get("officer", ""))
        officer_id = cls._resolve_officer_id(uow, raw_off) if raw_off else None

        p_date = posting_date or date.today()
        if not posting_date and payload.get("date"):
            try:
                p_date = date.fromisoformat(str(payload["date"]).split("T")[0][:10])
            except Exception:
                pass
        if isinstance(p_date, datetime):
            p_date = p_date.date()
        elif isinstance(p_date, str):
            p_date = date.fromisoformat(p_date[:10])

        total_dr = Decimal("0.00")
        total_cr = Decimal("0.00")
        entries_data: List[dict] = []

        for leg in legs:
            amt = to_decimal(leg.get("amount"), quantize=True)
            if amt <= Decimal("0.00"):
                continue
            side = str(leg.get("side") or "").strip()
            if side not in ("Debit", "Credit"):
                raise ValueError(f"Invalid ledger entry side '{side}'.")
            acc_code = str(leg.get("account_code") or "").strip()
            if not acc_code:
                raise ValueError("Each multi-leg journal entry requires an account_code.")
            if side == "Debit":
                total_dr += amt
            else:
                total_cr += amt
            entries_data.append({
                "branch_id": leg.get("branch_id") or branch_id,
                "account_code": acc_code,
                "side": side,
                "amount": format_money_str(amt),
                "aggregate_type": leg.get("aggregate_type") or event.aggregate_type,
                "aggregate_id": leg.get("aggregate_id") or event.aggregate_id,
            })

        if len(entries_data) < 2:
            raise ValueError("Multi-leg transaction must contain at least two positive legs.")
        if total_dr != total_cr:
            raise ValueError(f"Unbalanced multi-leg journal entry: DR {total_dr} != CR {total_cr}.")

        tx_id = str(uuid.uuid4())
        tx_data = {
            "transaction_id": tx_id,
            "posting_date": p_date.isoformat(),
            "branch_id": branch_id,
            "officer_id": officer_id,
            "narration": (narration or payload.get("narration") or f"Multi-leg event: {event.event_type}").strip(),
            "reference": reference or payload.get("reference") or event.event_id,
            "status": status,
            "reversal_of": None,
            "currency_code": "NGN",
        }
        if event.event_id:
            tx_data["event_id"] = event.event_id

        op = {
            "type": "post_financial_transaction",
            "table": "financial_transactions",
            "record": {
                "header_payload": tx_data,
                "entries_payload": entries_data,
            },
        }
        return tx_id, op

    @classmethod
    def post_multi_leg_transaction(
        cls,
        uow: UnitOfWork,
        event: DomainEvent,
        legs: List[dict],
        narration: Optional[str] = None,
        posting_date: Optional[date] = None,
        branch_id_override: Optional[str] = None,
        officer_id_override: Optional[str] = None,
        reference: Optional[str] = None,
    ) -> str:
        """Persists event_store + multi-leg balanced journal immediately via atomic_execute_branch_treasury_ops."""
        tx_id, post_op = cls.build_multi_leg_transaction_op(
            uow,
            event,
            legs,
            narration=narration,
            posting_date=posting_date,
            branch_id_override=branch_id_override,
            officer_id_override=officer_id_override,
            reference=reference,
        )
        ops = [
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
        ]
        uow.client.rpc("atomic_execute_branch_treasury_ops", {"p_operations": ops}).execute()
        return tx_id
