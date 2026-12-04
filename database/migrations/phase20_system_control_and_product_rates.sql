-- =============================================================================
-- PHASE 20: SYSTEM CONTROL HUB & DB-DRIVEN LOAN PRODUCT PARAMETERS
-- =============================================================================
-- Enables Super Admin & Admin configurable loan products (Markup % +
-- Contingency % separation, category, one-time support, gap rounding rules)
-- without hardcoded heuristics in LoanProductEngine or Flutter UI.
-- =============================================================================

ALTER TABLE public.loan_products
    ADD COLUMN IF NOT EXISTS product_category TEXT NOT NULL DEFAULT 'Finance',
    ADD COLUMN IF NOT EXISTS markup_rate NUMERIC NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS contingency_rate NUMERIC NOT NULL DEFAULT 1.0,
    ADD COLUMN IF NOT EXISTS force_gap_multiple INTEGER NOT NULL DEFAULT 0,
    ADD COLUMN IF NOT EXISTS is_one_time BOOLEAN NOT NULL DEFAULT FALSE;

-- Expand product_category check safely
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'loan_products_product_category_check'
    ) THEN
        ALTER TABLE public.loan_products
            ADD CONSTRAINT loan_products_product_category_check
            CHECK (product_category IN ('Finance', 'Asset'));
    END IF;
END $$;

-- Expand repayment_cycle check safely to permit One-Time products alongside Daily/Weekly/Monthly
ALTER TABLE public.loan_products DROP CONSTRAINT IF EXISTS loan_products_repayment_cycle_check;
ALTER TABLE public.loan_products
    ADD CONSTRAINT loan_products_repayment_cycle_check
    CHECK (repayment_cycle IN ('Daily', 'Weekly', 'Monthly', 'One-Time'));

-- Backfill existing products deterministically (idempotent)
UPDATE public.loan_products
SET
    product_category = CASE
        WHEN LOWER(name) LIKE '%asset%' OR LOWER(name) LIKE '%cash and carry%' OR LOWER(name) LIKE '%cash & carry%'
            THEN 'Asset'
        ELSE 'Finance'
    END,
    is_one_time = CASE
        WHEN LOWER(name) LIKE '%cash and carry%' OR LOWER(name) LIKE '%cash & carry%' OR LOWER(repayment_cycle) = 'one-time'
            THEN TRUE
        ELSE FALSE
    END,
    contingency_rate = CASE
        WHEN COALESCE(interest_rate, 0) <= 0 THEN 0.0
        WHEN COALESCE(interest_rate, 0) >= 1.0 THEN 1.0
        ELSE COALESCE(interest_rate, 0)
    END,
    markup_rate = CASE
        WHEN COALESCE(interest_rate, 0) <= 0 THEN 0.0
        WHEN COALESCE(interest_rate, 0) >= 1.0 THEN ROUND(COALESCE(interest_rate, 0) - 1.0, 4)
        ELSE 0.0
    END,
    force_gap_multiple = CASE
        WHEN NOT (LOWER(name) LIKE '%asset%' OR LOWER(name) LIKE '%cash and carry%' OR LOWER(name) LIKE '%cash & carry%')
             AND LOWER(repayment_cycle) = 'weekly'
            THEN 1000
        ELSE 0
    END;
