-- =============================================================================
-- ICARE Phase 22B MANUAL CLEANUP SCRIPT (BIA-SYS-HO-001, Option 1 — Stage 2)
-- Run manually in the Supabase SQL Editor AFTER Stage 1 migration
-- (phase22_head_office_separation_and_roles.sql) has been applied and verified.
--
-- Purpose:
--   1. Verifies ZERO financial, portfolio, or operational references remain to
--      legacy Head Office branch row (1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d).
--   2. Snapshots & removes the single zero-balance CO cashbook stub for 'admin'
--      (f7e36f5b-f0fa-4916-872b-9f98c8edea91) after asserting all balances = 0.
--   3. Snapshots & removes the legacy empty 'Head Office' row from public.branches
--      so public.branches contains strictly operational retail branches.
-- =============================================================================

BEGIN;

DO $$
DECLARE
    v_ho_branch_id CONSTANT UUID := '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d';
    v_ho_stub_cashbook_id CONSTANT UUID := 'f7e36f5b-f0fa-4916-872b-9f98c8edea91';
    v_ref_count INTEGER;
    v_tbl TEXT;
    v_col TEXT;
    v_nonzero_stub_count INTEGER;
BEGIN
    -- Guard 1: Ensure every table referencing branches(branch_id) except the known empty stub has 0 HO rows
    FOR v_tbl, v_col IN
        VALUES
            ('app_users', 'branch_id'),
            ('area_eod_confirmations', 'branch_id'),
            ('area_manager_assignments', 'branch_id'),
            ('asset_stock_movements', 'branch_id'),
            ('asset_stock_movements', 'counterparty_branch_id'),
            ('branch_asset_inventory', 'branch_id'),
            ('branch_closures', 'branch_id'),
            ('branch_onboarding_sessions', 'branch_id'),
            ('branch_treasury_requests', 'branch_id'),
            ('client_memberships', 'branch_id'),
            ('client_profile_update_requests', 'branch_id'),
            ('client_transfers', 'from_branch_id'),
            ('client_transfers', 'to_branch_id'),
            ('clients', 'branch_id'),
            ('correction_requests', 'branch_id'),
            ('fees', 'branch_id'),
            ('financial_ledger_entries', 'branch_id'),
            ('financial_transactions', 'branch_id'),
            ('group_savings', 'branch_id'),
            ('groups', 'branch_id'),
            ('individual_savings', 'branch_id'),
            ('internal_savings', 'branch_id'),
            ('laps_savings', 'branch_id'),
            ('loan_overdue_recovery_records', 'branch_id'),
            ('loan_payoff_excess_records', 'branch_id'),
            ('loans', 'branch_id'),
            ('master_cashbook', 'branch_id'),
            ('monthly_report_submissions', 'branch_id'),
            ('monthly_statement_reconciliations', 'branch_id'),
            ('repayments', 'branch_id'),
            ('treasury_transactions', 'branch_id'),
            ('withdrawal_requests', 'branch_id')
    LOOP
        EXECUTE format('SELECT count(*) FROM public.%I WHERE %I = $1', v_tbl, v_col)
        INTO v_ref_count
        USING v_ho_branch_id;

        IF v_ref_count > 0 THEN
            RAISE EXCEPTION 'ABORT Stage 2 cleanup: %.% still has % rows referencing legacy Head Office branch %',
                v_tbl, v_col, v_ref_count, v_ho_branch_id;
        END IF;
    END LOOP;

    -- Guard 2: Confirm no unexpected co_cashbooks rows exist for HO beyond the known zero stub
    SELECT count(*)
    INTO v_ref_count
    FROM public.co_cashbooks
    WHERE branch_id = v_ho_branch_id
      AND id <> v_ho_stub_cashbook_id;

    IF v_ref_count > 0 THEN
        RAISE EXCEPTION 'ABORT Stage 2 cleanup: % unexpected co_cashbooks rows reference Head Office branch %',
            v_ref_count, v_ho_branch_id;
    END IF;

    -- Guard 3: Assert the known stub row is strictly zero-balance
    SELECT count(*)
    INTO v_nonzero_stub_count
    FROM public.co_cashbooks
    WHERE id = v_ho_stub_cashbook_id
      AND branch_id = v_ho_branch_id
      AND (
          COALESCE(opening_balance, 0) <> 0
          OR COALESCE(total_inflows, 0) <> 0
          OR COALESCE(total_outflows, 0) <> 0
          OR COALESCE(closing_balance, 0) <> 0
      );

    IF v_nonzero_stub_count > 0 THEN
        RAISE EXCEPTION 'ABORT Stage 2 cleanup: co_cashbooks stub % has non-zero balance', v_ho_stub_cashbook_id;
    END IF;
END
$$;

-- 1. Archive & remove the zero-balance admin co_cashbooks stub
INSERT INTO public.legacy_ho_branch_archive (source_table, source_id, row_snapshot, notes)
SELECT
    'co_cashbooks',
    cc.id,
    to_jsonb(cc),
    'BIA-SYS-HO-001 Stage 2 cleanup: zero-balance stub for admin on HO branch'
FROM public.co_cashbooks cc
WHERE cc.id = 'f7e36f5b-f0fa-4916-872b-9f98c8edea91'
  AND cc.branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d'
  AND COALESCE(cc.opening_balance, 0) = 0
  AND COALESCE(cc.total_inflows, 0) = 0
  AND COALESCE(cc.total_outflows, 0) = 0
  AND COALESCE(cc.closing_balance, 0) = 0;

DELETE FROM public.co_cashbooks
WHERE id = 'f7e36f5b-f0fa-4916-872b-9f98c8edea91'
  AND branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d'
  AND COALESCE(opening_balance, 0) = 0
  AND COALESCE(total_inflows, 0) = 0
  AND COALESCE(total_outflows, 0) = 0
  AND COALESCE(closing_balance, 0) = 0;

-- 2. Archive & remove the legacy 'Head Office' row from public.branches
INSERT INTO public.legacy_ho_branch_archive (source_table, source_id, row_snapshot, notes)
SELECT
    'branches',
    b.branch_id,
    to_jsonb(b),
    'BIA-SYS-HO-001 Stage 2 cleanup: legacy HO row retired from public.branches after controlling-unit separation'
FROM public.branches b
WHERE b.branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d'
  AND b.is_operational = false;

DELETE FROM public.branches
WHERE branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d'
  AND is_operational = false;

COMMIT;
