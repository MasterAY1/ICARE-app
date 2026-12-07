"""
services/system_admin_operations.py
Extended Super Admin & Admin operational and technical services (BIA-ADMIN-SYS-002).

Governance Invariants Enforced:
- Strict four-eyes segregation on reversals, withdrawals, transfers, and treasury approvals (BR-ERR-001).
- Zero mutations to immutable ledger tables (FP-002 / BR-ACCT-003).
- Cashbook reopen only transitions status ('Closed'/'Verified' -> 'Open'), never edits balances (PROJ-003).
- Business date overrides check working days/closures unless explicitly forced (BR-DATE-002).
- Schedule shifts preview cleanly (dry_run) and touch only unpaid Pending future installments.
"""
from __future__ import annotations

import json
import re
import uuid
from datetime import date, datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Tuple

from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.branch_treasury_request_service import BranchTreasuryRequestService
from services.business_date_service import BusinessDateService
from services.client_service import ClientService
from services.client_status_service import ClientStatusService
from services.correction_service import CorrectionService
from services.rate_limiter import get_auth_rate_limiter
from services.reference_cache_service import ReferenceCacheService
from services.savings_service import SavingsService
from services.system_admin_catalog import (
    FULL_INSPECTABLE_TABLES,
    SCRUBBED_COLUMNS,
    rows_to_scrubbed_csv,
)

_WEEKDAY_MAP = {
    "monday": 0,
    "tuesday": 1,
    "wednesday": 2,
    "thursday": 3,
    "friday": 4,
    "saturday": 5,
    "sunday": 6,
}

_ALLOWED_STORAGE_BUCKETS = {"client-ids", "user-avatars"}


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _utc_now_iso() -> str:
    return _utc_now().isoformat()


def _is_valid_uuid(val: Optional[str]) -> bool:
    if not val:
        return False
    try:
        uuid.UUID(str(val))
        return True
    except Exception:
        return False


def _parse_iso_dt(raw: Any) -> Optional[datetime]:
    if not raw:
        return None
    if isinstance(raw, datetime):
        return raw if raw.tzinfo else raw.replace(tzinfo=timezone.utc)
    s = str(raw).strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(s)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except Exception:
        return None


def _require_reason(reason: Optional[str], min_len: int = 10, action_label: str = "this override") -> str:
    clean = str(reason or "").strip()
    if len(clean) < min_len:
        raise ValueError(f"A justification of at least {min_len} characters is required for {action_label}.")
    return clean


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


def _same_actor(actor: CurrentUser, *candidates: Optional[str]) -> bool:
    actor_tokens = {
        str(actor.id or "").strip().lower(),
        str(actor.username or "").strip().lower(),
    } - {""}
    for cand in candidates:
        c = str(cand or "").strip().lower()
        if c and c in actor_tokens:
            return True
    return False


# =============================================================================
# PHASE 2: BUSINESS DATE, EOD REOPEN & MONTHLY REPORTS
# =============================================================================

def update_branch_business_date(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    branch_id: str,
    business_date: str,
    reason: str,
    force_non_working: bool = False,
) -> Dict[str, Any]:
    clean_reason = _require_reason(reason, 10, "shifting a branch operational date")
    try:
        target_d = date.fromisoformat(str(business_date or "").strip()[:10])
    except Exception:
        raise ValueError("Invalid business date format. Expected YYYY-MM-DD.")

    b_res = uow.client.table("branches").select("*").eq("branch_id", branch_id).limit(1).execute()
    if not getattr(b_res, "data", None):
        raise ValueError("Branch not found.")
    branch_row = b_res.data[0]

    closures = BusinessDateService.get_branch_closures(uow, branch_id)
    is_open_day, non_working_reason = BusinessDateService.is_working_day(target_d, custom_closures=closures)
    if not is_open_day and not force_non_working:
        raise ValueError(
            f"{target_d.isoformat()} falls on a non-working date ({non_working_reason}). "
            "Enable override non-working date to force this operational date."
        )

    existing_defaults = branch_row.get("cashbook_defaults")
    if isinstance(existing_defaults, str):
        try:
            existing_defaults = json.loads(existing_defaults)
        except Exception:
            existing_defaults = {}
    defaults_dict = dict(existing_defaults) if isinstance(existing_defaults, dict) else {}
    old_date = defaults_dict.get("business_date")
    defaults_dict["business_date"] = target_d.isoformat()

    uow.client.table("branches").update({
        "cashbook_defaults": defaults_dict,
        "updated_at": _utc_now_iso(),
    }).eq("branch_id", branch_id).execute()

    ReferenceCacheService.invalidate_branches()
    BusinessDateService.invalidate_operational_cache(branch_id)
    _record_audit(
        uow,
        actor,
        "SUPERADMIN_BUSINESS_DATE_SET",
        f"Changed '{branch_row.get('name')}' operational date ({old_date} -> {target_d.isoformat()}). Reason: {clean_reason}",
        "branches",
        branch_id,
    )
    return {
        "success": True,
        "branch_id": branch_id,
        "branch_name": branch_row.get("name") or "",
        "previous_business_date": old_date,
        "business_date": target_d.isoformat(),
        "message": f"Operational date for {branch_row.get('name')} updated to {target_d.isoformat()}.",
    }


def list_eod_status(
    uow: SupabaseUnitOfWork,
    branch_id: Optional[str] = None,
    date_from: Optional[str] = None,
    date_to: Optional[str] = None,
    status_filter: Optional[str] = None,
    limit: int = 80,
) -> List[Dict[str, Any]]:
    b_res = uow.client.table("branches").select("branch_id, name").execute()
    b_map = {str(b["branch_id"]): str(b.get("name") or "") for b in (getattr(b_res, "data", None) or []) if b.get("branch_id")}

    mc_q = uow.client.table("master_cashbook").select("id, date, branch_id, status, closing_balance, verified_by, verified_at").order("date", desc=True).limit(limit)
    eod_q = uow.client.table("area_eod_confirmations").select("*").order("closure_date", desc=True).limit(limit)

    if branch_id and branch_id != "ALL":
        mc_q = mc_q.eq("branch_id", branch_id)
        eod_q = eod_q.eq("branch_id", branch_id)
    if date_from:
        mc_q = mc_q.gte("date", date_from[:10])
        eod_q = eod_q.gte("closure_date", date_from[:10])
    if date_to:
        mc_q = mc_q.lte("date", date_to[:10])
        eod_q = eod_q.lte("closure_date", date_to[:10])

    mc_rows = getattr(mc_q.execute(), "data", None) or []
    eod_rows = getattr(eod_q.execute(), "data", None) or []

    paired: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for r in mc_rows:
        bid = str(r.get("branch_id") or "")
        d_str = str(r.get("date") or "")[:10]
        if not bid or not d_str:
            continue
        paired[(bid, d_str)] = {
            "branch_id": bid,
            "branch_name": b_map.get(bid, "Unknown"),
            "date": d_str,
            "master_cashbook_id": str(r.get("id") or ""),
            "master_status": r.get("status") or "Open",
            "closing_balance": float(r.get("closing_balance") or 0.0),
            "area_confirmation_id": None,
            "area_status": None,
            "confirmed_by": None,
            "notes": None,
        }

    for r in eod_rows:
        bid = str(r.get("branch_id") or "")
        d_str = str(r.get("closure_date") or "")[:10]
        if not bid or not d_str:
            continue
        entry = paired.setdefault(
            (bid, d_str),
            {
                "branch_id": bid,
                "branch_name": b_map.get(bid, "Unknown"),
                "date": d_str,
                "master_cashbook_id": None,
                "master_status": None,
                "closing_balance": 0.0,
            },
        )
        entry["area_confirmation_id"] = str(r.get("id") or "")
        entry["area_status"] = r.get("status")
        entry["confirmed_by"] = r.get("confirmed_by")
        entry["notes"] = r.get("notes")

    items = list(paired.values())
    if status_filter and status_filter != "ALL":
        sf = status_filter.strip().upper()
        items = [
            it for it in items
            if str(it.get("master_status") or "").upper() == sf
            or str(it.get("area_status") or "").upper() == sf
        ]
    items.sort(key=lambda x: (x["date"], x["branch_name"]), reverse=True)
    return items[:limit]


