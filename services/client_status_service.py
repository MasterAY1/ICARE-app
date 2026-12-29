"""
ClientStatusService — BR-CLI-001 through BR-CLI-009
Authoritative engine for client lifecycle status management, automatic system transitions,
manual CO status control, and immutable audit history.
"""
from typing import Dict, Any, List, Optional
from datetime import datetime
import uuid

from interfaces.unit_of_work import UnitOfWork


class ClientStatusService:
    _status_cache: Dict[str, Dict[str, Any]] = {}
    _status_by_id_cache: Dict[str, Dict[str, Any]] = {}
    ALLOWED_MANUAL_TARGETS = {"Inactive (Savings Only)", "Closed", "Suspended", "Registered"}

    @classmethod
    def validate_manual_transition(cls, current_status: Optional[str], target_status: str) -> Optional[str]:
        """Enforces BR-CLI-004 manual status transition constraints."""
        if target_status not in cls.ALLOWED_MANUAL_TARGETS:
            return (
                f"Status '{target_status}' cannot be set manually. "
                "Manual transitions only permit Inactive (Savings Only), Closed, Suspended, or Dormant -> Registered."
            )
        curr_clean = str(current_status or "").strip()
        if target_status == "Registered" and curr_clean != "Dormant":
            return (
                f"Transition to 'Registered' is only permitted from 'Dormant' status "
                f"(current status: '{curr_clean or 'Unknown'}')."
            )
        return None

    @classmethod
    def get_all_statuses(cls, uow: UnitOfWork, force_refresh: bool = False) -> List[Dict[str, Any]]:
        """
        Fetches all predefined client statuses from client_statuses reference table.
        """
        if not cls._status_cache or force_refresh:
            try:
                res = uow.client.table("client_statuses").select("*").order("sort_order").execute()
                statuses = res.data or []
                cls._status_cache = {s["name"]: s for s in statuses}
                cls._status_by_id_cache = {str(s["status_id"]): s for s in statuses}
            except Exception as ex:
                print(f"[ClientStatusService] Failed to load statuses: {ex}")
                return list(cls._status_cache.values())
        return list(cls._status_cache.values())

    @classmethod
    def resolve_status_id(cls, uow: UnitOfWork, status_name: str) -> Optional[str]:
        """
        Resolves a status name to its UUID status_id.
        """
        cls.get_all_statuses(uow)
        s = cls._status_cache.get(status_name)
        return s["status_id"] if s else None

    @classmethod
    def resolve_status_name(cls, uow: UnitOfWork, status_id: str) -> str:
        """
        Resolves a status_id to its human-readable name.
        """
        cls.get_all_statuses(uow)
        s = cls._status_by_id_cache.get(str(status_id))
        return s["name"] if s else "Unknown"

    @classmethod
    def transition_status(
        cls,
        uow: UnitOfWork,
        client_id: str,
        new_status_name: str,
        changed_by: Optional[str] = None,
        reason: Optional[str] = None,
        trigger_type: str = "MANUAL",
        trigger_reference: Optional[str] = None,
        defer_operations: Optional[List[Dict[str, Any]]] = None
    ) -> bool:
        """
        Authoritative method to transition a client's lifecycle status (BR-CLI-001 & BR-CLI-007).
        Updates clients.status_id and appends an immutable record to client_status_history.
        """
        if trigger_type == "MANUAL":
            if not reason or not str(reason).strip():
                raise ValueError("Reason for manual status change is required.")
            if new_status_name not in cls.ALLOWED_MANUAL_TARGETS:
                err_msg = cls.validate_manual_transition(None, new_status_name)
                if err_msg:
                    raise ValueError(err_msg)

        cls.get_all_statuses(uow)
        target_status = cls._status_cache.get(new_status_name)
        if not target_status:
            if trigger_type == "MANUAL":
                raise ValueError(f"Unknown status: {new_status_name}")
            print(f"[ClientStatusService] Unknown status: {new_status_name}")
            return False

        target_status_id = target_status["status_id"]

        # 1. Fetch current client status
        curr_status_name = None
        try:
            c_res = uow.client.table("clients").select("status_id, status").eq("client_id", client_id).execute()
            old_status_id = c_res.data[0].get("status_id") if c_res.data else None
            curr_raw = c_res.data[0].get("status") if c_res.data else None
            if old_status_id:
                curr_status_name = cls.resolve_status_name(uow, old_status_id)
            if not curr_status_name or (curr_status_name == "Registered" and curr_raw and curr_raw != "Registered"):
                curr_status_name = curr_raw
        except Exception:
            old_status_id = None

        if trigger_type == "MANUAL":
            err_msg = cls.validate_manual_transition(curr_status_name, new_status_name)
            if err_msg:
                raise ValueError(err_msg)

        if old_status_id == target_status_id:
            # Already in target status
            return True

        now_str = datetime.now().isoformat()
        history_id = str(uuid.uuid4())

        # Resolve changed_by to valid UUID if username or non-UUID string was provided
        valid_changed_by = None
        if changed_by:
            try:
                uuid.UUID(str(changed_by))
                valid_changed_by = str(changed_by)
            except ValueError:
                try:
                    u_res = uow.client.table("app_users").select("id").eq("username", str(changed_by)).execute()
                    if u_res.data:
                        valid_changed_by = u_res.data[0]["id"]
                except Exception:
                    valid_changed_by = None

        history_record = {
            "id": history_id,
            "client_id": client_id,
            "old_status_id": old_status_id,
            "new_status_id": target_status_id,
            "changed_by": valid_changed_by,
            "changed_at": now_str,
            "reason": reason or f"Transition to {new_status_name}",
            "trigger_type": trigger_type,
            "trigger_reference": trigger_reference
        }

        client_update_record = {
            "status": new_status_name,
            "status_id": target_status_id,
            "status_changed_at": now_str,
            "status_changed_by": valid_changed_by,
            "status_note": reason or f"Transition to {new_status_name}"
        }

        ops = [
            {
                "type": "update",
                "table": "clients",
                "record": client_update_record,
                "match": {"client_id": client_id}
            },
            {
                "type": "insert",
                "table": "client_status_history",
                "record": history_record
            }
        ]

        if defer_operations is not None:
            # Add to atomic batch
            defer_operations.extend(ops)
            return True
        else:
            try:
                uow.client.rpc("atomic_execute_operations", {"p_operations": ops}).execute()
                return True
            except Exception as ex:
                print(f"[ClientStatusService] Atomic transition failed: {ex}")
                return False

    @classmethod
    def on_loan_submitted(cls, uow: UnitOfWork, client_id: str, loan_id: str, officer_id: Optional[str] = None, defer_operations: Optional[List[Dict[str, Any]]] = None):
        """
        Auto transition: Registered / Completed -> Pending Loan (BR-CLI-003.1).
        """
        cls.transition_status(
            uow=uow,
            client_id=client_id,
            new_status_name="Pending Loan",
            changed_by=officer_id,
            reason="Loan application submitted",
            trigger_type="SYSTEM",
            trigger_reference=loan_id,
            defer_operations=defer_operations
        )

    @classmethod
    def on_loan_disbursed(cls, uow: UnitOfWork, client_id: str, loan_id: str, officer_id: Optional[str] = None, defer_operations: Optional[List[Dict[str, Any]]] = None):
        """
        Auto transition: Pending Loan / Completed -> On Loan upon disbursement (BR-CLI-003.2).
        """
        cls.transition_status(
            uow=uow,
            client_id=client_id,
            new_status_name="On Loan",
            changed_by=officer_id,
            reason="Loan approved by BM and disbursed",
            trigger_type="SYSTEM",
            trigger_reference=loan_id,
            defer_operations=defer_operations
        )

    @classmethod
    def on_loan_rejected(
        cls,
        uow: UnitOfWork,
        client_id: str,
        loan_id: str,
        rejected_by: Optional[str] = None,
        reason: Optional[str] = None,
        defer_operations: Optional[List[Dict[str, Any]]] = None,
    ) -> str:
        """
        Auto transition upon loan rejection (trigger_type="SYSTEM").
        Resolves the client's lifecycle status from all remaining non-deleted loans:
          1. Another Pending loan -> Pending Loan
          2. Active / Approved / Disbursed loan -> On Loan
          3. Defaulter loan -> Defaulter
          4. Completed loan -> Completed
          5. Otherwise -> Registered
        """
        rem_res = (
            uow.client.table("loans")
            .select("loan_id, status, is_deleted")
            .eq("client_id", client_id)
            .neq("loan_id", loan_id)
            .execute()
        )
        remaining = [
            r for r in (getattr(rem_res, "data", None) or [])
            if isinstance(r, dict) and not r.get("is_deleted")
        ]
        statuses = {str(r.get("status") or "").strip().lower() for r in remaining}

        if "pending" in statuses:
            target_status = "Pending Loan"
        elif statuses & {"active", "approved", "disbursed"}:
            target_status = "On Loan"
        elif "defaulter" in statuses:
            target_status = "Defaulter"
        elif "completed" in statuses:
            target_status = "Completed"
        else:
            target_status = "Registered"

        cls.transition_status(
            uow=uow,
            client_id=client_id,
            new_status_name=target_status,
            changed_by=rejected_by,
            reason=f"Loan application rejected: {reason or 'Not approved'}",
            trigger_type="SYSTEM",
            trigger_reference=loan_id,
            defer_operations=defer_operations,
        )
        return target_status

    @classmethod
    def on_loan_repayment_check(
        cls,
        uow: UnitOfWork,
        client_id: str,
        loan_id: str,
        defer_operations: Optional[List[Dict[str, Any]]] = None,
        preloaded_loan: Optional[Dict[str, Any]] = None,
        preloaded_repayments: Optional[List[Dict[str, Any]]] = None,
        current_repayment_amount: float = 0.0,
        current_repayment_id: Optional[str] = None
    ):
        """
        Checks if loan is fully paid (outstanding <= 0).
        If fully paid, auto transitions:
          1. loans.status -> 'Completed'
          2. clients.status_id & clients.status -> 'Completed' (if no other active loans exist)
        (BR-CLI-003.3 & BR-CLI-005)
        """
        try:
            # 1. Fetch the loan details
            if preloaded_loan:
                l = preloaded_loan
            else:
                l_res = uow.client.table("loans").select("active_credit, total_due, loan_amount").eq("loan_id", loan_id).execute()
                if not l_res.data:
                    return
                l = l_res.data[0]

            act_cred = float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            tot_due_base = float(l.get("total_due") if l.get("total_due") is not None else act_cred)

            # 2. Fetch all repayments for this loan
            if preloaded_repayments is not None:
                has_cur = any(str(r.get("id")) == str(current_repayment_id) for r in preloaded_repayments if r.get("id")) if current_repayment_id else False
                tot_paid = sum(float(r.get("amount_paid") or 0.0) for r in preloaded_repayments)
                if not has_cur and current_repayment_amount > 0:
                    tot_paid += current_repayment_amount
            else:
                rep_res = uow.client.table("repayments").select("id, amount_paid").eq("loan_id", loan_id).execute()
                all_r = rep_res.data or []
                has_cur = any(str(r.get("id")) == str(current_repayment_id) for r in all_r if r.get("id")) if current_repayment_id else False
                tot_paid = sum(float(r.get("amount_paid") or 0.0) for r in all_r)
                if not has_cur and current_repayment_amount > 0:
                    tot_paid += current_repayment_amount
            outstanding = max(0.0, tot_due_base - tot_paid)

            if outstanding <= 0.0 and act_cred > 0:
                # Update loan status to Completed
                if defer_operations is not None:
                    defer_operations.append({
                        "type": "update",
                        "table": "loans",
                        "record": {"status": "Completed"},
                        "match": {"loan_id": loan_id}
                    })
                else:
                    uow.client.table("loans").update({"status": "Completed"}).eq("loan_id", loan_id).execute()

                # Check if client has any other open (Active/Defaulter) loans
                other_loans_res = (
                    uow.client.table("loans")
                    .select("loan_id, is_deleted")
                    .eq("client_id", client_id)
                    .in_("status", ["Active", "ACTIVE", "Approved", "Disbursed", "Defaulter", "DEFAULTER"])
                    .neq("loan_id", loan_id)
                    .execute()
                )
                has_other_active = any(not r.get("is_deleted") for r in (other_loans_res.data or []))

                if not has_other_active:
                    cls.transition_status(
                        uow=uow,
                        client_id=client_id,
                        new_status_name="Completed",
                        reason=f"Loan {loan_id[:8]}... fully paid (Outstanding = ₦0)",
                        trigger_type="SYSTEM",
                        trigger_reference=loan_id,
                        defer_operations=defer_operations
                    )
        except Exception as ex:
            print(f"[ClientStatusService] Repayment completion check failed: {ex}")

    @classmethod
    def on_loan_arrears_cleared_check(
        cls,
        uow: UnitOfWork,
        client_id: str,
        loan_id: str,
        overdue_after: float,
        remaining_balance_after: Optional[float] = None,
        current_loan_status: Optional[str] = None,
        defer_operations: Optional[List[Dict[str, Any]]] = None,
        changed_by: Optional[str] = None,
    ):
        """
        Auto-restores a Defaulter loan back to 'Active' and its client lifecycle status
        back to 'On Loan' when all overdue arrears reach ₦0 while principal remains > ₦0.
        Note: Permanent credit/overdue history remains preserved in client_status_history,
        repayments, loan_schedule, and loan_overdue_recovery_records for underwriting.
        """
        if float(overdue_after or 0.0) > 0.0:
            return
        if remaining_balance_after is not None and float(remaining_balance_after) <= 0.0:
            # Fully completed loan is handled by on_loan_repayment_check (-> Completed)
            return
        try:
            l_status = current_loan_status
            if not l_status and loan_id:
                res_l = uow.client.table("loans").select("status").eq("loan_id", loan_id).limit(1).execute()
                if res_l.data and isinstance(res_l.data[0], dict):
                    l_status = res_l.data[0].get("status")

            if str(l_status or "").strip().lower() == "defaulter":
                if defer_operations is not None:
                    defer_operations.append({
                        "type": "update",
                        "table": "loans",
                        "record": {"status": "Active"},
                        "match": {"loan_id": loan_id},
                    })
                else:
                    uow.client.table("loans").update({"status": "Active"}).eq("loan_id", loan_id).execute()

                if client_id:
                    other_def_res = (
                        uow.client.table("loans")
                        .select("loan_id, is_deleted")
                        .eq("client_id", client_id)
                        .in_("status", ["Defaulter", "DEFAULTER"])
                        .neq("loan_id", loan_id)
                        .execute()
                    )
                    has_other_defaulter = any(not r.get("is_deleted") for r in (other_def_res.data or []))
                    if not has_other_defaulter:
                        cls.transition_status(
                            uow=uow,
                            client_id=client_id,
                            new_status_name="On Loan",
                            changed_by=changed_by,
                            reason=f"Overdue arrears on loan {loan_id[:8]} cleared in full; restored to On Loan.",
                            trigger_type="SYSTEM",
                            trigger_reference=loan_id,
                            defer_operations=defer_operations,
                        )
        except Exception as ex:
            print(f"[ClientStatusService] Arrears clearance restore check failed: {ex}")

    @classmethod
    def get_client_history(cls, uow: UnitOfWork, client_id: str) -> List[Dict[str, Any]]:
        """
        Fetches full audit trail history for a client.
        """
        try:
            res = uow.client.table("client_status_history") \
                .select("*, old_status:client_statuses!client_status_history_old_status_id_fkey(name, color_code), new_status:client_statuses!client_status_history_new_status_id_fkey(name, color_code), changer:app_users(full_name)") \
                .eq("client_id", client_id) \
                .order("changed_at", desc=True) \
                .execute()
            return res.data or []
        except Exception:
            # Fallback without complex joins if needed
            try:
                res = uow.client.table("client_status_history").select("*").eq("client_id", client_id).order("changed_at", desc=True).execute()
                cls.get_all_statuses(uow)
                records = res.data or []
                for r in records:
                    r["old_status_name"] = cls.resolve_status_name(uow, r.get("old_status_id")) if r.get("old_status_id") else "None"
                    r["new_status_name"] = cls.resolve_status_name(uow, r.get("new_status_id"))
                return records
            except Exception:
                return []
