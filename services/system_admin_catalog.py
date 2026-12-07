"""
services/system_admin_catalog.py
Complete read-only database inspector metadata for all 61 public base tables + 3 views,
sensitive-column scrubbing rules, and CSV formula-injection protection.
"""
from __future__ import annotations

import csv
import io
import json
from typing import Any, Dict, List

SCRUBBED_COLUMNS = {
    "password_hash",
    "mfa_secret",
    "totp_secret",
    "recovery_codes",
    "mfa_backup_codes",
    "token_hash",
    "replay_key",
    "session_token",
    "access_token",
    "refresh_token",
    "code_hash",
}


def _meta(
    label: str,
    order_col: str,
    *,
    has_branch: bool = False,
    search_cols: List[str] | None = None,
    category: str = "Core Operations",
    immutable: bool = False,
) -> Dict[str, Any]:
    return {
        "label": label,
        "order_col": order_col,
        "has_branch": has_branch,
        "search_cols": search_cols or [],
        "category": category,
        "immutable": immutable,
    }


# Authoritative whitelist of all 61 public base tables + 3 public views (read-only explorer).
FULL_INSPECTABLE_TABLES: Dict[str, Dict[str, Any]] = {
    # Core Portfolio & Members
    "clients": _meta("Members Directory", "created_at", has_branch=True, search_cols=["client_code", "name", "phone", "status"], category="Core Portfolio"),
    "client_memberships": _meta("Client Memberships", "created_at", has_branch=True, category="Core Portfolio"),
    "groups": _meta("Credit Groups", "created_at", has_branch=True, search_cols=["name", "group_number", "meeting_day"], category="Core Portfolio"),
    "loans": _meta("Loans", "created_at", has_branch=True, search_cols=["status", "product_category"], category="Core Portfolio"),
    "loan_schedule": _meta("Loan Schedules", "due_date", search_cols=["status"], category="Core Portfolio"),
    "collection_performance": _meta("Collection Performance", "created_at", search_cols=["status", "remarks"], category="Core Portfolio"),
    "repayments": _meta("Loan Repayments (Immutable)", "created_at", has_branch=True, search_cols=["note", "payment_status", "transaction_type"], category="Core Portfolio", immutable=True),
    "guarantors": _meta("Guarantors", "created_at", search_cols=["name", "phone", "id_number"], category="Core Portfolio"),
    "loan_guarantors": _meta("Loan-Guarantor Links", "created_at", search_cols=["relationship"], category="Core Portfolio"),
    "asset_catalog_items": _meta("Asset Catalog SKUs", "created_at", search_cols=["sku_code", "item_name", "category", "supplier_name"], category="Core Portfolio"),
    "branch_asset_inventory": _meta("Branch Asset Inventory", "updated_at", has_branch=True, search_cols=["branch_item_alias"], category="Core Portfolio"),
    "asset_stock_movements": _meta("Asset Stock Movements (Immutable)", "created_at", has_branch=True, search_cols=["movement_type", "reference_code", "remarks", "performed_by"], category="Core Portfolio", immutable=True),

    # Savings & Fees
    "fees": _meta("Fees Ledger (Immutable)", "created_at", has_branch=True, search_cols=["fee_type", "reference", "remarks"], category="Savings & Fees", immutable=True),
    "individual_savings": _meta("Individual Savings (Immutable)", "created_at", has_branch=True, search_cols=["reference", "remarks"], category="Savings & Fees", immutable=True),
    "group_savings": _meta("Group Savings (Immutable)", "created_at", has_branch=True, search_cols=["reference", "remarks"], category="Savings & Fees", immutable=True),
    "internal_savings": _meta("Misc Savings Pool (Immutable)", "created_at", has_branch=True, search_cols=["reference", "remarks"], category="Savings & Fees", immutable=True),
    "laps_savings": _meta("LAPS Protection Reserve (Immutable)", "created_at", has_branch=True, search_cols=["reference", "remarks"], category="Savings & Fees", immutable=True),
    "loan_overdue_recovery_records": _meta("Overdue Recovery Records (Immutable)", "created_at", has_branch=True, search_cols=["recovery_type", "notes"], category="Savings & Fees", immutable=True),
    "loan_payoff_excess_records": _meta("Payoff & Excess Records (Immutable)", "created_at", has_branch=True, search_cols=["record_type", "notes"], category="Savings & Fees", immutable=True),

    # Cashbooks & Treasury
    "co_cashbooks": _meta("Officer Cashbooks (Projection)", "date", has_branch=True, search_cols=["status"], category="Cashbooks & Treasury", immutable=True),
    "master_cashbook": _meta("Master Cashbooks (Projection)", "date", has_branch=True, search_cols=["status"], category="Cashbooks & Treasury", immutable=True),
    "treasury_transactions": _meta("Treasury Transactions (Immutable)", "created_at", has_branch=True, search_cols=["transaction_type", "reference", "remarks", "category"], category="Cashbooks & Treasury", immutable=True),
    "monthly_statement_reconciliations": _meta("Monthly Statement Reconciliations", "created_at", has_branch=True, category="Cashbooks & Treasury"),

    # Immutable Ledger & Audit
    "financial_transactions": _meta("Financial Transactions (Immutable)", "created_at", has_branch=True, search_cols=["reference", "narration", "status"], category="Immutable Ledger", immutable=True),
    "financial_ledger_entries": _meta("General Ledger Entries (Immutable)", "created_at", has_branch=True, search_cols=["account_code", "side"], category="Immutable Ledger", immutable=True),
    "event_store": _meta("Domain Event Store (Immutable)", "created_at", search_cols=["event_type", "aggregate_type", "status"], category="Immutable Ledger", immutable=True),
    "audit_logs": _meta("System Audit Logs (Immutable)", "created_at", search_cols=["action", "table_name", "description"], category="Immutable Ledger", immutable=True),
    "user_audit_logs": _meta("User Security Audit Logs (Immutable)", "timestamp", search_cols=["username", "action", "module", "branch"], category="Immutable Ledger", immutable=True),
    "client_status_history": _meta("Client Status History (Immutable)", "changed_at", search_cols=["reason", "trigger_type"], category="Immutable Ledger", immutable=True),
    "audit_log": _meta("Legacy Audit Log (Read-Only)", "timestamp", search_cols=["user_name", "action", "table_name"], category="Immutable Ledger", immutable=True),

    # Workflows & Approvals
    "withdrawal_requests": _meta("Withdrawal Requests", "created_at", has_branch=True, search_cols=["client_name", "savings_type", "status", "reference"], category="Workflows & Approvals"),
    "correction_requests": _meta("Correction & Reversal Requests", "created_at", has_branch=True, search_cols=["record_type", "status", "reason"], category="Workflows & Approvals"),
    "branch_treasury_requests": _meta("Branch Treasury Requests", "created_at", has_branch=True, search_cols=["request_kind", "category", "status", "reference"], category="Workflows & Approvals"),
    "client_profile_update_requests": _meta("Member Profile Update Requests", "created_at", has_branch=True, search_cols=["status"], category="Workflows & Approvals"),
    "client_transfers": _meta("Member Transfers", "created_at", search_cols=["transfer_type", "status", "reason"], category="Workflows & Approvals"),
    "area_eod_confirmations": _meta("Area EOD Confirmations", "closure_date", has_branch=True, search_cols=["area_name", "status", "confirmed_by"], category="Workflows & Approvals"),
    "branch_onboarding_sessions": _meta("Branch Onboarding Sessions", "created_at", has_branch=True, search_cols=["branch_name", "branch_code", "status"], category="Workflows & Approvals"),
    "monthly_report_submissions": _meta("Monthly Report Submissions", "created_at", has_branch=True, search_cols=["area_name", "status"], category="Workflows & Approvals"),

    # Configuration & Hierarchy
    "branches": _meta("Branches", "name", has_branch=True, search_cols=["name", "code"], category="Configuration"),
    "regions": _meta("Regions", "created_at", search_cols=["name"], category="Configuration"),
    "zones": _meta("Zones", "created_at", search_cols=["name"], category="Configuration"),
    "branch_closures": _meta("Branch Closures & Holidays", "start_date", has_branch=True, search_cols=["reason"], category="Configuration"),
    "loan_products": _meta("Loan Products", "created_at", search_cols=["name", "repayment_cycle"], category="Configuration"),
    "client_statuses": _meta("Client Lifecycle Statuses", "sort_order", search_cols=["name", "description"], category="Configuration"),
    "chart_of_accounts": _meta("Chart of Accounts", "account_code", search_cols=["account_code", "account_name", "account_type"], category="Configuration"),
    "posting_rules": _meta("Posting Rules", "created_at", search_cols=["event_type", "debit_account", "credit_account"], category="Configuration"),
    "settings": _meta("System Settings", "updated_at", search_cols=["key", "description"], category="Configuration"),
    "notifications": _meta("System Notifications", "created_at", search_cols=["type", "recipient", "status"], category="Configuration"),
    "roles": _meta("Roles", "created_at", search_cols=["name", "description"], category="Configuration"),
    "permissions": _meta("Permissions (Reference)", "created_at", search_cols=["name", "description"], category="Configuration"),
    "role_permissions": _meta("Role Permissions (Reference)", "role_id", category="Configuration"),

    # Security, Staff & Sync
    "app_users": _meta("System Users (Sanitized)", "created_at", has_branch=True, search_cols=["username", "full_name"], category="Security & Sync"),
    "user_roles": _meta("User Role Bindings", "user_id", category="Security & Sync"),
    "area_manager_assignments": _meta("Area Manager Branch Assignments", "am_id", has_branch=True, category="Security & Sync"),
    "auth_rate_limit_state": _meta("Login Lockout State", "updated_at", search_cols=["limit_key"], category="Security & Sync"),
    "login_history": _meta("Login History (Sanitized)", "login_time", search_cols=["username", "status", "ip_address"], category="Security & Sync", immutable=True),
    "idempotency_keys": _meta("Offline Sync Idempotency Keys", "created_at", has_branch=True, search_cols=["key", "scope", "status"], category="Security & Sync"),
    "event_processing": _meta("Event Processor Telemetry", "created_at", search_cols=["processor_name", "status", "error_message"], category="Security & Sync"),
    "revoked_tokens": _meta("Revoked Session Tokens (Sanitized)", "revoked_at", search_cols=["user_id"], category="Security & Sync"),
    "mfa_replay_nonces": _meta("2FA Replay Protection Nonces (Sanitized)", "consumed_at", search_cols=["user_id"], category="Security & Sync"),
    "auth_verification_tokens": _meta("Email OTP Tokens (Sanitized)", "created_at", search_cols=["purpose", "target_email", "user_id"], category="Security & Sync"),
    "user_session_revocations": _meta("User Session Revocations", "updated_at", search_cols=["user_id"], category="Security & Sync"),
    "hr_staff_profiles": _meta("HR Staff Dossiers", "updated_at", search_cols=["employee_code", "job_title", "employment_status"], category="Security & Sync"),
    "hr_branch_transfer_history": _meta("HR Branch Transfer History (Immutable)", "created_at", search_cols=["from_role", "to_role", "reason"], category="Security & Sync", immutable=True),

    # Read-Only Summary Views
    "v_active_loans_directory": _meta("Active Loans Directory View", "disbursement_date", has_branch=True, search_cols=["client_name", "client_code", "loan_status"], category="Views", immutable=True),
    "v_branch_portfolio_summary": _meta("Branch Portfolio Summary View", "branch_name", has_branch=True, search_cols=["branch_name", "branch_code"], category="Views", immutable=True),
    "v_staff_directory_by_branch": _meta("Staff Directory View", "created_at", has_branch=True, search_cols=["username", "full_name", "role_name"], category="Views", immutable=True),
}


def sanitize_csv_cell(val: Any) -> str:
    """Serializes JSON/scalar cell safely and neutralizes spreadsheet formula injection."""
    if val is None:
        return ""
    if isinstance(val, (dict, list)):
        text = json.dumps(val, ensure_ascii=False, separators=(",", ":"))
    else:
        text = str(val)
    if text and text[0] in ("=", "+", "-", "@", "\t", "\r"):
        return "'" + text
    return text


def rows_to_scrubbed_csv(rows: List[Dict[str, Any]], columns: List[str]) -> str:
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")
    writer.writerow(columns)
    for row in rows:
        writer.writerow([sanitize_csv_cell(row.get(c)) for c in columns])
    return buf.getvalue()
