"""
services/hr_service.py
Core Human Resources governance service:
- Live HR Summary Dashboard (100% database-driven, zero placeholders)
- Staff Dossier CRUD (1:1 with hr_staff_profiles; protected-role write isolation)
- Branch & Role Transfer History viewer
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional

from services.audit_log_service import AuditLogService
from services.rbac_scope_service import RBACScopeService
from services.user_service import HR_PROTECTED_ROLES, UserService


def _is_missing_hr_table(exc: Exception) -> bool:
    low = str(exc).lower()
    return (
        ("hr_staff_profiles" in low or "hr_branch_transfer_history" in low)
        and ("does not exist" in low or "pgrst" in low or "42p01" in low or "not found" in low)
    )


def _clean_date(raw: Optional[str]) -> Optional[str]:
    text = str(raw or "").strip()
    if not text:
        return None
    if len(text) >= 10 and text[4] == "-" and text[7] == "-":
        return text[:10]
    raise ValueError(f"Invalid date format '{text}'. Use YYYY-MM-DD.")


class HrService:
    """Provides HR summary metrics, dossier management, and transfer logs."""

    @staticmethod
    def _caller_flags(requesting_user: Any) -> tuple[str, bool]:
        raw_role = str(getattr(requesting_user, "role", "") or "").strip()
        req_norm = UserService._norm_role(raw_role)
        caller_is_super = UserService._is_super_admin_role(raw_role)
        return req_norm, caller_is_super

    @classmethod
    def get_dashboard(cls, uow: Any, requesting_user: Any) -> Dict[str, Any]:
        req_norm, _ = cls._caller_flags(requesting_user)
        if req_norm not in ("ADMIN", "HR"):
            raise PermissionError("Only Human Resources or Administrators can view the HR dashboard.")

        all_users = uow.users.find_all()
        active_users = [u for u in all_users if getattr(u, "is_deleted", False) is not True]

        role_counts: Dict[str, int] = {}
        branch_counts: Dict[str, int] = {}
        active_count = 0
        inactive_count = 0
        verified_email_count = 0
        unverified_email_count = 0
        email_2fa_count = 0

        for u in active_users:
            is_act = bool(getattr(u, "is_active", True))
            if is_act:
                active_count += 1
            else:
                inactive_count += 1

            r_label = RBACScopeService.normalize_role_or_none(getattr(u, "role", "")) or str(getattr(u, "role", "Staff") or "Staff")
            if str(getattr(u, "role", "") or "").strip().lower() == "super admin":
                r_label = "Super Admin"
            role_counts[r_label] = role_counts.get(r_label, 0) + (1 if is_act else 0)

            if is_act:
                b_label = str(getattr(u, "branch_name", "") or "").strip() or "Head Office"
                branch_counts[b_label] = branch_counts.get(b_label, 0) + 1

            extra = dict(getattr(u, "extra_fields", None) or {})
            email_val = str(extra.get("email") or "").strip()
            is_verified = bool(extra.get("email_verified") is True and email_val)
            if is_verified:
                verified_email_count += 1
            elif email_val:
                unverified_email_count += 1

            if extra.get("mfa_enabled") is True and str(extra.get("mfa_method") or "").strip().lower() == "email_otp":
                email_2fa_count += 1

        schema_ready = True
        dossier_ids = set()
        hire_dates_30d: set = set()
        exit_dates_30d: set = set()
        today_d = datetime.now(timezone.utc).date()
        cutoff_30d_d = today_d - timedelta(days=30)
        cutoff_30d_dt = datetime.now(timezone.utc) - timedelta(days=30)
        try:
            prof_res = (
                uow.client.table("hr_staff_profiles")
                .select("user_id, job_title, guarantor_name, next_of_kin_name, hire_date, exit_date")
                .execute()
            )
            for row in (getattr(prof_res, "data", None) or []):
                uid = str(row.get("user_id") or "")
                if uid and (row.get("job_title") or row.get("guarantor_name") or row.get("next_of_kin_name")):
                    dossier_ids.add(uid)
                h_raw = str(row.get("hire_date") or "")[:10]
                if uid and len(h_raw) == 10:
                    try:
                        if datetime.strptime(h_raw, "%Y-%m-%d").date() >= cutoff_30d_d:
                            hire_dates_30d.add(uid)
                    except ValueError:
                        pass
                e_raw = str(row.get("exit_date") or "")[:10]
                if uid and len(e_raw) == 10:
                    try:
                        if datetime.strptime(e_raw, "%Y-%m-%d").date() >= cutoff_30d_d:
                            exit_dates_30d.add(uid)
                    except ValueError:
                        pass
        except Exception as exc:
            if _is_missing_hr_table(exc):
                schema_ready = False

        # Fallback 30-day hires/exits based on account timestamps when dossier date is blank
        for u in active_users:
            uid = str(getattr(u, "id", "") or "")
            if not uid:
                continue
            created_raw = str(getattr(u, "created_at", "") or "").strip()
            if uid not in hire_dates_30d and created_raw:
                try:
                    c_dt = datetime.fromisoformat(created_raw.replace("Z", "+00:00"))
                    if c_dt.tzinfo is None:
                        c_dt = c_dt.replace(tzinfo=timezone.utc)
                    if c_dt >= cutoff_30d_dt:
                        hire_dates_30d.add(uid)
                except Exception:
                    pass
            if not bool(getattr(u, "is_active", True)) and uid not in exit_dates_30d:
                upd_raw = str(getattr(u, "updated_at", "") or "").strip()
                if upd_raw:
                    try:
                        u_dt = datetime.fromisoformat(upd_raw.replace("Z", "+00:00"))
                        if u_dt.tzinfo is None:
                            u_dt = u_dt.replace(tzinfo=timezone.utc)
                        if u_dt >= cutoff_30d_dt:
                            exit_dates_30d.add(uid)
                    except Exception:
                        pass

        incomplete_dossier_count = sum(
            1 for u in active_users if getattr(u, "is_active", True) and str(getattr(u, "id", "")) not in dossier_ids
        )

        # Branch staffing coverage across all active operational branches
        from config.roles import is_operational_branch_row
        from services.institution_performance_service import InstitutionPerformanceService

        op_branches: List[Dict[str, Any]] = []
        try:
            b_res = uow.client.table("branches").select("branch_id, name, code, zone_id, is_active, is_operational").execute()
            for br in (getattr(b_res, "data", None) or []):
                if (
                    isinstance(br, dict)
                    and br.get("branch_id")
                    and br.get("is_active") is not False
                    and is_operational_branch_row(br)
                ):
                    op_branches.append(br)
        except Exception:
            op_branches = []
        op_branches.sort(key=lambda r: str(r.get("name") or "").lower())
        branch_area_map, _, _ = InstitutionPerformanceService._load_branch_area_directory(uow, op_branches)

        coverage_map: Dict[str, Dict[str, Any]] = {
            str(b["branch_id"]): {
                "branch_id": str(b["branch_id"]),
                "branch_name": str(b.get("name") or b.get("code") or "Branch"),
                "area_name": branch_area_map.get(str(b["branch_id"]), "Assigned Region"),
                "has_branch_manager": False,
                "branch_manager_name": None,
                "active_co_count": 0,
                "active_staff_count": 0,
                "inactive_count": 0,
                "incomplete_dossiers_count": 0,
                "unverified_email_count": 0,
            }
            for b in op_branches
        }
        for u in active_users:
            bid = str(getattr(u, "branch_id", "") or "").strip()
            if not bid or bid not in coverage_map:
                continue
            cov = coverage_map[bid]
            is_act = bool(getattr(u, "is_active", True))
            u_norm = UserService._norm_role(getattr(u, "role", ""))
            extra = dict(getattr(u, "extra_fields", None) or {})
            email_val = str(extra.get("email") or "").strip()
            email_ok = bool(extra.get("email_verified") is True and email_val)
            uid = str(getattr(u, "id", "") or "")
            if is_act:
                cov["active_staff_count"] += 1
                if u_norm == "BRANCH_MANAGER":
                    cov["has_branch_manager"] = True
                    if not cov["branch_manager_name"]:
                        cov["branch_manager_name"] = str(getattr(u, "full_name", "") or getattr(u, "username", "") or "Branch Manager")
                elif u_norm == "CREDIT_OFFICER":
                    cov["active_co_count"] += 1
                if uid and uid not in dossier_ids:
                    cov["incomplete_dossiers_count"] += 1
                if not email_ok:
                    cov["unverified_email_count"] += 1
            else:
                cov["inactive_count"] += 1

        branch_staffing_coverage = sorted(
            coverage_map.values(),
            key=lambda x: (x["has_branch_manager"], x["branch_name"].lower()),
        )
        branches_missing_bm = sum(1 for x in branch_staffing_coverage if not x["has_branch_manager"])

        recent_transfers: List[Dict[str, Any]] = []
        transfers_30d = 0
        if schema_ready:
            try:
                recent_transfers = cls.list_transfers(uow, requesting_user, limit=10)
            except Exception as exc:
                if _is_missing_hr_table(exc):
                    schema_ready = False
                recent_transfers = []
            try:
                tr_res = (
                    uow.client.table("hr_branch_transfer_history")
                    .select("id, effective_date, created_at")
                    .limit(500)
                    .execute()
                )
                for tr in (getattr(tr_res, "data", None) or []):
                    eff = str(tr.get("effective_date") or "")[:10]
                    crt = str(tr.get("created_at") or "")[:10]
                    stamp = eff if len(eff) == 10 else crt
                    if len(stamp) == 10:
                        try:
                            if datetime.strptime(stamp, "%Y-%m-%d").date() >= cutoff_30d_d:
                                transfers_30d += 1
                        except ValueError:
                            pass
            except Exception:
                transfers_30d = 0

        recent_logins: List[Dict[str, Any]] = []
        failed_logins_24h = 0
        try:
            cutoff = datetime.now(timezone.utc) - timedelta(hours=24)
            rows = uow.login_history.find_recent(limit=25) or []
            for r in rows[:10]:
                recent_logins.append(
                    {
                        "id": str(r.get("id") or ""),
                        "username": r.get("username") or "",
                        "status": r.get("status") or "SUCCESS",
                        "login_time": str(r.get("login_time") or ""),
                        "device_name": r.get("device_name"),
                        "browser": r.get("browser"),
                        "operating_system": r.get("operating_system"),
                    }
                )
            for r in rows:
                if str(r.get("status") or "").upper() != "FAILURE":
                    continue
                raw_ts = str(r.get("login_time") or "").strip()
                try:
                    dt = datetime.fromisoformat(raw_ts.replace("Z", "+00:00"))
                    if dt.tzinfo is None:
                        dt = dt.replace(tzinfo=timezone.utc)
                    if dt >= cutoff:
                        failed_logins_24h += 1
                except Exception:
                    pass
        except Exception:
            pass

        return {
            "schema_ready": schema_ready,
            "total_staff": len(active_users),
            "active_staff": active_count,
            "inactive_staff": inactive_count,
            "verified_email_count": verified_email_count,
            "unverified_email_count": unverified_email_count,
            "email_2fa_enabled_count": email_2fa_count,
            "incomplete_dossier_count": incomplete_dossier_count if schema_ready else 0,
            "failed_logins_24h": failed_logins_24h,
            "branches_missing_bm": branches_missing_bm,
            "new_hires_30d": len(hire_dates_30d),
            "exits_or_deactivations_30d": len(exit_dates_30d),
            "transfers_30d": transfers_30d,
            "branch_staffing_coverage": branch_staffing_coverage,
            "by_role": [{"role": k, "count": v} for k, v in sorted(role_counts.items(), key=lambda x: (-x[1], x[0]))],
            "by_branch": [{"branch": k, "count": v} for k, v in sorted(branch_counts.items(), key=lambda x: (-x[1], x[0]))],
            "recent_transfers": recent_transfers,
            "recent_logins": recent_logins,
        }

    @classmethod
    def get_staff_dossier(cls, uow: Any, requesting_user: Any, user_id: str) -> Dict[str, Any]:
        req_norm, caller_is_super = cls._caller_flags(requesting_user)
        if req_norm not in ("ADMIN", "HR", "AREA_MANAGER", "BRANCH_MANAGER"):
            raise PermissionError("You do not have permission to view staff dossiers.")

        target = uow.users.find_by_id(user_id)
        if not target:
            raise LookupError("Staff account not found.")

        target_norm = UserService._norm_role(target.role)
        target_is_super = UserService._is_super_admin_role(target.role)

        # Scope check for AM and BM (strictly read-only on subordinates)
        if req_norm == "BRANCH_MANAGER":
            if target.branch_id != getattr(requesting_user, "branch_id", None) or target_norm != "CREDIT_OFFICER":
                raise PermissionError("Branch Managers can only view dossiers for Credit Officers in their own branch.")
        elif req_norm == "AREA_MANAGER":
            am_bids = set(getattr(requesting_user, "assigned_branch_ids", []) or [])
            if target.branch_id not in am_bids or target_norm not in ("BRANCH_MANAGER", "CREDIT_OFFICER"):
                raise PermissionError("Area Managers can only view dossiers for staff in assigned branches.")

        can_edit = False
        if req_norm == "ADMIN":
            can_edit = caller_is_super or not target_is_super
        elif req_norm == "HR":
            can_edit = not target_is_super and target_norm not in HR_PROTECTED_ROLES

        schema_ready = True
        dossier: Dict[str, Any] = {
            "user_id": target.id,
            "employee_code": "",
            "job_title": "",
            "grade_level": "",
            "employment_type": "Full-Time",
            "employment_status": "Active" if target.is_active else "Inactive",
            "hire_date": None,
            "confirmation_date": None,
            "exit_date": None,
            "residential_address": "",
            "guarantor_name": "",
            "guarantor_phone": "",
            "guarantor_relationship": "",
            "next_of_kin_name": "",
            "next_of_kin_phone": "",
            "notes": "",
            "updated_at": None,
        }
        try:
            res = uow.client.table("hr_staff_profiles").select("*").eq("user_id", user_id).limit(1).execute()
            rows = getattr(res, "data", None) or []
            if rows:
                row = rows[0]
                for key in list(dossier.keys()):
                    if key in row and row[key] is not None:
                        dossier[key] = row[key]
        except Exception as exc:
            if _is_missing_hr_table(exc):
                schema_ready = False
            else:
                raise

        extra = dict(getattr(target, "extra_fields", None) or {})
        return {
            "schema_ready": schema_ready,
            "can_edit": can_edit,
            "staff": {
                "id": target.id,
                "username": target.username,
                "full_name": target.full_name,
                "role": target.role,
                "branch_name": target.branch_name or "Head Office",
                "is_active": target.is_active,
                "phone": str(extra.get("phone") or ""),
                "email": str(extra.get("email") or ""),
                "email_verified": bool(extra.get("email_verified", False)),
            },
            "dossier": dossier,
        }

    @classmethod
    def upsert_staff_dossier(
        cls,
        uow: Any,
        requesting_user: Any,
        user_id: str,
        payload: Dict[str, Any],
    ) -> Dict[str, Any]:
        req_norm, caller_is_super = cls._caller_flags(requesting_user)
        if req_norm not in ("ADMIN", "HR"):
            raise PermissionError("Only Human Resources or Administrators can edit staff dossiers.")

        target = uow.users.find_by_id(user_id)
        if not target:
            raise LookupError("Staff account not found.")

        target_norm = UserService._norm_role(target.role)
        target_is_super = UserService._is_super_admin_role(target.role)
        if target_is_super and not caller_is_super:
            raise PermissionError("Only Super Admin can edit a Super Admin staff dossier.")
        if req_norm == "HR" and (target_is_super or target_norm in HR_PROTECTED_ROLES):
            raise PermissionError("Human Resources cannot modify dossiers for Admin, Director, or Auditor accounts.")

        clean_emp_code = str(payload.get("employee_code") or "").strip() or None
        if clean_emp_code:
            try:
                dup = (
                    uow.client.table("hr_staff_profiles")
                    .select("user_id")
                    .ilike("employee_code", clean_emp_code)
                    .limit(1)
                    .execute()
                )
                for r in (getattr(dup, "data", None) or []):
                    if str(r.get("user_id")) != str(user_id):
                        raise ValueError(f"Employee code '{clean_emp_code}' is already assigned to another staff member.")
            except ValueError:
                raise
            except Exception as exc:
                if _is_missing_hr_table(exc):
                    raise RuntimeError("HR dossier table is not initialized yet. Apply phase22 database migration first.") from exc

        now_iso = datetime.now(timezone.utc).isoformat()
        record = {
            "user_id": user_id,
            "employee_code": clean_emp_code,
            "job_title": str(payload.get("job_title") or "").strip()[:120] or None,
            "grade_level": str(payload.get("grade_level") or "").strip()[:60] or None,
            "employment_type": str(payload.get("employment_type") or "Full-Time").strip()[:60] or "Full-Time",
            "employment_status": str(payload.get("employment_status") or "Active").strip()[:60] or "Active",
            "hire_date": _clean_date(payload.get("hire_date")),
            "confirmation_date": _clean_date(payload.get("confirmation_date")),
            "exit_date": _clean_date(payload.get("exit_date")),
            "residential_address": str(payload.get("residential_address") or "").strip()[:300] or None,
            "guarantor_name": str(payload.get("guarantor_name") or "").strip()[:120] or None,
            "guarantor_phone": str(payload.get("guarantor_phone") or "").strip()[:30] or None,
            "guarantor_relationship": str(payload.get("guarantor_relationship") or "").strip()[:80] or None,
            "next_of_kin_name": str(payload.get("next_of_kin_name") or "").strip()[:120] or None,
            "next_of_kin_phone": str(payload.get("next_of_kin_phone") or "").strip()[:30] or None,
            "notes": str(payload.get("notes") or "").strip()[:1000] or None,
            "updated_by": getattr(requesting_user, "id", None),
            "updated_at": now_iso,
        }

        try:
            uow.client.table("hr_staff_profiles").upsert(record).execute()
        except Exception as exc:
            if _is_missing_hr_table(exc):
                raise RuntimeError("HR dossier table is not initialized yet. Apply phase22 database migration first.") from exc
            raise

        AuditLogService.log_user_action(
            action="HR_DOSSIER_UPDATED",
            target_user_id=user_id,
            display_name=target.username,
            new={"employee_code": clean_emp_code, "employment_status": record["employment_status"]},
        )
        return cls.get_staff_dossier(uow, requesting_user, user_id)

    @classmethod
    def list_transfers(
        cls,
        uow: Any,
        requesting_user: Any,
        *,
        user_id: Optional[str] = None,
        branch_id: Optional[str] = None,
        limit: int = 100,
    ) -> List[Dict[str, Any]]:
        req_norm, _ = cls._caller_flags(requesting_user)
        if req_norm not in ("ADMIN", "HR"):
            raise PermissionError("Only Human Resources or Administrators can view branch transfer history.")

        q = uow.client.table("hr_branch_transfer_history").select("*").order("created_at", desc=True).limit(min(max(int(limit), 1), 300))
        if user_id and str(user_id).strip():
            q = q.eq("user_id", str(user_id).strip())
        try:
            rows = getattr(q.execute(), "data", None) or []
        except Exception as exc:
            if _is_missing_hr_table(exc):
                return []
            raise

        if branch_id and str(branch_id).strip():
            bid = str(branch_id).strip()
            rows = [r for r in rows if str(r.get("from_branch_id") or "") == bid or str(r.get("to_branch_id") or "") == bid]

        user_map = {}
        try:
            for u in uow.users.find_all():
                user_map[str(u.id)] = {"username": u.username, "full_name": u.full_name}
        except Exception:
            pass

        branch_map = {}
        try:
            b_res = uow.client.table("branches").select("branch_id, name").execute()
            for b in (getattr(b_res, "data", None) or []):
                if b.get("branch_id"):
                    branch_map[str(b["branch_id"])] = str(b.get("name") or "")
        except Exception:
            pass

        out: List[Dict[str, Any]] = []
        for r in rows:
            uid = str(r.get("user_id") or "")
            actor_id = str(r.get("transferred_by") or "")
            u_info = user_map.get(uid, {})
            actor_info = user_map.get(actor_id, {})
            from_bid = str(r.get("from_branch_id") or "")
            to_bid = str(r.get("to_branch_id") or "")
            out.append(
                {
                    "id": str(r.get("id") or ""),
                    "user_id": uid,
                    "username": u_info.get("username", ""),
                    "full_name": u_info.get("full_name", u_info.get("username", "")),
                    "from_branch_id": from_bid or None,
                    "from_branch_name": branch_map.get(from_bid, "Head Office" if r.get("from_ho_unit_id") else "-"),
                    "to_branch_id": to_bid or None,
                    "to_branch_name": branch_map.get(to_bid, "Head Office" if r.get("to_ho_unit_id") else "-"),
                    "from_role": r.get("from_role"),
                    "to_role": r.get("to_role"),
                    "effective_date": str(r.get("effective_date") or ""),
                    "reason": r.get("reason") or "",
                    "transferred_by_name": actor_info.get("full_name") or actor_info.get("username") or "System",
                    "created_at": str(r.get("created_at") or ""),
                }
            )
        return out
