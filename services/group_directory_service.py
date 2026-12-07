"""
Branch-Level Groups & Members Directory Service (BIA-BM-GROUPS-001 Rev 2).
Provides paginated, branch-scoped directory views, normalized group metadata/leader
resolution, same-CO member moves, atomic CO reassignment cascades, and secure exports.
Zero CO modifications; strictly backed by live Supabase tables and fetch_all_paginated.
"""
from datetime import date, datetime, timezone
import csv
import io
import uuid
from typing import Any, Dict, List, Optional, Tuple

import pandas as pd

from config.roles import is_operational_branch_row
from database.query_utils import fetch_all_paginated
from database.repositories.unit_of_work import SupabaseUnitOfWork
from models.user import CurrentUser
from services.business_date_service import BusinessDateService
from services.rbac_scope_service import RBACScopeService, UnknownRoleError

_MEETING_DAYS_ORDER = ["Daily", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
_OPEN_LOAN_STATUSES = {"active", "approved", "defaulter"}
_CASCADE_LOAN_STATUS_VALUES = [
    "Active", "ACTIVE", "Approved", "APPROVED", "Pending", "PENDING", "Defaulter", "DEFAULTER"
]
_READ_ROLES = {"Branch Manager", "Area Manager", "Admin", "Auditor"}
_WRITE_ROLES = {"Branch Manager", "Area Manager", "Admin"}


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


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


def _clean_text(val: Any) -> str:
    if val is None:
        return ""
    s = str(val).strip()
    return "" if s.lower() in ("none", "null") else s


def _extract_user_role(row: Dict[str, Any]) -> str:
    ur = row.get("user_roles")
    if isinstance(ur, list) and ur:
        first = ur[0] or {}
        if isinstance(first, dict):
            r_obj = first.get("roles")
            if isinstance(r_obj, dict) and r_obj.get("name"):
                return str(r_obj["name"])
            if first.get("name"):
                return str(first["name"])
    elif isinstance(ur, dict):
        r_obj = ur.get("roles")
        if isinstance(r_obj, dict) and r_obj.get("name"):
            return str(r_obj["name"])
    return str(row.get("role") or "")


def _empty_lifecycle_dict() -> Dict[str, Any]:
    return {
        "registered": 0,
        "pending_loan_included": 0,
        "on_loan": 0,
        "completed": 0,
        "defaulters": 0,
        "closed": 0,
        "extra_counts": {},
        "total": 0,
    }


def _bump_lifecycle(bucket: Dict[str, Any], display_status: str, has_pending_loan: bool) -> None:
    bucket["total"] = int(bucket["total"]) + 1
    if has_pending_loan:
        bucket["pending_loan_included"] = int(bucket["pending_loan_included"]) + 1
    ds_low = display_status.strip().lower()
    if ds_low == "registered":
        bucket["registered"] = int(bucket["registered"]) + 1
    elif ds_low == "on loan":
        bucket["on_loan"] = int(bucket["on_loan"]) + 1
    elif ds_low == "completed":
        bucket["completed"] = int(bucket["completed"]) + 1
    elif ds_low in ("defaulter", "defaulters"):
        bucket["defaulters"] = int(bucket["defaulters"]) + 1
    elif ds_low == "closed":
        bucket["closed"] = int(bucket["closed"]) + 1
    else:
        extras = bucket["extra_counts"]
        extras[display_status] = int(extras.get(display_status, 0)) + 1


def _matches_status_filter(display_status: str, status_filter: str) -> bool:
    sf = status_filter.strip().lower()
    if not sf or sf == "all":
        return True
    dl = display_status.strip().lower()
    if sf in ("defaulter", "defaulters"):
        return dl in ("defaulter", "defaulters")
    if sf in ("savings only", "inactive (savings only)"):
        return dl in ("inactive (savings only)", "savings only")
    return dl == sf


class GroupDirectoryService:
    """Authoritative service backing Branch-Level Groups & Members Directory."""

    @staticmethod
    def _normalize_actor_role(current_user: CurrentUser) -> str:
        try:
            return RBACScopeService.normalize_role(getattr(current_user, "role", None))
        except UnknownRoleError as exc:
            raise PermissionError(str(exc)) from exc

    @classmethod
    def _require_read_role(cls, current_user: CurrentUser) -> str:
        norm = cls._normalize_actor_role(current_user)
        if norm not in _READ_ROLES:
            raise PermissionError(
                f"Access denied: Role '{current_user.role}' cannot access the Groups & Members Directory."
            )
        return norm

    @classmethod
    def _require_write_role(cls, current_user: CurrentUser) -> str:
        norm = cls._normalize_actor_role(current_user)
        if norm not in _WRITE_ROLES:
            raise PermissionError(
                f"Access denied: Role '{current_user.role}' has read-only or insufficient permissions for this action."
            )
        return norm

    @staticmethod
    def _record_audit(
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        action: str,
        description: str,
        table_name: str,
        record_id: Optional[str] = None,
    ) -> None:
        try:
            uid = str(actor.id).strip() if _is_valid_uuid(getattr(actor, "id", None)) else None
            rec_id = str(record_id).strip() if _is_valid_uuid(record_id) else None
            uow.client.table("audit_logs").insert(
                {
                    "id": str(uuid.uuid4()),
                    "user_id": uid,
                    "action": action,
                    "description": f"[Groups Directory · {actor.username} ({actor.role})] {description}",
                    "table_name": table_name,
                    "record_id": rec_id,
                }
            ).execute()
        except Exception:
            pass

    @classmethod
    def _load_operational_branches(cls, uow: SupabaseUnitOfWork) -> List[Dict[str, Any]]:
        res = (
            uow.client.table("branches")
            .select("branch_id, name, code, is_operational, is_active")
            .eq("is_active", True)
            .order("name")
            .execute()
        )
        rows = getattr(res, "data", None) or []
        return [b for b in rows if is_operational_branch_row(b) and b.get("branch_id")]

    @classmethod
    def _resolve_scoped_branch_ids(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        requested_branch_id: Optional[str],
    ) -> Tuple[str, List[Dict[str, Any]], List[str]]:
        norm_role = cls._require_read_role(current_user)
        op_branches = cls._load_operational_branches(uow)
        branch_by_id = {str(b["branch_id"]): b for b in op_branches}

        clean_req = _clean_text(requested_branch_id)
        if clean_req.upper() == "ALL":
            clean_req = ""

        if norm_role == "Branch Manager":
            bm_bid = _clean_text(getattr(current_user, "branch_id", None))
            if not bm_bid:
                raise PermissionError("Authenticated Branch Manager has no assigned operational branch.")
            if clean_req and clean_req != bm_bid:
                raise PermissionError("Forbidden: Branch Managers can only view or manage their own branch.")
            scoped_branches = [branch_by_id[bm_bid]] if bm_bid in branch_by_id else [
                {"branch_id": bm_bid, "name": _clean_text(getattr(current_user, "branch", "")) or "Assigned Branch", "code": ""}
            ]
            return norm_role, scoped_branches, [bm_bid]

        if norm_role == "Area Manager":
            am_bids = [str(b).strip() for b in (getattr(current_user, "assigned_branch_ids", []) or []) if str(b).strip()]
            am_set = set(am_bids)
            if not am_set:
                raise PermissionError("Authenticated Area Manager has no assigned branches.")
            scoped_branches = [b for b in op_branches if str(b.get("branch_id") or "") in am_set]
            if not scoped_branches:
                scoped_branches = [
                    {"branch_id": bid, "name": bid, "code": ""}
                    for bid in am_bids
                ]
            if clean_req:
                if clean_req not in am_set:
                    raise PermissionError("Forbidden: Requested branch is outside your assigned Area Manager branches.")
                return norm_role, scoped_branches, [clean_req]
            return norm_role, scoped_branches, [str(b["branch_id"]) for b in scoped_branches]

        # Admin / Auditor (institution-wide operational branch selector)
        if clean_req:
            if clean_req not in branch_by_id:
                raise ValueError("Selected branch was not found or is not an operational branch.")
            return norm_role, op_branches, [clean_req]

        return norm_role, op_branches, [str(b["branch_id"]) for b in op_branches]

    @classmethod
    def _resolve_target_branch_for_write(
        cls,
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        requested_branch_id: Optional[str],
    ) -> str:
        norm_role = cls._require_write_role(actor)
        op_branches = cls._load_operational_branches(uow)
        op_ids = {str(b["branch_id"]) for b in op_branches}

        if norm_role == "Branch Manager":
            bm_bid = _clean_text(getattr(actor, "branch_id", None))
            if not bm_bid:
                raise PermissionError("Authenticated Branch Manager has no assigned operational branch.")
            clean_req = _clean_text(requested_branch_id)
            if clean_req and clean_req != bm_bid:
                raise PermissionError("Forbidden: Branch Managers can only create or modify groups in their own branch.")
            return bm_bid

        if norm_role == "Area Manager":
            am_set = {str(b).strip() for b in (getattr(actor, "assigned_branch_ids", []) or []) if str(b).strip()}
            if not am_set:
                raise PermissionError("Authenticated Area Manager has no assigned branches.")
            clean_req = _clean_text(requested_branch_id)
            if not clean_req:
                raise ValueError("Please select one of your assigned branches before continuing.")
            if clean_req not in am_set:
                raise PermissionError("Forbidden: Target branch is outside your assigned Area Manager branches.")
            if op_ids and clean_req not in op_ids:
                raise ValueError("Target branch is not a valid active operational branch.")
            return clean_req

        clean_req = _clean_text(requested_branch_id)
        if not clean_req:
            raise ValueError("Please select an operational branch before creating a group.")
        if op_ids and clean_req not in op_ids:
            raise ValueError("Target branch is not a valid active operational branch.")
        return clean_req

    @classmethod
    def _verify_record_branch_write_access(cls, actor: CurrentUser, record_branch_id: Optional[str]) -> str:
        norm_role = cls._require_write_role(actor)
        clean_bid = _clean_text(record_branch_id)
        if not clean_bid:
            raise ValueError("Target record has no operational branch assignment.")
        if norm_role == "Branch Manager":
            bm_bid = _clean_text(getattr(actor, "branch_id", None))
            if not bm_bid or clean_bid != bm_bid:
                raise PermissionError("Forbidden: You cannot modify groups or members belonging to another branch.")
        elif norm_role == "Area Manager":
            am_set = {str(b).strip() for b in (getattr(actor, "assigned_branch_ids", []) or []) if str(b).strip()}
            if not am_set or clean_bid not in am_set:
                raise PermissionError("Forbidden: You cannot modify groups or members outside your assigned branches.")
        return clean_bid

    @staticmethod
    def _load_users_and_officers(
        uow: SupabaseUnitOfWork,
        target_branch_ids: List[str],
    ) -> Tuple[Dict[str, Dict[str, Any]], List[Dict[str, Any]]]:
        q = uow.client.table("app_users").select("id, username, full_name, branch_id, is_active, is_deleted, user_roles(roles(name))")
        rows = fetch_all_paginated(q)
        target_set = set(target_branch_ids)
        user_map: Dict[str, Dict[str, Any]] = {}
        co_options: List[Dict[str, Any]] = []

        for r in rows:
            uid = _clean_text(r.get("id"))
            if not uid:
                continue
            uname = _clean_text(r.get("username"))
            fname = _clean_text(r.get("full_name")) or uname
            bid = _clean_text(r.get("branch_id"))
            is_act = r.get("is_active") is not False and r.get("is_deleted") is not True
            raw_role = _extract_user_role(r)
            norm_role = RBACScopeService.normalize_role_or_none(raw_role)
            user_map[uid] = {
                "officer_id": uid,
                "username": uname,
                "full_name": fname,
                "branch_id": bid,
                "is_active": is_act,
                "norm_role": norm_role or "",
            }
            if norm_role == "CO" and is_act and bid in target_set:
                co_options.append(
                    {
                        "officer_id": uid,
                        "username": uname,
                        "full_name": fname,
                        "branch_id": bid,
                        "is_active": True,
                    }
                )
        co_options.sort(key=lambda o: (o["full_name"].lower(), o["username"].lower()))
        return user_map, co_options

    @staticmethod
    def _build_snapshot(
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str],
    ) -> Dict[str, Any]:
        norm_role, op_branches, target_branch_ids = GroupDirectoryService._resolve_scoped_branch_ids(
            uow, current_user, branch_id
        )
        branch_name_map = {str(b["branch_id"]): str(b.get("name") or "") for b in op_branches}
        target_set = set(target_branch_ids)

        if not target_branch_ids:
            return {
                "norm_role": norm_role,
                "is_read_only": norm_role == "Auditor",
                "available_branches": op_branches,
                "available_officers": [],
                "groups": [],
                "members": [],
                "ungrouped_count": 0,
            }

        user_map, co_options = GroupDirectoryService._load_users_and_officers(uow, target_branch_ids)

        # 1. Active groups across target branches
        gq = (
            uow.client.table("groups")
            .select(
                "group_id, name, group_number, meeting_day, meeting_location, branch_id, "
                "officer_id, leader_client_id, leader_name, status, created_at, is_deleted"
            )
            .in_("branch_id", target_branch_ids)
            .order("name")
        )
        groups_raw = [g for g in fetch_all_paginated(gq) if g.get("is_deleted") is not True]

        # 2. Active clients across target branches
        cq = (
            uow.client.table("clients")
            .select(
                "client_id, client_code, name, phone, gender, branch_id, group_id, officer_id, "
                "status, status_id, registration_date, is_deleted, client_statuses(name)"
            )
            .in_("branch_id", target_branch_ids)
            .order("name")
        )
        clients_raw = [c for c in fetch_all_paginated(cq) if c.get("is_deleted") is not True]

        # 3. Group savings net balances
        gs_q = uow.client.table("group_savings").select("group_id, deposit_amount, withdrawal_amount").in_("branch_id", target_branch_ids)
        group_savings_rows = fetch_all_paginated(gs_q)
        group_savings_by_gid: Dict[str, float] = {}
        for row in group_savings_rows:
            gid = _clean_text(row.get("group_id"))
            if not gid:
                continue
            net = float(row.get("deposit_amount") or 0.0) - float(row.get("withdrawal_amount") or 0.0)
            group_savings_by_gid[gid] = round(group_savings_by_gid.get(gid, 0.0) + net, 2)

        # 4. Individual savings net balances with OPENING-SAVINGS-BF deduplication
        ind_q = (
            uow.client.table("individual_savings")
            .select("client_id, deposit_amount, withdrawal_amount, posting_date, reference, remarks")
            .in_("branch_id", target_branch_ids)
        )
        ind_rows = fetch_all_paginated(ind_q)
        clients_with_bf = {
            _clean_text(r.get("client_id"))
            for r in ind_rows
            if _clean_text(r.get("reference")) == "OPENING-SAVINGS-BF"
        }
        client_savings_by_cid: Dict[str, float] = {}
        for s in ind_rows:
            cid = _clean_text(s.get("client_id"))
            if not cid:
                continue
            ref = _clean_text(s.get("reference"))
            rem = _clean_text(s.get("remarks")).lower()
            p_date = str(s.get("posting_date") or "")[:10]
            if cid in clients_with_bf and (
                ref.startswith("ONBOARDING")
                or "onboarding" in rem
                or p_date == "1970-01-01"
                or (ref != "OPENING-SAVINGS-BF" and p_date < "2026-08-31")
            ):
                continue
            net = float(s.get("deposit_amount") or 0.0) - float(s.get("withdrawal_amount") or 0.0)
            client_savings_by_cid[cid] = round(client_savings_by_cid.get(cid, 0.0) + net, 2)

        # 5. Loans + lifetime repayments + overdue schedule arrears for target branches
        lq = (
            uow.client.table("loans")
            .select("loan_id, client_id, branch_id, officer_id, status, loan_amount, active_credit, total_due, is_deleted")
            .in_("branch_id", target_branch_ids)
        )
        loans_raw = [l for l in fetch_all_paginated(lq) if l.get("is_deleted") is not True]
        open_loans = [l for l in loans_raw if str(l.get("status") or "").strip().lower() in _OPEN_LOAN_STATUSES]
        open_loan_ids = [str(l["loan_id"]) for l in open_loans if l.get("loan_id")]

        repaid_by_loan: Dict[str, float] = {}
        overdue_by_loan: Dict[str, float] = {}
        today_iso = BusinessDateService.get_nigeria_today().isoformat()
        for idx in range(0, len(open_loan_ids), 200):
            chunk = open_loan_ids[idx : idx + 200]
            rep_rows = fetch_all_paginated(
                uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
            )
            for rr in rep_rows:
                lid = _clean_text(rr.get("loan_id"))
                if lid:
                    repaid_by_loan[lid] = repaid_by_loan.get(lid, 0.0) + float(rr.get("amount_paid") or 0.0)

            sch_rows = fetch_all_paginated(
                uow.client.table("loan_schedule")
                .select("loan_id, due_date, total_due, paid_amount, status")
                .in_("loan_id", chunk)
            )
            for sr in sch_rows:
                lid = _clean_text(sr.get("loan_id"))
                due_dt = str(sr.get("due_date") or "")[:10]
                st = str(sr.get("status") or "").strip().lower()
                if not lid or st == "paid" or not due_dt or due_dt >= today_iso:
                    continue
                rem = max(0.0, float(sr.get("total_due") or 0.0) - float(sr.get("paid_amount") or 0.0))
                if rem > 0:
                    overdue_by_loan[lid] = round(overdue_by_loan.get(lid, 0.0) + rem, 2)

        client_active_loan_count: Dict[str, int] = {}
        client_outstanding: Dict[str, float] = {}
        client_overdue_amt: Dict[str, float] = {}
        for l in open_loans:
            lid = _clean_text(l.get("loan_id"))
            cid = _clean_text(l.get("client_id"))
            if not cid:
                continue
            base_due = l.get("total_due")
            if base_due is None:
                base_due = l.get("active_credit")
            if base_due is None:
                base_due = l.get("loan_amount")
            tot_due_base = float(base_due or 0.0)
            tot_paid = repaid_by_loan.get(lid, 0.0)
            out_bal = max(0.0, round(tot_due_base - tot_paid, 2))
            if out_bal > 0:
                client_active_loan_count[cid] = client_active_loan_count.get(cid, 0) + 1
                client_outstanding[cid] = round(client_outstanding.get(cid, 0.0) + out_bal, 2)
            ov = overdue_by_loan.get(lid, 0.0)
            if ov > 0:
                client_overdue_amt[cid] = round(client_overdue_amt.get(cid, 0.0) + ov, 2)

        clients_by_id = {_clean_text(c.get("client_id")): c for c in clients_raw if _clean_text(c.get("client_id"))}
        groups_by_id = {_clean_text(g.get("group_id")): g for g in groups_raw if _clean_text(g.get("group_id"))}
        leader_id_set = {
            _clean_text(g.get("leader_client_id"))
            for g in groups_raw
            if _clean_text(g.get("leader_client_id"))
        }

        members: List[Dict[str, Any]] = []
        ungrouped_count = 0
        group_accum: Dict[str, Dict[str, Any]] = {}
        for gid in groups_by_id:
            group_accum[gid] = {
                "member_count": 0,
                "active_loan_count": 0,
                "outstanding_balance": 0.0,
                "overdue_member_count": 0,
                "lifecycle": _empty_lifecycle_dict(),
            }

        for c in clients_raw:
            cid = _clean_text(c.get("client_id"))
            bid = _clean_text(c.get("branch_id"))
            if bid and bid not in target_set:
                continue
            gid = _clean_text(c.get("group_id")) or None
            grp = groups_by_id.get(gid) if gid else None

            oid = _clean_text(c.get("officer_id")) or (_clean_text(grp.get("officer_id")) if grp else "") or None
            off_info = user_map.get(oid or "")

            cs_obj = c.get("client_statuses")
            if isinstance(cs_obj, list):
                cs_obj = cs_obj[0] if cs_obj else {}
            raw_status = (
                _clean_text(cs_obj.get("name")) if isinstance(cs_obj, dict) else ""
            ) or _clean_text(c.get("status")) or "Registered"

            act_cnt = client_active_loan_count.get(cid, 0)
            out_bal = client_outstanding.get(cid, 0.0)
            ov_amt = client_overdue_amt.get(cid, 0.0)
            sav_bal = client_savings_by_cid.get(cid, 0.0)

            has_pending_loan = False
            sync_status = raw_status
            if raw_status in ("Registered", "Pending Loan", "Completed", "On Loan"):
                if act_cnt > 0:
                    sync_status = "On Loan"
                elif raw_status == "On Loan":
                    sync_status = "Completed"
                elif raw_status == "Pending Loan":
                    sync_status = "Registered"
                    has_pending_loan = True

            is_overdue = ov_amt > 0 or raw_status.strip().lower() in ("defaulter", "defaulters")
            is_leader = cid in leader_id_set
            c_phone = _clean_text(c.get("phone")) or None

            member_dict = {
                "client_id": cid,
                "client_code": _clean_text(c.get("client_code")),
                "name": _clean_text(c.get("name")) or "Unnamed Member",
                "phone": c_phone,
                "gender": _clean_text(c.get("gender")),
                "branch_id": bid,
                "branch_name": branch_name_map.get(bid, "Operational Branch"),
                "group_id": gid,
                "group_name": _clean_text(grp.get("name")) if grp else "Ungrouped / Individual",
                "group_number": _clean_text(grp.get("group_number")) if grp else "",
                "meeting_day": _clean_text(grp.get("meeting_day")) if grp else "",
                "officer_id": oid,
                "officer_name": off_info["full_name"] if off_info else "Unassigned",
                "officer_username": off_info["username"] if off_info else "",
                "raw_status": raw_status,
                "display_status": sync_status,
                "has_pending_loan": has_pending_loan,
                "is_group_leader": is_leader,
                "is_overdue": is_overdue,
                "overdue_amount": round(ov_amt, 2),
                "active_loan_count": act_cnt,
                "outstanding_balance": round(out_bal, 2),
                "savings_balance": round(sav_bal, 2),
                "registration_date": str(c.get("registration_date") or "")[:10] or None,
            }
            members.append(member_dict)

            if gid and gid in group_accum:
                acc = group_accum[gid]
                acc["member_count"] += 1
                acc["active_loan_count"] += act_cnt
                acc["outstanding_balance"] = round(acc["outstanding_balance"] + out_bal, 2)
                if is_overdue:
                    acc["overdue_member_count"] += 1
                _bump_lifecycle(acc["lifecycle"], sync_status, has_pending_loan)
            else:
                ungrouped_count += 1

        groups: List[Dict[str, Any]] = []
        for g in groups_raw:
            gid = _clean_text(g.get("group_id"))
            bid = _clean_text(g.get("branch_id"))
            oid = _clean_text(g.get("officer_id")) or None
            off_info = user_map.get(oid or "")
            l_cid = _clean_text(g.get("leader_client_id")) or None
            l_client = clients_by_id.get(l_cid) if l_cid else None
            if l_client is not None and _clean_text(l_client.get("group_id")) == gid:
                l_name = _clean_text(l_client.get("name")) or _clean_text(g.get("leader_name"))
                l_code = _clean_text(l_client.get("client_code"))
                l_phone = _clean_text(l_client.get("phone")) or None
                l_linked = True
            else:
                l_name = _clean_text(g.get("leader_name"))
                l_code = ""
                l_phone = None
                l_linked = False

            acc = group_accum[gid]
            groups.append(
                {
                    "group_id": gid,
                    "name": _clean_text(g.get("name")) or "Unnamed Group",
                    "group_number": _clean_text(g.get("group_number")),
                    "meeting_day": _clean_text(g.get("meeting_day")) or "Monday",
                    "meeting_location": _clean_text(g.get("meeting_location")),
                    "branch_id": bid,
                    "branch_name": branch_name_map.get(bid, "Operational Branch"),
                    "officer_id": oid,
                    "officer_name": off_info["full_name"] if off_info else "Unassigned",
                    "officer_username": off_info["username"] if off_info else "",
                    "leader_client_id": l_cid if l_linked else None,
                    "leader_name": l_name,
                    "leader_client_code": l_code,
                    "leader_phone": l_phone,
                    "leader_linked": l_linked,
                    "status": _clean_text(g.get("status")) or "Active",
                    "member_count": acc["member_count"],
                    "active_loan_count": acc["active_loan_count"],
                    "outstanding_balance": acc["outstanding_balance"],
                    "group_savings_balance": round(group_savings_by_gid.get(gid, 0.0), 2),
                    "overdue_member_count": acc["overdue_member_count"],
                    "lifecycle": acc["lifecycle"],
                    "created_at": str(g.get("created_at") or "") or None,
                }
            )

        return {
            "norm_role": norm_role,
            "is_read_only": norm_role == "Auditor",
            "available_branches": [
                {"branch_id": str(b["branch_id"]), "name": str(b.get("name") or ""), "code": str(b.get("code") or "")}
                for b in op_branches
            ],
            "available_officers": co_options,
            "groups": groups,
            "members": members,
            "ungrouped_count": ungrouped_count,
        }

    @classmethod
    def list_groups(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        meeting_day: Optional[str] = None,
        status: Optional[str] = None,
        search: Optional[str] = None,
        limit: int = 50,
        offset: int = 0,
    ) -> Dict[str, Any]:
        snap = cls._build_snapshot(uow, current_user, branch_id)
        all_groups: List[Dict[str, Any]] = snap["groups"]
        all_members: List[Dict[str, Any]] = snap["members"]

        # Summary across scoped branch(es) (for lifecycle KPIs incl. ungrouped members)
        lifecycle_summary = _empty_lifecycle_dict()
        for m in all_members:
            _bump_lifecycle(lifecycle_summary, m["display_status"], m["has_pending_loan"])

        summary_total_groups = len(all_groups)
        summary_empty_groups = sum(1 for g in all_groups if g["member_count"] == 0)
        summary_total_members = len(all_members)
        summary_active_loans = sum(m["active_loan_count"] for m in all_members)
        summary_outstanding = round(sum(m["outstanding_balance"] for m in all_members), 2)
        summary_group_savings = round(sum(g["group_savings_balance"] for g in all_groups), 2)

        filtered = list(all_groups)
        c_oid = _clean_text(officer_id)
        if c_oid and c_oid.upper() != "ALL":
            if c_oid.upper() == "UNASSIGNED":
                filtered = [g for g in filtered if not g.get("officer_id")]
            else:
                filtered = [g for g in filtered if g.get("officer_id") == c_oid]

        c_mday = _clean_text(meeting_day)
        if c_mday and c_mday.upper() != "ALL":
            filtered = [g for g in filtered if g.get("meeting_day", "").lower() == c_mday.lower()]

        c_status = _clean_text(status)
        if c_status and c_status.upper() != "ALL":
            if c_status.upper() == "EMPTY":
                filtered = [g for g in filtered if g["member_count"] == 0]
            else:
                filtered = [g for g in filtered if g.get("status", "").lower() == c_status.lower()]

        c_search = _clean_text(search).lower()
        if c_search:
            filtered = [
                g
                for g in filtered
                if c_search in g["name"].lower()
                or c_search in g["group_number"].lower()
                or c_search in g["leader_name"].lower()
                or c_search in g["meeting_location"].lower()
                or c_search in g["officer_name"].lower()
            ]

        total = len(filtered)
        page_items = filtered[max(0, offset) : max(0, offset) + max(1, limit)]

        seen_days = {g["meeting_day"] for g in all_groups if g.get("meeting_day")}
        meeting_days = [d for d in _MEETING_DAYS_ORDER if d in seen_days] + sorted(
            d for d in seen_days if d not in _MEETING_DAYS_ORDER
        )

        return {
            "items": page_items,
            "total": total,
            "limit": limit,
            "offset": offset,
            "summary_total_groups": summary_total_groups,
            "summary_empty_groups": summary_empty_groups,
            "summary_total_members": summary_total_members,
            "summary_ungrouped_members": snap["ungrouped_count"],
            "summary_active_loans": summary_active_loans,
            "summary_outstanding_balance": summary_outstanding,
            "summary_group_savings": summary_group_savings,
            "lifecycle_summary": lifecycle_summary,
            "available_branches": snap["available_branches"],
            "available_officers": snap["available_officers"],
            "meeting_days": meeting_days,
            "is_read_only": snap["is_read_only"],
        }

    @classmethod
    def get_group_members(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        group_id: str,
    ) -> Dict[str, Any]:
        norm_role = cls._require_read_role(current_user)
        g_res = uow.client.table("groups").select("group_id, branch_id, is_deleted").eq("group_id", group_id).limit(1).execute()
        g_rows = getattr(g_res, "data", None) or []
        if not g_rows or g_rows[0].get("is_deleted") is True:
            raise LookupError("Group not found.")
        g_bid = _clean_text(g_rows[0].get("branch_id"))
        if norm_role == "Branch Manager" and g_bid != _clean_text(getattr(current_user, "branch_id", None)):
            raise PermissionError("Forbidden: You cannot inspect a group belonging to another branch.")

        snap = cls._build_snapshot(uow, current_user, g_bid)
        group_item = next((g for g in snap["groups"] if g["group_id"] == group_id), None)
        if not group_item:
            raise LookupError("Group not found in operational scope.")

        members = [m for m in snap["members"] if m.get("group_id") == group_id]
        members.sort(key=lambda m: (0 if m["is_group_leader"] else 1, m["name"].lower()))
        return {
            "group": group_item,
            "members": members,
            "available_officers": [o for o in snap["available_officers"] if o["branch_id"] == g_bid],
            "is_read_only": snap["is_read_only"],
        }

    @classmethod
    def list_members(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        branch_id: Optional[str] = None,
        group_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        meeting_day: Optional[str] = None,
        status: Optional[str] = None,
        overdue_only: bool = False,
        search: Optional[str] = None,
        limit: int = 50,
        offset: int = 0,
    ) -> Dict[str, Any]:
        snap = cls._build_snapshot(uow, current_user, branch_id)
        all_members: List[Dict[str, Any]] = snap["members"]
        all_groups: List[Dict[str, Any]] = snap["groups"]

        lifecycle_summary = _empty_lifecycle_dict()
        for m in all_members:
            _bump_lifecycle(lifecycle_summary, m["display_status"], m["has_pending_loan"])

        filtered = list(all_members)
        c_gid = _clean_text(group_id)
        if c_gid and c_gid.upper() != "ALL":
            if c_gid.upper() in ("INDIVIDUAL", "UNGROUPED"):
                filtered = [m for m in filtered if not m.get("group_id")]
            else:
                filtered = [m for m in filtered if m.get("group_id") == c_gid]

        c_oid = _clean_text(officer_id)
        if c_oid and c_oid.upper() != "ALL":
            if c_oid.upper() == "UNASSIGNED":
                filtered = [m for m in filtered if not m.get("officer_id")]
            else:
                filtered = [m for m in filtered if m.get("officer_id") == c_oid]

        c_mday = _clean_text(meeting_day)
        if c_mday and c_mday.upper() != "ALL":
            filtered = [m for m in filtered if m.get("meeting_day", "").lower() == c_mday.lower()]

        c_status = _clean_text(status)
        if c_status and c_status.upper() != "ALL":
            filtered = [m for m in filtered if _matches_status_filter(m["display_status"], c_status)]

        if overdue_only:
            filtered = [m for m in filtered if m["is_overdue"]]

        c_search = _clean_text(search).lower()
        if c_search:
            filtered = [
                m
                for m in filtered
                if c_search in m["name"].lower()
                or c_search in m["client_code"].lower()
                or c_search in str(m.get("phone") or "").lower()
                or c_search in m["group_name"].lower()
            ]

        total = len(filtered)
        page_items = filtered[max(0, offset) : max(0, offset) + max(1, limit)]

        available_groups = [
            {
                "group_id": g["group_id"],
                "name": g["name"],
                "group_number": g["group_number"],
                "branch_id": g["branch_id"],
                "officer_id": g["officer_id"],
                "officer_name": g["officer_name"],
                "member_count": g["member_count"],
            }
            for g in all_groups
        ]

        return {
            "items": page_items,
            "total": total,
            "limit": limit,
            "offset": offset,
            "lifecycle_summary": lifecycle_summary,
            "ungrouped_count": snap["ungrouped_count"],
            "overdue_count": sum(1 for m in all_members if m["is_overdue"]),
            "available_branches": snap["available_branches"],
            "available_officers": snap["available_officers"],
            "available_groups": available_groups,
            "is_read_only": snap["is_read_only"],
        }

    @classmethod
    def export_directory(
        cls,
        uow: SupabaseUnitOfWork,
        current_user: CurrentUser,
        dataset: str = "groups",
        fmt: str = "csv",
        branch_id: Optional[str] = None,
        group_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        meeting_day: Optional[str] = None,
        status: Optional[str] = None,
        overdue_only: bool = False,
        search: Optional[str] = None,
    ) -> Tuple[bytes, str, str]:
        ds = _clean_text(dataset).lower() or "groups"
        if ds not in ("groups", "members"):
            raise ValueError("Dataset must be 'groups' or 'members'.")
        f = _clean_text(fmt).lower() or "csv"
        if f not in ("csv", "xlsx"):
            raise ValueError("Format must be 'csv' or 'xlsx'.")

        if ds == "groups":
            res = cls.list_groups(
                uow, current_user, branch_id=branch_id, officer_id=officer_id,
                meeting_day=meeting_day, status=status, search=search, limit=100000, offset=0,
            )
            rows = [
                {
                    "Group Number": _sanitize_csv_cell(g["group_number"]),
                    "Group Name": _sanitize_csv_cell(g["name"]),
                    "Branch": _sanitize_csv_cell(g["branch_name"]),
                    "Meeting Day": _sanitize_csv_cell(g["meeting_day"]),
                    "Meeting Location": _sanitize_csv_cell(g["meeting_location"] or "Not specified"),
                    "Credit Officer": _sanitize_csv_cell(g["officer_name"]),
                    "Group Leader": _sanitize_csv_cell(g["leader_name"] or "Not assigned"),
                    "Leader Phone": _sanitize_csv_cell(g["leader_phone"] or "Not on file"),
                    "Status": _sanitize_csv_cell(g["status"]),
                    "Members": g["member_count"],
                    "Registered": g["lifecycle"]["registered"],
                    "On Loan": g["lifecycle"]["on_loan"],
                    "Completed": g["lifecycle"]["completed"],
                    "Defaulters": g["lifecycle"]["defaulters"],
                    "Closed": g["lifecycle"]["closed"],
                    "Active Loans": g["active_loan_count"],
                    "Outstanding Balance": g["outstanding_balance"],
                    "Group Savings Balance": g["group_savings_balance"],
                }
                for g in res["items"]
            ]
        else:
            res = cls.list_members(
                uow, current_user, branch_id=branch_id, group_id=group_id, officer_id=officer_id,
                meeting_day=meeting_day, status=status, overdue_only=overdue_only, search=search,
                limit=100000, offset=0,
            )
            rows = [
                {
                    "Client Code": _sanitize_csv_cell(m["client_code"]),
                    "Full Name": _sanitize_csv_cell(m["name"]),
                    "Phone": _sanitize_csv_cell(m["phone"] or "Not on file"),
                    "Branch": _sanitize_csv_cell(m["branch_name"]),
                    "Group": _sanitize_csv_cell(m["group_name"]),
                    "Group Number": _sanitize_csv_cell(m["group_number"]),
                    "Meeting Day": _sanitize_csv_cell(m["meeting_day"]),
                    "Credit Officer": _sanitize_csv_cell(m["officer_name"]),
                    "Role": "Leader" if m["is_group_leader"] else "Member",
                    "Lifecycle Status": _sanitize_csv_cell(m["display_status"]),
                    "Pending Application": "Yes" if m["has_pending_loan"] else "No",
                    "Overdue Balance": m["overdue_amount"],
                    "Active Loans": m["active_loan_count"],
                    "Outstanding Balance": m["outstanding_balance"],
                    "Savings Balance": m["savings_balance"],
                    "Registration Date": _sanitize_csv_cell(m["registration_date"] or ""),
                }
                for m in res["items"]
            ]

        today_tag = date.today().isoformat()
        if f == "csv":
            buf = io.StringIO()
            fieldnames = list(rows[0].keys()) if rows else (
                ["Group Number", "Group Name", "Branch", "Meeting Day", "Meeting Location", "Credit Officer", "Group Leader", "Leader Phone", "Status", "Members"]
                if ds == "groups"
                else ["Client Code", "Full Name", "Phone", "Branch", "Group", "Credit Officer", "Lifecycle Status", "Outstanding Balance", "Savings Balance"]
            )
            writer = csv.DictWriter(buf, fieldnames=fieldnames)
            writer.writeheader()
            for r in rows:
                writer.writerow(r)
            return buf.getvalue().encode("utf-8"), f"ICARE_{ds}_directory_{today_tag}.csv", "text/csv; charset=utf-8"

        df = pd.DataFrame(rows)
        out = io.BytesIO()
        with pd.ExcelWriter(out, engine="openpyxl") as writer:
            df.to_excel(writer, sheet_name=f"{ds.title()} Directory", index=False)
        out.seek(0)
        return (
            out.getvalue(),
            f"ICARE_{ds}_directory_{today_tag}.xlsx",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        )

    @classmethod
    def _validate_same_branch_co(
        cls, uow: SupabaseUnitOfWork, officer_id: str, branch_id: str
    ) -> Dict[str, Any]:
        u_res = (
            uow.client.table("app_users")
            .select("id, username, full_name, branch_id, is_active, is_deleted, user_roles(roles(name))")
            .eq("id", officer_id)
            .limit(1)
            .execute()
        )
        rows = getattr(u_res, "data", None) or []
        if not rows:
            raise ValueError("Selected Credit Officer was not found.")
        u = rows[0]
        if u.get("is_active") is False or u.get("is_deleted") is True:
            raise ValueError("Selected Credit Officer account is inactive.")
        if _clean_text(u.get("branch_id")) != branch_id:
            raise ValueError("Credit Officer does not belong to the group's operational branch.")
        norm_u_role = RBACScopeService.normalize_role_or_none(_extract_user_role(u))
        if norm_u_role != "CO":
            raise ValueError("Target officer must hold an active Credit Officer role.")
        return u

    @classmethod
    def create_group(
        cls, uow: SupabaseUnitOfWork, actor: CurrentUser, payload: Dict[str, Any]
    ) -> Dict[str, Any]:
        target_bid = cls._resolve_target_branch_for_write(uow, actor, payload.get("branch_id"))
        name = _clean_text(payload.get("name"))
        if not name:
            raise ValueError("Group name is required.")
        group_number = _clean_text(payload.get("group_number")) or None
        meeting_day = _clean_text(payload.get("meeting_day")) or "Monday"
        meeting_location = _clean_text(payload.get("meeting_location")) or None
        officer_id = _clean_text(payload.get("officer_id")) or None
        leader_name = _clean_text(payload.get("leader_name")) or None
        status_val = _clean_text(payload.get("status")) or "Active"

        if group_number:
            dup = (
                uow.client.table("groups")
                .select("group_id, is_deleted")
                .eq("branch_id", target_bid)
                .eq("group_number", group_number)
                .neq("is_deleted", True)
                .limit(1)
                .execute()
            )
            if getattr(dup, "data", None):
                raise ValueError(f"Group number '{group_number}' already exists in this branch.")

        if officer_id:
            cls._validate_same_branch_co(uow, officer_id, target_bid)

        gid = str(uuid.uuid4())
        now_iso = _utc_now_iso()
        record = {
            "group_id": gid,
            "name": name,
            "group_number": group_number,
            "meeting_day": meeting_day,
            "meeting_location": meeting_location,
            "branch_id": target_bid,
            "officer_id": officer_id,
            "leader_client_id": None,
            "leader_name": leader_name,
            "status": status_val,
            "current_member_sequence": 0,
            "is_deleted": False,
            "created_at": now_iso,
            "updated_at": now_iso,
        }
        uow.client.table("groups").insert(record).execute()
        cls._record_audit(
            uow, actor, "GROUP_DIRECTORY_CREATE",
            f"Created group '{name}' (#{group_number or 'N/A'}) in branch {target_bid}.",
            "groups", gid,
        )
        return record

    @classmethod
    def update_group(
        cls, uow: SupabaseUnitOfWork, actor: CurrentUser, group_id: str, payload: Dict[str, Any]
    ) -> Dict[str, Any]:
        g_res = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        g_rows = getattr(g_res, "data", None) or []
        if not g_rows or g_rows[0].get("is_deleted") is True:
            raise LookupError("Group not found.")
        cur = g_rows[0]
        target_bid = cls._verify_record_branch_write_access(actor, cur.get("branch_id"))

        updates: Dict[str, Any] = {"updated_at": _utc_now_iso()}
        if "name" in payload and payload["name"] is not None:
            clean_name = _clean_text(payload["name"])
            if not clean_name:
                raise ValueError("Group name cannot be empty.")
            updates["name"] = clean_name
        if "group_number" in payload and payload["group_number"] is not None:
            gnum = _clean_text(payload["group_number"]) or None
            if gnum and gnum != _clean_text(cur.get("group_number")):
                dup = (
                    uow.client.table("groups")
                    .select("group_id")
                    .eq("branch_id", target_bid)
                    .eq("group_number", gnum)
                    .neq("group_id", group_id)
                    .neq("is_deleted", True)
                    .limit(1)
                    .execute()
                )
                if getattr(dup, "data", None):
                    raise ValueError(f"Group number '{gnum}' is already assigned in this branch.")
            updates["group_number"] = gnum
        if "meeting_day" in payload and payload["meeting_day"] is not None:
            md = _clean_text(payload["meeting_day"])
            if md:
                updates["meeting_day"] = md
        if "meeting_location" in payload and payload["meeting_location"] is not None:
            updates["meeting_location"] = _clean_text(payload["meeting_location"]) or None
        if "status" in payload and payload["status"] is not None:
            st = _clean_text(payload["status"])
            if st:
                updates["status"] = st

        if payload.get("clear_leader"):
            updates["leader_client_id"] = None
            updates["leader_name"] = None
        elif "leader_client_id" in payload and payload["leader_client_id"] is not None:
            l_cid = _clean_text(payload["leader_client_id"])
            if not l_cid:
                updates["leader_client_id"] = None
                updates["leader_name"] = None
            else:
                c_res = (
                    uow.client.table("clients")
                    .select("client_id, name, group_id, is_deleted")
                    .eq("client_id", l_cid)
                    .limit(1)
                    .execute()
                )
                c_rows = getattr(c_res, "data", None) or []
                if not c_rows or c_rows[0].get("is_deleted") is True:
                    raise ValueError("Selected leader member does not exist.")
                if _clean_text(c_rows[0].get("group_id")) != group_id:
                    raise ValueError("Group leader must be an active member of this group.")
                updates["leader_client_id"] = l_cid
                updates["leader_name"] = _clean_text(c_rows[0].get("name"))

        uow.client.table("groups").update(updates).eq("group_id", group_id).execute()
        cls._record_audit(
            uow, actor, "GROUP_DIRECTORY_UPDATE",
            f"Updated group '{cur.get('name')}' metadata: {list(updates.keys())}.",
            "groups", group_id,
        )
        res_new = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        return (getattr(res_new, "data", None) or [None])[0] or {**cur, **updates}

    @classmethod
    def reassign_group_officer(
        cls,
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        group_id: str,
        to_officer_id: str,
        reason: str,
    ) -> Dict[str, Any]:
        clean_reason = _clean_text(reason)
        if len(clean_reason) < 3:
            raise ValueError("A clear reassignment reason (at least 3 characters) is required.")
        target_oid = _clean_text(to_officer_id)
        if not target_oid:
            raise ValueError("Destination Credit Officer is required.")

        g_res = uow.client.table("groups").select("*").eq("group_id", group_id).limit(1).execute()
        g_rows = getattr(g_res, "data", None) or []
        if not g_rows or g_rows[0].get("is_deleted") is True:
            raise LookupError("Group not found.")
        cur = g_rows[0]
        target_bid = cls._verify_record_branch_write_access(actor, cur.get("branch_id"))
        if _clean_text(cur.get("officer_id")) == target_oid:
            raise ValueError("Destination Credit Officer is already assigned to this group.")

        dest_officer = cls._validate_same_branch_co(uow, target_oid, target_bid)
        dest_off_name = _clean_text(dest_officer.get("full_name")) or _clean_text(dest_officer.get("username"))
        now_iso = _utc_now_iso()

        uow.client.table("groups").update({"officer_id": target_oid, "updated_at": now_iso}).eq("group_id", group_id).execute()

        c_res = (
            uow.client.table("clients")
            .select("client_id, is_deleted")
            .eq("group_id", group_id)
            .neq("is_deleted", True)
            .execute()
        )
        member_cids = [str(c["client_id"]) for c in (getattr(c_res, "data", None) or []) if c.get("client_id")]
        if member_cids:
            uow.client.table("clients").update({"officer_id": target_oid, "updated_at": now_iso}).eq("group_id", group_id).neq("is_deleted", True).execute()

        uow.client.table("client_memberships").update({"officer_id": target_oid}).eq("group_id", group_id).is_("end_date", "null").execute()

        loans_updated = 0
        for idx in range(0, len(member_cids), 100):
            chunk = member_cids[idx : idx + 100]
            l_res = (
                uow.client.table("loans")
                .select("loan_id, is_deleted")
                .in_("client_id", chunk)
                .in_("status", _CASCADE_LOAN_STATUS_VALUES)
                .neq("is_deleted", True)
                .execute()
            )
            l_ids = [str(l["loan_id"]) for l in (getattr(l_res, "data", None) or []) if l.get("loan_id")]
            if l_ids:
                loans_updated += len(l_ids)
                uow.client.table("loans").update({"officer_id": target_oid, "updated_at": now_iso}).in_("loan_id", l_ids).execute()

        cls._record_audit(
            uow, actor, "GROUP_OFFICER_REASSIGN",
            f"Reassigned group '{cur.get('name')}' to CO '{dest_off_name}' ({target_oid}). "
            f"Cascaded members={len(member_cids)}, open_loans={loans_updated}. Reason: {clean_reason}",
            "groups", group_id,
        )
        return {
            "success": True,
            "group_id": group_id,
            "to_officer_id": target_oid,
            "to_officer_name": dest_off_name,
            "members_updated": len(member_cids),
            "loans_updated": loans_updated,
        }

    @classmethod
    def move_member_group(
        cls,
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        client_id: str,
        target_group_id: str,
        reason: str,
    ) -> Dict[str, Any]:
        clean_reason = _clean_text(reason)
        if len(clean_reason) < 3:
            raise ValueError("A clear movement reason (at least 3 characters) is required.")
        dest_gid = _clean_text(target_group_id)
        if not dest_gid:
            raise ValueError("Destination group is required.")

        c_res = uow.client.table("clients").select("*").eq("client_id", client_id).limit(1).execute()
        c_rows = getattr(c_res, "data", None) or []
        if not c_rows or c_rows[0].get("is_deleted") is True:
            raise LookupError("Member not found.")
        client = c_rows[0]
        client_bid = cls._verify_record_branch_write_access(actor, client.get("branch_id"))
        src_gid = _clean_text(client.get("group_id")) or None
        if src_gid == dest_gid:
            raise ValueError("Member is already assigned to the selected destination group.")

        tg_res = uow.client.table("groups").select("*").eq("group_id", dest_gid).limit(1).execute()
        tg_rows = getattr(tg_res, "data", None) or []
        if not tg_rows or tg_rows[0].get("is_deleted") is True:
            raise LookupError("Destination group not found.")
        dest_group = tg_rows[0]
        if _clean_text(dest_group.get("branch_id")) != client_bid:
            raise ValueError("Destination group belongs to a different branch.")

        client_oid = _clean_text(client.get("officer_id")) or None
        dest_oid = _clean_text(dest_group.get("officer_id")) or None
        if client_oid and not dest_oid:
            raise ValueError("Assign a Credit Officer to the destination group first before moving members into it.")
        if client_oid and dest_oid and client_oid != dest_oid:
            raise ValueError("Members can only be moved between groups under the same Credit Officer.")
        final_oid = client_oid or dest_oid

        now_iso = _utc_now_iso()
        today_iso = date.today().isoformat()

        # Clear leader link on source group if moved member was its assigned leader
        source_leader_cleared = False
        if src_gid:
            sg_res = uow.client.table("groups").select("group_id, leader_client_id").eq("group_id", src_gid).limit(1).execute()
            sg_rows = getattr(sg_res, "data", None) or []
            if sg_rows and _clean_text(sg_rows[0].get("leader_client_id")) == client_id:
                uow.client.table("groups").update(
                    {"leader_client_id": None, "leader_name": None, "updated_at": now_iso}
                ).eq("group_id", src_gid).execute()
                source_leader_cleared = True

        # Update client membership while keeping existing client_code untouched
        client_patch: Dict[str, Any] = {"group_id": dest_gid, "updated_at": now_iso}
        if final_oid and final_oid != client_oid:
            client_patch["officer_id"] = final_oid
        uow.client.table("clients").update(client_patch).eq("client_id", client_id).execute()

        # Close prior open membership(s) and create new open membership
        uow.client.table("client_memberships").update({"end_date": today_iso}).eq("client_id", client_id).is_("end_date", "null").execute()
        uow.client.table("client_memberships").insert(
            {
                "membership_id": str(uuid.uuid4()),
                "client_id": client_id,
                "group_id": dest_gid,
                "branch_id": client_bid,
                "officer_id": final_oid,
                "start_date": today_iso,
                "end_date": None,
            }
        ).execute()

        cls._record_audit(
            uow, actor, "MEMBER_GROUP_MOVE",
            f"Moved member '{client.get('name')}' ({client.get('client_code')}) from group {src_gid or 'Ungrouped'} "
            f"to '{dest_group.get('name')}' ({dest_gid}). Reason: {clean_reason}",
            "clients", client_id,
        )
        return {
            "success": True,
            "client_id": client_id,
            "client_name": _clean_text(client.get("name")),
            "from_group_id": src_gid,
            "to_group_id": dest_gid,
            "to_group_name": _clean_text(dest_group.get("name")),
            "source_leader_cleared": source_leader_cleared,
        }

    @classmethod
    def _officer_portfolio_summary(
        cls,
        uow: SupabaseUnitOfWork,
        officer: Dict[str, Any],
        branch_id: str,
        include_ungrouped: bool,
    ) -> Dict[str, Any]:
        oid = str(officer["id"])
        g_rows = [
            g for g in fetch_all_paginated(
                uow.client.table("groups").select("group_id, is_deleted").eq("branch_id", branch_id).eq("officer_id", oid)
            )
            if g.get("is_deleted") is not True
        ]
        c_rows = [
            c for c in fetch_all_paginated(
                uow.client.table("clients").select("client_id, group_id, is_deleted").eq("branch_id", branch_id).eq("officer_id", oid)
            )
            if c.get("is_deleted") is not True
        ]
        grouped_c = [c for c in c_rows if c.get("group_id")]
        ungrouped_c = [c for c in c_rows if not c.get("group_id")]
        affected_cids = {str(c["client_id"]) for c in (c_rows if include_ungrouped else grouped_c) if c.get("client_id")}

        l_rows = [
            l for l in fetch_all_paginated(
                uow.client.table("loans")
                .select("loan_id, client_id, status, is_deleted")
                .eq("branch_id", branch_id)
                .eq("officer_id", oid)
                .in_("status", _CASCADE_LOAN_STATUS_VALUES)
            )
            if l.get("is_deleted") is not True
            and (include_ungrouped or str(l.get("client_id") or "") in affected_cids)
        ]

        return {
            "officer_id": oid,
            "username": _clean_text(officer.get("username")),
            "full_name": _clean_text(officer.get("full_name")) or _clean_text(officer.get("username")),
            "groups_count": len(g_rows),
            "grouped_clients_count": len(grouped_c),
            "ungrouped_clients_count": len(ungrouped_c),
            "affected_clients_count": len(c_rows) if include_ungrouped else len(grouped_c),
            "open_loans_count": len(l_rows),
        }

    @classmethod
    def preview_portfolio_transfer(
        cls,
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        *,
        mode: str,
        branch_id: Optional[str],
        from_officer_id: str,
        to_officer_id: str,
        include_ungrouped: bool = True,
    ) -> Dict[str, Any]:
        clean_mode = str(mode or "transfer").strip().lower()
        if clean_mode not in ("transfer", "swap"):
            raise ValueError("Mode must be 'transfer' or 'swap'.")
        target_bid = cls._resolve_target_branch_for_write(uow, actor, branch_id)
        from_oid = _clean_text(from_officer_id)
        to_oid = _clean_text(to_officer_id)
        if not from_oid or not to_oid or from_oid == to_oid:
            raise ValueError("Select two distinct active Credit Officers in the same branch.")

        from_off = cls._validate_same_branch_co(uow, from_oid, target_bid)
        to_off = cls._validate_same_branch_co(uow, to_oid, target_bid)

        b_name = ""
        try:
            b_res = uow.client.table("branches").select("name").eq("branch_id", target_bid).limit(1).execute()
            if getattr(b_res, "data", None):
                b_name = str(b_res.data[0].get("name") or "")
        except Exception:
            b_name = ""

        return {
            "mode": clean_mode,
            "branch_id": target_bid,
            "branch_name": b_name,
            "include_ungrouped": bool(include_ungrouped),
            "from_officer": cls._officer_portfolio_summary(uow, from_off, target_bid, bool(include_ungrouped)),
            "to_officer": cls._officer_portfolio_summary(uow, to_off, target_bid, bool(include_ungrouped)),
        }

    @classmethod
    def execute_portfolio_transfer(
        cls,
        uow: SupabaseUnitOfWork,
        actor: CurrentUser,
        *,
        mode: str,
        branch_id: Optional[str],
        from_officer_id: str,
        to_officer_id: str,
        include_ungrouped: bool = True,
        reason: str,
    ) -> Dict[str, Any]:
        clean_reason = _clean_text(reason)
        if len(clean_reason) < 3:
            raise ValueError("A clear portfolio handover reason (at least 3 characters) is required.")
        clean_mode = str(mode or "transfer").strip().lower()
        if clean_mode not in ("transfer", "swap"):
            raise ValueError("Mode must be 'transfer' or 'swap'.")

        target_bid = cls._resolve_target_branch_for_write(uow, actor, branch_id)
        from_oid = _clean_text(from_officer_id)
        to_oid = _clean_text(to_officer_id)
        if not from_oid or not to_oid or from_oid == to_oid:
            raise ValueError("Select two distinct active Credit Officers in the same branch.")

        from_off = cls._validate_same_branch_co(uow, from_oid, target_bid)
        to_off = cls._validate_same_branch_co(uow, to_oid, target_bid)
        from_name = _clean_text(from_off.get("full_name")) or _clean_text(from_off.get("username"))
        to_name = _clean_text(to_off.get("full_name")) or _clean_text(to_off.get("username"))

        actor_uid = str(getattr(actor, "id", "") or "").strip() if _is_valid_uuid(getattr(actor, "id", None)) else None
        try:
            rpc_res = uow.client.rpc(
                "execute_officer_portfolio_transfer",
                {
                    "p_mode": clean_mode.upper(),
                    "p_branch_id": target_bid,
                    "p_from_officer_id": from_oid,
                    "p_to_officer_id": to_oid,
                    "p_include_ungrouped": bool(include_ungrouped),
                    "p_actor_id": actor_uid,
                    "p_reason": clean_reason,
                },
            ).execute()
        except Exception as exc:
            low = str(exc).lower()
            if "execute_officer_portfolio_transfer" in low and (
                "does not exist" in low or "pgrst" in low or "42883" in low or "not found" in low
            ):
                raise RuntimeError(
                    "Atomic portfolio transfer database function is not initialized. Apply phase22 database migration first."
                ) from exc
            raise ValueError(f"Portfolio operation rejected: {exc}") from exc

        data = getattr(rpc_res, "data", None)
        if isinstance(data, list):
            data = data[0] if data else {}
        if not isinstance(data, dict):
            data = {}

        groups_updated = int(data.get("groups_updated") or 0)
        clients_updated = int(data.get("clients_updated") or 0)
        memberships_updated = int(data.get("memberships_updated") or 0)
        loans_updated = int(data.get("loans_updated") or 0)

        audit_action = "OFFICER_PORTFOLIO_SWAP" if clean_mode == "swap" else "OFFICER_PORTFOLIO_TRANSFER"
        cls._record_audit(
            uow,
            actor,
            audit_action,
            f"{clean_mode.upper()} portfolio between '{from_name}' and '{to_name}' "
            f"(groups={groups_updated}, clients={clients_updated}, memberships={memberships_updated}, open_loans={loans_updated}). "
            f"Reason: {clean_reason}",
            "groups",
            target_bid,
        )
        msg = (
            f"Swapped portfolios between {from_name} and {to_name}: "
            f"{groups_updated} groups, {clients_updated} members, {loans_updated} open loans."
            if clean_mode == "swap"
            else f"Transferred portfolio from {from_name} to {to_name}: "
            f"{groups_updated} groups, {clients_updated} members, {loans_updated} open loans."
        )
        return {
            "success": True,
            "mode": clean_mode,
            "branch_id": target_bid,
            "from_officer_name": from_name,
            "to_officer_name": to_name,
            "groups_updated": groups_updated,
            "clients_updated": clients_updated,
            "memberships_updated": memberships_updated,
            "loans_updated": loans_updated,
            "message": msg,
        }
