-- ============================================================================
-- PHASE 27: LEDGER-DRIVEN CHART OF ACCOUNTS, ANNEX-1 SUB-ACCOUNTS,
--           INTER-ENTITY FUNDS, OVERDUE RECEIVABLES, AND ATOMIC RPC ALIGNMENT
-- Governance: BIA-PHASE27-LEDGER-SOT
-- Rules: SOT-001..SOT-004, BR-ACCT-001..005, BR-CASH-001..005, BR-DASH-003..007
-- Idempotent migration: safe to re-run without altering immutable ledger rows.
-- ============================================================================

-- 1. Ensure parent_account column exists on chart_of_accounts
ALTER TABLE public.chart_of_accounts
    ADD COLUMN IF NOT EXISTS parent_account TEXT;

-- 2. Upsert the 50 missing granular GL sub-accounts (preserving all 15 existing live rows = 65 total)
INSERT INTO public.chart_of_accounts (account_code, account_name, account_type, parent_account, normal_balance, is_active)
VALUES
    -- Assets (Bank slots & Overdue Loans Receivable)
    ('1051', 'Bank Account 1', 'Asset', '1050', 'Debit', TRUE),
    ('1052', 'Bank Account 2', 'Asset', '1050', 'Debit', TRUE),
    ('1210', 'Overdue Loans Receivable', 'Asset', '1200', 'Debit', TRUE),

    -- Liabilities (Contingency Reserve & Staff Warranty Deposit RA1-RA2)
    ('2040', 'Contingency Reserve', 'Liability', NULL, 'Credit', TRUE),
    ('2050', 'Staff Warranty Deposit', 'Liability', NULL, 'Credit', TRUE),
    ('2051', 'Staff Warranty Deposit - Primary', 'Liability', '2050', 'Credit', TRUE),
    ('2052', 'Staff Warranty Deposit - Secondary', 'Liability', '2050', 'Credit', TRUE),

    -- Equity / Inter-Entity Funds (Section D) & Retained Earnings / Cutover Equity
    ('3110', 'Fund: Head Office (Asset)', 'Equity', '3100', 'Credit', TRUE),
    ('3120', 'Fund: Branch Office', 'Equity', '3100', 'Credit', TRUE),
    ('3130', 'Fund: Other Area', 'Equity', '3100', 'Credit', TRUE),
    ('3140', 'Fund: Internal', 'Equity', '3100', 'Credit', TRUE),
    ('3900', 'Retained Earnings', 'Equity', NULL, 'Credit', TRUE),
    ('3910', 'Opening Balance Cutover Equity', 'Equity', '3900', 'Credit', TRUE),

    -- Revenue / Sales Profit Markups, Bank Interest & Annex-1 Receipts (RB, RC, RD)
    ('3011', 'Sales Profit - Daily Markup', 'Revenue', '3000', 'Credit', TRUE),
    ('3012', 'Sales Profit - Weekly 11% Markup', 'Revenue', '3000', 'Credit', TRUE),
    ('3013', 'Sales Profit - Weekly 20% Markup', 'Revenue', '3000', 'Credit', TRUE),
    ('3014', 'Sales Profit - Monthly Markup', 'Revenue', '3000', 'Credit', TRUE),
    ('3020', 'Bank Interest Income', 'Revenue', '3000', 'Credit', TRUE),
    ('3031', 'Sale Proceeds of Publications - Primary', 'Revenue', '3000', 'Credit', TRUE),
    ('3032', 'Sale Proceeds of Publications - Secondary', 'Revenue', '3000', 'Credit', TRUE),
    ('3041', 'Sales of Passbooks', 'Revenue', '3000', 'Credit', TRUE),
    ('3042', 'Sales of Old Goods and Scraps', 'Revenue', '3000', 'Credit', TRUE),
    ('3043', 'Application Fees', 'Revenue', '3000', 'Credit', TRUE),
    ('3051', 'Damages and Fine', 'Revenue', '3000', 'Credit', TRUE),
    ('3052', 'Round-Up Bonus', 'Revenue', '3000', 'Credit', TRUE),
    ('3053', 'Premium Income', 'Revenue', '3000', 'Credit', TRUE),
    ('3054', 'Contingency Income', 'Revenue', '3000', 'Credit', TRUE),

    -- Expenses / Bank Charges & Annex-1 Payments (PA1-PA5, PB1-PB11, PC1-PC2, PD1-PD4)
    ('4010', 'Bank Charges', 'Expense', '4000', 'Debit', TRUE),
    ('4101', 'Head Office Personnel Salary', 'Expense', '4100', 'Debit', TRUE),
    ('4102', 'Branch Manager Salary', 'Expense', '4100', 'Debit', TRUE),
    ('4103', 'Credit Officer Salary', 'Expense', '4100', 'Debit', TRUE),
    ('4104', 'Leave Bonus', 'Expense', '4100', 'Debit', TRUE),
    ('4105', 'Staff Pension', 'Expense', '4100', 'Debit', TRUE),
    ('4201', 'Office Rent', 'Expense', '4000', 'Debit', TRUE),
    ('4202', 'Electricity/Gas/Water', 'Expense', '4000', 'Debit', TRUE),
    ('4203', 'Stationery/Office Management', 'Expense', '4000', 'Debit', TRUE),
    ('4204', 'Entertainment', 'Expense', '4000', 'Debit', TRUE),
    ('4205', 'Community Security', 'Expense', '4000', 'Debit', TRUE),
    ('4206', 'Telephone/Postage', 'Expense', '4000', 'Debit', TRUE),
    ('4207', 'Repair Costs - Office', 'Expense', '4000', 'Debit', TRUE),
    ('4208', 'Repair Costs - Goods', 'Expense', '4000', 'Debit', TRUE),
    ('4209', 'Furniture/Signboard', 'Expense', '4000', 'Debit', TRUE),
    ('4210', 'Medical Expenses', 'Expense', '4000', 'Debit', TRUE),
    ('4211', 'Service Staff', 'Expense', '4000', 'Debit', TRUE),
    ('4301', 'Field Transport', 'Expense', '4000', 'Debit', TRUE),
    ('4302', 'Travel Expenses', 'Expense', '4000', 'Debit', TRUE),
    ('4401', 'Trainee Allowance', 'Expense', '4000', 'Debit', TRUE),
    ('4402', 'Training Expenses', 'Expense', '4000', 'Debit', TRUE),
    ('4403', 'Charity', 'Expense', '4000', 'Debit', TRUE),
    ('4404', 'Contingency Expense', 'Expense', '4000', 'Debit', TRUE)
