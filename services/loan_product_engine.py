import json
import math
from typing import Dict, Any, List, Optional
from datetime import date, timedelta

from services.reference_cache_service import ReferenceCacheService

LOAN_PRODUCT_EXTENSIONS_KEY = "loan_product_extensions"


def _safe_float(val: Any, default: float = 0.0) -> float:
    try:
        if val is None or val == "":
            return default
        return float(val)
    except Exception:
        return default


def _safe_int(val: Any, default: int = 0) -> int:
    try:
        if val is None or val == "":
            return default
        return int(float(val))
    except Exception:
        return default


def _load_extensions_map(uow: Any) -> Dict[str, Dict[str, Any]]:
    """Loads optional per-product extension metadata from public.settings."""
    if not uow or not hasattr(uow, "client") or not uow.client:
        return {}
    try:
        res = (
            uow.client.table("settings")
            .select("value")
            .eq("key", LOAN_PRODUCT_EXTENSIONS_KEY)
            .limit(1)
            .execute()
        )
        rows = getattr(res, "data", None) or []
        if rows and rows[0].get("value"):
            parsed = json.loads(rows[0]["value"])
            if isinstance(parsed, dict):
                return {
                    str(k): dict(v)
                    for k, v in parsed.items()
                    if isinstance(v, dict)
                }
    except Exception:
        pass
    return {}


