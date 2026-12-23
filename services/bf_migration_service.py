"""
services/bf_migration_service.py
Tamper-Proof Brought Forward (B/F) & Paper-Migration Cutover Governance Service.
(BIA-ADMIN-ALL-002)

Strict Invariants:
- Controlled exclusively by Area Managers (assigned branches) and Head Office Admin / Super Admin.
- Credit Officers and Branch Managers have ZERO write access to B/F balances.
- Vault Cash B/F (Account 1000) and Bank Balance B/F (Account 1050) post immutable double-entry
  journals against Account 3100 (Head Office Capital) via DomainEvent + FinancialPostingEngine.
- Negative excess-banked carry-forward balances are supported honestly without clamping.
- Sealed cutovers are immutable; corrections require explicit Admin / Super Admin reversal
  which posts symmetric reversing journal entries.
"""
from datetime import date, datetime, timezone
from typing import Any, Dict, List, Optional, Tuple
import uuid

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import UnitOfWork
from domain.entities.event_store import DomainEvent
from models.user import CurrentUser
from services.area_manager_service import AreaManagerService
from services.business_date_service import BusinessDateService
from services.co_cashbook_projection_builder import CoCashbookProjectionBuilder
from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
from services.posting_engine import FinancialPostingEngine
from services.rbac_scope_service import RBACScopeService
from services.report_service import ReportService


