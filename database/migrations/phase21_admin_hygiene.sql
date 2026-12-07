-- =============================================================================
-- ICARE Phase 21 Database Hygiene Migration (BIA-ADMIN-SYS-002)
-- Run in Supabase SQL Editor after reviewing alongside phase20_system_control_and_product_rates.sql.
-- =============================================================================

-- 1. Seed missing 'Director' role in public.roles (idempotent)
INSERT INTO public.roles (role_id, name, description, created_at, updated_at)
SELECT
    gen_random_uuid(),
    'Director',
    'Read-only executive oversight role',
    NOW(),
    NOW()
WHERE NOT EXISTS (
    SELECT 1 FROM public.roles WHERE LOWER(name) = 'director'
);

-- =============================================================================
-- OPTIONAL STORAGE HARDENING (Uncomment and verify desired max byte limit first)
-- =============================================================================
-- Set 5 MB max file upload size on private client-ids bucket (matches user-avatars):
-- UPDATE storage.buckets
-- SET file_size_limit = 5242880
-- WHERE id = 'client-ids' AND file_size_limit IS NULL;

-- =============================================================================
-- OPTIONAL POSTGREST ACCESS TO audit.* VIEWS (If direct Supabase schema exposure needed)
-- By default PostgREST only exposes 'public' and Virtual Audit Ledgers live in AuditLedgerScreen.
-- =============================================================================
-- GRANT USAGE ON SCHEMA audit TO service_role;
-- GRANT SELECT ON ALL TABLES IN SCHEMA audit TO service_role;
-- Also add 'audit' to Supabase Dashboard -> Project Settings -> API -> Exposed Schemas if desired.

-- =============================================================================
-- MANUAL LIVE HYGIENE CHECKLIST (Do NOT run blindly without owner sign-off!)
-- 1. Ensure database/migrations/phase20_system_control_and_product_rates.sql has been applied.
-- 2. Align Sagamu 1 cashbook_defaults.business_date (currently 2026-12-03 vs 2026-11-27 elsewhere)
--    using System Control -> System Maintenance -> Dates & EOD -> Shift Date.
-- 3. Capitalize 'omitoro' -> 'Omitoro' using System Control -> Branches & System -> Branch Setup.
-- 4. Link unzoned branches (Ibadan, Ikorodu, Kola, Ogijo, omitoro, Sagamu 1) to supervisory zones
--    using System Control -> Branches & System -> Branch Setup.
-- 5. Populate unit_cost_price across catalog SKUs via System Control -> Procurement -> Bulk Update Costs.
-- 6. Only after confirming zero codebase/script dependencies:
--    -- DROP TABLE IF EXISTS public.audit_log;
--    -- DROP FUNCTION IF EXISTS public.realign_ibadan_monday();
-- =============================================================================