def reopen_eod_day(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    branch_id: str,
    target_date: str,
    reason: str,
    reopen_master_cashbook: bool = True,
    reopen_area_confirmation: bool = True,
) -> Dict[str, Any]:
    """Reopens Master Cashbook / Area EOD status without altering financial balances."""
    clean_reason = _require_reason(reason, 10, "reopening a closed day")
    try:
        t_date = date.fromisoformat(str(target_date or "").strip()[:10])
    except Exception:
        raise ValueError("Invalid target_date format. Expected YYYY-MM-DD.")
    date_iso = t_date.isoformat()

    changed_parts: List[str] = []
    if reopen_master_cashbook:
        mc_res = (
            uow.client.table("master_cashbook")
            .select("id, status")
            .eq("branch_id", branch_id)
            .eq("date", date_iso)
            .limit(1)
            .execute()
        )
        if getattr(mc_res, "data", None):
            old_mc = str(mc_res.data[0].get("status") or "")
            if old_mc != "Open":
                uow.client.table("master_cashbook").update({
                    "status": "Open",
                    "verified_by": None,
                    "verified_at": None,
                }).eq("id", mc_res.data[0]["id"]).execute()
                changed_parts.append(f"master_cashbook:{old_mc}->Open")

        # Keep co_cashbooks aligned without touching any financial balances
        try:
            uow.client.table("co_cashbooks").update({"status": "COMPLETED"}).eq("branch_id", branch_id).eq("date", date_iso).eq("status", "Verified").execute()
        except Exception:
            pass

    if reopen_area_confirmation:
        eod_res = (
            uow.client.table("area_eod_confirmations")
            .select("id, status, notes")
            .eq("branch_id", branch_id)
            .eq("closure_date", date_iso)
            .limit(1)
            .execute()
        )
        if getattr(eod_res, "data", None):
            row = eod_res.data[0]
            old_eod = str(row.get("status") or "")
            if old_eod != "PENDING":
                prior_notes = str(row.get("notes") or "").strip()
                tag = f"[Reopened by {actor.username} on {date.today().isoformat()}: {clean_reason}]"
                merged_notes = f"{prior_notes}\n{tag}".strip() if prior_notes else tag
                # area_eod_confirmations_status_check allows: PENDING, BRANCH_CONFIRMED, AREA_LOCKED, REJECTED
                uow.client.table("area_eod_confirmations").update({
                    "status": "PENDING",
                    "notes": merged_notes,
                }).eq("id", row["id"]).execute()
                changed_parts.append(f"area_eod:{old_eod}->PENDING")

    if not changed_parts:
        raise ValueError(f"No closed or locked End-of-Day records found to reopen for {date_iso}.")

    BusinessDateService.invalidate_operational_cache(branch_name_or_id=branch_id, target_date=t_date)
    _record_audit(
        uow,
        actor,
        "SUPERADMIN_EOD_REOPEN",
        f"Reopened EOD for branch {branch_id[:8]} on {date_iso} ({', '.join(changed_parts)}). Reason: {clean_reason}",
        "master_cashbook",
        branch_id,
    )
    return {
        "success": True,
        "branch_id": branch_id,
        "target_date": date_iso,
        "changes": changed_parts,
        "message": f"Reopened End-of-Day status for {date_iso} ({', '.join(changed_parts)}).",
    }


def list_monthly_reports(
    uow: SupabaseUnitOfWork,
    branch_id: Optional[str] = None,
    year: Optional[int] = None,
    status_filter: Optional[str] = None,
) -> List[Dict[str, Any]]:
    b_res = uow.client.table("branches").select("branch_id, name").execute()
    b_map = {str(b["branch_id"]): str(b.get("name") or "") for b in (getattr(b_res, "data", None) or []) if b.get("branch_id")}

    q = (
        uow.client.table("monthly_report_submissions")
        .select("id, branch_id, area_name, year, month, status, admin_name, admin_notes, admin_locked_at, updated_at")
        .order("year", desc=True)
        .order("month", desc=True)
    )
    if branch_id and branch_id != "ALL":
        q = q.eq("branch_id", branch_id)
    if year:
        q = q.eq("year", int(year))
    if status_filter and status_filter != "ALL":
        q = q.eq("status", status_filter)

    rows = getattr(q.limit(120).execute(), "data", None) or []
    return [
        {
            "id": str(r.get("id") or ""),
            "branch_id": str(r.get("branch_id") or ""),
            "branch_name": b_map.get(str(r.get("branch_id") or ""), "Unknown"),
            "area_name": r.get("area_name") or "",
            "year": int(r.get("year") or 0),
            "month": int(r.get("month") or 0),
            "status": r.get("status") or "DRAFT",
            "admin_name": r.get("admin_name") or "",
            "admin_notes": r.get("admin_notes") or "",
            "admin_locked_at": str(r.get("admin_locked_at") or ""),
        }
        for r in rows
    ]


# =============================================================================
# PHASE 2: AUTH LOCKOUT UNBLOCKER
# =============================================================================

