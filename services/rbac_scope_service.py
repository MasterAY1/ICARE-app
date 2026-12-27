"""
RBACScopeService — Phase 8.6.1
Centralized Enterprise RBAC Scope Engine for ICARE Core Banking Platform.
Single source of truth for navigation permissions, data visibility, search scope, and export scope.
"""
from typing import Dict, Any, List, Optional
from dataclasses import dataclass, field
import pandas as pd
from config.roles import get_role_org_scope, is_non_branch_label


@dataclass
class RBACScope:
    user_id: Optional[str] = None
    username: str = ""
    role: str = "CO"
    branch_id: Optional[str] = None
    branch_name: str = ""
    assigned_branch_ids: List[str] = field(default_factory=list)
    assigned_branch_names: List[str] = field(default_factory=list)
    scope_level: str = "OFFICER"  # OFFICER, BRANCH, REGION, INSTITUTION
    org_scope: str = "BRANCH"  # HEAD_OFFICE, AREA, BRANCH
    is_director: bool = False
    is_auditor: bool = False

    def is_read_only(self) -> bool:
        return (
            self.is_director
            or self.is_auditor
            or self.role in ["Director", "DIRECTOR", "Board Director", "Auditor", "AUDITOR", "Internal Auditor"]
        )


class UnknownRoleError(ValueError):
    """Raised when an unmapped or missing role string is encountered during RBAC normalization."""


