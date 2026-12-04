-- =============================================================================
-- PHASE 19: BRANCH TREASURY REQUESTS, AM-APPROVED BANK WITHDRAWALS,
--           BM-AUTHORIZED CO CASH EXPENSES & BANK EXPENSE POSTING RULES
-- Applied cleanly via additive migrations:
--   - phase19a_bank_expense_posting_rules
--   - phase19b_branch_treasury_requests_table
--   - phase19c_treasury_transactions_audit_columns
--   - phase19d_atomic_execute_branch_treasury_ops
-- =============================================================================

-- 1. Add BankExpenseRecorded / BankExpenseReversed to posting_rules
INSERT INTO public.posting_rules (event_type, debit_account, credit_account, version, effective_from, enabled)
VALUES
    ('BankExpenseRecorded', '4000', '1050', 1, '2026-01-01', TRUE),
    ('BankExpenseReversed', '1050', '4000', 1, '2026-01-01', TRUE)
ON CONFLICT (event_type, version) DO UPDATE SET
    debit_account = EXCLUDED.debit_account,
    credit_account = EXCLUDED.credit_account,
    enabled = EXCLUDED.enabled;

-- 2. Create branch_treasury_requests governance table
CREATE TABLE IF NOT EXISTS public.branch_treasury_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    branch_id uuid NOT NULL REFERENCES public.branches(branch_id) ON DELETE RESTRICT,
    posting_date date NOT NULL,
    request_kind text NOT NULL CHECK (request_kind IN ('BRANCH_BANK_WITHDRAWAL', 'CO_CASH_EXPENSE')),
    category text NOT NULL CHECK (
        category IN (
            'OFFICE_EXPENSE',
            'BANK_OFFICE_EXPENSE',
            'STAFF_SALARY',
            'HO_TRANSFER_OUT',
            'INTER_BRANCH_OUT',
            'INTER_AREA_OUT',
            'ASSET_PROGRAM',
            'OTHER_BANK_WITHDRAWAL'
        )
    ),
    amount numeric(16, 2) NOT NULL CHECK (amount > 0),
    reason text NOT NULL,
    reference text,
    beneficiary text,
    officer_id uuid REFERENCES public.app_users(id) ON DELETE SET NULL,
    requested_by uuid NOT NULL REFERENCES public.app_users(id) ON DELETE RESTRICT,
    status text NOT NULL CHECK (status IN ('PENDING_AM', 'PENDING_BM', 'APPROVED', 'REJECTED')),
    reviewed_by uuid REFERENCES public.app_users(id) ON DELETE SET NULL,
    reviewed_at timestamptz,
    review_notes text,
    posted_treasury_id uuid REFERENCES public.treasury_transactions(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_btr_branch_status_date
    ON public.branch_treasury_requests(branch_id, status, posting_date);

CREATE INDEX IF NOT EXISTS idx_btr_kind_status
    ON public.branch_treasury_requests(request_kind, status);

ALTER TABLE public.branch_treasury_requests ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'branch_treasury_requests'
          AND policyname = 'service_role_full_access_branch_treasury_requests'
    ) THEN
        CREATE POLICY "service_role_full_access_branch_treasury_requests"
            ON public.branch_treasury_requests
            FOR ALL
            TO service_role
            USING (true)
            WITH CHECK (true);
    END IF;
END $$;

GRANT ALL ON public.branch_treasury_requests TO service_role;

-- 3. Add audit metadata columns to treasury_transactions (preserves existing constraints & history)
ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS payment_channel text NOT NULL DEFAULT 'VAULT'
        CHECK (payment_channel IN ('VAULT', 'BANK'));

ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS is_reversal boolean NOT NULL DEFAULT false;

ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS reversal_of uuid REFERENCES public.treasury_transactions(id) ON DELETE RESTRICT;

ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS category text;

CREATE INDEX IF NOT EXISTS idx_tt_reversal_of
    ON public.treasury_transactions(reversal_of)
    WHERE reversal_of IS NOT NULL;

-- 4. Additive atomic RPC for Branch Treasury Requests & Treasury Postings
CREATE FUNCTION public.atomic_execute_branch_treasury_ops(p_operations jsonb)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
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
                    reviewed_by, reviewed_at, review_notes, posted_treasury_id, created_at, updated_at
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
                    reference, remarks, payment_channel, is_reversal, reversal_of, category, created_at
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
                    COALESCE((rec->>'created_at')::timestamptz, NOW())
                );
            ELSE
                RAISE EXCEPTION 'ERR_UNSUPPORTED_COMBINATION: Operation % on table treasury_transactions is not permitted', op_type;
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

GRANT EXECUTE ON FUNCTION public.atomic_execute_branch_treasury_ops(jsonb) TO service_role;
