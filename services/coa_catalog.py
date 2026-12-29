"""
services/coa_catalog.py
Canonical Backend Chart of Accounts & Annex-1 Classification Registry.
Governance: BIA-PHASE27-LEDGER-SOT (SOT-001..004, BR-ACCT-001..005, BR-CASH-001..005).

Note: GL account codes live strictly in backend services and database layers.
All `label` fields returned to Flutter UI APIs use clean corporate banking terminology
with zero raw GL codes and zero emojis (GEMINI.md Rules 10 & 12).
"""
from typing import Any, Dict, FrozenSet, List, Optional, Tuple


# --- BANK ACCOUNTS ---
BANK_ACCOUNT_CODES: Tuple[str, ...] = ("1050", "1051", "1052")
BANK1_CODES: Tuple[str, ...] = ("1050", "1051")
BANK2_CODES: Tuple[str, ...] = ("1052",)

BANK_ACCOUNT_OPTIONS: List[Dict[str, str]] = [
    {"code": "1051", "label": "Primary Commercial Bank", "short_label": "Bank 1"},
    {"code": "1052", "label": "Secondary Commercial Bank", "short_label": "Bank 2"},
]

BANK_ACCOUNT_LABELS: Dict[str, str] = {
    "1050": "Primary Commercial Bank",
    "1051": "Primary Commercial Bank",
    "1052": "Secondary Commercial Bank",
}


# --- INTER-ENTITY FUND ACCOUNTS (Section D) ---
FUND_ACCOUNTS: Dict[str, str] = {
    "HO_MAIN": "3100",
    "HO_ASSET": "3110",
    "BRANCH_OFFICE": "3120",
    "OTHER_AREA": "3130",
    "INTERNAL": "3140",
}
FUND_ACCOUNT_CODES: Tuple[str, ...] = ("3100", "3110", "3120", "3130", "3140")


# --- LOAN RECEIVABLES ---
PERFORMING_LOAN_ACCOUNT = "1200"
OVERDUE_LOAN_ACCOUNT = "1210"
LOAN_RECEIVABLE_CODES: Tuple[str, ...] = ("1200", "1210")


# --- DEPOSIT & RESERVE LIABILITIES (Section C) ---
DEPOSIT_LIABILITY_CODES: Tuple[str, ...] = ("2000", "2010", "2020")
LAPS_LIABILITY_CODE = "2030"
CONTINGENCY_RESERVE_CODE = "2040"
STAFF_WARRANTY_CODES: Tuple[str, ...] = ("2050", "2051", "2052")


# --- EQUITY ---
RETAINED_EARNINGS_CODE = "3900"
CUTOVER_EQUITY_CODE = "3910"


# --- MARKUP / SALES PROFIT SUB-ACCOUNTS ---
MARKUP_DAILY_CODE = "3011"
MARKUP_WEEKLY_11_CODE = "3012"
MARKUP_WEEKLY_20_CODE = "3013"
MARKUP_MONTHLY_CODE = "3014"
MARKUP_ACCOUNT_CODES: Tuple[str, ...] = ("3011", "3012", "3013", "3014")
BANK_INTEREST_CODE = "3020"
BANK_CHARGES_CODE = "4010"
CASH_AND_CARRY_CODE = "3200"
ASSET_INVENTORY_CODE = "1300"


