-- Phase 20: Cashbook & Treasury Idempotency (BIA-CASH-IDEM-004)
-- Strictly additive migration: zero mutation of financial_ledger_entries,
-- financial_transactions, or event_store.

ALTER TABLE public.treasury_transactions
    ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_treasury_transactions_idempotency_key
    ON public.treasury_transactions (idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.branch_treasury_requests
    ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_branch_treasury_requests_idempotency_key
    ON public.branch_treasury_requests (idempotency_key)
    WHERE idempotency_key IS NOT NULL;

ALTER TABLE public.correction_requests
    ADD COLUMN IF NOT EXISTS idempotency_key TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS uq_correction_requests_idempotency_key
    ON public.correction_requests (idempotency_key)
    WHERE idempotency_key IS NOT NULL;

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
                    sub_account_code, bank_account_code, idempotency_key, created_at, updated_at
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
                    NULLIF(TRIM(rec->>'idempotency_key'), ''),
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
                    category, sub_account_code, bank_account_code, idempotency_key, created_at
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
                    NULLIF(TRIM(rec->>'idempotency_key'), ''),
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
