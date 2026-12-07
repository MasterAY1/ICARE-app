"""
ICARE Core Banking — User Management Service
Handles user CRUD, activation, deactivation, password resets,
and Area Manager branch assignments.

Access Rules:
- Super Admin / Admin: Full CRUD on all users
- Branch Manager: Activate/deactivate branch staff, reset passwords (own branch only)
- Area Manager: Read-only view of users in assigned branches; CANNOT create/delete users
- Credit Officer: No user management access
"""
from typing import List, Optional, Dict
from auth.password import hash_password
from domain.entities.user import User
from services.audit_log_service import AuditLogService
from services.email_service import EmailService, EmailDeliveryError, mask_email
from services.otp_service import (
    OtpService,
    OtpCooldownError,
    OtpSchemaNotReadyError,
    EMAIL_REGEX,
    PURPOSE_PASSWORD_RESET,
)
from config.roles import (
    ROLE_SUPER_ADMIN, ROLE_ADMIN, ROLE_AREA_MANAGER,
    ROLE_BRANCH_MANAGER, ROLE_CREDIT_OFFICER,
    ORG_SCOPE_AREA, ORG_SCOPE_BRANCH, ORG_SCOPE_HEAD_OFFICE,
    get_default_ho_unit, get_role_org_scope, is_operational_branch_row,
)

HR_PROTECTED_ROLES = {"ADMIN", "DIRECTOR", "AUDITOR"}


