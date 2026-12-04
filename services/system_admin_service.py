"""
services/system_admin_service.py
Unified System Control Hub domain service for Super Admin & Admin.

Separates everyday operational governance (Products & Rates, Procurement, Inventory,
Groups, Members, Branch Misc Officer assignment) from strictly Super Admin
technical infrastructure controls (Branch technical calendars & codes, System
settings key-value store, Soft-Delete/Restore, Cache flush, and Read-Only
cross-table Record Inspector).

Ledger Immutability (FP-002 / BR-ACCT-003):
Financial ledger entries, transactions, event_store, repayments, cashbooks, and
audit logs are strictly read-only inspectable and never mutated here.
"""
from __future__ import annotations

import json
import uuid
from datetime import datetime, date, timezone
from typing import Any, Dict, List, Optional, Tuple

from auth.session_cache import invalidate_user_session_cache
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.business_date_service import BusinessDateService
from services.client_status_service import ClientStatusService
from services.loan_product_engine import (
    LOAN_PRODUCT_EXTENSIONS_KEY,
    LoanProductEngine,
    _load_extensions_map,
    _normalize_product_record,
)
from services.reference_cache_service import ReferenceCacheService

# Read-only whitelist of database tables inspectable from Super Admin Record Explorer.
# Columns listed under _SCRUBBED_COLUMNS are stripped before leaving the backend.
INSPECTABLE_TABLES: Dict[str, Dict[str, Any]] = {
    "loans": {"label": "Loans", "order_col": "created_at", "has_branch": True, "search_cols": ["loan_id", "status", "product_category"]},
    "loan_schedule": {"label": "Loan Schedules", "order_col": "due_date", "has_branch": False, "search_cols": ["loan_id", "status"]},
    "fees": {"label": "Fees Ledger", "order_col": "created_at", "has_branch": True, "search_cols": ["fee_type", "reference", "remarks"]},
    "individual_savings": {"label": "Individual Savings", "order_col": "created_at", "has_branch": True, "search_cols": ["reference", "remarks"]},
    "group_savings": {"label": "Group Savings", "order_col": "created_at", "has_branch": True, "search_cols": ["reference", "remarks"]},
    "internal_savings": {"label": "Misc Savings Pool", "order_col": "created_at", "has_branch": True, "search_cols": ["reference", "remarks"]},
    "laps_savings": {"label": "LAPS Protection Reserve", "order_col": "created_at", "has_branch": True, "search_cols": ["reference", "remarks"]},
    "asset_stock_movements": {"label": "Asset Stock Movements", "order_col": "created_at", "has_branch": True, "search_cols": ["movement_type", "reference_code", "remarks", "performed_by"]},
    "branch_closures": {"label": "Branch Closures & Holidays", "order_col": "start_date", "has_branch": True, "search_cols": ["reason", "closure_type"]},
    "client_status_history": {"label": "Client Status History", "order_col": "changed_at", "has_branch": False, "search_cols": ["reason", "trigger_type"]},
    "app_users": {"label": "System Users (Sanitized)", "order_col": "created_at", "has_branch": True, "search_cols": ["username", "full_name"]},
    "regions": {"label": "Regions", "order_col": "created_at", "has_branch": False, "search_cols": ["name"]},
    "zones": {"label": "Zones", "order_col": "created_at", "has_branch": False, "search_cols": ["name"]},
    "financial_transactions": {"label": "Financial Transactions (Immutable)", "order_col": "created_at", "has_branch": True, "search_cols": ["event_type", "reference", "narration"]},
    "financial_ledger_entries": {"label": "Ledger Postings (Immutable)", "order_col": "created_at", "has_branch": True, "search_cols": ["account_code", "side"]},
    "event_store": {"label": "Domain Event Store (Immutable)", "order_col": "created_at", "has_branch": False, "search_cols": ["event_type", "aggregate_type", "status"]},
    "audit_logs": {"label": "System Audit Logs (Immutable)", "order_col": "created_at", "has_branch": False, "search_cols": ["action", "table_name", "description"]},
    "user_audit_logs": {"label": "User Security Audit Logs (Immutable)", "order_col": "created_at", "has_branch": True, "search_cols": ["action", "details"]},
}

_SCRUBBED_COLUMNS = {"password_hash", "mfa_secret", "totp_secret", "recovery_codes"}
_PROTECTED_SETTINGS_KEYS = {LOAN_PRODUCT_EXTENSIONS_KEY}


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _is_valid_uuid(val: Optional[str]) -> bool:
    if not val:
        return False
    try:
        uuid.UUID(str(val))
        return True
    except Exception:
        return False


def _record_audit(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    action: str,
    description: str,
    table_name: str,
    record_id: Optional[str] = None,
) -> None:
    try:
        uid = actor.id if _is_valid_uuid(actor.id) else None
        rec_id = record_id if _is_valid_uuid(record_id) else None
        uow.client.table("audit_logs").insert(
            {
                "id": str(uuid.uuid4()),
                "user_id": uid,
                "action": action,
                "description": f"[System Control · {actor.username} ({actor.role})] {description}",
                "table_name": table_name,
                "record_id": rec_id,
            }
        ).execute()
    except Exception:
        pass


def _is_column_missing_error(exc: Exception) -> bool:
    msg = str(exc).lower()
    return "pgrst204" in msg or "42703" in msg or "could not find" in msg or "column" in msg and "does not exist" in msg


def _save_product_extension(uow: SupabaseUnitOfWork, product_id: str, ext_fields: Dict[str, Any]) -> None:
    """Persists forward-compatible product metadata in public.settings['loan_product_extensions']."""
    current_map = _load_extensions_map(uow)
    merged = dict(current_map.get(product_id) or {})
    merged.update(ext_fields)
    current_map[product_id] = merged
    payload = {
        "key": LOAN_PRODUCT_EXTENSIONS_KEY,
        "value": json.dumps(current_map, separators=(",", ":")),
        "description": "Extended configuration metadata per loan_products row (category, markup/contingency split, gap rules).",
        "updated_at": _utc_now_iso(),
    }
    uow.client.table("settings").upsert(payload, on_conflict="key").execute()