class RBACScopeService:

    ROLE_NAVIGATION = {
        "CO": [
            "Dashboard", "Loan Origination", "Collections", "Withdrawal Operations",
            "Portfolio", "Client Dossier", "Overdues & Recoveries", "CO Cashbook"
        ],
        "Branch Manager": [
            "Dashboard", "Withdrawal Operations", "Portfolio", "Client Dossier", "Overdues & Recoveries",
            "Groups & Members", "Stock Inventory", "Master Cashbook", "User Management",
            "Audit Ledger", "Reports & Export"
        ],
        "Area Manager": [
            "Dashboard", "Stock Inventory", "Portfolio", "Overdues & Recoveries",
            "Groups & Members", "Master Cashbook", "Branch Onboarding",
            "B/F Cutover Workbench", "User Management", "Audit Ledger", "Reports & Export"
        ],
        "Account Manager": [
            "Dashboard", "Master Cashbook", "Audit Ledger", "Stock Inventory",
            "Overdues & Recoveries", "Reports & Export"
        ],
        "Procurement Officer": [
            "Dashboard", "Asset & Procurement", "Stock Inventory"
        ],
        "HR": [
            "Dashboard", "User Management", "Workforce Logs"
        ],
        "Auditor": [
            "Dashboard", "Asset & Procurement", "Stock Inventory", "Overdues & Recoveries",
            "Groups & Members", "Master Cashbook", "Audit Ledger", "Reports & Export"
        ],
        "Admin": [
            "Dashboard", "System Control", "Asset & Procurement", "Stock Inventory",
            "Overdues & Recoveries", "Groups & Members", "Master Cashbook",
            "Branch Onboarding", "B/F Cutover Workbench", "User Management",
            "Audit Ledger", "Reports & Export"
        ],
        "Director": [
            "Dashboard", "Asset & Procurement", "Stock Inventory", "Overdues & Recoveries",
            "Audit Ledger", "Reports & Export"
        ]
    }

    # Standardize legacy role strings to standard role keys
    ROLE_ALIASES = {
        "CO": "CO",
        "CREDIT_OFFICER": "CO",
        "CREDIT OFFICER": "CO",
        "OFFICER": "CO",
        "FIELD OFFICER": "CO",
        "BM": "Branch Manager",
        "BRANCH_MANAGER": "Branch Manager",
        "BRANCH MANAGER": "Branch Manager",
        "MANAGER": "Branch Manager",
        "AM": "Area Manager",
        "AREA_MANAGER": "Area Manager",
        "AREA MANAGER": "Area Manager",
        "REGIONAL MANAGER": "Area Manager",
        "ACCOUNT MANAGER": "Account Manager",
        "ACCOUNT_MANAGER": "Account Manager",
        "ACCOUNTANT": "Account Manager",
        "FINANCE MANAGER": "Account Manager",
        "FINANCE_MANAGER": "Account Manager",
        "FINANCE": "Account Manager",
        "PROCUREMENT OFFICER": "Procurement Officer",
        "PROCUREMENT_OFFICER": "Procurement Officer",
        "PROCUREMENT": "Procurement Officer",
        "ASSET MANAGER": "Procurement Officer",
        "ASSET_MANAGER": "Procurement Officer",
        "PO": "Procurement Officer",
        "HR": "HR",
        "HUMAN RESOURCES": "HR",
        "HUMAN_RESOURCES": "HR",
        "HR MANAGER": "HR",
        "HR_MANAGER": "HR",
        "HR OFFICER": "HR",
        "HR_OFFICER": "HR",
        "AUDITOR": "Auditor",
        "INTERNAL AUDITOR": "Auditor",
        "INTERNAL_AUDITOR": "Auditor",
        "CHIEF AUDITOR": "Auditor",
        "ADMIN": "Admin",
        "ADMINISTRATOR": "Admin",
        "SUPER_ADMIN": "Admin",
        "SUPER ADMIN": "Admin",
        "SUPERADMIN": "Admin",
        "GLOBAL_ADMIN": "Admin",
        "GLOBAL ADMIN": "Admin",
        "SYSTEM ADMIN": "Admin",
        "SYSTEM ADMINISTRATOR": "Admin",
        "DIRECTOR": "Director",
        "BOARD_DIRECTOR": "Director",
        "BOARD DIRECTOR": "Director",
        "EXECUTIVE": "Director",
        "EXECUTIVE DIRECTOR": "Director",
        "EXECUTIVE_DIRECTOR": "Director",
    }

    @classmethod
    def normalize_role(cls, role: Optional[str]) -> str:
        """
        Strictly resolves known role aliases to canonical RBAC role names.
        Fails closed with UnknownRoleError on missing, blank, or unrecognized role strings.
        """
        if role is None:
            raise UnknownRoleError("User role is missing or empty.")
        raw_str = str(role).strip()
        if not raw_str:
            raise UnknownRoleError("User role is missing or empty.")
        cleaned = " ".join(raw_str.upper().split())
        if cleaned in cls.ROLE_ALIASES:
            return cls.ROLE_ALIASES[cleaned]
        underscore_str = cleaned.replace(" ", "_")
        if underscore_str in cls.ROLE_ALIASES:
            return cls.ROLE_ALIASES[underscore_str]
        space_str = cleaned.replace("_", " ")
        if space_str in cls.ROLE_ALIASES:
            return cls.ROLE_ALIASES[space_str]
        raise UnknownRoleError(f"Unrecognized role: '{role}'.")

    @classmethod
    def normalize_role_or_none(cls, role: Optional[str]) -> Optional[str]:
        """Non-security display helper that returns None instead of raising on unknown roles."""
        try:
            return cls.normalize_role(role)
        except UnknownRoleError:
            return None

    @classmethod
    def resolve_scope(cls, current_user: Dict[str, Any]) -> RBACScope:
        """
        Resolves the RBACScope object for an authenticated user session.
        """
        if not current_user:
            raise UnknownRoleError("User role is missing or empty.")

        raw_role = current_user.get("role") or current_user.get("user_role")
        norm_role = cls.normalize_role(raw_role)

        u_id = current_user.get("id") or current_user.get("user_id")
        u_name = current_user.get("username") or current_user.get("name") or ""
        raw_bid = current_user.get("branch_id")
        b_id = None if raw_bid is None or str(raw_bid).strip().lower() in ("", "none", "null") else str(raw_bid).strip()
        raw_bname = current_user.get("branch") or current_user.get("branch_name") or ""
        b_name = "" if is_non_branch_label(raw_bname) else str(raw_bname).strip()

        org_scope = str(current_user.get("org_scope") or "").strip().upper()
        if org_scope not in ("HEAD_OFFICE", "AREA", "BRANCH"):
            org_scope = get_role_org_scope(norm_role)

        assigned_names = current_user.get("assigned_branches") or []
        if isinstance(assigned_names, str):
            assigned_names = [assigned_names]
        assigned_names = [str(x).strip() for x in assigned_names if x and not is_non_branch_label(str(x))]
        if not assigned_names and b_name and org_scope == "BRANCH":
            assigned_names = [b_name]

        assigned_ids = current_user.get("assigned_branch_ids") or []
        if isinstance(assigned_ids, str):
            assigned_ids = [assigned_ids]
        assigned_ids = [str(x).strip() for x in assigned_ids if x and str(x).strip().lower() not in ("none", "null")]
        if not assigned_ids and b_id and org_scope == "BRANCH":
            assigned_ids = [b_id]

        if norm_role == "CO":
            level = "OFFICER"
        elif norm_role == "Branch Manager":
            level = "BRANCH"
        elif norm_role == "Area Manager":
            level = "REGION"
        elif norm_role in ("Director", "Auditor", "Admin", "Procurement Officer", "HR", "Account Manager"):
            level = "INSTITUTION"
        else:
            raise UnknownRoleError(f"Unrecognized normalized role: '{norm_role}'.")

        is_dir = (norm_role == "Director")
        is_aud = (norm_role == "Auditor")

        return RBACScope(
            user_id=u_id,
            username=u_name,
            role=norm_role,
            branch_id=b_id,
            branch_name=b_name,
            assigned_branch_ids=assigned_ids,
            assigned_branch_names=assigned_names,
            scope_level=level,
            org_scope=org_scope,
            is_director=is_dir,
            is_auditor=is_aud,
        )

    @classmethod
    def get_permitted_menu_items(cls, role: str) -> List[str]:
        norm = cls.normalize_role(role)
        return cls.ROLE_NAVIGATION.get(norm, cls.ROLE_NAVIGATION["CO"])

    @classmethod
    def is_page_permitted(cls, role: str, page_name: str) -> bool:
        norm = cls.normalize_role(role)
        permitted = cls.get_permitted_menu_items(norm)
        
        # Always allow Profile, Settings & Logout
        if page_name in ["Profile", "Settings", "Settings & Profile", "Profile & Settings", "Logout"]:
            return True

        # Loose matching for sub-pages or legacy names
        for item in permitted:
            if item.lower() in page_name.lower() or page_name.lower() in item.lower():
                return True
        return False

    @classmethod
    def apply_scope_to_query(
        cls,
        query: Any,
        scope: RBACScope,
        branch_col: str = "branch_id",
        officer_col: str = "officer_id"
    ) -> Any:
        """
        Applies RBACScope constraints directly to a PostgREST query before execution.
        Enforces fail-closed isolation: unassigned or empty scopes return zero records.
        """
        if not scope:
            return query.eq(branch_col, "00000000-0000-0000-0000-000000000000")

        if scope.scope_level == "OFFICER":
            if scope.user_id:
                query = query.eq(officer_col, scope.user_id)
            else:
                query = query.eq(officer_col, "00000000-0000-0000-0000-000000000000")
        elif scope.scope_level == "BRANCH":
            if scope.branch_id:
                query = query.eq(branch_col, scope.branch_id)
            else:
                query = query.eq(branch_col, "00000000-0000-0000-0000-000000000000")
        elif scope.scope_level == "REGION":
            if scope.assigned_branch_ids:
                query = query.in_(branch_col, scope.assigned_branch_ids)
            else:
                # Fail-closed: Area Manager with zero assigned branches sees zero records
                query = query.eq(branch_col, "00000000-0000-0000-0000-000000000000")

        return query

    @classmethod
    def filter_dataframe(
        cls,
        df: pd.DataFrame,
        scope: RBACScope,
        branch_col: str = "branch",
        officer_col: str = "officer",
        selected_branch: Optional[str] = None,
        selected_officer: Optional[str] = None
    ) -> pd.DataFrame:
        """
        Filter a pandas DataFrame in memory based on RBACScope and active toolbar selections.
        Enforces fail-closed isolation: unassigned scopes return an empty DataFrame.
        """
        if df.empty:
            return df

        if not scope:
            return df.iloc[0:0]

        cols = [c.lower() for c in df.columns]
        b_col_matched = next((c for c in df.columns if c.lower() in [branch_col.lower(), "branch", "branch_name"]), None)
        o_col_matched = next((c for c in df.columns if c.lower() in [officer_col.lower(), "officer", "officer_name", "credit_officer"]), None)

        filtered = df.copy()

        # 1. Scope Level Constraints (Fail-closed)
        if scope.scope_level == "OFFICER":
            if o_col_matched and scope.username:
                filtered = filtered[filtered[o_col_matched].astype(str).str.lower() == scope.username.lower()]
            else:
                return df.iloc[0:0]
        elif scope.scope_level == "BRANCH":
            if b_col_matched and scope.branch_name:
                filtered = filtered[filtered[b_col_matched].astype(str).str.lower() == scope.branch_name.lower()]
            else:
                return df.iloc[0:0]
        elif scope.scope_level == "REGION":
            if b_col_matched and scope.assigned_branch_names:
                assigned_lower = [b.lower() for b in scope.assigned_branch_names]
                filtered = filtered[filtered[b_col_matched].astype(str).str.lower().isin(assigned_lower)]
            else:
                return df.iloc[0:0]

        # 2. Dynamic Toolbar Selection Filters (BM, AM, Admin)
        if selected_branch and selected_branch != "All" and b_col_matched:
            filtered = filtered[filtered[b_col_matched].astype(str).str.lower() == selected_branch.lower()]

        if selected_officer and selected_officer != "All" and o_col_matched:
            filtered = filtered[filtered[o_col_matched].astype(str).str.lower() == selected_officer.lower()]

        return filtered