ON CONFLICT (account_code) DO UPDATE SET
    account_name = EXCLUDED.account_name,
    account_type = EXCLUDED.account_type,
    parent_account = EXCLUDED.parent_account,
    normal_balance = EXCLUDED.normal_balance,
    is_active = TRUE;

-- 3. Upsert Phase 27 Posting Rules (symmetric IN/OUT + Reversals + Opening B/F Isolation)
INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
VALUES
    -- Symmetric Inter-Entity Funds
    ('AssetFundReceived', '1050', '3110', 1, '2026-01-01', TRUE),
    ('AssetFundReceived_Reversed', '3110', '1050', 1, '2026-01-01', TRUE),
    ('AssetFundRemitted', '3110', '1050', 1, '2026-01-01', TRUE),
    ('AssetFundRemitted_Reversed', '1050', '3110', 1, '2026-01-01', TRUE),
    ('BranchFundReceived', '1050', '3120', 1, '2026-01-01', TRUE),
    ('BranchFundReceived_Reversed', '3120', '1050', 1, '2026-01-01', TRUE),
    ('BranchFundTransferred', '3120', '1050', 1, '2026-01-01', TRUE),
    ('BranchFundTransferred_Reversed', '1050', '3120', 1, '2026-01-01', TRUE),
    ('AreaFundReceived', '1050', '3130', 1, '2026-01-01', TRUE),
    ('AreaFundReceived_Reversed', '3130', '1050', 1, '2026-01-01', TRUE),
    ('AreaFundTransferred', '3130', '1050', 1, '2026-01-01', TRUE),
    ('AreaFundTransferred_Reversed', '1050', '3130', 1, '2026-01-01', TRUE),
    ('InternalFundReceived', '1050', '3140', 1, '2026-01-01', TRUE),
    ('InternalFundReceived_Reversed', '3140', '1050', 1, '2026-01-01', TRUE),
    ('InternalFundTransferred', '3140', '1050', 1, '2026-01-01', TRUE),
    ('InternalFundTransferred_Reversed', '1050', '3140', 1, '2026-01-01', TRUE),

    -- Bank Interest & Bank Charges
    ('BankInterestEarned', '1050', '3020', 1, '2026-01-01', TRUE),
    ('BankInterestReversed', '3020', '1050', 1, '2026-01-01', TRUE),
    ('BankChargeRecorded', '4010', '1050', 1, '2026-01-01', TRUE),
    ('BankChargeReversed', '1050', '4010', 1, '2026-01-01', TRUE),

    -- Overdue Receivables Split & Recovery
    ('OverdueReclassified', '1210', '1200', 1, '2026-01-01', TRUE),
    ('OverdueReclassificationReversed', '1200', '1210', 1, '2026-01-01', TRUE),
    ('OverduePrincipalRecovered', '1000', '1210', 1, '2026-01-01', TRUE),
    ('OverduePrincipalRecoveryReversed', '1210', '1000', 1, '2026-01-01', TRUE),
    ('OverdueOffsetFromSavings', '2000', '1210', 1, '2026-01-01', TRUE),

    -- Cash & Carry Clearing and Asset Inventory Allocation to HO Asset Fund (3110)
    ('CashAndCarryClearedToAssetFund', '3200', '3110', 1, '2026-01-01', TRUE),
    ('CashAndCarryClearedReversed', '3110', '3200', 1, '2026-01-01', TRUE),
    ('AssetInventoryAllocatedFromHO', '1300', '3110', 1, '2026-01-01', TRUE),
    ('AssetInventoryAllocationReversed', '3110', '1300', 1, '2026-01-01', TRUE),

    -- Contingency Reserve (2040) & Staff Warranty (2051)
    ('ContingencyReservedFromSavings', '2000', '2040', 1, '2026-01-01', TRUE),
    ('ContingencyReservedReversed', '2040', '2000', 1, '2026-01-01', TRUE),
    ('ContingencyCollectedCash', '1000', '2040', 1, '2026-01-01', TRUE),
    ('ContingencyCollectedReversed', '2040', '1000', 1, '2026-01-01', TRUE),
    ('ContingencyRemitted', '2040', '1050', 1, '2026-01-01', TRUE),
    ('ContingencyRemittedReversed', '1050', '2040', 1, '2026-01-01', TRUE),
    ('ContingencyRemitted_Reversed', '1050', '2040', 1, '2026-01-01', TRUE),
    ('StaffWarrantyDeposited', '1000', '2051', 1, '2026-01-01', TRUE),
    ('StaffWarrantyReversed', '2051', '1000', 1, '2026-01-01', TRUE),

    -- Adjustment #3: Opening B/F Cutover Equity isolated in 3910 (never polluting 3100 HO Main)
    ('OpeningVaultCashBF', '1000', '3910', 1, '2026-01-01', TRUE),
    ('OpeningVaultCashBF_Reversed', '3910', '1000', 1, '2026-01-01', TRUE),
    ('OpeningBankCashBF', '1050', '3910', 1, '2026-01-01', TRUE),
    ('OpeningBankCashBF_Reversed', '3910', '1050', 1, '2026-01-01', TRUE)