def _resolve_active_users_and_roles(uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
    res_u = uow.client.table("app_users").select("id, username, full_name, branch_id, is_active, is_deleted, extra_fields").order("username").execute()
    users = [u for u in (getattr(res_u, "data", None) or []) if not u.get("is_deleted")]
    role_map: Dict[str, str] = {}
    try:
        res_ur = uow.client.table("user_roles").select("user_id, roles(name)").execute()
        for row in (getattr(res_ur, "data", None) or []):
            r_obj = row.get("roles") or {}
            if isinstance(r_obj, dict) and r_obj.get("name"):
                role_map[str(row.get("user_id") or "")] = str(r_obj["name"])
    except Exception:
        pass
    out = []
    for u in users:
        uid = str(u.get("id") or "")
        out.append({
            "id": uid,
            "username": u.get("username") or "",
            "full_name": u.get("full_name") or u.get("username") or "",
            "branch_id": str(u.get("branch_id") or ""),
            "role": role_map.get(uid, "Credit Officer"),
            "is_active": bool(u.get("is_active", True)),
            "is_misc_savings_manager": bool((u.get("extra_fields") or {}).get("is_misc_savings_manager", False)),
        })
    return out


class SystemAdminService:
    """Authoritative orchestration service for the unified System Control Hub."""

    # -------------------------------------------------------------------------
    # OVERVIEW & DIRECTORY METADATA
    # -------------------------------------------------------------------------
    @staticmethod
    def get_overview(uow: SupabaseUnitOfWork, is_super_admin: bool) -> Dict[str, Any]:
        b_res = uow.client.table("branches").select("*").order("name").execute()
        branches = getattr(b_res, "data", None) or []

        users = _resolve_active_users_and_roles(uow)
        officers = [
            u for u in users
            if u.get("is_active", True) and u["role"].lower() in ("co", "credit officer", "officer")
        ]

        statuses = ClientStatusService.get_all_statuses(uow, force_refresh=True)
        products = LoanProductEngine.load_products(uow, include_inactive=True, include_deleted=is_super_admin)

        def _exact_count(tbl: str, filters: Optional[Dict[str, Any]] = None) -> int:
            try:
                q = uow.client.table(tbl).select("*", count="exact").limit(1)
                if filters:
                    for fk, fv in filters.items():
                        q = q.eq(fk, fv)
                res = q.execute()
                return int(getattr(res, "count", None) or 0)
            except Exception:
                return 0

        counts = {
            "branches": len(branches),
            "products_active": sum(1 for p in products if p.get("is_active") and not p.get("is_deleted")),
            "products_total": len(products),
            "groups": _exact_count("groups", {"is_deleted": False}),
            "members": _exact_count("clients", {"is_deleted": False}),
            "loans": _exact_count("loans", {"is_deleted": False}),
            "catalog_items": _exact_count("asset_catalog_items"),
            "inventory_rows": _exact_count("branch_asset_inventory"),
            "users": len(users),
        }

        return {
            "is_super_admin": is_super_admin,
            "counts": counts,
            "branches": [
                {
                    "branch_id": str(b.get("branch_id") or ""),
                    "name": b.get("name") or "",
                    "code": b.get("code") or "",
                    "is_active": bool(b.get("is_active", True)),
                    "dormancy_threshold_days": int(b.get("dormancy_threshold_days") or 90),
                    "working_days": b.get("working_days") or [],
                    "meeting_days": b.get("meeting_days") or [],
                }
                for b in branches
            ],
            "officers": officers,
            "client_statuses": [
                {
                    "status_id": str(s.get("status_id") or ""),
                    "name": s.get("name") or "",
                    "is_system": bool(s.get("is_system", False)),
                }
                for s in statuses
            ],
            "inspectable_tables": [
                {"entity": k, "label": v["label"], "has_branch": v["has_branch"]}
                for k, v in INSPECTABLE_TABLES.items()
            ] if is_super_admin else [],
        }

    # -------------------------------------------------------------------------
    # 1. LOAN PRODUCTS & INTEREST RATES
    # -------------------------------------------------------------------------
    @staticmethod
    def list_products(uow: SupabaseUnitOfWork, include_deleted: bool = False) -> List[Dict[str, Any]]:
        products = LoanProductEngine.load_products(
            uow, include_inactive=True, include_deleted=include_deleted, bypass_cache=True
        )
        # Attach linked loan counts for operational transparency
        loan_counts: Dict[str, int] = {}
        active_loan_counts: Dict[str, int] = {}
        try:
            l_res = uow.client.table("loans").select("product_id, status").eq("is_deleted", False).execute()
            for row in (getattr(l_res, "data", None) or []):
                pid = str(row.get("product_id") or "")
                if not pid:
                    continue
                loan_counts[pid] = loan_counts.get(pid, 0) + 1
                if str(row.get("status") or "").lower() in ("active", "pending", "approved"):
                    active_loan_counts[pid] = active_loan_counts.get(pid, 0) + 1
        except Exception:
            pass

        for p in products:
            pid = str(p.get("product_id") or "")
            p["linked_loans_count"] = loan_counts.get(pid, 0)
            p["active_loans_count"] = active_loan_counts.get(pid, 0)
        return products

    @staticmethod
    def create_product(uow: SupabaseUnitOfWork, actor: CurrentUser, data: Dict[str, Any]) -> Dict[str, Any]:
        name = str(data.get("name") or "").strip()
        if not name:
            raise ValueError("Product name is required.")

        existing = uow.client.table("loan_products").select("product_id").ilike("name", name).limit(1).execute()
        if getattr(existing, "data", None):
            raise ValueError(f"A loan product named '{name}' already exists.")

        category = "Asset" if str(data.get("product_category") or "").strip().lower() == "asset" else "Finance"
        req_cycle = str(data.get("repayment_cycle") or "Weekly").strip()
        is_one_time = bool(data.get("is_one_time") or req_cycle.lower() == "one-time")
        db_cycle = "Monthly" if req_cycle.lower() == "one-time" else req_cycle
        if db_cycle not in ("Daily", "Weekly", "Monthly"):
            raise ValueError("Repayment cycle must be Daily, Weekly, Monthly, or One-Time.")

        installments = max(1, int(data.get("installments") or data.get("max_term") or (1 if is_one_time else 12)))
        max_term = max(installments, int(data.get("max_term") or installments))
        markup_rate = max(0.0, round(float(data.get("markup_rate") or 0.0), 4))
        contingency_rate = max(0.0, round(float(data.get("contingency_rate") if data.get("contingency_rate") is not None else 1.0), 4))
        if is_one_time and data.get("contingency_rate") is None and markup_rate == 0.0:
            contingency_rate = 0.0
        total_rate = round(markup_rate + contingency_rate, 4)

        rounding_rule = max(1, int(data.get("rounding_rule") or (1 if is_one_time else 50)))
        force_gap_multiple = max(0, int(data.get("force_gap_multiple") or 0))
        new_id = str(uuid.uuid4())
        now_iso = _utc_now_iso()

        base_record = {
            "product_id": new_id,
            "name": name,
            "repayment_cycle": db_cycle,
            "interest_rate": total_rate,
            "max_term": max_term,
            "installments": installments,
            "rounding_rule": rounding_rule,
            "credit_form_fee": max(0.0, float(data.get("credit_form_fee") or 0.0)),
            "risk_premium": max(0.0, float(data.get("risk_premium") or 0.0)),
            "processing_fee_rate": max(0.0, float(data.get("processing_fee_rate") or 0.0)),
            "savings_rule": max(0.0, float(data.get("savings_rule") or 0.0)),
            "savings_requirement": max(0.0, float(data.get("savings_requirement") or 0.0)),
            "grace_period": max(0, int(data.get("grace_period") or 0)),
            "penalties": max(0.0, float(data.get("penalties") or 0.0)),
            "penalty_rule": data.get("penalty_rule"),
            "eligibility_threshold": float(data.get("eligibility_threshold") or 90.0),
            "review_meeting_count": max(1, int(data.get("review_meeting_count") or 12)),
            "is_active": bool(data.get("is_active", True)),
            "is_deleted": False,
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        ext_fields = {
            "product_category": category,
            "markup_rate": markup_rate,
            "contingency_rate": contingency_rate,
            "force_gap_multiple": force_gap_multiple,
            "is_one_time": is_one_time,
        }
        extended_record = {**base_record, **ext_fields, "repayment_cycle": "One-Time" if is_one_time else db_cycle}

        inserted_row = None
        try:
            res = uow.client.table("loan_products").insert(extended_record).execute()
            inserted_row = res.data[0] if getattr(res, "data", None) else extended_record
        except Exception as exc:
            if _is_column_missing_error(exc) or "repayment_cycle_check" in str(exc).lower():
                res = uow.client.table("loan_products").insert(base_record).execute()
                inserted_row = res.data[0] if getattr(res, "data", None) else base_record
            else:
                raise

        _save_product_extension(uow, new_id, ext_fields)
        LoanProductEngine.invalidate_cache()
        _record_audit(
            uow,
            actor,
            "SYSTEM_PRODUCT_CREATE",
            f"Created loan product '{name}' ({category}, cycle={req_cycle}, total_rate={total_rate}% = {markup_rate}% markup + {contingency_rate}% contingency, installments={installments}).",
            "loan_products",
            new_id,
        )
        return _normalize_product_record(inserted_row or base_record, ext_fields)

    @staticmethod
    def update_product(uow: SupabaseUnitOfWork, actor: CurrentUser, product_id: str, data: Dict[str, Any]) -> Dict[str, Any]:
        res_cur = uow.client.table("loan_products").select("*").eq("product_id", product_id).limit(1).execute()
        if not getattr(res_cur, "data", None):
            raise ValueError("Loan product not found.")
        raw_cur = res_cur.data[0]
        ext_map = _load_extensions_map(uow)
        cur_norm = _normalize_product_record(raw_cur, ext_map.get(product_id))

        base_updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
        ext_updates: Dict[str, Any] = dict(ext_map.get(product_id) or {})

        if "name" in data and data["name"] is not None:
            new_name = str(data["name"]).strip()
            if not new_name:
                raise ValueError("Product name cannot be empty.")
            if new_name.lower() != cur_norm["name"].lower():
                dup = uow.client.table("loan_products").select("product_id").ilike("name", new_name).neq("product_id", product_id).limit(1).execute()
                if getattr(dup, "data", None):
                    raise ValueError(f"Another product named '{new_name}' already exists.")
            base_updates["name"] = new_name

        if "product_category" in data and data["product_category"] is not None:
            cat = "Asset" if str(data["product_category"]).strip().lower() == "asset" else "Finance"
            ext_updates["product_category"] = cat
        else:
            ext_updates["product_category"] = cur_norm["product_category"]

        is_one_time = bool(data["is_one_time"]) if data.get("is_one_time") is not None else cur_norm["is_one_time"]
        if "repayment_cycle" in data and data["repayment_cycle"] is not None:
            req_cycle = str(data["repayment_cycle"]).strip()
            if req_cycle.lower() == "one-time":
                is_one_time = True
                base_updates["repayment_cycle"] = "Monthly"
            elif req_cycle in ("Daily", "Weekly", "Monthly"):
                is_one_time = bool(data.get("is_one_time", False))
                base_updates["repayment_cycle"] = req_cycle
            else:
                raise ValueError("Repayment cycle must be Daily, Weekly, Monthly, or One-Time.")
        ext_updates["is_one_time"] = is_one_time

        markup_rate = float(data["markup_rate"]) if data.get("markup_rate") is not None else float(cur_norm["markup_rate"])
        cont_rate = float(data["contingency_rate"]) if data.get("contingency_rate") is not None else float(cur_norm["contingency_rate"])
        if markup_rate < 0 or cont_rate < 0:
            raise ValueError("Markup rate and contingency rate cannot be negative.")
        if data.get("markup_rate") is not None or data.get("contingency_rate") is not None:
            total_rate = round(markup_rate + cont_rate, 4)
        elif data.get("interest_rate") is not None:
            total_rate = max(0.0, round(float(data["interest_rate"]), 4))
            cont_rate = min(total_rate, cont_rate)
            markup_rate = max(0.0, round(total_rate - cont_rate, 4))
        else:
            total_rate = float(cur_norm["interest_rate"])

        base_updates["interest_rate"] = total_rate
        ext_updates["markup_rate"] = round(markup_rate, 4)
        ext_updates["contingency_rate"] = round(cont_rate, 4)

        if "installments" in data and data["installments"] is not None:
            inst = max(1, int(data["installments"]))
            base_updates["installments"] = inst
            if data.get("max_term") is None:
                base_updates["max_term"] = max(inst, int(cur_norm.get("max_term") or inst))
        if "max_term" in data and data["max_term"] is not None:
            base_updates["max_term"] = max(1, int(data["max_term"]))

        for int_key in ("rounding_rule", "grace_period", "review_meeting_count"):
            if int_key in data and data[int_key] is not None:
                base_updates[int_key] = max(1 if int_key != "grace_period" else 0, int(data[int_key]))

        for flt_key in ("credit_form_fee", "risk_premium", "processing_fee_rate", "savings_rule", "savings_requirement", "penalties", "eligibility_threshold"):
            if flt_key in data and data[flt_key] is not None:
                base_updates[flt_key] = max(0.0, float(data[flt_key]))

        if "penalty_rule" in data:
            base_updates["penalty_rule"] = data["penalty_rule"]
        if "is_active" in data and data["is_active"] is not None:
            base_updates["is_active"] = bool(data["is_active"])
        if "force_gap_multiple" in data and data["force_gap_multiple"] is not None:
            ext_updates["force_gap_multiple"] = max(0, int(data["force_gap_multiple"]))
        elif "force_gap_multiple" not in ext_updates:
            ext_updates["force_gap_multiple"] = cur_norm["force_gap_multiple"]

        ext_payload = {**base_updates, **ext_updates}
        try:
            uow.client.table("loan_products").update(ext_payload).eq("product_id", product_id).execute()
        except Exception as exc:
            if _is_column_missing_error(exc):
                uow.client.table("loan_products").update(base_updates).eq("product_id", product_id).execute()
            else:
                raise

        _save_product_extension(uow, product_id, ext_updates)
        LoanProductEngine.invalidate_cache()

        res_new = uow.client.table("loan_products").select("*").eq("product_id", product_id).limit(1).execute()
        new_norm = _normalize_product_record(res_new.data[0] if getattr(res_new, "data", None) else {**raw_cur, **base_updates}, ext_updates)
        _record_audit(
            uow,
            actor,
            "SYSTEM_PRODUCT_UPDATE",
            (
                f"Updated loan product '{new_norm['name']}': "
                f"rate {cur_norm['interest_rate']}% ({cur_norm['markup_rate']}%+{cur_norm['contingency_rate']}%) -> "
                f"{new_norm['interest_rate']}% ({new_norm['markup_rate']}%+{new_norm['contingency_rate']}%), "
                f"installments {cur_norm['installments']}->{new_norm['installments']}, active={new_norm['is_active']}. [Forward-only]"
            ),
            "loan_products",
            product_id,
        )
        return new_norm

    @staticmethod
    def set_product_deleted(uow: SupabaseUnitOfWork, actor: CurrentUser, product_id: str, deleted: bool) -> Dict[str, Any]:
        res_cur = uow.client.table("loan_products").select("*").eq("product_id", product_id).limit(1).execute()
        if not getattr(res_cur, "data", None):
            raise ValueError("Loan product not found.")
        row = res_cur.data[0]
        if deleted:
            act_res = uow.client.table("loans").select("loan_id", count="exact").eq("product_id", product_id).in_("status", ["Pending", "Active", "Approved"]).limit(1).execute()
            if int(getattr(act_res, "count", None) or 0) > 0:
                raise ValueError("Cannot delete a loan product with Pending, Approved, or Active loans. Deactivate it instead.")
        now_iso = _utc_now_iso()
        updates = {
            "is_deleted": deleted,
            "is_active": False if deleted else True,
            "deleted_at": now_iso if deleted else None,
            "deleted_by": actor.id if (deleted and _is_valid_uuid(actor.id)) else None,
            "updated_at": now_iso,
        }
        uow.client.table("loan_products").update(updates).eq("product_id", product_id).execute()
        LoanProductEngine.invalidate_cache()
        _record_audit(
            uow,
            actor,
            "SYSTEM_PRODUCT_DELETE" if deleted else "SYSTEM_PRODUCT_RESTORE",
            f"{'Soft-deleted' if deleted else 'Restored'} loan product '{row.get('name')}'.",
            "loan_products",
            product_id,
        )
        return {"success": True, "product_id": product_id, "is_deleted": deleted}

    # -------------------------------------------------------------------------
    # 2. GROUPS MANAGEMENT (SYSTEM-WIDE)
    # -------------------------------------------------------------------------
    @staticmethod
    def list_groups(
        uow: SupabaseUnitOfWork,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        search: Optional[str] = None,
        include_deleted: bool = False,
        limit: int = 100,
        offset: int = 0,
    ) -> Dict[str, Any]:
        q = uow.client.table("groups").select("*", count="exact").order("name")
        if not include_deleted:
            q = q.eq("is_deleted", False)
        if branch_id and branch_id != "ALL":
            q = q.eq("branch_id", branch_id)
        if officer_id and officer_id != "ALL":
            q = q.eq("officer_id", officer_id)
        if search and search.strip():
            s = search.strip()
            q = q.or_(f"name.ilike.%{s}%,group_number.ilike.%{s}%,leader_name.ilike.%{s}%")

        res = q.range(offset, offset + max(1, limit) - 1).execute()
        rows = getattr(res, "data", None) or []
        total = int(getattr(res, "count", None) or len(rows))

        b_map = {str(b["branch_id"]): b["name"] for b in (uow.client.table("branches").select("branch_id, name").execute().data or [])}
        u_res = uow.client.table("app_users").select("id, username, full_name").execute()
        u_map = {str(u["id"]): (u.get("full_name") or u.get("username") or "") for u in (u_res.data or [])}

        # Live member counts per group
        g_ids = [str(r["group_id"]) for r in rows if r.get("group_id")]
        member_counts: Dict[str, int] = {}
        if g_ids:
            try:
                c_res = uow.client.table("clients").select("group_id").in_("group_id", g_ids).eq("is_deleted", False).execute()
                for c in (c_res.data or []):
                    gid = str(c.get("group_id") or "")
                    if gid:
                        member_counts[gid] = member_counts.get(gid, 0) + 1
            except Exception:
                pass

        items = []
        for r in rows:
            gid = str(r.get("group_id") or "")
            bid = str(r.get("branch_id") or "")
            oid = str(r.get("officer_id") or "")
            items.append({
                "group_id": gid,
                "name": r.get("name") or "",
                "group_number": r.get("group_number") or "",
                "meeting_day": r.get("meeting_day") or "",
                "branch_id": bid,
                "branch_name": b_map.get(bid, "Unknown"),
                "officer_id": oid,
                "officer_name": u_map.get(oid, "Unassigned"),
                "leader_name": r.get("leader_name") or "",
                "status": r.get("status") or "Active",
                "member_count": member_counts.get(gid, 0),
                "current_member_sequence": int(r.get("current_member_sequence") or 0),
                "is_deleted": bool(r.get("is_deleted", False)),
            })
        return {"items": items, "total": total, "limit": limit, "offset": offset}

    @staticmethod
    def create_group(uow: SupabaseUnitOfWork, actor: CurrentUser, data: Dict[str, Any]) -> Dict[str, Any]:
        name = str(data.get("name") or "").strip()
        group_num = str(data.get("group_number") or "").strip()
        meeting_day = str(data.get("meeting_day") or "Monday").strip()
        branch_id = str(data.get("branch_id") or "").strip()
        officer_id = str(data.get("officer_id") or "").strip() or None
        leader_name = str(data.get("leader_name") or "").strip() or None
        status_val = str(data.get("status") or "Active").strip()

        if not name or not branch_id:
            raise ValueError("Group name and branch are required.")

        if group_num:
            dup = uow.client.table("groups").select("group_id").eq("branch_id", branch_id).eq("group_number", group_num).eq("is_deleted", False).limit(1).execute()
            if getattr(dup, "data", None):
                raise ValueError(f"Group number '{group_num}' already exists in this branch.")

        gid = str(uuid.uuid4())
        now_iso = _utc_now_iso()
        record = {
            "group_id": gid,
            "name": name,
            "group_number": group_num or None,
            "meeting_day": meeting_day,
            "branch_id": branch_id,
            "officer_id": officer_id,
            "leader_name": leader_name,
            "status": status_val,
            "current_member_sequence": 0,
            "is_deleted": False,
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        uow.client.table("groups").insert(record).execute()
        _record_audit(
            uow,
            actor,
            "SYSTEM_GROUP_CREATE",
            f"Created group '{name}' (#{group_num or 'N/A'}, meeting_day={meeting_day}) in branch {branch_id}.",
            "groups",
            gid,
        )
        return record

    @staticmethod
    def update_group(uow: SupabaseUnitOfWork, actor: CurrentUser, group_id: str, data: Dict[str, Any]) -> Dict[str, Any]:
        res_cur = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        if not getattr(res_cur, "data", None):
            raise ValueError("Group not found.")
        cur = res_cur.data[0]

        updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
        target_branch = str(data.get("branch_id") or cur.get("branch_id") or "")
        for field in ("name", "group_number", "meeting_day", "leader_name", "status"):
            if field in data and data[field] is not None:
                val = str(data[field]).strip()
                if field == "name" and not val:
                    raise ValueError("Group name cannot be empty.")
                updates[field] = val or None
        if "branch_id" in data and data["branch_id"]:
            updates["branch_id"] = str(data["branch_id"]).strip()
        if "officer_id" in data:
            updates["officer_id"] = str(data["officer_id"]).strip() if data["officer_id"] else None

        if updates.get("group_number") and updates["group_number"] != cur.get("group_number"):
            dup = uow.client.table("groups").select("group_id").eq("branch_id", target_branch).eq("group_number", updates["group_number"]).neq("group_id", group_id).eq("is_deleted", False).limit(1).execute()
            if getattr(dup, "data", None):
                raise ValueError(f"Group number '{updates['group_number']}' is already assigned in this branch.")

        uow.client.table("groups").update(updates).eq("group_id", group_id).execute()

        # Optional cascade of officer / branch reassignment to active clients & memberships in this group
        new_officer = updates.get("officer_id", cur.get("officer_id"))
        new_branch = updates.get("branch_id", cur.get("branch_id"))
        if data.get("cascade_members_officer") and (new_officer != cur.get("officer_id") or new_branch != cur.get("branch_id")):
            client_patch: Dict[str, Any] = {"updated_at": _utc_now_iso()}
            if "officer_id" in updates:
                client_patch["officer_id"] = new_officer
            if "branch_id" in updates:
                client_patch["branch_id"] = new_branch
            uow.client.table("clients").update(client_patch).eq("group_id", group_id).eq("is_deleted", False).execute()
            mem_patch: Dict[str, Any] = {}
            if "officer_id" in updates:
                mem_patch["officer_id"] = new_officer
            if "branch_id" in updates:
                mem_patch["branch_id"] = new_branch
            if mem_patch:
                uow.client.table("client_memberships").update(mem_patch).eq("group_id", group_id).is_("end_date", "null").execute()

        _record_audit(
            uow,
            actor,
            "SYSTEM_GROUP_UPDATE",
            f"Updated group '{cur.get('name')}' -> {updates}.",
            "groups",
            group_id,
        )
        res_new = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        return res_new.data[0] if getattr(res_new, "data", None) else {**cur, **updates}

    @staticmethod
    def set_group_deleted(uow: SupabaseUnitOfWork, actor: CurrentUser, group_id: str, deleted: bool) -> Dict[str, Any]:
        res_cur = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        if not getattr(res_cur, "data", None):
            raise ValueError("Group not found.")
        cur = res_cur.data[0]
        if deleted:
            m_res = uow.client.table("clients").select("client_id", count="exact").eq("group_id", group_id).eq("is_deleted", False).limit(1).execute()
            if int(getattr(m_res, "count", None) or 0) > 0:
                raise ValueError("Cannot delete a group that still has active members. Move or reassign members first.")
        now_iso = _utc_now_iso()
        uow.client.table("groups").update({
            "is_deleted": deleted,
            "status": "Inactive" if deleted else "Active",
            "deleted_at": now_iso if deleted else None,
            "deleted_by": actor.id if (deleted and _is_valid_uuid(actor.id)) else None,
            "updated_at": now_iso,
        }).eq("group_id", group_id).execute()
        _record_audit(
            uow,
            actor,
            "SYSTEM_GROUP_DELETE" if deleted else "SYSTEM_GROUP_RESTORE",
            f"{'Soft-deleted' if deleted else 'Restored'} group '{cur.get('name')}'.",
            "groups",
            group_id,
        )
        return {"success": True, "group_id": group_id, "is_deleted": deleted}

    # -------------------------------------------------------------------------
    # 3. MEMBERS (CLIENTS, MEMBERSHIPS & STATUS) MANAGEMENT
    # -------------------------------------------------------------------------
    @staticmethod
    def list_members(
        uow: SupabaseUnitOfWork,
        branch_id: Optional[str] = None,
        group_id: Optional[str] = None,
        status_name: Optional[str] = None,
        search: Optional[str] = None,
        include_deleted: bool = False,
        limit: int = 50,
        offset: int = 0,
    ) -> Dict[str, Any]:
        q = uow.client.table("clients").select("*", count="exact").order("name")
        if not include_deleted:
            q = q.eq("is_deleted", False)
        if branch_id and branch_id != "ALL":
            q = q.eq("branch_id", branch_id)
        if group_id and group_id != "ALL":
            if group_id == "INDIVIDUAL":
                q = q.is_("group_id", "null")
            else:
                q = q.eq("group_id", group_id)
        if status_name and status_name != "ALL":
            q = q.eq("status", status_name)
        if search and search.strip():
            s = search.strip()
            q = q.or_(f"name.ilike.%{s}%,client_code.ilike.%{s}%,phone.ilike.%{s}%")

        res = q.range(offset, offset + max(1, limit) - 1).execute()
        rows = getattr(res, "data", None) or []
        total = int(getattr(res, "count", None) or len(rows))

        b_map = {str(b["branch_id"]): b["name"] for b in (uow.client.table("branches").select("branch_id, name").execute().data or [])}
        g_map = {str(g["group_id"]): f"{g['name']} (#{g.get('group_number') or '-'})" for g in (uow.client.table("groups").select("group_id, name, group_number").execute().data or [])}
        u_map = {str(u["id"]): (u.get("full_name") or u.get("username") or "") for u in (uow.client.table("app_users").select("id, username, full_name").execute().data or [])}

        # Active loan counts for returned batch
        c_ids = [str(c["client_id"]) for c in rows if c.get("client_id")]
        active_loans_by_client: Dict[str, int] = {}
        if c_ids:
            try:
                l_res = uow.client.table("loans").select("client_id, status").in_("client_id", c_ids).eq("is_deleted", False).execute()
                for l in (l_res.data or []):
                    if str(l.get("status") or "").lower() in ("active", "pending", "approved"):
                        cid = str(l.get("client_id") or "")
                        active_loans_by_client[cid] = active_loans_by_client.get(cid, 0) + 1
            except Exception:
                pass

        items = []
        for c in rows:
            cid = str(c.get("client_id") or "")
            bid = str(c.get("branch_id") or "")
            gid = str(c.get("group_id") or "")
            oid = str(c.get("officer_id") or "")
            items.append({
                "client_id": cid,
                "client_code": c.get("client_code") or "",
                "name": c.get("name") or "",
                "nickname": c.get("nickname") or "",
                "phone": c.get("phone") or "",
                "address": c.get("address") or "",
                "business_type": c.get("business_type") or "",
                "business_address": c.get("business_address") or "",
                "marital_status": c.get("marital_status") or "",
                "gender": c.get("gender") or "",
                "occupation": c.get("occupation") or "",
                "average_monthly_income": float(c.get("average_monthly_income") or 0.0),
                "other_obligations": c.get("other_obligations") or "",
                "id_means": c.get("id_means") or "",
                "id_number": c.get("id_number") or "",
                "branch_id": bid,
                "branch_name": b_map.get(bid, "Unknown"),
                "group_id": gid or None,
                "group_name": g_map.get(gid, "Individual (No Group)") if gid else "Individual (No Group)",
                "officer_id": oid or None,
                "officer_name": u_map.get(oid, "Unassigned") if oid else "Unassigned",
                "status": c.get("status") or "Registered",
                "status_id": str(c.get("status_id") or ""),
                "active_loans_count": active_loans_by_client.get(cid, 0),
                "is_deleted": bool(c.get("is_deleted", False)),
                "registration_date": str(c.get("registration_date") or ""),
            })
        return {"items": items, "total": total, "limit": limit, "offset": offset}

    @staticmethod
    def get_member_detail(uow: SupabaseUnitOfWork, client_id: str) -> Dict[str, Any]:
        c_res = uow.client.table("clients").select("*").eq("client_id", client_id).limit(1).execute()
        if not getattr(c_res, "data", None):
            raise ValueError("Member not found.")
        c = c_res.data[0]

        guar = {}
        try:
            if c.get("next_of_kin") and isinstance(c["next_of_kin"], str) and c["next_of_kin"].strip().startswith("{"):
                guar = json.loads(c["next_of_kin"])
            elif isinstance(c.get("next_of_kin"), dict):
                guar = dict(c["next_of_kin"])
        except Exception:
            guar = {}

        l_res = uow.client.table("loans").select("loan_id, status, loan_amount, active_credit, total_due, product_category, date, disbursement_date, extra_fields, loan_products(name)").eq("client_id", client_id).eq("is_deleted", False).order("created_at", desc=True).limit(10).execute()
        loans = getattr(l_res, "data", None) or []
        if loans:
            le = loans[0].get("extra_fields") or {}
            if not guar.get("full_name") and le.get("guarantor_name"):
                guar = {
                    "full_name": le.get("guarantor_name"),
                    "phone": le.get("guarantor_phone"),
                    "address": le.get("guarantor_home_address"),
                    "occupation": le.get("guarantor_occupation"),
                    "relationship": le.get("guarantor_relationship"),
                }

        return {
            "member": c,
            "guarantor": guar,
            "loans": [
                {
                    "loan_id": str(l.get("loan_id") or ""),
                    "product_name": (l.get("loan_products") or {}).get("name") or (l.get("extra_fields") or {}).get("product_type") or "",
                    "product_category": l.get("product_category") or "Finance",
                    "status": l.get("status") or "",
                    "loan_amount": float(l.get("loan_amount") or 0.0),
                    "active_credit": float(l.get("active_credit") or 0.0),
                    "total_due": float(l.get("total_due") or 0.0),
                    "date": str(l.get("date") or ""),
                }
                for l in loans
            ],
        }

    @staticmethod
    def update_member(
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        client_id: str,
        data: Dict[str, Any],
        is_super_admin: bool = False,
    ) -> Dict[str, Any]:
        c_res = uow.client.table("clients").select("*").eq("client_id", client_id).limit(1).execute()
        if not getattr(c_res, "data", None):
            raise ValueError("Member not found.")
        cur = c_res.data[0]
        now_iso = _utc_now_iso()

        updates: Dict[str, Any] = {"updated_at": now_iso}
        editable_text = (
            "name", "nickname", "phone", "address", "business_type", "business_address",
            "marital_status", "gender", "occupation", "other_obligations", "id_means", "id_number", "client_code",
        )
        for field in editable_text:
            if field in data and data[field] is not None:
                val = str(data[field]).strip()
                if field == "name" and not val:
                    raise ValueError("Member name cannot be empty.")
                updates[field] = val or None

        if "average_monthly_income" in data and data["average_monthly_income"] is not None:
            updates["average_monthly_income"] = max(0.0, float(data["average_monthly_income"]))

        if isinstance(data.get("guarantor"), dict):
            existing_nok = {}
            if isinstance(cur.get("next_of_kin"), str) and cur["next_of_kin"].strip().startswith("{"):
                try:
                    existing_nok = json.loads(cur["next_of_kin"])
                except Exception:
                    existing_nok = {}
            elif isinstance(cur.get("next_of_kin"), dict):
                existing_nok = dict(cur["next_of_kin"])
            existing_nok.update({k: v for k, v in data["guarantor"].items() if v is not None})
            updates["next_of_kin"] = json.dumps(existing_nok)

        # Group / Officer / Branch Reassignment (keeps client_memberships synced cleanly)
        target_branch_id = str(data["branch_id"]).strip() if data.get("branch_id") else str(cur.get("branch_id") or "")
        target_group_id = (
            (str(data["group_id"]).strip() or None)
            if "group_id" in data
            else cur.get("group_id")
        )
        target_officer_id = (
            (str(data["officer_id"]).strip() or None)
            if "officer_id" in data
            else cur.get("officer_id")
        )

        membership_changed = (
            ("branch_id" in data and target_branch_id != str(cur.get("branch_id") or ""))
            or ("group_id" in data and str(target_group_id or "") != str(cur.get("group_id") or ""))
            or ("officer_id" in data and str(target_officer_id or "") != str(cur.get("officer_id") or ""))
        )
        if membership_changed:
            updates["branch_id"] = target_branch_id
            updates["group_id"] = target_group_id
            updates["officer_id"] = target_officer_id

        uow.client.table("clients").update(updates).eq("client_id", client_id).execute()

        if membership_changed:
            today_str = date.today().isoformat()
            uow.client.table("client_memberships").update({"end_date": today_str}).eq("client_id", client_id).is_("end_date", "null").execute()
            uow.client.table("client_memberships").insert({
                "membership_id": str(uuid.uuid4()),
                "client_id": client_id,
                "group_id": target_group_id,
                "branch_id": target_branch_id,
                "officer_id": target_officer_id,
                "start_date": today_str,
                "end_date": None,
            }).execute()

        # Lifecycle Status Transition via authoritative ClientStatusService (BR-CLI-001..007)
        target_status = str(data.get("target_status") or "").strip()
        status_reason = str(data.get("status_reason") or "").strip()
        if target_status and target_status != str(cur.get("status") or ""):
            if not status_reason:
                raise ValueError("A status change reason is required for the audit history trail.")
            if target_status in ClientStatusService.ALLOWED_MANUAL_TARGETS:
                ok = ClientStatusService.transition_status(
                    uow=uow,
                    client_id=client_id,
                    new_status_name=target_status,
                    changed_by=actor.id or actor.username,
                    reason=status_reason,
                    trigger_type="MANUAL",
                )
                if not ok:
                    raise RuntimeError(f"Failed to transition status to '{target_status}'.")
            else:
                # Deeper lifecycle status correction (Registered, Dormant, Completed, Defaulter) reserved for Super Admin
                if not is_super_admin:
                    raise PermissionError(
                        f"Status transition to '{target_status}' is a technical lifecycle override restricted strictly to Super Admin."
                    )
                if target_status in ("Registered", "Completed", "Dormant"):
                    act_loans = uow.client.table("loans").select("loan_id, total_due, active_credit, loan_amount").eq("client_id", client_id).eq("status", "Active").eq("is_deleted", False).execute()
                    if getattr(act_loans, "data", None):
                        raise ValueError(
                            f"Cannot set status to '{target_status}' while member has an Active loan. "
                            "Collect full repayment or reverse the loan first (BR-CLI-003 / BR-CLI-005)."
                        )
                ok = ClientStatusService.transition_status(
                    uow=uow,
                    client_id=client_id,
                    new_status_name=target_status,
                    changed_by=actor.id or actor.username,
                    reason=f"[Super Admin Override] {status_reason}",
                    trigger_type="ADMIN_OVERRIDE",
                )
                if not ok:
                    raise RuntimeError(f"Failed to override status to '{target_status}'.")

        _record_audit(
            uow,
            actor,
            "SYSTEM_MEMBER_UPDATE",
            f"Updated member '{cur.get('name')}' ({cur.get('client_code') or client_id[:8]}): fields={list(updates.keys())}, status={target_status or 'unchanged'}.",
            "clients",
            client_id,
        )
        res_new = uow.client.table("clients").select("*").eq("client_id", client_id).limit(1).execute()
        return res_new.data[0] if getattr(res_new, "data", None) else {**cur, **updates}

    @staticmethod
    def set_member_deleted(uow: SupabaseUnitOfWork, actor: CurrentUser, client_id: str, deleted: bool) -> Dict[str, Any]:
        c_res = uow.client.table("clients").select("*").eq("client_id", client_id).limit(1).execute()
        if not getattr(c_res, "data", None):
            raise ValueError("Member not found.")
        cur = c_res.data[0]
        if deleted:
            act_l = uow.client.table("loans").select("loan_id", count="exact").eq("client_id", client_id).in_("status", ["Active", "Pending", "Approved"]).eq("is_deleted", False).limit(1).execute()
            if int(getattr(act_l, "count", None) or 0) > 0:
                raise ValueError("Cannot delete a member who has Pending or Active loans.")
        now_iso = _utc_now_iso()
        uow.client.table("clients").update({
            "is_deleted": deleted,
            "deleted_at": now_iso if deleted else None,
            "deleted_by": actor.id if (deleted and _is_valid_uuid(actor.id)) else None,
            "updated_at": now_iso,
        }).eq("client_id", client_id).execute()
        _record_audit(
            uow,
            actor,
            "SYSTEM_MEMBER_DELETE" if deleted else "SYSTEM_MEMBER_RESTORE",
            f"{'Soft-deleted' if deleted else 'Restored'} member '{cur.get('name')}'.",
            "clients",
            client_id,
        )
        return {"success": True, "client_id": client_id, "is_deleted": deleted}

    # -------------------------------------------------------------------------
    # 4. INVENTORY & CATALOG COMPLEMENTARY CONTROLS
    # -------------------------------------------------------------------------
    @staticmethod
    def set_inventory_reorder_level(
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        branch_id: str,
        item_id: str,
        reorder_level: int,
    ) -> Dict[str, Any]:
        lvl = max(0, int(reorder_level))
        now_iso = _utc_now_iso()
        existing = uow.client.table("branch_asset_inventory").select("*").eq("branch_id", branch_id).eq("item_id", item_id).limit(1).execute()
        if getattr(existing, "data", None):
            uow.client.table("branch_asset_inventory").update({
                "reorder_level": lvl,
                "updated_at": now_iso,
            }).eq("branch_id", branch_id).eq("item_id", item_id).execute()
        else:
            uow.client.table("branch_asset_inventory").insert({
                "inventory_id": str(uuid.uuid4()),
                "branch_id": branch_id,
                "item_id": item_id,
                "quantity_on_hand": 0,
                "quantity_reserved": 0,
                "reorder_level": lvl,
                "updated_at": now_iso,
            }).execute()
        _record_audit(
            uow,
            actor,
            "SYSTEM_INVENTORY_REORDER_LEVEL",
            f"Updated reorder threshold to {lvl} for SKU {item_id[:8]} at branch {branch_id[:8]}.",
            "branch_asset_inventory",
            item_id,
        )
        return {"success": True, "branch_id": branch_id, "item_id": item_id, "reorder_level": lvl}

    @staticmethod
    def set_catalog_item_active(
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        item_id: str,
        is_active: bool,
    ) -> Dict[str, Any]:
        res = uow.client.table("asset_catalog_items").select("item_id, item_name, sku_code").eq("item_id", item_id).limit(1).execute()
        if not getattr(res, "data", None):
            raise ValueError("Catalog item not found.")
        row = res.data[0]
        uow.client.table("asset_catalog_items").update({
            "is_active": bool(is_active),
            "updated_at": _utc_now_iso(),
        }).eq("item_id", item_id).execute()
        _record_audit(
            uow,
            actor,
            "SYSTEM_CATALOG_TOGGLE",
            f"Set asset SKU '{row.get('item_name')}' ({row.get('sku_code')}) active={bool(is_active)}.",
            "asset_catalog_items",
            item_id,
        )
        return {"success": True, "item_id": item_id, "is_active": bool(is_active)}

    # -------------------------------------------------------------------------
    # 5. BRANCHES & MISC OFFICER GOVERNANCE
    # -------------------------------------------------------------------------
    @staticmethod
    def list_branches_detail(uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
        b_res = uow.client.table("branches").select("*").order("name").execute()
        branches = getattr(b_res, "data", None) or []
        users = _resolve_active_users_and_roles(uow)
        users_by_branch: Dict[str, List[Dict[str, Any]]] = {}
        for u in users:
            users_by_branch.setdefault(u["branch_id"], []).append(u)

        out = []
        for b in branches:
            bid = str(b.get("branch_id") or "")
            misc_id, misc_name = ("", "")
            o_assign = b.get("officer_assignments") or []
            if isinstance(o_assign, list):
                for oa in o_assign:
                    if isinstance(oa, dict) and oa.get("is_misc_savings_manager"):
                        misc_id = str(oa.get("officer_id") or "")
                        misc_name = str(oa.get("full_name") or oa.get("username") or "")
                        break
            if not misc_id:
                for u in users_by_branch.get(bid, []):
                    if u.get("is_misc_savings_manager"):
                        misc_id = u["id"]
                        misc_name = u["full_name"]
                        break
            out.append({
                "branch_id": bid,
                "name": b.get("name") or "",
                "code": b.get("code") or "",
                "zone_id": str(b.get("zone_id") or ""),
                "is_active": bool(b.get("is_active", True)),
                "dormancy_threshold_days": int(b.get("dormancy_threshold_days") or 90),
                "working_days": b.get("working_days") or [],
                "meeting_days": b.get("meeting_days") or [],
                "misc_officer_id": misc_id,
                "misc_officer_name": misc_name,
                "staff_count": len(users_by_branch.get(bid, [])),
            })
        return out

    @staticmethod
    def assign_misc_officer(uow: SupabaseUnitOfWork, actor: CurrentUser, branch_id: str, officer_id: str) -> Dict[str, Any]:
        b_res = uow.client.table("branches").select("*").eq("branch_id", branch_id).limit(1).execute()
        if not getattr(b_res, "data", None):
            raise ValueError("Branch not found.")
        b = b_res.data[0]

        u_res = uow.client.table("app_users").select("id, username, full_name, branch_id, extra_fields").eq("id", officer_id).limit(1).execute()
        if not getattr(u_res, "data", None):
            raise ValueError("Selected officer not found.")
        target_user = u_res.data[0]

        # Clear existing is_misc_savings_manager flag on users in this branch
        br_users = uow.client.table("app_users").select("id, username, extra_fields").eq("branch_id", branch_id).execute()
        for bu in (getattr(br_users, "data", None) or []):
            ext = dict(bu.get("extra_fields") or {})
            if ext.get("is_misc_savings_manager"):
                ext["is_misc_savings_manager"] = False
                uow.client.table("app_users").update({"extra_fields": ext}).eq("id", bu["id"]).execute()
                invalidate_user_session_cache(bu["id"])
                invalidate_user_session_cache(bu.get("username"))

        # Set flag on selected officer
        new_ext = dict(target_user.get("extra_fields") or {})
        new_ext["is_misc_savings_manager"] = True
        uow.client.table("app_users").update({"extra_fields": new_ext}).eq("id", officer_id).execute()
        invalidate_user_session_cache(officer_id)
        invalidate_user_session_cache(target_user.get("username"))

        # Sync branches.officer_assignments cleanly
        existing_assign = [
            dict(oa, is_misc_savings_manager=False)
            for oa in (b.get("officer_assignments") or [])
            if isinstance(oa, dict) and str(oa.get("officer_id") or "") != str(officer_id)
        ]
        existing_assign.append({
            "officer_id": str(officer_id),
            "username": target_user.get("username") or "",
            "full_name": target_user.get("full_name") or target_user.get("username") or "",
            "is_misc_savings_manager": True,
        })
        uow.client.table("branches").update({
            "officer_assignments": existing_assign,
            "updated_at": _utc_now_iso(),
        }).eq("branch_id", branch_id).execute()
        ReferenceCacheService.invalidate_branches()

        _record_audit(
            uow,
            actor,
            "SYSTEM_ASSIGN_MISC_OFFICER",
            f"Designated {target_user.get('full_name') or target_user.get('username')} as Misc Savings Officer for {b.get('name')}.",
            "branches",
            branch_id,
        )
        return {
            "success": True,
            "branch_id": branch_id,
            "misc_officer_id": officer_id,
            "misc_officer_name": target_user.get("full_name") or target_user.get("username"),
        }

    # -------------------------------------------------------------------------
    # 6. SUPER ADMIN EXCLUSIVE TECHNICAL CONTROLS
    # -------------------------------------------------------------------------
    @staticmethod
    def create_branch(uow: SupabaseUnitOfWork, actor: CurrentUser, data: Dict[str, Any]) -> Dict[str, Any]:
        name = str(data.get("name") or "").strip()
        code = str(data.get("code") or "").strip().upper()
        if not name or not code:
            raise ValueError("Branch name and code are required.")
        dup = uow.client.table("branches").select("branch_id").or_(f"name.ilike.{name},code.ilike.{code}").limit(1).execute()
        if getattr(dup, "data", None):
            raise ValueError(f"Branch name '{name}' or code '{code}' already exists.")
        bid = str(uuid.uuid4())
        now_iso = _utc_now_iso()
        record = {
            "branch_id": bid,
            "name": name,
            "code": code,
            "zone_id": data.get("zone_id") or None,
            "is_active": bool(data.get("is_active", True)),
            "dormancy_threshold_days": max(1, int(data.get("dormancy_threshold_days") or 90)),
            "working_days": data.get("working_days") or ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"],
            "meeting_days": data.get("meeting_days") or [],
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        uow.client.table("branches").insert(record).execute()
        ReferenceCacheService.invalidate_branches()
        _record_audit(uow, actor, "SUPERADMIN_BRANCH_CREATE", f"Created branch '{name}' ({code}).", "branches", bid)
        return record

    @staticmethod
    def update_branch_technical(uow: SupabaseUnitOfWork, actor: CurrentUser, branch_id: str, data: Dict[str, Any]) -> Dict[str, Any]:
        b_res = uow.client.table("branches").select("*").eq("branch_id", branch_id).limit(1).execute()
        if not getattr(b_res, "data", None):
            raise ValueError("Branch not found.")
        cur = b_res.data[0]
        updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
        if "name" in data and data["name"] is not None:
            v = str(data["name"]).strip()
            if not v:
                raise ValueError("Branch name cannot be empty.")
            updates["name"] = v
        if "code" in data and data["code"] is not None:
            v = str(data["code"]).strip().upper()
            if not v:
                raise ValueError("Branch code cannot be empty.")
            updates["code"] = v
        if "is_active" in data and data["is_active"] is not None:
            updates["is_active"] = bool(data["is_active"])
        if "dormancy_threshold_days" in data and data["dormancy_threshold_days"] is not None:
            updates["dormancy_threshold_days"] = max(1, int(data["dormancy_threshold_days"]))
        if "working_days" in data and isinstance(data["working_days"], list):
            updates["working_days"] = data["working_days"]
        if "meeting_days" in data and isinstance(data["meeting_days"], list):
            updates["meeting_days"] = data["meeting_days"]

        uow.client.table("branches").update(updates).eq("branch_id", branch_id).execute()
        ReferenceCacheService.invalidate_branches()
        BusinessDateService.invalidate_operational_cache()
        _record_audit(
            uow,
            actor,
            "SUPERADMIN_BRANCH_TECHNICAL_UPDATE",
            f"Updated branch technical settings for '{cur.get('name')}': {updates}.",
            "branches",
            branch_id,
        )
        res_new = uow.client.table("branches").select("*").eq("branch_id", branch_id).limit(1).execute()
        return res_new.data[0] if getattr(res_new, "data", None) else {**cur, **updates}

    @staticmethod
    def list_settings(uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
        res = uow.client.table("settings").select("*").order("key").execute()
        rows = getattr(res, "data", None) or []
        return [
            {
                "key": r.get("key") or "",
                "value": r.get("value") or "",
                "description": r.get("description") or "",
                "updated_at": str(r.get("updated_at") or ""),
                "is_protected": (r.get("key") or "") in _PROTECTED_SETTINGS_KEYS,
            }
            for r in rows
        ]

    @staticmethod
    def upsert_setting(uow: SupabaseUnitOfWork, actor: CurrentUser, key: str, value: str, description: Optional[str] = None) -> Dict[str, Any]:
        clean_key = (key or "").strip()
        if not clean_key:
            raise ValueError("Setting key is required.")
        if clean_key in _PROTECTED_SETTINGS_KEYS:
            raise ValueError(f"Setting '{clean_key}' is managed automatically via Products & Rates.")
        record = {
            "key": clean_key,
            "value": str(value),
            "description": description,
            "updated_at": _utc_now_iso(),
        }
        uow.client.table("settings").upsert(record, on_conflict="key").execute()
        _record_audit(
            uow,
            actor,
            "SUPERADMIN_SETTING_UPSERT",
            f"Updated system setting '{clean_key}' -> '{str(value)[:120]}'.",
            "settings",
            None,
        )
        return record

    @staticmethod
    def inspect_records(
        uow: SupabaseUnitOfWork,
        entity: str,
        branch_id: Optional[str] = None,
        search: Optional[str] = None,
        limit: int = 50,
        offset: int = 0,
    ) -> Dict[str, Any]:
        meta = INSPECTABLE_TABLES.get(entity)
        if not meta:
            raise ValueError(f"Table '{entity}' is not available in the System Record Explorer.")
        safe_limit = min(max(1, int(limit)), 100)
        safe_offset = max(0, int(offset))

        q = uow.client.table(entity).select("*", count="exact").order(meta["order_col"], desc=True)
        if meta["has_branch"] and branch_id and branch_id != "ALL":
            q = q.eq("branch_id", branch_id)
        if search and search.strip() and meta["search_cols"]:
            s = search.strip()
            clauses = []
            for col in meta["search_cols"]:
                if col == "loan_id" and not _is_valid_uuid(s):
                    continue
                clauses.append(f"{col}.ilike.%{s}%")
            if clauses:
                q = q.or_(",".join(clauses))

        res = q.range(safe_offset, safe_offset + safe_limit - 1).execute()
        raw_rows = getattr(res, "data", None) or []
        total = int(getattr(res, "count", None) or len(raw_rows))

        sanitized_rows = []
        columns: List[str] = []
        for row in raw_rows:
            if isinstance(row, dict):
                clean = {k: v for k, v in row.items() if k not in _SCRUBBED_COLUMNS}
                for col in clean.keys():
                    if col not in columns:
                        columns.append(col)
                sanitized_rows.append(clean)

        return {
            "entity": entity,
            "label": meta["label"],
            "total": total,
            "limit": safe_limit,
            "offset": safe_offset,
            "columns": columns,
            "rows": sanitized_rows,
            "read_only": True,
        }

    @staticmethod
    def flush_system_caches(uow: SupabaseUnitOfWork, actor: CurrentUser) -> Dict[str, Any]:
        before_stats = ReferenceCacheService.get_stats()
        ReferenceCacheService.invalidate_all()
        LoanProductEngine.invalidate_cache()
        BusinessDateService.invalidate_operational_cache()
        after_stats = ReferenceCacheService.get_stats()
        _record_audit(
            uow,
            actor,
            "SUPERADMIN_CACHE_FLUSH",
            f"Flushed all backend reference & business date caches (entries {before_stats.get('active_entries', 0)} -> {after_stats.get('active_entries', 0)}).",
            "settings",
            None,
        )
        return {
            "success": True,
            "before": before_stats,
            "after": after_stats,
        }