# --- ANNEX-1 PAYMENT ITEMS (PA1-PA5, PB1-PB11, PC1-PC2, PD1-PD4) ---
ANNEX1_PAYMENT_ITEMS: List[Dict[str, Any]] = [
    # PA: Personnel Gross Salary
    {"annex_code": "PA1", "group_code": "PA", "group_name": "Personnel Gross Salary", "label": "Head Office Personnel Salary", "account_code": "4101", "channels": ("BANK",)},
    {"annex_code": "PA2", "group_code": "PA", "group_name": "Personnel Gross Salary", "label": "Branch Manager Salary", "account_code": "4102", "channels": ("BANK",)},
    {"annex_code": "PA3", "group_code": "PA", "group_name": "Personnel Gross Salary", "label": "Credit Officer Salary", "account_code": "4103", "channels": ("BANK",)},
    {"annex_code": "PA4", "group_code": "PA", "group_name": "Personnel Gross Salary", "label": "Leave Bonus", "account_code": "4104", "channels": ("BANK",)},
    {"annex_code": "PA5", "group_code": "PA", "group_name": "Personnel Gross Salary", "label": "Staff Pension", "account_code": "4105", "channels": ("BANK",)},

    # PB: Office Expenses
    {"annex_code": "PB1", "group_code": "PB", "group_name": "Office Expenses", "label": "Office Rent", "account_code": "4201", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB2", "group_code": "PB", "group_name": "Office Expenses", "label": "Electricity, Gas & Water", "account_code": "4202", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB3", "group_code": "PB", "group_name": "Office Expenses", "label": "Stationery & Office Management", "account_code": "4203", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB4", "group_code": "PB", "group_name": "Office Expenses", "label": "Entertainment & Refreshment", "account_code": "4204", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB5", "group_code": "PB", "group_name": "Office Expenses", "label": "Community Security", "account_code": "4205", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB6", "group_code": "PB", "group_name": "Office Expenses", "label": "Telephone & Postage", "account_code": "4206", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB7", "group_code": "PB", "group_name": "Office Expenses", "label": "Repair Costs (Office)", "account_code": "4207", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB8", "group_code": "PB", "group_name": "Office Expenses", "label": "Repair Costs (Goods)", "account_code": "4208", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB9", "group_code": "PB", "group_name": "Office Expenses", "label": "Furniture & Signboard", "account_code": "4209", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB10", "group_code": "PB", "group_name": "Office Expenses", "label": "Medical Expenses", "account_code": "4210", "channels": ("VAULT", "BANK")},
    {"annex_code": "PB11", "group_code": "PB", "group_name": "Office Expenses", "label": "Service Staff", "account_code": "4211", "channels": ("VAULT", "BANK")},

    # PC: Transport
    {"annex_code": "PC1", "group_code": "PC", "group_name": "Transport", "label": "Field Transport", "account_code": "4301", "channels": ("VAULT", "BANK")},
    {"annex_code": "PC2", "group_code": "PC", "group_name": "Transport", "label": "Travel Expenses", "account_code": "4302", "channels": ("VAULT", "BANK")},

    # PD: Miscellaneous
    {"annex_code": "PD1", "group_code": "PD", "group_name": "Miscellaneous", "label": "Trainee Allowance", "account_code": "4401", "channels": ("VAULT", "BANK")},
    {"annex_code": "PD2", "group_code": "PD", "group_name": "Miscellaneous", "label": "Training Expenses", "account_code": "4402", "channels": ("VAULT", "BANK")},
    {"annex_code": "PD3", "group_code": "PD", "group_name": "Miscellaneous", "label": "Charity", "account_code": "4403", "channels": ("VAULT", "BANK")},
    {"annex_code": "PD4", "group_code": "PD", "group_name": "Miscellaneous", "label": "Contingency Remittance", "account_code": "4404", "channels": ("BANK",)},
]

# --- ANNEX-1 RECEIPT ITEMS (RA1-RA2, RB1-RB2, RC1-RC3, RD1-RD4) ---
ANNEX1_RECEIPT_ITEMS: List[Dict[str, Any]] = [
    # RA: Staff Warranty Deposit (Liability)
    {"annex_code": "RA1", "group_code": "RA", "group_name": "Staff Warranty Deposit", "label": "Staff Warranty Deposit (Primary)", "account_code": "2051"},
    {"annex_code": "RA2", "group_code": "RA", "group_name": "Staff Warranty Deposit", "label": "Staff Warranty Deposit (Secondary)", "account_code": "2052"},

    # RB: Sale Proceeds of Publications
    {"annex_code": "RB1", "group_code": "RB", "group_name": "Sale Proceeds of Publications", "label": "Publications (Primary)", "account_code": "3031"},
    {"annex_code": "RB2", "group_code": "RB", "group_name": "Sale Proceeds of Publications", "label": "Publications (Secondary)", "account_code": "3032"},

    # RC: Miscellaneous Income
    {"annex_code": "RC1", "group_code": "RC", "group_name": "Miscellaneous Income", "label": "Sales of Passbooks", "account_code": "3041"},
    {"annex_code": "RC2", "group_code": "RC", "group_name": "Miscellaneous Income", "label": "Sales of Old Goods and Scraps", "account_code": "3042"},
    {"annex_code": "RC3", "group_code": "RC", "group_name": "Miscellaneous Income", "label": "Application Fees", "account_code": "3043"},

    # RD: Other Income
    {"annex_code": "RD1", "group_code": "RD", "group_name": "Other Income", "label": "Damages and Fine", "account_code": "3051"},
    {"annex_code": "RD2", "group_code": "RD", "group_name": "Other Income", "label": "Round-Up Bonus", "account_code": "3052"},
    {"annex_code": "RD3", "group_code": "RD", "group_name": "Other Income", "label": "Premium", "account_code": "3053"},
    {"annex_code": "RD4", "group_code": "RD", "group_name": "Other Income", "label": "Contingency", "account_code": "3054"},
]

PAYMENT_ITEM_BY_CODE: Dict[str, Dict[str, Any]] = {i["account_code"]: i for i in ANNEX1_PAYMENT_ITEMS}
RECEIPT_ITEM_BY_CODE: Dict[str, Dict[str, Any]] = {i["account_code"]: i for i in ANNEX1_RECEIPT_ITEMS}
PAYMENT_ITEM_BY_ANNEX: Dict[str, Dict[str, Any]] = {i["annex_code"]: i for i in ANNEX1_PAYMENT_ITEMS}
RECEIPT_ITEM_BY_ANNEX: Dict[str, Dict[str, Any]] = {i["annex_code"]: i for i in ANNEX1_RECEIPT_ITEMS}

# Cashbook column rollup families (matching paper Cash Book totals)
# Staff Salaries column = PA1-PA5 + PD2 (Training Expenses) + legacy 4100
CASHBOOK_SALARY_ACCOUNTS: FrozenSet[str] = frozenset({"4100", "4101", "4102", "4103", "4104", "4105", "4402"})
# Office Expenses column = PB1-PB11 + PC1-PC2 + PD1/PD3/PD4 + legacy 4000
CASHBOOK_OFFICE_EXPENSE_ACCOUNTS: FrozenSet[str] = frozenset({
    "4000",
    "4201", "4202", "4203", "4204", "4205", "4206", "4207", "4208", "4209", "4210", "4211",
    "4301", "4302",
    "4401", "4403", "4404",
})
ALL_SALARY_SUB_ACCOUNTS: FrozenSet[str] = frozenset({"4100", "4101", "4102", "4103", "4104", "4105"})
ALL_EXPENSE_SUB_ACCOUNTS: FrozenSet[str] = CASHBOOK_OFFICE_EXPENSE_ACCOUNTS | frozenset({"4402"})
ALL_REVENUE_CODES: FrozenSet[str] = frozenset({
    "3000", "3011", "3012", "3013", "3014", "3020",
    "3031", "3032", "3041", "3042", "3043",
    "3051", "3052", "3053", "3054", "3200",
})
ALL_EXPENSE_CODES: FrozenSet[str] = frozenset({
    "4000", "4010", "4100",
    "4101", "4102", "4103", "4104", "4105",
    "4201", "4202", "4203", "4204", "4205", "4206", "4207", "4208", "4209", "4210", "4211",
    "4301", "4302", "4401", "4402", "4403", "4404",
})

SUB_ACCOUNT_LABELS: Dict[str, str] = {
    **{i["account_code"]: i["label"] for i in ANNEX1_PAYMENT_ITEMS},
    **{i["account_code"]: i["label"] for i in ANNEX1_RECEIPT_ITEMS},
    "4000": "General Office Expense",
    "4010": "Bank Charges",
    "4100": "General Staff Salary",
    "3000": "General Fee Income",
    "3011": "Daily Financing Profit",
    "3012": "Weekly Financing Profit (11%)",
    "3013": "Weekly Financing Profit (20%)",
    "3014": "Monthly Financing Profit",
    "3020": "Bank Interest Income",
    "3100": "Head Office (Main)",
    "3110": "Head Office (Asset)",
    "3120": "Branch Office",
    "3130": "Other Area",
    "3140": "Internal Fund",
    "2040": "Contingency Reserve",
    "3200": "Cash and Carry Sales",
}


def normalize_bank_account_code(bank_account_code: Optional[str]) -> str:
    """Normalizes optional bank slot code into a valid Bank GL code (default '1050')."""
    code = str(bank_account_code or "").strip()
    if not code:
        return "1050"
    if code in BANK_ACCOUNT_CODES:
        return code
    if code.upper() in ("BANK1", "BANK_1", "PRIMARY"):
        return "1051"
    if code.upper() in ("BANK2", "BANK_2", "SECONDARY"):
        return "1052"
    raise ValueError("Invalid commercial bank account selection.")


def get_bank_account_label(bank_account_code: Optional[str]) -> str:
    code = str(bank_account_code or "1050").strip()
    return BANK_ACCOUNT_LABELS.get(code, "Primary Commercial Bank")


def get_sub_account_label(account_code: Optional[str]) -> Optional[str]:
    if not account_code:
        return None
    return SUB_ACCOUNT_LABELS.get(str(account_code).strip())


def validate_sub_account_for_category(category: str, sub_account_code: Optional[str]) -> Optional[str]:
    """
    Validates an optional Annex-1 sub_account_code against the treasury category.
    Accepts either GL account code (e.g. '4301') or Annex-1 code (e.g. 'PC1') and returns
    the canonical GL account_code (or None if omitted).
    """
    raw = str(sub_account_code or "").strip()
    if not raw:
        return None
    if raw.upper() in PAYMENT_ITEM_BY_ANNEX:
        raw = PAYMENT_ITEM_BY_ANNEX[raw.upper()]["account_code"]
    elif raw.upper() in RECEIPT_ITEM_BY_ANNEX:
        raw = RECEIPT_ITEM_BY_ANNEX[raw.upper()]["account_code"]

    cat_u = str(category or "").strip().upper()
    if cat_u in ("SALARY", "STAFF_SALARY"):
        if raw not in ALL_SALARY_SUB_ACCOUNTS:
            raise ValueError("Selected category does not belong to Staff Salaries.")
        return raw
    if cat_u in ("OFFICE_EXPENSE", "BANK_OFFICE_EXPENSE", "OTHER_BANK_WITHDRAWAL", "VAULT_ADJUSTMENT"):
        if raw not in ALL_EXPENSE_SUB_ACCOUNTS:
            raise ValueError("Selected category does not belong to Office, Transport, or Miscellaneous Expenses.")
        if cat_u == "OFFICE_EXPENSE":
            item_meta = PAYMENT_ITEM_BY_CODE.get(raw)
            if item_meta and "VAULT" not in item_meta.get("channels", ()):
                raise ValueError(f"{item_meta['label']} must be paid via Bank Transfer, not physical Vault Cash.")
        return raw
    if cat_u == "SUNDRY_RECEIPT":
        if raw not in RECEIPT_ITEM_BY_CODE:
            raise ValueError("Selected category does not belong to Sundry Receipts.")
        return raw
    return raw if raw in SUB_ACCOUNT_LABELS else None


def resolve_markup_sub_account(product_type: str = "", cycle: str = "", rate: float = 0.0, duration: int = 0) -> str:
    """Deterministically maps Finance loan origination markup to 3011-3014."""
    p = str(product_type or "").lower()
    c = str(cycle or "").lower()
    if "month" in p or "3m" in p or "6m" in p or c == "monthly":
        return MARKUP_MONTHLY_CODE
    if "daily" in p or "60" in p or "120" in p or c == "daily" or duration in (60, 120):
        return MARKUP_DAILY_CODE
    is_20 = (rate >= 0.16) or ("20" in p) or ("24w" in p) or ("24" in p) or duration == 24
    return MARKUP_WEEKLY_20_CODE if is_20 else MARKUP_WEEKLY_11_CODE


def resolve_fee_sub_account(fee_type_or_hint: str, product_type: str = "", rate: float = 0.0) -> Optional[str]:
    """Maps a fee classification string to its granular Revenue/Liability GL code."""
    s = str(fee_type_or_hint or "").strip().lower()
    if not s:
        return None
    if "passbook" in s or "pass_book" in s or "pass book" in s:
        return "3041"
    if "scrap" in s or "old goods" in s:
        return "3042"
    if "damage" in s or "fine" in s or "penalty" in s:
        return "3051"
    if "processing" in s or "application" in s or "app_fee" in s or "app fee" in s or "credit_form" in s or "credit form" in s:
        return "3043"
    if "bonus" in s:
        return "3052"
    if "premium" in s:
        return "3053"
    if "contingency" in s:
        return CONTINGENCY_RESERVE_CODE
    if "markup" in s or "11%" in s or "20%" in s:
        return resolve_markup_sub_account(product_type=f"{product_type} {s}", rate=(0.20 if "20" in s else rate))
    return None


def list_expense_categories_for_ui() -> Dict[str, Any]:
    """
    Returns grouped Annex-1 categories and bank account slots for Flutter cashbook/treasury forms.
    Exposes clean corporate banking labels ONLY (zero raw GL codes in label text).
    """
    groups: Dict[str, Dict[str, Any]] = {}
    for item in ANNEX1_PAYMENT_ITEMS:
        g_code = item["group_code"]
        if g_code not in groups:
            groups[g_code] = {
                "group_code": g_code,
                "group_name": item["group_name"],
                "items": [],
            }
        groups[g_code]["items"].append({
            "annex_code": item["annex_code"],
            "code": item["account_code"],
            "label": item["label"],
            "channels": list(item["channels"]),
        })

    return {
        "expense_groups": list(groups.values()),
        "bank_accounts": BANK_ACCOUNT_OPTIONS,
        "funding_sources": [
            {"code": "HO_TRANSFER_IN", "label": "Head Office (Main)"},
            {"code": "ASSET_PROGRAM_IN", "label": "Head Office (Asset)"},
            {"code": "INTER_BRANCH_IN", "label": "Branch Office"},
            {"code": "INTER_AREA_IN", "label": "Other Area"},
            {"code": "INTERNAL_FUND_IN", "label": "Internal Fund"},
        ],
        "withdrawal_categories": [
            {"code": "STAFF_SALARY", "label": "Staff Salaries"},
            {"code": "BANK_OFFICE_EXPENSE", "label": "Branch Office Expense"},
            {"code": "HO_TRANSFER_OUT", "label": "Transfer to Head Office (Main)"},
            {"code": "ASSET_PROGRAM", "label": "Remittance to Head Office (Asset)"},
            {"code": "INTER_BRANCH_OUT", "label": "Transfer to Branch Office"},
            {"code": "INTER_AREA_OUT", "label": "Transfer to Other Area"},
            {"code": "INTERNAL_FUND_OUT", "label": "Transfer to Internal Fund"},
            {"code": "CONTINGENCY_REMITTANCE", "label": "Monthly Contingency Remittance to Head Office"},
            {"code": "OTHER_BANK_WITHDRAWAL", "label": "Other Approved Bank Outflow"},
        ],
    }