ON CONFLICT (event_type, version) DO UPDATE SET
    debit_account = EXCLUDED.debit_account,
    credit_account = EXCLUDED.credit_account,
    effective_from = EXCLUDED.effective_from,
    enabled = TRUE;

-- 4. Columns & CHECK constraints on treasury_transactions
ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS sub_account_code TEXT REFERENCES public.chart_of_accounts(account_code) ON DELETE RESTRICT,
    ADD COLUMN IF NOT EXISTS bank_account_code TEXT DEFAULT '1050' REFERENCES public.chart_of_accounts(account_code) ON DELETE RESTRICT;

ALTER TABLE public.treasury_transactions
    DROP CONSTRAINT IF EXISTS treasury_transactions_transaction_type_check;

ALTER TABLE public.treasury_transactions
    ADD CONSTRAINT treasury_transactions_transaction_type_check
    CHECK (transaction_type = ANY (ARRAY[
        'HO_TRANSFER_IN'::text, 'HO_TRANSFER_OUT'::text,
        'BANK_DEPOSIT'::text, 'BANK_WITHDRAWAL'::text,
        'OFFICE_EXPENSE'::text, 'SALARY'::text,
        'FLOAT'::text, 'VAULT_ADJUSTMENT'::text,
        'INTER_BRANCH_IN'::text, 'INTER_BRANCH_OUT'::text,
        'INTER_AREA_IN'::text, 'INTER_AREA_OUT'::text,
        'ASSET_PROGRAM'::text, 'ASSET_PROGRAM_IN'::text,
        'INTERNAL_FUND_IN'::text, 'INTERNAL_FUND_OUT'::text,
        'BANK_INTEREST'::text, 'BANK_CHARGES'::text,
        'SUNDRY_RECEIPT'::text, 'CONTINGENCY_REMITTANCE'::text
    ]));