class UserService:
    """Production-grade user management service for ICARE Core Banking."""

    @staticmethod
    def _is_super_admin_role(role: Optional[str]) -> bool:
        r = " ".join(str(role or "").strip().lower().replace("_", " ").split())
        return r in ("super admin", "superadmin")

    @staticmethod
    def _record_branch_transfer(
        uow,
        *,
        user_id: str,
        from_branch_id: Optional[str] = None,
        to_branch_id: Optional[str] = None,
        from_ho_unit_id: Optional[str] = None,
        to_ho_unit_id: Optional[str] = None,
        from_role: Optional[str] = None,
        to_role: Optional[str] = None,
        reason: Optional[str] = None,
        transferred_by: Optional[str] = None,
    ) -> None:
        try:
            (
                uow.client.table("hr_branch_transfer_history")
                .insert(
                    {
                        "user_id": user_id,
                        "from_branch_id": from_branch_id or None,
                        "to_branch_id": to_branch_id or None,
                        "from_ho_unit_id": from_ho_unit_id or None,
                        "to_ho_unit_id": to_ho_unit_id or None,
                        "from_role": from_role,
                        "to_role": to_role,
                        "reason": str(reason or "").strip()[:240] or None,
                        "transferred_by": transferred_by or None,
                    }
                )
                .execute()
            )
        except Exception:
            pass

    @staticmethod
    def _norm_role(role: Optional[str]) -> str:
        r = " ".join(str(role or "").strip().lower().replace("_", " ").split())
        if r in ("super admin", "admin", "superadmin", "administrator", "global admin", "system admin", "system administrator"):
            return "ADMIN"
        if r in ("area manager", "am", "regional manager"):
            return "AREA_MANAGER"
        if r in ("branch manager", "bm", "manager"):
            return "BRANCH_MANAGER"
        if r in ("credit officer", "co", "officer", "field officer"):
            return "CREDIT_OFFICER"
        if r in ("hr", "human resources", "hr manager", "hr officer"):
            return "HR"
        if r in ("auditor", "internal auditor", "chief auditor"):
            return "AUDITOR"
        if r in ("director", "board director", "executive", "executive director"):
            return "DIRECTOR"
        if r in ("procurement officer", "procurement", "asset manager", "po"):
            return "PROCUREMENT_OFFICER"
        if r in ("account manager", "accountant"):
            return "ACCOUNT_MANAGER"
        return r.upper()

    # ---- User CRUD (Admin Only) ----

    @staticmethod
    def create_user(
        username: str,
        full_name: str,
        password: str,
        role: str,
        branch_name: str,
        requesting_user=None,
        head_office_unit_id: Optional[str] = None,
        email: Optional[str] = None,
    ) -> Dict:
        """Create a new user. Strictly restricted to HR and Administrators (AM/BM cannot create accounts)."""
        if not requesting_user:
            return {"success": False, "message": "Authentication required."}

        req_norm = UserService._norm_role(requesting_user.role)
        caller_is_super = UserService._is_super_admin_role(getattr(requesting_user, "role", None))
        target_norm = UserService._norm_role(role)

        if req_norm == "ADMIN":
            if target_norm == "ADMIN" and not caller_is_super:
                AuditLogService.log_permission_denied("CREATE_USER", "user_management")
                return {
                    "success": False,
                    "message": "Only Super Admin can create Admin or Super Admin accounts.",
                }
        elif req_norm == "HR":
            if target_norm in HR_PROTECTED_ROLES:
                AuditLogService.log_permission_denied("CREATE_USER", "user_management")
                return {
                    "success": False,
                    "message": "Human Resources cannot create Admin, Director, or Auditor accounts.",
                }
        else:
            AuditLogService.log_permission_denied("CREATE_USER", "user_management")
            return {
                "success": False,
                "message": "Only Human Resources or Administrators can create staff accounts and assign branches.",
            }

        if not username or not password or not full_name:
            return {"success": False, "message": "Username, Full Name, and Password are required."}

        if len(str(password or "").strip()) < 8:
            return {"success": False, "message": "Initial password must be at least 8 characters long."}

        clean_email = str(email or "").strip().lower()
        if clean_email and not EMAIL_REGEX.match(clean_email):
            return {"success": False, "message": "Enter a valid staff email address."}

        target_scope = get_role_org_scope(role)
        clean_branch = str(branch_name or "").strip()
        if target_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA):
            effective_branch_name = ""
            default_ho = get_default_ho_unit(role)
            effective_ho_unit_id = (str(head_office_unit_id).strip() if head_office_unit_id else None) or (
                default_ho["unit_id"] if default_ho else None
            )
        else:
            if not clean_branch or clean_branch.lower() in ("head office", "headquarters", "headoffice"):
                return {"success": False, "message": "An operational branch must be selected for this role."}
            effective_branch_name = clean_branch
            effective_ho_unit_id = None

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                # Check for duplicate username
                existing = uow.users.find_by_username(username)
                if existing:
                    return {"success": False, "message": f"Username '{username}' already exists."}

                if clean_email and OtpService.is_email_taken_by_other(uow, clean_email, ""):
                    return {"success": False, "message": f"Email '{clean_email}' is already linked to another staff account."}

                hashed_pw = hash_password(password)
                new_user = User(
                    id='',
                    username=username,
                    full_name=full_name,
                    role=role,
                    branch_name=effective_branch_name,
                    password_hash=hashed_pw,
                    created_at=None,
                    org_scope=target_scope,
                    head_office_unit_id=effective_ho_unit_id,
                )
                created = uow.users.create(new_user)

                init_extra = dict(getattr(created, "extra_fields", None) or {})
                changed_extra = False
                if target_norm != "CREDIT_OFFICER":
                    init_extra["must_change_password"] = True
                    changed_extra = True
                if clean_email:
                    init_extra["email"] = clean_email
                    init_extra["email_verified"] = False
                    changed_extra = True
                if changed_extra and created.id:
                    try:
                        uow.users.update_extra_fields(created.id, init_extra)
                        created.extra_fields = init_extra
                    except Exception:
                        pass
                if clean_email and created.id:
                    try:
                        uow.client.table("app_users").update({"email": clean_email}).eq("id", created.id).execute()
                    except Exception:
                        pass

                if created.id:
                    UserService._record_branch_transfer(
                        uow,
                        user_id=created.id,
                        from_branch_id=None,
                        to_branch_id=getattr(created, "branch_id", None) or None,
                        from_ho_unit_id=None,
                        to_ho_unit_id=getattr(created, "head_office_unit_id", None) or effective_ho_unit_id,
                        from_role=None,
                        to_role=created.role,
                        reason="Initial staff onboarding assignment",
                        transferred_by=getattr(requesting_user, "id", None),
                    )

                AuditLogService.log_user_action(
                    action="USER_CREATED",
                    target_user_id=created.id,
                    display_name=username,
                    new={
                        "username": username,
                        "role": role,
                        "branch": effective_branch_name or "Head Office",
                        "org_scope": target_scope,
                    },
                )

                return {"success": True, "message": f"User {username} created successfully.", "user": created}

        except Exception as e:
            return {"success": False, "message": f"Failed to create user: {e}"}

    # ---- Activate / Deactivate ----

    @staticmethod
    def activate_user(user_id: str, requesting_user=None) -> Dict:
        """Activate a user. Admin or BM (own branch only) may call this."""
        return UserService._toggle_user_active(user_id, True, requesting_user)

    @staticmethod
    def deactivate_user(user_id: str, requesting_user=None) -> Dict:
        """Deactivate a user. Admin or BM (own branch only) may call this."""
        return UserService._toggle_user_active(user_id, False, requesting_user)

    @staticmethod
    def _toggle_user_active(user_id: str, activate: bool, requesting_user=None) -> Dict:
        """Internal helper for activate/deactivate (strictly HR and Admin only; AM/BM blocked)."""
        action_word = "activate" if activate else "deactivate"
        req_norm = UserService._norm_role(requesting_user.role) if requesting_user else ""
        caller_is_super = UserService._is_super_admin_role(getattr(requesting_user, "role", None)) if requesting_user else False

        if requesting_user and req_norm not in ("ADMIN", "HR"):
            AuditLogService.log_permission_denied(f"{action_word.upper()}_USER", "user_management")
            return {
                "success": False,
                "message": f"Only Human Resources or Administrators can {action_word} staff accounts.",
            }

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                target = uow.users.find_by_id(user_id)
                if not target:
                    return {"success": False, "message": "User not found."}

                # Self-check
                if requesting_user and target.id == requesting_user.id:
                    AuditLogService.log_permission_denied(f"{action_word.upper()}_USER", "user_management")
                    return {"success": False, "message": f"You cannot {action_word} your own account."}

                target_norm = UserService._norm_role(target.role)
                if requesting_user and UserService._is_super_admin_role(target.role) and not caller_is_super:
                    AuditLogService.log_permission_denied(f"{action_word.upper()}_USER", "user_management")
                    return {
                        "success": False,
                        "message": f"Only Super Admin can {action_word} Super Admin accounts.",
                    }

                # HR scope: cannot activate/deactivate Super Admin, Admin, Director, or Auditor
                if requesting_user and req_norm == "HR" and target_norm in HR_PROTECTED_ROLES:
                    AuditLogService.log_permission_denied(f"{action_word.upper()}_USER", "user_management")
                    return {
                        "success": False,
                        "message": f"Human Resources cannot {action_word} Admin, Director, or Auditor accounts.",
                    }

                if activate:
                    uow.users.activate_user(user_id)
                else:
                    uow.users.deactivate_user(user_id)

                AuditLogService.log_user_action(
                    action=f"USER_{action_word.upper()}D",
                    target_user_id=user_id,
                    display_name=target.username,
                    previous={"is_active": not activate},
                    new={"is_active": activate},
                )

                return {
                    "success": True,
                    "message": f"User {target.username} {action_word}d successfully.",
                    "user_id": target.id,
                    "username": target.username,
                }

        except Exception as e:
            return {"success": False, "message": f"Failed to {action_word} user: {e}"}

    # ---- Password Reset ----

    @staticmethod
    def reset_password(username: str, new_password: str, requesting_user=None) -> Dict:
        """
        Temporary password reset:
        - CO accounts: allowed for BM (own branch), AM (assigned branches), HR, Admin, Super Admin.
        - Non-CO accounts with verified emails: requires sending Email OTP (`send_password_reset_otp`),
          with break-glass temporary password override permitted only for Super Admin (and forces rotation on login).
        - Non-CO accounts without verified emails: allowed for HR (non-protected roles), Admin (except Super Admin), Super Admin; sets must_change_password=True.
        """
        req_norm = UserService._norm_role(requesting_user.role) if requesting_user else ""
        caller_is_super = UserService._is_super_admin_role(getattr(requesting_user, "role", None)) if requesting_user else False

        if requesting_user and req_norm not in ("ADMIN", "HR", "AREA_MANAGER", "BRANCH_MANAGER"):
            AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
            return {"success": False, "message": "You do not have permission to reset passwords."}

        clean_pw = str(new_password or "").strip()
        if len(clean_pw) < 8:
            return {"success": False, "message": "New password must be at least 8 characters long."}

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                target = uow.users.find_by_username(username)
                if not target:
                    return {"success": False, "message": f"User '{username}' not found."}

                # Self-check
                if requesting_user and (target.id == requesting_user.id or target.username == requesting_user.username):
                    AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                    return {"success": False, "message": "You cannot reset your own password via this administrative panel."}

                target_norm = UserService._norm_role(target.role)

                if requesting_user and UserService._is_super_admin_role(target.role) and not caller_is_super:
                    AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                    return {"success": False, "message": "Only Super Admin can reset a Super Admin account password."}

                # HR scope: cannot reset Admin, Super Admin, Director, or Auditor passwords
                if requesting_user and req_norm == "HR" and target_norm in HR_PROTECTED_ROLES:
                    AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                    return {
                        "success": False,
                        "message": "Human Resources cannot reset passwords for Admin, Director, or Auditor accounts.",
                    }

                # BM scope: own branch and Credit Officers only
                if requesting_user and req_norm == "BRANCH_MANAGER":
                    if target.branch_id != requesting_user.branch_id:
                        AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                        return {"success": False, "message": "You can only reset passwords for staff in your own branch."}
                    if target_norm != "CREDIT_OFFICER":
                        AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                        return {"success": False, "message": "Branch Managers can only reset passwords for Credit Officers."}

                # AM scope: Credit Officers (temp pw) or unverified Branch Managers in assigned branches
                if requesting_user and req_norm == "AREA_MANAGER":
                    am_bids = set(requesting_user.assigned_branch_ids or [])
                    if target.branch_id not in am_bids:
                        AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                        return {"success": False, "message": "You can only reset passwords for staff in your supervised branches."}
                    if target_norm not in ("CREDIT_OFFICER", "BRANCH_MANAGER"):
                        AuditLogService.log_permission_denied("RESET_PASSWORD", "user_management")
                        return {"success": False, "message": "Area Managers can only manage passwords for Branch Managers or Credit Officers."}

                extra = dict(getattr(target, "extra_fields", None) or {})
                has_verified_email = bool(extra.get("email_verified") is True and str(extra.get("email") or "").strip())
                if target_norm != "CREDIT_OFFICER" and has_verified_email and not caller_is_super:
                    return {
                        "success": False,
                        "message": "This staff member has a verified email address. Send a password reset verification code to their email instead.",
                    }

                hashed_pw = hash_password(clean_pw)
                uow.users.update_password(target.username, hashed_pw)

                if target_norm != "CREDIT_OFFICER":
                    extra["must_change_password"] = True
                    try:
                        uow.users.update_extra_fields(target.id, extra)
                    except Exception:
                        pass

                AuditLogService.log_user_action(
                    action="PASSWORD_RESET",
                    target_user_id=target.id,
                    display_name=target.username,
                    new={"temporary_rotation_required": target_norm != "CREDIT_OFFICER"},
                )

                return {
                    "success": True,
                    "message": (
                        f"Temporary password issued for {target.username}. User must set a personal password at next sign-in."
                        if target_norm != "CREDIT_OFFICER"
                        else f"Password reset for {target.username}."
                    ),
                    "user_id": target.id,
                    "username": target.username,
                }

        except Exception as e:
            return {"success": False, "message": f"Failed to reset password: {e}"}

    @staticmethod
    def send_password_reset_otp(username: str, requesting_user=None, client_ip: Optional[str] = None) -> Dict:
        """Initiates a non-blind password reset by emailing a 6-digit OTP via Resend to a verified non-CO user."""
        if not requesting_user:
            return {"success": False, "status_code": 401, "message": "Authentication required."}

        req_norm = UserService._norm_role(requesting_user.role)
        caller_is_super = UserService._is_super_admin_role(getattr(requesting_user, "role", None))
        if req_norm not in ("ADMIN", "HR", "AREA_MANAGER"):
            AuditLogService.log_permission_denied("SEND_PASSWORD_RESET_OTP", "user_management")
            return {
                "success": False,
                "status_code": 403,
                "message": "Only Administrators, Human Resources, or Area Managers can trigger email password resets.",
            }

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                target = uow.users.find_by_username(username)
                if not target or not target.is_active:
                    return {"success": False, "status_code": 404, "message": f"Active user '{username}' not found."}

                if target.id == requesting_user.id or target.username == requesting_user.username:
                    return {"success": False, "status_code": 403, "message": "Use Account Settings to change your own password."}

                target_norm = UserService._norm_role(target.role)
                if target_norm == "CREDIT_OFFICER":
                    return {
                        "success": False,
                        "status_code": 400,
                        "message": "Credit Officer passwords are managed directly by Branch/Area Managers.",
                    }

                if UserService._is_super_admin_role(target.role) and not caller_is_super:
                    return {"success": False, "status_code": 403, "message": "Only Super Admin can initiate recovery for Super Admin accounts."}

                if req_norm == "HR" and target_norm in HR_PROTECTED_ROLES:
                    return {
                        "success": False,
                        "status_code": 403,
                        "message": "Human Resources cannot initiate resets for Admin, Director, or Auditor accounts.",
                    }

                if req_norm == "AREA_MANAGER":
                    am_bids = set(requesting_user.assigned_branch_ids or [])
                    if target.branch_id not in am_bids or target_norm != "BRANCH_MANAGER":
                        return {
                            "success": False,
                            "status_code": 403,
                            "message": "Area Managers can only send email password resets to Branch Managers in assigned branches.",
                        }

                extra = dict(getattr(target, "extra_fields", None) or {})
                dest_email = str(extra.get("email") or "").strip().lower()
                if not dest_email or extra.get("email_verified") is not True:
                    return {
                        "success": False,
                        "status_code": 400,
                        "message": f"User '{target.username}' does not have a verified email address on file.",
                    }

                otp_code = OtpService.issue_otp(
                    uow,
                    user_id=target.id,
                    purpose=PURPOSE_PASSWORD_RESET,
                    target_email=dest_email,
                    requested_ip=client_ip,
                    enforce_cooldown=True,
                )
                EmailService.send_password_reset_otp(
                    to_email=dest_email,
                    full_name=target.full_name or target.username,
                    username=target.username,
                    code=otp_code,
                    initiated_by=requesting_user.username,
                )
                masked = mask_email(dest_email)
                AuditLogService.log_user_action(
                    action="PASSWORD_RESET_OTP_SENT",
                    target_user_id=target.id,
                    display_name=target.username,
                    new={"initiated_by": requesting_user.username, "destination": masked},
                )
                return {
                    "success": True,
                    "status_code": 200,
                    "message": f"Password reset verification code sent to {masked} for {target.username}.",
                    "user_id": target.id,
                    "username": target.username,
                    "masked_email": masked,
                }
        except OtpCooldownError as exc:
            return {"success": False, "status_code": 429, "message": str(exc)}
        except (OtpSchemaNotReadyError, EmailDeliveryError) as exc:
            return {"success": False, "status_code": 503, "message": str(exc)}
        except Exception as e:
            return {"success": False, "status_code": 400, "message": f"Failed to send reset code: {e}"}

    # ---- Area Manager Branch Assignments ----

    @staticmethod
    def get_am_assignments(am_id: str) -> List[Dict]:
        """Get branches assigned to an Area Manager."""
        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                return uow.users.load_am_assignments(am_id)
        except Exception:
            return []

    @staticmethod
    def save_am_assignments(am_id: str, branch_ids: List[str], requesting_user=None) -> Dict:
        """Assign branches to an Area Manager. Admin or HR only.
        
        Validates the 5-7 branch constraint.
        """
        if requesting_user and UserService._norm_role(requesting_user.role) not in ("ADMIN", "HR"):
            AuditLogService.log_permission_denied("ASSIGN_AM_BRANCHES", "user_management")
            return {"success": False, "message": "Only Human Resources or administrators can assign branches to Area Managers."}

        if len(branch_ids) < 5:
            return {"success": False, "message": f"Area Managers must supervise at least 5 branches. Got {len(branch_ids)}."}
        if len(branch_ids) > 7:
            return {"success": False, "message": f"Area Managers cannot supervise more than 7 branches. Got {len(branch_ids)}."}

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                target = uow.users.find_by_id(am_id)
                if not target:
                    return {"success": False, "message": "Area Manager not found."}

                if branch_ids:
                    b_check = (
                        uow.client.table("branches")
                        .select("branch_id, name, code, is_operational")
                        .in_("branch_id", branch_ids)
                        .execute()
                    )
                    for br in (getattr(b_check, "data", None) or []):
                        if not is_operational_branch_row(br):
                            return {
                                "success": False,
                                "message": "Head Office is a controlling unit and cannot be assigned as an operational branch to an Area Manager.",
                            }

                old_assignments = uow.users.load_am_assignments(am_id)
                old_ids = [a["branch_id"] for a in old_assignments]

                uow.users.save_am_assignments(am_id, branch_ids)

                AuditLogService.log_user_action(
                    action="AM_BRANCHES_ASSIGNED",
                    target_user_id=am_id,
                    display_name=target.username,
                    previous={"branch_ids": old_ids},
                    new={"branch_ids": branch_ids},
                )

                return {
                    "success": True,
                    "message": f"Assigned {len(branch_ids)} branches to {target.username}.",
                    "user_id": target.id,
                    "username": target.username,
                }

        except Exception as e:
            return {"success": False, "message": f"Failed to assign branches: {e}"}

    # ---- Update Officer Name (Turnover) ----

    @staticmethod
    def update_officer_name(username: str, new_name: str, requesting_user=None) -> Dict:
        """Update the display name for an officer (staff turnover scenario)."""
        if requesting_user and UserService._norm_role(requesting_user.role) not in ("ADMIN", "HR"):
            AuditLogService.log_permission_denied("UPDATE_OFFICER_NAME", "user_management")
            return {"success": False, "message": "Only administrators or HR can update officer names."}

        if not new_name:
            return {"success": False, "message": "New name is required."}

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                user = uow.users.find_by_username(username)
                if not user:
                    return {"success": False, "message": f"User '{username}' not found."}

                old_name = user.full_name
                user.full_name = new_name
                uow.users.update(user)

                AuditLogService.log_user_action(
                    action="OFFICER_NAME_UPDATED",
                    target_user_id=user.id,
                    display_name=username,
                    previous={"full_name": old_name},
                    new={"full_name": new_name},
                )

                return {
                    "success": True,
                    "message": f"Updated {username} from '{old_name}' to '{new_name}'.",
                    "user_id": user.id,
                    "username": user.username,
                }

        except Exception as e:
            return {"success": False, "message": f"Failed to update officer name: {e}"}

    # ---- Full Administrative Staff Profile / Role / Branch Edit ----

    @staticmethod
    def update_user_profile_admin(
        user_id: str,
        *,
        full_name: Optional[str] = None,
        role: Optional[str] = None,
        branch_id: Optional[str] = None,
        branch_name: Optional[str] = None,
        head_office_unit_id: Optional[str] = None,
        clear_branch: bool = False,
        username: Optional[str] = None,
        reason: Optional[str] = None,
        requesting_user=None,
    ) -> Dict:
        """
        Updates an existing staff member's profile, role (syncing app_users & user_roles),
        organizational scope, branch/Head Office unit assignment, or username.

        Security Guards:
        - Only Admin / Super Admin / HR (for non-protected staff) can invoke.
        - Only Super Admin can edit an existing Admin / Super Admin or assign Admin / Super Admin role.
        - HR cannot edit or assign Super Admin, Admin, Director, or Auditor.
        - Blocks demoting the last active Super Admin.
        """
        req_role_raw = str(getattr(requesting_user, "role", "") or "").strip() if requesting_user else ""
        req_norm = UserService._norm_role(req_role_raw) if requesting_user else ""
        if not requesting_user or req_norm not in ("ADMIN", "HR"):
            AuditLogService.log_permission_denied("UPDATE_USER_PROFILE", "user_management")
            return {"success": False, "message": "Only administrators or HR can update staff profiles."}

        caller_is_super = UserService._is_super_admin_role(req_role_raw)

        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                target = uow.users.find_by_id(user_id)
                if not target:
                    return {"success": False, "message": "User not found."}

                target_norm = UserService._norm_role(target.role)
                target_is_priv = target_norm == "ADMIN"
                if req_norm == "HR" and target_norm in HR_PROTECTED_ROLES:
                    AuditLogService.log_permission_denied("UPDATE_USER_PROFILE", "user_management")
                    return {
                        "success": False,
                        "message": "Human Resources cannot modify Admin, Director, or Auditor accounts.",
                    }
                if target_is_priv and not caller_is_super:
                    AuditLogService.log_permission_denied("UPDATE_USER_PROFILE", "user_management")
                    return {
                        "success": False,
                        "message": "Only Super Admin can modify Administrator or Super Admin accounts.",
                    }

                updates: Dict[str, object] = {}
                prev_diff: Dict[str, object] = {}
                new_diff: Dict[str, object] = {}
                security_changed = False

                if username is not None:
                    clean_uname = username.strip()
                    if len(clean_uname) < 2:
                        return {"success": False, "message": "Username must be at least 2 characters."}
                    if clean_uname.lower() != (target.username or "").strip().lower():
                        dup = uow.client.table("app_users").select("id").ilike("username", clean_uname).limit(1).execute()
                        if getattr(dup, "data", None) and str(dup.data[0].get("id")) != str(user_id):
                            return {"success": False, "message": f"Username '{clean_uname}' is already taken."}
                        updates["username"] = clean_uname
                        prev_diff["username"] = target.username
                        new_diff["username"] = clean_uname
                        security_changed = True

                if full_name is not None:
                    clean_fn = full_name.strip()
                    if len(clean_fn) < 2:
                        return {"success": False, "message": "Full name must be at least 2 characters."}
                    if clean_fn != (target.full_name or ""):
                        updates["full_name"] = clean_fn
                        prev_diff["full_name"] = target.full_name
                        new_diff["full_name"] = clean_fn

                effective_role = role.strip() if (role is not None and role.strip()) else target.role
                effective_scope = get_role_org_scope(effective_role)
                resolved_branch_name = target.branch_name

                if effective_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA):
                    current_scope = str(getattr(target, "org_scope", "") or "")
                    if current_scope != effective_scope:
                        updates["org_scope"] = effective_scope
                        security_changed = True

                    cur_bid = str(getattr(target, "branch_id", "") or "").strip()
                    if cur_bid and cur_bid.lower() != "none":
                        updates["branch_id"] = None
                        prev_diff["branch"] = target.branch_name or ""
                        new_diff["branch"] = "Head Office"
                        resolved_branch_name = "Head Office"
                        security_changed = True
                    elif not resolved_branch_name:
                        resolved_branch_name = "Head Office"

                    clean_ho_uid = str(head_office_unit_id or "").strip()
                    target_ho_uid = getattr(target, "head_office_unit_id", None)
                    if clean_ho_uid:
                        res_ho = (
                            uow.client.table("head_office_units")
                            .select("unit_id, is_active")
                            .eq("unit_id", clean_ho_uid)
                            .limit(1)
                            .execute()
                        )
                        ho_rows = getattr(res_ho, "data", None) or []
                        if ho_rows and ho_rows[0].get("is_active") is False:
                            return {"success": False, "message": "Selected Head Office unit is inactive."}
                        desired_ho_uid = clean_ho_uid
                    elif (role is not None and role.strip()) or not target_ho_uid:
                        default_ho = get_default_ho_unit(effective_role)
                        desired_ho_uid = default_ho["unit_id"] if default_ho else None
                    else:
                        desired_ho_uid = target_ho_uid

                    if desired_ho_uid and desired_ho_uid != target_ho_uid:
                        updates["head_office_unit_id"] = desired_ho_uid
                        prev_diff["head_office_unit_id"] = target_ho_uid
                        new_diff["head_office_unit_id"] = desired_ho_uid
                else:
                    if clear_branch and not ((branch_id and str(branch_id).strip()) or (branch_name and str(branch_name).strip())):
                        return {
                            "success": False,
                            "message": "Branch-level roles must remain assigned to an operational branch.",
                        }

                    current_scope = str(getattr(target, "org_scope", "") or "BRANCH")
                    if current_scope != ORG_SCOPE_BRANCH:
                        updates["org_scope"] = ORG_SCOPE_BRANCH
                        security_changed = True
                    if getattr(target, "head_office_unit_id", None) is not None:
                        updates["head_office_unit_id"] = None

                    if (branch_id is not None and str(branch_id).strip()) or (branch_name is not None and str(branch_name).strip()):
                        b_query = uow.client.table("branches").select("branch_id, name, code, is_operational")
                        if branch_id is not None and str(branch_id).strip():
                            b_res = b_query.eq("branch_id", str(branch_id).strip()).limit(1).execute()
                        else:
                            b_res = b_query.ilike("name", str(branch_name).strip()).limit(1).execute()

                        if not getattr(b_res, "data", None):
                            return {"success": False, "message": "Target branch not found."}
                        if not is_operational_branch_row(b_res.data[0]):
                            return {
                                "success": False,
                                "message": "Head Office is a controlling unit and cannot be assigned as an operational branch.",
                            }
                        new_bid = str(b_res.data[0]["branch_id"])
                        resolved_branch_name = str(b_res.data[0]["name"])
                        if new_bid != str(target.branch_id or ""):
                            updates["branch_id"] = new_bid
                            prev_diff["branch"] = target.branch_name
                            new_diff["branch"] = resolved_branch_name
                            security_changed = True
                    elif not getattr(target, "branch_id", None):
                        return {
                            "success": False,
                            "message": "Assigning a branch-level role requires selecting an operational branch.",
                        }

                role_changed_to = None
                if role is not None and role.strip():
                    clean_role = role.strip()
                    new_role_norm_enum = UserService._norm_role(clean_role)
                    target_new_is_priv = new_role_norm_enum == "ADMIN"
                    if req_norm == "HR" and new_role_norm_enum in HR_PROTECTED_ROLES:
                        AuditLogService.log_permission_denied("ASSIGN_PROTECTED_ROLE", "user_management")
                        return {
                            "success": False,
                            "message": "Human Resources cannot assign Admin, Director, or Auditor roles.",
                        }
                    if target_new_is_priv and not caller_is_super:
                        AuditLogService.log_permission_denied("ASSIGN_ADMIN_ROLE", "user_management")
                        return {
                            "success": False,
                            "message": "Only Super Admin can assign Admin or Super Admin roles.",
                        }

                    cur_role_norm = (target.role or "").strip().lower().replace("_", " ")
                    new_role_norm = clean_role.lower().replace("_", " ")
                    if cur_role_norm != new_role_norm:
                        if cur_role_norm == "super admin" and new_role_norm != "super admin":
                            all_users = uow.users.find_all()
                            active_supers = [
                                u for u in all_users
                                if u.is_active
                                and (u.role or "").strip().lower().replace("_", " ") == "super admin"
                                and str(u.id) != str(user_id)
                            ]
                            if not active_supers:
                                return {
                                    "success": False,
                                    "message": "Cannot demote the last active Super Admin account.",
                                }
                        canonical_role = uow.users.replace_user_role(user_id, clean_role)
                        prev_diff["role"] = target.role
                        new_diff["role"] = canonical_role
                        role_changed_to = canonical_role
                        security_changed = True

                if updates:
                    uow.client.table("app_users").update(updates).eq("id", user_id).execute()

                if not prev_diff and not new_diff:
                    return {
                        "success": True,
                        "message": f"No changes detected for {target.username}.",
                        "user": target,
                        "security_changed": False,
                        "old_username": target.username,
                    }

                updated_user = uow.users.find_by_id(user_id)
                final_bid = str(updates["branch_id"]) if "branch_id" in updates else (getattr(target, "branch_id", None) or None)
                final_ho = str(updates["head_office_unit_id"]) if "head_office_unit_id" in updates else getattr(target, "head_office_unit_id", None)
                if "branch_id" in updates or "head_office_unit_id" in updates or role_changed_to:
                    UserService._record_branch_transfer(
                        uow,
                        user_id=user_id,
                        from_branch_id=getattr(target, "branch_id", None) or None,
                        to_branch_id=final_bid,
                        from_ho_unit_id=getattr(target, "head_office_unit_id", None),
                        to_ho_unit_id=final_ho,
                        from_role=target.role,
                        to_role=role_changed_to or target.role,
                        reason=reason or "Administrative reassignment",
                        transferred_by=getattr(requesting_user, "id", None),
                    )
                AuditLogService.log_user_action(
                    action="USER_PROFILE_UPDATED",
                    target_user_id=user_id,
                    display_name=(updated_user.username if updated_user else target.username),
                    previous=prev_diff,
                    new=new_diff,
                )

                return {
                    "success": True,
                    "message": f"Updated account '{updated_user.username if updated_user else target.username}' cleanly.",
                    "user": updated_user,
                    "security_changed": security_changed,
                    "old_username": target.username,
                    "role": role_changed_to or (updated_user.role if updated_user else target.role),
                    "branch_name": resolved_branch_name,
                }
        except ValueError as ve:
            return {"success": False, "message": str(ve)}
        except Exception as e:
            return {"success": False, "message": f"Failed to update user profile: {e}"}

    # ---- List Users (Scoped by Role) ----

    @staticmethod
    def list_users(requesting_user=None) -> List[Dict]:
        """List users scoped by the requesting user's role.
        
        - Admin: sees all users
        - AM: sees users in assigned branches
        - BM: sees users in own branch
        """
        try:
            from database.repositories.unit_of_work import SupabaseUnitOfWork
            from mappers.base_mappers import UserMapper

            with SupabaseUnitOfWork() as uow:
                all_users = uow.users.find_all()

            # Convert to dicts for display
            user_dicts = []
            for u in all_users:
                u_scope = getattr(u, "org_scope", None) or get_role_org_scope(u.role)
                user_dicts.append({
                    "id": u.id,
                    "username": u.username,
                    "full_name": u.full_name,
                    "role": u.role,
                    "branch_name": u.branch_name if u.branch_name else ("Head Office" if u_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA) else ""),
                    "branch_id": u.branch_id or None,
                    "org_scope": u_scope,
                    "head_office_unit_id": getattr(u, "head_office_unit_id", None),
                    "head_office_unit_name": getattr(u, "head_office_unit_name", "") or None,
                    "head_office_unit_code": getattr(u, "head_office_unit_code", "") or None,
                    "is_active": u.is_active,
                    "created_at": str(u.created_at) if u.created_at else "",
                    "last_login": str(u.last_login) if u.last_login else "Never",
                })

            if not requesting_user:
                return user_dicts

            req_norm = UserService._norm_role(requesting_user.role)
            if req_norm in ("ADMIN", "HR"):
                return user_dicts

            if req_norm == "AREA_MANAGER":
                am_branch_ids = set(requesting_user.assigned_branch_ids or [])
                # AM sees Branch Managers and Credit Officers in assigned branches; never sees self or Admin
                return [
                    u for u in user_dicts
                    if u["branch_id"] in am_branch_ids
                    and UserService._norm_role(u.get("role")) in ("BRANCH_MANAGER", "CREDIT_OFFICER")
                    and u["id"] != requesting_user.id
                ]

            if req_norm == "BRANCH_MANAGER":
                # BM only sees subordinate Credit Officers in their branch; never sees self or other managers
                return [
                    u for u in user_dicts
                    if u["branch_id"] == requesting_user.branch_id
                    and UserService._norm_role(u.get("role")) == "CREDIT_OFFICER"
                    and u["id"] != requesting_user.id
                ]

            return []

        except Exception:
            return []

    # ---- Remove User (Admin Only) ----

    @staticmethod
    def remove_user_permanently(user_id: str, requesting_user=None) -> Dict:
        """Permanently delete a user from the system (Admin / Super Admin only)."""
        try:
            req_norm = UserService._norm_role(requesting_user.role) if requesting_user else ""
            caller_is_super = UserService._is_super_admin_role(getattr(requesting_user, "role", None)) if requesting_user else False
            if not requesting_user or req_norm != "ADMIN":
                return {"success": False, "message": "Unauthorized. Only administrators can permanently delete users."}

            from database.repositories.unit_of_work import SupabaseUnitOfWork
            with SupabaseUnitOfWork() as uow:
                user = uow.users.find_by_id(user_id)
                if not user:
                    return {"success": False, "message": "User not found."}

                if user.id == requesting_user.id:
                    return {"success": False, "message": "You cannot delete your own account."}

                if UserService._is_super_admin_role(user.role) and not caller_is_super:
                    return {"success": False, "message": "Only Super Admin can permanently delete a Super Admin account."}

                deleted = uow.users.delete(user.id)
                if not deleted:
                    return {"success": False, "message": "Failed to delete user from database."}

                AuditLogService.log_user_action(
                    action="USER_DELETED",
                    target_user_id=user.id,
                    display_name=user.username,
                    previous={"username": user.username, "full_name": user.full_name, "role": user.role},
                    new=None
                )

                return {
                    "success": True,
                    "message": f"Successfully deleted user '{user.username}' permanently.",
                    "user_id": user.id,
                    "username": user.username,
                }

        except Exception as e:
            return {"success": False, "message": f"Failed to delete user: {e}"}