def list_auth_lockouts(uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
    res = uow.client.table("auth_rate_limit_state").select("*").order("updated_at", desc=True).limit(200).execute()
    rows = getattr(res, "data", None) or []
    now_dt = _utc_now()
    out: List[Dict[str, Any]] = []
    for r in rows:
        locked_dt = _parse_iso_dt(r.get("locked_until"))
        is_locked = bool(locked_dt and locked_dt > now_dt)
        failures = r.get("failure_timestamps")
        fail_count = len(failures) if isinstance(failures, list) else 0
        out.append({
            "limit_key": r.get("limit_key") or "",
            "failure_count": fail_count,
            "locked_until": str(r.get("locked_until") or ""),
            "is_currently_locked": is_locked,
            "retry_after_seconds": int((locked_dt - now_dt).total_seconds()) if is_locked and locked_dt else 0,
            "updated_at": str(r.get("updated_at") or ""),
        })
    return out


def unlock_auth_key(uow: SupabaseUnitOfWork, actor: CurrentUser, limit_key: str, reason: Optional[str] = None) -> Dict[str, Any]:
    clean_key = str(limit_key or "").strip().lower()
    if not clean_key:
        raise ValueError("Lockout key is required.")
    get_auth_rate_limiter().reset(clean_key)
    try:
        uow.client.table("auth_rate_limit_state").delete().eq("limit_key", clean_key).execute()
    except Exception:
        pass
    _record_audit(
        uow,
        actor,
        "SUPERADMIN_AUTH_UNLOCK",
        f"Cleared login rate-limit lockout for key '{clean_key}'. Reason: {(reason or 'Admin unlock').strip()}",
        "auth_rate_limit_state",
        None,
    )
    return {"success": True, "limit_key": clean_key, "message": f"Cleared lockout state for '{clean_key}'."}


def clear_expired_auth_lockouts(uow: SupabaseUnitOfWork, actor: CurrentUser) -> Dict[str, Any]:
    now_dt = _utc_now()
    res = uow.client.table("auth_rate_limit_state").select("limit_key, locked_until").execute()
    rows = getattr(res, "data", None) or []
    expired_keys = []
    for r in rows:
        locked_dt = _parse_iso_dt(r.get("locked_until"))
        if locked_dt is None or locked_dt <= now_dt:
            expired_keys.append(str(r.get("limit_key") or ""))
    removed = 0
    for k in expired_keys:
        if k:
            uow.client.table("auth_rate_limit_state").delete().eq("limit_key", k).execute()
            removed += 1
    _record_audit(
        uow,
        actor,
        "SUPERADMIN_AUTH_PRUNE_EXPIRED",
        f"Removed {removed} expired lockout record(s).",
        "auth_rate_limit_state",
        None,
    )
    return {"success": True, "removed_count": removed, "message": f"Cleared {removed} expired lockout record(s)."}


# =============================================================================
# PHASE 2: CENTRALIZED APPROVALS & REVERSALS HUB
# =============================================================================

def get_approvals_summary(uow: SupabaseUnitOfWork, branch_id: Optional[str] = None) -> Dict[str, Any]:
    b_res = uow.client.table("branches").select("branch_id, name").execute()
    b_map = {str(b["branch_id"]): str(b.get("name") or "") for b in (getattr(b_res, "data", None) or []) if b.get("branch_id")}
    u_res = uow.client.table("app_users").select("id, username, full_name").execute()
    u_map = {str(u["id"]): (u.get("full_name") or u.get("username") or "") for u in (getattr(u_res, "data", None) or []) if u.get("id")}

    def _filtered(table: str, order_col: str = "created_at", branch_col: Optional[str] = "branch_id"):
        q = uow.client.table(table).select("*").order(order_col, desc=True).limit(100)
        if branch_col and branch_id and branch_id != "ALL":
            q = q.eq(branch_col, branch_id)
        return getattr(q.execute(), "data", None) or []

    # 1. Pending Savings Withdrawals
    w_rows = [r for r in _filtered("withdrawal_requests") if str(r.get("status") or "").upper() == "PENDING"]
    withdrawals = [
        {
            "id": str(r.get("id") or ""),
            "branch_id": str(r.get("branch_id") or ""),
            "branch_name": b_map.get(str(r.get("branch_id") or ""), "Unknown"),
            "client_name": r.get("client_name") or "Member",
            "savings_type": r.get("savings_type") or "Individual",
            "operation_type": r.get("operation_type") or "Withdrawal",
            "amount": float(r.get("amount") or 0.0),
            "requested_by": r.get("requested_by") or "",
            "operational_date": str(r.get("operational_date") or "")[:10],
            "reference": r.get("reference") or "",
            "remarks": r.get("remarks") or "",
            "status": r.get("status") or "PENDING",
        }
        for r in w_rows
    ]

    # 2. Pending Corrections / Reversals
    c_rows = [r for r in _filtered("correction_requests") if str(r.get("status") or "") == "Pending"]
    reversals = [
        {
            "id": str(r.get("id") or ""),
            "record_id": str(r.get("record_id") or ""),
            "record_type": r.get("record_type") or "",
            "branch_id": str(r.get("branch_id") or ""),
            "branch_name": b_map.get(str(r.get("branch_id") or ""), "Unknown"),
            "requested_by": str(r.get("requested_by") or ""),
            "requested_by_name": u_map.get(str(r.get("requested_by") or ""), str(r.get("requested_by") or "")),
            "reason": r.get("reason") or "",
            "status": r.get("status") or "Pending",
            "created_at": str(r.get("created_at") or ""),
        }
        for r in c_rows
    ]

    # 3. Pending Branch Treasury Requests
    t_rows = [
        r for r in _filtered("branch_treasury_requests")
        if str(r.get("status") or "").upper() in ("PENDING_AM", "PENDING_BM")
    ]
    treasury_requests = [
        {
            "id": str(r.get("id") or ""),
            "branch_id": str(r.get("branch_id") or ""),
            "branch_name": b_map.get(str(r.get("branch_id") or ""), "Unknown"),
            "request_kind": r.get("request_kind") or "",
            "category": r.get("category") or "",
            "amount": float(r.get("amount") or 0.0),
            "reason": r.get("reason") or "",
            "beneficiary": r.get("beneficiary") or "",
            "requested_by": str(r.get("requested_by") or ""),
            "requested_by_name": u_map.get(str(r.get("requested_by") or ""), "Staff"),
            "posting_date": str(r.get("posting_date") or "")[:10],
            "status": r.get("status") or "",
        }
        for r in t_rows
    ]

    # 4. Pending Client Profile Updates
    p_rows = ClientService.get_pending_profile_update_requests(
        uow, branch_id=(branch_id if branch_id and branch_id != "ALL" else None)
    )

    # 5. Pending Inter-Branch Transfers
    tr_all = _filtered("client_transfers", order_col="created_at", branch_col=None)
    transfers = []
    for r in tr_all:
        st = str(r.get("status") or "").upper()
        if st in ("REJECTED", "COMPLETED", "CANCELLED", "ACCEPTED"):
            continue
        fb = str(r.get("from_branch_id") or "")
        tb = str(r.get("to_branch_id") or "")
        if branch_id and branch_id != "ALL" and branch_id not in (fb, tb):
            continue
        transfers.append({
            "transfer_id": str(r.get("transfer_id") or ""),
            "client_id": str(r.get("client_id") or ""),
            "transfer_type": r.get("transfer_type") or "",
            "from_branch_id": fb,
            "from_branch_name": b_map.get(fb, "Unknown"),
            "to_branch_id": tb,
            "to_branch_name": b_map.get(tb, "Unknown"),
            "transferred_by": str(r.get("transferred_by") or ""),
            "transferred_by_name": u_map.get(str(r.get("transferred_by") or ""), ""),
            "reason": r.get("reason") or "",
            "status": r.get("status") or "PENDING",
            "created_at": str(r.get("created_at") or ""),
        })

    # 6. Pending / Rejected Area EOD Confirmations
    eod_rows = _filtered("area_eod_confirmations", order_col="closure_date")
    eod_pending = [
        {
            "id": str(r.get("id") or ""),
            "branch_id": str(r.get("branch_id") or ""),
            "branch_name": b_map.get(str(r.get("branch_id") or ""), "Unknown"),
            "area_name": r.get("area_name") or "",
            "closure_date": str(r.get("closure_date") or "")[:10],
            "status": r.get("status") or "PENDING",
            "confirmed_by": r.get("confirmed_by") or "",
            "cash_variance": float(r.get("cash_variance") or 0.0),
            "notes": r.get("notes") or "",
        }
        for r in eod_rows
        if str(r.get("status") or "").upper() in ("PENDING", "REJECTED")
    ]

    counts = {
        "withdrawals": len(withdrawals),
        "reversals": len(reversals),
        "treasury": len(treasury_requests),
        "profile_updates": len(p_rows),
        "transfers": len(transfers),
        "eod": len(eod_pending),
        "total": len(withdrawals) + len(reversals) + len(treasury_requests) + len(p_rows) + len(transfers) + len(eod_pending),
    }
    return {
        "counts": counts,
        "withdrawals": withdrawals,
        "reversals": reversals,
        "treasury_requests": treasury_requests,
        "profile_updates": p_rows,
        "transfers": transfers,
        "eod_confirmations": eod_pending,
    }


def approve_or_reject_withdrawal(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    request_id: str,
    action: str,
    reason: Optional[str] = None,
    operational_date: Optional[str] = None,
) -> Dict[str, Any]:
    res = uow.client.table("withdrawal_requests").select("*").eq("id", request_id).limit(1).execute()
    if not getattr(res, "data", None):
        raise ValueError("Withdrawal request not found.")
    wr = res.data[0]
    if _same_actor(actor, wr.get("requested_by")):
        raise PermissionError("Four-Eyes Principle violation: You cannot approve or reject your own withdrawal request.")

    act = action.strip().upper()
    curr_status = str(wr.get("status") or "").upper()
    if curr_status != "PENDING":
        raise ValueError(f"Withdrawal request is currently '{curr_status}' and cannot be modified.")

    now_iso = datetime.now().isoformat()
    if act == "REJECT":
        clean_reason = _require_reason(reason, 5, "rejecting a withdrawal request")
        uow.client.table("withdrawal_requests").update({
            "status": "REJECTED",
            "approved_by": actor.username,
            "approved_at": now_iso,
            "rejection_reason": clean_reason,
        }).eq("id", request_id).eq("status", "PENDING").execute()
        _record_audit(uow, actor, "SYSTEM_WITHDRAWAL_REJECT", f"Rejected withdrawal #{request_id[:8]}: {clean_reason}", "withdrawal_requests", request_id)
        return {"success": True, "status": "REJECTED", "message": "Withdrawal request rejected."}

    if act != "APPROVE":
        raise ValueError("Action must be 'APPROVE' or 'REJECT'.")

    wr_branch_id = str(wr.get("branch_id") or "")
    b_res = uow.client.table("branches").select("name").eq("branch_id", wr_branch_id).limit(1).execute()
    posting_branch = (b_res.data[0].get("name") if getattr(b_res, "data", None) else "") or actor.branch

    raw_op_date = operational_date or wr.get("operational_date")
    if isinstance(raw_op_date, str) and raw_op_date.strip():
        effective_op_date = date.fromisoformat(raw_op_date.strip()[:10])
    else:
        biz_dt = BusinessDateService.get_business_date(uow, wr_branch_id or posting_branch)
        effective_op_date = biz_dt if isinstance(biz_dt, date) else date.today()

    is_open, open_reason = BusinessDateService.is_operational_open(uow, wr_branch_id, effective_op_date)
    if not is_open:
        raise ValueError(f"Operational date {effective_op_date.isoformat()} is closed ({open_reason}).")

    claim_res = (
        uow.client.table("withdrawal_requests")
        .update({"status": "PROCESSING", "approved_by": actor.username, "approved_at": now_iso})
        .eq("id", request_id)
        .eq("status", "PENDING")
        .execute()
    )
    if not getattr(claim_res, "data", None):
        raise ValueError("Withdrawal request could not be claimed (status changed concurrently).")

    wr_update_op = {
        "type": "update",
        "table": "withdrawal_requests",
        "match": {"id": request_id, "status": "PROCESSING"},
        "record": {
            "status": "APPROVED",
            "approved_by": actor.username,
            "approved_at": now_iso,
            "operational_date": effective_op_date.isoformat(),
        },
    }
    try:
        SavingsService.execute_approved_withdrawal(
            uow=uow,
            wr_item=wr,
            op_date=effective_op_date,
            branch=posting_branch,
            actor_username=actor.username,
            actor_role=actor.role,
            extra_operations=[wr_update_op],
            validate_balance=True,
            narration_prefix="[ADMIN APPROVED]",
        )
    except Exception:
        try:
            uow.client.table("withdrawal_requests").update({
                "status": "PENDING",
                "approved_by": None,
                "approved_at": None,
            }).eq("id", request_id).eq("status", "PROCESSING").execute()
        except Exception:
            pass
        raise

    _record_audit(uow, actor, "SYSTEM_WITHDRAWAL_APPROVE", f"Approved withdrawal #{request_id[:8]} for ₦{float(wr.get('amount') or 0):,.2f}.", "withdrawal_requests", request_id)
    return {"success": True, "status": "APPROVED", "message": "Withdrawal approved and posted to the ledger."}


def approve_or_reject_treasury_request(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    request_id: str,
    action: str,
    notes: Optional[str] = None,
) -> Dict[str, Any]:
    res = uow.client.table("branch_treasury_requests").select("*").eq("id", request_id).limit(1).execute()
    if not getattr(res, "data", None):
        raise ValueError("Treasury request not found.")
    req = res.data[0]
    if _same_actor(actor, req.get("requested_by")):
        raise PermissionError("Four-Eyes Principle violation: You cannot approve or reject your own treasury request.")

    branch_id = str(req.get("branch_id") or "")
    kind = str(req.get("request_kind") or "").upper()
    act = action.strip().upper()
    if kind == "BRANCH_BANK_WITHDRAWAL":
        if act == "APPROVE":
            out = BranchTreasuryRequestService.approve_branch_bank_withdrawal(
                uow=uow,
                request_id=request_id,
                am_user_id=actor.id,
                assigned_branch_ids=[branch_id] if branch_id else [],
                review_notes=notes,
            )
        elif act == "REJECT":
            clean_notes = _require_reason(notes, 5, "rejecting a treasury request")
            out = BranchTreasuryRequestService.reject_branch_bank_withdrawal(
                uow=uow,
                request_id=request_id,
                am_user_id=actor.id,
                assigned_branch_ids=[branch_id] if branch_id else [],
                review_notes=clean_notes,
            )
        else:
            raise ValueError("Action must be 'APPROVE' or 'REJECT'.")
    elif kind == "CO_CASH_EXPENSE":
        if act == "APPROVE":
            out = BranchTreasuryRequestService.approve_co_cash_expense(
                uow=uow,
                request_id=request_id,
                bm_user_id=actor.id,
                branch_id=branch_id,
                review_notes=notes,
            )
        elif act == "REJECT":
            clean_notes = _require_reason(notes, 5, "rejecting an expense request")
            out = BranchTreasuryRequestService.reject_co_cash_expense(
                uow=uow,
                request_id=request_id,
                bm_user_id=actor.id,
                branch_id=branch_id,
                review_notes=clean_notes,
            )
        else:
            raise ValueError("Action must be 'APPROVE' or 'REJECT'.")
    else:
        raise ValueError(f"Unsupported treasury request kind '{kind}'.")

    _record_audit(uow, actor, f"SYSTEM_TREASURY_{act}", f"{act} treasury request #{request_id[:8]}.", "branch_treasury_requests", request_id)
    return out


def approve_or_reject_client_transfer(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    transfer_id: str,
    action: str,
    reason_or_notes: Optional[str] = None,
) -> Dict[str, Any]:
    res = uow.client.table("client_transfers").select("*").eq("transfer_id", transfer_id).limit(1).execute()
    if not getattr(res, "data", None):
        raise ValueError("Transfer request not found.")
    row = res.data[0]
    if _same_actor(actor, row.get("transferred_by")):
        raise PermissionError("Four-Eyes Principle violation: Initiator cannot approve or reject their own transfer.")

    act = action.strip().upper()
    now_iso = datetime.now().isoformat()
    uid = actor.id if _is_valid_uuid(actor.id) else None
    if act == "APPROVE":
        uow.client.table("client_transfers").update({
            "status": "PENDING_RECEIVING_BM",
            "approved_by": uid,
            "approved_at": now_iso,
            "notes": (reason_or_notes or "").strip() or f"Approved by {actor.username}",
        }).eq("transfer_id", transfer_id).execute()
        _record_audit(uow, actor, "SYSTEM_TRANSFER_APPROVE", f"Signed off transfer #{transfer_id[:8]}.", "client_transfers", transfer_id)
        return {"success": True, "status": "PENDING_RECEIVING_BM", "message": "Transfer signed off and forwarded to destination branch."}
    if act == "REJECT":
        clean_reason = _require_reason(reason_or_notes, 5, "rejecting a client transfer")
        uow.client.table("client_transfers").update({
            "status": "REJECTED",
            "rejected_by": uid,
            "rejected_at": now_iso,
            "rejection_reason": clean_reason,
            "notes": clean_reason,
        }).eq("transfer_id", transfer_id).execute()
        _record_audit(uow, actor, "SYSTEM_TRANSFER_REJECT", f"Rejected transfer #{transfer_id[:8]}: {clean_reason}", "client_transfers", transfer_id)
        return {"success": True, "status": "REJECTED", "message": "Transfer rejected."}
    raise ValueError("Action must be 'APPROVE' or 'REJECT'.")


def approve_or_reject_eod_confirmation(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    branch_id: str,
    closure_date: str,
    action: str,
    notes_or_reason: Optional[str] = None,
) -> Dict[str, Any]:
    t_date = date.fromisoformat(str(closure_date or "").strip()[:10])
    d_str = t_date.isoformat()
    act = action.strip().upper()

    mc_res = uow.client.table("master_cashbook").select("*").eq("branch_id", branch_id).eq("date", d_str).limit(1).execute()
    mc_row = mc_res.data[0] if getattr(mc_res, "data", None) else None
    if mc_row and mc_row.get("verified_by") and _same_actor(actor, str(mc_row.get("verified_by"))):
        raise PermissionError("Four-Eyes Principle violation: You cannot verify your own closed Master Cashbook.")

    existing = uow.client.table("area_eod_confirmations").select("*").eq("branch_id", branch_id).eq("closure_date", d_str).limit(1).execute()
    if act == "APPROVE":
        if not mc_row or str(mc_row.get("status") or "") not in ("Closed", "Verified"):
            raise ValueError("Branch Manager must close the Master Cashbook before confirmation.")
        mc_closing = float(mc_row.get("closing_balance") or 0.0)
        vault_cash = 0.0
        try:
            leg = (
                uow.client.table("financial_ledger_entries")
                .select("amount, side, financial_transactions!inner(posting_date)")
                .eq("branch_id", branch_id)
                .eq("account_code", "1000")
                .lte("financial_transactions.posting_date", d_str)
                .execute()
            )
            rows = getattr(leg, "data", None) or []
            deb = sum(float(r["amount"]) for r in rows if r.get("side") == "Debit")
            crd = sum(float(r["amount"]) for r in rows if r.get("side") == "Credit")
            vault_cash = round(deb - crd, 2)
        except Exception:
            pass
        variance = round(mc_closing - vault_cash, 2)
        payload = {
            "branch_id": branch_id,
            "closure_date": d_str,
            "status": "BRANCH_CONFIRMED",
            "confirmed_by": actor.full_name or actor.username,
            "acct_1000_balance": vault_cash,
            "cash_variance": variance,
            "notes": (notes_or_reason or "").strip() or f"Confirmed via System Control by {actor.username}",
            "confirmed_at": datetime.now().isoformat(),
        }
        if getattr(existing, "data", None):
            uow.client.table("area_eod_confirmations").update(payload).eq("id", existing.data[0]["id"]).execute()
        else:
            payload["area_name"] = "Enterprise Oversight"
            uow.client.table("area_eod_confirmations").insert(payload).execute()
        uow.client.table("master_cashbook").update({"status": "Verified"}).eq("branch_id", branch_id).eq("date", d_str).execute()
        try:
            uow.client.table("co_cashbooks").update({"status": "Verified"}).eq("branch_id", branch_id).eq("date", d_str).execute()
        except Exception:
            pass
        BusinessDateService.invalidate_operational_cache(branch_name_or_id=branch_id, target_date=t_date)
        _record_audit(uow, actor, "SYSTEM_EOD_CONFIRM", f"Confirmed EOD for branch {branch_id[:8]} on {d_str}.", "area_eod_confirmations", branch_id)
        return {"success": True, "status": "BRANCH_CONFIRMED", "message": f"Branch EOD confirmed for {d_str}."}

    if act == "REJECT":
        clean_reason = _require_reason(notes_or_reason, 5, "returning branch EOD")
        payload = {
            "branch_id": branch_id,
            "closure_date": d_str,
            "status": "REJECTED",
            "confirmed_by": actor.full_name or actor.username,
            "notes": f"Returned by {actor.username}: {clean_reason}",
            "confirmed_at": datetime.now().isoformat(),
        }
        if getattr(existing, "data", None):
            uow.client.table("area_eod_confirmations").update(payload).eq("id", existing.data[0]["id"]).execute()
        else:
            payload["area_name"] = "Enterprise Oversight"
            uow.client.table("area_eod_confirmations").insert(payload).execute()
        uow.client.table("master_cashbook").update({"status": "Open", "verified_by": None, "verified_at": None}).eq("branch_id", branch_id).eq("date", d_str).execute()
        try:
            uow.client.table("co_cashbooks").update({"status": "COMPLETED"}).eq("branch_id", branch_id).eq("date", d_str).execute()
        except Exception:
            pass
        BusinessDateService.invalidate_operational_cache(branch_name_or_id=branch_id, target_date=t_date)
        _record_audit(uow, actor, "SYSTEM_EOD_REJECT", f"Returned EOD for {d_str}: {clean_reason}", "area_eod_confirmations", branch_id)
        return {"success": True, "status": "REJECTED", "message": f"Branch EOD returned to Branch Manager for {d_str}."}

    raise ValueError("Action must be 'APPROVE' or 'REJECT'.")


# =============================================================================
# PHASE 3: REGIONS & ZONES HIERARCHY
# =============================================================================

def list_hierarchy(uow: SupabaseUnitOfWork) -> Dict[str, Any]:
    r_res = uow.client.table("regions").select("*").order("name").execute()
    z_res = uow.client.table("zones").select("*").order("name").execute()
    regions = getattr(r_res, "data", None) or []
    zones = getattr(z_res, "data", None) or []
    r_map = {str(r.get("region_id") or ""): r.get("name") or "" for r in regions}
    for z in zones:
        z["region_name"] = r_map.get(str(z.get("region_id") or ""), "Unassigned")
    return {"regions": regions, "zones": zones}


def upsert_region(uow: SupabaseUnitOfWork, actor: CurrentUser, name: str, region_id: Optional[str] = None) -> Dict[str, Any]:
    clean = (name or "").strip()
    if not clean:
        raise ValueError("Region name is required.")
    now_iso = _utc_now_iso()
    if region_id:
        uow.client.table("regions").update({"name": clean, "updated_at": now_iso}).eq("region_id", region_id).execute()
        _record_audit(uow, actor, "SUPERADMIN_REGION_UPDATE", f"Updated region '{clean}'.", "regions", region_id)
        return {"region_id": region_id, "name": clean}
    rid = str(uuid.uuid4())
    row = {"region_id": rid, "name": clean, "created_at": now_iso, "updated_at": now_iso}
    uow.client.table("regions").insert(row).execute()
    _record_audit(uow, actor, "SUPERADMIN_REGION_CREATE", f"Created region '{clean}'.", "regions", rid)
    return row


def upsert_zone(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    name: str,
    region_id: Optional[str] = None,
    zone_id: Optional[str] = None,
) -> Dict[str, Any]:
    clean = (name or "").strip()
    if not clean:
        raise ValueError("Zone name is required.")
    now_iso = _utc_now_iso()
    if zone_id:
        upd: Dict[str, Any] = {"name": clean, "updated_at": now_iso}
        if region_id is not None:
            upd["region_id"] = region_id or None
        uow.client.table("zones").update(upd).eq("zone_id", zone_id).execute()
        _record_audit(uow, actor, "SUPERADMIN_ZONE_UPDATE", f"Updated zone '{clean}'.", "zones", zone_id)
        return {"zone_id": zone_id, **upd}
    zid = str(uuid.uuid4())
    row = {"zone_id": zid, "name": clean, "region_id": region_id or None, "created_at": now_iso, "updated_at": now_iso}
    uow.client.table("zones").insert(row).execute()
    _record_audit(uow, actor, "SUPERADMIN_ZONE_CREATE", f"Created zone '{clean}'.", "zones", zid)
    return row


# =============================================================================
# PHASE 3: LOANS NON-FINANCIAL ADMIN & SCHEDULE SHIFT
# =============================================================================

def list_loans_admin(
    uow: SupabaseUnitOfWork,
    branch_id: Optional[str] = None,
    status_filter: Optional[str] = None,
    officer_id: Optional[str] = None,
    search: Optional[str] = None,
    limit: int = 50,
    offset: int = 0,
) -> Dict[str, Any]:
    safe_limit = min(max(1, int(limit)), 100)
    safe_offset = max(0, int(offset))

    b_map = {str(b["branch_id"]): b.get("name") or "" for b in (getattr(uow.client.table("branches").select("branch_id, name").execute(), "data", None) or []) if b.get("branch_id")}
    u_map = {str(u["id"]): (u.get("full_name") or u.get("username") or "") for u in (getattr(uow.client.table("app_users").select("id, username, full_name").execute(), "data", None) or []) if u.get("id")}
    p_map = {str(p["product_id"]): p.get("name") or "" for p in (getattr(uow.client.table("loan_products").select("product_id, name").execute(), "data", None) or []) if p.get("product_id")}

    q = uow.client.table("loans").select("*, clients(client_id, name, client_code, group_id)", count="exact").eq("is_deleted", False).order("created_at", desc=True)
    if branch_id and branch_id != "ALL":
        q = q.eq("branch_id", branch_id)
    if status_filter and status_filter != "ALL":
        q = q.eq("status", status_filter)
    if officer_id and officer_id != "ALL":
        q = q.eq("officer_id", officer_id)
    if search and search.strip():
        s = search.strip()
        if _is_valid_uuid(s):
            q = q.eq("loan_id", s)
        else:
            c_hits = getattr(
                uow.client.table("clients").select("client_id").or_(f"name.ilike.%{s}%,client_code.ilike.%{s}%").limit(50).execute(),
                "data",
                None,
            ) or []
            c_ids = [str(c["client_id"]) for c in c_hits if c.get("client_id")]
            if c_ids:
                q = q.in_("client_id", c_ids)
            else:
                return {"items": [], "total": 0, "limit": safe_limit, "offset": safe_offset}

    res = q.range(safe_offset, safe_offset + safe_limit - 1).execute()
    rows = getattr(res, "data", None) or []
    total = int(getattr(res, "count", None) or len(rows))

    items = []
    for r in rows:
        cl = r.get("clients") if isinstance(r.get("clients"), dict) else {}
        ext = r.get("extra_fields") if isinstance(r.get("extra_fields"), dict) else {}
        bid = str(r.get("branch_id") or "")
        oid = str(r.get("officer_id") or "")
        pid = str(r.get("product_id") or "")
        items.append({
            "loan_id": str(r.get("loan_id") or ""),
            "client_id": str(r.get("client_id") or ""),
            "client_name": cl.get("name") or "Unknown",
            "client_code": cl.get("client_code") or "",
            "group_id": str(cl.get("group_id") or ""),
            "branch_id": bid,
            "branch_name": b_map.get(bid, "Unknown"),
            "officer_id": oid,
            "officer_name": u_map.get(oid, "Unassigned"),
            "product_id": pid,
            "product_name": p_map.get(pid, "Unknown"),
            "status": r.get("status") or "Pending",
            "loan_amount": float(r.get("loan_amount") or 0.0),
            "active_credit": float(r.get("active_credit") or 0.0),
            "total_due": float(r.get("total_due") or 0.0),
            "disbursement_date": str(r.get("disbursement_date") or "")[:10],
            "expected_end_date": str(r.get("expected_end_date") or "")[:10],
            "admin_notes": str(ext.get("admin_notes") or ""),
        })
    return {"items": items, "total": total, "limit": safe_limit, "offset": safe_offset}


def update_loan_non_financial(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    loan_id: str,
    officer_id: Optional[str] = None,
    notes: Optional[str] = None,
) -> Dict[str, Any]:
    l_res = uow.client.table("loans").select("loan_id, officer_id, extra_fields, status").eq("loan_id", loan_id).limit(1).execute()
    if not getattr(l_res, "data", None):
        raise ValueError("Loan record not found.")
    cur = l_res.data[0]
    updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
    if officer_id is not None:
        clean_oid = str(officer_id).strip() or None
        if clean_oid:
            u_chk = uow.client.table("app_users").select("id").eq("id", clean_oid).limit(1).execute()
            if not getattr(u_chk, "data", None):
                raise ValueError("Target officer does not exist.")
        updates["officer_id"] = clean_oid
    if notes is not None:
        ext = cur.get("extra_fields")
        if isinstance(ext, str):
            try:
                ext = json.loads(ext)
            except Exception:
                ext = {}
        ext_dict = dict(ext) if isinstance(ext, dict) else {}
        ext_dict["admin_notes"] = str(notes).strip()
        updates["extra_fields"] = ext_dict

    uow.client.table("loans").update(updates).eq("loan_id", loan_id).execute()
    _record_audit(uow, actor, "SYSTEM_LOAN_METADATA_UPDATE", f"Updated non-financial metadata on loan #{loan_id[:8]}: keys={list(updates.keys())}.", "loans", loan_id)
    return {"success": True, "loan_id": loan_id, "message": "Loan metadata updated cleanly."}


def _next_valid_working_day(candidate: date, closures: list, target_weekday: Optional[int] = None) -> date:
    d = candidate
    for _ in range(90):
        ok, _ = BusinessDateService.is_working_day(d, custom_closures=closures)
        if ok and (target_weekday is None or d.weekday() == target_weekday):
            return d
        d += timedelta(days=1)
    return candidate


def shift_loan_schedules(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    *,
    branch_id: str,
    from_date: str,
    group_id: Optional[str] = None,
    loan_id: Optional[str] = None,
    target_meeting_day: Optional[str] = None,
    reason: Optional[str] = None,
    dry_run: bool = True,
) -> Dict[str, Any]:
    """
    Shifts ONLY unpaid Pending future installments (>= from_date) away from weekends,
    holidays, or branch closures (or aligns them to target_meeting_day).
    Supports dry_run=True to inspect diffs before writing any rows.
    """
    if not dry_run:
        clean_reason = _require_reason(reason, 10, "applying a bulk loan schedule shift")
    else:
        clean_reason = str(reason or "Preview").strip()

    try:
        anchor_from = date.fromisoformat(str(from_date or "").strip()[:10])
    except Exception:
        raise ValueError("Invalid from_date format. Expected YYYY-MM-DD.")

    target_wd: Optional[int] = None
    if target_meeting_day and target_meeting_day.strip():
        wd_key = target_meeting_day.strip().lower()
        if wd_key not in _WEEKDAY_MAP or _WEEKDAY_MAP[wd_key] >= 5:
            raise ValueError("target_meeting_day must be Monday through Friday.")
        target_wd = _WEEKDAY_MAP[wd_key]

    l_q = uow.client.table("loans").select("loan_id, client_id, branch_id, product_id, status").eq("branch_id", branch_id).eq("is_deleted", False).in_("status", ["Active", "Approved", "Pending", "Defaulter"])
    if loan_id:
        l_q = l_q.eq("loan_id", loan_id)
    loans = getattr(l_q.execute(), "data", None) or []

    if group_id and not loan_id:
        c_res = uow.client.table("clients").select("client_id").eq("group_id", group_id).eq("is_deleted", False).execute()
        c_ids = {str(c["client_id"]) for c in (getattr(c_res, "data", None) or []) if c.get("client_id")}
        loans = [l for l in loans if str(l.get("client_id") or "") in c_ids]

    if not loans:
        return {"dry_run": dry_run, "affected_count": 0, "diffs": [], "message": "No matching active loans found."}

    p_map = {
        str(p["product_id"]): str(p.get("repayment_cycle") or "Weekly")
        for p in (getattr(uow.client.table("loan_products").select("product_id, repayment_cycle").execute(), "data", None) or [])
        if p.get("product_id")
    }
    closures = BusinessDateService.get_branch_closures(uow, branch_id)
    loan_ids = [str(l["loan_id"]) for l in loans]
    loan_cycle = {str(l["loan_id"]): p_map.get(str(l.get("product_id") or ""), "Weekly") for l in loans}

    sched_rows: List[Dict[str, Any]] = []
    for i in range(0, len(loan_ids), 100):
        chunk = loan_ids[i:i + 100]
        s_res = (
            uow.client.table("loan_schedule")
            .select("id, loan_id, installment_number, due_date, status, paid_amount")
            .in_("loan_id", chunk)
            .eq("status", "Pending")
            .gte("due_date", anchor_from.isoformat())
            .order("installment_number")
            .execute()
        )
        sched_rows.extend(getattr(s_res, "data", None) or [])

    by_loan: Dict[str, List[Dict[str, Any]]] = {}
    for row in sched_rows:
        if float(row.get("paid_amount") or 0.0) > 0.0:
            continue
        by_loan.setdefault(str(row["loan_id"]), []).append(row)

    diffs: List[Dict[str, Any]] = []
    for lid, rows in by_loan.items():
        rows.sort(key=lambda r: int(r.get("installment_number") or 0))
        cycle = loan_cycle.get(lid, "Weekly").lower()
        step_days = 1 if cycle == "daily" else (28 if cycle == "monthly" else 7)
        prev_new: Optional[date] = None

        for row in rows:
            old_str = str(row.get("due_date") or "")[:10]
            try:
                old_d = date.fromisoformat(old_str)
            except Exception:
                continue

            if prev_new is None:
                cand = _next_valid_working_day(old_d, closures, target_weekday=target_wd)
            else:
                min_next = prev_new + timedelta(days=step_days)
                base_cand = max(old_d, min_next) if target_wd or old_d < min_next else old_d
                cand = _next_valid_working_day(base_cand, closures, target_weekday=target_wd)
                if cand <= prev_new:
                    cand = _next_valid_working_day(prev_new + timedelta(days=1), closures, target_weekday=target_wd)

            prev_new = cand
            if cand.isoformat() != old_str:
                diffs.append({
                    "schedule_id": str(row.get("id") or ""),
                    "loan_id": lid,
                    "installment_number": int(row.get("installment_number") or 0),
                    "old_due_date": old_str,
                    "new_due_date": cand.isoformat(),
                })

    if not dry_run and diffs:
        now_iso = _utc_now_iso()
        for item in diffs:
            uow.client.table("loan_schedule").update({
                "due_date": item["new_due_date"],
                "updated_at": now_iso,
            }).eq("id", item["schedule_id"]).eq("status", "Pending").execute()
        _record_audit(
            uow,
            actor,
            "SUPERADMIN_SCHEDULE_SHIFT",
            f"Shifted {len(diffs)} future Pending schedule rows from {anchor_from.isoformat()} in branch {branch_id[:8]}. Reason: {clean_reason}",
            "loan_schedule",
            loan_id or group_id or branch_id,
        )

    return {
        "dry_run": dry_run,
        "affected_count": len(diffs),
        "diffs": diffs[:250],
        "message": (
            f"Dry-run preview: {len(diffs)} Pending installment(s) will be shifted."
            if dry_run
            else f"Updated due dates for {len(diffs)} Pending installment(s)."
        ),
    }


# =============================================================================
# PHASE 3: GUARANTORS, GROUP SEQUENCE RESYNC & KYC DOCUMENTS
# =============================================================================

def list_member_guarantors(uow: SupabaseUnitOfWork, client_id: str) -> Dict[str, Any]:
    c_res = uow.client.table("clients").select("client_id, name, next_of_kin").eq("client_id", client_id).limit(1).execute()
    if not getattr(c_res, "data", None):
        raise ValueError("Member not found.")
    client_row = c_res.data[0]
    loans = getattr(uow.client.table("loans").select("loan_id").eq("client_id", client_id).execute(), "data", None) or []
    loan_ids = [str(l["loan_id"]) for l in loans if l.get("loan_id")]

    links: List[Dict[str, Any]] = []
    if loan_ids:
        lg_res = uow.client.table("loan_guarantors").select("id, loan_id, guarantor_id, relationship, signature_url, guarantors(*)").in_("loan_id", loan_ids).execute()
        for r in (getattr(lg_res, "data", None) or []):
            g = r.get("guarantors") if isinstance(r.get("guarantors"), dict) else {}
            links.append({
                "link_id": str(r.get("id") or ""),
                "loan_id": str(r.get("loan_id") or ""),
                "guarantor_id": str(r.get("guarantor_id") or ""),
                "relationship": r.get("relationship") or "",
                "name": g.get("name") or "",
                "phone": g.get("phone") or "",
                "address": g.get("address") or "",
                "occupation": g.get("occupation") or "",
                "business_address": g.get("business_address") or "",
                "id_means": g.get("id_means") or "",
                "id_number": g.get("id_number") or "",
            })

    return {
        "client_id": client_id,
        "client_name": client_row.get("name") or "",
        "next_of_kin": client_row.get("next_of_kin"),
        "normalized_guarantors": links,
    }


def update_guarantor_record(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    guarantor_id: str,
    data: Dict[str, Any],
) -> Dict[str, Any]:
    g_res = uow.client.table("guarantors").select("*").eq("guarantor_id", guarantor_id).limit(1).execute()
    if not getattr(g_res, "data", None):
        raise ValueError("Guarantor record not found.")
    updates: Dict[str, Any] = {}
    for col in ("name", "phone", "address", "occupation", "business_address", "id_means", "id_number"):
        if col in data and data[col] is not None:
            val = str(data[col]).strip()
            if col == "name" and not val:
                raise ValueError("Guarantor name cannot be empty.")
            updates[col] = val or None
    if updates:
        uow.client.table("guarantors").update(updates).eq("guarantor_id", guarantor_id).execute()
        _record_audit(uow, actor, "SYSTEM_GUARANTOR_UPDATE", f"Updated guarantor #{guarantor_id[:8]} fields={list(updates.keys())}.", "guarantors", guarantor_id)
    res_new = uow.client.table("guarantors").select("*").eq("guarantor_id", guarantor_id).limit(1).execute()
    return res_new.data[0] if getattr(res_new, "data", None) else {**g_res.data[0], **updates}


def sync_normalized_guarantors_for_client(uow: SupabaseUnitOfWork, client_id: str, g_patch: Dict[str, Any]) -> None:
    """Propagates member-level guarantor patches to normalized public.guarantors rows when linked."""
    loans = getattr(uow.client.table("loans").select("loan_id").eq("client_id", client_id).execute(), "data", None) or []
    loan_ids = [str(l["loan_id"]) for l in loans if l.get("loan_id")]
    if not loan_ids:
        return
    lg_rows = getattr(uow.client.table("loan_guarantors").select("guarantor_id").in_("loan_id", loan_ids).execute(), "data", None) or []
    g_ids = list({str(r.get("guarantor_id")) for r in lg_rows if r.get("guarantor_id")})
    if not g_ids:
        return
    upd: Dict[str, Any] = {}
    if g_patch.get("full_name") is not None:
        upd["name"] = str(g_patch["full_name"]).strip()
    if g_patch.get("office_address") is not None:
        upd["business_address"] = str(g_patch["office_address"]).strip()
    for f in ("phone", "address", "occupation", "id_means", "id_number"):
        if g_patch.get(f) is not None:
            upd[f] = str(g_patch[f]).strip()
    if upd:
        for gid in g_ids:
            uow.client.table("guarantors").update(upd).eq("guarantor_id", gid).execute()


def resync_group_sequence(uow: SupabaseUnitOfWork, actor: CurrentUser, group_id: str) -> Dict[str, Any]:
    g_res = uow.client.table("groups").select("group_id, name, current_member_sequence").eq("group_id", group_id).limit(1).execute()
    if not getattr(g_res, "data", None):
        raise ValueError("Group not found.")
    grp = g_res.data[0]
    # Query only members explicitly bound to this group (excludes individual group_id IS NULL clients)
    c_res = uow.client.table("clients").select("client_code").eq("group_id", group_id).eq("is_deleted", False).execute()
    rows = getattr(c_res, "data", None) or []
    max_seq = len(rows)
    for r in rows:
        code = str(r.get("client_code") or "").strip()
        m = re.search(r"(\d+)$", code)
        if m:
            try:
                max_seq = max(max_seq, int(m.group(1)))
            except Exception:
                pass
    old_seq = int(grp.get("current_member_sequence") or 0)
    uow.client.table("groups").update({
        "current_member_sequence": max_seq,
        "updated_at": _utc_now_iso(),
    }).eq("group_id", group_id).execute()
    _record_audit(uow, actor, "SYSTEM_GROUP_SEQUENCE_RESYNC", f"Resynced member sequence for '{grp.get('name')}' ({old_seq} -> {max_seq}).", "groups", group_id)
    return {"success": True, "group_id": group_id, "previous_sequence": old_seq, "current_member_sequence": max_seq}


def _resolve_signed_storage_entry(uow: SupabaseUnitOfWork, label: str, raw_url: Optional[str]) -> Optional[Dict[str, Any]]:
    raw = str(raw_url or "").strip()
    if not raw:
        return None
    bucket = None
    obj_path = None
    for b in _ALLOWED_STORAGE_BUCKETS:
        marker = f"/{b}/"
        if marker in raw:
            bucket = b
            obj_path = raw.split(marker, 1)[1].split("?", 1)[0].lstrip("/")
            break
    if not bucket and not raw.startswith("http"):
        bucket = "client-ids"
        obj_path = raw.lstrip("/")

    signed_url = raw if raw.startswith("http") else ""
    if bucket and obj_path:
        try:
            signed_res = uow.client.storage.from_(bucket).create_signed_url(obj_path, 600)
            if isinstance(signed_res, dict):
                signed_url = signed_res.get("signedURL") or signed_res.get("signedUrl") or signed_url
        except Exception:
            pass
    return {
        "label": label,
        "bucket": bucket,
        "path": obj_path,
        "signed_url": signed_url,
    }


def get_member_documents(uow: SupabaseUnitOfWork, client_id: str) -> Dict[str, Any]:
    c_res = uow.client.table("clients").select("client_id, name, passport_url, signature_url, id_card_url").eq("client_id", client_id).limit(1).execute()
    if not getattr(c_res, "data", None):
        raise ValueError("Member not found.")
    c = c_res.data[0]
    docs: List[Dict[str, Any]] = []
    for lbl, col in [("Member Passport", "passport_url"), ("Member ID Card", "id_card_url"), ("Member Signature", "signature_url")]:
        entry = _resolve_signed_storage_entry(uow, lbl, c.get(col))
        if entry:
            docs.append(entry)

    loans = getattr(uow.client.table("loans").select("loan_id, guarantor_id_card_url, guarantor_passport_url").eq("client_id", client_id).execute(), "data", None) or []
    for l in loans:
        for lbl, col in [(f"Loan {str(l.get('loan_id'))[:6]} Guarantor ID", "guarantor_id_card_url"), (f"Loan {str(l.get('loan_id'))[:6]} Guarantor Passport", "guarantor_passport_url")]:
            entry = _resolve_signed_storage_entry(uow, lbl, l.get(col))
            if entry:
                docs.append(entry)
    return {"client_id": client_id, "client_name": c.get("name") or "", "documents": docs}


def delete_storage_object(uow: SupabaseUnitOfWork, actor: CurrentUser, bucket: str, path: str, reason: str) -> Dict[str, Any]:
    clean_reason = _require_reason(reason, 5, "deleting a stored KYC object")
    clean_bucket = str(bucket or "").strip()
    if clean_bucket not in _ALLOWED_STORAGE_BUCKETS:
        raise ValueError(f"Bucket '{clean_bucket}' is not permitted for storage cleanup.")
    clean_path = str(path or "").strip().lstrip("/")
    if not clean_path or ".." in clean_path:
        raise ValueError("Invalid storage object path.")
    uow.client.storage.from_(clean_bucket).remove([clean_path])
    _record_audit(uow, actor, "SUPERADMIN_STORAGE_DELETE", f"Removed {clean_bucket}/{clean_path}. Reason: {clean_reason}", "storage.objects", None)
    return {"success": True, "bucket": clean_bucket, "path": clean_path, "message": f"Deleted '{clean_path}' from '{clean_bucket}'."}


# =============================================================================
# PHASE 4: IDEMPOTENCY, TOKEN PRUNING, FULL EXPLORER CSV, ACCOUNTING & META
# =============================================================================

def list_idempotency_keys(
    uow: SupabaseUnitOfWork,
    status_filter: Optional[str] = None,
    branch_id: Optional[str] = None,
    search: Optional[str] = None,
    limit: int = 80,
) -> List[Dict[str, Any]]:
    q = uow.client.table("idempotency_keys").select("key, scope, status, response_code, created_at, locked_at, expires_at, user_id, branch_id").order("created_at", desc=True).limit(limit)
    if status_filter and status_filter != "ALL":
        q = q.eq("status", status_filter)
    if branch_id and branch_id != "ALL":
        q = q.eq("branch_id", branch_id)
    if search and search.strip():
        s = search.strip()
        q = q.or_(f"key.ilike.%{s}%,scope.ilike.%{s}%")
    rows = getattr(q.execute(), "data", None) or []
    now_dt = _utc_now()
    out = []
    for r in rows:
        locked_dt = _parse_iso_dt(r.get("locked_at") or r.get("created_at"))
        age_sec = int((now_dt - locked_dt).total_seconds()) if locked_dt else 0
        out.append({
            **r,
            "is_stale_lock": str(r.get("status") or "").upper() == "IN_PROGRESS" and age_sec >= 600,
            "age_seconds": max(0, age_sec),
        })
    return out


def release_stale_idempotency_key(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    key: str,
    reason: str,
) -> Dict[str, Any]:
    clean_reason = _require_reason(reason, 10, "releasing an offline sync lock")
    clean_key = str(key or "").strip()
    res = uow.client.table("idempotency_keys").select("*").eq("key", clean_key).limit(1).execute()
    if not getattr(res, "data", None):
        raise ValueError("Idempotency key not found.")
    row = res.data[0]
    cur_st = str(row.get("status") or "").upper()
    if cur_st == "COMMITTED":
        raise ValueError("Committed idempotency keys cannot be released or replayed.")
    if cur_st != "IN_PROGRESS":
        raise ValueError(f"Only stale IN_PROGRESS locks can be released (current status: {cur_st}).")

    locked_dt = _parse_iso_dt(row.get("locked_at") or row.get("created_at"))
    if locked_dt is not None:
        age_sec = (_utc_now() - locked_dt).total_seconds()
        if age_sec < 600:
            rem = int(600 - age_sec)
            raise ValueError(f"Lock is still active ({int(age_sec)}s old). Wait {rem}s before releasing.")

    uow.client.table("idempotency_keys").update({
        "status": "FAILED",
        "locked_at": None,
        "response_code": 499,
        "response_body": {"error": "Stale lock released by Super Admin", "reason": clean_reason},
    }).eq("key", clean_key).eq("status", "IN_PROGRESS").execute()
    _record_audit(uow, actor, "SUPERADMIN_IDEMPOTENCY_RELEASE", f"Released stale IN_PROGRESS key '{clean_key}'. Reason: {clean_reason}", "idempotency_keys", None)
    return {"success": True, "key": clean_key, "status": "FAILED", "message": "Stale sync lock released cleanly."}


def prune_security_tokens(uow: SupabaseUnitOfWork, actor: CurrentUser) -> Dict[str, Any]:
    def _cnt(tbl: str) -> int:
        res = uow.client.table(tbl).select("*", count="exact").limit(1).execute()
        return int(getattr(res, "count", None) or 0)

    before_revoked = _cnt("revoked_tokens")
    before_nonces = _cnt("mfa_replay_nonces")
    uow.client.rpc("prune_expired_revoked_tokens", {}).execute()
    uow.client.rpc("prune_expired_mfa_replay_nonces", {}).execute()
    after_revoked = _cnt("revoked_tokens")
    after_nonces = _cnt("mfa_replay_nonces")

    pruned_revoked = max(0, before_revoked - after_revoked)
    pruned_nonces = max(0, before_nonces - after_nonces)
    _record_audit(
        uow,
        actor,
        "SUPERADMIN_PRUNE_SECURITY_TOKENS",
        f"Pruned {pruned_revoked} expired revoked_tokens and {pruned_nonces} expired mfa_replay_nonces.",
        "revoked_tokens",
        None,
    )
    return {
        "success": True,
        "revoked_tokens": {"before": before_revoked, "after": after_revoked, "pruned": pruned_revoked},
        "mfa_replay_nonces": {"before": before_nonces, "after": after_nonces, "pruned": pruned_nonces},
        "message": f"Pruned {pruned_revoked} expired token(s) and {pruned_nonces} expired 2FA nonce(s).",
    }


def export_records_csv(
    uow: SupabaseUnitOfWork,
    entity: str,
    branch_id: Optional[str] = None,
    search: Optional[str] = None,
    max_rows: int = 5000,
) -> Tuple[str, str]:
    meta = FULL_INSPECTABLE_TABLES.get(entity)
    if not meta:
        raise ValueError(f"Entity '{entity}' is not available in the Record Explorer.")
    cap = min(max(1, int(max_rows)), 5000)

    q = uow.client.table(entity).select("*").order(meta["order_col"], desc=True)
    if meta["has_branch"] and branch_id and branch_id != "ALL":
        q = q.eq("branch_id", branch_id)
    if search and search.strip() and meta["search_cols"]:
        s = search.strip()
        clauses = [f"{col}.ilike.%{s}%" for col in meta["search_cols"]]
        q = q.or_(",".join(clauses))

    raw_rows = getattr(q.limit(cap).execute(), "data", None) or []
    sanitized_rows: List[Dict[str, Any]] = []
    columns: List[str] = []
    for row in raw_rows:
        if isinstance(row, dict):
            clean = {k: v for k, v in row.items() if k not in SCRUBBED_COLUMNS}
            for col in clean.keys():
                if col not in columns:
                    columns.append(col)
            sanitized_rows.append(clean)
    csv_text = rows_to_scrubbed_csv(sanitized_rows, columns)
    filename = f"icare_{entity}_{date.today().isoformat()}.csv"
    return filename, csv_text


def list_accounting_rules(uow: SupabaseUnitOfWork) -> Dict[str, Any]:
    coa = getattr(uow.client.table("chart_of_accounts").select("*").order("account_code").execute(), "data", None) or []
    rules = getattr(uow.client.table("posting_rules").select("*").order("event_type").order("version", desc=True).execute(), "data", None) or []
    return {"accounts": coa, "posting_rules": rules}


def toggle_posting_rule(uow: SupabaseUnitOfWork, actor: CurrentUser, rule_id: str, enabled: bool, reason: str) -> Dict[str, Any]:
    clean_reason = _require_reason(reason, 10, "toggling an accounting posting rule")
    r_res = uow.client.table("posting_rules").select("*").eq("id", rule_id).limit(1).execute()
    if not getattr(r_res, "data", None):
        raise ValueError("Posting rule not found.")
    row = r_res.data[0]
    uow.client.table("posting_rules").update({"enabled": bool(enabled)}).eq("id", rule_id).execute()
    _record_audit(uow, actor, "SUPERADMIN_POSTING_RULE_TOGGLE", f"Set rule '{row.get('event_type')}' v{row.get('version')} enabled={bool(enabled)}. Reason: {clean_reason}", "posting_rules", rule_id)
    return {"success": True, "id": rule_id, "enabled": bool(enabled)}


def create_posting_rule_version(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    event_type: str,
    debit_account: str,
    credit_account: str,
    reason: str,
    effective_from: Optional[str] = None,
) -> Dict[str, Any]:
    clean_reason = _require_reason(reason, 10, "creating a new posting rule version")
    ev = str(event_type or "").strip()
    dr = str(debit_account or "").strip()
    cr = str(credit_account or "").strip()
    if not ev or not dr or not cr or dr == cr:
        raise ValueError("Event type, distinct debit account, and credit account are required.")

    coa = getattr(uow.client.table("chart_of_accounts").select("account_code").in_("account_code", [dr, cr]).execute(), "data", None) or []
    found_codes = {str(r["account_code"]) for r in coa if r.get("account_code")}
    if dr not in found_codes or cr not in found_codes:
        raise ValueError("Both debit and credit account codes must exist in Chart of Accounts.")

    prev = getattr(uow.client.table("posting_rules").select("id, version").eq("event_type", ev).order("version", desc=True).execute(), "data", None) or []
    next_ver = (int(prev[0].get("version") or 0) + 1) if prev else 1
    new_id = str(uuid.uuid4())
    eff = effective_from[:10] if effective_from else date.today().isoformat()
    record = {
        "id": new_id,
        "event_type": ev,
        "debit_account": dr,
        "credit_account": cr,
        "version": next_ver,
        "effective_from": eff,
        "effective_to": None,
        "enabled": True,
        "created_at": _utc_now_iso(),
    }
    uow.client.table("posting_rules").insert(record).execute()
    _record_audit(uow, actor, "SUPERADMIN_POSTING_RULE_CREATE", f"Created posting rule '{ev}' v{next_ver} (DR {dr} / CR {cr}). Reason: {clean_reason}", "posting_rules", new_id)
    return record


def list_client_statuses_detail(uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
    res = uow.client.table("client_statuses").select("*").order("sort_order").execute()
    return getattr(res, "data", None) or []


def update_client_status_metadata(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    status_id: str,
    data: Dict[str, Any],
) -> Dict[str, Any]:
    res = uow.client.table("client_statuses").select("*").eq("status_id", status_id).limit(1).execute()
    if not getattr(res, "data", None):
        raise ValueError("Client status not found.")
    cur = res.data[0]
    updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
    if "description" in data and data["description"] is not None:
        updates["description"] = str(data["description"]).strip()
    if "color_code" in data and data["color_code"] is not None:
        updates["color_code"] = str(data["color_code"]).strip()
    if "sort_order" in data and data["sort_order"] is not None:
        updates["sort_order"] = max(0, int(data["sort_order"]))
    # Guard system status names per BR-CLI-002
    if "name" in data and data["name"] is not None and str(data["name"]).strip() != str(cur.get("name") or ""):
        if cur.get("is_system"):
            raise ValueError(f"System lifecycle status '{cur.get('name')}' cannot be renamed.")
        updates["name"] = str(data["name"]).strip()

    uow.client.table("client_statuses").update(updates).eq("status_id", status_id).execute()
    ClientStatusService._cache = {}
    _record_audit(uow, actor, "SUPERADMIN_CLIENT_STATUS_META", f"Updated status metadata for '{cur.get('name')}'.", "client_statuses", status_id)
    refreshed = uow.client.table("client_statuses").select("*").eq("status_id", status_id).limit(1).execute()
    return refreshed.data[0] if getattr(refreshed, "data", None) else {**cur, **updates}


def list_notifications_admin(uow: SupabaseUnitOfWork, limit: int = 60) -> List[Dict[str, Any]]:
    res = uow.client.table("notifications").select("*").order("created_at", desc=True).limit(limit).execute()
    return getattr(res, "data", None) or []


def create_notification_admin(
    uow: SupabaseUnitOfWork,
    actor: CurrentUser,
    notice_type: str,
    recipient: str,
    title: str,
    message: str,
) -> Dict[str, Any]:
    clean_title = (title or "").strip()
    clean_msg = (message or "").strip()
    if not clean_title or not clean_msg:
        raise ValueError("Title and message are required for a broadcast notification.")
    nid = str(uuid.uuid4())
    row = {
        "id": nid,
        "type": (notice_type or "SYSTEM_BROADCAST").strip(),
        "recipient": (recipient or "ALL").strip(),
        "payload": {"title": clean_title, "message": clean_msg, "sender": actor.username},
        "status": "PENDING",
        "created_at": _utc_now_iso(),
    }
    uow.client.table("notifications").insert(row).execute()
    _record_audit(uow, actor, "SUPERADMIN_NOTIFICATION_CREATE", f"Created notice '{clean_title}' for {row['recipient']}.", "notifications", nid)
    return row
