-- =============================================================================
-- ICARE Phase 26: Admin Dashboard Governance, Bonus Targets & Tamper-Proof B/F Cutovers
-- Analysis ID: BIA-ADMIN-ALL-002 (Rev 2)
-- =============================================================================

-- 1. Seed Configurable Monthly Disbursement Bonus Targets in public.settings
INSERT INTO public.settings (key, value, description)
VALUES
    ('monthly_disbursement_target_co', '5000000', 'Monthly disbursement target per Credit Officer for bonus eligibility (NGN)'),
    ('monthly_disbursement_target_branch', '20000000', 'Monthly disbursement target per Branch for Branch Manager bonus eligibility (NGN)')
ON CONFLICT (key) DO NOTHING;

-- 2. Add Versioned Double-Entry Posting Rules for AM/Admin B/F Cutover Seeding
INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
SELECT 'OpeningVaultCashBF', '1000', '3100', 1, '2026-01-01', TRUE
WHERE NOT EXISTS (
    SELECT 1 FROM public.posting_rules WHERE event_type = 'OpeningVaultCashBF' AND version = 1
);

INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
SELECT 'OpeningVaultCashBF_Reversed', '3100', '1000', 1, '2026-01-01', TRUE
WHERE NOT EXISTS (
    SELECT 1 FROM public.posting_rules WHERE event_type = 'OpeningVaultCashBF_Reversed' AND version = 1
);

INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
SELECT 'OpeningBankCashBF', '1050', '3100', 1, '2026-01-01', TRUE
WHERE NOT EXISTS (
    SELECT 1 FROM public.posting_rules WHERE event_type = 'OpeningBankCashBF' AND version = 1
);

INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
SELECT 'OpeningBankCashBF_Reversed', '3100', '1050', 1, '2026-01-01', TRUE
WHERE NOT EXISTS (
    SELECT 1 FROM public.posting_rules WHERE event_type = 'OpeningBankCashBF_Reversed' AND version = 1
);

-- 3. Create Audit-Sealed Branch Brought-Forward (B/F) Cutover Table
CREATE TABLE IF NOT EXISTS public.branch_bf_cutovers (
    cutover_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    branch_id UUID NOT NULL REFERENCES public.branches(branch_id) ON DELETE RESTRICT,
    cutover_date DATE NOT NULL,
    vault_cash_bf NUMERIC(18, 2) NOT NULL DEFAULT 0.0,
    bank_cash_bf NUMERIC(18, 2) NOT NULL DEFAULT 0.0,
    overdue_bf NUMERIC(18, 2) NOT NULL DEFAULT 0.0,
    co_opening_balances JSONB NOT NULL DEFAULT '[]'::jsonb,
    reconciliation_snapshot JSONB NOT NULL DEFAULT '{}'::jsonb,
    vault_transaction_id UUID NULL REFERENCES public.financial_transactions(transaction_id) ON DELETE SET NULL,
    bank_transaction_id UUID NULL REFERENCES public.financial_transactions(transaction_id) ON DELETE SET NULL,
    status TEXT NOT NULL DEFAULT 'AM_SEALED' CHECK (status IN ('AM_SEALED', 'ADMIN_LOCKED', 'REVERSED')),
    notes TEXT NULL,
    sealed_by UUID NULL,
    sealed_by_name TEXT NULL,
    sealed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    locked_by UUID NULL,
    locked_by_name TEXT NULL,
    locked_at TIMESTAMPTZ NULL,
    reversed_by UUID NULL,
    reversed_by_name TEXT NULL,
    reversed_at TIMESTAMPTZ NULL,
    reversal_reason TEXT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_branch_bf_cutovers_active
    ON public.branch_bf_cutovers(branch_id, cutover_date)
    WHERE status <> 'REVERSED';

CREATE INDEX IF NOT EXISTS idx_branch_bf_cutovers_branch_date
    ON public.branch_bf_cutovers(branch_id, cutover_date DESC);
