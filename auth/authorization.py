from functools import wraps
try:
    import streamlit as st
except ImportError:
    st = None
from auth.session import get_current_user
from config.roles import *

# ---------------------------------------------------------------------------
# Centralized Permission Matrix
# ---------------------------------------------------------------------------
PERMISSIONS = {
    ROLE_SUPER_ADMIN: {"all"},
    "Super Admin": {"all"},
    ROLE_ADMIN: {"all"},
    "Admin": {"all"},
    ROLE_AREA_MANAGER: {
        "branch.view", "branch.performance",
        "loan.approve", "loan.view",
        "collections.view", "par.view",
        "savings.view", "cashbook.view",
        "officer.view", "report.view", "audit.view",
    },
    "AM": {
        "branch.view", "branch.performance",
        "loan.approve", "loan.view",
        "collections.view", "par.view",
        "savings.view", "cashbook.view",
        "officer.view", "report.view", "audit.view",
    },
    ROLE_BRANCH_MANAGER: {
        "client.view",
        "loan.view", "loan.approve", "loan.disburse",
        "savings.view", "savings.withdraw_approve",
        "cashbook.view", "cashbook.manage",
        "user.reset_password",
        "client.assign",
        "report.view", "collections.view", "par.view", "officer.view",
    },
    "BM": {
        "client.view",
        "loan.view", "loan.approve", "loan.disburse",
        "savings.view", "savings.withdraw_approve",
        "cashbook.view", "cashbook.manage",
        "user.reset_password",
        "client.assign",
        "report.view", "collections.view", "par.view", "officer.view",
    },
    ROLE_CREDIT_OFFICER: {
        "client.register", "client.view", "client.search",
        "loan.view", "loan.apply",
        "repayment.record",
        "savings.record", "savings.withdraw_apply",
        "collections.view", "collections.edit", "report.view",
    },
    "CO": {
        "client.register", "client.view", "client.search",
        "loan.view", "loan.apply",
        "repayment.record",
        "savings.record", "savings.withdraw_apply",
        "collections.view", "collections.edit", "report.view",
    },
    "Officer": {
        "client.register", "client.view", "client.search",
        "loan.view", "loan.apply",
        "repayment.record",
        "savings.record", "savings.withdraw_apply",
        "collections.view", "collections.edit", "report.view",
    },
    ROLE_ACCOUNT_MANAGER: {
        "branch.view", "branch.performance",
        "cashbook.view", "cashbook.edit",
        "report.view", "audit.view",
    },
    "Accountant": {
        "branch.view", "branch.performance",
        "cashbook.view", "cashbook.edit",
        "report.view", "audit.view",
    },
    ROLE_PROCUREMENT_OFFICER: {
        "asset.view", "asset.manage", "asset.price_edit",
        "asset.transfer", "asset.report", "branch.view",
    },
    "Procurement Officer": {
        "asset.view", "asset.manage", "asset.price_edit",
        "asset.transfer", "asset.report", "branch.view",
    },
    "Asset Manager": {
        "asset.view", "asset.manage", "asset.price_edit",
        "asset.transfer", "asset.report", "branch.view",
    },
    ROLE_DIRECTOR: {
        "branch.view", "branch.performance",
        "loan.view", "collections.view", "par.view",
        "savings.view", "cashbook.view", "officer.view",
        "report.view", "audit.view", "asset.view",
    },
    "Director": {
        "branch.view", "branch.performance",
        "loan.view", "collections.view", "par.view",
        "savings.view", "cashbook.view", "officer.view",
        "report.view", "audit.view", "asset.view",
    },
    ROLE_AUDITOR: {
        "branch.view", "branch.performance",
        "loan.view", "collections.view", "par.view",
        "savings.view", "cashbook.view", "officer.view",
        "report.view", "audit.view", "asset.view",
    },
    "Auditor": {
        "branch.view", "branch.performance",
        "loan.view", "collections.view", "par.view",
        "savings.view", "cashbook.view", "officer.view",
        "report.view", "audit.view", "asset.view",
    },
    ROLE_HR: {
        "user.view", "user.create", "user.activate", "user.deactivate",
        "user.reset_password", "user.edit", "branch.view", "audit.workforce",
    },
    "HR": {
        "user.view", "user.create", "user.activate", "user.deactivate",
        "user.reset_password", "user.edit", "branch.view", "audit.workforce",
    },
}