class BfMigrationService:

    @staticmethod
    def _is_valid_uuid(val: Optional[str]) -> bool:
        if not val:
            return False
        try:
            u = uuid.UUID(str(val).strip())
            return u.int != 0
        except Exception:
            return False

    @classmethod
    def _resolve_authorized_branches(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        target_branch_id: Optional[str] = None,
    ) -> Tuple[str, List[Dict[str, Any]]]:
        """
        Enforces strict B/F governance RBAC:
        ONLY Area Managers (for assigned branches) and Admin / Super Admin (for all branches).
        """
        norm_role = RBACScopeService.normalize_role(current_user.role)
        if norm_role not in ("Area Manager", "Admin"):
            raise PermissionError(
                "Access Denied: Brought Forward (B/F) cutover balances are restricted exclusively "
                "to Area Managers and Head Office Administration."
            )

        res_b = uow.client.table("branches").select("branch_id, name, code, is_operational, is_active").execute()
        all_ops = [
            {
                "branch_id": str(b["branch_id"]),
                "name": str(b.get("name") or "Branch"),
                "code": str(b.get("code") or ""),
            }
            for b in (getattr(res_b, "data", None) or [])
            if b.get("branch_id") and b.get("is_active", True) is not False and is_operational_branch_row(b)
        ]
        all_ops.sort(key=lambda x: x["name"].lower())
        ops_map = {b["branch_id"]: b for b in all_ops}

        if norm_role == "Admin":
            if target_branch_id:
                t_bid = str(target_branch_id).strip()
                if t_bid not in ops_map:
                    raise LookupError("Operational branch not found.")
                return norm_role, [ops_map[t_bid]]
            return norm_role, all_ops

        # Area Manager scope
        assigned = AreaManagerService.get_assigned_branches(uow, current_user.id)
        assigned_ids = {str(b.get("branch_id")) for b in assigned if b.get("branch_id")}
        if not assigned_ids and getattr(current_user, "assigned_branch_ids", None):
            assigned_ids = {str(x) for x in current_user.assigned_branch_ids if x}
        scoped = [ops_map[bid] for bid in assigned_ids if bid in ops_map]
        scoped.sort(key=lambda x: x["name"].lower())

        if target_branch_id:
            t_bid = str(target_branch_id).strip()
            if t_bid not in assigned_ids:
                raise PermissionError(
                    "Forbidden: You can only view or seal B/F balances for branches in your assigned area."
                )
            if t_bid not in ops_map:
                raise LookupError("Operational branch not found.")
            return norm_role, [ops_map[t_bid]]

        return norm_role, scoped

    @staticmethod
    def _record_audit(
        uow: UnitOfWork,
        current_user: CurrentUser,
        action: str,
        description: str,
        record_id: str,
    ) -> None:
        try:
            uow.client.table("audit_logs").insert({
                "id": str(uuid.uuid4()),
                "user_id": current_user.id if BfMigrationService._is_valid_uuid(current_user.id) else None,
                "action": action,
                "description": description,
                "table_name": "branch_bf_cutovers",
                "record_id": str(record_id),
            }).execute()
        except Exception:
            pass

    @classmethod
    def get_overview(cls, uow: UnitOfWork, current_user: CurrentUser) -> Dict[str, Any]:
        norm_role, branches = cls._resolve_authorized_branches(uow, current_user)
        bids = [b["branch_id"] for b in branches]

        cutovers_by_branch: Dict[str, List[dict]] = {bid: [] for bid in bids}
        if bids:
            try:
                res_c = (
                    uow.client.table("branch_bf_cutovers")
                    .select("*")
                    .in_("branch_id", bids)
                    .order("cutover_date", desc=True)
                    .execute()
                )
                for row in (getattr(res_c, "data", None) or []):
                    bid_c = str(row.get("branch_id") or "")
                    if bid_c in cutovers_by_branch:
                        cutovers_by_branch[bid_c].append(row)
            except Exception:
                pass

        # Live Account 1000 & 1050 positions
        acct_totals: Dict[str, Dict[str, float]] = {bid: {"1000": 0.0, "1050": 0.0} for bid in bids}
        if bids:
            try:
                q_leg = (
                    uow.client.table("financial_ledger_entries")
                    .select("branch_id, account_code, amount, side")
                    .in_("branch_id", bids)
                    .in_("account_code", ["1000", "1050", "1051", "1052"])
                )
                for r in fetch_all_paginated(q_leg):
                    bid_l = str(r.get("branch_id") or "")
                    acc = str(r.get("account_code") or "")
                    if bid_l in acct_totals:
                        amt = float(r.get("amount") or 0.0)
                        delta = amt if r.get("side") == "Debit" else -amt
                        if acc == "1000":
                            acct_totals[bid_l]["1000"] += delta
                        elif acc in ("1050", "1051", "1052"):
                            acct_totals[bid_l]["1050"] += delta
            except Exception:
                pass

        items = []
        for b in branches:
            bid = b["branch_id"]
            c_rows = cutovers_by_branch.get(bid, [])
            active_cut = next((r for r in c_rows if str(r.get("status") or "") != "REVERSED"), None)
            latest_cut = active_cut or (c_rows[0] if c_rows else None)
            items.append({
                "branch_id": bid,
                "branch_name": b["name"],
                "branch_code": b["code"],
                "status": str(active_cut.get("status") if active_cut else ("REVERSED" if latest_cut else "NOT_STARTED")),
                "active_cutover_id": str(active_cut.get("cutover_id")) if active_cut else None,
                "cutover_date": str(latest_cut.get("cutover_date")) if latest_cut else None,
                "vault_cash_bf": float(latest_cut.get("vault_cash_bf") or 0.0) if latest_cut else 0.0,
                "bank_cash_bf": float(latest_cut.get("bank_cash_bf") or 0.0) if latest_cut else 0.0,
                "overdue_bf": float(latest_cut.get("overdue_bf") or 0.0) if latest_cut else 0.0,
                "sealed_by_name": latest_cut.get("sealed_by_name") if latest_cut else None,
                "sealed_at": latest_cut.get("sealed_at") if latest_cut else None,
                "locked_by_name": latest_cut.get("locked_by_name") if latest_cut else None,
                "live_vault_cash": round(acct_totals[bid]["1000"], 2),
                "live_bank_cash": round(acct_totals[bid]["1050"], 2),
            })

        return {
            "actor_role": norm_role,
            "can_admin_lock": norm_role == "Admin",
            "can_reverse": norm_role == "Admin",
            "branches": items,
        }

    @classmethod
    def get_branch_bf_workspace(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        branch_id: str,
        year: Optional[int] = None,
        month: Optional[int] = None,
    ) -> Dict[str, Any]:
        norm_role, branches = cls._resolve_authorized_branches(uow, current_user, target_branch_id=branch_id)
        branch = branches[0]

        today_wat = BusinessDateService.get_nigeria_today()
        eff_year = year or today_wat.year
        eff_month = month or today_wat.month

        # Active Credit Officers (via user_roles -> roles)
        officers: List[Dict[str, Any]] = []
        seen_oids: set[str] = set()
        try:
            q_ur = (
                uow.client.table("user_roles")
                .select("user_id, roles!inner(name), app_users!inner(id, username, full_name, is_active, branch_id)")
            )
            for row in fetch_all_paginated(q_ur):
                u = row.get("app_users") or {}
                r = row.get("roles") or {}
                if not isinstance(u, dict) or str(u.get("branch_id") or "") != str(branch_id):
                    continue
                if u.get("is_active", True) is False:
                    continue
                role_n = str(r.get("name") or "").strip().lower() if isinstance(r, dict) else ""
                uid = str(u.get("id") or "")
                if role_n in ("co", "credit officer", "officer") and uid and uid not in seen_oids:
                    seen_oids.add(uid)
                    officers.append({
                        "officer_id": uid,
                        "username": u.get("username") or "",
                        "full_name": u.get("full_name") or u.get("username") or "Credit Officer",
                    })
        except Exception:
            pass
        officers.sort(key=lambda o: o["full_name"].lower())

        # Live Account 1000 & 1050 positions
        live_vault = 0.0
        live_bank = 0.0
        try:
            q_leg = (
                uow.client.table("financial_ledger_entries")
                .select("account_code, amount, side")
                .eq("branch_id", branch_id)
                .in_("account_code", ["1000", "1050", "1051", "1052"])
            )
            for r in fetch_all_paginated(q_leg):
                amt = float(r.get("amount") or 0.0)
                delta = amt if r.get("side") == "Debit" else -amt
                if str(r.get("account_code")) == "1000":
                    live_vault += delta
                elif str(r.get("account_code")) in ("1050", "1051", "1052"):
                    live_bank += delta
        except Exception:
            pass

        # Cutover history
        cutovers: List[dict] = []
        try:
            res_c = (
                uow.client.table("branch_bf_cutovers")
                .select("*")
                .eq("branch_id", branch_id)
                .order("cutover_date", desc=True)
                .execute()
            )
            cutovers = getattr(res_c, "data", None) or []
        except Exception:
            cutovers = []

        recon = ReportService.get_monthly_statement_reconciliation(uow, branch_id, eff_year, eff_month)
        active_cutover = next((c for c in cutovers if str(c.get("status") or "") != "REVERSED"), None)

        return {
            "branch": branch,
            "actor_role": norm_role,
            "can_seal": active_cutover is None or str(active_cutover.get("status") or "") == "REVERSED",
            "can_admin_lock": norm_role == "Admin",
            "can_reverse": norm_role == "Admin",
            "live_vault_cash": round(live_vault, 2),
            "live_bank_cash": round(live_bank, 2),
            "officers": officers,
            "reconciliation": recon,
            "active_cutover": active_cutover,
            "cutovers": cutovers,
        }

    @classmethod
    def seal_branch_bf_cutover(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        branch_id = str(payload.get("branch_id") or "").strip()
        if not branch_id:
            raise ValueError("branch_id is required.")

        norm_role, branches = cls._resolve_authorized_branches(uow, current_user, target_branch_id=branch_id)
        branch = branches[0]

        cutover_raw = str(payload.get("cutover_date") or "").strip()[:10]
        try:
            cutover_d = date.fromisoformat(cutover_raw)
        except ValueError:
            raise ValueError("Invalid cutover_date format. Use YYYY-MM-DD.")
        cutover_iso = cutover_d.isoformat()

        # Check immutability: reject duplicate active seal on same branch & date
        try:
            res_ex = (
                uow.client.table("branch_bf_cutovers")
                .select("cutover_id, status")
                .eq("branch_id", branch_id)
                .eq("cutover_date", cutover_iso)
                .neq("status", "REVERSED")
                .execute()
            )
            if getattr(res_ex, "data", None):
                raise ValueError(
                    f"An active sealed B/F cutover already exists for {branch['name']} on {cutover_iso}. "
                    "Only Head Office Administration can reverse a sealed cutover."
                )
        except ValueError:
            raise
        except Exception:
            pass

        vault_bf = round(float(payload.get("vault_cash_bf") or 0.0), 2)
        bank_bf = round(float(payload.get("bank_cash_bf") or 0.0), 2)
        overdue_bf = round(float(payload.get("overdue_bf") or 0.0), 2)
        co_openings = payload.get("co_opening_balances") or []
        notes = str(payload.get("notes") or "").strip() or f"Verified B/F cutover sealed by {current_user.full_name or current_user.username}"
        seal_as_locked = bool(payload.get("lock_immediately")) and norm_role == "Admin"

        cutover_id = str(uuid.uuid4())
        actor_name = current_user.full_name or current_user.username or norm_role
        now_iso = datetime.now(timezone.utc).isoformat()

        # 1. Post immutable double-entry ledger journals for Vault Cash (1000) & Bank (1050) B/F
        vault_tx_id: Optional[str] = None
        bank_tx_id: Optional[str] = None

        if abs(vault_bf) >= 0.01:
            ev_type_v = "OpeningVaultCashBF" if vault_bf > 0 else "OpeningVaultCashBF_Reversed"
            ev_v = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=cutover_id,
                aggregate_type="BranchCutover",
                event_type=ev_type_v,
                payload={
                    "amount": abs(vault_bf),
                    "branch": branch_id,
                    "officer": "",
                    "date": cutover_iso,
                    "reference": f"BF-VAULT-{branch['code'] or branch['name'][:3].upper()}-{cutover_iso}",
                    "narration": f"Opening Vault Cash B/F ({'Positive' if vault_bf > 0 else 'Excess-Banked'}) cutover for {branch['name']} on {cutover_iso}",
                },
            )
            uow.event_store.append(ev_v)
            FinancialPostingEngine.defer_projections = True
            try:
                vault_tx_id = FinancialPostingEngine.post_event(uow, ev_v)
            finally:
                FinancialPostingEngine.defer_projections = False

        if abs(bank_bf) >= 0.01:
            ev_type_b = "OpeningBankCashBF" if bank_bf > 0 else "OpeningBankCashBF_Reversed"
            bank_slot = str(payload.get("bank_account_code") or "").strip() or None
            ev_b = DomainEvent(
                event_id=str(uuid.uuid4()),
                aggregate_id=cutover_id,
                aggregate_type="BranchCutover",
                event_type=ev_type_b,
                payload={
                    "amount": abs(bank_bf),
                    "branch": branch_id,
                    "officer": "",
                    "bank_account_code": bank_slot,
                    "date": cutover_iso,
                    "reference": f"BF-BANK-{branch['code'] or branch['name'][:3].upper()}-{cutover_iso}",
                    "narration": f"Opening Bank Cash B/F cutover for {branch['name']} on {cutover_iso}",
                },
            )
            uow.event_store.append(ev_b)
            FinancialPostingEngine.defer_projections = True
            try:
                bank_tx_id = FinancialPostingEngine.post_event(uow, ev_b)
            finally:
                FinancialPostingEngine.defer_projections = False

        # 2. Seed Verified CO Opening Balances in co_cashbooks & rebuild projections
        sanitized_co_rows: List[Dict[str, Any]] = []
        for entry in co_openings:
            if not isinstance(entry, dict):
                continue
            oid = str(entry.get("officer_id") or "").strip()
            if not oid:
                continue
            op_val = round(float(entry.get("opening_balance") or 0.0), 2)
            o_name = str(entry.get("officer_name") or "Credit Officer")
            sanitized_co_rows.append({
                "officer_id": oid,
                "officer_name": o_name,
                "opening_balance": op_val,
            })
            uow.client.table("co_cashbooks").upsert({
                "date": cutover_iso,
                "branch_id": branch_id,
                "officer_id": oid,
                "opening_balance": op_val,
                "status": "Verified",
            }, on_conflict="date,branch_id,officer_id").execute()
            CoCashbookProjectionBuilder.rebuild_co_projection(
                uow, branch_id, oid, cutover_d, manual_opening_balance=op_val
            )

        MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, cutover_d)

        # 3. Persist monthly_statement_reconciliations B/F baseline for cutover month
        recon_payload: Dict[str, Any] = {
            "cash_in_hand_bf": vault_bf,
            "overdue_bf": overdue_bf,
        }
        if isinstance(payload.get("banks"), list):
            recon_payload["banks"] = payload["banks"]
        for opt_k in (
            "retained_earnings",
            "head_office_asset_allocation",
            "lapse_deposit_reserve",
            "tb_fund_internal",
            "deposit_statement",
            "credit_statement",
        ):
            if opt_k in payload and payload[opt_k] is not None:
                recon_payload[opt_k] = payload[opt_k]

        ReportService.save_monthly_statement_reconciliation(
            uow, branch_id=branch_id, year=cutover_d.year, month=cutover_d.month, data=recon_payload
        )

        # 4. Insert sealed cutover governance record + audit log
        final_status = "ADMIN_LOCKED" if seal_as_locked else "AM_SEALED"
        record = {
            "cutover_id": cutover_id,
            "branch_id": branch_id,
            "cutover_date": cutover_iso,
            "vault_cash_bf": vault_bf,
            "bank_cash_bf": bank_bf,
            "overdue_bf": overdue_bf,
            "co_opening_balances": sanitized_co_rows,
            "reconciliation_snapshot": recon_payload,
            "vault_transaction_id": vault_tx_id if cls._is_valid_uuid(vault_tx_id) else None,
            "bank_transaction_id": bank_tx_id if cls._is_valid_uuid(bank_tx_id) else None,
            "status": final_status,
            "notes": notes,
            "sealed_by": current_user.id if cls._is_valid_uuid(current_user.id) else None,
            "sealed_by_name": actor_name,
            "sealed_at": now_iso,
            "locked_by": (current_user.id if cls._is_valid_uuid(current_user.id) else None) if seal_as_locked else None,
            "locked_by_name": actor_name if seal_as_locked else None,
            "locked_at": now_iso if seal_as_locked else None,
            "updated_at": now_iso,
        }
        uow.client.table("branch_bf_cutovers").insert(record).execute()

        cls._record_audit(
            uow,
            current_user,
            "BF_CUTOVER_SEALED",
            (
                f"Sealed B/F cutover for {branch['name']} ({cutover_iso}): "
                f"Vault B/F=₦{vault_bf:,.2f}, Bank B/F=₦{bank_bf:,.2f}, Overdue B/F=₦{overdue_bf:,.2f}, "
                f"COs={len(sanitized_co_rows)}, Status={final_status}"
            ),
            cutover_id,
        )

        return {
            "success": True,
            "cutover_id": cutover_id,
            "branch_id": branch_id,
            "branch_name": branch["name"],
            "cutover_date": cutover_iso,
            "status": final_status,
            "vault_transaction_id": vault_tx_id,
            "bank_transaction_id": bank_tx_id,
            "co_openings_count": len(sanitized_co_rows),
            "message": f"B/F cutover sealed for {branch['name']} ({cutover_iso}).",
        }

    @classmethod
    def lock_cutover(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        cutover_id: str,
    ) -> Dict[str, Any]:
        norm_role = RBACScopeService.normalize_role(current_user.role)
        if norm_role != "Admin":
            raise PermissionError("Only Head Office Administration can permanently lock a B/F cutover.")

        res = uow.client.table("branch_bf_cutovers").select("*").eq("cutover_id", cutover_id).limit(1).execute()
        if not getattr(res, "data", None):
            raise LookupError("B/F cutover record not found.")
        row = res.data[0]
        if row.get("status") == "REVERSED":
            raise ValueError("Cannot lock a reversed cutover record.")
        if row.get("status") == "ADMIN_LOCKED":
            return {"success": True, "cutover_id": cutover_id, "status": "ADMIN_LOCKED", "message": "Already locked."}

        actor_name = current_user.full_name or current_user.username or "Admin"
        now_iso = datetime.now(timezone.utc).isoformat()
        uow.client.table("branch_bf_cutovers").update({
            "status": "ADMIN_LOCKED",
            "locked_by": current_user.id if cls._is_valid_uuid(current_user.id) else None,
            "locked_by_name": actor_name,
            "locked_at": now_iso,
            "updated_at": now_iso,
        }).eq("cutover_id", cutover_id).execute()

        cls._record_audit(
            uow,
            current_user,
            "BF_CUTOVER_LOCKED",
            f"Admin locked B/F cutover {cutover_id[:8]} for branch {row.get('branch_id')}",
            cutover_id,
        )
        return {"success": True, "cutover_id": cutover_id, "status": "ADMIN_LOCKED", "message": "Cutover permanently locked."}

    @classmethod
    def reverse_cutover(
        cls,
        uow: UnitOfWork,
        current_user: CurrentUser,
        cutover_id: str,
        reason: str,
    ) -> Dict[str, Any]:
        norm_role = RBACScopeService.normalize_role(current_user.role)
        if norm_role != "Admin":
            raise PermissionError("Only Head Office Administration can reverse a sealed B/F cutover.")

        clean_reason = str(reason or "").strip()
        if len(clean_reason) < 5:
            raise ValueError("A clear reversal reason (at least 5 characters) is mandatory.")

        res = uow.client.table("branch_bf_cutovers").select("*").eq("cutover_id", cutover_id).limit(1).execute()
        if not getattr(res, "data", None):
            raise LookupError("B/F cutover record not found.")
        row = res.data[0]
        if row.get("status") == "REVERSED":
            raise ValueError("Cutover record is already reversed.")

        cut_d = date.fromisoformat(str(row.get("cutover_date") or BusinessDateService.get_nigeria_today().isoformat())[:10])
        rev_txs: List[str] = []
        for tx_col in ("vault_transaction_id", "bank_transaction_id"):
            tx_id = row.get(tx_col)
            if tx_id and cls._is_valid_uuid(tx_id):
                rev_id = FinancialPostingEngine.reverse_transaction(
                    uow,
                    str(tx_id),
                    narration=f"Admin B/F Cutover Reversal: {clean_reason}",
                    reversal_date=cut_d,
                )
                rev_txs.append(str(rev_id))

        branch_id = str(row.get("branch_id") or "")
        for co_entry in (row.get("co_opening_balances") or []):
            if isinstance(co_entry, dict) and co_entry.get("officer_id"):
                oid = str(co_entry["officer_id"])
                uow.client.table("co_cashbooks").upsert({
                    "date": cut_d.isoformat(),
                    "branch_id": branch_id,
                    "officer_id": oid,
                    "opening_balance": 0.0,
                    "status": "Open",
                }, on_conflict="date,branch_id,officer_id").execute()
                CoCashbookProjectionBuilder.rebuild_co_projection(uow, branch_id, oid, cut_d, manual_opening_balance=0.0)

        if branch_id:
            MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, cut_d)

        actor_name = current_user.full_name or current_user.username or "Admin"
        now_iso = datetime.now(timezone.utc).isoformat()
        uow.client.table("branch_bf_cutovers").update({
            "status": "REVERSED",
            "reversed_by": current_user.id if cls._is_valid_uuid(current_user.id) else None,
            "reversed_by_name": actor_name,
            "reversed_at": now_iso,
            "reversal_reason": clean_reason,
            "updated_at": now_iso,
        }).eq("cutover_id", cutover_id).execute()

        cls._record_audit(
            uow,
            current_user,
            "BF_CUTOVER_REVERSED",
            f"Admin reversed B/F cutover {cutover_id[:8]} ({cut_d.isoformat()}). Reason: {clean_reason}",
            cutover_id,
        )
        return {
            "success": True,
            "cutover_id": cutover_id,
            "status": "REVERSED",
            "reversal_transaction_ids": rev_txs,
            "message": "B/F cutover reversed symmetrically via ledger reversing entries.",
        }
