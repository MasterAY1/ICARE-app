-- =============================================================================
-- PHASE 22: RESEND EMAIL OTP 2FA, PASSWORD RECOVERY, CORE HR & PORTFOLIO SWAP
-- =============================================================================
-- Run in Supabase SQL Editor. Idempotent and safe against existing live data.
-- Zero mutations to financial_ledger_entries, repayments, savings, or completed loans.
-- =============================================================================

-- 1. Verified email identity columns on public.app_users
ALTER TABLE public.app_users
    ADD COLUMN IF NOT EXISTS email TEXT NULL,
    ADD COLUMN IF NOT EXISTS email_verified_at TIMESTAMPTZ NULL;

-- Backfill non-empty emails from extra_fields->>'email' (unverified until OTP confirmed)
UPDATE public.app_users
SET email = LOWER(TRIM(extra_fields->>'email'))
WHERE email IS NULL
  AND NULLIF(TRIM(COALESCE(extra_fields->>'email', '')), '') IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_app_users_email_unique_active
    ON public.app_users (LOWER(TRIM(email)))
    WHERE email IS NOT NULL
      AND TRIM(email) <> ''
      AND COALESCE(is_deleted, FALSE) = FALSE;

-- 2. Single-use hashed OTP store for Email Verification, Password Reset & Email 2FA
CREATE TABLE IF NOT EXISTS public.auth_verification_tokens (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES public.app_users(id) ON DELETE CASCADE,
    purpose TEXT NOT NULL CHECK (purpose IN ('EMAIL_VERIFY', 'PASSWORD_RESET', 'LOGIN_2FA_EMAIL')),
    target_email TEXT NOT NULL,
    code_hash TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    max_attempts INTEGER NOT NULL DEFAULT 5,
    expires_at TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ NULL,
    requested_ip TEXT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_auth_verification_tokens_lookup
    ON public.auth_verification_tokens (user_id, purpose, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_auth_verification_tokens_expires
    ON public.auth_verification_tokens (expires_at);

ALTER TABLE public.auth_verification_tokens ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.auth_verification_tokens FROM anon, authenticated;
GRANT ALL ON public.auth_verification_tokens TO service_role;

DROP POLICY IF EXISTS "service_role_full_access_auth_verification_tokens" ON public.auth_verification_tokens;
CREATE POLICY "service_role_full_access_auth_verification_tokens"
    ON public.auth_verification_tokens
    FOR ALL
    TO service_role
    USING (TRUE)
    WITH CHECK (TRUE);

CREATE OR REPLACE FUNCTION public.prune_expired_auth_otps()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_deleted INTEGER := 0;
BEGIN
    DELETE FROM public.auth_verification_tokens
    WHERE expires_at < NOW() - INTERVAL '24 hours'
       OR (consumed_at IS NOT NULL AND consumed_at < NOW() - INTERVAL '24 hours');
    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted;
END;
$$;

REVOKE ALL ON FUNCTION public.prune_expired_auth_otps() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.prune_expired_auth_otps() TO service_role;

-- 3. Core HR Dossier (1:1 with app_users)
CREATE TABLE IF NOT EXISTS public.hr_staff_profiles (
    user_id UUID PRIMARY KEY REFERENCES public.app_users(id) ON DELETE CASCADE,
    employee_code TEXT NULL,
    job_title TEXT NULL,
    grade_level TEXT NULL,
    employment_type TEXT NOT NULL DEFAULT 'Full-Time',
    employment_status TEXT NOT NULL DEFAULT 'Active',
    hire_date DATE NULL,
    confirmation_date DATE NULL,
    exit_date DATE NULL,
    residential_address TEXT NULL,
    guarantor_name TEXT NULL,
    guarantor_phone TEXT NULL,
    guarantor_relationship TEXT NULL,
    next_of_kin_name TEXT NULL,
    next_of_kin_phone TEXT NULL,
    notes TEXT NULL,
    updated_by UUID NULL REFERENCES public.app_users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_hr_staff_profiles_employee_code_unique
    ON public.hr_staff_profiles (LOWER(TRIM(employee_code)))
    WHERE employee_code IS NOT NULL AND TRIM(employee_code) <> '';

ALTER TABLE public.hr_staff_profiles ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.hr_staff_profiles FROM anon, authenticated;
GRANT ALL ON public.hr_staff_profiles TO service_role;

DROP POLICY IF EXISTS "service_role_full_access_hr_staff_profiles" ON public.hr_staff_profiles;
CREATE POLICY "service_role_full_access_hr_staff_profiles"
    ON public.hr_staff_profiles
    FOR ALL
    TO service_role
    USING (TRUE)
    WITH CHECK (TRUE);

-- 4. Immutable Branch / Head Office Transfer & Posting History
CREATE TABLE IF NOT EXISTS public.hr_branch_transfer_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES public.app_users(id) ON DELETE CASCADE,
    from_branch_id UUID NULL REFERENCES public.branches(branch_id) ON DELETE SET NULL,
    to_branch_id UUID NULL REFERENCES public.branches(branch_id) ON DELETE SET NULL,
    from_ho_unit_id UUID NULL REFERENCES public.head_office_units(unit_id) ON DELETE SET NULL,
    to_ho_unit_id UUID NULL REFERENCES public.head_office_units(unit_id) ON DELETE SET NULL,
    from_role TEXT NULL,
    to_role TEXT NULL,
    effective_date DATE NOT NULL DEFAULT CURRENT_DATE,
    reason TEXT NULL,
    transferred_by UUID NULL REFERENCES public.app_users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_hr_branch_transfer_history_user
    ON public.hr_branch_transfer_history (user_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_hr_branch_transfer_history_created
    ON public.hr_branch_transfer_history (created_at DESC);

ALTER TABLE public.hr_branch_transfer_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.hr_branch_transfer_history FROM anon, authenticated;
GRANT ALL ON public.hr_branch_transfer_history TO service_role;

DROP POLICY IF EXISTS "service_role_full_access_hr_branch_transfer_history" ON public.hr_branch_transfer_history;
CREATE POLICY "service_role_full_access_hr_branch_transfer_history"
    ON public.hr_branch_transfer_history
    FOR ALL
    TO service_role
    USING (TRUE)
    WITH CHECK (TRUE);

-- 5. Atomic Bulk Officer Portfolio Transfer / Swap (Single-Statement CASE Swap)
CREATE OR REPLACE FUNCTION public.execute_officer_portfolio_transfer(
    p_mode TEXT,
    p_branch_id UUID,
    p_from_officer_id UUID,
    p_to_officer_id UUID,
    p_include_ungrouped BOOLEAN DEFAULT TRUE,
    p_actor_id UUID DEFAULT NULL,
    p_reason TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_mode TEXT := UPPER(TRIM(COALESCE(p_mode, '')));
    v_open_statuses TEXT[] := ARRAY[
        'Active', 'ACTIVE', 'Approved', 'APPROVED', 'Pending', 'PENDING', 'Defaulter', 'DEFAULTER'
    ];
    v_from_valid INTEGER := 0;
    v_to_valid INTEGER := 0;
    v_groups_updated INTEGER := 0;
    v_clients_updated INTEGER := 0;
    v_memberships_updated INTEGER := 0;
    v_loans_updated INTEGER := 0;
    v_now TIMESTAMPTZ := NOW();
BEGIN
    IF v_mode NOT IN ('TRANSFER', 'SWAP') THEN
        RAISE EXCEPTION 'Invalid portfolio operation mode: %. Must be TRANSFER or SWAP.', COALESCE(p_mode, '');
    END IF;

    IF p_branch_id IS NULL THEN
        RAISE EXCEPTION 'Target operational branch_id is required.';
    END IF;

    IF p_from_officer_id IS NULL OR p_to_officer_id IS NULL OR p_from_officer_id = p_to_officer_id THEN
        RAISE EXCEPTION 'Two distinct active Credit Officers in the same branch are required.';
    END IF;

    SELECT COUNT(*) INTO v_from_valid
    FROM public.app_users u
    JOIN public.user_roles ur ON ur.user_id = u.id
    JOIN public.roles r ON r.role_id = ur.role_id
    WHERE u.id = p_from_officer_id
      AND u.branch_id = p_branch_id
      AND COALESCE(u.is_active, TRUE) = TRUE
      AND COALESCE(u.is_deleted, FALSE) = FALSE
      AND LOWER(TRIM(r.name)) IN ('credit officer', 'co', 'officer', 'field officer');

    IF v_from_valid = 0 THEN
        RAISE EXCEPTION 'Source Credit Officer is inactive, deleted, or not assigned to the selected branch.';
    END IF;

    SELECT COUNT(*) INTO v_to_valid
    FROM public.app_users u
    JOIN public.user_roles ur ON ur.user_id = u.id
    JOIN public.roles r ON r.role_id = ur.role_id
    WHERE u.id = p_to_officer_id
      AND u.branch_id = p_branch_id
      AND COALESCE(u.is_active, TRUE) = TRUE
      AND COALESCE(u.is_deleted, FALSE) = FALSE
      AND LOWER(TRIM(r.name)) IN ('credit officer', 'co', 'officer', 'field officer');

    IF v_to_valid = 0 THEN
        RAISE EXCEPTION 'Destination Credit Officer is inactive, deleted, or not assigned to the selected branch.';
    END IF;

    IF v_mode = 'TRANSFER' THEN
        -- Update groups first
        UPDATE public.groups
        SET officer_id = p_to_officer_id,
            updated_at = v_now
        WHERE branch_id = p_branch_id
          AND officer_id = p_from_officer_id
          AND COALESCE(is_deleted, FALSE) = FALSE;
        GET DIAGNOSTICS v_groups_updated = ROW_COUNT;

        -- Update active memberships (before client/group mismatch)
        UPDATE public.client_memberships cm
        SET officer_id = p_to_officer_id
        WHERE cm.end_date IS NULL
          AND cm.officer_id = p_from_officer_id
          AND (
              cm.branch_id = p_branch_id
              OR cm.group_id IN (SELECT g.group_id FROM public.groups g WHERE g.branch_id = p_branch_id)
              OR cm.client_id IN (SELECT c.client_id FROM public.clients c WHERE c.branch_id = p_branch_id)
          )
          AND (p_include_ungrouped IS TRUE OR cm.group_id IS NOT NULL);
        GET DIAGNOSTICS v_memberships_updated = ROW_COUNT;

        -- Update clients
        UPDATE public.clients c
        SET officer_id = p_to_officer_id,
            updated_at = v_now
        WHERE c.branch_id = p_branch_id
          AND c.officer_id = p_from_officer_id
          AND COALESCE(c.is_deleted, FALSE) = FALSE
          AND (p_include_ungrouped IS TRUE OR c.group_id IS NOT NULL);
        GET DIAGNOSTICS v_clients_updated = ROW_COUNT;

        -- Update only open / non-terminal loans (historical completed/written-off loans stay intact)
        UPDATE public.loans l
        SET officer_id = p_to_officer_id,
            updated_at = v_now
        WHERE l.branch_id = p_branch_id
          AND l.officer_id = p_from_officer_id
          AND l.status = ANY(v_open_statuses)
          AND COALESCE(l.is_deleted, FALSE) = FALSE
          AND (
              p_include_ungrouped IS TRUE
              OR l.client_id IN (
                  SELECT c.client_id FROM public.clients c
                  WHERE c.branch_id = p_branch_id AND c.group_id IS NOT NULL AND COALESCE(c.is_deleted, FALSE) = FALSE
              )
          );
        GET DIAGNOSTICS v_loans_updated = ROW_COUNT;

    ELSE
        -- Single-statement atomic SWAP using CASE so CO1 and CO2 portfolios never collide
        UPDATE public.groups
        SET officer_id = CASE
                WHEN officer_id = p_from_officer_id THEN p_to_officer_id
                ELSE p_from_officer_id
            END,
            updated_at = v_now
        WHERE branch_id = p_branch_id
          AND officer_id IN (p_from_officer_id, p_to_officer_id)
          AND COALESCE(is_deleted, FALSE) = FALSE;
        GET DIAGNOSTICS v_groups_updated = ROW_COUNT;

        UPDATE public.client_memberships cm
        SET officer_id = CASE
                WHEN cm.officer_id = p_from_officer_id THEN p_to_officer_id
                ELSE p_from_officer_id
            END
        WHERE cm.end_date IS NULL
          AND cm.officer_id IN (p_from_officer_id, p_to_officer_id)
          AND (
              cm.branch_id = p_branch_id
              OR cm.group_id IN (SELECT g.group_id FROM public.groups g WHERE g.branch_id = p_branch_id)
              OR cm.client_id IN (SELECT c.client_id FROM public.clients c WHERE c.branch_id = p_branch_id)
          )
          AND (p_include_ungrouped IS TRUE OR cm.group_id IS NOT NULL);
        GET DIAGNOSTICS v_memberships_updated = ROW_COUNT;

        UPDATE public.clients c
        SET officer_id = CASE
                WHEN c.officer_id = p_from_officer_id THEN p_to_officer_id
                ELSE p_from_officer_id
            END,
            updated_at = v_now
        WHERE c.branch_id = p_branch_id
          AND c.officer_id IN (p_from_officer_id, p_to_officer_id)
          AND COALESCE(c.is_deleted, FALSE) = FALSE
          AND (p_include_ungrouped IS TRUE OR c.group_id IS NOT NULL);
        GET DIAGNOSTICS v_clients_updated = ROW_COUNT;

        UPDATE public.loans l
        SET officer_id = CASE
                WHEN l.officer_id = p_from_officer_id THEN p_to_officer_id
                ELSE p_from_officer_id
            END,
            updated_at = v_now
        WHERE l.branch_id = p_branch_id
          AND l.officer_id IN (p_from_officer_id, p_to_officer_id)
          AND l.status = ANY(v_open_statuses)
          AND COALESCE(l.is_deleted, FALSE) = FALSE
          AND (
              p_include_ungrouped IS TRUE
              OR l.client_id IN (
                  SELECT c.client_id FROM public.clients c
                  WHERE c.branch_id = p_branch_id AND c.group_id IS NOT NULL AND COALESCE(c.is_deleted, FALSE) = FALSE
              )
          );
        GET DIAGNOSTICS v_loans_updated = ROW_COUNT;
    END IF;

    RETURN jsonb_build_object(
        'mode', v_mode,
        'branch_id', p_branch_id,
        'from_officer_id', p_from_officer_id,
        'to_officer_id', p_to_officer_id,
        'groups_updated', v_groups_updated,
        'clients_updated', v_clients_updated,
        'memberships_updated', v_memberships_updated,
        'loans_updated', v_loans_updated
    );
END;
$$;

REVOKE ALL ON FUNCTION public.execute_officer_portfolio_transfer(TEXT, UUID, UUID, UUID, BOOLEAN, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.execute_officer_portfolio_transfer(TEXT, UUID, UUID, UUID, BOOLEAN, UUID, TEXT) TO service_role;
