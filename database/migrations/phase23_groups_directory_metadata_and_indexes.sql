-- =============================================================================
-- ICARE Phase 23 Migration (BIA-BM-GROUPS-001 Rev 2)
-- Branch-Level Groups & Members Directory Metadata + Performance Indexes
-- 1. Adds normalized leader_client_id FK and meeting_location to public.groups
-- 2. Safely backfills leader_client_id strictly on unique exact name match
-- 3. Adds non-destructive lookup indexes for groups and clients
-- =============================================================================

ALTER TABLE public.groups
    ADD COLUMN IF NOT EXISTS leader_client_id UUID REFERENCES public.clients(client_id);

ALTER TABLE public.groups
    ADD COLUMN IF NOT EXISTS meeting_location TEXT;

WITH exact_unique_matches AS (
    SELECT
        g.group_id,
        (ARRAY_AGG(c.client_id))[1] AS matched_client_id
    FROM public.groups g
    JOIN public.clients c
      ON c.group_id = g.group_id
     AND COALESCE(c.is_deleted, false) = false
     AND LOWER(TRIM(c.name)) = LOWER(TRIM(g.leader_name))
    WHERE COALESCE(g.is_deleted, false) = false
      AND g.leader_client_id IS NULL
      AND g.leader_name IS NOT NULL
      AND TRIM(g.leader_name) <> ''
    GROUP BY g.group_id
    HAVING COUNT(*) = 1
)
UPDATE public.groups g
SET leader_client_id = m.matched_client_id,
    updated_at = NOW()
FROM exact_unique_matches m
WHERE g.group_id = m.group_id
  AND g.leader_client_id IS NULL;

CREATE INDEX IF NOT EXISTS idx_groups_branch_active
    ON public.groups (branch_id)
    WHERE COALESCE(is_deleted, false) = false;

CREATE INDEX IF NOT EXISTS idx_groups_officer_id
    ON public.groups (officer_id);

CREATE INDEX IF NOT EXISTS idx_groups_leader_client_id
    ON public.groups (leader_client_id)
    WHERE leader_client_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_clients_group_id
    ON public.clients (group_id);