def _normalize_product_record(
    raw: Dict[str, Any],
    ext: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Normalizes a loan_products DB row with extension overrides & safe defaults."""
    row = dict(raw or {})
    ext_map = dict(ext or {})
    pid = str(row.get("product_id") or "")
    name = str(row.get("name") or "").strip()
    name_low = name.lower()

    # Category resolution (DB column -> settings extension -> name heuristic)
    raw_cat = row.get("product_category") or ext_map.get("product_category")
    if not raw_cat:
        raw_cat = (
            "Asset"
            if ("asset" in name_low or "cash and carry" in name_low or "cash & carry" in name_low)
            else "Finance"
        )
    product_category = "Asset" if str(raw_cat).strip().lower() == "asset" else "Finance"

    # Cycle & One-Time resolution
    raw_cycle = str(row.get("repayment_cycle") or ext_map.get("repayment_cycle") or "Weekly").strip()
    is_one_time = bool(
        row.get("is_one_time")
        if row.get("is_one_time") is not None
        else (
            ext_map.get("is_one_time")
            if ext_map.get("is_one_time") is not None
            else (
                "one-time" in raw_cycle.lower()
                or "cash and carry" in name_low
                or "cash & carry" in name_low
            )
        )
    )
    freq = "One-Time" if is_one_time else raw_cycle

    duration = _safe_int(
        row.get("installments") if row.get("installments") is not None else row.get("max_term"),
        1 if is_one_time else 12,
    )
    if duration <= 0:
        duration = 1

    total_rate_pct = _safe_float(row.get("interest_rate"), 0.0)
    raw_cont = (
        row.get("contingency_rate")
        if row.get("contingency_rate") is not None
        else ext_map.get("contingency_rate")
    )
    if raw_cont is not None:
        cont_pct = max(0.0, _safe_float(raw_cont, 0.0))
    else:
        cont_pct = 1.0 if total_rate_pct >= 1.0 else (total_rate_pct if total_rate_pct > 0 else 0.0)

    raw_markup = (
        row.get("markup_rate")
        if row.get("markup_rate") is not None
        else ext_map.get("markup_rate")
    )
    if raw_markup is not None:
        markup_pct = max(0.0, _safe_float(raw_markup, 0.0))
    else:
        markup_pct = max(0.0, round(total_rate_pct - cont_pct, 4))

    if raw_markup is not None or raw_cont is not None:
        # Respect explicit interest_rate if set higher/matching; otherwise sync sum
        if row.get("interest_rate") is None:
            total_rate_pct = round(markup_pct + cont_pct, 4)

    rounding_rule = max(1, _safe_int(row.get("rounding_rule"), 50))
    raw_fg = (
        row.get("force_gap_multiple")
        if row.get("force_gap_multiple") is not None
        else ext_map.get("force_gap_multiple")
    )
    if raw_fg is not None:
        force_gap_multiple = max(0, _safe_int(raw_fg, 0))
    else:
        force_gap_multiple = 1000 if (product_category == "Finance" and freq.lower() == "weekly") else 0

    return {
        "product_id": pid,
        "name": name,
        "product_category": product_category,
        "repayment_cycle": raw_cycle,
        "freq": freq,
        "max_term": _safe_int(row.get("max_term"), duration),
        "installments": duration,
        "interest_rate": round(total_rate_pct, 4),
        "markup_rate": round(markup_pct, 4),
        "contingency_rate": round(cont_pct, 4),
        "rounding_rule": rounding_rule,
        "force_gap_multiple": force_gap_multiple,
        "is_one_time": is_one_time,
        "is_active": bool(row.get("is_active", True)),
        "is_deleted": bool(row.get("is_deleted", False)),
        "processing_fee_rate": _safe_float(row.get("processing_fee_rate"), 0.0),
        "savings_rule": _safe_float(row.get("savings_rule"), 0.0),
        "penalties": _safe_float(row.get("penalties"), 0.0),
        "credit_form_fee": _safe_float(row.get("credit_form_fee"), 0.0),
        "risk_premium": _safe_float(row.get("risk_premium"), 0.0),
        "savings_requirement": _safe_float(row.get("savings_requirement"), 0.0),
        "grace_period": _safe_int(row.get("grace_period"), 0),
        "penalty_rule": row.get("penalty_rule"),
        "eligibility_threshold": _safe_float(row.get("eligibility_threshold"), 90.0),
        "review_meeting_count": _safe_int(row.get("review_meeting_count"), 12),
        "created_at": row.get("created_at"),
        "updated_at": row.get("updated_at"),
    }


class LoanProductEngine:
    @staticmethod
    def invalidate_cache() -> None:
        """Clears cached product metadata across services immediately after edits."""
        ReferenceCacheService.invalidate_products()
        try:
            import services.onboarding_service as onb_mod
            if hasattr(onb_mod, "_LOAN_PRODUCTS_CACHE"):
                onb_mod._LOAN_PRODUCTS_CACHE["data"] = None
                onb_mod._LOAN_PRODUCTS_CACHE["timestamp"] = 0.0
        except Exception:
            pass

    @staticmethod
    def load_products(
        uow: Any,
        include_inactive: bool = False,
        include_deleted: bool = False,
        bypass_cache: bool = False,
    ) -> List[Dict[str, Any]]:
        """Loads normalized loan_products backed by ReferenceCacheService."""
        if not uow or not hasattr(uow, "client") or not uow.client:
            return []

        def _fetcher() -> List[Dict[str, Any]]:
            res = uow.client.table("loan_products").select("*").order("name").execute()
            raw_rows = getattr(res, "data", None) or []
            if not isinstance(raw_rows, list):
                return []
            ext_map = _load_extensions_map(uow)
            normalized: List[Dict[str, Any]] = []
            for r in raw_rows:
                if not isinstance(r, dict):
                    continue
                pid = str(r.get("product_id") or "")
                normalized.append(_normalize_product_record(r, ext_map.get(pid)))
            return normalized

        if bypass_cache:
            products = _fetcher()
            ReferenceCacheService.set("metadata:loan_products:all", products)
        else:
            products = ReferenceCacheService.get_loan_products(_fetcher)

        filtered = []
        for p in products:
            if not include_deleted and p.get("is_deleted"):
                continue
            if not include_inactive and not p.get("is_active", True):
                continue
            filtered.append(dict(p))
        return filtered

    @staticmethod
    def resolve_product(
        product_type: str,
        uow: Any = None,
        product_record: Optional[Dict[str, Any]] = None,
    ) -> Optional[Dict[str, Any]]:
        """Resolves normalized product config from an explicit record/snapshot or DB catalog."""
        if isinstance(product_record, dict) and product_record:
            # Handle already-snapped loan extra_fields snapshot cleanly
            if "interest_rate_pct" in product_record:
                return _normalize_product_record(
                    {
                        "product_id": product_record.get("product_id") or "",
                        "name": product_record.get("product_type") or product_type,
                        "product_category": product_record.get("product_category"),
                        "repayment_cycle": product_record.get("repayment_cycle") or "Weekly",
                        "interest_rate": product_record.get("interest_rate_pct"),
                        "markup_rate": product_record.get("markup_rate_pct"),
                        "contingency_rate": product_record.get("contingency_rate_pct"),
                        "max_term": product_record.get("duration"),
                        "installments": product_record.get("duration"),
                        "rounding_rule": product_record.get("rounding_rule") or 50,
                        "force_gap_multiple": product_record.get("force_gap_multiple"),
                        "is_one_time": product_record.get("is_one_time"),
                    }
                )
            if product_record.get("interest_rate") is not None or product_record.get("repayment_cycle"):
                return _normalize_product_record(product_record)

        if not uow:
            return None

        target_low = str(product_type or "").strip().lower()
        if not target_low:
            return None
        try:
            all_prods = LoanProductEngine.load_products(uow, include_inactive=True)
            for p in all_prods:
                if str(p.get("name") or "").strip().lower() == target_low:
                    return p
                if str(p.get("product_id") or "").strip().lower() == target_low:
                    return p
        except Exception:
            return None
        return None

    @staticmethod
    def _legacy_fallback_params(product_type: str) -> Dict[str, Any]:
        """Legacy pricing rule matrix used only when DB product row is unavailable (e.g. unit tests)."""
        prod_low = str(product_type or "").lower()
        if "cash and carry" in prod_low or "cash & carry" in prod_low:
            return {
                "rate_pct": 0.0,
                "markup_pct": 0.0,
                "contingency_pct": 0.0,
                "duration": 1,
                "freq": "One-Time",
                "round_step": 1,
                "force_gap_multiple": 0,
                "is_one_time": True,
            }
        if "120" in prod_low:
            return {
                "rate_pct": 21.0,
                "markup_pct": 20.0,
                "contingency_pct": 1.0,
                "duration": 120,
                "freq": "Daily",
                "round_step": 50,
                "force_gap_multiple": 0,
                "is_one_time": False,
            }
        if "daily" in prod_low or "60" in prod_low:
            return {
                "rate_pct": 12.0,
                "markup_pct": 11.0,
                "contingency_pct": 1.0,
                "duration": 60,
                "freq": "Daily",
                "round_step": 50,
                "force_gap_multiple": 0,
                "is_one_time": False,
            }
        if "3 month" in prod_low or "3m" in prod_low:
            return {
                "rate_pct": 12.0,
                "markup_pct": 11.0,
                "contingency_pct": 1.0,
                "duration": 3,
                "freq": "Monthly",
                "round_step": 100,
                "force_gap_multiple": 0,
                "is_one_time": False,
            }
        if "6 month" in prod_low or "6m" in prod_low:
            return {
                "rate_pct": 21.0,
                "markup_pct": 20.0,
                "contingency_pct": 1.0,
                "duration": 6,
                "freq": "Monthly",
                "round_step": 100,
                "force_gap_multiple": 0,
                "is_one_time": False,
            }
        if "12 week" in prod_low or "12w" in prod_low:
            return {
                "rate_pct": 12.0,
                "markup_pct": 11.0,
                "contingency_pct": 1.0,
                "duration": 12,
                "freq": "Weekly",
                "round_step": 50,
                "force_gap_multiple": 1000,
                "is_one_time": False,
            }
        return {
            "rate_pct": 21.0,
            "markup_pct": 20.0,
            "contingency_pct": 1.0,
            "duration": 24,
            "freq": "Weekly",
            "round_step": 50,
            "force_gap_multiple": 1000,
            "is_one_time": False,
        }

    @staticmethod
    def calculate_loan_setup(
        amount: float,
        product_type: str,
        product_category: str = "Finance",
        uow: Any = None,
        product_record: Optional[Dict[str, Any]] = None,
    ) -> Dict[str, Any]:
        """
        Calculates interest, markup, contingency, gap fee, duration, frequency, and installments.
        Resolves authoritative DB configuration from `loan_products` when `uow` or `product_record`
        is supplied, falling back cleanly to legacy defaults when called statelessly.
        """
        prod_str = str(product_type)
        prod_low = prod_str.lower()
        resolved = LoanProductEngine.resolve_product(product_type, uow=uow, product_record=product_record)

        if resolved:
            total_rate_pct = float(resolved.get("interest_rate") or 0.0)
            contingency_pct = float(resolved.get("contingency_rate") or 0.0)
            markup_pct = float(resolved.get("markup_rate") if resolved.get("markup_rate") is not None else max(0.0, total_rate_pct - contingency_pct))
            duration = max(1, int(resolved.get("installments") or resolved.get("max_term") or 1))
            is_one_time = bool(resolved.get("is_one_time", False))
            freq = "One-Time" if is_one_time else str(resolved.get("repayment_cycle") or "Weekly")
            round_step = max(1, int(resolved.get("rounding_rule") or 50))
            force_gap_mult = max(0, int(resolved.get("force_gap_multiple") or 0))
            eff_category = str(resolved.get("product_category") or product_category or "Finance")
            is_asset = "asset" in str(eff_category).lower() or "asset" in prod_low
            if is_asset:
                force_gap_mult = 0
        else:
            fb = LoanProductEngine._legacy_fallback_params(product_type)
            total_rate_pct = fb["rate_pct"]
            markup_pct = fb["markup_pct"]
            contingency_pct = fb["contingency_pct"]
            duration = fb["duration"]
            freq = fb["freq"]
            round_step = fb["round_step"]
            force_gap_mult = fb["force_gap_multiple"]
            is_one_time = fb["is_one_time"]
            eff_category = str(product_category or ("Asset" if "asset" in prod_low else "Finance"))
            is_asset = "asset" in eff_category.lower() or "asset" in prod_low
            if is_asset:
                force_gap_mult = 0

        rate = total_rate_pct / 100.0
        interest = amount * rate
        contingency = amount * (contingency_pct / 100.0) if contingency_pct > 0 else 0.0
        if contingency > interest:
            contingency = interest
        markup = interest - contingency

        if is_asset or is_one_time:
            gap_fee = 0.0
            loan_repayment = (amount + interest) / duration if duration > 0 else 0.0
        else:
            raw_val = amount / duration if duration > 0 else 0.0
            if raw_val.is_integer():
                loan_repayment = float(raw_val)
                gap_fee = 0.0
            else:
                loan_repayment = math.floor(raw_val / round_step) * round_step
                while True:
                    gap = amount - (loan_repayment * duration)
                    is_valid = gap >= 0
                    if force_gap_mult > 0 and (gap % force_gap_mult != 0 or gap < force_gap_mult):
                        is_valid = False
                    if is_valid:
                        gap_fee = float(gap)
                        break
                    loan_repayment -= round_step
                    if loan_repayment <= 0:
                        loan_repayment = 0.0
                        gap_fee = float(amount)
                        break

        total_upfront_required = interest + gap_fee
        active_credit = amount - gap_fee
        expected_installment = active_credit / duration if duration > 0 else 0.0

        return {
            "freq": freq,
            "duration": duration,
            "rate": rate,
            "rate_pct": round(total_rate_pct, 4),
            "markup_rate_pct": round(markup_pct, 4),
            "contingency_rate_pct": round(contingency_pct, 4),
            "interest": interest,
            "markup": markup,
            "contingency": contingency,
            "gap_fee": gap_fee,
            "total_upfront_required": total_upfront_required,
            "active_credit": active_credit,
            "loan_repayment": loan_repayment,
            "expected_installment": expected_installment,
            "rounding_rule": round_step,
            "force_gap_multiple": force_gap_mult,
            "is_one_time": is_one_time,
            "product_category": "Asset" if is_asset else "Finance",
            "product_id": resolved.get("product_id") if resolved else None,
            "credit_form_fee": float(resolved.get("credit_form_fee") or 0.0) if resolved else 0.0,
            "risk_premium": float(resolved.get("risk_premium") or 0.0) if resolved else 0.0,
            "processing_fee_rate": float(resolved.get("processing_fee_rate") or 0.0) if resolved else 0.0,
            "savings_requirement": float(resolved.get("savings_requirement") or 0.0) if resolved else 0.0,
        }

    @staticmethod
    def generate_repayment_schedule(
        start_date: date,
        duration: int,
        frequency: str,
        meeting_day: Optional[str] = None,
        closed_dates: Optional[List[date]] = None
    ) -> List[date]:
        """
        Generate installment due dates list according to business rules:
        - Daily: Monday to Friday installments only (skipping weekends Saturday/Sunday, Nigerian public holidays, and custom closures).
        - Weekly: Weekly installments on Group Meeting Day (shifting to next working day if holiday).
        - Monthly: Monthly installments starting 1 month after disbursement (shifting to next working day if weekend/holiday).
        - One-Time: Single settlement date.
        """
        from dateutil.relativedelta import relativedelta
        from services.business_date_service import get_nigerian_holidays

        if str(frequency).lower() == "one-time":
            return [start_date]

        ng_holidays = get_nigerian_holidays(years=[start_date.year, start_date.year + 1, start_date.year + 2, start_date.year + 3])
        if closed_dates is None:
            closed_dates = []

        def is_valid_working_day(d: date) -> bool:
            if d.weekday() >= 5:  # Saturday or Sunday
                return False
            if d in ng_holidays:
                return False
            if d in closed_dates:
                return False
            return True

        def get_next_valid_day(d: date) -> date:
            curr_d = d
            while not is_valid_working_day(curr_d):
                curr_d += timedelta(days=1)
            return curr_d

        days_map = {
            "monday": 0, "tuesday": 1, "wednesday": 2, "thursday": 3,
            "friday": 4, "saturday": 5, "sunday": 6
        }

        schedule = []

        if frequency == "Daily":
            curr = start_date + timedelta(days=1)
            while len(schedule) < duration:
                if is_valid_working_day(curr):
                    schedule.append(curr)
                curr += timedelta(days=1)

        elif frequency == "Weekly":
            curr = start_date
            if meeting_day and str(meeting_day).lower() in days_map:
                target_weekday = days_map[str(meeting_day).lower()]
                days_ahead = target_weekday - curr.weekday()
                if days_ahead <= 0:
                    days_ahead += 7
                curr = curr + timedelta(days=days_ahead)
            else:
                curr = curr + timedelta(days=7)

            for _ in range(duration):
                schedule.append(get_next_valid_day(curr))
                curr += timedelta(days=7)

        elif frequency == "Monthly":
            for i in range(1, duration + 1):
                target_m_date = start_date + relativedelta(months=i)
                schedule.append(get_next_valid_day(target_m_date))

        else:  # Default / Fallback
            curr = start_date + timedelta(days=1)
            while len(schedule) < duration:
                if is_valid_working_day(curr):
                    schedule.append(curr)
                curr += timedelta(days=1)

        return schedule
