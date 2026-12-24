-- Phase 30: Lightweight aggregate RPC for branch-level General Ledger control balances.
-- Prevents full-table Python scans over public.financial_ledger_entries in Auditor Command Summary.

CREATE OR REPLACE FUNCTION public.get_branch_control_gl_balances()
RETURNS TABLE (
  branch_id uuid,
  account_code text,
  total_debit numeric,
  total_credit numeric
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    fle.branch_id,
    fle.account_code::text,
    COALESCE(SUM(CASE WHEN LOWER(fle.side) = 'debit' THEN fle.amount ELSE 0 END), 0) AS total_debit,
    COALESCE(SUM(CASE WHEN LOWER(fle.side) = 'credit' THEN fle.amount ELSE 0 END), 0) AS total_credit
  FROM public.financial_ledger_entries fle
  WHERE fle.branch_id IS NOT NULL
  GROUP BY fle.branch_id, fle.account_code;
$$;

GRANT EXECUTE ON FUNCTION public.get_branch_control_gl_balances() TO authenticated, service_role;
