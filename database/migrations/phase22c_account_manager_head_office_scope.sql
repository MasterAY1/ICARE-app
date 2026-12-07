-- =============================================================================
-- ICARE Phase 22C Migration (BIA-SYS-HO-001 Follow-up)
-- Elevates Account Manager / Accountant role to Head Office (HO-FIN: Finance & Accounts)
-- Branch Managers continue acting as branch-level account managers.
-- =============================================================================

UPDATE public.roles
SET description = 'Head Office Finance & Accounts manager overseeing multi-branch cashbooks, treasury, and financial reporting',
    updated_at = NOW()
WHERE role_id = 'd04a628a-789a-411d-b8aa-3dfc8296a2bf'
   OR LOWER(TRIM(name)) = 'account manager';

-- Idempotent backfill for any existing Account Manager / Accountant users
WITH acct_users AS (
    SELECT ur.user_id
    FROM public.user_roles ur
    JOIN public.roles r ON r.role_id = ur.role_id
    WHERE LOWER(TRIM(r.name)) IN ('account manager', 'accountant')
)
UPDATE public.app_users u
SET org_scope = 'HEAD_OFFICE',
    branch_id = NULL,
    head_office_unit_id = '10000000-0000-4000-8000-000000000006'::uuid,
    updated_at = NOW()
FROM acct_users au
WHERE u.id = au.user_id
  AND (
      u.org_scope IS DISTINCT FROM 'HEAD_OFFICE'
      OR u.branch_id IS NOT NULL
      OR u.head_office_unit_id IS DISTINCT FROM '10000000-0000-4000-8000-000000000006'::uuid
  );
