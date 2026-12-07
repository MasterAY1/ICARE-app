-- =============================================================================
-- ICARE Phase 22 Migration (BIA-SYS-HO-001, Option 1 — Stage 1 Additive)
-- Head Office Controlling Unit Separation, Organizational Scopes & Roles
-- =============================================================================

-- 1. Create dedicated controlling unit registry (Head Office is NOT a branch)
CREATE TABLE IF NOT EXISTS public.head_office_units (
    unit_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    code TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL UNIQUE,
    description TEXT,
    is_controlling_unit BOOLEAN NOT NULL DEFAULT true,
    is_active BOOLEAN NOT NULL DEFAULT true,
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.head_office_units ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.head_office_units FROM anon, authenticated;
GRANT ALL ON public.head_office_units TO service_role;

DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'head_office_units'
          AND policyname = 'service_role_all_head_office_units'
    ) THEN
        CREATE POLICY service_role_all_head_office_units
            ON public.head_office_units
            FOR ALL
            TO service_role
            USING (true)
            WITH CHECK (true);
    END IF;
END
$do$;

INSERT INTO public.head_office_units (
    unit_id, code, name, description, is_controlling_unit, is_active, sort_order
) VALUES
    ('10000000-0000-4000-8000-000000000001', 'HO-EXEC', 'Executive Office', 'Board directors and executive leadership oversight', true, true, 1),
    ('10000000-0000-4000-8000-000000000002', 'HO-ADMIN', 'System Administration', 'Global system administration and governance control', true, true, 2),
    ('10000000-0000-4000-8000-000000000003', 'HO-AUDIT', 'Internal Audit', 'Independent read-only audit and compliance verification', true, true, 3),
    ('10000000-0000-4000-8000-000000000004', 'HO-PROC', 'Procurement & Assets', 'Central catalog, supplier pricing, and asset distribution', true, true, 4),
    ('10000000-0000-4000-8000-000000000005', 'HO-HR', 'Human Resources', 'Staff directory, provisioning, closures, and workforce records', true, true, 5),
    ('10000000-0000-4000-8000-000000000006', 'HO-FIN', 'Finance & Accounts', 'Corporate finance and treasury oversight unit', true, true, 6),
    ('10000000-0000-4000-8000-000000000007', 'HO-OPS', 'Regional Supervision', 'Area Managers supervising assigned operational branches', true, true, 7)
ON CONFLICT (code) DO NOTHING;

-- 2. Seed missing corporate controlling roles in public.roles (idempotent)
INSERT INTO public.roles (role_id, name, description, created_at, updated_at)
SELECT '8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e01', 'Director', 'Read-only executive oversight across all operational branches', NOW(), NOW()
WHERE NOT EXISTS (SELECT 1 FROM public.roles WHERE LOWER(TRIM(name)) = 'director');

INSERT INTO public.roles (role_id, name, description, created_at, updated_at)
SELECT '8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e02', 'Auditor', 'Read-only internal audit oversight across audit ledgers, cashbooks, portfolios, and reports', NOW(), NOW()
WHERE NOT EXISTS (SELECT 1 FROM public.roles WHERE LOWER(TRIM(name)) = 'auditor');

INSERT INTO public.roles (role_id, name, description, created_at, updated_at)
SELECT '8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e03', 'HR', 'Head Office Human Resources managing staff provisioning, closures, and workforce logs', NOW(), NOW()
WHERE NOT EXISTS (SELECT 1 FROM public.roles WHERE LOWER(TRIM(name)) = 'hr');

-- 3. Segregate legacy non-operational Head Office row in public.branches
ALTER TABLE public.branches
    ADD COLUMN IF NOT EXISTS is_operational BOOLEAN NOT NULL DEFAULT true;

UPDATE public.branches
SET is_operational = false,
    updated_at = NOW()
WHERE branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d'
   OR UPPER(COALESCE(code, '')) = 'HO'
   OR LOWER(TRIM(name)) IN ('head office', 'headquarters', 'headoffice');

CREATE INDEX IF NOT EXISTS idx_branches_is_operational
    ON public.branches (is_operational)
    WHERE is_operational = true;

-- 4. Extend public.app_users with org_scope and head_office_unit_id FK
ALTER TABLE public.app_users
    ADD COLUMN IF NOT EXISTS org_scope TEXT NOT NULL DEFAULT 'BRANCH';