-- 5. Columns & CHECK constraints on branch_treasury_requests
ALTER TABLE public.branch_treasury_requests
    ADD COLUMN IF NOT EXISTS sub_account_code TEXT REFERENCES public.chart_of_accounts(account_code) ON DELETE RESTRICT,
    ADD COLUMN IF NOT EXISTS bank_account_code TEXT DEFAULT '1050' REFERENCES public.chart_of_accounts(account_code) ON DELETE RESTRICT;

ALTER TABLE public.branch_treasury_requests
    DROP CONSTRAINT IF EXISTS branch_treasury_requests_category_check;

ALTER TABLE public.branch_treasury_requests
    ADD CONSTRAINT branch_treasury_requests_category_check
    CHECK (category = ANY (ARRAY[
        'OFFICE_EXPENSE'::text,
        'BANK_OFFICE_EXPENSE'::text,
        'STAFF_SALARY'::text,
        'HO_TRANSFER_OUT'::text,
        'INTER_BRANCH_OUT'::text,
        'INTER_AREA_OUT'::text,
        'INTERNAL_FUND_OUT'::text,
        'ASSET_PROGRAM'::text,
        'CONTINGENCY_REMITTANCE'::text,
        'OTHER_BANK_WITHDRAWAL'::text
    ]));

-- 6. Symmetrical contingency_out column on co_cashbooks & master_cashbook
ALTER TABLE public.co_cashbooks
    ADD COLUMN IF NOT EXISTS contingency_out NUMERIC DEFAULT 0;

ALTER TABLE public.master_cashbook
    ADD COLUMN IF NOT EXISTS contingency_out NUMERIC DEFAULT 0;

-- 7. Fiscal Year-End Close idempotency & audit table
CREATE TABLE IF NOT EXISTS public.fiscal_year_closes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    branch_id UUID NOT NULL REFERENCES public.branches(branch_id) ON DELETE RESTRICT,
    fiscal_year INTEGER NOT NULL,
    closing_date DATE NOT NULL,
    transaction_id UUID REFERENCES public.financial_transactions(transaction_id) ON DELETE RESTRICT,
    net_income NUMERIC(16, 2) NOT NULL DEFAULT 0.00,
    closed_by UUID REFERENCES public.app_users(id) ON DELETE SET NULL,
    notes TEXT,
    closed_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    UNIQUE (branch_id, fiscal_year)
);

