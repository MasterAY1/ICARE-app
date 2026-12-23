import uuid
from datetime import datetime, date
from typing import Optional, Any
from database.repositories.unit_of_work import SupabaseUnitOfWork
from domain.entities.repayment import Repayment
from domain.entities.event_store import DomainEvent
from services.posting_engine import FinancialPostingEngine

class RepaymentService:
    @staticmethod
    def post_repayment(
        uow: SupabaseUnitOfWork,
        repayment: Repayment,
        known_exists: Optional[bool] = None,
        preloaded_loan: Optional[dict] = None,
        preloaded_repayments: Optional[list] = None,
        allow_closed_date: bool = False,
        include_extra_fields: bool = True,
        defer_operations: Optional[list] = None,
        extra_operations: Optional[list] = None,
    ) -> Repayment:
        # Check Business Date Freeze & Working Day (BR-DATE-002)
        from services.business_date_service import BusinessDateService
        rep_date = getattr(repayment, 'payment_date', None) or getattr(repayment, 'date', None)
        is_late_authorized = bool(
            getattr(repayment, 'is_late_entry', False)
            or allow_closed_date
        )
        if rep_date and not is_late_authorized:
            is_open, reason = BusinessDateService.is_operational_open(uow, repayment.branch, rep_date)
            if not is_open:
                raise ValueError(f"Operational Restriction: Cannot post repayment. {reason}.")

        operations = []

        # 1. Persist operational data
        exists = False
        if known_exists is not None:
            exists = known_exists
        elif repayment.id:
            try:
                check_res = uow.client.table("repayments").select("id").eq("id", repayment.id).execute()
                if check_res.data:
                    exists = True
            except Exception:
                pass

        if not repayment.id:
            repayment.id = str(uuid.uuid4())
            op_type = "insert"
        elif exists:
            op_type = "update"
        else:
            op_type = "insert"

        # Resolve loan_id BEFORE building the persistence payload so insert validation sees the active loan UUID
        resolved_loan_id = getattr(repayment, 'loan_id', None)
        if not resolved_loan_id or str(resolved_loan_id).strip().lower() in ("", "none", "null") or resolved_loan_id == repayment.client_id:
            resolved_loan_id = uow.repayments._resolve_loan_id(repayment.client_id)
        if resolved_loan_id:
            repayment.loan_id = resolved_loan_id

        rep_record = uow.repayments._prepare_db_data(repayment)
        if "id" in rep_record and not rep_record["id"]:
            del rep_record["id"]
        if op_type == "insert" and "id" not in rep_record:
            rep_record["id"] = repayment.id

        # Fail closed with clear human-readable messaging before queuing atomic_execute_operations
        if op_type == "insert":
            if not rep_record.get("loan_id") or str(rep_record.get("loan_id")).strip().lower() in ("", "none", "null"):
                raise ValueError(
                    "Cannot record this loan repayment because the client does not have an active loan."
                )
            missing_fields = []
            if not rep_record.get("client_id"):
                missing_fields.append("client")
            if ("branch_id" in rep_record and not rep_record.get("branch_id")) or not getattr(repayment, "branch", None):
                missing_fields.append("branch")
            if rep_record.get("amount_paid") is None:
                missing_fields.append("repayment amount")
            if missing_fields:
                raise ValueError(
                    f"Incomplete repayment details: {', '.join(missing_fields)} required before posting."
                )

        operations.append({
            "type": op_type,
            "table": "repayments",
            "record": rep_record
        })
        
        # 2. Audit log
        from database.repositories.audit_repository import resolve_officer_id, is_valid_uuid
        user_id = resolve_officer_id(uow.client, repayment.credit_officer)
        rec_uuid = repayment.id if repayment.id and is_valid_uuid(repayment.id) else None
        operations.append({
            "type": "insert",
            "table": "audit_logs",
            "record": {
                "id": str(uuid.uuid4()),
                "user_id": user_id,
                "action": "Loan Repayment Received",
                "description": f"Role: Credit Officer. Old: None. New: {{'amount': {repayment.amount_paid}}}",
                "table_name": "repayments",
                "record_id": rec_uuid
            }
        })

        def add_event(evt: DomainEvent):
            operations.append({
                "type": "insert",
                "table": "event_store",
                "record": {
                    "event_id": evt.event_id,
                    "aggregate_id": evt.aggregate_id,
                    "aggregate_type": evt.aggregate_type,
                    "event_type": evt.event_type,
                    "version": evt.version,
                    "payload": evt.payload,
                    "metadata": getattr(evt, "metadata", {}) or {},
                    "status": "Completed"
                }
            })
            tx_id, post_op = FinancialPostingEngine.post_event(uow, evt, defer_commit=True)
            operations.append(post_op)

        # 2.5 Keep resolved loan_id reference for downstream event & schedule updates
        resolved_loan_id = repayment.loan_id

        # 3. Create Event & Post (Only for actual loan repayment component)
        if repayment.loan_repayment_amount > 0:
            prod_type = ""
            rep_cycle = ""
            loan_duration = 0
            try:
                l_row = preloaded_loan
                if not isinstance(l_row, dict):
                    loan_id_val = getattr(repayment, "loan_id", None)
                    if loan_id_val and getattr(uow, "client", None):
                        loan_res = uow.client.table("loans").select(
                            "loan_id, product_category, extra_fields, loan_products(name, repayment_cycle, installments)"
                        ).eq("loan_id", loan_id_val).limit(1).execute()
                        if loan_res.data and isinstance(loan_res.data[0], dict):
                            l_row = loan_res.data[0]
                if isinstance(l_row, dict):
                    lp = l_row.get("loan_products") if isinstance(l_row.get("loan_products"), dict) else {}
                    ef = l_row.get("extra_fields") if isinstance(l_row.get("extra_fields"), dict) else {}
                    prod_type = str(lp.get("name") or l_row.get("product_category") or "")
                    rep_cycle = str(lp.get("repayment_cycle") or ef.get("repayment_cycle") or "")
                    loan_duration = int(lp.get("installments") or ef.get("duration") or l_row.get("duration") or 0)
            except Exception:
                pass

            split_legs = []
            cr_1210_amt = 0.0
            cr_1200_amt = float(repayment.loan_repayment_amount)
            try:
                from services.overdue_reclassification_service import OverdueReclassificationService
                b_id_split = FinancialPostingEngine._resolve_branch_id(uow, repayment.branch)
                split_legs, cr_1210_amt, cr_1200_amt = OverdueReclassificationService.compute_split_principal_legs(
                    uow=uow,
                    branch_id=b_id_split,
                    loan_id=repayment.loan_id,
                    principal_amt=repayment.loan_repayment_amount,
                    eval_date=repayment.payment_date or date.today(),
                    debit_account_code="1000",
                    aggregate_type="Repayment",
                    aggregate_id=repayment.id,
                    preloaded_loan=l_row if isinstance(l_row, dict) else None,
                    preloaded_repayments=preloaded_repayments,
                )
            except Exception:
                split_legs = []
                cr_1210_amt = 0.0
                cr_1200_amt = float(repayment.loan_repayment_amount)

            event = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=repayment.id,
                aggregate_type="Repayment",
                event_type="RepaymentReceived",
                payload={
                    "branch": repayment.branch,
                    "officer": repayment.credit_officer,
                    "amount": repayment.loan_repayment_amount,
                    "reference": repayment.id,
                    "loan_id": repayment.loan_id,
                    "product_type": prod_type,
                    "repayment_cycle": rep_cycle,
                    "duration": loan_duration,
                    "overdue_1210_credited": cr_1210_amt,
                    "performing_1200_credited": cr_1200_amt,
                    "date": repayment.payment_date.isoformat() if repayment.payment_date else None,
                    "narration": repayment.note or f"Loan repayment of {repayment.loan_repayment_amount} received."
                }
            )
            if split_legs and cr_1210_amt > 0.0:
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
                        "metadata": getattr(event, "metadata", {}) or {},
                        "status": "Completed"
                    }
                })
                _, post_op = FinancialPostingEngine.build_multi_leg_transaction_op(
                    uow=uow,
                    event=event,
                    legs=split_legs,
                    narration=event.payload["narration"],
                    posting_date=repayment.payment_date or date.today(),
                    reference=repayment.id,
                )
                operations.append(post_op)
            else:
                add_event(event)

        # 4. Process extra fees and input from EOD collection (skipped when CollectionBatchService handles them)
        extra = (repayment.extra_fields or {}) if include_extra_fields else {}
        # Mapping of dict key -> (Event Type, Narration)
        fee_mapping = {
            "App Fee": ("FeeCharged", "Processing / Application Fee"),
            "app_fee": ("FeeCharged", "Processing / Application Fee"),
            "processing_fee_paid": ("FeeCharged", "Processing / Application Fee"),
            "Pass Book Bonus": ("FeeCharged", "Passbook"),
            "passbook_bonus": ("FeeCharged", "Passbook"),
            "pass_book_paid": ("FeeCharged", "Passbook"),
            "Misc Fees": ("FeeCharged", "Misc Fee"),
            "misc_fees": ("FeeCharged", "Misc Fee"),
            "Asset Credit Sales": ("AssetSoldCash", "Asset Credit Sales"),
            "asset_credit_sales": ("AssetSoldCash", "Asset Credit Sales"),
            "Cash and Carry": ("AssetSoldCash", "Cash and Carry"),
            "cash_and_carry": ("AssetSoldCash", "Cash and Carry"),
            "Contingency": ("FeeCharged", "Contingency"),
            "contingency_paid": ("FeeCharged", "Contingency"),
            "Daily 11%": ("FeeCharged", "11% markup"),
            "daily_11_pct": ("FeeCharged", "11% markup"),
            "Daily 20%": ("FeeCharged", "20% markup"),
            "daily_20_pct": ("FeeCharged", "20% markup"),
            "Weekly 11%": ("FeeCharged", "11% weekly"),
            "weekly_11_pct": ("FeeCharged", "11% weekly"),
            "Weekly 20%": ("FeeCharged", "20% weekly"),
            "weekly_20_pct": ("FeeCharged", "20% weekly"),
            "Bank Deposited": ("BankDeposited", "Bank Deposited"),
            "bank_deposited": ("BankDeposited", "Bank Deposited"),
            "Bank Withdrawal": ("BankWithdrawn", "Bank Withdrawn"),
            "bank_withdrawal": ("BankWithdrawn", "Bank Withdrawn"),
            "Product Withdrawal": ("ProductWithdrawn", "Product Withdrawal"),
            "product_withdrawal": ("ProductWithdrawn", "Product Withdrawal"),
            "Credit Form": ("FeeCharged", "Credit Form"),
            "credit_form": ("FeeCharged", "Credit Form"),
            "Credit Form Damage": ("FeeCharged", "Credit Form Damage"),
            "credit_form_damage": ("FeeCharged", "Credit Form Damage"),
            "Bonus": ("FeeCharged", "Bonus"),
            "bonus": ("FeeCharged", "Bonus"),
            "Expenses": ("ExpenseRecorded", "Office Expenses"),
            "expenses": ("ExpenseRecorded", "Office Expenses")
        }

        handled_keys = set()
        for k, (e_type, narr) in fee_mapping.items():
            if k.lower() in handled_keys:
                continue
            amt = extra.get(k)
            if (amt is None or amt == 0) and any(x.lower() == k.lower() for x in extra.keys()):
                matched_k = next(x for x in extra.keys() if x.lower() == k.lower())
                amt = extra.get(matched_k)
            try:
                amt = float(amt) if amt else 0.0
            except (ValueError, TypeError):
                amt = 0.0
            if amt > 0:
                handled_keys.add(k.lower())
                fee_cls = (
                    "PASSBOOK" if "pass" in k.lower() else
                    ("PROCESSING_FEE" if ("app" in k.lower() or "form" in k.lower()) and "damage" not in k.lower() else
                    ("CREDIT_FORM_DAMAGE" if "damage" in k.lower() else
                    ("BONUS" if "bonus" in k.lower() else
                    ("CONTINGENCY" if "contingency" in k.lower() else
                    ("MARKUP_20" if "20" in k.lower() else
                    ("MARKUP_11" if "11" in k.lower() else
                    ("MISC_FEE" if "misc" in k.lower() else "FEE")))))))
                )
                c_name = getattr(repayment, 'client_name', None) or ""
                ev_payload = {
                    "branch": repayment.branch,
                    "officer": repayment.credit_officer,
                    "client_id": repayment.client_id,
                    "client_name": c_name,
                    "client": c_name,
                    "amount": amt,
                    "reference": repayment.id,
                    "loan_id": repayment.loan_id,
                    "date": repayment.payment_date.isoformat() if repayment.payment_date else None,
                    "classification": fee_cls,
                    "narration": f"{narr} from {c_name}" if c_name else narr
                }
                ev = DomainEvent(
                    event_id=str(uuid.uuid4()),
                    aggregate_id=repayment.id,
                    aggregate_type="Repayment",
                    event_type=e_type,
                    payload=ev_payload
                )
                add_event(ev)
                if e_type == "FeeCharged":
                    b_uuid = FinancialPostingEngine._resolve_branch_id(uow, repayment.branch)
                    o_uuid = FinancialPostingEngine._resolve_officer_id(uow, repayment.credit_officer)
                    operations.append({
                        "type": "insert",
                        "table": "fees",
                        "record": {
                            "id": str(uuid.uuid4()),
                            "posting_date": repayment.payment_date.isoformat() if repayment.payment_date else date.today().isoformat(),
                            "client_id": repayment.client_id if is_valid_uuid(repayment.client_id) else None,
                            "branch_id": b_uuid,
                            "officer_id": o_uuid,
                            "fee_type": fee_cls,
                            "amount": amt,
                            "reference": repayment.id,
                            "remarks": ev_payload["narration"]
                        }
                    })

        # Check for loan full payment completion and transition client lifecycle status atomically (BR-CLI-003.3 & BR-CLI-005)
        try:
            if repayment.client_id and repayment.loan_id:
                from services.client_status_service import ClientStatusService
                cur_rep_amt = float(repayment.loan_repayment_amount or repayment.amount_paid or 0.0)
                ClientStatusService.on_loan_repayment_check(
                    uow,
                    repayment.client_id,
                    repayment.loan_id,
                    defer_operations=operations,
                    preloaded_loan=preloaded_loan,
                    preloaded_repayments=preloaded_repayments,
                    current_repayment_amount=cur_rep_amt,
                    current_repayment_id=getattr(repayment, 'id', None)
                )
        except Exception as ex:
            print(f"[REPAYMENT TRACE] Client status lifecycle check failed: {ex}")

        # Check and record Full Payoff and Excess Payment atomically (BR-DASH-005, BR-DASH-007)
        try:
            if repayment.loan_id and repayment.loan_repayment_amount > 0:
                RepaymentService._record_payoff_and_excess_if_applicable(
                    uow,
                    repayment,
                    preloaded_loan=preloaded_loan,
                    preloaded_repayments=preloaded_repayments,
                    defer_operations=operations
                )
        except Exception as ex_pe:
            print(f"[REPAYMENT TRACE] Payoff/excess recording failed: {ex_pe}")

        # Check and record Overdue Recovery atomically (BR-DASH-004, BR-DASH-005, Invariants 8 & 9)
        try:
            if repayment.loan_id and repayment.loan_repayment_amount > 0:
                RepaymentService._record_overdue_recovery_if_applicable(
                    uow,
                    repayment,
                    preloaded_loan=preloaded_loan,
                    preloaded_repayments=preloaded_repayments,
                    defer_operations=operations
                )
        except Exception as ex_or:
            print(f"[REPAYMENT TRACE] Overdue recovery recording failed: {ex_or}")

        if extra_operations:
            operations.extend(extra_operations)

        if defer_operations is not None:
            defer_operations.extend(operations)
            return repayment

        # Execute all accumulated operations atomically
        uow.client.rpc("atomic_execute_operations", {"p_operations": operations}).execute()

        # Rebuild projection (only if not deferred during batch execution)
        if not getattr(FinancialPostingEngine, 'defer_projections', False):
            try:
                b_id = uow.repayments._resolve_branch_id(repayment.branch)
                o_id = uow.repayments._resolve_officer_id(repayment.credit_officer)
                from datetime import date
                p_rebuild_date = repayment.payment_date if repayment.payment_date else date.today()
                uow.cashbook.rebuild_projection(b_id, p_rebuild_date, officer_id=o_id)
            except Exception as ex:
                print(f"[REPAYMENT TRACE] Cashbook rebuild failed: {ex}")
        else:
            print(f"[REPAYMENT TRACE] Cashbook projection rebuild deferred for batch execution.")

        return repayment

    @staticmethod
    def reverse_repayment(uow: SupabaseUnitOfWork, original_repayment_id: str, reason: str, reversed_by: str, reversal_date: Optional[Any] = None):
        """
        Executes a compensating negative repayment to reverse an error (BR-ERR-002).
        """
        # Fetch the original repayment
        res = uow.client.table("repayments").select("*").eq("id", original_repayment_id).execute()
        if not res.data:
            raise ValueError(f"Repayment {original_repayment_id} not found.")
        orig = res.data[0]
        operations = []

        orig_amount = float(orig.get("amount_paid") or 0.0)

        # Guard: Cannot reverse a transaction with zero or negative amount, an existing reversal, or a Savings-to-Loan Offset
        if orig_amount <= 0:
            raise ValueError(f"Cannot reverse repayment {original_repayment_id}: amount must be positive and cannot be an existing reversal.")

        orig_status_up = str(orig.get("payment_status") or "").upper()
        orig_note_up = str(orig.get("note") or "").upper()
        if "LOAN_OFFSET" in orig_status_up or "LOAN_OFFSET" in orig_note_up or "LOAN OFFSET" in orig_note_up or "SAVINGS OFFSET" in orig_note_up:
            raise ValueError(
                f"Cannot cash-reverse repayment {original_repayment_id}: this entry was settled via Savings-to-Loan Offset."
            )

        # Guard: Prevent duplicate reversals (paginated + loan-scoped in Python)
        from database.query_utils import fetch_all_paginated
        negs = fetch_all_paginated(uow.client.table("repayments").select("id, note, loan_id").lt("amount_paid", 0))
        orig_lid = orig.get("loan_id")
        existing_rev = [
            r for r in negs
            if (not orig_lid or not r.get("loan_id") or r.get("loan_id") == orig_lid)
            and (
                str(original_repayment_id) in str(r.get("note") or "")
                or f"REV-{original_repayment_id}" == str(r.get("idempotency_key") or "")
            )
        ]
        if existing_rev:
            raise ValueError(f"Repayment {original_repayment_id} has already been reversed by record #{existing_rev[0]['id'][:8]}.")

        # 1. Operational data: Compensating negative record
        from services.business_date_service import BusinessDateService
        now_wat = BusinessDateService.get_nigeria_now()
        today_wat = now_wat.date()

        new_id = str(uuid.uuid4())
        comp_record = orig.copy()
        for rel_key in ("branches", "app_users", "clients", "loans", "groups"):
            comp_record.pop(rel_key, None)

        comp_record["id"] = new_id
        comp_record["idempotency_key"] = f"REV-{original_repayment_id}"
        comp_record["amount_paid"] = -abs(orig_amount)
        comp_record["expected_amount"] = 0.0
        comp_record["overdue_amount"] = 0.0
        comp_record["payment_status"] = "REVERSED"

        if comp_record.get("savings_amount"):
            comp_record["savings_amount"] = -abs(float(comp_record["savings_amount"]))
        if comp_record.get("withdrawal_amount"):
            comp_record["withdrawal_amount"] = -abs(float(comp_record["withdrawal_amount"]))

        comp_record["note"] = f"REVERSAL of {original_repayment_id}. Reason: {reason}"
        comp_record["created_at"] = now_wat.isoformat()

        if reversal_date:
            rev_dt = reversal_date
        else:
            rev_dt = now_wat
            orig_raw_date = orig.get("payment_date") or orig.get("date")
            if orig_raw_date:
                try:
                    orig_date = date.fromisoformat(str(orig_raw_date)[:10])
                    # When reversing an erroneously future-dated unclosed entry, post reversal on the same future date so it nets cleanly
                    if orig_date > today_wat and not BusinessDateService.is_date_closed(uow, orig.get("branch_id"), orig_date):
                        rev_dt = orig.get("date") or orig_date.isoformat()
                except Exception:
                    pass

        rev_dt_str = rev_dt.isoformat() if hasattr(rev_dt, 'isoformat') else str(rev_dt)
        if "payment_date" in comp_record:
            comp_record["payment_date"] = rev_dt_str[:10]
        if "date" in comp_record:
            comp_record["date"] = rev_dt_str
        
        operations.append({
            "type": "insert",
            "table": "repayments",
            "record": comp_record
        })

        # 2. Reversal Domain Event
        # Ensure we pass POSITIVE amount to posting engine because the Rule swaps Debits/Credits
        product_type = ""
        if orig.get("loan_id"):
            try:
                l_res = uow.client.table("loans").select("product_id, loan_products(name)").eq("loan_id", orig.get("loan_id")).execute()
                if l_res.data and l_res.data[0].get("loan_products"):
                    product_type = l_res.data[0]["loan_products"].get("name", "")
            except Exception:
                pass

        orig_1210_cr = 0.0
        orig_1200_cr = 0.0
        try:
            r_ft = (
                uow.client.table("financial_transactions")
                .select("transaction_id, financial_ledger_entries(account_code, side, amount)")
                .eq("reference", str(original_repayment_id))
                .limit(1)
                .execute()
            )
            if r_ft.data and isinstance(r_ft.data[0], dict):
                for leg in (r_ft.data[0].get("financial_ledger_entries") or []):
                    if str(leg.get("side") or "").strip().lower() == "credit":
                        if str(leg.get("account_code") or "") == "1210":
                            orig_1210_cr += float(leg.get("amount") or 0.0)
                        elif str(leg.get("account_code") or "") == "1200":
                            orig_1200_cr += float(leg.get("amount") or 0.0)
        except Exception:
            orig_1210_cr = 0.0
            orig_1200_cr = 0.0

        event_payload = {
            "branch": orig.get("branch_id"),
            "officer": orig.get("officer_id"),
            "amount": abs(orig_amount),
            "reference": new_id,
            "loan_id": orig.get("loan_id"),
            "product_type": product_type,
            "overdue_1210_reversed": round(orig_1210_cr, 2),
            "performing_1200_reversed": round(orig_1200_cr, 2),
            "narration": f"Reversal of repayment {original_repayment_id}",
            "date": rev_dt_str
        }
        
        ev = DomainEvent(
            event_id=str(uuid.uuid4()),
            aggregate_id=new_id,
            aggregate_type="Repayment",
            event_type="RepaymentReversed",
            payload=event_payload
        )

        operations.append({
            "type": "insert",
            "table": "event_store",
            "record": {
                "event_id": ev.event_id,
                "aggregate_id": ev.aggregate_id,
                "aggregate_type": ev.aggregate_type,
                "event_type": ev.event_type,
                "version": ev.version,
                "payload": ev.payload,
                "status": "Completed"
            }
        })

        if orig_1210_cr > 0.005:
            rev_1210 = round(min(orig_1210_cr, abs(orig_amount)), 2)
            rev_1200 = round(abs(orig_amount) - rev_1210, 2)
            rev_legs = [
                {"account_code": "1210", "side": "Debit", "amount": rev_1210, "aggregate_type": "Repayment", "aggregate_id": new_id},
                {"account_code": "1000", "side": "Credit", "amount": round(abs(orig_amount), 2), "aggregate_type": "Repayment", "aggregate_id": new_id},
            ]
            if rev_1200 > 0.005:
                rev_legs.insert(1, {"account_code": "1200", "side": "Debit", "amount": rev_1200, "aggregate_type": "Repayment", "aggregate_id": new_id})
            tx_id, post_op = FinancialPostingEngine.build_multi_leg_transaction_op(
                uow=uow,
                event=ev,
                legs=rev_legs,
                narration=event_payload["narration"],
                posting_date=date.fromisoformat(rev_dt_str[:10]),
                reference=new_id,
            )
        else:
            tx_id, post_op = FinancialPostingEngine.post_event(uow, ev, defer_commit=True)
        operations.append(post_op)

        # 2.5 Revert schedule installment(s) atomically inside operations
        target_loan_id = orig.get("loan_id")
        if target_loan_id and orig_amount > 0:
            try:
                from services.schedule_service import ScheduleService
                try:
                    ScheduleService.reverse_repayment_schedule(uow, target_loan_id, orig_amount, defer_operations=operations)
                except TypeError:
                    ScheduleService.reverse_repayment_schedule(uow, target_loan_id, orig_amount)
            except Exception as ex_sched:
                print(f"[REPAYMENT REVERSAL] Schedule reversal failed: {ex_sched}")

        # 2.6 If reversing this repayment reopens a Completed loan, revert loans.status & clients.status atomically
        if target_loan_id and orig_amount > 0:
            try:
                l_chk = uow.client.table("loans").select("loan_id, client_id, status, active_credit, total_due, loan_amount").eq("loan_id", target_loan_id).limit(1).execute()
                if isinstance(l_chk.data, list) and l_chk.data and isinstance(l_chk.data[0], dict):
                    l_row = l_chk.data[0]
                    if str(l_row.get("status") or "").strip().lower() == "completed":
                        act_cred = float(l_row.get("active_credit") or l_row.get("loan_amount") or 0.0)
                        tot_due_base = float(l_row.get("total_due") if l_row.get("total_due") is not None else act_cred)
                        r_chk = uow.client.table("repayments").select("id, amount_paid").eq("loan_id", target_loan_id).execute()
                        all_r = r_chk.data if isinstance(r_chk.data, list) else []
                        net_before = sum(float(r.get("amount_paid") or 0.0) for r in all_r if isinstance(r, dict))
                        net_after = max(0.0, net_before - abs(orig_amount))
                        if tot_due_base > 0 and net_after < (tot_due_base - 0.01):
                            operations.append({
                                "type": "update",
                                "table": "loans",
                                "record": {"status": "Active"},
                                "match": {"loan_id": target_loan_id}
                            })
                            c_uuid = l_row.get("client_id") or orig.get("client_id")
                            if c_uuid:
                                from services.client_status_service import ClientStatusService
                                ClientStatusService.transition_status(
                                    uow=uow,
                                    client_id=str(c_uuid),
                                    new_status_name="On Loan",
                                    reason=f"Repayment reversal #{str(original_repayment_id)[:8]} reopened loan balance",
                                    trigger_type="SYSTEM",
                                    trigger_reference=str(original_repayment_id),
                                    defer_operations=operations
                                )
            except Exception as ex_rev_stat:
                print(f"[REPAYMENT REVERSAL] Loan/client status revert check note: {ex_rev_stat}")

        # Atomically clean up derived payoff/excess and overdue recovery records inside transaction
        operations.append({
            "type": "delete",
            "table": "loan_payoff_excess_records",
            "match": {"repayment_id": str(original_repayment_id)},
        })
        operations.append({
            "type": "delete",
            "table": "loan_overdue_recovery_records",
            "match": {"repayment_id": str(original_repayment_id)},
        })

        # 3. Execute all accumulated operations atomically
        uow.client.rpc("atomic_execute_operations", {"p_operations": operations}).execute()

        # Refresh or delete collection_performance for (client_id, loan_id, cp_date) outside RPC
        if orig.get("client_id") and orig.get("loan_id") and (orig.get("payment_date") or orig.get("date")):
            try:
                cp_date = str(orig.get("payment_date") or orig.get("date"))[:10]
                res_day = (
                    uow.client.table("repayments")
                    .select("amount_paid, expected_amount")
                    .eq("loan_id", str(orig["loan_id"]))
                    .gte("date", f"{cp_date} 00:00:00")
                    .lte("date", f"{cp_date} 23:59:59")
                    .execute()
                )
                day_rows = getattr(res_day, "data", None)
                if isinstance(day_rows, list):
                    net_day = sum(float(r.get("amount_paid") or 0.0) for r in day_rows)
                    if net_day <= 0.0:
                        uow.client.table("collection_performance").delete().eq(
                            "client_id", str(orig["client_id"])
                        ).eq("loan_id", str(orig["loan_id"])).eq("meeting_date", cp_date).execute()
                    elif hasattr(uow, "collection_performance") and orig.get("officer_id"):
                        exp_v = float(orig.get("expected_amount") or net_day)
                        uow.collection_performance.record_performance(
                            client_id=str(orig["client_id"]),
                            loan_id=str(orig["loan_id"]),
                            officer_id=str(orig["officer_id"]),
                            meeting_date=date.fromisoformat(cp_date),
                            expected_amount=exp_v,
                            amount_paid=net_day,
                            remarks="Updated after partial reversal",
                        )
            except Exception as ex_cp:
                print(f"[REPAYMENT REVERSAL] Cleanup collection_performance notice: {ex_cp}")

        # Idempotent repo cleanup (preserves UoW repository abstraction & mock unit test contracts)
        try:
            if hasattr(uow, 'payoff_excess'):
                uow.payoff_excess.delete_by_repayment_id(original_repayment_id)
        except Exception as ex_del:
            print(f"[REPAYMENT REVERSAL] Cleanup payoff/excess record failed: {ex_del}")

        try:
            if hasattr(uow, 'overdue_recoveries'):
                uow.overdue_recoveries.delete_by_repayment_id(original_repayment_id)
        except Exception as ex_or_del:
            print(f"[REPAYMENT REVERSAL] Cleanup overdue recovery record failed: {ex_or_del}")

        # 4. Rebuild projection
        try:
            branch_val = orig.get("branch_id")
            officer_val = orig.get("officer_id")
            rebuild_date = rev_dt.date() if hasattr(rev_dt, 'date') and callable(rev_dt.date) else (date.fromisoformat(str(rev_dt)[:10]) if rev_dt else today_wat)
            uow.cashbook.rebuild_projection(branch_val, rebuild_date, officer_id=officer_val)

            orig_raw_date = orig.get("payment_date") or orig.get("date")
            if orig_raw_date:
                orig_date = date.fromisoformat(str(orig_raw_date)[:10])
                if orig_date != rebuild_date:
                    uow.cashbook.rebuild_projection(branch_val, orig_date, officer_id=officer_val)
        except Exception as ex:
            print(f"Deferred cashbook rebuild failed during reversal: {ex}")

    @staticmethod
    def classify_repayment(
        amount_paid: float,
        total_due_today: float,
        current_installment: float = 0.0,
        has_overdue: bool = False
    ) -> dict:
        """
        Authoritative classification of loan repayment per BR-DASH-007.
        Distinguishes between:
        - NOT_PAID: ₦0 collection
        - PAID: Exactly meets total_due_today (or base installment when on-schedule)
        - PART_PAID: Amount > 0 but less than total_due_today
        - EXCESS: Amount > total_due_today (surplus cash goes to principal prepayment)
        """
        amt = float(amount_paid or 0.0)
        due = float(total_due_today or 0.0)

        if amt <= 0.0:
            return {
                "status": "NOT_PAID",
                "status_badge": "NOT PAID",
                "overdue_shortfall": due,
                "true_excess": 0.0,
                "arrears_recovered": 0.0,
                "is_arrears_cleared": False
            }

        if due <= 0.0:
            # If nothing was currently due (e.g. advance prepayment)
            return {
                "status": "EXCESS",
                "status_badge": "EXCESS",
                "overdue_shortfall": 0.0,
                "true_excess": amt,
                "arrears_recovered": 0.0,
                "is_arrears_cleared": False
            }

        diff = amt - due
        if abs(diff) < 0.01:
            badge = "PAID (ARREARS CLEARED)" if has_overdue else "PAID"
            return {
                "status": "PAID",
                "status_badge": badge,
                "overdue_shortfall": 0.0,
                "true_excess": 0.0,
                "arrears_recovered": max(0.0, due - current_installment) if has_overdue else 0.0,
                "is_arrears_cleared": has_overdue
            }
        elif diff > 0.01:
            return {
                "status": "EXCESS",
                "status_badge": "EXCESS",
                "overdue_shortfall": 0.0,
                "true_excess": round(diff, 2),
                "arrears_recovered": max(0.0, due - current_installment) if has_overdue else 0.0,
                "is_arrears_cleared": has_overdue
            }
        else: # amt < due
            return {
                "status": "PART_PAID",
                "status_badge": "PART PAID",
                "overdue_shortfall": round(due - amt, 2),
                "true_excess": 0.0,
                "arrears_recovered": min(amt, max(0.0, due - current_installment)) if has_overdue else 0.0,
                "is_arrears_cleared": False
            }

    @classmethod
    def _record_payoff_and_excess_if_applicable(
        cls,
        uow: SupabaseUnitOfWork,
        repayment: Repayment,
        preloaded_loan: Optional[dict] = None,
        preloaded_repayments: Optional[list] = None,
        defer_operations: Optional[list] = None
    ):
        """
        Detects if a repayment triggered a Full Loan Payoff (remaining balance reaches ₦0)
        and/or an Excess Payment (amount_paid > expected_installment), and persists
        the authoritative record in public.loan_payoff_excess_records (BR-DASH-005).
        """
        from domain.entities.payoff_excess_record import LoanPayoffExcessRecord
        from services.posting_engine import FinancialPostingEngine

        if preloaded_loan:
            loan = preloaded_loan
        else:
            l_res = uow.client.table("loans").select("loan_id, client_id, active_credit, total_due, loan_amount, loan_repay, branch_id, officer_id, status").eq("loan_id", repayment.loan_id).execute()
            if not l_res.data:
                return
            loan = l_res.data[0]

        act_cred = float(loan.get("active_credit") or loan.get("loan_amount") or 0.0)
        tot_due_base = float(loan.get("total_due") if loan.get("total_due") is not None else act_cred)
        loan_repay = float(loan.get("loan_repay") or 0.0)
        exp_inst = float(getattr(repayment, 'expected_amount', 0.0) or 0.0)
        if exp_inst <= 0:
            exp_inst = loan_repay

        # Query all repayments for this loan to determine lifetime total paid
        if preloaded_repayments is not None:
            all_reps = preloaded_repayments
        else:
            rep_res = uow.client.table("repayments").select("id, amount_paid").eq("loan_id", repayment.loan_id).execute()
            all_reps = rep_res.data or []

        paid_amt = float(repayment.loan_repayment_amount or repayment.amount_paid or 0.0)
        rep_id = getattr(repayment, 'id', None)
        has_current = any(str(r.get("id")) == str(rep_id) for r in all_reps if r.get("id")) and rep_id is not None

        if has_current:
            tot_paid_all = sum(float(r.get("amount_paid") or 0.0) for r in all_reps)
            prior_paid = max(0.0, tot_paid_all - paid_amt)
        else:
            prior_paid = sum(float(r.get("amount_paid") or 0.0) for r in all_reps)
            tot_paid_all = prior_paid + paid_amt
            tot_paid_all = prior_paid + paid_amt

        rem_before = max(0.0, tot_due_base - prior_paid)
        rem_after = max(0.0, tot_due_base - tot_paid_all)

        rep_date = repayment.payment_date if repayment.payment_date else date.today()
        if hasattr(rep_date, 'date') and callable(rep_date.date):
            rep_date = rep_date.date()
        elif isinstance(rep_date, str):
            rep_date = date.fromisoformat(rep_date[:10])

        is_payoff = (rem_after <= 0.0 and rem_before > 0.0 and act_cred > 0)
        # BR-DASH-005: When NOT paying off the loan, overdue recovery catch-up is NOT excess payment.
        # True excess only exists on amount strictly above overdue_arrears + current_installment due.
        excess_baseline = exp_inst
        if not is_payoff and paid_amt > 0:
            try:
                from services.schedule_service import ScheduleService
                due_info = ScheduleService.calculate_total_due(
                    uow=uow,
                    loan_id=repayment.loan_id,
                    evaluation_date=rep_date,
                    client_id=repayment.client_id,
                    loan_data=loan,
                    total_paid_sch=prior_paid,
                )
                ovd_b = float(due_info.get("overdue_arrears") or 0.0)
                cur_b = float(due_info.get("current_installment") or 0.0)
                td_b = float(due_info.get("total_due_today") or 0.0)
                if ovd_b > 0.0:
                    excess_baseline = max(exp_inst, ovd_b + cur_b, td_b)
            except Exception:
                pass

        is_excess = (excess_baseline > 0 and paid_amt > excess_baseline)

        if not is_payoff and not is_excess:
            return

        # Resolve client UUID
        c_id = loan.get("client_id") or repayment.client_id
        try:
            import uuid
            uuid.UUID(str(c_id))
        except Exception:
            c_res = uow.client.table("clients").select("client_id").eq("client_code", str(c_id)).execute()
            if c_res.data:
                c_id = c_res.data[0]["client_id"]

        b_id = loan.get("branch_id")
        if not b_id and repayment.branch:
            try:
                b_id = FinancialPostingEngine._resolve_branch_id(uow, repayment.branch)
            except Exception:
                pass

        o_id = loan.get("officer_id")
        if not o_id and repayment.credit_officer:
            try:
                o_id = FinancialPostingEngine._resolve_officer_id(uow, repayment.credit_officer)
            except Exception:
                pass

        if is_payoff and is_excess:
            rec_type = "FULL_PAYOFF_AND_EXCESS"
            active_settled = act_cred
            excess_amt = round(paid_amt - exp_inst, 2)
        elif is_payoff:
            rec_type = "FULL_PAYOFF"
            active_settled = act_cred
            excess_amt = 0.0
        else:
            rec_type = "EXCESS_PAYMENT"
            active_settled = 0.0
            excess_amt = round(paid_amt - excess_baseline, 2)

        rec = LoanPayoffExcessRecord(
            repayment_id=repayment.id,
            loan_id=repayment.loan_id,
            client_id=str(c_id),
            officer_id=o_id,
            branch_id=b_id,
            date=rep_date,
            record_type=rec_type,
            amount_paid=paid_amt,
            expected_installment=exp_inst,
            active_credit_settled=active_settled,
            excess_amount=excess_amt,
            remaining_balance_before=round(rem_before, 2),
            remaining_balance_after=round(rem_after, 2),
            notes=repayment.note or f"Automatic payoff/excess record ({rec_type})"
        )

        payoff_payload = {
            "id": rec.id,
            "repayment_id": rec.repayment_id,
            "loan_id": rec.loan_id,
            "client_id": rec.client_id,
            "officer_id": rec.officer_id,
            "branch_id": rec.branch_id,
            "date": rep_date.isoformat(),
            "record_type": rec_type,
            "amount_paid": paid_amt,
            "expected_installment": exp_inst,
            "active_credit_settled": active_settled,
            "excess_amount": excess_amt,
            "remaining_balance_before": round(rem_before, 2),
            "remaining_balance_after": round(rem_after, 2),
            "notes": rec.notes
        }
        if defer_operations is not None:
            defer_operations.append({
                "type": "insert",
                "table": "loan_payoff_excess_records",
                "record": payoff_payload
            })
        elif hasattr(uow, 'payoff_excess'):
            uow.payoff_excess.record_event(rec)
        else:
            uow.client.table("loan_payoff_excess_records").insert(payoff_payload).execute()

    @classmethod
    def _record_overdue_recovery_if_applicable(
        cls,
        uow: SupabaseUnitOfWork,
        repayment: Repayment,
        preloaded_loan: Optional[dict] = None,
        preloaded_repayments: Optional[list] = None,
        defer_operations: Optional[list] = None
    ):
        """
        Detects if a repayment recovered overdue arrears (overdue_before > 0 and amount_paid > 0),
        persisting the authoritative record in public.loan_overdue_recovery_records (BR-DASH-004, BR-DASH-005, Invariants 8 & 9)
        and emitting an OverdueRecovered domain event into the event store.
        """
        from domain.entities.overdue_recovery_record import LoanOverdueRecoveryRecord
        from services.schedule_service import ScheduleService
        from services.posting_engine import FinancialPostingEngine

        paid_amt = float(repayment.loan_repayment_amount or repayment.amount_paid or 0.0)
        if paid_amt <= 0 or not repayment.loan_id:
            return

        if preloaded_loan:
            loan = preloaded_loan
        else:
            l_res = uow.client.table("loans").select(
                "loan_id, client_id, active_credit, total_due, loan_amount, loan_repay, branch_id, officer_id, status, start_date, extra_fields, loan_products(name, repayment_cycle, installments)"
            ).eq("loan_id", repayment.loan_id).execute()
            if not l_res.data:
                return
            loan = l_res.data[0]

        # Query all repayments for this loan to determine lifetime total paid prior to this repayment
        if preloaded_repayments is not None:
            all_reps = preloaded_repayments
        else:
            rep_res = uow.client.table("repayments").select("id, amount_paid").eq("loan_id", repayment.loan_id).execute()
            all_reps = rep_res.data or []

        rep_id = getattr(repayment, 'id', None)
        has_current = any(str(r.get("id")) == str(rep_id) for r in all_reps if r.get("id")) and rep_id is not None

        if has_current:
            tot_paid_all = sum(float(r.get("amount_paid") or 0.0) for r in all_reps)
            prior_paid = max(0.0, tot_paid_all - paid_amt)
        else:
            prior_paid = sum(float(r.get("amount_paid") or 0.0) for r in all_reps)
            tot_paid_all = prior_paid + paid_amt

        rep_date = repayment.payment_date if repayment.payment_date else date.today()
        if hasattr(rep_date, 'date') and callable(rep_date.date):
            rep_date = rep_date.date()
        elif isinstance(rep_date, str):
            rep_date = date.fromisoformat(rep_date[:10])

        # Evaluate due breakdown immediately prior to this repayment
        due_info_before = ScheduleService.calculate_total_due(
            uow,
            loan_id=repayment.loan_id,
            evaluation_date=rep_date,
            loan_data=loan,
            total_paid_sch=prior_paid
        )
        overdue_before = float(due_info_before.get("overdue_arrears") or 0.0)

        if overdue_before <= 0.0:
            return

        recovered_amt = round(min(overdue_before, paid_amt), 2)
        # Guard DB constraint CHECK (recovered_amount > 0)
        if recovered_amt < 0.01:
            return

        overdue_after = round(max(0.0, overdue_before - recovered_amt), 2)
        rec_type = "FULL_RECOVERY" if overdue_after <= 0.0 else "PARTIAL_RECOVERY"
        tot_due_base = float(loan.get("total_due") if loan.get("total_due") is not None else (loan.get("active_credit") or loan.get("loan_amount") or 0.0))
        rem_after_rec = max(0.0, tot_due_base - tot_paid_all)

        # Resolve client UUID
        c_id = loan.get("client_id") or repayment.client_id
        try:
            import uuid
            uuid.UUID(str(c_id))
        except Exception:
            c_res = uow.client.table("clients").select("client_id").eq("client_code", str(c_id)).execute()
            if c_res.data:
                c_id = c_res.data[0]["client_id"]

        b_id = loan.get("branch_id")
        if not b_id and repayment.branch:
            try:
                b_id = FinancialPostingEngine._resolve_branch_id(uow, repayment.branch)
            except Exception:
                pass

        o_id = loan.get("officer_id")
        if not o_id and repayment.credit_officer:
            try:
                o_id = FinancialPostingEngine._resolve_officer_id(uow, repayment.credit_officer)
            except Exception:
                pass

        note_val = repayment.note or f"Automatic overdue recovery ({rec_type}: ₦{recovered_amt:,.2f} recovered)"

        rec = LoanOverdueRecoveryRecord(
            repayment_id=repayment.id,
            loan_id=repayment.loan_id,
            client_id=str(c_id),
            officer_id=o_id,
            branch_id=b_id,
            recovery_date=rep_date,
            recovery_timestamp=datetime.now(),
            recovered_amount=round(recovered_amt, 2),
            overdue_before=round(overdue_before, 2),
            overdue_after=round(overdue_after, 2),
            total_repayment_amount=round(paid_amt, 2),
            recovery_type=rec_type,
            notes=note_val
        )

        rec_payload = {
            "id": rec.id,
            "repayment_id": rec.repayment_id,
            "loan_id": rec.loan_id,
            "client_id": rec.client_id,
            "officer_id": rec.officer_id,
            "branch_id": rec.branch_id,
            "recovery_date": rep_date.isoformat(),
            "recovery_timestamp": rec.recovery_timestamp.isoformat(),
            "recovered_amount": round(recovered_amt, 2),
            "overdue_before": round(overdue_before, 2),
            "overdue_after": round(overdue_after, 2),
            "total_repayment_amount": round(paid_amt, 2),
            "recovery_type": rec_type,
            "notes": rec.notes
        }
        if defer_operations is not None:
            defer_operations.append({
                "type": "insert",
                "table": "loan_overdue_recovery_records",
                "record": rec_payload
            })
        elif hasattr(uow, 'overdue_recoveries'):
            uow.overdue_recoveries.record_event(rec)
        else:
            uow.client.table("loan_overdue_recovery_records").insert(rec_payload).execute()

        # Auto-restore Defaulter -> Active / On Loan when all overdue arrears reach ₦0 while balance > ₦0
        if overdue_after <= 0.0 and rem_after_rec > 0.0:
            try:
                from services.client_status_service import ClientStatusService
                ClientStatusService.on_loan_arrears_cleared_check(
                    uow=uow,
                    client_id=str(c_id),
                    loan_id=repayment.loan_id,
                    overdue_after=overdue_after,
                    remaining_balance_after=rem_after_rec,
                    current_loan_status=loan.get("status"),
                    defer_operations=defer_operations,
                )
            except Exception:
                pass

        # Emit OverdueRecovered domain event
        try:
            ev = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=repayment.loan_id,
                aggregate_type="Loan",
                event_type="OverdueRecovered",
                payload={
                    "repayment_id": repayment.id,
                    "loan_id": repayment.loan_id,
                    "client_id": str(c_id),
                    "recovered_amount": round(recovered_amt, 2),
                    "overdue_before": round(overdue_before, 2),
                    "overdue_after": round(overdue_after, 2),
                    "total_repayment_amount": round(paid_amt, 2),
                    "recovery_type": rec_type,
                    "date": rep_date.isoformat(),
                    "officer": repayment.credit_officer,
                    "branch": repayment.branch,
                    "narration": f"Overdue arrears recovery of ₦{recovered_amt:,.2f} recorded for loan {repayment.loan_id}"
                }
            )
            ev_record = {
                "event_id": ev.event_id,
                "aggregate_id": ev.aggregate_id,
                "aggregate_type": ev.aggregate_type,
                "event_type": ev.event_type,
                "version": 1,
                "payload": ev.payload,
                "status": "Completed"
            }
            if defer_operations is not None:
                defer_operations.append({
                    "type": "insert",
                    "table": "event_store",
                    "record": ev_record
                })
            else:
                uow.client.table("event_store").insert(ev_record).execute()
        except Exception as ex_ev:
            print(f"[REPAYMENT TRACE] Emitting OverdueRecovered event failed: {ex_ev}")

