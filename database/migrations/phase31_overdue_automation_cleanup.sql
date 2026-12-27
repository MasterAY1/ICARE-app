-- =============================================================================
-- PHASE 31: OVERDUE AUTOMATION CLEANUP (BIA-SYS-OVERDUE-003)
-- =============================================================================
-- Retires the obsolete, unused public.calculate_overdue Postgres function that
-- used raw calendar-day arithmetic (CURRENT_DATE - p_start_date) instead of the
-- authoritative loan_schedule amortization table, holiday/closure shifts, and
-- Monthly month-end grace rules enforced by ScheduleService.
--
-- Note: Saved in repository only. Apply manually in Supabase SQL Editor when
-- ready; no live database mutation is executed automatically.
-- =============================================================================

DROP FUNCTION IF EXISTS public.calculate_overdue(date, text, numeric, numeric);
