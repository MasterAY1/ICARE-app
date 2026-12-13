"""
Branch Stock Inventory, HO Central Warehouse Dispatch & Monthly Stock Report Service
(BIA-BM-STOCK-001 Rev 3 — Option B Phased, HO-Approved Inter-Branch Transfers).

Key invariants enforced:
1. Head Office Central Warehouse is scoped to HO-PROC (never in public.branches).
2. No direct local branch stock purchases; only HO Procurement receives supplier stock.
3. Retail-only visibility for Branch Manager, Credit Officer, and Area Manager
   (wholesale unit_cost_price, margins, profits, and supplier names stripped server-side).
4. Inter-branch transfers initiated by BM require HO Procurement approval before dispatch,
   and all dispatches require destination BM receipt confirmation.
5. Four-eyes maker-checker for physical count adjustments and damage/loss write-offs.
"""
from __future__ import annotations

import calendar
import csv
import io
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Set, Tuple

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.area_manager_service import AreaManagerService
from services.asset_inventory_service import (
    HO_PROC_UNIT_ID,
    AssetInventoryService,
    _compute_pricing_metrics,
    strip_cost_fields,
)
from services.rbac_scope_service import RBACScopeService, UnknownRoleError

_READ_ROLES = {
    "Branch Manager",
    "Area Manager",
    "Account Manager",
    "Procurement Officer",
    "Admin",
    "Director",
    "Auditor",
}
_BRANCH_WRITE_ROLES = {"Branch Manager", "Admin"}

_COST_FIELDS_ALL = (
    "unit_cost_price",
    "unit_cost_snapshot",
    "cost_value",
    "inventory_cost_value",
    "total_inventory_cost_value",
    "has_cost_price",
    "retail_margin_amount",
    "retail_margin_pct",
    "easy_buy_60d_total_profit",
    "easy_buy_120d_total_profit",
    "supplier_name",
)


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _utc_now_iso() -> str:
    return _utc_now().isoformat()


def _is_valid_uuid(val: Optional[str]) -> bool:
    if not val:
        return False
    try:
        uuid.UUID(str(val).strip())
        return True
    except Exception:
        return False


def _sanitize_csv_cell(val: Any) -> Any:
    """Neutralizes CSV formula injection payloads (OWASP CSV Injection Prevention)."""
    if isinstance(val, str) and val and val[0] in ("=", "+", "-", "@", "\t", "\r"):
        return f"'{val}"
    return val


def _is_super_admin_role(raw_role: Optional[str]) -> bool:
    clean = " ".join(str(raw_role or "").strip().upper().replace("_", " ").split())
    return clean in ("SUPER ADMIN", "SUPERADMIN")


def _next_code(prefix: str) -> str:
    return f"{prefix}-{_utc_now().year}-{uuid.uuid4().hex[:6].upper()}"


def _strip_cost_recursive(obj: Any) -> Any:
    if isinstance(obj, list):
        return [_strip_cost_recursive(x) for x in obj]
    if isinstance(obj, dict):
        return {
            k: _strip_cost_recursive(v)
            for k, v in obj.items()
            if k not in _COST_FIELDS_ALL
        }
    return obj


def _parse_iso_dt(raw: Any) -> Optional[datetime]:
    if not raw:
        return None
    if isinstance(raw, datetime):
        return raw if raw.tzinfo else raw.replace(tzinfo=timezone.utc)
    try:
        s = str(raw).strip().replace("Z", "+00:00")
        dt = datetime.fromisoformat(s)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except Exception:
        return None


def _record_audit(
    uow: SupabaseUnitOfWork,
    user: CurrentUser,
    action: str,
    description: str,
    table_name: str,
    record_id: str,
) -> None:
    try:
        uow.client.table("audit_logs").insert(
            {
                "id": str(uuid.uuid4()),
                "user_id": user.id,
                "action": action,
                "description": description,
                "table_name": table_name,
                "record_id": str(record_id),
            }
        ).execute()
    except Exception:
        pass