# ---------------------------------------------------------------------------
# Permission helpers
# ---------------------------------------------------------------------------

def has_permission(user, permission: str) -> bool:
    """Return True if *user* holds *permission* (or the wildcard 'all')."""
    user_perms = PERMISSIONS.get(user.role, set())
    return "all" in user_perms or permission in user_perms


# ---------------------------------------------------------------------------
# Decorators (kept from original)
# ---------------------------------------------------------------------------

def require_role(*roles):
    """Decorator to restrict access by role."""
    def decorator(func):
        @wraps(func)
        def wrapper(*args, **kwargs):
            user = get_current_user()
            if not user or user.role not in roles:
                if st:
                    st.error("You do not have permission to access this resource.")
                    st.stop()
                raise PermissionError("You do not have permission to access this resource.")
            return func(*args, **kwargs)
        return wrapper
    return decorator


def require_permission(permission: str):
    """Decorator to restrict access by specific permission."""
    def decorator(func):
        @wraps(func)
        def wrapper(*args, **kwargs):
            user = get_current_user()
            if not user:
                if st:
                    st.error("Authentication required.")
                    st.stop()
                raise PermissionError("Authentication required.")

            user_perms = PERMISSIONS.get(user.role, set())
            if "all" not in user_perms and permission not in user_perms:
                if st:
                    st.error("You do not have permission to perform this action.")
                    st.stop()
                raise PermissionError("You do not have permission to perform this action.")

            return func(*args, **kwargs)
        return wrapper
    return decorator


# ---------------------------------------------------------------------------
# Dashboard widget access
# ---------------------------------------------------------------------------

DASHBOARD_WIDGETS = {
    "assigned_clients":       {"client.view"},
    "todays_collections":     {"collections.view"},
    "pending_loans":          {"loan.view"},
    "active_loans":           {"loan.view"},
    "branch_kpis":            {"branch.view"},
    "cash_position":          {"cashbook.view"},
    "par_ranking":            {"par.view"},
    "officer_performance":    {"officer.view"},
    "multi_branch_perf":      {"branch.performance"},
    "branch_comparison":      {"branch.performance"},
    "collection_efficiency":  {"collections.view"},
    "loan_portfolio":         {"loan.view"},
    "system_wide":            {"all"},
    "user_management_widget": {"all"},
    "audit_logs_widget":      {"all"},
    "financial_summary":      {"all"},
}


def can_render_widget(user, widget_name: str) -> bool:
    """Return True if *user* may see the given dashboard widget."""
    required = DASHBOARD_WIDGETS.get(widget_name)
    if required is None:
        return False
    user_perms = PERMISSIONS.get(user.role, set())
    if "all" in user_perms:
        return True
    return bool(required & user_perms)


# ---------------------------------------------------------------------------
# Navigation permissions
# ---------------------------------------------------------------------------

NAV_PERMISSIONS = {
    "Dashboard":          set(),          # all roles see dashboard
    "Audit Center":       set(),          # Visible to all roles
    "Loan Origination":   {"loan.apply", "loan.view"},
    "Collections":        {"collections.view"},
    "Portfolio":          {"loan.view"},
    "Master Cashbook":    {"cashbook.view"},
    "Audit Ledger":       set(),          # Visible to all roles (alias to Audit Center)
    "Reports & Export":   {"report.view"},
    "User Management":    {"all", "user.activate"},
    "CO Cashbook":        {"collections.view"},
}


def get_nav_options(user=None) -> list:
    """Return the list of page names the *user* is allowed to navigate to."""
    from services.rbac_scope_service import RBACScopeService
    role = getattr(user, 'role', None) if user else (user if isinstance(user, str) else None)
    return RBACScopeService.get_permitted_menu_items(role)

