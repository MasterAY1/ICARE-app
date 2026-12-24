-- database/migrations/phase28_ledger_integrity_rpc.sql
-- BIA-PHASE28-ADMIN-DASHBOARD-REDESIGN
-- Read-only aggregate RPC replacing full-table Python scan of financial_ledger_entries.

CREATE OR REPLACE FUNCTION public.get_ledger_integrity_summary()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT jsonb_build_object(
        'total_entries', COUNT(*)::bigint,
        'total_debits', COALESCE(SUM(CASE WHEN LOWER(side) = 'debit' THEN amount ELSE 0 END), 0)::numeric(18, 2),
        'total_credits', COALESCE(SUM(CASE WHEN LOWER(side) = 'credit' THEN amount ELSE 0 END), 0)::numeric(18, 2),
        'variance', ABS(
            COALESCE(SUM(CASE WHEN LOWER(side) = 'debit' THEN amount ELSE 0 END), 0) -
            COALESCE(SUM(CASE WHEN LOWER(side) = 'credit' THEN amount ELSE 0 END), 0)
        )::numeric(18, 2),
        'is_balanced', ABS(
            COALESCE(SUM(CASE WHEN LOWER(side) = 'debit' THEN amount ELSE 0 END), 0) -
            COALESCE(SUM(CASE WHEN LOWER(side) = 'credit' THEN amount ELSE 0 END), 0)
        ) < 0.01
    )
    FROM public.financial_ledger_entries;
$$;

REVOKE ALL ON FUNCTION public.get_ledger_integrity_summary() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_ledger_integrity_summary() TO authenticated, service_role;
