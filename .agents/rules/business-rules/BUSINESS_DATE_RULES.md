# Business Date & End of Day (EOD) Invariant Rules

## BR-DATE-001: Operational Business Date Authority & Daily Auto-Rollover
- **Rule ID:** BR-DATE-001
- **Name:** Operational Business Date Authority & Hybrid Auto-Rollover
- **Description:** The active operational business date automatically aligns with the live Nigeria (`Africa/Lagos`, WAT) working calendar day (`today_wat`) on every valid working day, while `branches.cashbook_defaults.business_date` records the latest persisted branch state.
- **Required Behavior:**
  - All daily operational flows (Collections, Disbursements, Withdrawals, EOD Cashbook Entries) default to `BusinessDateService.get_business_date()`, which resolves to `today_wat` so a missed prior-day EOD close never stalls subsequent working-day operations on a stale date.
  - Non-working days (Saturdays, Sundays, Nigerian public holidays, emergency closures) and days already finalized via same-day EOD Day Close remain strictly locked (`BR-DATE-002`, `BR-DATE-004`).
- **Status:** CONFIRMED
- **Implementation Location:** `services/business_date_service.py`

---

## BR-DATE-002: Closed Business Date Immutability & Entry Freeze
- **Rule ID:** BR-DATE-002
- **Name:** Closed Business Date Immutability
- **Description:** When a business date is closed via EOD Day Close (`status == 'Closed'`), all operational transactions (Repayments, Savings, Disbursements, EOD Fees, Treasury) for that date are **STRICTLY FROZEN**.
- **Required Behavior:**
  - Any attempt to post a new operational transaction to a closed date without explicit administrator backdated/late-entry approval must be rejected by service layers (`ValueError` / `BusinessRuleError`).
  - The UI must disable form submissions and display a read-only lock banner when viewing a closed business date.
- **Prohibited Behavior:**
  - Allowing Credit Officers or Branch Managers to silently add or modify records on closed business dates.
  - Modifying closing balances of closed cashbooks.
- **Status:** CONFIRMED
- **Implementation Location:** `services/business_date_service.py`, `services/repayment_service.py`, `services/savings_service.py`, `app.py`

---

## BR-DATE-003: EOD Balance Rollover & Safe Catch-Up Day Close
- **Rule ID:** BR-DATE-003
- **Name:** EOD Balance Rollover & Catch-Up Invariant
- **Description:** Executing EOD Day Close carries forward the exact closing balance of Account 1000 Vault Cash to the next working day and safely supports catch-up Day Close for missed prior working days.
- **Required Behavior:**
  - `master_cashbook(next_working_day).opening_balance = master_cashbook(closure_date).closing_balance`.
  - When no `master_cashbook` row exists yet for the next working day, Day Close initializes it with `status = 'Open'`.
  - **Non-Destructive Catch-Up Rollover**: When closing a missed prior working day (`posting_date < today_wat`), if subsequent working days already have open `master_cashbook` rows or operational transactions, Day Close must NEVER overwrite subsequent inflows/outflows with zeroed placeholders; instead, it chronologically rebuilds all subsequent open working-day cashbooks up through `today_wat` so carry-forward opening balances propagate intact, and preserves `today_wat` as the active operational business date.
  - Account 1000 vault cash reconciliation during EOD Day Close must filter ledger entries by `financial_transactions.posting_date <= closure_date` so catch-up treasury adjustments posted for a missed date are included accurately.
  - Unclosed prior working days (within the active lookback window, excluding closed, verified, area-locked, zero-activity, and non-working dates) must be surfaced to Branch Managers for Catch-Up Day Close review.
- **Status:** CONFIRMED
- **Implementation Location:** `services/business_date_service.py`, `api/routes/bm/cashbook.py`, `api/routes/bm/dashboard.py`

---

## BR-DATE-004: Emergency Branch Closure & Non-Working Day Operational Freeze
- **Rule ID:** BR-DATE-004
- **Name:** Non-Working Day & Emergency Closure Freeze
- **Description:** Saturdays, Sundays, Nigerian public holidays, and custom/emergency closures declared by Area Managers, Admins, or Branch Managers automatically suspend all field collections, savings deposits/withdrawals, loan disbursements, and cashbook modifications.
- **Required Behavior:**
  - `BusinessDateService.is_operational_open()` validates weekend status, public holidays, active `branch_closures`, and Day Close status.
  - Service layers reject any operational posting on non-working days or during emergency closures.
  - UI displays informative suspension notices and disables form submission buttons.
- **Status:** CONFIRMED
- **Implementation Location:** `services/business_date_service.py`, `services/repayment_service.py`, `services/savings_service.py`, `services/treasury_service.py`, `services/loan_service.py`, `app.py`