ALTER TABLE public.app_users
    ADD COLUMN IF NOT EXISTS head_office_unit_id UUID REFERENCES public.head_office_units(unit_id);

DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'app_users_org_scope_check'
    ) THEN
        ALTER TABLE public.app_users
            ADD CONSTRAINT app_users_org_scope_check
            CHECK (org_scope IN ('HEAD_OFFICE', 'AREA', 'BRANCH'));
    END IF;
END
$do$;

-- 5. Deterministic backfill of existing users based on authoritative role assignment
WITH role_mapping AS (
    SELECT
        ur.user_id,
        LOWER(TRIM(r.name)) AS role_lower
    FROM public.user_roles ur
    JOIN public.roles r ON r.role_id = ur.role_id
)
UPDATE public.app_users u
SET
    org_scope = CASE
        WHEN rm.role_lower IN ('super admin', 'admin', 'director', 'auditor', 'procurement officer', 'hr') THEN 'HEAD_OFFICE'
        WHEN rm.role_lower = 'area manager' THEN 'AREA'
        ELSE 'BRANCH'
    END,
    head_office_unit_id = CASE
        WHEN rm.role_lower = 'director' THEN '10000000-0000-4000-8000-000000000001'::uuid
        WHEN rm.role_lower IN ('super admin', 'admin') THEN '10000000-0000-4000-8000-000000000002'::uuid
        WHEN rm.role_lower = 'auditor' THEN '10000000-0000-4000-8000-000000000003'::uuid
        WHEN rm.role_lower = 'procurement officer' THEN '10000000-0000-4000-8000-000000000004'::uuid
        WHEN rm.role_lower = 'hr' THEN '10000000-0000-4000-8000-000000000005'::uuid
        WHEN rm.role_lower = 'area manager' THEN '10000000-0000-4000-8000-000000000007'::uuid
        ELSE NULL
    END,
    branch_id = CASE
        WHEN rm.role_lower IN ('super admin', 'admin', 'director', 'auditor', 'procurement officer', 'hr', 'area manager') THEN NULL
        ELSE u.branch_id
    END,
    updated_at = NOW()
FROM role_mapping rm
WHERE u.id = rm.user_id;

DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint WHERE conname = 'app_users_org_assignment_check'
    ) THEN
        ALTER TABLE public.app_users
            ADD CONSTRAINT app_users_org_assignment_check
            CHECK (
                (org_scope = 'BRANCH' AND branch_id IS NOT NULL AND head_office_unit_id IS NULL)
                OR (org_scope IN ('HEAD_OFFICE', 'AREA') AND branch_id IS NULL AND head_office_unit_id IS NOT NULL)
            );
    END IF;
END
$do$;

CREATE INDEX IF NOT EXISTS idx_app_users_org_scope
    ON public.app_users (org_scope);

CREATE INDEX IF NOT EXISTS idx_app_users_ho_unit_id
    ON public.app_users (head_office_unit_id)
    WHERE head_office_unit_id IS NOT NULL;

-- 6. Migrate legacy HO holiday closure to Global closure (branch_id IS NULL)
UPDATE public.branch_closures
SET branch_id = NULL
WHERE id = 'cd980c1b-785f-4da7-9804-9b973abbf5c8'
  AND branch_id = '1a3b5c7d-9e0f-4a2b-8c4d-6e8f0a2b4c6d';

-- 7. Dedicated Head Office catalog price audit table (decouples from branch stock movements)
CREATE TABLE IF NOT EXISTS public.asset_catalog_price_audit (
    audit_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    item_id UUID NOT NULL REFERENCES public.asset_catalog_items(item_id),
    head_office_unit_id UUID REFERENCES public.head_office_units(unit_id),
    action_type TEXT NOT NULL DEFAULT 'PRICE_UPDATE' CHECK (
        action_type IN ('CATALOG_CREATED', 'CATALOG_UPDATED', 'PRICE_UPDATE', 'BULK_PRICE_UPDATE')
    ),
    unit_cost_price NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    cash_and_carry_price NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    easy_buy_60d_price NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    easy_buy_120d_price NUMERIC(15, 2) NOT NULL DEFAULT 0.00,
    performed_by TEXT,
    remarks TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.asset_catalog_price_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.asset_catalog_price_audit FROM anon, authenticated;
GRANT ALL ON public.asset_catalog_price_audit TO service_role;

DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'asset_catalog_price_audit'
          AND policyname = 'service_role_all_asset_catalog_price_audit'
    ) THEN
        CREATE POLICY service_role_all_asset_catalog_price_audit
            ON public.asset_catalog_price_audit
            FOR ALL
            TO service_role
            USING (true)
            WITH CHECK (true);
    END IF;