class BranchStockService:
    """Service layer for Branch Stock Inventory, HO Dispatches, Requisitions, Adjustments & Reports."""

    @classmethod
    def _resolve_scope(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        requested_branch_id: Optional[str] = None,
    ) -> Dict[str, Any]:
        try:
            norm_role = RBACScopeService.normalize_role(current_user.role)
        except UnknownRoleError as exc:
            raise PermissionError(str(exc))

        if norm_role not in _READ_ROLES:
            raise PermissionError(
                f"Role '{current_user.role}' is not authorized to access Branch Stock Inventory."
            )

        raw_branches = fetch_all_paginated(
            uow.client.table("branches").select("branch_id, name, code, is_active, is_operational")
        )
        ops_branches = [
            {
                "branch_id": str(b["branch_id"]),
                "name": str(b.get("name") or "Branch"),
                "code": str(b.get("code") or ""),
            }
            for b in raw_branches
            if b.get("branch_id")
            and b.get("is_active", True) is not False
            and is_operational_branch_row(b)
        ]
        ops_branches.sort(key=lambda b: b["name"].lower())
        ops_map = {b["branch_id"]: b for b in ops_branches}

        is_super = _is_super_admin_role(current_user.role)
        req_bid = (
            str(requested_branch_id).strip()
            if requested_branch_id and str(requested_branch_id).strip().upper() != "ALL"
            else None
        )

        can_branch_write = False
        can_ho_approve = False
        can_see_cost = False
        permitted_branches: List[Dict[str, Any]] = []

        if norm_role == "Branch Manager":
            own_bid = str(current_user.branch_id or "").strip()
            if not own_bid or own_bid not in ops_map:
                raise PermissionError(
                    "Branch Manager must be assigned to an active operational branch."
                )
            if req_bid and req_bid != own_bid:
                raise PermissionError(
                    "Branch Managers can only access stock inventory for their assigned branch."
                )
            permitted_branches = [ops_map[own_bid]]
            selected_bid: Optional[str] = own_bid
            can_branch_write = True
            can_see_cost = False
        elif norm_role == "Area Manager":
            assigned = AreaManagerService.get_assigned_branches(uow, current_user.id)
            assigned_ids = {
                str(ab.get("branch_id") or "") for ab in assigned if ab.get("branch_id")
            }
            permitted_branches = [b for b in ops_branches if b["branch_id"] in assigned_ids]
            if req_bid:
                if req_bid not in assigned_ids or req_bid not in ops_map:
                    raise PermissionError(
                        "Area Managers can only view stock inventory for their supervised branches."
                    )
                selected_bid = req_bid
            else:
                selected_bid = permitted_branches[0]["branch_id"] if permitted_branches else None
            can_see_cost = False
        else:
            permitted_branches = ops_branches
            if req_bid:
                if req_bid not in ops_map:
                    raise LookupError(f"Operational branch '{req_bid}' was not found.")
                selected_bid = req_bid
            else:
                selected_bid = ops_branches[0]["branch_id"] if ops_branches else None

            can_see_cost = True
            if norm_role == "Admin":
                can_branch_write = True
                can_ho_approve = is_super
            elif norm_role == "Procurement Officer":
                can_ho_approve = True

        selected_bname = (
            ops_map[selected_bid]["name"] if selected_bid and selected_bid in ops_map else ""
        )
        return {
            "role": norm_role,
            "is_super_admin": is_super,
            "user_id": str(current_user.id or ""),
            "username": str(current_user.username or current_user.full_name or "USER"),
            "display_name": str(current_user.full_name or current_user.username or "User"),
            "permitted_branches": permitted_branches,
            "permitted_branch_ids": {b["branch_id"] for b in permitted_branches},
            "all_ops_map": ops_map,
            "selected_branch_id": selected_bid,
            "selected_branch_name": selected_bname,
            "can_branch_write": can_branch_write,
            "can_ho_approve": can_ho_approve,
            "can_see_cost": can_see_cost,
            "is_read_only": not can_branch_write and not can_ho_approve,
        }

    @classmethod
    def _load_catalog_maps(
        cls, uow: SupabaseUnitOfWork
    ) -> Tuple[List[Dict[str, Any]], Dict[str, Dict[str, Any]], Dict[str, Dict[str, Any]]]:
        AssetInventoryService._ensure_catalog_seeded_in_db(uow)
        cats = fetch_all_paginated(
            uow.client.table("asset_catalog_items")
            .select("*")
            .eq("is_active", True)
            .order("category")
            .order("sku_code")
        )
        by_id = {str(c["item_id"]): c for c in cats if c.get("item_id")}
        by_sku = {str(c.get("sku_code") or "").upper(): c for c in cats if c.get("sku_code")}
        return cats, by_id, by_sku

    @classmethod
    def _resolve_catalog_item(
        cls,
        key: str,
        by_id: Dict[str, Dict[str, Any]],
        by_sku: Dict[str, Dict[str, Any]],
    ) -> Dict[str, Any]:
        clean = str(key or "").strip()
        item = by_id.get(clean) or by_sku.get(clean.upper())
        if not item:
            raise LookupError(f"Asset catalog item '{key}' was not found.")
        return item

    @classmethod
    def _fetch_branch_inv_map(
        cls, uow: SupabaseUnitOfWork, branch_id: str
    ) -> Dict[str, Dict[str, Any]]:
        rows = fetch_all_paginated(
            uow.client.table("branch_asset_inventory")
            .select("*")
            .eq("branch_id", branch_id)
        )
        return {str(r["item_id"]): r for r in rows if r.get("item_id")}

    @classmethod
    def _fetch_ho_inv_map(
        cls, uow: SupabaseUnitOfWork
    ) -> Dict[str, Dict[str, Any]]:
        rows = AssetInventoryService._safe_optional_rows(
            uow,
            "ho_warehouse_inventory",
            eq_filters={"head_office_unit_id": HO_PROC_UNIT_ID},
        )
        return {str(r["item_id"]): r for r in rows if r.get("item_id")}

    # =========================================================================
    # 1. BRANCH STOCK OVERVIEW & REORDER LEVELS
    # =========================================================================

    @classmethod
    def get_branch_stock(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        category: Optional[str] = None,
        search: Optional[str] = None,
        stock_filter: Optional[str] = None,
        in_stock_only: bool = False,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, branch_id)
        bid = scope["selected_branch_id"]

        if not bid:
            return {
                "branch_id": None,
                "branch_name": "No Assigned Branch",
                "branches": [],
                "all_destination_branches": [
                    b for b in scope["all_ops_map"].values()
                ],
                "categories": [],
                "permissions": {
                    "can_branch_write": False,
                    "can_ho_approve": False,
                    "can_see_cost": scope["can_see_cost"],
                    "is_read_only": True,
                },
                "pending_counts": {
                    "incoming_dispatches": 0,
                    "pending_transfers_out": 0,
                    "open_requisitions": 0,
                    "pending_adjustments": 0,
                },
                "summary": {
                    "total_catalog_skus": 0,
                    "stocked_skus": 0,
                    "low_stock_skus": 0,
                    "out_of_stock_skus": 0,
                    "total_units_on_hand": 0,
                    "total_units_reserved": 0,
                    "total_units_pending_transfer": 0,
                    "total_units_in_transit_out": 0,
                    "total_units_available": 0,
                    "incoming_in_transit_units": 0,
                    "total_inventory_cash_value": 0.0,
                    "total_inventory_easy_buy_60d_value": 0.0,
                    "total_inventory_easy_buy_120d_value": 0.0,
                },
                "items": [],
            }

        catalog = AssetInventoryService.get_branch_asset_catalog(
            uow=uow,
            branch_id=bid,
            branch_name=scope["selected_branch_name"],
            category=category,
            search=search,
            in_stock_only=in_stock_only,
            include_cost_fields=scope["can_see_cost"],
        )

        # Compute full unfiltered branch counts + pending operational counts
        unfiltered = AssetInventoryService.get_branch_asset_catalog(
            uow=uow,
            branch_id=bid,
            branch_name=scope["selected_branch_name"],
            include_cost_fields=scope["can_see_cost"],
        )
        u_items = unfiltered["items"]
        stocked_skus = 0
        low_stock_skus = 0
        out_of_stock_skus = 0
        tot_oh = 0
        tot_rsv = 0
        tot_ptrf = 0
        tot_trout = 0
        tot_avail = 0
        val_cost = 0.0
        for it in u_items:
            oh = int(it.get("quantity_on_hand") or 0)
            rsv = int(it.get("quantity_reserved") or 0)
            ptrf = int(it.get("quantity_pending_transfer") or 0)
            trout = int(it.get("quantity_in_transit_out") or 0)
            av = int(it.get("quantity_available") or 0)
            tot_oh += oh
            tot_rsv += rsv
            tot_ptrf += ptrf
            tot_trout += trout
            tot_avail += av
            if av > 0:
                stocked_skus += 1
            else:
                out_of_stock_skus += 1
            if it.get("is_low_stock"):
                low_stock_skus += 1
            if scope["can_see_cost"]:
                val_cost += oh * float(it.get("unit_cost_price") or 0.0)

        # Apply extra stock_filter cleanly on returned filtered list
        sf = str(stock_filter or "ALL").strip().upper()
        filtered_items = []
        for it in catalog["items"]:
            av = int(it.get("quantity_available") or 0)
            rsv = int(it.get("quantity_reserved") or 0)
            is_low = bool(it.get("is_low_stock"))
            if sf == "IN_STOCK" and av <= 0:
                continue
            if sf == "LOW_STOCK" and not is_low:
                continue
            if sf == "OUT_OF_STOCK" and av > 0:
                continue
            if sf == "RESERVED" and rsv <= 0 and int(it.get("quantity_pending_transfer") or 0) <= 0:
                continue
            filtered_items.append(it)

        dispatches = AssetInventoryService._safe_optional_rows(uow, "stock_dispatches")
        dispatch_lines = AssetInventoryService._safe_optional_rows(uow, "stock_dispatch_lines")
        lines_by_d: Dict[str, List[Dict[str, Any]]] = {}
        for ln in dispatch_lines:
            lines_by_d.setdefault(str(ln.get("dispatch_id") or ""), []).append(ln)

        incoming_cnt = 0
        incoming_units = 0
        pending_trf_out = 0
        for d in dispatches:
            st = str(d.get("status") or "")
            if str(d.get("destination_branch_id") or "") == bid and st == "IN_TRANSIT":
                incoming_cnt += 1
                incoming_units += sum(
                    int(ln.get("quantity_dispatched") or 0)
                    for ln in lines_by_d.get(str(d.get("dispatch_id") or ""), [])
                )
            if (
                str(d.get("source_branch_id") or "") == bid
                and st == "PENDING_HO_APPROVAL"
            ):
                pending_trf_out += 1

        reqs = AssetInventoryService._safe_optional_rows(
            uow, "stock_restock_requisitions", eq_filters={"branch_id": bid}
        )
        open_reqs = sum(
            1
            for r in reqs
            if str(r.get("status") or "") in ("PENDING", "APPROVED", "PARTIALLY_DISPATCHED")
        )
        adjs = AssetInventoryService._safe_optional_rows(
            uow, "stock_adjustment_requests", eq_filters={"branch_id": bid}
        )
        pend_adjs = sum(1 for a in adjs if str(a.get("status") or "") == "PENDING_APPROVAL")

        summary_out = {
            "total_catalog_skus": len(u_items),
            "stocked_skus": stocked_skus,
            "low_stock_skus": low_stock_skus,
            "out_of_stock_skus": out_of_stock_skus,
            "total_units_on_hand": tot_oh,
            "total_units_reserved": tot_rsv,
            "total_units_pending_transfer": tot_ptrf,
            "total_units_in_transit_out": tot_trout,
            "total_units_available": tot_avail,
            "incoming_in_transit_units": incoming_units,
            "total_inventory_cash_value": catalog["summary"]["total_inventory_cash_value"],
            "total_inventory_easy_buy_60d_value": catalog["summary"]["total_inventory_easy_buy_60d_value"],
            "total_inventory_easy_buy_120d_value": catalog["summary"]["total_inventory_easy_buy_120d_value"],
        }
        if scope["can_see_cost"]:
            summary_out["total_inventory_cost_value"] = round(val_cost, 2)

        all_dests = sorted(scope["all_ops_map"].values(), key=lambda x: x["name"].lower())
        # Read-only Head Office Central Warehouse availability for dual-tier visibility
        ho_items_out: List[Dict[str, Any]] = []
        ho_tot_oh = 0
        ho_stocked = 0
        ho_val_cash = 0.0
        try:
            cats_ho, _, _ = cls._load_catalog_maps(uow)
            ho_map = cls._fetch_ho_inv_map(uow)
            for c in cats_ho:
                iid = str(c["item_id"])
                hv = ho_map.get(iid, {})
                oh = int(hv.get("quantity_on_hand") or 0)
                ho_tot_oh += oh
                if oh > 0:
                    ho_stocked += 1
                    cash_p = float(c.get("cash_and_carry_price") or 0.0)
                    ho_val_cash += oh * cash_p
                    ho_items_out.append({
                        "item_id": iid,
                        "sku_code": str(c.get("sku_code") or ""),
                        "category": str(c.get("category") or "UNCATEGORIZED"),
                        "item_name": str(c.get("item_name") or ""),
                        "quantity_on_hand": oh,
                        "quantity_available": oh,
                        "cash_and_carry_price": cash_p,
                        "easy_buy_60d_price": float(c.get("easy_buy_60d_price") or 0.0),
                        "easy_buy_120d_price": float(c.get("easy_buy_120d_price") or 0.0),
                    })
            ho_items_out.sort(key=lambda x: (-x["quantity_on_hand"], x["category"], x["item_name"]))
        except Exception:
            pass

        result = {
            "branch_id": bid,
            "branch_name": scope["selected_branch_name"],
            "branches": scope["permitted_branches"],
            "all_destination_branches": all_dests,
            "categories": [c["category"] for c in catalog["categories"]],
            "permissions": {
                "can_branch_write": scope["can_branch_write"],
                "can_ho_approve": scope["can_ho_approve"],
                "can_see_cost": scope["can_see_cost"],
                "is_read_only": scope["is_read_only"],
            },
            "pending_counts": {
                "incoming_dispatches": incoming_cnt,
                "pending_transfers_out": pending_trf_out,
                "open_requisitions": open_reqs,
                "pending_adjustments": pend_adjs,
            },
            "summary": summary_out,
            "items": filtered_items,
            "ho_available_summary": {
                "unit_name": "Head Office Central Warehouse",
                "stocked_skus": ho_stocked,
                "units_available": ho_tot_oh,
                "inventory_cash_value": round(ho_val_cash, 2),
            },
            "ho_available_items": ho_items_out,
        }
        return result if scope["can_see_cost"] else _strip_cost_recursive(result)

    @classmethod
    def update_branch_reorder_level(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str],
        item_id: str,
        reorder_level: int,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, branch_id)
        if not scope["can_branch_write"]:
            raise PermissionError(
                "Only the assigned Branch Manager or Admin can update branch reorder levels."
            )
        bid = scope["selected_branch_id"]
        if not bid:
            raise ValueError("Target operational branch is required.")
        if int(reorder_level) < 0:
            raise ValueError("Reorder level cannot be negative.")

        _, by_id, by_sku = cls._load_catalog_maps(uow)
        cat = cls._resolve_catalog_item(item_id, by_id, by_sku)
        iid = str(cat["item_id"])
        inv_map = cls._fetch_branch_inv_map(uow, bid)
        cur = inv_map.get(iid, {})
        now_iso = _utc_now_iso()

        uow.client.table("branch_asset_inventory").upsert(
            {
                "branch_id": bid,
                "item_id": iid,
                "quantity_on_hand": int(cur.get("quantity_on_hand") or 0),
                "quantity_reserved": int(cur.get("quantity_reserved") or 0),
                "quantity_pending_transfer": int(cur.get("quantity_pending_transfer") or 0),
                "quantity_in_transit_out": int(cur.get("quantity_in_transit_out") or 0),
                "reorder_level": int(reorder_level),
                "branch_item_alias": cur.get("branch_item_alias"),
                "updated_at": now_iso,
            },
            on_conflict="branch_id,item_id",
        ).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_REORDER_LEVEL_UPDATED",
            f"Updated reorder level for {cat['item_name']} ({cat['sku_code']}) at {scope['selected_branch_name']} to {int(reorder_level)}",
            "branch_asset_inventory",
            bid,
        )

        oh = int(cur.get("quantity_on_hand") or 0)
        rsv = int(cur.get("quantity_reserved") or 0)
        ptrf = int(cur.get("quantity_pending_transfer") or 0)
        avail = max(0, oh - rsv - ptrf)
        out = {
            "success": True,
            "branch_id": bid,
            "branch_name": scope["selected_branch_name"],
            "item_id": iid,
            "sku_code": cat["sku_code"],
            "item_name": cat["item_name"],
            "reorder_level": int(reorder_level),
            "quantity_available": avail,
            "is_low_stock": bool(int(reorder_level) > 0 and avail <= int(reorder_level)),
        }
        return out

    @classmethod
    def get_ho_warehouse_stock(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        category: Optional[str] = None,
        search: Optional[str] = None,
        in_stock_only: bool = False,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_see_cost"]:
            raise PermissionError(
                "Only Head Office authorized roles may inspect Head Office Central Warehouse stock."
            )

        cats, _, _ = cls._load_catalog_maps(uow)
        ho_map = cls._fetch_ho_inv_map(uow)
        cat_filter = str(category or "").strip().upper()
        q_filter = str(search or "").strip().lower()

        items_out: List[Dict[str, Any]] = []
        tot_oh = 0
        tot_transit = 0
        stocked_skus = 0
        low_skus = 0
        val_cost = 0.0
        val_cash = 0.0

        for c in cats:
            iid = str(c["item_id"])
            hv = ho_map.get(iid, {})
            oh = int(hv.get("quantity_on_hand") or 0)
            tr = int(hv.get("quantity_in_transit_out") or 0)
            rl = int(hv.get("reorder_level") or 0)
            pricing = _compute_pricing_metrics(
                c.get("unit_cost_price"),
                c.get("cash_and_carry_price"),
                c.get("easy_buy_60d_price"),
                c.get("easy_buy_120d_price"),
            )
            if oh > 0:
                stocked_skus += 1
            if rl > 0 and oh <= rl:
                low_skus += 1
            tot_oh += oh
            tot_transit += tr
            val_cost += oh * pricing["unit_cost_price"]
            val_cash += oh * pricing["cash_and_carry_price"]

            cat_name = str(c.get("category") or "UNCATEGORIZED")
            if cat_filter and cat_filter != "ALL" and cat_name.upper() != cat_filter:
                continue
            if in_stock_only and oh <= 0:
                continue
            if q_filter:
                hay = f"{c.get('item_name', '')} {c.get('sku_code', '')} {cat_name} {c.get('supplier_name') or ''}".lower()
                if q_filter not in hay:
                    continue

            items_out.append(
                {
                    "item_id": iid,
                    "sku_code": str(c.get("sku_code") or ""),
                    "category": cat_name,
                    "item_name": str(c.get("item_name") or ""),
                    "supplier_name": c.get("supplier_name"),
                    **pricing,
                    "quantity_on_hand": oh,
                    "quantity_in_transit_out": tr,
                    "quantity_available": oh,
                    "reorder_level": rl,
                    "is_low_stock": bool(rl > 0 and oh <= rl),
                }
            )

        items_out.sort(key=lambda x: (0 if x["quantity_on_hand"] > 0 else 1, x["category"], x["item_name"]))
        return {
            "head_office_unit_id": HO_PROC_UNIT_ID,
            "unit_name": "Procurement & Assets",
            "summary": {
                "total_catalog_skus": len(cats),
                "stocked_skus": stocked_skus,
                "low_stock_skus": low_skus,
                "units_on_hand": tot_oh,
                "units_in_transit_out": tot_transit,
                "units_available": tot_oh,
                "inventory_cost_value": round(val_cost, 2),
                "inventory_cash_value": round(val_cash, 2),
            },
            "items": items_out,
        }

    @classmethod
    def get_consolidated_overview(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        category: Optional[str] = None,
        search: Optional[str] = None,
    ) -> Dict[str, Any]:
        """
        Consolidated Head Office + Multi-Branch Stock Inventory overview.
        Accessible by Admin, Procurement Officer, Director, Auditor, Account Manager, and AM (supervised area).
        """
        scope = cls._resolve_scope(uow, current_user)
        if scope["role"] not in ("Admin", "Procurement Officer", "Director", "Auditor", "Account Manager", "Area Manager"):
            raise PermissionError("Only multi-branch or Head Office roles can inspect consolidated stock inventory.")

        cats, by_id, _ = cls._load_catalog_maps(uow)
        ho_map = cls._fetch_ho_inv_map(uow)
        cat_filter = str(category or "").strip().upper()
        q_filter = str(search or "").strip().lower()

        # 1. HO Central Warehouse items & summary
        ho_items: List[Dict[str, Any]] = []
        ho_oh = 0
        ho_transit = 0
        ho_stocked = 0
        ho_val_cash = 0.0
        ho_val_cost = 0.0
        for c in cats:
            iid = str(c["item_id"])
            hv = ho_map.get(iid, {})
            oh = int(hv.get("quantity_on_hand") or 0)
            tr = int(hv.get("quantity_in_transit_out") or 0)
            pricing = _compute_pricing_metrics(
                c.get("unit_cost_price"),
                c.get("cash_and_carry_price"),
                c.get("easy_buy_60d_price"),
                c.get("easy_buy_120d_price"),
            )
            if oh > 0:
                ho_stocked += 1
            ho_oh += oh
            ho_transit += tr
            ho_val_cost += oh * pricing["unit_cost_price"]
            ho_val_cash += oh * pricing["cash_and_carry_price"]

            cat_name = str(c.get("category") or "UNCATEGORIZED")
            if cat_filter and cat_filter != "ALL" and cat_name.upper() != cat_filter:
                continue
            if q_filter and q_filter not in f"{c.get('item_name', '')} {c.get('sku_code', '')} {cat_name}".lower():
                continue
            ho_items.append({
                "item_id": iid,
                "sku_code": str(c.get("sku_code") or ""),
                "category": cat_name,
                "item_name": str(c.get("item_name") or ""),
                **pricing,
                "quantity_on_hand": oh,
                "quantity_in_transit_out": tr,
                "quantity_available": oh,
                "reorder_level": int(hv.get("reorder_level") or 0),
            })
        ho_items.sort(key=lambda x: (-x["quantity_on_hand"], x["category"], x["item_name"]))

        # 2. Per-Branch Stock Summaries (batch query over branch_asset_inventory)
        permitted = scope["permitted_branches"]
        permitted_ids = {b["branch_id"] for b in permitted}
        all_branch_inv = AssetInventoryService._safe_optional_rows(uow, "branch_asset_inventory")
        by_branch_inv: Dict[str, List[dict]] = {bid: [] for bid in permitted_ids}
        for row in all_branch_inv:
            bid_r = str(row.get("branch_id") or "")
            if bid_r in by_branch_inv:
                by_branch_inv[bid_r].append(row)

        dispatches = AssetInventoryService._safe_optional_rows(uow, "stock_dispatches")
        incoming_by_branch: Dict[str, int] = {}
        for d in dispatches:
            if str(d.get("status") or "") == "IN_TRANSIT":
                dest = str(d.get("destination_branch_id") or "")
                if dest in permitted_ids:
                    incoming_by_branch[dest] = incoming_by_branch.get(dest, 0) + 1

        branches_out: List[Dict[str, Any]] = []
        tot_br_oh = 0
        tot_br_resv = 0
        tot_br_avail = 0
        tot_br_cash_val = 0.0
        tot_br_cost_val = 0.0

        for b in permitted:
            bid = b["branch_id"]
            b_rows = by_branch_inv.get(bid, [])
            b_oh = 0
            b_resv = 0
            b_ptrf = 0
            b_avail = 0
            b_stocked = 0
            b_cash_v = 0.0
            b_cost_v = 0.0
            for r in b_rows:
                iid = str(r.get("item_id") or "")
                cat = by_id.get(iid, {})
                cat_name = str(cat.get("category") or "")
                if cat_filter and cat_filter != "ALL" and cat_name.upper() != cat_filter:
                    continue
                if q_filter and q_filter not in f"{cat.get('item_name', '')} {cat.get('sku_code', '')} {cat_name}".lower():
                    continue
                oh = int(r.get("quantity_on_hand") or 0)
                rsv = int(r.get("quantity_reserved") or 0)
                ptrf = int(r.get("quantity_pending_transfer") or 0)
                av = max(0, oh - rsv - ptrf)
                b_oh += oh
                b_resv += rsv
                b_ptrf += ptrf
                b_avail += av
                if av > 0:
                    b_stocked += 1
                cash_p = float(cat.get("cash_and_carry_price") or 0.0)
                cost_p = float(cat.get("unit_cost_price") or 0.0)
                b_cash_v += av * cash_p
                b_cost_v += oh * cost_p

            tot_br_oh += b_oh
            tot_br_resv += b_resv
            tot_br_avail += b_avail
            tot_br_cash_val += b_cash_v
            tot_br_cost_val += b_cost_v

            b_entry = {
                "branch_id": bid,
                "branch_name": b["name"],
                "branch_code": b["code"],
                "stocked_skus": b_stocked,
                "units_on_hand": b_oh,
                "units_reserved": b_resv,
                "units_pending_transfer": b_ptrf,
                "units_available": b_avail,
                "incoming_dispatches": incoming_by_branch.get(bid, 0),
                "inventory_cash_value": round(b_cash_v, 2),
            }
            if scope["can_see_cost"]:
                b_entry["inventory_cost_value"] = round(b_cost_v, 2)
            branches_out.append(b_entry)

        branches_out.sort(key=lambda x: (-x["units_on_hand"], x["branch_name"].lower()))

        ho_summary = {
            "head_office_unit_id": HO_PROC_UNIT_ID,
            "unit_name": "Procurement & Assets",
            "total_catalog_skus": len(cats),
            "stocked_skus": ho_stocked,
            "units_on_hand": ho_oh,
            "units_in_transit_out": ho_transit,
            "units_available": ho_oh,
            "inventory_cash_value": round(ho_val_cash, 2),
        }
        inst_totals = {
            "branches_count": len(branches_out),
            "ho_units_on_hand": ho_oh,
            "branches_units_on_hand": tot_br_oh,
            "branches_units_reserved": tot_br_resv,
            "branches_units_available": tot_br_avail,
            "combined_units_on_hand": ho_oh + tot_br_oh,
            "combined_cash_value": round(ho_val_cash + tot_br_cash_val, 2),
        }
        if scope["can_see_cost"]:
            ho_summary["inventory_cost_value"] = round(ho_val_cost, 2)
            inst_totals["combined_cost_value"] = round(ho_val_cost + tot_br_cost_val, 2)

        payload = {
            "ho_warehouse": {
                "summary": ho_summary,
                "items": ho_items,
            },
            "branches": branches_out,
            "institution_totals": inst_totals,
            "permissions": {
                "can_ho_approve": scope["can_ho_approve"],
                "can_see_cost": scope["can_see_cost"],
            },
        }
        return payload if scope["can_see_cost"] else _strip_cost_recursive(payload)

    @classmethod
    def update_ho_reorder_level(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        item_id: str,
        reorder_level: int,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer / Super Admin may update HO warehouse reorder levels.")
        if int(reorder_level) < 0:
            raise ValueError("Reorder level cannot be negative.")
        _, by_id, by_sku = cls._load_catalog_maps(uow)
        cat = cls._resolve_catalog_item(item_id, by_id, by_sku)
        iid = str(cat["item_id"])
        hv = cls._fetch_ho_inv_map(uow).get(iid, {})
        now_iso = _utc_now_iso()
        uow.client.table("ho_warehouse_inventory").upsert(
            {
                "head_office_unit_id": HO_PROC_UNIT_ID,
                "item_id": iid,
                "quantity_on_hand": int(hv.get("quantity_on_hand") or 0),
                "quantity_in_transit_out": int(hv.get("quantity_in_transit_out") or 0),
                "reorder_level": int(reorder_level),
                "updated_at": now_iso,
            },
            on_conflict="head_office_unit_id,item_id",
        ).execute()
        _record_audit(
            uow,
            current_user,
            "HO_WAREHOUSE_REORDER_UPDATED",
            f"Updated HO Warehouse reorder level for {cat['item_name']} ({cat['sku_code']}) to {int(reorder_level)}",
            "ho_warehouse_inventory",
            iid,
        )
        return {
            "success": True,
            "item_id": iid,
            "sku_code": cat["sku_code"],
            "item_name": cat["item_name"],
            "reorder_level": int(reorder_level),
        }

    # =========================================================================
    # 2. RESTOCK REQUISITIONS (BM REQUESTS -> HO REVIEWS / DISPATCHES)
    # =========================================================================

    @classmethod
    def create_requisition(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, payload.get("branch_id"))
        if not scope["can_branch_write"]:
            raise PermissionError("Only Branch Manager or Admin can submit branch restock requisitions.")
        bid = scope["selected_branch_id"]
        if not bid:
            raise ValueError("Branch is required for requisition.")

        lines_in = payload.get("items") or []
        if not lines_in:
            raise ValueError("At least one stock item is required.")

        _, by_id, by_sku = cls._load_catalog_maps(uow)
        seen_ids: Set[str] = set()
        resolved_lines: List[Dict[str, Any]] = []
        for ln in lines_in:
            cat = cls._resolve_catalog_item(str(ln.get("item_id") or ""), by_id, by_sku)
            iid = str(cat["item_id"])
            if iid in seen_ids:
                raise ValueError(f"Duplicate item '{cat['item_name']}' in requisition.")
            seen_ids.add(iid)
            qty = int(ln.get("quantity_requested") or 0)
            if qty <= 0:
                raise ValueError(f"Requested quantity for '{cat['item_name']}' must exceed 0.")
            resolved_lines.append(
                {
                    "item_id": iid,
                    "quantity_requested": qty,
                    "quantity_approved": 0,
                    "quantity_dispatched": 0,
                    "notes": str(ln.get("notes") or "").strip() or None,
                }
            )

        req_id = str(uuid.uuid4())
        req_code = _next_code("REQ")
        now_iso = _utc_now_iso()
        header = {
            "requisition_id": req_id,
            "requisition_code": req_code,
            "branch_id": bid,
            "status": "PENDING",
            "priority": str(payload.get("priority") or "NORMAL").upper(),
            "requested_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
            "requested_by_name": scope["display_name"],
            "reason": str(payload.get("reason") or "").strip(),
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        uow.client.table("stock_restock_requisitions").insert(header).execute()
        for rl in resolved_lines:
            rl["line_id"] = str(uuid.uuid4())
            rl["requisition_id"] = req_id
            rl["created_at"] = now_iso
        uow.client.table("stock_restock_requisition_lines").insert(resolved_lines).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_REQUISITION_CREATED",
            f"Submitted restock requisition {req_code} for {scope['selected_branch_name']} ({len(resolved_lines)} SKU(s))",
            "stock_restock_requisitions",
            req_id,
        )
        return cls.list_requisitions(uow, current_user, branch_id=bid)

    @classmethod
    def list_requisitions(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        status_filter: Optional[str] = None,
        all_branches: bool = False,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, None if all_branches else branch_id)
        allowed_bids = scope["permitted_branch_ids"]
        target_bid = None if all_branches else (branch_id or scope["selected_branch_id"])

        reqs = AssetInventoryService._safe_optional_rows(uow, "stock_restock_requisitions")
        req_lines = AssetInventoryService._safe_optional_rows(uow, "stock_restock_requisition_lines")
        _, by_id, _ = cls._load_catalog_maps(uow)
        ho_map = cls._fetch_ho_inv_map(uow) if scope["can_ho_approve"] or scope["can_see_cost"] else {}
        all_inv = AssetInventoryService._safe_optional_rows(uow, "branch_asset_inventory")
        inv_idx: Dict[Tuple[str, str], int] = {}
        for iv in all_inv:
            oh = int(iv.get("quantity_on_hand") or 0)
            rsv = int(iv.get("quantity_reserved") or 0)
            ptrf = int(iv.get("quantity_pending_transfer") or 0)
            inv_idx[(str(iv.get("branch_id") or ""), str(iv.get("item_id") or ""))] = max(0, oh - rsv - ptrf)

        lines_by_req: Dict[str, List[Dict[str, Any]]] = {}
        for ln in req_lines:
            rid = str(ln.get("requisition_id") or "")
            iid = str(ln.get("item_id") or "")
            cat = by_id.get(iid, {})
            lines_by_req.setdefault(rid, []).append(
                {
                    "line_id": str(ln.get("line_id") or ""),
                    "item_id": iid,
                    "sku_code": str(cat.get("sku_code") or ""),
                    "item_name": str(cat.get("item_name") or iid),
                    "category": str(cat.get("category") or ""),
                    "quantity_requested": int(ln.get("quantity_requested") or 0),
                    "quantity_approved": int(ln.get("quantity_approved") or 0),
                    "quantity_dispatched": int(ln.get("quantity_dispatched") or 0),
                    "ho_available": int(ho_map.get(iid, {}).get("quantity_on_hand") or 0),
                    "notes": ln.get("notes"),
                }
            )

        sf = str(status_filter or "").strip().upper()
        items_out: List[Dict[str, Any]] = []
        for r in reqs:
            rbid = str(r.get("branch_id") or "")
            if rbid not in allowed_bids:
                continue
            if target_bid and rbid != target_bid:
                continue
            st = str(r.get("status") or "")
            if sf and sf != "ALL" and st.upper() != sf:
                continue
            rid = str(r.get("requisition_id") or "")
            r_lines = lines_by_req.get(rid, [])
            for rl in r_lines:
                rl["branch_available"] = inv_idx.get((rbid, rl["item_id"]), 0)
            b_meta = scope["all_ops_map"].get(rbid, {})
            items_out.append(
                {
                    "requisition_id": rid,
                    "requisition_code": str(r.get("requisition_code") or ""),
                    "branch_id": rbid,
                    "branch_name": str(b_meta.get("name") or "Branch"),
                    "status": st,
                    "priority": str(r.get("priority") or "NORMAL"),
                    "requested_by_name": str(r.get("requested_by_name") or "Staff"),
                    "reason": str(r.get("reason") or ""),
                    "reviewed_by_name": r.get("reviewed_by_name"),
                    "reviewed_at": r.get("reviewed_at"),
                    "review_notes": r.get("review_notes"),
                    "created_at": str(r.get("created_at") or ""),
                    "updated_at": str(r.get("updated_at") or ""),
                    "total_requested_units": sum(x["quantity_requested"] for x in r_lines),
                    "total_approved_units": sum(x["quantity_approved"] for x in r_lines),
                    "total_dispatched_units": sum(x["quantity_dispatched"] for x in r_lines),
                    "lines": r_lines,
                }
            )

        items_out.sort(key=lambda x: x["created_at"], reverse=True)
        return {
            "items": items_out,
            "total": len(items_out),
            "pending_count": sum(1 for x in items_out if x["status"] in ("PENDING", "APPROVED", "PARTIALLY_DISPATCHED")),
        }

    @classmethod
    def review_requisition(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        requisition_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer or Super Admin can approve or reject requisitions.")

        res = (
            uow.client.table("stock_restock_requisitions")
            .select("*")
            .eq("requisition_id", requisition_id)
            .limit(1)
            .execute()
        )
        if not getattr(res, "data", None):
            raise LookupError("Restock requisition was not found.")
        req = res.data[0]
        if str(req.get("status") or "") != "PENDING":
            raise ValueError(f"Requisition is currently '{req.get('status')}' and cannot be reviewed.")

        decision = str(payload.get("decision") or "").strip().upper()
        now_iso = _utc_now_iso()
        notes = str(payload.get("review_notes") or "").strip() or None

        if decision == "REJECT":
            if not notes:
                raise ValueError("Review notes explaining the rejection reason are required.")
            uow.client.table("stock_restock_requisitions").update(
                {
                    "status": "REJECTED",
                    "reviewed_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                    "reviewed_by_name": scope["display_name"],
                    "reviewed_at": now_iso,
                    "review_notes": notes,
                    "updated_at": now_iso,
                }
            ).eq("requisition_id", requisition_id).execute()
            _record_audit(
                uow,
                current_user,
                "STOCK_REQUISITION_REJECTED",
                f"Rejected requisition {req.get('requisition_code')}: {notes}",
                "stock_restock_requisitions",
                requisition_id,
            )
            return {"success": True, "status": "REJECTED", "requisition_id": requisition_id}

        if decision != "APPROVE":
            raise ValueError("Decision must be 'APPROVE' or 'REJECT'.")

        lines_res = (
            uow.client.table("stock_restock_requisition_lines")
            .select("*")
            .eq("requisition_id", requisition_id)
            .execute()
        )
        lines = getattr(lines_res, "data", None) or []
        override_map = {
            str(x.get("item_id")): int(x.get("quantity_approved") or 0)
            for x in (payload.get("approved_lines") or [])
        }
        any_approved = False
        for ln in lines:
            iid = str(ln["item_id"])
            app_qty = override_map.get(iid, int(ln.get("quantity_requested") or 0))
            if app_qty < 0:
                raise ValueError("Approved quantity cannot be negative.")
            if app_qty > 0:
                any_approved = True
            uow.client.table("stock_restock_requisition_lines").update(
                {"quantity_approved": app_qty}
            ).eq("line_id", ln["line_id"]).execute()

        if not any_approved:
            raise ValueError("At least one item must have an approved quantity greater than 0.")

        uow.client.table("stock_restock_requisitions").update(
            {
                "status": "APPROVED",
                "reviewed_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "reviewed_by_name": scope["display_name"],
                "reviewed_at": now_iso,
                "review_notes": notes,
                "updated_at": now_iso,
            }
        ).eq("requisition_id", requisition_id).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_REQUISITION_APPROVED",
            f"Approved requisition {req.get('requisition_code')}",
            "stock_restock_requisitions",
            requisition_id,
        )
        return {"success": True, "status": "APPROVED", "requisition_id": requisition_id}

    @classmethod
    def cancel_requisition(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        requisition_id: str,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        res = (
            uow.client.table("stock_restock_requisitions")
            .select("*")
            .eq("requisition_id", requisition_id)
            .limit(1)
            .execute()
        )
        if not getattr(res, "data", None):
            raise LookupError("Restock requisition was not found.")
        req = res.data[0]
        bid = str(req.get("branch_id") or "")
        if bid not in scope["permitted_branch_ids"] or (not scope["can_branch_write"] and not scope["can_ho_approve"]):
            raise PermissionError("You do not have permission to cancel this requisition.")
        if str(req.get("status") or "") != "PENDING":
            raise ValueError(f"Only PENDING requisitions can be cancelled (current status: {req.get('status')}).")

        uow.client.table("stock_restock_requisitions").update(
            {"status": "CANCELLED", "updated_at": _utc_now_iso()}
        ).eq("requisition_id", requisition_id).execute()
        _record_audit(
            uow,
            current_user,
            "STOCK_REQUISITION_CANCELLED",
            f"Cancelled requisition {req.get('requisition_code')}",
            "stock_restock_requisitions",
            requisition_id,
        )
        return {"success": True, "status": "CANCELLED", "requisition_id": requisition_id}

    # =========================================================================
    # 3. WAYBILLED HO DISPATCHES & HO-APPROVED INTER-BRANCH TRANSFERS
    # =========================================================================

    @classmethod
    def create_ho_dispatch(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer or Super Admin can dispatch from HO Central Warehouse.")

        dest_bid = str(payload.get("destination_branch_id") or "").strip()
        if dest_bid not in scope["all_ops_map"]:
            raise ValueError(f"Destination branch '{dest_bid}' was not found among active branches.")
        dest_bname = scope["all_ops_map"][dest_bid]["name"]

        lines_in = payload.get("items") or []
        if not lines_in:
            raise ValueError("At least one item is required for HO dispatch.")

        _, by_id, by_sku = cls._load_catalog_maps(uow)
        ho_map = cls._fetch_ho_inv_map(uow)

        seen_ids: Set[str] = set()
        resolved_lines: List[Dict[str, Any]] = []
        for ln in lines_in:
            cat = cls._resolve_catalog_item(str(ln.get("item_id") or ""), by_id, by_sku)
            iid = str(cat["item_id"])
            if iid in seen_ids:
                raise ValueError(f"Duplicate item '{cat['item_name']}' in dispatch.")
            seen_ids.add(iid)
            qty = int(ln.get("quantity") or 0)
            if qty <= 0:
                raise ValueError(f"Dispatch quantity for '{cat['item_name']}' must exceed 0.")
            hv = ho_map.get(iid, {})
            ho_oh = int(hv.get("quantity_on_hand") or 0)
            if qty > ho_oh:
                raise ValueError(
                    f"Insufficient Head Office Warehouse stock for '{cat['item_name']}': available {ho_oh}, requested {qty}."
                )
            resolved_lines.append(
                {
                    "cat": cat,
                    "ho_row": hv,
                    "item_id": iid,
                    "quantity": qty,
                    "serial_or_warranty_note": str(ln.get("serial_or_warranty_note") or "").strip() or None,
                }
            )

        origin_req_id = str(payload.get("origin_requisition_id") or "").strip() or None
        req_row: Optional[Dict[str, Any]] = None
        if origin_req_id:
            r_res = (
                uow.client.table("stock_restock_requisitions")
                .select("*")
                .eq("requisition_id", origin_req_id)
                .limit(1)
                .execute()
            )
            if not getattr(r_res, "data", None):
                raise LookupError("Linked restock requisition was not found.")
            req_row = r_res.data[0]
            if str(req_row.get("branch_id") or "") != dest_bid:
                raise ValueError("Linked requisition belongs to a different branch.")
            if str(req_row.get("status") or "") in ("REJECTED", "CANCELLED"):
                raise ValueError(f"Cannot dispatch against a {req_row.get('status')} requisition.")

        now_iso = _utc_now_iso()
        dispatch_id = str(uuid.uuid4())
        waybill = str(payload.get("waybill_code") or "").strip().upper() or _next_code("DSP")

        uow.client.table("stock_dispatches").insert(
            {
                "dispatch_id": dispatch_id,
                "waybill_code": waybill,
                "dispatch_type": "HO_TO_BRANCH",
                "source_location_type": "HO_WAREHOUSE",
                "source_branch_id": None,
                "source_ho_unit_id": HO_PROC_UNIT_ID,
                "destination_branch_id": dest_bid,
                "origin_requisition_id": origin_req_id,
                "status": "IN_TRANSIT",
                "courier_info": str(payload.get("courier_info") or "").strip() or None,
                "notes": str(payload.get("notes") or "").strip() or None,
                "requested_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "requested_by_name": scope["display_name"],
                "approved_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "approved_by_name": scope["display_name"],
                "approved_at": now_iso,
                "dispatched_at": now_iso,
                "created_at": now_iso,
                "updated_at": now_iso,
            }
        ).execute()

        line_records: List[Dict[str, Any]] = []
        for rl in resolved_lines:
            cat = rl["cat"]
            hv = rl["ho_row"]
            qty = rl["quantity"]
            iid = rl["item_id"]
            old_oh = int(hv.get("quantity_on_hand") or 0)
            old_tr = int(hv.get("quantity_in_transit_out") or 0)
            new_oh = old_oh - qty
            new_tr = old_tr + qty

            uow.client.table("ho_warehouse_inventory").upsert(
                {
                    "head_office_unit_id": HO_PROC_UNIT_ID,
                    "item_id": iid,
                    "quantity_on_hand": new_oh,
                    "quantity_in_transit_out": new_tr,
                    "reorder_level": int(hv.get("reorder_level") or 0),
                    "updated_at": now_iso,
                },
                on_conflict="head_office_unit_id,item_id",
            ).execute()

            cost_p = round(float(cat.get("unit_cost_price") or 0.0), 2)
            cash_p = round(float(cat.get("cash_and_carry_price") or 0.0), 2)
            line_records.append(
                {
                    "line_id": str(uuid.uuid4()),
                    "dispatch_id": dispatch_id,
                    "item_id": iid,
                    "quantity_dispatched": qty,
                    "quantity_received": 0,
                    "quantity_shortage": 0,
                    "quantity_damaged": 0,
                    "unit_cost_snapshot": cost_p,
                    "unit_cash_price_snapshot": cash_p,
                    "serial_or_warranty_note": rl["serial_or_warranty_note"],
                    "created_at": now_iso,
                }
            )
            uow.client.table("asset_stock_movements").insert(
                {
                    "branch_id": None,
                    "location_type": "HO_WAREHOUSE",
                    "head_office_unit_id": HO_PROC_UNIT_ID,
                    "counterparty_branch_id": dest_bid,
                    "dispatch_id": dispatch_id,
                    "item_id": iid,
                    "movement_type": "HO_DISPATCH_OUT",
                    "quantity_delta": -qty,
                    "reserved_delta": 0,
                    "balance_after": new_oh,
                    "unit_cost_price": cost_p,
                    "unit_cash_price": cash_p,
                    "unit_selling_price": cash_p,
                    "reference_code": waybill,
                    "serial_or_warranty_note": rl["serial_or_warranty_note"],
                    "performed_by": scope["username"],
                    "remarks": f"Dispatched {qty} unit(s) from HO Central Warehouse to {dest_bname} (Waybill {waybill})",
                }
            ).execute()

        uow.client.table("stock_dispatch_lines").insert(line_records).execute()

        if origin_req_id and req_row:
            cls._sync_requisition_dispatched(
                uow,
                origin_req_id,
                {rl["item_id"]: rl["quantity"] for rl in resolved_lines},
                reviewer_id=scope["user_id"],
                reviewer_name=scope["display_name"],
            )

        _record_audit(
            uow,
            current_user,
            "HO_STOCK_DISPATCHED",
            f"Dispatched {sum(x['quantity'] for x in resolved_lines)} unit(s) from HO Warehouse to {dest_bname} (Waybill {waybill})",
            "stock_dispatches",
            dispatch_id,
        )
        return {"success": True, "dispatch_id": dispatch_id, "waybill_code": waybill, "status": "IN_TRANSIT"}

    @classmethod
    def _sync_requisition_dispatched(
        cls,
        uow: SupabaseUnitOfWork,
        requisition_id: str,
        qty_by_item: Dict[str, int],
        reviewer_id: str,
        reviewer_name: str,
    ) -> None:
        lines_res = (
            uow.client.table("stock_restock_requisition_lines")
            .select("*")
            .eq("requisition_id", requisition_id)
            .execute()
        )
        lines = getattr(lines_res, "data", None) or []
        all_done = True
        any_dispatched = False
        for ln in lines:
            iid = str(ln.get("item_id") or "")
            cur_disp = int(ln.get("quantity_dispatched") or 0)
            add_q = int(qty_by_item.get(iid) or 0)
            new_disp = cur_disp + add_q
            req_q = int(ln.get("quantity_requested") or 0)
            app_q = int(ln.get("quantity_approved") or 0)
            target_q = app_q if app_q > 0 else req_q
            if add_q > 0:
                uow.client.table("stock_restock_requisition_lines").update(
                    {
                        "quantity_approved": target_q if app_q == 0 else app_q,
                        "quantity_dispatched": new_disp,
                    }
                ).eq("line_id", ln["line_id"]).execute()
            if new_disp > 0:
                any_dispatched = True
            if new_disp < target_q:
                all_done = False

        if any_dispatched:
            now_iso = _utc_now_iso()
            next_status = "FULFILLED" if all_done else "PARTIALLY_DISPATCHED"
            uow.client.table("stock_restock_requisitions").update(
                {
                    "status": next_status,
                    "reviewed_by_id": reviewer_id if _is_valid_uuid(reviewer_id) else None,
                    "reviewed_by_name": reviewer_name,
                    "reviewed_at": now_iso,
                    "updated_at": now_iso,
                }
            ).eq("requisition_id", requisition_id).execute()

    @classmethod
    def request_inter_branch_transfer(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        req_src = str(payload.get("source_branch_id") or "").strip() or None
        scope = cls._resolve_scope(uow, current_user, req_src)
        auto_dispatch = bool(payload.get("auto_dispatch"))

        if auto_dispatch and not scope["can_ho_approve"]:
            raise PermissionError("Only HO Procurement / Super Admin can bypass HO transfer approval.")
        if not scope["can_branch_write"] and not scope["can_ho_approve"]:
            raise PermissionError("You do not have permission to initiate an inter-branch transfer.")

        src_bid = scope["selected_branch_id"]
        dest_bid = str(payload.get("destination_branch_id") or "").strip()
        if not src_bid or src_bid not in scope["all_ops_map"]:
            raise ValueError("Source branch is required.")
        if not dest_bid or dest_bid not in scope["all_ops_map"]:
            raise ValueError("Destination branch is required.")
        if src_bid == dest_bid:
            raise ValueError("Source and destination branches must be different.")

        src_bname = scope["all_ops_map"][src_bid]["name"]
        dest_bname = scope["all_ops_map"][dest_bid]["name"]

        lines_in = payload.get("items") or []
        if not lines_in:
            raise ValueError("At least one item is required for an inter-branch transfer.")

        _, by_id, by_sku = cls._load_catalog_maps(uow)
        src_inv = cls._fetch_branch_inv_map(uow, src_bid)

        seen_ids: Set[str] = set()
        resolved_lines: List[Dict[str, Any]] = []
        for ln in lines_in:
            cat = cls._resolve_catalog_item(str(ln.get("item_id") or ""), by_id, by_sku)
            iid = str(cat["item_id"])
            if iid in seen_ids:
                raise ValueError(f"Duplicate item '{cat['item_name']}' in transfer.")
            seen_ids.add(iid)
            qty = int(ln.get("quantity") or 0)
            if qty <= 0:
                raise ValueError(f"Transfer quantity for '{cat['item_name']}' must exceed 0.")
            iv = src_inv.get(iid, {})
            oh = int(iv.get("quantity_on_hand") or 0)
            rsv = int(iv.get("quantity_reserved") or 0)
            ptrf = int(iv.get("quantity_pending_transfer") or 0)
            avail = max(0, oh - rsv - ptrf)
            if qty > avail:
                raise ValueError(
                    f"Insufficient available stock for '{cat['item_name']}' at {src_bname}: available {avail}, requested {qty}."
                )
            resolved_lines.append(
                {
                    "cat": cat,
                    "inv": iv,
                    "item_id": iid,
                    "quantity": qty,
                    "serial_or_warranty_note": str(ln.get("serial_or_warranty_note") or "").strip() or None,
                }
            )

        now_iso = _utc_now_iso()
        dispatch_id = str(uuid.uuid4())
        waybill = str(payload.get("waybill_code") or "").strip().upper() or _next_code("TRF")
        status_val = "IN_TRANSIT" if auto_dispatch else "PENDING_HO_APPROVAL"

        header: Dict[str, Any] = {
            "dispatch_id": dispatch_id,
            "waybill_code": waybill,
            "dispatch_type": "INTER_BRANCH",
            "source_location_type": "BRANCH",
            "source_branch_id": src_bid,
            "source_ho_unit_id": None,
            "destination_branch_id": dest_bid,
            "status": status_val,
            "courier_info": str(payload.get("courier_info") or "").strip() or None,
            "notes": str(payload.get("notes") or "").strip(),
            "requested_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
            "requested_by_name": scope["display_name"],
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        if auto_dispatch:
            header["approved_by_id"] = scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None
            header["approved_by_name"] = scope["display_name"]
            header["approved_at"] = now_iso
            header["dispatched_at"] = now_iso

        uow.client.table("stock_dispatches").insert(header).execute()

        line_records: List[Dict[str, Any]] = []
        for rl in resolved_lines:
            cat = rl["cat"]
            iv = rl["inv"]
            qty = rl["quantity"]
            iid = rl["item_id"]
            oh = int(iv.get("quantity_on_hand") or 0)
            rsv = int(iv.get("quantity_reserved") or 0)
            ptrf = int(iv.get("quantity_pending_transfer") or 0)
            tr_out = int(iv.get("quantity_in_transit_out") or 0)
            cost_p = round(float(cat.get("unit_cost_price") or 0.0), 2)
            cash_p = round(float(cat.get("cash_and_carry_price") or 0.0), 2)

            if auto_dispatch:
                new_oh = oh - qty
                new_tr_out = tr_out + qty
                uow.client.table("branch_asset_inventory").upsert(
                    {
                        "branch_id": src_bid,
                        "item_id": iid,
                        "quantity_on_hand": new_oh,
                        "quantity_reserved": rsv,
                        "quantity_pending_transfer": ptrf,
                        "quantity_in_transit_out": new_tr_out,
                        "reorder_level": int(iv.get("reorder_level") or 0),
                        "branch_item_alias": iv.get("branch_item_alias"),
                        "updated_at": now_iso,
                    },
                    on_conflict="branch_id,item_id",
                ).execute()
                uow.client.table("asset_stock_movements").insert(
                    {
                        "branch_id": src_bid,
                        "location_type": "BRANCH",
                        "counterparty_branch_id": dest_bid,
                        "dispatch_id": dispatch_id,
                        "item_id": iid,
                        "movement_type": "TRANSFER_DISPATCH_OUT",
                        "quantity_delta": -qty,
                        "reserved_delta": 0,
                        "balance_after": new_oh,
                        "unit_cost_price": cost_p,
                        "unit_cash_price": cash_p,
                        "unit_selling_price": cash_p,
                        "reference_code": waybill,
                        "serial_or_warranty_note": rl["serial_or_warranty_note"],
                        "performed_by": scope["username"],
                        "remarks": f"Dispatched {qty} unit(s) from {src_bname} to {dest_bname} (Waybill {waybill})",
                    }
                ).execute()
            else:
                uow.client.table("branch_asset_inventory").upsert(
                    {
                        "branch_id": src_bid,
                        "item_id": iid,
                        "quantity_on_hand": oh,
                        "quantity_reserved": rsv,
                        "quantity_pending_transfer": ptrf + qty,
                        "quantity_in_transit_out": tr_out,
                        "reorder_level": int(iv.get("reorder_level") or 0),
                        "branch_item_alias": iv.get("branch_item_alias"),
                        "updated_at": now_iso,
                    },
                    on_conflict="branch_id,item_id",
                ).execute()

            line_records.append(
                {
                    "line_id": str(uuid.uuid4()),
                    "dispatch_id": dispatch_id,
                    "item_id": iid,
                    "quantity_dispatched": qty,
                    "quantity_received": 0,
                    "quantity_shortage": 0,
                    "quantity_damaged": 0,
                    "unit_cost_snapshot": cost_p,
                    "unit_cash_price_snapshot": cash_p,
                    "serial_or_warranty_note": rl["serial_or_warranty_note"],
                    "created_at": now_iso,
                }
            )

        uow.client.table("stock_dispatch_lines").insert(line_records).execute()
        _record_audit(
            uow,
            current_user,
            "INTER_BRANCH_TRANSFER_DISPATCHED" if auto_dispatch else "INTER_BRANCH_TRANSFER_REQUESTED",
            f"{'Dispatched' if auto_dispatch else 'Requested'} inter-branch transfer {waybill}: {src_bname} -> {dest_bname}",
            "stock_dispatches",
            dispatch_id,
        )
        return {"success": True, "dispatch_id": dispatch_id, "waybill_code": waybill, "status": status_val}

    @classmethod
    def review_inter_branch_transfer(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        dispatch_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer or Super Admin can approve or reject inter-branch transfers.")

        res_d = (
            uow.client.table("stock_dispatches")
            .select("*")
            .eq("dispatch_id", dispatch_id)
            .limit(1)
            .execute()
        )
        if not getattr(res_d, "data", None):
            raise LookupError("Transfer dispatch record was not found.")
        disp = res_d.data[0]
        if str(disp.get("dispatch_type") or "") != "INTER_BRANCH":
            raise ValueError("Only inter-branch transfer requests go through transfer approval.")
        if str(disp.get("status") or "") != "PENDING_HO_APPROVAL":
            raise ValueError(f"Transfer is currently '{disp.get('status')}' and cannot be reviewed.")

        src_bid = str(disp.get("source_branch_id") or "")
        dest_bid = str(disp.get("destination_branch_id") or "")
        src_bname = scope["all_ops_map"].get(src_bid, {}).get("name", "Source Branch")
        dest_bname = scope["all_ops_map"].get(dest_bid, {}).get("name", "Destination Branch")

        lines = (
            getattr(
                uow.client.table("stock_dispatch_lines")
                .select("*")
                .eq("dispatch_id", dispatch_id)
                .execute(),
                "data",
                None,
            )
            or []
        )
        src_inv = cls._fetch_branch_inv_map(uow, src_bid)
        decision = str(payload.get("decision") or "").strip().upper()
        notes = str(payload.get("approval_notes") or "").strip() or None
        now_iso = _utc_now_iso()

        if decision == "REJECT":
            if not notes:
                raise ValueError("Approval notes explaining the rejection reason are required.")
            for ln in lines:
                iid = str(ln["item_id"])
                qty = int(ln.get("quantity_dispatched") or 0)
                iv = src_inv.get(iid)
                if iv:
                    uow.client.table("branch_asset_inventory").update(
                        {
                            "quantity_pending_transfer": max(0, int(iv.get("quantity_pending_transfer") or 0) - qty),
                            "updated_at": now_iso,
                        }
                    ).eq("inventory_id", iv["inventory_id"]).execute()
            uow.client.table("stock_dispatches").update(
                {
                    "status": "REJECTED_BY_HO",
                    "approved_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                    "approved_by_name": scope["display_name"],
                    "approved_at": now_iso,
                    "approval_notes": notes,
                    "updated_at": now_iso,
                }
            ).eq("dispatch_id", dispatch_id).execute()
            _record_audit(
                uow,
                current_user,
                "INTER_BRANCH_TRANSFER_REJECTED",
                f"Rejected inter-branch transfer {disp.get('waybill_code')}: {notes}",
                "stock_dispatches",
                dispatch_id,
            )
            return {"success": True, "status": "REJECTED_BY_HO", "dispatch_id": dispatch_id}

        if decision != "APPROVE_AND_DISPATCH":
            raise ValueError("Decision must be 'APPROVE_AND_DISPATCH' or 'REJECT'.")

        # Validate live source stock first
        for ln in lines:
            iid = str(ln["item_id"])
            qty = int(ln.get("quantity_dispatched") or 0)
            iv = src_inv.get(iid, {})
            oh = int(iv.get("quantity_on_hand") or 0)
            rsv = int(iv.get("quantity_reserved") or 0)
            if oh - rsv < qty:
                raise ValueError(
                    f"Source branch {src_bname} no longer has sufficient non-reserved units ({oh - rsv} left, {qty} needed)."
                )

        _, by_id, _ = cls._load_catalog_maps(uow)
        for ln in lines:
            iid = str(ln["item_id"])
            qty = int(ln.get("quantity_dispatched") or 0)
            iv = src_inv[iid]
            oh = int(iv.get("quantity_on_hand") or 0)
            ptrf = int(iv.get("quantity_pending_transfer") or 0)
            tr_out = int(iv.get("quantity_in_transit_out") or 0)
            new_oh = oh - qty
            uow.client.table("branch_asset_inventory").update(
                {
                    "quantity_on_hand": new_oh,
                    "quantity_pending_transfer": max(0, ptrf - qty),
                    "quantity_in_transit_out": tr_out + qty,
                    "updated_at": now_iso,
                }
            ).eq("inventory_id", iv["inventory_id"]).execute()

            cat = by_id.get(iid, {})
            cost_p = round(float(cat.get("unit_cost_price") or ln.get("unit_cost_snapshot") or 0.0), 2)
            cash_p = round(float(cat.get("cash_and_carry_price") or ln.get("unit_cash_price_snapshot") or 0.0), 2)
            uow.client.table("asset_stock_movements").insert(
                {
                    "branch_id": src_bid,
                    "location_type": "BRANCH",
                    "counterparty_branch_id": dest_bid,
                    "dispatch_id": dispatch_id,
                    "item_id": iid,
                    "movement_type": "TRANSFER_DISPATCH_OUT",
                    "quantity_delta": -qty,
                    "reserved_delta": 0,
                    "balance_after": new_oh,
                    "unit_cost_price": cost_p,
                    "unit_cash_price": cash_p,
                    "unit_selling_price": cash_p,
                    "reference_code": disp.get("waybill_code"),
                    "serial_or_warranty_note": ln.get("serial_or_warranty_note"),
                    "performed_by": scope["username"],
                    "remarks": f"HO approved inter-branch transfer {disp.get('waybill_code')} ({src_bname} -> {dest_bname})",
                }
            ).execute()

        courier = str(payload.get("courier_info") or disp.get("courier_info") or "").strip() or None
        uow.client.table("stock_dispatches").update(
            {
                "status": "IN_TRANSIT",
                "courier_info": courier,
                "approved_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "approved_by_name": scope["display_name"],
                "approved_at": now_iso,
                "dispatched_at": now_iso,
                "approval_notes": notes,
                "updated_at": now_iso,
            }
        ).eq("dispatch_id", dispatch_id).execute()

        _record_audit(
            uow,
            current_user,
            "INTER_BRANCH_TRANSFER_APPROVED",
            f"Approved & dispatched inter-branch transfer {disp.get('waybill_code')} ({src_bname} -> {dest_bname})",
            "stock_dispatches",
            dispatch_id,
        )
        return {"success": True, "status": "IN_TRANSIT", "dispatch_id": dispatch_id}

    @classmethod
    def cancel_dispatch(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        dispatch_id: str,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        res_d = (
            uow.client.table("stock_dispatches")
            .select("*")
            .eq("dispatch_id", dispatch_id)
            .limit(1)
            .execute()
        )
        if not getattr(res_d, "data", None):
            raise LookupError("Dispatch record was not found.")
        disp = res_d.data[0]
        src_bid = str(disp.get("source_branch_id") or "")
        if str(disp.get("status") or "") != "PENDING_HO_APPROVAL":
            raise ValueError("Only transfers awaiting HO approval can be cancelled.")
        if not scope["can_ho_approve"] and not (scope["can_branch_write"] and src_bid in scope["permitted_branch_ids"]):
            raise PermissionError("You do not have permission to cancel this transfer request.")

        lines = (
            getattr(
                uow.client.table("stock_dispatch_lines")
                .select("*")
                .eq("dispatch_id", dispatch_id)
                .execute(),
                "data",
                None,
            )
            or []
        )
        src_inv = cls._fetch_branch_inv_map(uow, src_bid)
        now_iso = _utc_now_iso()
        for ln in lines:
            iid = str(ln["item_id"])
            qty = int(ln.get("quantity_dispatched") or 0)
            iv = src_inv.get(iid)
            if iv:
                uow.client.table("branch_asset_inventory").update(
                    {
                        "quantity_pending_transfer": max(0, int(iv.get("quantity_pending_transfer") or 0) - qty),
                        "updated_at": now_iso,
                    }
                ).eq("inventory_id", iv["inventory_id"]).execute()

        uow.client.table("stock_dispatches").update(
            {"status": "CANCELLED", "updated_at": now_iso}
        ).eq("dispatch_id", dispatch_id).execute()
        _record_audit(
            uow,
            current_user,
            "INTER_BRANCH_TRANSFER_CANCELLED",
            f"Cancelled transfer request {disp.get('waybill_code')}",
            "stock_dispatches",
            dispatch_id,
        )
        return {"success": True, "status": "CANCELLED", "dispatch_id": dispatch_id}

    @classmethod
    def confirm_dispatch_receipt(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        dispatch_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_branch_write"]:
            raise PermissionError("Only the receiving Branch Manager or Admin can confirm incoming dispatches.")

        res_d = (
            uow.client.table("stock_dispatches")
            .select("*")
            .eq("dispatch_id", dispatch_id)
            .limit(1)
            .execute()
        )
        if not getattr(res_d, "data", None):
            raise LookupError("Dispatch record was not found.")
        disp = res_d.data[0]
        dest_bid = str(disp.get("destination_branch_id") or "")
        if dest_bid not in scope["permitted_branch_ids"]:
            raise PermissionError("You can only confirm dispatches addressed to your assigned branch.")
        if str(disp.get("status") or "") != "IN_TRANSIT":
            raise ValueError(f"Dispatch '{disp.get('waybill_code')}' is currently '{disp.get('status')}', not IN_TRANSIT.")

        src_loc = str(disp.get("source_location_type") or "HO_WAREHOUSE")
        src_bid = str(disp.get("source_branch_id") or "")
        dest_bname = scope["all_ops_map"].get(dest_bid, {}).get("name", "Destination Branch")
        src_label = (
            "Head Office Central Warehouse"
            if src_loc == "HO_WAREHOUSE"
            else scope["all_ops_map"].get(src_bid, {}).get("name", "Source Branch")
        )
        waybill = str(disp.get("waybill_code") or "")

        lines = (
            getattr(
                uow.client.table("stock_dispatch_lines")
                .select("*")
                .eq("dispatch_id", dispatch_id)
                .execute(),
                "data",
                None,
            )
            or []
        )
        _, by_id, _ = cls._load_catalog_maps(uow)
        ho_map = cls._fetch_ho_inv_map(uow) if src_loc == "HO_WAREHOUSE" else {}
        src_inv = cls._fetch_branch_inv_map(uow, src_bid) if src_loc == "BRANCH" and src_bid else {}
        dst_inv = cls._fetch_branch_inv_map(uow, dest_bid)

        action = str(payload.get("action") or "CONFIRM").strip().upper()
        receipt_notes = str(payload.get("receipt_notes") or "").strip() or None
        now_iso = _utc_now_iso()

        if action == "RETURN":
            if not receipt_notes:
                raise ValueError("A return reason note is required when returning a dispatch.")
            for ln in lines:
                iid = str(ln["item_id"])
                qty = int(ln.get("quantity_dispatched") or 0)
                cat = by_id.get(iid, {})
                cost_p = round(float(cat.get("unit_cost_price") or ln.get("unit_cost_snapshot") or 0.0), 2)
                cash_p = round(float(cat.get("cash_and_carry_price") or ln.get("unit_cash_price_snapshot") or 0.0), 2)
                if src_loc == "HO_WAREHOUSE":
                    hv = ho_map.get(iid, {})
                    new_src_oh = int(hv.get("quantity_on_hand") or 0) + qty
                    uow.client.table("ho_warehouse_inventory").upsert(
                        {
                            "head_office_unit_id": HO_PROC_UNIT_ID,
                            "item_id": iid,
                            "quantity_on_hand": new_src_oh,
                            "quantity_in_transit_out": max(0, int(hv.get("quantity_in_transit_out") or 0) - qty),
                            "reorder_level": int(hv.get("reorder_level") or 0),
                            "updated_at": now_iso,
                        },
                        on_conflict="head_office_unit_id,item_id",
                    ).execute()
                    uow.client.table("asset_stock_movements").insert(
                        {
                            "branch_id": None,
                            "location_type": "HO_WAREHOUSE",
                            "head_office_unit_id": HO_PROC_UNIT_ID,
                            "counterparty_branch_id": dest_bid,
                            "dispatch_id": dispatch_id,
                            "item_id": iid,
                            "movement_type": "HO_DISPATCH_RETURNED",
                            "quantity_delta": qty,
                            "reserved_delta": 0,
                            "balance_after": new_src_oh,
                            "unit_cost_price": cost_p,
                            "unit_cash_price": cash_p,
                            "unit_selling_price": cash_p,
                            "reference_code": waybill,
                            "performed_by": scope["username"],
                            "remarks": f"Dispatch {waybill} returned by {dest_bname}: {receipt_notes}",
                        }
                    ).execute()
                else:
                    siv = src_inv.get(iid, {})
                    new_src_oh = int(siv.get("quantity_on_hand") or 0) + qty
                    uow.client.table("branch_asset_inventory").upsert(
                        {
                            "branch_id": src_bid,
                            "item_id": iid,
                            "quantity_on_hand": new_src_oh,
                            "quantity_reserved": int(siv.get("quantity_reserved") or 0),
                            "quantity_pending_transfer": int(siv.get("quantity_pending_transfer") or 0),
                            "quantity_in_transit_out": max(0, int(siv.get("quantity_in_transit_out") or 0) - qty),
                            "reorder_level": int(siv.get("reorder_level") or 0),
                            "branch_item_alias": siv.get("branch_item_alias"),
                            "updated_at": now_iso,
                        },
                        on_conflict="branch_id,item_id",
                    ).execute()
                    uow.client.table("asset_stock_movements").insert(
                        {
                            "branch_id": src_bid,
                            "location_type": "BRANCH",
                            "counterparty_branch_id": dest_bid,
                            "dispatch_id": dispatch_id,
                            "item_id": iid,
                            "movement_type": "DISPATCH_RETURNED",
                            "quantity_delta": qty,
                            "reserved_delta": 0,
                            "balance_after": new_src_oh,
                            "unit_cost_price": cost_p,
                            "unit_cash_price": cash_p,
                            "unit_selling_price": cash_p,
                            "reference_code": waybill,
                            "performed_by": scope["username"],
                            "remarks": f"Transfer {waybill} returned by {dest_bname}: {receipt_notes}",
                        }
                    ).execute()

            uow.client.table("stock_dispatches").update(
                {
                    "status": "RETURNED",
                    "received_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                    "received_by_name": scope["display_name"],
                    "received_at": now_iso,
                    "receipt_notes": receipt_notes,
                    "updated_at": now_iso,
                }
            ).eq("dispatch_id", dispatch_id).execute()
            _record_audit(
                uow,
                current_user,
                "STOCK_DISPATCH_RETURNED",
                f"Returned dispatch {waybill} to {src_label}: {receipt_notes}",
                "stock_dispatches",
                dispatch_id,
            )
            return {"success": True, "status": "RETURNED", "dispatch_id": dispatch_id}

        if action != "CONFIRM":
            raise ValueError("Confirmation action must be 'CONFIRM' or 'RETURN'.")

        line_inputs = {str(x.get("item_id")): x for x in (payload.get("lines") or [])}
        has_variance = False
        parsed_receipts: List[Tuple[Dict[str, Any], int, int, int, Optional[str]]] = []

        for ln in lines:
            iid = str(ln["item_id"])
            disp_qty = int(ln.get("quantity_dispatched") or 0)
            inp = line_inputs.get(iid)
            if inp is None:
                rec_q = disp_qty
                sh_q = 0
                dmg_q = 0
                v_reason = None
            else:
                rec_q = int(inp.get("quantity_received") or 0)
                sh_q = int(inp.get("quantity_shortage") or 0)
                dmg_q = int(inp.get("quantity_damaged") or 0)
                v_reason = str(inp.get("variance_reason") or "").strip() or receipt_notes
            if rec_q < 0 or sh_q < 0 or dmg_q < 0 or (rec_q + sh_q + dmg_q) != disp_qty:
                raise ValueError(
                    f"Receipt counts for item '{by_id.get(iid, {}).get('item_name', iid)}' must add up to dispatched quantity ({disp_qty})."
                )
            if (sh_q + dmg_q) > 0:
                has_variance = True
                if not v_reason:
                    raise ValueError(
                        f"Variance reason is required when shortage or damaged units are reported for '{by_id.get(iid, {}).get('item_name', iid)}'."
                    )
            parsed_receipts.append((ln, rec_q, sh_q, dmg_q, v_reason))

        next_status = "RECEIVED_WITH_VARIANCE" if has_variance else "RECEIVED"

        for ln, rec_q, sh_q, dmg_q, v_reason in parsed_receipts:
            iid = str(ln["item_id"])
            disp_qty = int(ln.get("quantity_dispatched") or 0)
            cat = by_id.get(iid, {})
            cost_p = round(float(cat.get("unit_cost_price") or ln.get("unit_cost_snapshot") or 0.0), 2)
            cash_p = round(float(cat.get("cash_and_carry_price") or ln.get("unit_cash_price_snapshot") or 0.0), 2)

            # Clear source in-transit counter
            if src_loc == "HO_WAREHOUSE":
                hv = ho_map.get(iid, {})
                if hv:
                    q_ho = uow.client.table("ho_warehouse_inventory").update(
                        {
                            "quantity_in_transit_out": max(0, int(hv.get("quantity_in_transit_out") or 0) - disp_qty),
                            "updated_at": now_iso,
                        }
                    )
                    if hv.get("warehouse_inventory_id"):
                        q_ho.eq("warehouse_inventory_id", hv["warehouse_inventory_id"]).execute()
                    else:
                        q_ho.eq("head_office_unit_id", HO_PROC_UNIT_ID).eq("item_id", iid).execute()
            elif src_bid:
                siv = src_inv.get(iid, {})
                if siv:
                    uow.client.table("branch_asset_inventory").update(
                        {
                            "quantity_in_transit_out": max(0, int(siv.get("quantity_in_transit_out") or 0) - disp_qty),
                            "updated_at": now_iso,
                        }
                    ).eq("inventory_id", siv["inventory_id"]).execute()

            uow.client.table("stock_dispatch_lines").update(
                {
                    "quantity_received": rec_q,
                    "quantity_shortage": sh_q,
                    "quantity_damaged": dmg_q,
                    "variance_reason": v_reason,
                }
            ).eq("line_id", ln["line_id"]).execute()

            div = dst_inv.get(iid, {})
            cur_dst_oh = int(div.get("quantity_on_hand") or 0)
            new_dst_oh = cur_dst_oh + rec_q

            if rec_q > 0:
                uow.client.table("branch_asset_inventory").upsert(
                    {
                        "branch_id": dest_bid,
                        "item_id": iid,
                        "quantity_on_hand": new_dst_oh,
                        "quantity_reserved": int(div.get("quantity_reserved") or 0),
                        "quantity_pending_transfer": int(div.get("quantity_pending_transfer") or 0),
                        "quantity_in_transit_out": int(div.get("quantity_in_transit_out") or 0),
                        "reorder_level": int(div.get("reorder_level") or 0),
                        "branch_item_alias": div.get("branch_item_alias"),
                        "updated_at": now_iso,
                    },
                    on_conflict="branch_id,item_id",
                ).execute()
                dst_inv[iid] = {
                    **div,
                    "quantity_on_hand": new_dst_oh,
                }
                mov_type = "HO_DISPATCH_IN" if src_loc == "HO_WAREHOUSE" else "TRANSFER_IN_CONFIRMED"
                uow.client.table("asset_stock_movements").insert(
                    {
                        "branch_id": dest_bid,
                        "location_type": "BRANCH",
                        "counterparty_branch_id": src_bid or None,
                        "dispatch_id": dispatch_id,
                        "item_id": iid,
                        "movement_type": mov_type,
                        "quantity_delta": rec_q,
                        "reserved_delta": 0,
                        "balance_after": new_dst_oh,
                        "unit_cost_price": cost_p,
                        "unit_cash_price": cash_p,
                        "unit_selling_price": cash_p,
                        "reference_code": waybill,
                        "serial_or_warranty_note": ln.get("serial_or_warranty_note"),
                        "performed_by": scope["username"],
                        "remarks": f"Confirmed receipt of {rec_q}/{disp_qty} unit(s) from {src_label} (Waybill {waybill})",
                    }
                ).execute()

            if (sh_q + dmg_q) > 0:
                uow.client.table("asset_stock_movements").insert(
                    {
                        "branch_id": dest_bid,
                        "location_type": "BRANCH",
                        "counterparty_branch_id": src_bid or None,
                        "dispatch_id": dispatch_id,
                        "item_id": iid,
                        "movement_type": "DISPATCH_VARIANCE",
                        "quantity_delta": 0,
                        "reserved_delta": 0,
                        "balance_after": new_dst_oh,
                        "unit_cost_price": cost_p,
                        "unit_cash_price": cash_p,
                        "unit_selling_price": cash_p,
                        "reference_code": waybill,
                        "performed_by": scope["username"],
                        "remarks": f"Dispatch {waybill} variance at {dest_bname}: shortage={sh_q}, damaged={dmg_q}. Reason: {v_reason}",
                    }
                ).execute()

        uow.client.table("stock_dispatches").update(
            {
                "status": next_status,
                "received_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "received_by_name": scope["display_name"],
                "received_at": now_iso,
                "receipt_notes": receipt_notes,
                "updated_at": now_iso,
            }
        ).eq("dispatch_id", dispatch_id).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_DISPATCH_CONFIRMED",
            f"Confirmed dispatch {waybill} at {dest_bname} ({next_status})",
            "stock_dispatches",
            dispatch_id,
        )
        return {"success": True, "status": next_status, "dispatch_id": dispatch_id, "waybill_code": waybill}

    @classmethod
    def list_dispatches(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        direction: Optional[str] = None,
        status_filter: Optional[str] = None,
        all_branches: bool = False,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, None if all_branches else branch_id)
        allowed_bids = scope["permitted_branch_ids"]
        target_bid = None if all_branches else (branch_id or scope["selected_branch_id"])

        disps = AssetInventoryService._safe_optional_rows(uow, "stock_dispatches")
        d_lines = AssetInventoryService._safe_optional_rows(uow, "stock_dispatch_lines")
        _, by_id, _ = cls._load_catalog_maps(uow)
        ho_inv_map = cls._fetch_ho_inv_map(uow)
        all_branch_inv = AssetInventoryService._safe_optional_rows(uow, "branch_asset_inventory")
        br_avail_idx: Dict[Tuple[str, str], int] = {}
        for biv in all_branch_inv:
            oh = int(biv.get("quantity_on_hand") or 0)
            rsv = int(biv.get("quantity_reserved") or 0)
            ptrf = int(biv.get("quantity_pending_transfer") or 0)
            br_avail_idx[(str(biv.get("branch_id") or ""), str(biv.get("item_id") or ""))] = max(0, oh - rsv - ptrf)

        disp_src_meta = {
            str(d.get("dispatch_id") or ""): (
                str(d.get("source_location_type") or "HO_WAREHOUSE"),
                str(d.get("source_branch_id") or ""),
                str(d.get("destination_branch_id") or ""),
            )
            for d in disps
        }

        lines_map: Dict[str, List[Dict[str, Any]]] = {}
        for ln in d_lines:
            did = str(ln.get("dispatch_id") or "")
            iid = str(ln.get("item_id") or "")
            cat = by_id.get(iid, {})
            s_loc, s_bid, d_bid = disp_src_meta.get(did, ("HO_WAREHOUSE", "", ""))
            src_avail = (
                int(ho_inv_map.get(iid, {}).get("quantity_on_hand") or 0)
                if s_loc == "HO_WAREHOUSE"
                else br_avail_idx.get((s_bid, iid), 0)
            )
            dst_avail = br_avail_idx.get((d_bid, iid), 0)
            item_dict: Dict[str, Any] = {
                "line_id": str(ln.get("line_id") or ""),
                "item_id": iid,
                "sku_code": str(cat.get("sku_code") or ""),
                "item_name": str(cat.get("item_name") or iid),
                "category": str(cat.get("category") or ""),
                "quantity_dispatched": int(ln.get("quantity_dispatched") or 0),
                "quantity_received": int(ln.get("quantity_received") or 0),
                "quantity_shortage": int(ln.get("quantity_shortage") or 0),
                "quantity_damaged": int(ln.get("quantity_damaged") or 0),
                "source_available": src_avail,
                "destination_available": dst_avail,
                "unit_cash_price_snapshot": round(float(ln.get("unit_cash_price_snapshot") or 0.0), 2),
                "serial_or_warranty_note": ln.get("serial_or_warranty_note"),
                "variance_reason": ln.get("variance_reason"),
            }
            if scope["can_see_cost"]:
                item_dict["unit_cost_snapshot"] = round(float(ln.get("unit_cost_snapshot") or 0.0), 2)
            lines_map.setdefault(did, []).append(item_dict)

        dir_f = str(direction or "ALL").strip().upper()
        sf = str(status_filter or "").strip().upper()
        items_out: List[Dict[str, Any]] = []

        for d in disps:
            src_bid = str(d.get("source_branch_id") or "")
            dst_bid = str(d.get("destination_branch_id") or "")
            src_loc = str(d.get("source_location_type") or "HO_WAREHOUSE")
            st = str(d.get("status") or "")

            if not all_branches:
                if src_bid not in allowed_bids and dst_bid not in allowed_bids:
                    continue
                if target_bid:
                    if dir_f == "INCOMING" and dst_bid != target_bid:
                        continue
                    elif dir_f == "OUTGOING" and src_bid != target_bid:
                        continue
                    elif dir_f not in ("INCOMING", "OUTGOING") and src_bid != target_bid and dst_bid != target_bid:
                        continue

            if sf and sf != "ALL" and st.upper() != sf:
                continue

            did = str(d.get("dispatch_id") or "")
            dlines = lines_map.get(did, [])
            src_name = (
                "Head Office Central Warehouse"
                if src_loc == "HO_WAREHOUSE"
                else scope["all_ops_map"].get(src_bid, {}).get("name", "Branch")
            )
            dst_name = scope["all_ops_map"].get(dst_bid, {}).get("name", "Branch")

            items_out.append(
                {
                    "dispatch_id": did,
                    "waybill_code": str(d.get("waybill_code") or ""),
                    "dispatch_type": str(d.get("dispatch_type") or "HO_TO_BRANCH"),
                    "source_location_type": src_loc,
                    "source_branch_id": src_bid or None,
                    "source_name": src_name,
                    "destination_branch_id": dst_bid,
                    "destination_name": dst_name,
                    "origin_requisition_id": d.get("origin_requisition_id"),
                    "status": st,
                    "courier_info": d.get("courier_info"),
                    "notes": d.get("notes"),
                    "requested_by_name": d.get("requested_by_name"),
                    "approved_by_name": d.get("approved_by_name"),
                    "approved_at": d.get("approved_at"),
                    "dispatched_at": d.get("dispatched_at"),
                    "approval_notes": d.get("approval_notes"),
                    "received_by_name": d.get("received_by_name"),
                    "received_at": d.get("received_at"),
                    "receipt_notes": d.get("receipt_notes"),
                    "created_at": str(d.get("created_at") or ""),
                    "total_units": sum(x["quantity_dispatched"] for x in dlines),
                    "total_received_units": sum(x["quantity_received"] for x in dlines),
                    "can_confirm": bool(
                        scope["can_branch_write"]
                        and st == "IN_TRANSIT"
                        and dst_bid in allowed_bids
                    ),
                    "can_ho_review": bool(
                        scope["can_ho_approve"]
                        and str(d.get("dispatch_type") or "") == "INTER_BRANCH"
                        and st == "PENDING_HO_APPROVAL"
                    ),
                    "can_cancel": bool(
                        st == "PENDING_HO_APPROVAL"
                        and (scope["can_ho_approve"] or (scope["can_branch_write"] and src_bid in allowed_bids))
                    ),
                    "lines": dlines,
                }
            )

        items_out.sort(key=lambda x: x["created_at"], reverse=True)
        return {
            "items": items_out,
            "total": len(items_out),
            "in_transit_count": sum(1 for x in items_out if x["status"] == "IN_TRANSIT"),
            "pending_ho_count": sum(1 for x in items_out if x["status"] == "PENDING_HO_APPROVAL"),
        }

    # =========================================================================
    # 4. PHYSICAL COUNT & DAMAGE WRITE-OFF REQUESTS (FOUR-EYES)
    # =========================================================================

    @classmethod
    def create_adjustment_request(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, payload.get("branch_id"))
        if not scope["can_branch_write"]:
            raise PermissionError("Only Branch Manager or Admin can submit stock count or damage write-off requests.")
        bid = scope["selected_branch_id"]
        if not bid:
            raise ValueError("Operational branch is required.")

        _, by_id, by_sku = cls._load_catalog_maps(uow)
        cat = cls._resolve_catalog_item(str(payload.get("item_id") or ""), by_id, by_sku)
        iid = str(cat["item_id"])

        inv_map = cls._fetch_branch_inv_map(uow, bid)
        iv = inv_map.get(iid, {})
        sys_qty = int(iv.get("quantity_on_hand") or 0)
        rsv_qty = int(iv.get("quantity_reserved") or 0)
        ptrf_qty = int(iv.get("quantity_pending_transfer") or 0)
        counted = int(payload.get("counted_quantity") or 0)
        req_type = str(payload.get("request_type") or "").strip().upper()
        delta = counted - sys_qty

        if delta == 0:
            raise ValueError("Counted quantity matches current system quantity; no adjustment is needed.")
        if req_type in ("DAMAGE_WRITE_OFF", "LOSS_THEFT", "PHYSICAL_COUNT_SHORTAGE"):
            if delta > 0:
                raise ValueError(f"{req_type} requires counted quantity to be less than current on-hand quantity ({sys_qty}).")
            if counted < (rsv_qty + ptrf_qty):
                raise ValueError(
                    f"Counted quantity ({counted}) cannot drop below units currently held for pending loans/transfers ({rsv_qty + ptrf_qty})."
                )
        elif req_type == "PHYSICAL_COUNT_SURPLUS":
            if delta < 0:
                raise ValueError("PHYSICAL_COUNT_SURPLUS requires counted quantity to exceed current on-hand quantity.")
        else:
            raise ValueError(f"Unsupported adjustment request type: '{req_type}'.")

        req_id = str(uuid.uuid4())
        req_code = _next_code("ADJ")
        now_iso = _utc_now_iso()

        uow.client.table("stock_adjustment_requests").insert(
            {
                "request_id": req_id,
                "request_code": req_code,
                "branch_id": bid,
                "item_id": iid,
                "request_type": req_type,
                "system_quantity": sys_qty,
                "counted_quantity": counted,
                "quantity_delta": delta,
                "reason": str(payload.get("reason") or "").strip(),
                "evidence_note": str(payload.get("evidence_note") or "").strip() or None,
                "status": "PENDING_APPROVAL",
                "requested_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "requested_by_name": scope["display_name"],
                "created_at": now_iso,
                "updated_at": now_iso,
            }
        ).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_ADJUSTMENT_REQUESTED",
            f"Submitted {req_type} request {req_code} for {cat['item_name']} at {scope['selected_branch_name']} (delta={delta:+d})",
            "stock_adjustment_requests",
            req_id,
        )
        return {"success": True, "request_id": req_id, "request_code": req_code, "status": "PENDING_APPROVAL"}

    @classmethod
    def list_adjustment_requests(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        status_filter: Optional[str] = None,
        all_branches: bool = False,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, None if all_branches else branch_id)
        allowed_bids = scope["permitted_branch_ids"]
        target_bid = None if all_branches else (branch_id or scope["selected_branch_id"])

        adjs = AssetInventoryService._safe_optional_rows(uow, "stock_adjustment_requests")
        _, by_id, _ = cls._load_catalog_maps(uow)
        sf = str(status_filter or "").strip().upper()
        items_out: List[Dict[str, Any]] = []

        for a in adjs:
            abid = str(a.get("branch_id") or "")
            if abid not in allowed_bids:
                continue
            if target_bid and abid != target_bid:
                continue
            st = str(a.get("status") or "")
            if sf and sf != "ALL" and st.upper() != sf:
                continue
            iid = str(a.get("item_id") or "")
            cat = by_id.get(iid, {})
            delta = int(a.get("quantity_delta") or 0)
            cash_p = round(float(cat.get("cash_and_carry_price") or 0.0), 2)
            row: Dict[str, Any] = {
                "request_id": str(a.get("request_id") or ""),
                "request_code": str(a.get("request_code") or ""),
                "branch_id": abid,
                "branch_name": scope["all_ops_map"].get(abid, {}).get("name", "Branch"),
                "item_id": iid,
                "sku_code": str(cat.get("sku_code") or ""),
                "item_name": str(cat.get("item_name") or iid),
                "category": str(cat.get("category") or ""),
                "request_type": str(a.get("request_type") or ""),
                "system_quantity": int(a.get("system_quantity") or 0),
                "counted_quantity": int(a.get("counted_quantity") or 0),
                "quantity_delta": delta,
                "retail_impact_value": round(abs(delta) * cash_p, 2),
                "reason": str(a.get("reason") or ""),
                "evidence_note": a.get("evidence_note"),
                "status": st,
                "requested_by_name": str(a.get("requested_by_name") or "Staff"),
                "reviewed_by_name": a.get("reviewed_by_name"),
                "reviewed_at": a.get("reviewed_at"),
                "review_notes": a.get("review_notes"),
                "created_at": str(a.get("created_at") or ""),
                "can_ho_review": bool(scope["can_ho_approve"] and st == "PENDING_APPROVAL"),
                "can_cancel": bool(
                    st == "PENDING_APPROVAL"
                    and (scope["can_branch_write"] or scope["can_ho_approve"])
                ),
            }
            if scope["can_see_cost"]:
                cost_p = round(float(cat.get("unit_cost_price") or 0.0), 2)
                row["unit_cost_price"] = cost_p
                row["cost_value"] = round(abs(delta) * cost_p, 2)
            items_out.append(row)

        items_out.sort(key=lambda x: x["created_at"], reverse=True)
        return {
            "items": items_out,
            "total": len(items_out),
            "pending_count": sum(1 for x in items_out if x["status"] == "PENDING_APPROVAL"),
        }

    @classmethod
    def review_adjustment_request(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        request_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer or Super Admin may approve or reject write-off and count requests.")

        res = (
            uow.client.table("stock_adjustment_requests")
            .select("*")
            .eq("request_id", request_id)
            .limit(1)
            .execute()
        )
        if not getattr(res, "data", None):
            raise LookupError("Stock adjustment request was not found.")
        req = res.data[0]
        if str(req.get("status") or "") != "PENDING_APPROVAL":
            raise ValueError(f"Request is currently '{req.get('status')}' and cannot be reviewed.")

        decision = str(payload.get("decision") or "").strip().upper()
        notes = str(payload.get("review_notes") or "").strip() or None
        now_iso = _utc_now_iso()

        if decision == "REJECT":
            if not notes:
                raise ValueError("Review notes explaining the rejection reason are required.")
            uow.client.table("stock_adjustment_requests").update(
                {
                    "status": "REJECTED",
                    "reviewed_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                    "reviewed_by_name": scope["display_name"],
                    "reviewed_at": now_iso,
                    "review_notes": notes,
                    "updated_at": now_iso,
                }
            ).eq("request_id", request_id).execute()
            _record_audit(
                uow,
                current_user,
                "STOCK_ADJUSTMENT_REJECTED",
                f"Rejected stock adjustment {req.get('request_code')}: {notes}",
                "stock_adjustment_requests",
                request_id,
            )
            return {"success": True, "status": "REJECTED", "request_id": request_id}

        if decision != "APPROVE":
            raise ValueError("Decision must be 'APPROVE' or 'REJECT'.")

        bid = str(req["branch_id"])
        iid = str(req["item_id"])
        delta = int(req.get("quantity_delta") or 0)
        req_type = str(req.get("request_type") or "")
        iv = cls._fetch_branch_inv_map(uow, bid).get(iid, {})
        cur_oh = int(iv.get("quantity_on_hand") or 0)
        rsv = int(iv.get("quantity_reserved") or 0)
        ptrf = int(iv.get("quantity_pending_transfer") or 0)
        new_oh = cur_oh + delta
        if new_oh < (rsv + ptrf):
            raise ValueError(
                f"Cannot apply delta ({delta:+d}): new on-hand ({new_oh}) would drop below reserved/pending transfer units ({rsv + ptrf})."
            )

        _, by_id, _ = cls._load_catalog_maps(uow)
        cat = by_id.get(iid, {})
        cost_p = round(float(cat.get("unit_cost_price") or 0.0), 2)
        cash_p = round(float(cat.get("cash_and_carry_price") or 0.0), 2)

        uow.client.table("branch_asset_inventory").upsert(
            {
                "branch_id": bid,
                "item_id": iid,
                "quantity_on_hand": new_oh,
                "quantity_reserved": rsv,
                "quantity_pending_transfer": ptrf,
                "quantity_in_transit_out": int(iv.get("quantity_in_transit_out") or 0),
                "reorder_level": int(iv.get("reorder_level") or 0),
                "branch_item_alias": iv.get("branch_item_alias"),
                "updated_at": now_iso,
            },
            on_conflict="branch_id,item_id",
        ).execute()

        if req_type in ("DAMAGE_WRITE_OFF", "LOSS_THEFT"):
            mov_type = "DAMAGE_WRITE_OFF"
        elif req_type == "PHYSICAL_COUNT_SHORTAGE":
            mov_type = "COUNT_SHORTAGE"
        else:
            mov_type = "COUNT_SURPLUS"

        uow.client.table("asset_stock_movements").insert(
            {
                "branch_id": bid,
                "location_type": "BRANCH",
                "item_id": iid,
                "movement_type": mov_type,
                "quantity_delta": delta,
                "reserved_delta": 0,
                "balance_after": new_oh,
                "unit_cost_price": cost_p,
                "unit_cash_price": cash_p,
                "unit_selling_price": cash_p,
                "reference_code": str(req.get("request_code") or ""),
                "performed_by": scope["username"],
                "remarks": f"Approved {req_type} ({req.get('request_code')}): {req.get('reason')}",
            }
        ).execute()

        uow.client.table("stock_adjustment_requests").update(
            {
                "status": "APPROVED",
                "reviewed_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "reviewed_by_name": scope["display_name"],
                "reviewed_at": now_iso,
                "review_notes": notes,
                "updated_at": now_iso,
            }
        ).eq("request_id", request_id).execute()

        _record_audit(
            uow,
            current_user,
            "STOCK_ADJUSTMENT_APPROVED",
            f"Approved stock adjustment {req.get('request_code')} ({mov_type}, delta={delta:+d})",
            "stock_adjustment_requests",
            request_id,
        )
        return {"success": True, "status": "APPROVED", "request_id": request_id, "new_on_hand": new_oh}

    @classmethod
    def cancel_adjustment_request(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        request_id: str,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        res = (
            uow.client.table("stock_adjustment_requests")
            .select("*")
            .eq("request_id", request_id)
            .limit(1)
            .execute()
        )
        if not getattr(res, "data", None):
            raise LookupError("Stock adjustment request was not found.")
        req = res.data[0]
        bid = str(req.get("branch_id") or "")
        if bid not in scope["permitted_branch_ids"] or (not scope["can_branch_write"] and not scope["can_ho_approve"]):
            raise PermissionError("You do not have permission to cancel this adjustment request.")
        if str(req.get("status") or "") != "PENDING_APPROVAL":
            raise ValueError("Only pending adjustment requests can be cancelled.")

        uow.client.table("stock_adjustment_requests").update(
            {"status": "CANCELLED", "updated_at": _utc_now_iso()}
        ).eq("request_id", request_id).execute()
        return {"success": True, "status": "CANCELLED", "request_id": request_id}

    # =========================================================================
    # 5. MONTHLY STOCK REPORT (SALE TYPE SPLIT + WORKFLOW + PDF/CSV EXPORT)
    # =========================================================================

    @classmethod
    def _compute_monthly_snapshot(
        cls,
        uow: SupabaseUnitOfWork,
        branch_id: str,
        branch_name: str,
        year: int,
        month: int,
    ) -> Dict[str, Any]:
        period_start = datetime(year, month, 1, 0, 0, 0, tzinfo=timezone.utc)
        if month == 12:
            period_end = datetime(year + 1, 1, 1, 0, 0, 0, tzinfo=timezone.utc)
        else:
            period_end = datetime(year, month + 1, 1, 0, 0, 0, tzinfo=timezone.utc)

        _, by_id, _ = cls._load_catalog_maps(uow)
        inv_map = cls._fetch_branch_inv_map(uow, branch_id)
        movs = fetch_all_paginated(
            uow.client.table("asset_stock_movements")
            .select("*")
            .eq("branch_id", branch_id)
        )

        # Infer Cash & Carry vs Asset Loan for legacy DEDUCT_ON_DISBURSE rows lacking sale_type
        loan_ids_needed = {
            str(m.get("loan_id") or "")
            for m in movs
            if str(m.get("movement_type") or "") == "DEDUCT_ON_DISBURSE"
            and not m.get("sale_type")
            and m.get("loan_id")
        }
        loan_cc_map: Dict[str, bool] = {}
        if loan_ids_needed:
            try:
                loan_rows = fetch_all_paginated(
                    uow.client.table("loans")
                    .select("loan_id, extra_fields")
                    .eq("branch_id", branch_id)
                )
                for lr in loan_rows:
                    lid = str(lr.get("loan_id") or "")
                    if lid in loan_ids_needed:
                        ef = lr.get("extra_fields") or {}
                        pt = str(ef.get("product_type") or "").lower()
                        loan_cc_map[lid] = bool(ef.get("is_one_time") or "cash and carry" in pt or "cash & carry" in pt)
            except Exception:
                pass

        # Rewind live on-hand back to period_end & period_start for exact mathematical identity
        closing_by_item: Dict[str, int] = {iid: int(iv.get("quantity_on_hand") or 0) for iid, iv in inv_map.items()}
        for m in movs:
            if str(m.get("location_type") or "BRANCH") != "BRANCH":
                continue
            dt = _parse_iso_dt(m.get("created_at"))
            if dt and dt >= period_end:
                iid = str(m.get("item_id") or "")
                closing_by_item[iid] = closing_by_item.get(iid, 0) - int(m.get("quantity_delta") or 0)

        opening_by_item: Dict[str, int] = dict(closing_by_item)
        item_buckets: Dict[str, Dict[str, Any]] = {}

        def _ensure_bucket(iid: str) -> Dict[str, Any]:
            if iid not in item_buckets:
                cat = by_id.get(iid, {})
                item_buckets[iid] = {
                    "item_id": iid,
                    "sku_code": str(cat.get("sku_code") or ""),
                    "item_name": str(cat.get("item_name") or iid),
                    "category": str(cat.get("category") or ""),
                    "opening_units": 0,
                    "received_ho_units": 0,
                    "received_branch_units": 0,
                    "transferred_out_units": 0,
                    "sold_asset_loan_units": 0,
                    "sold_asset_loan_retail_value": 0.0,
                    "sold_cash_and_carry_units": 0,
                    "sold_cash_and_carry_retail_value": 0.0,
                    "write_off_and_loss_units": 0,
                    "count_surplus_units": 0,
                    "closing_units": 0,
                    "closing_retail_value": 0.0,
                }
            return item_buckets[iid]

        for m in movs:
            if str(m.get("location_type") or "BRANCH") != "BRANCH":
                continue
            dt = _parse_iso_dt(m.get("created_at"))
            if not dt or dt < period_start or dt >= period_end:
                continue
            iid = str(m.get("item_id") or "")
            qd = int(m.get("quantity_delta") or 0)
            opening_by_item[iid] = opening_by_item.get(iid, 0) - qd
            if qd == 0:
                continue

            bk = _ensure_bucket(iid)
            m_type = str(m.get("movement_type") or "")
            cat = by_id.get(iid, {})
            unit_cash = float(m.get("unit_cash_price") or cat.get("cash_and_carry_price") or 0.0)
            unit_sell = float(m.get("unit_selling_price") or unit_cash or 0.0)

            if m_type in ("HO_DISPATCH_IN", "RESTOCK", "INITIAL_SEED") and qd > 0:
                bk["received_ho_units"] += qd
            elif m_type in ("TRANSFER_IN", "TRANSFER_IN_CONFIRMED", "DISPATCH_RETURNED") and qd > 0:
                bk["received_branch_units"] += qd
            elif m_type in ("COUNT_SURPLUS",) or (m_type == "ADJUSTMENT" and qd > 0):
                bk["count_surplus_units"] += qd
            elif m_type in ("TRANSFER_OUT", "TRANSFER_DISPATCH_OUT") and qd < 0:
                bk["transferred_out_units"] += abs(qd)
            elif m_type == "DEDUCT_ON_DISBURSE" and qd < 0:
                abs_q = abs(qd)
                st_raw = str(m.get("sale_type") or "").upper()
                if not st_raw:
                    lid = str(m.get("loan_id") or "")
                    is_cc = loan_cc_map.get(lid, "cash & carry" in str(m.get("remarks") or "").lower())
                    st_raw = "CASH_AND_CARRY" if is_cc else "ASSET_LOAN"
                if st_raw == "CASH_AND_CARRY":
                    bk["sold_cash_and_carry_units"] += abs_q
                    bk["sold_cash_and_carry_retail_value"] += round(abs_q * (unit_cash or unit_sell), 2)
                else:
                    bk["sold_asset_loan_units"] += abs_q
                    bk["sold_asset_loan_retail_value"] += round(abs_q * (unit_sell or unit_cash), 2)
            elif m_type in ("DAMAGE_WRITE_OFF", "COUNT_SHORTAGE") or (m_type == "ADJUSTMENT" and qd < 0):
                bk["write_off_and_loss_units"] += abs(qd)
            elif qd > 0:
                bk["received_ho_units"] += qd
            else:
                bk["write_off_and_loss_units"] += abs(qd)

        # Ensure all SKUs with opening > 0 or closing > 0 appear
        all_iids = set(item_buckets.keys()) | {k for k, v in opening_by_item.items() if v != 0} | {k for k, v in closing_by_item.items() if v != 0}
        lines_out: List[Dict[str, Any]] = []
        tot_reserved_now = sum(int(iv.get("quantity_reserved") or 0) for iv in inv_map.values())
        tot_ptrf_now = sum(int(iv.get("quantity_pending_transfer") or 0) for iv in inv_map.values())

        for iid in all_iids:
            bk = _ensure_bucket(iid)
            cat = by_id.get(iid, {})
            cash_p = float(cat.get("cash_and_carry_price") or 0.0)
            op_u = int(opening_by_item.get(iid, 0))
            cl_u = int(closing_by_item.get(iid, 0))
            bk["opening_units"] = op_u
            bk["closing_units"] = cl_u
            bk["sold_asset_loan_retail_value"] = round(bk["sold_asset_loan_retail_value"], 2)
            bk["sold_cash_and_carry_retail_value"] = round(bk["sold_cash_and_carry_retail_value"], 2)
            bk["closing_retail_value"] = round(max(0, cl_u) * cash_p, 2)
            lines_out.append(bk)

        lines_out.sort(
            key=lambda x: (
                -(x["sold_asset_loan_units"] + x["sold_cash_and_carry_units"]),
                -x["closing_units"],
                x["item_name"],
            )
        )

        opening_units = sum(x["opening_units"] for x in lines_out)
        rec_ho = sum(x["received_ho_units"] for x in lines_out)
        rec_br = sum(x["received_branch_units"] for x in lines_out)
        trf_out = sum(x["transferred_out_units"] for x in lines_out)
        sold_al = sum(x["sold_asset_loan_units"] for x in lines_out)
        sold_al_val = round(sum(x["sold_asset_loan_retail_value"] for x in lines_out), 2)
        sold_cc = sum(x["sold_cash_and_carry_units"] for x in lines_out)
        sold_cc_val = round(sum(x["sold_cash_and_carry_retail_value"] for x in lines_out), 2)
        wo_units = sum(x["write_off_and_loss_units"] for x in lines_out)
        surplus_units = sum(x["count_surplus_units"] for x in lines_out)
        closing_on_hand = sum(x["closing_units"] for x in lines_out)
        closing_avail = max(0, closing_on_hand - tot_reserved_now - tot_ptrf_now)
        closing_ret_val = round(sum(x["closing_retail_value"] for x in lines_out), 2)

        return {
            "branch_id": branch_id,
            "branch_name": branch_name,
            "year": year,
            "month": month,
            "period_label": f"{calendar.month_name[month]} {year}",
            "opening_units": opening_units,
            "received_ho_units": rec_ho,
            "received_branch_units": rec_br,
            "transferred_out_units": trf_out,
            "sold_asset_loan_units": sold_al,
            "sold_asset_loan_retail_value": sold_al_val,
            "sold_cash_and_carry_units": sold_cc,
            "sold_cash_and_carry_retail_value": sold_cc_val,
            "write_off_and_loss_units": wo_units,
            "count_surplus_units": surplus_units,
            "closing_units_on_hand": closing_on_hand,
            "closing_units_reserved": tot_reserved_now,
            "closing_units_available": closing_avail,
            "closing_retail_value": closing_ret_val,
            "lines": lines_out,
        }

    @classmethod
    def get_monthly_stock_report(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str],
        year: int,
        month: int,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, branch_id)
        bid = scope["selected_branch_id"]
        if not bid:
            raise ValueError("Operational branch is required.")

        snap = cls._compute_monthly_snapshot(uow, bid, scope["selected_branch_name"], year, month)
        existing_rows = AssetInventoryService._safe_optional_rows(
            uow, "branch_monthly_stock_reports", eq_filters={"branch_id": bid}
        )
        rec = next(
            (r for r in existing_rows if int(r.get("year") or 0) == year and int(r.get("month") or 0) == month),
            None,
        )
        if rec and str(rec.get("status") or "") in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED", "LOCKED"):
            snap = {
                **snap,
                "report_id": str(rec.get("report_id") or ""),
                "status": str(rec.get("status") or "DRAFT"),
                "opening_units": int(rec.get("opening_units") or 0),
                "received_ho_units": int(rec.get("received_ho_units") or 0),
                "received_branch_units": int(rec.get("received_branch_units") or 0),
                "transferred_out_units": int(rec.get("transferred_out_units") or 0),
                "sold_asset_loan_units": int(rec.get("sold_asset_loan_units") or 0),
                "sold_asset_loan_retail_value": float(rec.get("sold_asset_loan_retail_value") or 0.0),
                "sold_cash_and_carry_units": int(rec.get("sold_cash_and_carry_units") or 0),
                "sold_cash_and_carry_retail_value": float(rec.get("sold_cash_and_carry_retail_value") or 0.0),
                "write_off_and_loss_units": int(rec.get("write_off_and_loss_units") or 0),
                "count_surplus_units": int(rec.get("count_surplus_units") or 0),
                "closing_units_on_hand": int(rec.get("closing_units_on_hand") or 0),
                "closing_units_reserved": int(rec.get("closing_units_reserved") or 0),
                "closing_units_available": int(rec.get("closing_units_available") or 0),
                "closing_retail_value": float(rec.get("closing_retail_value") or 0.0),
                "lines": rec.get("snapshot_lines") if isinstance(rec.get("snapshot_lines"), list) else snap["lines"],
                "bm_submitted_by_name": rec.get("bm_submitted_by_name"),
                "bm_submitted_at": rec.get("bm_submitted_at"),
                "bm_notes": rec.get("bm_notes"),
                "verified_by_name": rec.get("verified_by_name"),
                "verified_at": rec.get("verified_at"),
                "review_notes": rec.get("review_notes"),
            }
        else:
            snap["report_id"] = str(rec.get("report_id") or "") if rec else None
            snap["status"] = str(rec.get("status") or "DRAFT") if rec else "DRAFT"
            snap["bm_submitted_by_name"] = rec.get("bm_submitted_by_name") if rec else None
            snap["bm_submitted_at"] = rec.get("bm_submitted_at") if rec else None
            snap["bm_notes"] = rec.get("bm_notes") if rec else None
            snap["verified_by_name"] = rec.get("verified_by_name") if rec else None
            snap["verified_at"] = rec.get("verified_at") if rec else None
            snap["review_notes"] = rec.get("review_notes") if rec else None

        snap["can_submit"] = bool(scope["can_branch_write"] and snap["status"] in ("DRAFT", "RETURNED"))
        snap["can_ho_review"] = bool(scope["can_ho_approve"] and snap["status"] in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED"))
        return snap if scope["can_see_cost"] else _strip_cost_recursive(snap)

    @classmethod
    def list_institution_monthly_reports(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        status_filter: Optional[str] = None,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_see_cost"] and scope["role"] != "Area Manager":
            raise PermissionError("Only multi-branch roles can view institution monthly stock reports.")
        rows = AssetInventoryService._safe_optional_rows(uow, "branch_monthly_stock_reports")
        sf = str(status_filter or "").strip().upper()
        out = []
        for r in rows:
            bid = str(r.get("branch_id") or "")
            if bid not in scope["permitted_branch_ids"]:
                continue
            st = str(r.get("status") or "DRAFT")
            if sf and sf != "ALL" and st.upper() != sf:
                continue
            out.append(
                {
                    "report_id": str(r.get("report_id") or ""),
                    "branch_id": bid,
                    "branch_name": scope["all_ops_map"].get(bid, {}).get("name", "Branch"),
                    "year": int(r.get("year") or 0),
                    "month": int(r.get("month") or 0),
                    "period_label": f"{calendar.month_name[int(r.get('month') or 1)]} {int(r.get('year') or 2026)}",
                    "status": st,
                    "opening_units": int(r.get("opening_units") or 0),
                    "received_ho_units": int(r.get("received_ho_units") or 0),
                    "received_branch_units": int(r.get("received_branch_units") or 0),
                    "transferred_out_units": int(r.get("transferred_out_units") or 0),
                    "sold_asset_loan_units": int(r.get("sold_asset_loan_units") or 0),
                    "sold_cash_and_carry_units": int(r.get("sold_cash_and_carry_units") or 0),
                    "write_off_and_loss_units": int(r.get("write_off_and_loss_units") or 0),
                    "count_surplus_units": int(r.get("count_surplus_units") or 0),
                    "closing_units_on_hand": int(r.get("closing_units_on_hand") or 0),
                    "closing_retail_value": float(r.get("closing_retail_value") or 0.0),
                    "bm_submitted_by_name": r.get("bm_submitted_by_name"),
                    "bm_submitted_at": r.get("bm_submitted_at"),
                    "bm_notes": r.get("bm_notes"),
                    "verified_by_name": r.get("verified_by_name"),
                    "verified_at": r.get("verified_at"),
                    "review_notes": r.get("review_notes"),
                    "can_ho_review": bool(scope["can_ho_approve"] and st in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED")),
                }
            )
        out.sort(key=lambda x: (x["year"], x["month"], x["branch_name"]), reverse=True)
        return {"items": out, "total": len(out)}

    @classmethod
    def get_institution_monthly_stock_summary(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        year: int,
        month: int,
    ) -> Dict[str, Any]:
        """
        Head Office Consolidated Monthly Asset Stock Report across all scoped operational
        branches (merging persisted verified/locked reports with live DRAFT snapshots) + HO totals.
        """
        scope = cls._resolve_scope(uow, current_user)
        if scope["role"] not in ("Admin", "Procurement Officer", "Director", "Auditor", "Account Manager", "Area Manager"):
            raise PermissionError("Only multi-branch or Head Office roles can access the consolidated monthly stock report.")

        existing_rows = AssetInventoryService._safe_optional_rows(uow, "branch_monthly_stock_reports")
        rec_by_branch = {
            str(r.get("branch_id") or ""): r
            for r in existing_rows
            if int(r.get("year") or 0) == year and int(r.get("month") or 0) == month
        }

        branch_reports: List[Dict[str, Any]] = []
        totals = {
            "opening_units": 0,
            "received_ho_units": 0,
            "received_branch_units": 0,
            "transferred_out_units": 0,
            "sold_asset_loan_units": 0,
            "sold_asset_loan_retail_value": 0.0,
            "sold_cash_and_carry_units": 0,
            "sold_cash_and_carry_retail_value": 0.0,
            "write_off_and_loss_units": 0,
            "count_surplus_units": 0,
            "closing_units_on_hand": 0,
            "closing_units_reserved": 0,
            "closing_units_available": 0,
            "closing_retail_value": 0.0,
        }

        for b in scope["permitted_branches"]:
            bid = b["branch_id"]
            bname = b["name"]
            rec = rec_by_branch.get(bid)
            if rec and str(rec.get("status") or "") in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED", "LOCKED"):
                entry = {
                    "report_id": str(rec.get("report_id") or ""),
                    "branch_id": bid,
                    "branch_name": bname,
                    "status": str(rec.get("status") or "DRAFT"),
                    "opening_units": int(rec.get("opening_units") or 0),
                    "received_ho_units": int(rec.get("received_ho_units") or 0),
                    "received_branch_units": int(rec.get("received_branch_units") or 0),
                    "transferred_out_units": int(rec.get("transferred_out_units") or 0),
                    "sold_asset_loan_units": int(rec.get("sold_asset_loan_units") or 0),
                    "sold_asset_loan_retail_value": float(rec.get("sold_asset_loan_retail_value") or 0.0),
                    "sold_cash_and_carry_units": int(rec.get("sold_cash_and_carry_units") or 0),
                    "sold_cash_and_carry_retail_value": float(rec.get("sold_cash_and_carry_retail_value") or 0.0),
                    "write_off_and_loss_units": int(rec.get("write_off_and_loss_units") or 0),
                    "count_surplus_units": int(rec.get("count_surplus_units") or 0),
                    "closing_units_on_hand": int(rec.get("closing_units_on_hand") or 0),
                    "closing_units_reserved": int(rec.get("closing_units_reserved") or 0),
                    "closing_units_available": int(rec.get("closing_units_available") or 0),
                    "closing_retail_value": float(rec.get("closing_retail_value") or 0.0),
                    "bm_submitted_by_name": rec.get("bm_submitted_by_name"),
                    "verified_by_name": rec.get("verified_by_name"),
                    "can_ho_review": bool(scope["can_ho_approve"] and str(rec.get("status") or "") in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED")),
                }
            else:
                snap = cls._compute_monthly_snapshot(uow, bid, bname, year, month)
                entry = {
                    "report_id": str(rec.get("report_id") or "") if rec else "",
                    "branch_id": bid,
                    "branch_name": bname,
                    "status": str(rec.get("status") or "DRAFT") if rec else "DRAFT",
                    "opening_units": int(snap.get("opening_units") or 0),
                    "received_ho_units": int(snap.get("received_ho_units") or 0),
                    "received_branch_units": int(snap.get("received_branch_units") or 0),
                    "transferred_out_units": int(snap.get("transferred_out_units") or 0),
                    "sold_asset_loan_units": int(snap.get("sold_asset_loan_units") or 0),
                    "sold_asset_loan_retail_value": float(snap.get("sold_asset_loan_retail_value") or 0.0),
                    "sold_cash_and_carry_units": int(snap.get("sold_cash_and_carry_units") or 0),
                    "sold_cash_and_carry_retail_value": float(snap.get("sold_cash_and_carry_retail_value") or 0.0),
                    "write_off_and_loss_units": int(snap.get("write_off_and_loss_units") or 0),
                    "count_surplus_units": int(snap.get("count_surplus_units") or 0),
                    "closing_units_on_hand": int(snap.get("closing_units_on_hand") or 0),
                    "closing_units_reserved": int(snap.get("closing_units_reserved") or 0),
                    "closing_units_available": int(snap.get("closing_units_available") or 0),
                    "closing_retail_value": float(snap.get("closing_retail_value") or 0.0),
                    "bm_submitted_by_name": rec.get("bm_submitted_by_name") if rec else None,
                    "verified_by_name": rec.get("verified_by_name") if rec else None,
                    "can_ho_review": False,
                }
            branch_reports.append(entry)
            for k in totals:
                totals[k] += entry[k]

        for k in ("sold_asset_loan_retail_value", "sold_cash_and_carry_retail_value", "closing_retail_value"):
            totals[k] = round(totals[k], 2)

        # Include HO Central Warehouse stock position
        ho_map = cls._fetch_ho_inv_map(uow)
        _, by_id, _ = cls._load_catalog_maps(uow)
        ho_units = 0
        ho_cash_val = 0.0
        for iid, hv in ho_map.items():
            oh = int(hv.get("quantity_on_hand") or 0)
            ho_units += oh
            ho_cash_val += oh * float((by_id.get(iid) or {}).get("cash_and_carry_price") or 0.0)

        out = {
            "year": year,
            "month": month,
            "period_label": f"{calendar.month_name[month]} {year}",
            "totals": totals,
            "ho_warehouse": {
                "units_on_hand": ho_units,
                "closing_retail_value": round(ho_cash_val, 2),
            },
            "branches": sorted(branch_reports, key=lambda x: x["branch_name"].lower()),
        }
        return out if scope["can_see_cost"] else _strip_cost_recursive(out)

    @classmethod
    def submit_monthly_stock_report(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, payload.get("branch_id"))
        if not scope["can_branch_write"]:
            raise PermissionError("Only Branch Manager or Admin can submit monthly branch stock reports.")
        bid = scope["selected_branch_id"]
        if not bid:
            raise ValueError("Operational branch is required.")
        year = int(payload["year"])
        month = int(payload["month"])

        existing_rows = AssetInventoryService._safe_optional_rows(
            uow, "branch_monthly_stock_reports", eq_filters={"branch_id": bid}
        )
        rec = next(
            (r for r in existing_rows if int(r.get("year") or 0) == year and int(r.get("month") or 0) == month),
            None,
        )
        if rec and str(rec.get("status") or "") in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED", "LOCKED"):
            raise ValueError(f"Monthly stock report for {calendar.month_name[month]} {year} is already {rec.get('status')}.")

        snap = cls._compute_monthly_snapshot(uow, bid, scope["selected_branch_name"], year, month)
        now_iso = _utc_now_iso()
        report_id = str(rec.get("report_id")) if rec and rec.get("report_id") else str(uuid.uuid4())

        uow.client.table("branch_monthly_stock_reports").upsert(
            {
                "report_id": report_id,
                "branch_id": bid,
                "year": year,
                "month": month,
                "status": "BM_SUBMITTED",
                "opening_units": snap["opening_units"],
                "received_ho_units": snap["received_ho_units"],
                "received_branch_units": snap["received_branch_units"],
                "transferred_out_units": snap["transferred_out_units"],
                "sold_asset_loan_units": snap["sold_asset_loan_units"],
                "sold_asset_loan_retail_value": snap["sold_asset_loan_retail_value"],
                "sold_cash_and_carry_units": snap["sold_cash_and_carry_units"],
                "sold_cash_and_carry_retail_value": snap["sold_cash_and_carry_retail_value"],
                "write_off_and_loss_units": snap["write_off_and_loss_units"],
                "count_surplus_units": snap["count_surplus_units"],
                "closing_units_on_hand": snap["closing_units_on_hand"],
                "closing_units_reserved": snap["closing_units_reserved"],
                "closing_units_available": snap["closing_units_available"],
                "closing_retail_value": snap["closing_retail_value"],
                "snapshot_lines": snap["lines"],
                "bm_submitted_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "bm_submitted_by_name": scope["display_name"],
                "bm_submitted_at": now_iso,
                "bm_notes": str(payload.get("bm_notes") or "").strip() or None,
                "updated_at": now_iso,
            },
            on_conflict="branch_id,year,month",
        ).execute()

        _record_audit(
            uow,
            current_user,
            "MONTHLY_STOCK_REPORT_SUBMITTED",
            f"Submitted monthly stock report for {scope['selected_branch_name']} ({calendar.month_name[month]} {year})",
            "branch_monthly_stock_reports",
            report_id,
        )
        return cls.get_monthly_stock_report(uow, current_user, bid, year, month)

    @classmethod
    def review_monthly_stock_report(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        report_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user)
        if not scope["can_ho_approve"]:
            raise PermissionError("Only Procurement Officer or Super Admin can verify, return, or lock monthly stock reports.")

        res = (
            uow.client.table("branch_monthly_stock_reports")
            .select("*")
            .eq("report_id", report_id)
            .limit(1)
            .execute()
        )
        if not getattr(res, "data", None):
            raise LookupError("Monthly stock report was not found.")
        rep = res.data[0]
        cur_st = str(rep.get("status") or "")
        decision = str(payload.get("decision") or "").strip().upper()
        notes = str(payload.get("review_notes") or "").strip() or None
        now_iso = _utc_now_iso()

        if decision == "RETURN":
            if cur_st not in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED"):
                raise ValueError(f"Cannot return report from status '{cur_st}'.")
            if not notes:
                raise ValueError("Review notes explaining why the report is returned are required.")
            next_st = "RETURNED"
        elif decision == "VERIFY":
            if cur_st != "BM_SUBMITTED":
                raise ValueError(f"Only BM_SUBMITTED reports can be verified (current status: '{cur_st}').")
            next_st = "PROCUREMENT_VERIFIED"
        elif decision == "LOCK":
            if cur_st not in ("BM_SUBMITTED", "PROCUREMENT_VERIFIED"):
                raise ValueError(f"Only submitted or verified reports can be locked (current status: '{cur_st}').")
            next_st = "LOCKED"
        else:
            raise ValueError("Decision must be 'VERIFY', 'RETURN', or 'LOCK'.")

        uow.client.table("branch_monthly_stock_reports").update(
            {
                "status": next_st,
                "verified_by_id": scope["user_id"] if _is_valid_uuid(scope["user_id"]) else None,
                "verified_by_name": scope["display_name"],
                "verified_at": now_iso,
                "review_notes": notes,
                "updated_at": now_iso,
            }
        ).eq("report_id", report_id).execute()

        _record_audit(
            uow,
            current_user,
            f"MONTHLY_STOCK_REPORT_{next_st}",
            f"Monthly stock report {report_id[:8]} transitioned to {next_st}",
            "branch_monthly_stock_reports",
            report_id,
        )
        return {"success": True, "status": next_st, "report_id": report_id}

    # =========================================================================
    # 6. MOVEMENT AUDIT TRAIL & EXPORTS (CSV / PDF)
    # =========================================================================

    @classmethod
    def list_movements(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        movement_type: Optional[str] = None,
        sale_type: Optional[str] = None,
        search: Optional[str] = None,
        date_from: Optional[str] = None,
        date_to: Optional[str] = None,
        limit: int = 100,
        offset: int = 0,
    ) -> Dict[str, Any]:
        scope = cls._resolve_scope(uow, current_user, branch_id)
        bid = scope["selected_branch_id"]
        if not bid:
            return {"items": [], "total": 0, "limit": limit, "offset": offset}

        _, by_id, _ = cls._load_catalog_maps(uow)
        movs = fetch_all_paginated(
            uow.client.table("asset_stock_movements")
            .select("*")
            .eq("branch_id", bid)
        )
        movs.sort(key=lambda m: str(m.get("created_at") or ""), reverse=True)

        mt_f = str(movement_type or "").strip().upper()
        st_f = str(sale_type or "").strip().upper()
        q_f = str(search or "").strip().lower()
        df_s = str(date_from or "").strip()[:10]
        dt_s = str(date_to or "").strip()[:10]

        filtered: List[Dict[str, Any]] = []
        for m in movs:
            mt = str(m.get("movement_type") or "")
            if mt_f and mt_f != "ALL" and mt.upper() != mt_f:
                continue
            m_st = str(m.get("sale_type") or "")
            if st_f and st_f != "ALL" and m_st.upper() != st_f:
                continue
            c_date = str(m.get("created_at") or "")[:10]
            if df_s and c_date < df_s:
                continue
            if dt_s and c_date > dt_s:
                continue

            iid = str(m.get("item_id") or "")
            cat = by_id.get(iid, {})
            cp_bid = str(m.get("counterparty_branch_id") or "")
            if q_f:
                hay = f"{cat.get('item_name', '')} {cat.get('sku_code', '')} {m.get('reference_code') or ''} {m.get('remarks') or ''} {m.get('performed_by') or ''} {m.get('serial_or_warranty_note') or ''}".lower()
                if q_f not in hay:
                    continue

            cp_label = (
                scope["all_ops_map"].get(cp_bid, {}).get("name")
                if cp_bid
                else ("Head Office Central Warehouse" if mt in ("HO_DISPATCH_IN", "HO_DISPATCH_RETURNED") else None)
            )
            row: Dict[str, Any] = {
                "movement_id": str(m.get("movement_id") or ""),
                "created_at": str(m.get("created_at") or ""),
                "branch_id": bid,
                "branch_name": scope["selected_branch_name"],
                "counterparty_branch_name": cp_label,
                "dispatch_id": m.get("dispatch_id"),
                "loan_id": m.get("loan_id"),
                "item_id": iid,
                "sku_code": str(cat.get("sku_code") or ""),
                "item_name": str(cat.get("item_name") or iid),
                "category": str(cat.get("category") or ""),
                "movement_type": mt,
                "sale_type": m.get("sale_type"),
                "serial_or_warranty_note": m.get("serial_or_warranty_note"),
                "quantity_delta": int(m.get("quantity_delta") or 0),
                "reserved_delta": int(m.get("reserved_delta") or 0),
                "balance_after": int(m.get("balance_after") or 0),
                "unit_cash_price": round(float(m.get("unit_cash_price") or 0.0), 2),
                "unit_selling_price": round(float(m.get("unit_selling_price") or m.get("unit_cash_price") or 0.0), 2),
                "reference_code": m.get("reference_code"),
                "performed_by": str(m.get("performed_by") or "SYSTEM"),
                "remarks": str(m.get("remarks") or ""),
            }
            if scope["can_see_cost"]:
                row["unit_cost_price"] = round(float(m.get("unit_cost_price") or 0.0), 2)
            filtered.append(row)

        total = len(filtered)
        page_rows = filtered[offset : offset + limit]
        return {"items": page_rows, "total": total, "limit": limit, "offset": offset}

    @classmethod
    def export_csv(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        dataset: str,
        branch_id: Optional[str] = None,
        year: Optional[int] = None,
        month: Optional[int] = None,
        category: Optional[str] = None,
        search: Optional[str] = None,
    ) -> Tuple[bytes, str]:
        scope = cls._resolve_scope(uow, current_user, branch_id)
        ds = str(dataset or "stock").strip().lower()
        buf = io.StringIO()
        writer = csv.writer(buf)
        b_slug = (scope["selected_branch_name"] or "Branch").replace(" ", "_")

        if ds == "stock":
            data = cls.get_branch_stock(
                uow, current_user, branch_id=scope["selected_branch_id"], category=category, search=search
            )
            cols = [
                "SKU", "Item Name", "Category", "Cash & Carry Price", "Easy Buy 60D",
                "Easy Buy 120D", "On Hand", "Reserved", "Pending Transfer",
                "In Transit Out", "Available", "Reorder Level", "Low Stock",
            ]
            if scope["can_see_cost"]:
                cols.insert(3, "Supplier Cost Price")
            writer.writerow(cols)
            for it in data["items"]:
                row = [
                    it["sku_code"], it["item_name"], it["category"],
                    it["cash_and_carry_price"], it["easy_buy_60d_price"], it["easy_buy_120d_price"],
                    it["quantity_on_hand"], it["quantity_reserved"],
                    it.get("quantity_pending_transfer", 0), it.get("quantity_in_transit_out", 0),
                    it["quantity_available"], it.get("reorder_level", 0),
                    "YES" if it.get("is_low_stock") else "NO",
                ]
                if scope["can_see_cost"]:
                    row.insert(3, it.get("unit_cost_price", 0.0))
                writer.writerow([_sanitize_csv_cell(x) for x in row])
            filename = f"ICARE_{b_slug}_Branch_Stock.csv"
        elif ds == "monthly_report":
            now = _utc_now()
            y = int(year or now.year)
            m = int(month or now.month)
            rep = cls.get_monthly_stock_report(uow, current_user, scope["selected_branch_id"], y, m)
            writer.writerow([
                "SKU", "Item Name", "Category", "Opening Units", "Received (HO)",
                "Received (Other Branch)", "Transferred Out", "Sold (Asset Loan)",
                "Asset Loan Retail Value", "Sold (Cash & Carry)", "Cash & Carry Retail Value",
                "Write-Offs & Losses", "Count Surplus", "Closing Units", "Closing Retail Value",
            ])
            for ln in rep["lines"]:
                writer.writerow([_sanitize_csv_cell(x) for x in [
                    ln["sku_code"], ln["item_name"], ln["category"], ln["opening_units"],
                    ln["received_ho_units"], ln["received_branch_units"], ln["transferred_out_units"],
                    ln["sold_asset_loan_units"], ln["sold_asset_loan_retail_value"],
                    ln["sold_cash_and_carry_units"], ln["sold_cash_and_carry_retail_value"],
                    ln["write_off_and_loss_units"], ln["count_surplus_units"],
                    ln["closing_units"], ln["closing_retail_value"],
                ]])
            filename = f"ICARE_{b_slug}_Monthly_Stock_Report_{y}_{m:02d}.csv"
        elif ds == "movements":
            mv = cls.list_movements(
                uow, current_user, branch_id=scope["selected_branch_id"], search=search, limit=2000, offset=0
            )
            cols = [
                "Timestamp", "Reference", "Movement Type", "Sale Type", "SKU", "Item Name",
                "Qty Delta", "Balance After", "Counterparty", "Serial / Warranty", "Performed By", "Remarks",
            ]
            if scope["can_see_cost"]:
                cols.insert(8, "Unit Cost Snapshot")
            writer.writerow(cols)
            for row in mv["items"]:
                out = [
                    row["created_at"], row.get("reference_code") or "", row["movement_type"],
                    row.get("sale_type") or "", row["sku_code"], row["item_name"],
                    row["quantity_delta"], row["balance_after"],
                    row.get("counterparty_branch_name") or "", row.get("serial_or_warranty_note") or "",
                    row["performed_by"], row["remarks"],
                ]
                if scope["can_see_cost"]:
                    out.insert(8, row.get("unit_cost_price", 0.0))
                writer.writerow([_sanitize_csv_cell(x) for x in out])
            filename = f"ICARE_{b_slug}_Stock_Movements.csv"
        elif ds == "dispatches":
            dp = cls.list_dispatches(uow, current_user, branch_id=scope["selected_branch_id"])
            writer.writerow([
                "Waybill", "Type", "From", "To", "Status", "Courier", "Total Units",
                "Received Units", "Requested By", "Approved By", "Received By", "Created At",
            ])
            for d in dp["items"]:
                writer.writerow([_sanitize_csv_cell(x) for x in [
                    d["waybill_code"], d["dispatch_type"], d["source_name"], d["destination_name"],
                    d["status"], d.get("courier_info") or "", d["total_units"], d["total_received_units"],
                    d.get("requested_by_name") or "", d.get("approved_by_name") or "",
                    d.get("received_by_name") or "", d["created_at"],
                ]])
            filename = f"ICARE_{b_slug}_Stock_Dispatches.csv"
        else:
            raise ValueError(f"Unsupported stock export dataset: '{dataset}'.")

        return buf.getvalue().encode("utf-8-sig"), filename

    @classmethod
    def export_monthly_report_pdf(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str],
        year: int,
        month: int,
    ) -> Tuple[bytes, str]:
        try:
            import fitz
        except ImportError as exc:
            raise RuntimeError(f"PDF generator library is unavailable: {exc}")

        rep = cls.get_monthly_stock_report(uow, current_user, branch_id, year, month)
        b_name = rep["branch_name"]
        b_slug = b_name.replace(" ", "_")

        doc = fitz.open()
        page = doc.new_page(width=595, height=842)
        c_dark = (2 / 255, 44 / 255, 34 / 255)
        c_text = (15 / 255, 23 / 255, 42 / 255)
        c_muted = (100 / 255, 116 / 255, 139 / 255)
        c_bg = (248 / 255, 250 / 255, 252 / 255)
        c_border = (226 / 255, 232 / 255, 240 / 255)

        page.draw_rect(fitz.Rect(28, 28, 567, 82), color=c_dark, fill=c_dark)
        page.insert_text((42, 52), "ICARE CORE BANKING - MONTHLY BRANCH STOCK REPORT", fontsize=13, color=(1, 1, 1), fontname="helv")
        page.insert_text((42, 68), f"Branch: {b_name}   |   Period: {rep['period_label']}   |   Status: {rep['status']}", fontsize=9.5, color=(209 / 255, 250 / 255, 229 / 255), fontname="helv")

        page.draw_rect(fitz.Rect(28, 94, 567, 234), color=c_border, fill=c_bg)
        page.insert_text((42, 114), "MOVEMENT & SALE-TYPE RECONCILIATION SUMMARY", fontsize=10.5, color=c_dark, fontname="helv")

        left_rows = [
            ("Opening Stock (Start of Month)", str(rep["opening_units"])),
            ("Received from Head Office", f"+{rep['received_ho_units']}"),
            ("Received from Other Branches", f"+{rep['received_branch_units']}"),
            ("Count Surplus Adjustments", f"+{rep['count_surplus_units']}"),
            ("Transferred Out to Branches", f"-{rep['transferred_out_units']}"),
        ]
        right_rows = [
            ("Sold - Asset Loans", f"{rep['sold_asset_loan_units']} units (NGN {rep['sold_asset_loan_retail_value']:,.2f})"),
            ("Sold - Cash & Carry", f"{rep['sold_cash_and_carry_units']} units (NGN {rep['sold_cash_and_carry_retail_value']:,.2f})"),
            ("Approved Write-Offs / Losses", f"-{rep['write_off_and_loss_units']}"),
            ("Closing Stock (On Hand)", f"{rep['closing_units_on_hand']} units (NGN {rep['closing_retail_value']:,.2f})"),
            ("Closing Available (Excl. Holds)", str(rep["closing_units_available"])),
        ]
        y = 134
        for idx in range(5):
            page.insert_text((42, y), f"{left_rows[idx][0]}: {left_rows[idx][1]}", fontsize=8.8, color=c_text, fontname="helv")
            page.insert_text((295, y), f"{right_rows[idx][0]}: {right_rows[idx][1]}", fontsize=8.8, color=c_text, fontname="helv")
            y += 19

        y_tbl = 256
        page.insert_text((28, y_tbl), "ITEMIZED ACTIVITY & CLOSING BALANCES", fontsize=10.5, color=c_dark, fontname="helv")
        y_tbl += 14
        page.draw_rect(fitz.Rect(28, y_tbl, 567, y_tbl + 20), color=c_dark, fill=c_dark)
        page.insert_text((34, y_tbl + 13), "SKU        Item Description                        Open   In  Out  AssetLn  CashCry  Loss  Close", fontsize=8, color=(1, 1, 1), fontname="cour")
        y_tbl += 26

        for ln in rep["lines"][:28]:
            if y_tbl > 790:
                page = doc.new_page(width=595, height=842)
                y_tbl = 42
            in_u = ln["received_ho_units"] + ln["received_branch_units"] + ln["count_surplus_units"]
            line_txt = (
                f"{ln['sku_code'][:9]:<10} {ln['item_name'][:37]:<38} "
                f"{ln['opening_units']:>4} {in_u:>4} {ln['transferred_out_units']:>4} "
                f"{ln['sold_asset_loan_units']:>8} {ln['sold_cash_and_carry_units']:>8} "
                f"{ln['write_off_and_loss_units']:>5} {ln['closing_units']:>6}"
            )
            page.insert_text((34, y_tbl), line_txt, fontsize=7.6, color=c_text, fontname="cour")
            y_tbl += 16

        if len(rep["lines"]) > 28:
            page.insert_text((28, min(818, y_tbl + 8)), f"... {len(rep['lines']) - 28} additional SKU(s) included in CSV export.", fontsize=8, color=c_muted, fontname="helv")

        pdf_bytes = doc.tobytes()
        doc.close()
        return pdf_bytes, f"ICARE_{b_slug}_Monthly_Stock_Report_{year}_{month:02d}.pdf"
