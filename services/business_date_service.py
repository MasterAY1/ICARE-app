import uuid
from datetime import date, datetime, timedelta, timezone
from typing import Optional
from interfaces.unit_of_work import UnitOfWork
try:
    from zoneinfo import ZoneInfo
except ImportError:
    ZoneInfo = None

import holidays

def get_nigerian_holidays(years=None):
    """
    Authoritative Nigerian public holiday provider with operational calendar overrides.
    Disables automatic observed substitute holidays (Admin locks branches manually when needed)
    and purges unobserved estimated lunar dates where MFI business operations are active.
    """
    h = holidays.NG(years=years, observed=False) if years else holidays.Nigeria(observed=False)
    unobserved_estimated_holidays = [
        date(2026, 8, 26),  # Id el Maulud (estimated) - Active business day per MFI operations
    ]
    for d in unobserved_estimated_holidays:
        if d in h:
            del h[d]
    return h

ng_holidays = get_nigerian_holidays()

class BusinessDateService:
    _operational_cache = {}

    @staticmethod
    def get_branch_closures(uow: UnitOfWork, branch_name_or_id: Optional[str] = None) -> list[tuple[date, date, str]]:
        """
        Loads active closure windows from public.branch_closures as 3-tuples:
        (start_date, end_date, reason).
        Includes system-wide (branch_id IS NULL) and branch-specific closures.
        """
        closures: list[tuple[date, date, str]] = []
        try:
            b_id = None
            if branch_name_or_id:
                b_str = str(branch_name_or_id).strip()
                if len(b_str) == 36 and b_str.count("-") == 4:
                    b_id = b_str
                else:
                    res_b = uow.client.table("branches").select("branch_id").eq("name", b_str).execute()
                    if res_b.data:
                        b_id = res_b.data[0]["branch_id"]

            q = uow.client.table("branch_closures").select("start_date, end_date, reason, branch_id")
            if b_id:
                q = q.or_(f"branch_id.is.null,branch_id.eq.{b_id}")
            else:
                q = q.is_("branch_id", "null")
            res = q.execute()
            for row in (res.data or []):
                s_raw = row.get("start_date")
                e_raw = row.get("end_date")
                if not s_raw:
                    continue
                s_dt = date.fromisoformat(str(s_raw)[:10])
                e_dt = date.fromisoformat(str(e_raw)[:10]) if e_raw else s_dt
                closures.append((s_dt, e_dt, row.get("reason") or "Branch Closure"))
        except Exception:
            pass
        return closures

    @staticmethod
    def expand_closure_dates(closures: Optional[list]) -> list[date]:
        """
        Expands (start_date, end_date, reason) closure tuples or discrete dates
        into a flat list of closed date objects for LoanProductEngine schedules.
        """
        dates_out: list[date] = []
        for item in (closures or []):
            if isinstance(item, date):
                dates_out.append(item)
            elif isinstance(item, (tuple, list)) and len(item) >= 2:
                s_dt = item[0] if isinstance(item[0], date) else date.fromisoformat(str(item[0])[:10])
                e_dt = item[1] if isinstance(item[1], date) else date.fromisoformat(str(item[1])[:10])
                curr = s_dt
                while curr <= e_dt:
                    dates_out.append(curr)
                    curr += timedelta(days=1)
        return dates_out

    @classmethod
    def invalidate_operational_cache(
        cls,
        branch_name_or_id: Optional[str] = None,
        target_date: Optional[date] = None,
    ) -> None:
        """
        Clears cached operational open/closed status after Day Close, Business Date shift,
        branch closure updates, or Area Lock changes so closed-day restrictions take effect immediately.
        """
        if not branch_name_or_id and not target_date:
            cls._operational_cache.clear()
            return
        target_iso = target_date.isoformat() if target_date and hasattr(target_date, "isoformat") else (str(target_date)[:10] if target_date else None)
        branch_key = str(branch_name_or_id).strip().lower() if branch_name_or_id else None
        keys_to_drop = [
            k for k in list(cls._operational_cache.keys())
            if (target_iso is None or k[1] == target_iso)
            and (branch_key is None or k[0] == branch_key or k[0] == "" or len(k[0]) > 0)
        ]
        # Clear any matching date entries (since cache key may store branch name OR branch UUID)
        for k in keys_to_drop:
            cls._operational_cache.pop(k, None)

    @staticmethod
    def is_working_day(target_date: date, custom_closures: Optional[list] = None) -> tuple[bool, str]:
        """
        Checks if target_date is a working day (returns True if valid, False + reason if weekend/holiday/closure).
        """
        if custom_closures is None:
            custom_closures = []

        if target_date.weekday() >= 5:
            day_name = "Saturday" if target_date.weekday() == 5 else "Sunday"
            return False, f"{day_name} is a weekend (non-working day)"

        if target_date in ng_holidays:
            holiday_name = ng_holidays.get(target_date)
            return False, f"{target_date.isoformat()} is a public holiday ({holiday_name})"

        for s_date, e_date, reason in custom_closures:
            if s_date <= target_date <= e_date:
                return False, f"{target_date.isoformat()} falls within branch closure ({reason})"

        return True, "Valid working day"

    @staticmethod
    def is_date_closed(uow: UnitOfWork, branch_name_or_id: str, target_date: date) -> bool:
        """
        Checks if a given date is marked as Closed/Verified for the specified branch.
        """
        if not branch_name_or_id or not target_date:
            return False
        try:
            p_date_str = target_date.isoformat() if hasattr(target_date, 'isoformat') else str(target_date)
            b_id = branch_name_or_id
            if len(str(branch_name_or_id)) < 36 or not str(branch_name_or_id).count("-") == 4:
                res_b = uow.client.table("branches").select("branch_id").eq("name", branch_name_or_id).execute()
                if res_b.data:
                    b_id = res_b.data[0]["branch_id"]
            
            res = uow.client.table("master_cashbook").select("status").eq("branch_id", b_id).eq("date", p_date_str).execute()
            if res.data and res.data[0].get("status") in ["Closed", "Verified"]:
                return True
        except Exception:
            pass
        return False

    @classmethod
    def is_operational_open(cls, uow: UnitOfWork, branch_name_or_id: str, target_date: date) -> tuple[bool, str]:
        """
        Unified check for operational activity on target_date:
        1. Weekend Check (Saturday / Sunday)
        2. Nigerian Public Holiday Check
        3. Emergency Branch Closure (AM / Admin / BM)
        4. Day Close Freeze (EOD Closed in master_cashbook)
        Returns (is_open: bool, reason: str)
        """
        if not target_date:
            return True, "Valid date"
        
        target_d = target_date.date() if hasattr(target_date, 'date') and not isinstance(target_date, date) else target_date
        today_wat = cls.get_nigeria_today()

        # 0. Strict Future-Date Block & Live Non-Working Day Freeze (Nigeria WAT)
        if target_d > today_wat:
            return (False, f"Future operational date ({target_d.isoformat()}) cannot be posted before {today_wat.isoformat()}")

        if today_wat.weekday() >= 5:
            day_name = "Saturday" if today_wat.weekday() == 5 else "Sunday"
            return (False, f"Operations are closed today ({day_name}, {today_wat.isoformat()} — weekend non-working day)")

        if target_d != today_wat:
            today_closures = cls.get_branch_closures(uow, branch_name_or_id) if uow else []
            today_work, today_reason = cls.is_working_day(today_wat, custom_closures=today_closures)
            if not today_work:
                return (False, f"Operations are closed today ({today_reason})")

        cache_key = (str(branch_name_or_id).strip().lower() if branch_name_or_id else "", target_d.isoformat())
        if cache_key in cls._operational_cache:
            return cls._operational_cache[cache_key]

        # 1. Weekend Check
        if target_d.weekday() >= 5:
            day_name = "Saturday" if target_d.weekday() == 5 else "Sunday"
            res = (False, f"{day_name} is a weekend (non-working day)")
            cls._operational_cache[cache_key] = res
            return res

        # 2. Public Holiday Check
        if target_d in ng_holidays:
            holiday_name = ng_holidays.get(target_d)
            res = (False, f"{target_d.isoformat()} is a public holiday ({holiday_name})")
            cls._operational_cache[cache_key] = res
            return res

        # 3. Emergency Branch Closure Check
        if branch_name_or_id:
            try:
                b_id = branch_name_or_id
                if len(str(branch_name_or_id)) < 36 or not str(branch_name_or_id).count("-") == 4:
                    res_b = uow.client.table("branches").select("branch_id").eq("name", branch_name_or_id).execute()
                    if res_b.data:
                        b_id = res_b.data[0]["branch_id"]
                
                target_str = target_d.isoformat()
                q_cl = uow.client.table("branch_closures").select("*") \
                    .lte("start_date", target_str).gte("end_date", target_str)
                if b_id:
                    q_cl = q_cl.or_(f"branch_id.is.null,branch_id.eq.{b_id}")
                res_cl = q_cl.execute()
                cl_rows = getattr(res_cl, "data", None)
                if isinstance(cl_rows, list) and cl_rows:
                    c_reason = cl_rows[0].get("reason") or "Emergency closure"
                    res = (False, f"Branch is closed due to emergency closure ({c_reason})")
                    cls._operational_cache[cache_key] = res
                    return res
            except Exception:
                pass

        # 4. Day Close Freeze Check
        if branch_name_or_id:
            if BusinessDateService.is_date_closed(uow, branch_name_or_id, target_d):
                res = (False, f"Business day {target_d.isoformat()} has already been closed by Branch Manager")
                cls._operational_cache[cache_key] = res
                return res

            # 5. Area Lock Regional Freeze Check
            try:
                target_str = target_d.isoformat()
                b_id = branch_name_or_id
                if len(str(branch_name_or_id)) < 36 or str(branch_name_or_id).count("-") != 4:
                    res_b = uow.client.table("branches").select("branch_id").eq("name", branch_name_or_id).execute()
                    if res_b.data:
                        b_id = res_b.data[0]["branch_id"]
                if b_id:
                    res_al = uow.client.table("area_eod_confirmations").select("status").eq("branch_id", b_id).eq("closure_date", target_str).execute()
                    if res_al.data and res_al.data[0].get("status") == "AREA_LOCKED":
                        res = (False, f"Operations for {target_str} are sealed and locked under Area Manager regional lock.")
                        cls._operational_cache[cache_key] = res
                        return res
            except Exception:
                pass

        res = (True, "Operational business day is open")
        cls._operational_cache[cache_key] = res
        return res

    @classmethod
    def can_execute_eod_close(cls, uow: UnitOfWork, branch_name_or_id: str, target_date: date) -> tuple[bool, str, bool]:
        """
        Determines whether Branch Manager EOD Day Close (or Catch-Up Day Close) may execute
        for target_date. Returns (allowed: bool, reason: str, already_closed: bool).

        Unlike is_operational_open(), past working days (target_date < today_wat) remain
        eligible for Catch-Up Day Close even if today_wat is a weekend, public holiday, or
        branch closure.
        """
        if not target_date:
            return (False, "Invalid target date", False)

        target_d = target_date.date() if hasattr(target_date, "date") and not isinstance(target_date, date) else target_date
        today_wat = cls.get_nigeria_today()

        if target_d > today_wat:
            return (False, f"Future operational date ({target_d.isoformat()}) cannot be closed before {today_wat.isoformat()}", False)

        closures = cls.get_branch_closures(uow, branch_name_or_id) if (uow and branch_name_or_id) else []
        is_work, work_reason = cls.is_working_day(target_d, custom_closures=closures)
        if not is_work:
            return (False, work_reason, False)

        if branch_name_or_id:
            if cls.is_date_closed(uow, branch_name_or_id, target_d):
                return (False, f"Business day {target_d.isoformat()} has already been closed by Branch Manager", True)

            try:
                target_str = target_d.isoformat()
                b_id = cls._resolve_branch_id(uow, branch_name_or_id)
                if b_id:
                    res_al = uow.client.table("area_eod_confirmations").select("status").eq("branch_id", b_id).eq("closure_date", target_str).execute()
                    if res_al.data and res_al.data[0].get("status") == "AREA_LOCKED":
                        return (False, f"Operations for {target_str} are sealed and locked under Area Manager regional lock.", True)
            except Exception:
                pass

        return (True, "Eligible for EOD Day Close", False)

    @staticmethod
    def get_next_working_day(target_date: date, custom_closures: Optional[list] = None) -> date:
        """
        Advances target_date until a valid working day is reached.
        """
        curr = target_date
        while True:
            is_valid, _ = BusinessDateService.is_working_day(curr, custom_closures)
            if is_valid:
                return curr
            curr += timedelta(days=1)

    @staticmethod
    def get_previous_working_day(target_date: date, custom_closures: Optional[list] = None) -> date:
        """
        Steps target_date backward until a valid working day is reached.
        """
        curr = target_date - timedelta(days=1)
        while True:
            is_valid, _ = BusinessDateService.is_working_day(curr, custom_closures)
            if is_valid:
                return curr
            curr -= timedelta(days=1)

    @staticmethod
    def _nigeria_tz():
        if ZoneInfo is not None:
            try:
                return ZoneInfo("Africa/Lagos")
            except Exception:
                pass
        return timezone(timedelta(hours=1), name="WAT")

    @classmethod
    def get_nigeria_now(cls) -> datetime:
        """Returns current wall-clock datetime in Nigeria (Africa/Lagos, UTC+1)."""
        return datetime.now(cls._nigeria_tz())

    @classmethod
    def get_nigeria_today(cls) -> date:
        """Returns authoritative current calendar date in Nigeria (Africa/Lagos, UTC+1)."""
        return cls.get_nigeria_now().date()

    @staticmethod
    def _resolve_branch_id(uow: UnitOfWork, branch_name_or_id: Optional[str]) -> Optional[str]:
        """Resolves a branch UUID from a branch name or UUID string."""
        if not branch_name_or_id:
            return None
        b_str = str(branch_name_or_id).strip()
        if len(b_str) == 36 and b_str.count("-") == 4:
            return b_str
        if not uow:
            return None
        try:
            res_b = uow.client.table("branches").select("branch_id").eq("name", b_str).execute()
            if res_b.data:
                return res_b.data[0].get("branch_id")
        except Exception:
            pass
        return None

    @staticmethod
    def get_business_date(uow: UnitOfWork, branch_name_or_id: str) -> date:
        """
        Determines the active operational business date using Nigeria (Africa/Lagos, WAT) wall-clock time.
        Rules:
        - Automatically aligns every branch to today's live Nigeria WAT date (today_wat) so a missed
          prior-day EOD close never stalls subsequent working-day operations on a stale past date.
        - On non-working days (weekends, holidays, or emergency closures) or after same-day EOD Close,
          returns today_wat with is_operational_open() evaluating to False.
        - Unclosed prior working days remain accessible for catch-up closing via get_unclosed_previous_dates().
        """
        return BusinessDateService.get_nigeria_today()

    @staticmethod
    def get_unclosed_previous_dates(
        uow: UnitOfWork,
        branch_name_or_id: str,
        lookback_days: int = 30,
    ) -> list[dict]:
        """
        Returns unclosed prior working days in master_cashbook with non-zero operational activity,
        sorted chronologically ascending for Branch Manager Catch-Up Day Close.
        Excludes Closed/Verified days, AREA_LOCKED days, non-working days, and zero-activity rows.
        """
        if not uow or not branch_name_or_id:
            return []
        try:
            b_id = BusinessDateService._resolve_branch_id(uow, branch_name_or_id)
            if not b_id:
                return []

            today_wat = BusinessDateService.get_nigeria_today()
            today_str = today_wat.isoformat()
            start_str = (today_wat - timedelta(days=lookback_days)).isoformat()
            closures = BusinessDateService.get_branch_closures(uow, b_id)

            res = (
                uow.client.table("master_cashbook")
                .select("date, status, opening_balance, total_inflows, total_outflows, closing_balance")
                .eq("branch_id", b_id)
                .gte("date", start_str)
                .lt("date", today_str)
                .order("date", desc=False)
                .execute()
            )
            rows = res.data or []
            if not rows:
                return []

            locked_dates: set[str] = set()
            try:
                res_lock = (
                    uow.client.table("area_eod_confirmations")
                    .select("closure_date, status")
                    .eq("branch_id", b_id)
                    .gte("closure_date", start_str)
                    .lt("closure_date", today_str)
                    .execute()
                )
                for r in (res_lock.data or []):
                    if str(r.get("status") or "") == "AREA_LOCKED" and r.get("closure_date"):
                        locked_dates.add(str(r["closure_date"])[:10])
            except Exception:
                pass

            unclosed: list[dict] = []
            for row in sorted(rows, key=lambda r: str(r.get("date") or "")[:10]):
                d_str = str(row.get("date") or "")[:10]
                if not d_str:
                    continue
                row_status = str(row.get("status") or "Open")
                if row_status in ("Closed", "Verified") or d_str in locked_dates:
                    continue
                try:
                    d_obj = date.fromisoformat(d_str)
                except ValueError:
                    continue
                is_work, _ = BusinessDateService.is_working_day(d_obj, custom_closures=closures)
                if not is_work:
                    continue

                op = float(row.get("opening_balance") or 0.0)
                inf = float(row.get("total_inflows") or 0.0)
                out = float(row.get("total_outflows") or 0.0)
                cls_bal = float(row.get("closing_balance") or 0.0)
                day_inflows = inf - op
                if abs(day_inflows) < 0.01 and abs(out) < 0.01:
                    continue

                unclosed.append({
                    "date": d_str,
                    "closing_balance": round(cls_bal, 2),
                    "total_inflows": round(inf, 2),
                    "total_outflows": round(out, 2),
                    "status": row_status,
                })
            return unclosed
        except Exception:
            return []

    @staticmethod
    def rebuild_subsequent_open_cashbooks(
        uow: UnitOfWork,
        branch_id: str,
        after_date: date,
    ) -> list[str]:
        """
        Rebuilds open working-day master_cashbook projections after after_date up through today_wat
        in ascending chronological order so carry-forward opening balances cascade without wiping activity.
        """
        today_wat = BusinessDateService.get_nigeria_today()
        if not uow or not branch_id or after_date >= today_wat:
            return []
        rebuilt: list[str] = []
        try:
            b_id = BusinessDateService._resolve_branch_id(uow, branch_id) or branch_id
            closures = BusinessDateService.get_branch_closures(uow, b_id)
            res = (
                uow.client.table("master_cashbook")
                .select("date, status")
                .eq("branch_id", b_id)
                .gt("date", after_date.isoformat())
                .lte("date", today_wat.isoformat())
                .order("date", desc=False)
                .execute()
            )
            rows = sorted(res.data or [], key=lambda r: str(r.get("date") or "")[:10])
            if not rows:
                return []

            from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder

            for row in rows:
                d_str = str(row.get("date") or "")[:10]
                if not d_str or str(row.get("status") or "") in ("Closed", "Verified"):
                    continue
                try:
                    d_obj = date.fromisoformat(d_str)
                except ValueError:
                    continue
                is_work, _ = BusinessDateService.is_working_day(d_obj, custom_closures=closures)
                if not is_work:
                    continue
                try:
                    MasterCashbookProjectionBuilder.rebuild_master_projection(uow, b_id, d_obj)
                    rebuilt.append(d_str)
                except Exception:
                    pass
        except Exception:
            pass
        return rebuilt

    @staticmethod
    def set_business_date(uow: UnitOfWork, branch_name_or_id: str, new_date: date) -> bool:
        """
        Set or advance operational business date for a branch.
        """
        try:
            date_str = new_date.isoformat()
            res = uow.client.table("branches").select("branch_id, cashbook_defaults").eq("name", branch_name_or_id).execute()
            if not res.data:
                res = uow.client.table("branches").select("branch_id, cashbook_defaults").eq("branch_id", branch_name_or_id).execute()
                
            if res.data:
                b_id = res.data[0]["branch_id"]
                defaults = res.data[0].get("cashbook_defaults") or {}
                if not isinstance(defaults, dict):
                    defaults = {}
                defaults["business_date"] = date_str
                uow.client.table("branches").update({"cashbook_defaults": defaults}).eq("branch_id", b_id).execute()
                BusinessDateService.invalidate_operational_cache()
            return True
        except Exception:
            pass
        return False

    @staticmethod
    def close_business_date(
        uow: UnitOfWork,
        branch_id: str,
        posting_date: date,
        closed_by: Optional[str] = None,
        notes: Optional[str] = None
    ) -> bool:
        """
        Executes Branch Day Close (same-day or catch-up prior working day):
        1. Freezes Master Cashbook & CO Cashbooks for posting_date (status = 'Closed').
        2. Carries forward closing balance to next working day non-destructively, and cascades
           subsequent open working-day projections through today_wat on catch-up closes.
        3. Updates branch business date without rewinding behind today_wat.
        4. Auto-populates area_eod_confirmations with posting_date-accurate Account 1000 vault cash.
        """
        p_date_str = posting_date.isoformat()
        today_wat = BusinessDateService.get_nigeria_today()
        closures = BusinessDateService.get_branch_closures(uow, branch_id)
        next_date = BusinessDateService.get_next_working_day(posting_date + timedelta(days=1), custom_closures=closures)
        next_date_str = next_date.isoformat()

        # Guard: block EOD Day Close while CO field cash expense requests await BM approval
        try:
            res_btr = (
                uow.client.table("branch_treasury_requests")
                .select("id")
                .eq("branch_id", branch_id)
                .eq("posting_date", p_date_str)
                .eq("request_kind", "CO_CASH_EXPENSE")
                .eq("status", "PENDING_BM")
                .execute()
            )
            pending_btr = getattr(res_btr, "data", None)
            if isinstance(pending_btr, list) and len(pending_btr) > 0:
                raise ValueError(
                    f"Cannot close day: {len(pending_btr)} Credit Officer cash expense request(s) "
                    f"are still pending Branch Manager approval for {p_date_str}."
                )
        except ValueError:
            raise
        except Exception:
            pass
        
        user_uuid = None
        if closed_by:
            try:
                res_u = uow.client.table("app_users").select("id").eq("username", closed_by).execute()
                if res_u.data:
                    user_uuid = res_u.data[0]["id"]
                else:
                    uuid.UUID(closed_by)
                    user_uuid = closed_by
            except Exception:
                user_uuid = None
                
        try:
            # 0. Rebuild live Master Cashbook projection before freezing so EOD captures exact ledger balance
            try:
                from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
                MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, posting_date)
            except Exception as ex_rb:
                print(f"[EOD CLOSE] Pre-close Master projection rebuild notice: {ex_rb}")

            # 1. Freeze Master Cashbook
            res_mb = uow.client.table("master_cashbook").select("closing_balance").eq("branch_id", branch_id).eq("date", p_date_str).execute()
            closing_bal = float(res_mb.data[0]["closing_balance"]) if res_mb.data else 0.0

            update_payload = {
                "status": "Closed",
                "verified_at": datetime.now().isoformat()
            }
            if user_uuid:
                update_payload["verified_by"] = user_uuid

            uow.client.table("master_cashbook").update(update_payload).eq("branch_id", branch_id).eq("date", p_date_str).execute()

            # 2. Freeze CO Cashbooks
            uow.client.table("co_cashbooks").update({"status": "Closed"}).eq("branch_id", branch_id).eq("date", p_date_str).execute()

            # 3. Initialize or safely cascade carried-forward opening balance to next working day & open days
            res_next = (
                uow.client.table("master_cashbook")
                .select("date, status")
                .eq("branch_id", branch_id)
                .eq("date", next_date_str)
                .execute()
            )
            next_row = (
                res_next.data[0]
                if res_next.data
                and isinstance(res_next.data, list)
                and str(res_next.data[0].get("date") or "")[:10] == next_date_str
                else None
            )

            if not next_row and next_date >= today_wat:
                uow.client.table("master_cashbook").upsert({
                    "date": next_date_str,
                    "branch_id": branch_id,
                    "opening_balance": closing_bal,
                    "total_inflows": closing_bal,
                    "total_outflows": 0.0,
                    "closing_balance": closing_bal,
                    "status": "Open",
                    "version": 1
                }, on_conflict="date,branch_id").execute()
            elif next_row and posting_date >= today_wat and str(next_row.get("status") or "") not in ("Closed", "Verified"):
                from services.master_cashbook_projection_builder import MasterCashbookProjectionBuilder
                MasterCashbookProjectionBuilder.rebuild_master_projection(uow, branch_id, next_date)

            if posting_date < today_wat:
                BusinessDateService.rebuild_subsequent_open_cashbooks(uow, branch_id, after_date=posting_date)

            # 4. Advance Branch Business Date without rewinding behind active today_wat
            target_biz_date = max(next_date, today_wat) if posting_date < today_wat else next_date
            BusinessDateService.set_business_date(uow, branch_id, target_biz_date)

            # 5. Derive Account 1000 vault cash as of closure posting_date and auto-populate area_eod_confirmations
            vault_cash = 0.0
            try:
                res_leg = uow.client.table("financial_ledger_entries") \
                    .select("amount, side, financial_transactions!inner(posting_date)") \
                    .eq("branch_id", branch_id) \
                    .eq("account_code", "1000") \
                    .lte("financial_transactions.posting_date", p_date_str) \
                    .execute()
                leg_rows = res_leg.data or []
                deb = sum(float(r["amount"]) for r in leg_rows if r.get("side") == "Debit")
                crd = sum(float(r["amount"]) for r in leg_rows if r.get("side") == "Credit")
                vault_cash = round(deb - crd, 2)
            except Exception:
                pass

            cash_diff = round(closing_bal - vault_cash, 2)

            try:
                auto_note = notes or (
                    "Balanced (All collections banked)." if closing_bal == 0
                    else (f"Cash in safe: ₦{closing_bal:,.2f}." if closing_bal > 0
                          else f"Advance money banked ahead / savings paid out: ₦{abs(closing_bal):,.2f}.")
                )
                from services.area_manager_service import AreaManagerService
                resolved_area = AreaManagerService.resolve_area_name(uow, branch_id=branch_id)
                uow.client.table("area_eod_confirmations").upsert({
                    "area_name": resolved_area,
                    "branch_id": branch_id,
                    "closure_date": p_date_str,
                    "status": "PENDING",
                    "confirmed_by": None,
                    "acct_1000_balance": vault_cash,
                    "cash_variance": cash_diff,
                    "notes": auto_note,
                    "created_at": datetime.now().isoformat()
                }, on_conflict="branch_id,closure_date").execute()
            except Exception as ex_eod:
                print(f"[EOD BRIDGE] area_eod_confirmations upsert notice: {ex_eod}")

            # 6. Automatically transition unpaid installments on posting_date to Overdue and evaluate 3-default rule
            try:
                from services.schedule_service import ScheduleService
                ScheduleService.sync_overdue_and_defaulter_states(
                    uow=uow,
                    branch_id=branch_id,
                    evaluation_date=posting_date + timedelta(days=1),
                    actor_id=user_uuid,
                    force=True,
                )
            except Exception as ex_ov_sync:
                print(f"[EOD CLOSE] Overdue & defaulter auto-sync notice: {ex_ov_sync}")

            # 6b. Controlled EOD Overdue GL Reclassification (DR 1210 / CR 1200 or reverse; never touches 1000/105x)
            try:
                from services.overdue_reclassification_service import OverdueReclassificationService
                OverdueReclassificationService.reclassify_branch_overdue_principal(
                    uow=uow,
                    branch_id=branch_id,
                    posting_date=posting_date,
                    actor_id=user_uuid,
                    is_month_end_guard=True,
                    evaluation_date=posting_date + timedelta(days=1),
                )
            except Exception as ex_reclass:
                print(f"[EOD CLOSE] Overdue GL reclassification notice: {ex_reclass}")

            BusinessDateService.invalidate_operational_cache()
            return True
        except Exception as ex:
            print("Error closing business date:", ex)
            return False
