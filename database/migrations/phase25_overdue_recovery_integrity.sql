-- =============================================================================
-- ICARE Phase 25: Overdue, Option A PAR%, & Permanent Recovery Integrity
-- LOCAL MIGRATION ARTIFACT ONLY — DO NOT EXECUTE WITHOUT DEPLOYMENT WINDOW.
-- Backend services operate 100% compatibly against live schema without these
-- additive performance indexes and optional workflow snapshot columns.
-- =============================================================================

-- 1. Operational Overdue Recovery Query Indexes (CO / BM / AM / Audit / Admin)
CREATE INDEX IF NOT EXISTS idx_overdue_rec_branch_date
    ON public.loan_overdue_recovery_records(branch_id, recovery_date DESC);

CREATE INDEX IF NOT EXISTS idx_overdue_rec_officer_date
    ON public.loan_overdue_recovery_records(officer_id, recovery_date DESC);

CREATE INDEX IF NOT EXISTS idx_overdue_rec_client_date
    ON public.loan_overdue_recovery_records(client_id, recovery_date DESC);

-- Prevent duplicate recovery rows per repayment event while permitting NULL repayment references
CREATE UNIQUE INDEX IF NOT EXISTS uq_overdue_recovery_repayment_id
    ON public.loan_overdue_recovery_records(repayment_id)
    WHERE repayment_id IS NOT NULL;

-- 2. Schedule & Credit History Lookup Indexes (Waterflow + Paid Date Permanence)
CREATE INDEX IF NOT EXISTS idx_loan_schedule_loan_due_status
    ON public.loan_schedule(loan_id, due_date, status);

CREATE INDEX IF NOT EXISTS idx_repayments_loan_date_status
    ON public.repayments(loan_id, date, payment_status);

CREATE INDEX IF NOT EXISTS idx_client_status_history_client_changed
    ON public.client_status_history(client_id, changed_at DESC);

-- 3. Optional Nullable Overdue & Recovery Snapshot Columns on Monthly Report Submissions
ALTER TABLE public.monthly_report_submissions
    ADD COLUMN IF NOT EXISTS overdue_amount NUMERIC(15, 2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS par_pct NUMERIC(6, 2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS overdue_recovered NUMERIC(15, 2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS recovery_count INTEGER DEFAULT 0,
    ADD COLUMN IF NOT EXISTS recovery_rate_pct NUMERIC(6, 2) DEFAULT 0.0,
    ADD COLUMN IF NOT EXISTS defaulters_count INTEGER DEFAULT 0;