CREATE INDEX IF NOT EXISTS idx_fiscal_year_closes_branch_year
    ON public.fiscal_year_closes(branch_id, fiscal_year);

-- 8. Helpful indexes for new treasury columns
CREATE INDEX IF NOT EXISTS idx_treasury_tx_sub_account
    ON public.treasury_transactions(sub_account_code) WHERE sub_account_code IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_treasury_tx_bank_account
    ON public.treasury_transactions(bank_account_code);
CREATE INDEX IF NOT EXISTS idx_btr_sub_account
    ON public.branch_treasury_requests(sub_account_code) WHERE sub_account_code IS NOT NULL;

-- 9. Adjustment #1: Update atomic_execute_branch_treasury_ops to persist sub_account_code & bank_account_code
CREATE OR REPLACE FUNCTION public.atomic_execute_branch_treasury_ops(p_operations jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    op JSONB;
    op_type TEXT;
    tbl TEXT;
    rec JSONB;
    v_match JSONB;
    v_rec_id UUID;
    v_branch_id UUID;
    v_amount NUMERIC;
    v_row_count INTEGER;
    v_current_status TEXT;
BEGIN
    IF p_operations IS NULL OR jsonb_array_length(p_operations) = 0 THEN
        RAISE EXCEPTION 'ERR_EMPTY_OPERATIONS: Operation batch cannot be null or empty';
    END IF;

    FOR op IN SELECT * FROM jsonb_array_elements(p_operations)
    LOOP
        op_type := op->>'type';
        tbl := op->>'table';
        rec := COALESCE(op->'record', '{}'::jsonb);
        v_match := COALESCE(op->'match', '{}'::jsonb);

        IF op_type NOT IN ('insert', 'update', 'post_financial_transaction') THEN
            RAISE EXCEPTION 'ERR_UNAUTHORIZED_OP_TYPE: Operation type % is not permitted', op_type;
        END IF;

        IF op_type = 'post_financial_transaction' THEN
            PERFORM public.post_financial_transaction(
                COALESCE(rec->'header_payload', (rec->>'header_payload')::jsonb),
                COALESCE(rec->'entries_payload', (rec->>'entries_payload')::jsonb)
            );

        ELSIF tbl = 'branch_treasury_requests' THEN
            IF op_type = 'insert' THEN
                IF rec->>'branch_id' IS NULL OR rec->>'posting_date' IS NULL OR rec->>'request_kind' IS NULL
                   OR rec->>'category' IS NULL OR rec->>'amount' IS NULL OR rec->>'reason' IS NULL
                   OR rec->>'requested_by' IS NULL THEN
                    RAISE EXCEPTION 'ERR_BTR_INSERT_PAYLOAD: branch_id, posting_date, request_kind, category, amount, reason, and requested_by are required';
                END IF;

                v_amount := (rec->>'amount')::numeric;
                IF v_amount <= 0 OR v_amount <> ROUND(v_amount, 2) THEN
                    RAISE EXCEPTION 'ERR_INVALID_BTR_AMOUNT: Treasury request amount % must be positive and have at most 2 decimal places', v_amount;
                END IF;

                INSERT INTO public.branch_treasury_requests (
                    id, branch_id, posting_date, request_kind, category, amount,
                    reason, reference, beneficiary, officer_id, requested_by, status,
                    reviewed_by, reviewed_at, review_notes, posted_treasury_id,
                    sub_account_code, bank_account_code, created_at, updated_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    (rec->>'branch_id')::uuid,
                    (rec->>'posting_date')::date,
                    rec->>'request_kind',
                    rec->>'category',
                    v_amount::numeric(16, 2),
                    rec->>'reason',
                    rec->>'reference',
                    rec->>'beneficiary',
                    NULLIF(rec->>'officer_id', '')::uuid,
                    (rec->>'requested_by')::uuid,
                    COALESCE(rec->>'status', 'PENDING_AM'),
                    NULLIF(rec->>'reviewed_by', '')::uuid,
                    (rec->>'reviewed_at')::timestamptz,
                    rec->>'review_notes',
                    NULLIF(rec->>'posted_treasury_id', '')::uuid,
                    NULLIF(TRIM(rec->>'sub_account_code'), ''),
                    COALESCE(NULLIF(TRIM(rec->>'bank_account_code'), ''), '1050'),
                    COALESCE((rec->>'created_at')::timestamptz, NOW()),
                    NOW()
                );

            ELSIF op_type = 'update' THEN
                v_rec_id := COALESCE(NULLIF(v_match->>'id', '')::uuid, NULLIF(rec->>'id', '')::uuid);
                IF v_rec_id IS NULL THEN
                    RAISE EXCEPTION 'ERR_BTR_UPDATE_IDENTIFIER: id is required for branch_treasury_requests update';
                END IF;

                v_branch_id := COALESCE(NULLIF(v_match->>'branch_id', '')::uuid, NULLIF(rec->>'branch_id', '')::uuid);
                v_current_status := NULLIF(UPPER(TRIM(v_match->>'status')), '');

                UPDATE public.branch_treasury_requests
                SET status = COALESCE(NULLIF(UPPER(TRIM(rec->>'status')), ''), branch_treasury_requests.status),
                    reviewed_by = COALESCE(NULLIF(rec->>'reviewed_by', '')::uuid, branch_treasury_requests.reviewed_by),
                    reviewed_at = COALESCE((rec->>'reviewed_at')::timestamptz, branch_treasury_requests.reviewed_at),
                    review_notes = COALESCE(rec->>'review_notes', branch_treasury_requests.review_notes),
                    posted_treasury_id = COALESCE(NULLIF(rec->>'posted_treasury_id', '')::uuid, branch_treasury_requests.posted_treasury_id),
                    sub_account_code = COALESCE(NULLIF(TRIM(rec->>'sub_account_code'), ''), branch_treasury_requests.sub_account_code),
                    bank_account_code = COALESCE(NULLIF(TRIM(rec->>'bank_account_code'), ''), branch_treasury_requests.bank_account_code),
                    updated_at = NOW()
                WHERE id = v_rec_id
                  AND (v_branch_id IS NULL OR branch_treasury_requests.branch_id = v_branch_id)
                  AND (v_current_status IS NULL OR branch_treasury_requests.status = v_current_status);

                GET DIAGNOSTICS v_row_count = ROW_COUNT;
                IF v_row_count = 0 THEN
                    RAISE EXCEPTION 'ERR_RECORD_NOT_FOUND: Treasury request % not found or status/branch guard failed', v_rec_id;
                ELSIF v_row_count > 1 THEN
                    RAISE EXCEPTION 'ERR_MULTIPLE_RECORDS_UPDATED: Treasury request update affected % records', v_row_count;
                END IF;
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table branch_treasury_requests is not permitted', op_type;
            END IF;

        ELSIF tbl = 'treasury_transactions' THEN
            IF op_type = 'insert' THEN
                IF rec->>'branch_id' IS NULL OR rec->>'amount' IS NULL OR rec->>'transaction_type' IS NULL THEN
                    RAISE EXCEPTION 'ERR_TREASURY_PAYLOAD: branch_id, amount, and transaction_type are required';
                END IF;

                v_amount := (rec->>'amount')::numeric;
                IF v_amount < 0 OR v_amount <> ROUND(v_amount, 2) THEN
                    RAISE EXCEPTION 'ERR_INVALID_TREASURY_AMOUNT: Treasury amount % invalid', v_amount;
                END IF;

                INSERT INTO public.treasury_transactions (
                    id, posting_date, branch_id, officer_id, transaction_type, amount,
                    reference, remarks, payment_channel, is_reversal, reversal_of,
                    category, sub_account_code, bank_account_code, created_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    COALESCE((rec->>'posting_date')::date, (rec->>'date')::date, CURRENT_DATE),
                    (rec->>'branch_id')::uuid,
                    NULLIF(rec->>'officer_id', '')::uuid,
                    rec->>'transaction_type',
                    v_amount::numeric(16, 2),
                    rec->>'reference',
                    rec->>'remarks',
                    COALESCE(NULLIF(UPPER(TRIM(rec->>'payment_channel')), ''), 'VAULT'),
                    COALESCE((rec->>'is_reversal')::boolean, false),
                    NULLIF(rec->>'reversal_of', '')::uuid,
                    rec->>'category',
                    NULLIF(TRIM(rec->>'sub_account_code'), ''),
                    COALESCE(NULLIF(TRIM(rec->>'bank_account_code'), ''), '1050'),
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table treasury_transactions is not permitted', op_type;
            END IF;

        ELSIF tbl = 'fiscal_year_closes' THEN
            IF op_type = 'insert' THEN
                IF rec->>'branch_id' IS NULL OR rec->>'fiscal_year' IS NULL OR rec->>'closing_date' IS NULL THEN
                    RAISE EXCEPTION 'ERR_FYC_PAYLOAD: branch_id, fiscal_year, and closing_date are required';
                END IF;
                INSERT INTO public.fiscal_year_closes (
                    id, branch_id, fiscal_year, closing_date, transaction_id,
                    net_income, closed_by, notes, closed_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    (rec->>'branch_id')::uuid,
                    (rec->>'fiscal_year')::int,
                    (rec->>'closing_date')::date,
                    NULLIF(rec->>'transaction_id', '')::uuid,
                    COALESCE((rec->>'net_income')::numeric(16, 2), 0.00),
                    NULLIF(rec->>'closed_by', '')::uuid,
                    rec->>'notes',
                    COALESCE((rec->>'closed_at')::timestamptz, NOW())
                );
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table fiscal_year_closes is not permitted', op_type;
            END IF;

        ELSIF tbl = 'event_store' THEN
            IF op_type = 'insert' THEN
                IF rec->>'event_id' IS NULL OR rec->>'aggregate_id' IS NULL OR rec->>'event_type' IS NULL THEN
                    RAISE EXCEPTION 'ERR_EVENT_STORE_PAYLOAD: event_id, aggregate_id, and event_type are required';
                END IF;

                INSERT INTO public.event_store (
                    event_id, aggregate_id, aggregate_type, event_type, version,
                    payload, metadata, status, created_at
                ) VALUES (
                    (rec->>'event_id')::uuid,
                    (rec->>'aggregate_id')::uuid,
                    rec->>'aggregate_type',
                    rec->>'event_type',
                    COALESCE((rec->>'version')::int, 1),
                    COALESCE(rec->'payload', '{}'::jsonb),
                    COALESCE(rec->'metadata', '{}'::jsonb),
                    COALESCE(rec->>'status', 'Completed'),
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table event_store is not permitted', op_type;
            END IF;

        ELSIF tbl = 'audit_logs' THEN
            IF op_type = 'insert' THEN
                IF rec->>'action' IS NULL THEN
                    RAISE EXCEPTION 'ERR_AUDIT_LOG_PAYLOAD: action is required';
                END IF;

                INSERT INTO public.audit_logs (
                    id, user_id, action, description, table_name, record_id, created_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    CASE
                        WHEN NULLIF(rec->>'user_id', '') IS NOT NULL
                             AND (rec->>'user_id')::uuid <> '00000000-0000-0000-0000-000000000000'::uuid
                        THEN (rec->>'user_id')::uuid
                        ELSE NULL
                    END,
                    rec->>'action',
                    rec->>'description',
                    rec->>'table_name',
                    NULLIF((rec->>'record_id'), '')::uuid,
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table audit_logs is not permitted', op_type;
            END IF;

        ELSE
            RAISE EXCEPTION 'ERR_UNAUTHORIZED_TABLE: Table % is not permitted in atomic_execute_branch_treasury_ops', tbl;
        END IF;
    END LOOP;
END;
$function$;

-- 10. Update atomic_execute_operations treasury_transactions INSERT branch as well
DO $patch$
DECLARE
    v_def TEXT;
    v_old TEXT := $old$INSERT INTO public.treasury_transactions (
                    id, posting_date, branch_id, officer_id, transaction_type, amount,
                    reference, remarks, created_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    COALESCE((rec->>'posting_date')::date, (rec->>'date')::date, CURRENT_DATE),
                    (rec->>'branch_id')::uuid,
                    NULLIF(rec->>'officer_id', '')::uuid,
                    rec->>'transaction_type',
                    (rec->>'amount')::numeric(16, 2),
                    rec->>'reference',
                    rec->>'remarks',
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );$old$;
    v_new TEXT := $new$INSERT INTO public.treasury_transactions (
                    id, posting_date, branch_id, officer_id, transaction_type, amount,
                    reference, remarks, payment_channel, is_reversal, reversal_of,
                    category, sub_account_code, bank_account_code, created_at
                ) VALUES (
                    COALESCE(NULLIF(rec->>'id', '')::uuid, gen_random_uuid()),
                    COALESCE((rec->>'posting_date')::date, (rec->>'date')::date, CURRENT_DATE),
                    (rec->>'branch_id')::uuid,
                    NULLIF(rec->>'officer_id', '')::uuid,
                    rec->>'transaction_type',
                    (rec->>'amount')::numeric(16, 2),
                    rec->>'reference',
                    rec->>'remarks',
                    COALESCE(NULLIF(UPPER(TRIM(rec->>'payment_channel')), ''), 'VAULT'),
                    COALESCE((rec->>'is_reversal')::boolean, false),
                    NULLIF(rec->>'reversal_of', '')::uuid,
                    rec->>'category',
                    NULLIF(TRIM(rec->>'sub_account_code'), ''),
                    COALESCE(NULLIF(TRIM(rec->>'bank_account_code'), ''), '1050'),
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );$new$;
    v_old_crlf TEXT := replace(v_old, E'\n', E'\r\n');
BEGIN
    SELECT pg_get_functiondef(oid) INTO v_def
    FROM pg_proc
    WHERE pronamespace = 'public'::regnamespace AND proname = 'atomic_execute_operations'
    LIMIT 1;

    IF v_def IS NOT NULL THEN
        IF position(v_old IN v_def) > 0 THEN
            EXECUTE replace(v_def, v_old, v_new);
        ELSIF position(v_old_crlf IN v_def) > 0 THEN
            EXECUTE replace(v_def, v_old_crlf, v_new);
        END IF;
    END IF;
END;
$patch$;

-- 11. Adjustment #1: Update get_account_1050_bank_balance to aggregate 1050, 1051, 1052
CREATE OR REPLACE FUNCTION public.get_account_1050_bank_balance(
    p_branch_id uuid DEFAULT NULL::uuid,
    p_cutoff_timestamp timestamp with time zone DEFAULT NULL::timestamp with time zone
)
 RETURNS numeric
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_balance numeric := 0.0;
BEGIN
    SELECT COALESCE(
        SUM(
            CASE
                WHEN side = 'Debit' THEN amount
                WHEN side = 'Credit' THEN -amount
                ELSE 0.0
            END
        ),
        0.0
    )
    INTO v_balance
    FROM public.financial_ledger_entries
    WHERE account_code IN ('1050', '1051', '1052')
      AND (p_branch_id IS NULL OR branch_id = p_branch_id)
      AND (p_cutoff_timestamp IS NULL OR created_at <= p_cutoff_timestamp);

    RETURN v_balance;
END;
$function$;