END
$do$;

CREATE INDEX IF NOT EXISTS idx_asset_catalog_price_audit_item_created
    ON public.asset_catalog_price_audit (item_id, created_at DESC);

-- 8. Archive table for Stage 2 manual cleanup script
CREATE TABLE IF NOT EXISTS public.legacy_ho_branch_archive (
    archive_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    source_table TEXT NOT NULL,
    source_id UUID NOT NULL,
    row_snapshot JSONB NOT NULL,
    archived_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    notes TEXT
);

ALTER TABLE public.legacy_ho_branch_archive ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.legacy_ho_branch_archive FROM anon, authenticated;
GRANT ALL ON public.legacy_ho_branch_archive TO service_role;

DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename = 'legacy_ho_branch_archive'
          AND policyname = 'service_role_all_legacy_ho_branch_archive'
    ) THEN
        CREATE POLICY service_role_all_legacy_ho_branch_archive
            ON public.legacy_ho_branch_archive
            FOR ALL
            TO service_role
            USING (true)
            WITH CHECK (true);
    END IF;
END
$do$;

-- 9. Additive read-only organizational views
DO $do$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.views
        WHERE table_schema = 'public' AND table_name = 'v_operational_branches'
    ) THEN
        EXECUTE $view$
            CREATE VIEW public.v_operational_branches AS
            SELECT
                branch_id,
                zone_id,
                name,
                code,
                is_active,
                is_operational,
                meeting_days,
                working_days,
                cashbook_defaults,
                default_loan_products,
                officer_assignments,
                dormancy_threshold_days,
                created_at,
                updated_at
            FROM public.branches
            WHERE is_operational = true
        $view$;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.views
        WHERE table_schema = 'public' AND table_name = 'v_head_office_staff_directory'
    ) THEN
        EXECUTE $view$
            CREATE VIEW public.v_head_office_staff_directory AS
            SELECT
                u.id AS user_id,
                u.username,
                u.full_name,
                u.org_scope,
                r.name AS role_name,
                hou.unit_id AS head_office_unit_id,
                hou.code AS head_office_unit_code,
                hou.name AS head_office_unit_name,
                u.is_active,
                u.created_at,
                (
                    SELECT count(*)::int
                    FROM public.area_manager_assignments ama
                    WHERE ama.am_id = u.id
                ) AS assigned_branch_count
            FROM public.app_users u
            LEFT JOIN public.head_office_units hou ON hou.unit_id = u.head_office_unit_id
            LEFT JOIN public.user_roles ur ON ur.user_id = u.id
            LEFT JOIN public.roles r ON r.role_id = ur.role_id
            WHERE COALESCE(u.is_deleted, false) = false
              AND u.org_scope IN ('HEAD_OFFICE', 'AREA')
        $view$;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.views
        WHERE table_schema = 'public' AND table_name = 'v_organization_staff_directory'
    ) THEN
        EXECUTE $view$
            CREATE VIEW public.v_organization_staff_directory AS
            SELECT
                u.id AS user_id,
                u.username,
                u.full_name,
                u.org_scope,
                CASE
                    WHEN u.org_scope IN ('HEAD_OFFICE', 'AREA') THEN 'HEAD_OFFICE_UNIT'
                    ELSE 'BRANCH'
                END AS unit_type,
                COALESCE(hou.unit_id, b.branch_id) AS unit_id,
                COALESCE(hou.code, b.code) AS unit_code,
                COALESCE(hou.name, b.name) AS unit_name,
                b.branch_id,
                b.name AS branch_name,
                hou.unit_id AS head_office_unit_id,
                hou.name AS head_office_unit_name,
                r.name AS role_name,
                u.is_active,
                u.created_at
            FROM public.app_users u
            LEFT JOIN public.branches b ON b.branch_id = u.branch_id
            LEFT JOIN public.head_office_units hou ON hou.unit_id = u.head_office_unit_id
            LEFT JOIN public.user_roles ur ON ur.user_id = u.id
            LEFT JOIN public.roles r ON r.role_id = ur.role_id
            WHERE COALESCE(u.is_deleted, false) = false
        $view$;
    END IF;
END
$do$;
