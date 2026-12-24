from typing import Optional, Dict, Any

# Role Definitions
ROLE_SUPER_ADMIN = "Super Admin"
ROLE_ADMIN = "Admin"
ROLE_DIRECTOR = "Director"
ROLE_AUDITOR = "Auditor"
ROLE_PROCUREMENT_OFFICER = "Procurement Officer"
ROLE_HR = "HR"
ROLE_AREA_MANAGER = "Area Manager"
ROLE_BRANCH_MANAGER = "Branch Manager"
ROLE_ACCOUNT_MANAGER = "Account Manager"
ROLE_CREDIT_OFFICER = "Credit Officer"

ALL_ROLES = [
    ROLE_SUPER_ADMIN,
    ROLE_ADMIN,
    ROLE_DIRECTOR,
    ROLE_AUDITOR,
    ROLE_PROCUREMENT_OFFICER,
    ROLE_HR,
    ROLE_AREA_MANAGER,
    ROLE_BRANCH_MANAGER,
    ROLE_CREDIT_OFFICER,
    ROLE_ACCOUNT_MANAGER,
]

ORG_SCOPE_HEAD_OFFICE = "HEAD_OFFICE"
ORG_SCOPE_AREA = "AREA"
ORG_SCOPE_BRANCH = "BRANCH"

HEAD_OFFICE_ROLES = {
    ROLE_SUPER_ADMIN,
    ROLE_ADMIN,
    ROLE_DIRECTOR,
    ROLE_AUDITOR,
    ROLE_PROCUREMENT_OFFICER,
    ROLE_HR,
    ROLE_ACCOUNT_MANAGER,
}
AREA_ROLES = {ROLE_AREA_MANAGER}
BRANCH_ROLES = {ROLE_BRANCH_MANAGER, ROLE_CREDIT_OFFICER}

DEFAULT_HO_UNIT_BY_ROLE: Dict[str, Dict[str, str]] = {
    ROLE_DIRECTOR: {
        "unit_id": "10000000-0000-4000-8000-000000000001",
        "code": "HO-EXEC",
        "name": "Executive Office",
    },
    ROLE_SUPER_ADMIN: {
        "unit_id": "10000000-0000-4000-8000-000000000002",
        "code": "HO-ADMIN",
        "name": "System Administration",
    },
    ROLE_ADMIN: {
        "unit_id": "10000000-0000-4000-8000-000000000002",
        "code": "HO-ADMIN",
        "name": "System Administration",
    },
    ROLE_AUDITOR: {
        "unit_id": "10000000-0000-4000-8000-000000000003",
        "code": "HO-AUDIT",
        "name": "Internal Audit",
    },
    ROLE_PROCUREMENT_OFFICER: {
        "unit_id": "10000000-0000-4000-8000-000000000004",
        "code": "HO-PROC",
        "name": "Procurement & Assets",
    },
    ROLE_HR: {
        "unit_id": "10000000-0000-4000-8000-000000000005",
        "code": "HO-HR",
        "name": "Human Resources",
    },
    ROLE_ACCOUNT_MANAGER: {
        "unit_id": "10000000-0000-4000-8000-000000000006",
        "code": "HO-FIN",
        "name": "Finance & Accounts",
    },
    ROLE_AREA_MANAGER: {
        "unit_id": "10000000-0000-4000-8000-000000000007",
        "code": "HO-OPS",
        "name": "Regional Supervision",
    },
}

NON_OPERATIONAL_BRANCH_NAMES = {"head office", "headquarters", "headoffice"}


def _canonical_scope_role_key(role: Optional[str]) -> str:
    clean = " ".join(str(role or "").strip().upper().replace("_", " ").split())
    if clean in ("SUPER ADMIN", "SUPERADMIN"):
        return ROLE_SUPER_ADMIN
    if clean in ("ADMIN", "ADMINISTRATOR", "GLOBAL ADMIN", "SYSTEM ADMIN", "SYSTEM ADMINISTRATOR"):
        return ROLE_ADMIN
    if clean in ("DIRECTOR", "BOARD DIRECTOR", "EXECUTIVE", "EXECUTIVE DIRECTOR"):
        return ROLE_DIRECTOR
    if clean in ("AUDITOR", "INTERNAL AUDITOR", "CHIEF AUDITOR"):
        return ROLE_AUDITOR
    if clean in ("PROCUREMENT OFFICER", "PROCUREMENT", "ASSET MANAGER", "PO"):
        return ROLE_PROCUREMENT_OFFICER
    if clean in ("HR", "HUMAN RESOURCES", "HR MANAGER", "HR OFFICER"):
        return ROLE_HR
    if clean in ("AREA MANAGER", "AM", "REGIONAL MANAGER"):
        return ROLE_AREA_MANAGER
    if clean in ("BRANCH MANAGER", "BM", "MANAGER"):
        return ROLE_BRANCH_MANAGER
    if clean in ("ACCOUNT MANAGER", "ACCOUNTANT", "FINANCE MANAGER", "FINANCE"):
        return ROLE_ACCOUNT_MANAGER
    if clean in ("CREDIT OFFICER", "CO", "OFFICER", "FIELD OFFICER"):
        return ROLE_CREDIT_OFFICER
    return ""


def is_finance_manager_role(role: Optional[str]) -> bool:
    """Return True strictly for Finance Manager / Account Manager / Accountant (unit HO-FIN)."""
    return _canonical_scope_role_key(role) == ROLE_ACCOUNT_MANAGER


def get_role_org_scope(role: Optional[str]) -> str:
    """Return authoritative organizational scope for a role ('HEAD_OFFICE', 'AREA', or 'BRANCH')."""
    key = _canonical_scope_role_key(role)
    if key in HEAD_OFFICE_ROLES:
        return ORG_SCOPE_HEAD_OFFICE
    if key in AREA_ROLES:
        return ORG_SCOPE_AREA
    return ORG_SCOPE_BRANCH


def get_default_ho_unit(role: Optional[str]) -> Optional[Dict[str, str]]:
    """Return the default Head Office controlling unit metadata for an HO or Area role, or None for branch roles."""
    key = _canonical_scope_role_key(role)
    unit = DEFAULT_HO_UNIT_BY_ROLE.get(key)
    return dict(unit) if unit else None


def is_operational_branch_row(row: Any) -> bool:
    """Return True strictly for active operational retail branches, excluding legacy Head Office rows."""
    if not isinstance(row, dict):
        return False
    if row.get("is_operational") is False:
        return False
    name_clean = str(row.get("name") or "").strip().lower()
    if name_clean in NON_OPERATIONAL_BRANCH_NAMES:
        return False
    code_clean = str(row.get("code") or "").strip().upper()
    if code_clean == "HO":
        return False
    return True


def is_non_branch_label(name: Optional[str]) -> bool:
    """Return True when a branch display string represents missing, all-branch, or legacy Head Office placeholders."""
    clean = str(name or "").strip().lower()
    return clean in ("", "head office", "headquarters", "headoffice", "all branches", "all", "unknown", "none")
