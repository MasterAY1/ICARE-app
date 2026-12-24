"""
CO Collections route adapter.
1:1 Streamlit parity against app.py L4840–7259.
Reuses save_repayments, ScheduleService, RepaymentService, BusinessDateService, and CorrectionService.
"""
from typing import Optional, List, Dict, Any
from datetime import date, datetime, timedelta
import re
import uuid
from fastapi import APIRouter, Depends, Query, HTTPException, status
from database.repositories.unit_of_work import SupabaseUnitOfWork
from api.dependencies import get_uow, get_current_user, require_role, check_branch_access
from services.rbac_scope_service import RBACScopeService, UnknownRoleError
from api.schemas.collections import (
    CollectionSheetResponse,
    CollectionSheetMember,
    SingleClientOptionsResponse,
    SingleClientOption,
    SingleClientLoanOption,
    SingleClientSubmitInput,
    SingleClientSubmitResponse,
    CollectionsHistoryResponse,
    GroupSummaryRow,
    RepaymentHistoryRow,
    SavingsHistoryRow,
    FeeHistoryRow,
    ReversedAuditRow,
    EodSummaryData,
    ReversalCandidatesResponse,
    ReversalCandidateItem,
    SubmittedReversalsResponse,
    SubmittedReversalItem,
)
from api.schemas.corrections import ReversalRequestInput, ReversalRequestResponse
from api.schemas.financial_writes import BatchCollectionInput, BatchCollectionResponse
from models.user import CurrentUser
from services.business_date_service import BusinessDateService
from services.schedule_service import ScheduleService
from services.repayment_service import RepaymentService
from services.correction_service import CorrectionService

router = APIRouter(prefix="/api/v1/co/collections", tags=["CO Collections"])


def _resolve_target_date(uow: SupabaseUnitOfWork, branch_id: Optional[str], date_str: Optional[str]) -> date:
    """Resolves explicit ISO date or falls back to the branch's active business date (BR-DATE-001)."""
    raw_date = getattr(date_str, "default", date_str) if not isinstance(date_str, str) else date_str
    if isinstance(raw_date, str) and raw_date.strip():
        try:
            return date.fromisoformat(raw_date.strip()[:10])
        except ValueError:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid date format. Use YYYY-MM-DD.")
    try:
        biz = BusinessDateService.get_business_date(uow, branch_id or "")
        if isinstance(biz, date):
            return biz
    except Exception:
        pass
    return BusinessDateService.get_nigeria_today()


def _resolve_late_entry_authorization(current_user: CurrentUser, is_late_entry: bool) -> bool:
    """
    Strict BR-DATE-002 enforcement: closed-date/late-entry overrides require Admin or Super Admin role.
    Fails closed with HTTP 403 for all non-Admin callers regardless of operational date status.
    """
    if not is_late_entry:
        return False
    try:
        norm_role = RBACScopeService.normalize_role(current_user.role)
    except UnknownRoleError as exc:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Forbidden: {exc}"
        )
    if norm_role != "Admin":
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Forbidden: Only Administrators may submit backdated or closed-date late entries."
        )
    return True


def _strip_synthetic_client_suffix(cid: Any) -> str:
    s = str(cid or "").strip()
    if s.endswith("-ASSET"):
        s = s[:-6]
    return re.sub(r"-L\d+$", "", s).strip()


_VALID_WEEKDAYS = {"monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"}


def _clean_meeting_day(val: Any) -> Optional[str]:
    if not isinstance(val, str):
        return None
    cleaned = val.strip()
    if cleaned.lower() in _VALID_WEEKDAYS:
        return cleaned.title()
    return None


def _is_group_meeting_day_today(
    uow: SupabaseUnitOfWork,
    branch_id: Optional[str],
    target_date: date,
    meeting_day_str: Optional[str],
    closures: Optional[list] = None,
    holiday_map: Optional[Any] = None,
) -> bool:
    """Return True when target_date is the group's meeting day (or holiday/closure-shifted working day)."""
    clean_day = _clean_meeting_day(meeting_day_str)
    if not clean_day:
        return True
    from services.business_date_service import get_nigerian_holidays
    if closures is None:
        closures = ScheduleService._load_branch_closures(uow, branch_id)
    if holiday_map is None:
        holiday_map = get_nigerian_holidays(
            years=[target_date.year - 1, target_date.year, target_date.year + 1]
        )
    if not ScheduleService._is_working_day_date(target_date, holiday_map, closures):
        return False
    m_low = clean_day.lower()
    if target_date.strftime("%A").lower() == m_low:
        return True
    prev_d = target_date - timedelta(days=1)
    steps = 0
    while steps < 7 and not ScheduleService._is_working_day_date(prev_d, holiday_map, closures):
        if prev_d.strftime("%A").lower() == m_low:
            return True
        prev_d -= timedelta(days=1)
        steps += 1
    return False


def _compute_off_meeting_lock(
    cycle: Optional[str],
    is_meeting_today: bool,
    overdue_arrears: float,
    group_meeting_day: Optional[str],
    is_group_meeting_today: bool,
    has_loan: bool,
) -> tuple[bool, Optional[str]]:
    """
    Strict zero-loophole off-meeting lock logic:
    - Weekly loans on an off-meeting day with 0 overdue arrears are locked (including 100% payoff).
    - Weekly group members with no active loan on an off-meeting day have savings locked.
    - Daily loans, Weekly meeting days, Weekly off-meeting arrears recovery (> 0), Monthly loans,
      and Ungrouped savings-only clients remain unlocked.
    """
    clean_mtg = _clean_meeting_day(group_meeting_day)
    mtg_label = clean_mtg or "scheduled meeting day"
    if has_loan:
        if str(cycle or "").strip().lower() == "weekly" and not is_meeting_today and float(overdue_arrears or 0.0) <= 0.0:
            return (
                True,
                f"Off-meeting day (Group meets {mtg_label}). Only overdue arrears recovery is permitted on off-meeting days.",
            )
        return (False, None)
    if clean_mtg and not is_group_meeting_today:
        return (
            True,
            f"Off-meeting day (Group meets {mtg_label}). Savings inputs are locked until {mtg_label}.",
        )
    return (False, None)


def _format_off_meeting_recovery_note(raw_note: Optional[str], default_prefix: str = "Off-Meeting Overdue Recovery") -> str:
    txt = str(raw_note or "").strip()
    if not txt or txt in {"Single Client Collection", "Loan", "Meeting collection repayment"}:
        return default_prefix
    if "off-meeting overdue recovery" in txt.lower():
        return txt
    return f"{default_prefix} — {txt}"


def _short_name_mobile(full_name: str, max_chars: int = 14) -> str:
    if not full_name:
        return "Unknown"
    parts = full_name.strip().split()
    if len(parts) >= 2:
        res = f"{parts[0]} {parts[1][0]}."
    else:
        res = parts[0]
    if len(res) > max_chars:
        res = res[:max_chars - 1] + "…"
    return res


@router.get("/sheet", response_model=CollectionSheetResponse)
def get_collection_sheet(
    group_name: Optional[str] = Query(None, description="Solidarity group name"),
    date_str: Optional[str] = Query(None, alias="date", description="Collection Date (YYYY-MM-DD)"),
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns live collection sheet for the requested group and officer matching app.py L5522-6000.
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, date_str)

    meeting_day = target_date.strftime("%A")
    is_open, open_reason = BusinessDateService.is_operational_open(uow, current_user.branch_id, target_date)
    officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id

    # 1. Fetch all clients and groups for officer to build disambiguated labels (app.py L4995-5064)
    res_c = uow.client.table("clients").select(
        "client_id, client_code, name, status, status_id, group_id, groups!clients_group_id_fkey(name), client_memberships(group_id, groups(name)), client_statuses(name)"
    ).eq("officer_id", officer_id).execute()
    raw_clients = res_c.data or []

    _groups_q = uow.client.table("groups").select("group_id, name, meeting_day, group_number")
    if current_user.branch_id:
        _groups_q = _groups_q.eq("branch_id", current_user.branch_id)
    _all_groups_res = _groups_q.execute()
    _groups_by_id = {(g.get("group_id") or g.get("id")): g for g in (_all_groups_res.data or []) if (g.get("group_id") or g.get("id"))}
    _group_name_counts = {}
    for _gv in _groups_by_id.values():
        _gn = _gv.get("name", "")
        _group_name_counts[_gn] = _group_name_counts.get(_gn, 0) + 1

    def _make_group_label(g_id):
        gi = _groups_by_id.get(g_id)
        if not gi:
            return "Ungrouped"
        gn = gi.get("name", "Ungrouped")
        if _group_name_counts.get(gn, 1) > 1:
            return f"{gn} (#{gi.get('group_number', '?')} - {gi.get('meeting_day', '?')})"
        return gn

    clients_data = []
    for c in raw_clients:
        c_stat = (c.get("client_statuses") or {}).get("name") if isinstance(c.get("client_statuses"), dict) else c.get("status")
        if c_stat in ["Closed", "Suspended"]:
            continue
        c_group_id = c.get("group_id")
        g_name = (c.get("groups") or {}).get("name") if isinstance(c.get("groups"), dict) else None
        if not g_name:
            m_list = c.get("client_memberships") or []
            if isinstance(m_list, list):
                for m in m_list:
                    if m.get("groups") and m["groups"].get("name"):
                        g_name = m["groups"]["name"]
                        if not c_group_id and m.get("group_id"):
                            c_group_id = m.get("group_id")
                        break
            elif isinstance(m_list, dict):
                if m_list.get("groups") and m_list["groups"].get("name"):
                    g_name = m_list["groups"]["name"]
                    if not c_group_id and m_list.get("group_id"):
                        c_group_id = m_list.get("group_id")

        if not g_name:
            g_name = "Ungrouped"

        g_label = _make_group_label(c_group_id) if c_group_id else g_name
        clients_data.append({
            "client_id": c["client_id"],
            "client_code": c.get("client_code") or str(c["client_id"])[:8],
            "name": c["name"],
            "group_label": g_label,
            "raw_group_name": g_name,
            "group_id": c_group_id
        })

    # Available groups list matching app.py L5528-5533
    active_grps = sorted(list({c["group_label"] for c in clients_data if c["group_label"] != "Ungrouped"}))
    has_ungrouped = any(c["group_label"] == "Ungrouped" for c in clients_data)
    available_groups = active_grps + (["Ungrouped"] if (has_ungrouped or not active_grps) else [])
    if not available_groups:
        available_groups = ["Ungrouped"]

    # Resolve selected group
    selected_group = available_groups[0]
    if group_name and group_name != "All":
        if group_name in available_groups:
            selected_group = group_name
        else:
            matches = [g for g in available_groups if g == group_name or g.startswith(f"{group_name} (") or g.startswith(f"{group_name} #")]
            if matches:
                selected_group = matches[0]

    # Filter clients in selected group
    group_clients = [c for c in clients_data if c["group_label"] == selected_group]

    # Group savings balance matching app.py L5767-5781
    group_savings_balance = 0.0
    if selected_group != "Ungrouped" and group_clients:
        target_gid = group_clients[0].get("group_id")
        if target_gid:
            try:
                gs_res = uow.client.table("group_savings").select("deposit_amount, withdrawal_amount").eq("group_id", target_gid).execute()
                group_savings_balance = sum(float(g.get("deposit_amount") or 0) for g in (gs_res.data or [])) - sum(float(g.get("withdrawal_amount") or 0) for g in (gs_res.data or []))
            except Exception:
                group_savings_balance = 0.0

    # Today's repayments for this officer (ISO timestamp & date-prefix tolerant)
    date_iso = target_date.isoformat()
    today_reps_data = []
    try:
        res1 = uow.client.table("repayments").select("client_id, loan_id, amount_paid, payment_status, date").gte("date", f"{date_iso}T00:00:00").lte("date", f"{date_iso}T23:59:59").eq("officer_id", officer_id).execute()
        today_reps_data = res1.data or []
        if not today_reps_data:
            res2 = uow.client.table("repayments").select("client_id, loan_id, amount_paid, payment_status, date").like("date", f"{date_iso}%").eq("officer_id", officer_id).execute()
            today_reps_data = res2.data or []
    except Exception:
        today_reps_data = []

    today_sav_data = []
    try:
        today_sav_res = uow.client.table("individual_savings").select("client_id, deposit_amount").eq("posting_date", date_iso).eq("officer_id", officer_id).execute()
        today_sav_data = today_sav_res.data or []
    except Exception:
        today_sav_data = []

    today_reps_by_cid = {}
    today_reps_by_lid = {}
    today_rep_status_by_cid = {}
    for r in today_reps_data:
        cid = str(r.get("client_id") or "")
        lid = str(r.get("loan_id") or "")
        amt = float(r.get("amount_paid") or 0.0)
        p_stat = str(r.get("payment_status") or "").upper()
        if cid:
            today_reps_by_cid[cid] = today_reps_by_cid.get(cid, 0.0) + amt
            if p_stat == "NOT_PAID" or amt == 0:
                today_rep_status_by_cid[cid] = "NOT_PAID"
            elif amt > 0:
                today_rep_status_by_cid[cid] = "PAID"
        if lid:
            today_reps_by_lid[lid] = today_reps_by_lid.get(lid, 0.0) + amt

    today_sav_by_cid = {}
    for s in today_sav_data:
        cid = str(s.get("client_id") or "")
        if cid:
            today_sav_by_cid[cid] = today_sav_by_cid.get(cid, 0.0) + float(s.get("deposit_amount") or 0.0)

    # Pre-fetch open (Active, Approved, Disbursed, Defaulter) non-deleted loans for these clients
    client_ids = [c["client_id"] for c in group_clients]
    loans_by_client = {}
    all_grp_loans = []
    if client_ids:
        from database.query_utils import fetch_all_paginated
        res_l_rows = fetch_all_paginated(
            uow.client.table("loans").select(
                "loan_id, client_id, loan_amount, active_credit, total_due, product_category, start_date, loan_repay, status, is_deleted, extra_fields, loan_products(name, repayment_cycle, installments)"
            ).in_("client_id", client_ids).in_("status", ["Active", "Approved", "ACTIVE", "Disbursed", "Defaulter", "DEFAULTER"])
        )
        for l in res_l_rows:
            if l.get("is_deleted"):
                continue
            cid = l.get("client_id")
            if cid not in loans_by_client:
                loans_by_client[cid] = []
            loans_by_client[cid].append(l)
            all_grp_loans.append(l)

    # Bulk pre-fetch loan schedules for all group loans in paginated chunks of 100
    grp_loan_ids = [l["loan_id"] for l in all_grp_loans if l.get("loan_id")]
    schedules_by_lid = {}
    if grp_loan_ids:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(grp_loan_ids), 100):
            chunk = grp_loan_ids[i:i+100]
            try:
                sch_rows = fetch_all_paginated(
                    uow.client.table("loan_schedule").select("*").in_("loan_id", chunk).order("installment_number")
                )
                for row in sch_rows:
                    lid = row.get("loan_id")
                    schedules_by_lid.setdefault(lid, []).append(row)
            except Exception:
                pass

    # Bulk pre-fetch repayments for ALL group loans in paginated chunks
    grp_reps_by_lid = {}
    if grp_loan_ids:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(grp_loan_ids), 100):
            chunk = grp_loan_ids[i:i+100]
            try:
                rep_rows = fetch_all_paginated(
                    uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
                )
                for r in rep_rows:
                    lid = r.get("loan_id")
                    grp_reps_by_lid[lid] = grp_reps_by_lid.get(lid, 0.0) + float(r.get("amount_paid") or 0.0)
            except Exception:
                pass

    # Pre-fetch individual savings balances
    group_sav_map = {}
    if client_ids:
        try:
            res_bulk_sav = uow.client.table("individual_savings").select("client_id, deposit_amount, withdrawal_amount").in_("client_id", client_ids).execute()
            for s in (res_bulk_sav.data or []):
                cid = s.get("client_id")
                d_amt = float(s.get("deposit_amount") or 0.0)
                w_amt = float(s.get("withdrawal_amount") or 0.0)
                group_sav_map[cid] = group_sav_map.get(cid, 0.0) + (d_amt - w_amt)
        except Exception:
            pass

    # Determine group meeting day string & working-day eligibility once for the group
    from services.business_date_service import get_nigerian_holidays
    grp_meeting_day = None
    if group_clients and group_clients[0].get("group_id"):
        g_meta = _groups_by_id.get(group_clients[0]["group_id"])
        if g_meta:
            grp_meeting_day = _clean_meeting_day(g_meta.get("meeting_day"))
    elif selected_group != "Ungrouped":
        for _gval in _groups_by_id.values():
            if _make_group_label(_gval.get("group_id") or _gval.get("id")) == selected_group:
                grp_meeting_day = _clean_meeting_day(_gval.get("meeting_day"))
                break
    sheet_closures = ScheduleService._load_branch_closures(uow, current_user.branch_id)
    sheet_holidays = get_nigerian_holidays(years=[target_date.year - 1, target_date.year, target_date.year + 1])
    is_grp_meeting_today = _is_group_meeting_day_today(
        uow,
        current_user.branch_id,
        target_date,
        grp_meeting_day,
        closures=sheet_closures,
        holiday_map=sheet_holidays,
    )

    members: List[CollectionSheetMember] = []
    for c in group_clients:
        cid = c["client_id"]
        c_loans = loans_by_client.get(cid, [])
        sav_bal = group_sav_map.get(cid, 0.0)

        if not c_loans:
            actual_t_rep = today_reps_by_cid.get(cid, 0.0)
            actual_t_sav = today_sav_by_cid.get(cid, 0.0)
            t_tot = actual_t_rep + actual_t_sav
            t_stat = "UNRECORDED"
            if cid in today_rep_status_by_cid or cid in today_sav_by_cid:
                if t_tot > 0:
                    t_stat = "PAID"
                elif today_rep_status_by_cid.get(cid) == "NOT_PAID":
                    t_stat = "NOT_PAID"

            no_loan_locked, no_loan_lock_reason = _compute_off_meeting_lock(
                cycle=None,
                is_meeting_today=is_grp_meeting_today,
                overdue_arrears=0.0,
                group_meeting_day=grp_meeting_day,
                is_group_meeting_today=is_grp_meeting_today,
                has_loan=False,
            )

            members.append(CollectionSheetMember(
                client_id=cid,
                client_code=c["client_code"],
                client_name=c["name"],
                loan_id=None,
                loan_product="None",
                active_credit=0.0,
                remaining_balance=0.0,
                expected_repayment=0.0,
                savings_balance=sav_bal,
                is_asset=False,
                has_overdue=False,
                overdue_arrears=0.0,
                current_installment=0.0,
                is_future_loan=False,
                start_date=None,
                prev_rep=actual_t_rep,
                prev_dep=actual_t_sav,
                prev_status=t_stat if t_stat != "UNRECORDED" else "NOT_PAID",
                today_repayment=actual_t_rep,
                today_savings=actual_t_sav,
                today_status=t_stat,
                today_collected_total=t_tot,
                repayment_cycle="None",
                is_meeting_today=is_grp_meeting_today,
                is_off_meeting_locked=no_loan_locked,
                lock_reason=no_loan_lock_reason,
            ))
        else:
            for l_idx, loan_row in enumerate(c_loans):
                is_asset_l = bool(loan_row.get('is_asset') or 'asset' in str(loan_row.get('product_category') or '').lower())
                lid = loan_row.get('id') or loan_row.get('loan_id')
                act_cred = float(loan_row.get('active_credit') or loan_row.get('loan_amount') or 0.0)
                tot_due = float(loan_row.get('total_due') if loan_row.get('total_due') is not None else act_cred)

                # In-memory total paid & remaining balance (zero HTTP queries!)
                has_sched = lid in schedules_by_lid
                loan_sch_rows = schedules_by_lid.get(lid, [])
                sch_paid = sum(float(row.get("paid_amount") or 0.0) for row in loan_sch_rows) if loan_sch_rows else 0.0
                rep_paid = grp_reps_by_lid.get(lid, 0.0)
                paid_amt = max(sch_paid, rep_paid)
                rem_bal = max(0.0, tot_due - paid_amt)

                lp = loan_row.get('loan_products') or {}
                prod_name = str(lp.get('name') or ("Asset Loan" if is_asset_l else "Daily Loan"))

                # In-memory schedule due breakdown (zero HTTP queries!)
                due_info = ScheduleService.get_loan_due_breakdown(
                    uow=uow,
                    loan_id=lid,
                    evaluation_date=target_date,
                    client_id=cid,
                    loan_data=loan_row,
                    schedule_rows=loan_sch_rows,
                    meeting_day_str=grp_meeting_day,
                    total_paid_sch=paid_amt,
                    branch_closures=sheet_closures,
                )
                exp_rep = float(due_info.get("total_due_today") or 0.0)
                has_ov = bool(due_info.get("has_overdue", False))
                ov_arrears = float(due_info.get("overdue_arrears") or 0.0)
                curr_inst = float(due_info.get("current_installment") or 0.0)
                loan_cycle = str(due_info.get("cycle") or "Weekly")
                loan_is_mtg_today = bool(due_info.get("is_meeting_today", False))
                loan_locked, loan_lock_reason = _compute_off_meeting_lock(
                    cycle=loan_cycle,
                    is_meeting_today=loan_is_mtg_today,
                    overdue_arrears=ov_arrears,
                    group_meeting_day=grp_meeting_day,
                    is_group_meeting_today=is_grp_meeting_today,
                    has_loan=True,
                )

                inst_repay = float(loan_row.get('loan_repay') or loan_row.get('expected_installment') or 0.0)
                if exp_rep > 0.0:
                    exp_rep = min(exp_rep, rem_bal) if rem_bal > 0 else 0.0
                    if curr_inst <= 0.0 and not has_ov:
                        curr_inst = min(inst_repay, exp_rep) if inst_repay > 0 else exp_rep
                elif rem_bal > 0 and due_info.get("is_meeting_today") and not due_info.get("has_overdue"):
                    if curr_inst > 0:
                        exp_rep = curr_inst

                s_date_str = str(loan_row.get('start_date') or '')
                is_future = False
                if s_date_str and s_date_str not in ['None', '']:
                    try:
                        s_dt = date.fromisoformat(s_date_str[:10])
                        if s_dt > target_date:
                            is_future = True
                            exp_rep = 0.0
                    except Exception:
                        pass

                row_cid = cid if l_idx == 0 else f"{cid}-L{l_idx+1}"
                row_cname = c["name"] if l_idx == 0 else f"{c['name']} (LOAN {l_idx+1})"
                row_sav = sav_bal if l_idx == 0 else 0.0

                actual_t_rep = today_reps_by_lid.get(str(lid), today_reps_by_cid.get(cid, 0.0))
                actual_t_sav = today_sav_by_cid.get(cid, 0.0) if l_idx == 0 else 0.0
                t_tot = actual_t_rep + actual_t_sav

                t_stat = "UNRECORDED"
                if cid in today_rep_status_by_cid or cid in today_sav_by_cid or str(lid) in today_reps_by_lid:
                    if t_tot > 0:
                        t_stat = "PAID"
                    elif today_rep_status_by_cid.get(cid) == "NOT_PAID":
                        t_stat = "NOT_PAID"

                prev_rep_val = actual_t_rep or (exp_rep if exp_rep > 0 else 0.0)
                prev_dep_val = actual_t_sav

                members.append(CollectionSheetMember(
                    client_id=row_cid,
                    client_code=c["client_code"],
                    client_name=row_cname,
                    loan_id=str(lid),
                    loan_product=prod_name,
                    active_credit=act_cred,
                    remaining_balance=rem_bal,
                    expected_repayment=exp_rep,
                    savings_balance=row_sav,
                    is_asset=is_asset_l,
                    has_overdue=has_ov,
                    overdue_arrears=ov_arrears,
                    current_installment=curr_inst,
                    collection_mode=str(due_info.get("collection_mode") or "NONE"),
                    can_record_off_meeting_recovery=bool(due_info.get("can_record_off_meeting_recovery", False)),
                    loan_status=str(loan_row.get("status") or "Active"),
                    is_future_loan=is_future,
                    start_date=s_date_str[:10] if s_date_str else None,
                    prev_rep=prev_rep_val,
                    prev_dep=prev_dep_val,
                    prev_status=t_stat,
                    today_repayment=actual_t_rep,
                    today_savings=actual_t_sav,
                    today_status=t_stat,
                    today_collected_total=t_tot,
                    repayment_cycle=loan_cycle,
                    is_meeting_today=loan_is_mtg_today,
                    is_off_meeting_locked=loan_locked,
                    lock_reason=loan_lock_reason,
                ))

    return CollectionSheetResponse(
        group_name=selected_group,
        date=target_date.isoformat(),
        meeting_day=meeting_day,
        is_open=is_open,
        open_reason=open_reason,
        group_savings_balance=group_savings_balance,
        available_groups=available_groups,
        members=members,
        group_meeting_day=grp_meeting_day,
        is_group_meeting_today=is_grp_meeting_today,
    )


@router.get("/single-client-options", response_model=SingleClientOptionsResponse)
def get_single_client_options(
    date_str: Optional[str] = Query(None, alias="date"),
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns active clients and their active loans for Single Client Quick Entry (app.py L5252-5333).
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, date_str)
    is_open, open_reason = BusinessDateService.is_operational_open(uow, current_user.branch_id, target_date)
    officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id
    res_c = uow.client.table("clients").select(
        "client_id, client_code, name, status, group_id, groups!clients_group_id_fkey(name), client_memberships(group_id, groups(name)), client_statuses(name)"
    ).eq("officer_id", officer_id).execute()

    client_items = []
    all_c = res_c.data or []
    if not all_c:
        return SingleClientOptionsResponse(
            date=target_date.isoformat(),
            is_open=is_open,
            open_reason=open_reason,
            clients=[],
        )

    client_ids = [c["client_id"] for c in all_c]

    # Pre-fetch collections for target business date for all clients of this officer
    today_str = target_date.isoformat()
    today_sc_reps = {}
    today_sc_rep_status = {}
    try:
        res_tr1 = uow.client.table("repayments").select("client_id, amount_paid, payment_status, date").gte("date", f"{today_str}T00:00:00").lte("date", f"{today_str}T23:59:59").eq("officer_id", officer_id).execute()
        sc_reps_data = res_tr1.data or []
        if not sc_reps_data:
            res_tr2 = uow.client.table("repayments").select("client_id, amount_paid, payment_status, date").like("date", f"{today_str}%").eq("officer_id", officer_id).execute()
            sc_reps_data = res_tr2.data or []
        for r in sc_reps_data:
            cid = str(r.get("client_id") or "")
            amt = float(r.get("amount_paid") or 0.0)
            p_stat = str(r.get("payment_status") or "").upper()
            if cid:
                today_sc_reps[cid] = today_sc_reps.get(cid, 0.0) + amt
                if p_stat == "NOT_PAID" or amt == 0:
                    today_sc_rep_status[cid] = "NOT_PAID"
                elif amt > 0:
                    today_sc_rep_status[cid] = "PAID"
    except Exception:
        pass

    today_sc_sav = {}
    try:
        res_ts = uow.client.table("individual_savings").select("client_id, deposit_amount").eq("posting_date", today_str).eq("officer_id", officer_id).execute()
        for s in (res_ts.data or []):
            cid = str(s.get("client_id") or "")
            if cid:
                today_sc_sav[cid] = today_sc_sav.get(cid, 0.0) + float(s.get("deposit_amount") or 0.0)
    except Exception:
        pass

    sav_map = {}
    try:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(client_ids), 50):
            cid_chunk = client_ids[i:i+50]
            sav_rows = fetch_all_paginated(
                uow.client.table("individual_savings").select("client_id, deposit_amount, withdrawal_amount").in_("client_id", cid_chunk)
            )
            for s in sav_rows:
                cid = s.get("client_id")
                d_amt = float(s.get("deposit_amount") or 0.0)
                w_amt = float(s.get("withdrawal_amount") or 0.0)
                sav_map[cid] = sav_map.get(cid, 0.0) + (d_amt - w_amt)
    except Exception:
        pass

    loans_by_cid = {}
    all_active_loans = []
    try:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(client_ids), 50):
            cid_chunk = client_ids[i:i+50]
            res_l_rows = fetch_all_paginated(
                uow.client.table("loans").select(
                    "loan_id, client_id, loan_amount, active_credit, total_due, loan_repay, start_date, product_category, status, is_deleted, extra_fields, loan_products(name, repayment_cycle, installments)"
                ).in_("client_id", cid_chunk).in_("status", ["Active", "Approved", "ACTIVE", "Disbursed", "Defaulter", "DEFAULTER"])
            )
            for l in res_l_rows:
                if l.get("is_deleted"):
                    continue
                cid = l.get("client_id")
                if cid not in loans_by_cid:
                    loans_by_cid[cid] = []
                loans_by_cid[cid].append(l)
                all_active_loans.append(l)
    except Exception:
        pass

    # Bulk pre-fetch full schedule rows and repayments for ALL officer's open loans in paginated chunks of 100
    all_loan_ids = [l.get("loan_id") for l in all_active_loans if l.get("loan_id")]
    sched_paid_by_lid = {}
    sched_rows_by_lid: Dict[str, List[Dict[str, Any]]] = {}
    if all_loan_ids:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(all_loan_ids), 100):
            chunk = all_loan_ids[i:i+100]
            try:
                sch_rows = fetch_all_paginated(
                    uow.client.table("loan_schedule").select("*").in_("loan_id", chunk).order("installment_number")
                )
                for row in sch_rows:
                    lid = row.get("loan_id")
                    sched_rows_by_lid.setdefault(lid, []).append(row)
                    sched_paid_by_lid[lid] = sched_paid_by_lid.get(lid, 0.0) + float(row.get("paid_amount") or 0.0)
            except Exception:
                pass

    reps_by_lid = {}
    if all_loan_ids:
        from database.query_utils import fetch_all_paginated
        for i in range(0, len(all_loan_ids), 100):
            chunk = all_loan_ids[i:i+100]
            try:
                rep_rows = fetch_all_paginated(
                    uow.client.table("repayments").select("loan_id, amount_paid").in_("loan_id", chunk)
                )
                for r in rep_rows:
                    lid = r.get("loan_id")
                    reps_by_lid[lid] = reps_by_lid.get(lid, 0.0) + float(r.get("amount_paid") or 0.0)
            except Exception:
                pass

    all_grp_ids = list({c.get("group_id") for c in all_c if c.get("group_id")})
    grp_sav_map = {}
    grp_meeting_map = {}
    if all_grp_ids:
        try:
            res_gm = uow.client.table("groups").select("group_id, meeting_day").in_("group_id", all_grp_ids).execute()
            for gm in (res_gm.data or []):
                if gm.get("group_id") and gm.get("meeting_day"):
                    grp_meeting_map[gm["group_id"]] = gm["meeting_day"]
        except Exception:
            pass
        try:
            res_gs = uow.client.table("group_savings").select("group_id, deposit_amount, withdrawal_amount").in_("group_id", all_grp_ids).execute()
            for g in (res_gs.data or []):
                gid = g.get("group_id")
                d_amt = float(g.get("deposit_amount") or 0.0)
                w_amt = float(g.get("withdrawal_amount") or 0.0)
                grp_sav_map[gid] = grp_sav_map.get(gid, 0.0) + (d_amt - w_amt)
        except Exception:
            pass

    from services.business_date_service import get_nigerian_holidays
    sc_closures = ScheduleService._load_branch_closures(uow, current_user.branch_id)
    sc_holidays = get_nigerian_holidays(years=[target_date.year - 1, target_date.year, target_date.year + 1])

    for c in all_c:
        cid = c["client_id"]
        c_stat = (c.get("client_statuses") or {}).get("name") if isinstance(c.get("client_statuses"), dict) else c.get("status")
        if c_stat in ["Closed", "Suspended"]:
            continue

        c_group_id = c.get("group_id")
        g_name = (c.get("groups") or {}).get("name") if isinstance(c.get("groups"), dict) else None
        if not g_name:
            m_list = c.get("client_memberships") or []
            if isinstance(m_list, list) and m_list:
                g_name = (m_list[0].get("groups") or {}).get("name")
                if not c_group_id: c_group_id = m_list[0].get("group_id")

        is_in_grp = bool(g_name and g_name != "Ungrouped")
        g_mtg_day = _clean_meeting_day(grp_meeting_map.get(c_group_id)) if c_group_id else None
        is_g_mtg_today = _is_group_meeting_day_today(
            uow,
            current_user.branch_id,
            target_date,
            g_mtg_day,
            closures=sc_closures,
            holiday_map=sc_holidays,
        )
        p_sav = sav_map.get(cid, 0.0)
        g_sav = grp_sav_map.get(c_group_id, 0.0) if c_group_id else 0.0

        loan_options = []
        for l in loans_by_cid.get(cid, []):
            lid = l.get("id") or l.get("loan_id")
            act_cred = float(l.get("active_credit") or l.get("loan_amount") or 0.0)
            tot_due = float(l.get("total_due") if l.get("total_due") is not None else act_cred)
            paid_amt = max(sched_paid_by_lid.get(lid, 0.0), reps_by_lid.get(lid, 0.0))
            rem_bal = max(0.0, tot_due - paid_amt)
            lp = l.get("loan_products") or {}
            p_name = str(lp.get("name") or "Standard Loan")

            dur = float((l.get("extra_fields") or {}).get("duration") or lp.get("installments") or l.get("duration") or 1)
            inst = float(l.get("loan_repay") or (tot_due / dur if dur > 0 else tot_due))

            due_info = ScheduleService.get_loan_due_breakdown(
                uow=uow,
                loan_id=str(lid),
                evaluation_date=target_date,
                client_id=str(cid),
                loan_data=l,
                schedule_rows=sched_rows_by_lid.get(lid, []),
                meeting_day_str=g_mtg_day,
                total_paid_sch=paid_amt,
                branch_closures=sc_closures,
            )
            ov_arrears = float(due_info.get("overdue_arrears") or 0.0)
            has_ov = bool(due_info.get("has_overdue", False))
            curr_inst = float(due_info.get("current_installment") or 0.0)
            due_today = float(due_info.get("total_due_today") or 0.0)
            col_mode = str(due_info.get("collection_mode") or "NONE")
            can_off_rec = bool(due_info.get("can_record_off_meeting_recovery", False))
            l_cycle = str(due_info.get("cycle") or "Weekly")
            l_is_mtg_today = bool(due_info.get("is_meeting_today", False))
            l_locked, l_lock_reason = _compute_off_meeting_lock(
                cycle=l_cycle,
                is_meeting_today=l_is_mtg_today,
                overdue_arrears=ov_arrears,
                group_meeting_day=g_mtg_day,
                is_group_meeting_today=is_g_mtg_today,
                has_loan=True,
            )

            if rem_bal <= 0:
                exp_rep = 0.0
            elif due_today > 0:
                exp_rep = min(due_today, rem_bal)
            elif can_off_rec and ov_arrears > 0:
                exp_rep = min(ov_arrears, rem_bal)
            elif l_cycle.strip().lower() == "weekly" and not l_is_mtg_today:
                exp_rep = 0.0
            else:
                exp_rep = min(inst, rem_bal)

            loan_options.append(SingleClientLoanOption(
                loan_id=str(lid),
                label=f"{p_name} — Active Credit: ₦{act_cred:,.0f} (#{str(lid)[:8]})",
                product=p_name,
                active_credit=act_cred,
                remaining_balance=rem_bal,
                expected_repayment=exp_rep,
                overdue_arrears=ov_arrears,
                has_overdue=has_ov,
                current_installment=curr_inst,
                collection_mode=col_mode,
                can_record_off_meeting_recovery=can_off_rec,
                loan_status=str(l.get("status") or "Active"),
                repayment_cycle=l_cycle,
                is_meeting_today=l_is_mtg_today,
                is_off_meeting_locked=l_locked,
                lock_reason=l_lock_reason,
            ))

        c_locked, c_lock_reason = _compute_off_meeting_lock(
            cycle=None,
            is_meeting_today=is_g_mtg_today,
            overdue_arrears=0.0,
            group_meeting_day=g_mtg_day,
            is_group_meeting_today=is_g_mtg_today,
            has_loan=False,
        )
        if loan_options:
            # Expose client-level lock only if all open loans for the client are off-meeting locked
            c_locked = all(lo.is_off_meeting_locked for lo in loan_options)
            c_lock_reason = next((lo.lock_reason for lo in loan_options if lo.is_off_meeting_locked and lo.lock_reason), None) if c_locked else None

        t_rep = today_sc_reps.get(str(cid), 0.0)
        t_sav = today_sc_sav.get(str(cid), 0.0)
        t_tot = t_rep + t_sav
        t_stat = "UNRECORDED"
        if str(cid) in today_sc_rep_status or str(cid) in today_sc_sav:
            if t_tot > 0:
                t_stat = "PAID"
            elif today_sc_rep_status.get(str(cid)) == "NOT_PAID":
                t_stat = "NOT_PAID"

        client_items.append(SingleClientOption(
            client_id=cid,
            client_code=c.get("client_code") or str(cid)[:8],
            client_name=c["name"],
            group_id=c_group_id,
            group_name=g_name or "Ungrouped",
            raw_group_name=g_name,
            is_in_group=is_in_grp,
            personal_savings_balance=p_sav,
            group_savings_balance=g_sav,
            loans=loan_options,
            today_repayment=t_rep,
            today_savings=t_sav,
            today_collected=(t_stat in ["PAID", "NOT_PAID"]),
            today_status=t_stat,
            today_collected_total=t_tot,
            group_meeting_day=g_mtg_day,
            is_group_meeting_today=is_g_mtg_today,
            is_off_meeting_locked=c_locked,
            lock_reason=c_lock_reason,
        ))

    return SingleClientOptionsResponse(
        date=target_date.isoformat(),
        is_open=is_open,
        open_reason=open_reason,
        clients=client_items,
    )


@router.post("/single-submit", response_model=SingleClientSubmitResponse)
def submit_single_client(
    payload: SingleClientSubmitInput,
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Atomically posts an ad-hoc single client collection matching app.py L5377-5521.
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, payload.date)

    # Rate limit check for rapid double-clicking
    from services.rate_limiter import get_financial_rate_limiter
    fin_limiter = get_financial_rate_limiter()
    is_limited, retry_after = fin_limiter.check_rate_limit(f"{current_user.id}:single_collection")
    if is_limited:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Rapid submission detected. Please wait a moment before submitting another transaction.",
            headers={"Retry-After": str(retry_after)}
        )

    # Enforce strict BR-DATE-002 operational date freeze (never allow future-date posting)
    today_wat = BusinessDateService.get_nigeria_today()
    if target_date > today_wat:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Cannot submit collections for future date ({target_date.isoformat()}). Active calendar date is {today_wat.isoformat()}."
        )
    allow_closed = _resolve_late_entry_authorization(current_user, bool(getattr(payload, "is_late_entry", False)))
    is_open, open_reason = BusinessDateService.is_operational_open(uow, current_user.branch_id, target_date)
    if not is_open and not allow_closed:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=f"Cannot submit new collections today ({open_reason}).")

    # Verify client exists, resolve group meeting day, and verify user is authorized for client's branch
    res_c = uow.client.table("clients").select(
        "branch_id, group_id, groups!clients_group_id_fkey(group_id, name, meeting_day), client_memberships(group_id, groups(group_id, name, meeting_day))"
    ).eq("client_id", payload.client_id).execute()
    if not res_c.data:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Client not found.")
    c_row_meta = res_c.data[0] if isinstance(res_c.data[0], dict) else {}
    target_branch_id = c_row_meta.get("branch_id")
    check_branch_access(current_user, target_branch_id, "submit collections for this client")
    if target_branch_id and target_branch_id != current_user.branch_id and not allow_closed:
        b_open, b_reason = BusinessDateService.is_operational_open(uow, target_branch_id, target_date)
        if not b_open:
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=f"Cannot submit new collections today ({b_reason}).")

    client_group_id = c_row_meta.get("group_id") or payload.group_id
    client_meeting_day = _clean_meeting_day((c_row_meta.get("groups") or {}).get("meeting_day") if isinstance(c_row_meta.get("groups"), dict) else None)
    if not client_meeting_day:
        m_list_sc = c_row_meta.get("client_memberships") or []
        if isinstance(m_list_sc, list) and m_list_sc and isinstance(m_list_sc[0], dict):
            grp_nested = m_list_sc[0].get("groups")
            if isinstance(grp_nested, dict):
                client_meeting_day = _clean_meeting_day(grp_nested.get("meeting_day"))
            if not client_group_id:
                client_group_id = m_list_sc[0].get("group_id")
    if not client_meeting_day and client_group_id:
        try:
            g_res_sc = uow.client.table("groups").select("group_id, meeting_day").eq("group_id", client_group_id).limit(1).execute()
            g_rows_sc = getattr(g_res_sc, "data", None) or []
            if g_rows_sc and isinstance(g_rows_sc[0], dict) and g_rows_sc[0].get("group_id"):
                client_meeting_day = _clean_meeting_day(g_rows_sc[0].get("meeting_day"))
        except Exception:
            pass

    target_branch_name = current_user.branch
    target_officer_username = current_user.username
    from config.roles import is_non_branch_label
    if target_branch_id and is_non_branch_label(target_branch_name):
        try:
            res_bn = uow.client.table("branches").select("name").eq("branch_id", target_branch_id).execute()
            if res_bn.data:
                target_branch_name = res_bn.data[0]["name"]
        except Exception:
            pass

    from services.idempotency_service import IdempotencyService
    lock_res = IdempotencyService.acquire_lock(
        uow,
        payload.idempotency_key,
        "single_collection",
        payload,
        user_id=current_user.id,
        branch_id=target_branch_id or current_user.branch_id,
    )
    if lock_res.get("action") == "REPLAY":
        cached = lock_res.get("response_body") or {}
        return SingleClientSubmitResponse(**cached)

    try:
        date_str = target_date.isoformat()
        sc_batch_id = payload.batch_id or payload.idempotency_key

        is_not_paid = bool(payload.mark_not_paid)
        rep_amt = 0.0 if is_not_paid else float(payload.loan_repayment or 0.0)
        expected_amt = float(payload.expected_amount or 0.0)
        cur_inst_single = expected_amt
        has_ovd_single = False

        # Resolve authoritative loan & due breakdown (prevents off-meeting bypass & ensures accurate recovery classification)
        loan_select_cols = (
            "loan_id, client_id, branch_id, active_credit, total_due, loan_repay, status, is_deleted, "
            "loan_amount, start_date, expected_end_date, created_at, extra_fields, "
            "loan_products(name, repayment_cycle, installments)"
        )
        loan_row_sc = None
        target_lid = payload.loan_id
        try:
            if target_lid:
                lr = uow.client.table("loans").select(loan_select_cols).eq("loan_id", target_lid).limit(1).execute()
                lrows = [
                    r for r in (getattr(lr, "data", None) or [])
                    if isinstance(r, dict) and r.get("loan_id") and not r.get("is_deleted")
                    and str(r.get("status") or "").strip().lower() in {"active", "approved", "disbursed", "defaulter"}
                ]
                if lrows:
                    loan_row_sc = lrows[0]
            elif payload.client_id:
                lr = uow.client.table("loans").select(loan_select_cols).eq("client_id", payload.client_id).in_("status", list(ScheduleService.OPEN_LOAN_STATUSES)).execute()
                lrows = [
                    r for r in (getattr(lr, "data", None) or [])
                    if isinstance(r, dict) and r.get("loan_id") and not r.get("is_deleted")
                ]
                if lrows:
                    loan_row_sc = lrows[0]
                    target_lid = loan_row_sc.get("loan_id")
        except Exception:
            loan_row_sc = None

        bd = None
        has_real_loan = bool(loan_row_sc is not None and target_lid)
        if has_real_loan:
            try:
                bd = ScheduleService.get_loan_due_breakdown(
                    uow=uow,
                    loan_id=str(target_lid),
                    evaluation_date=target_date,
                    client_id=payload.client_id,
                    loan_data=loan_row_sc,
                    meeting_day_str=client_meeting_day,
                )
            except Exception:
                bd = None

        is_grp_mtg_today_sc = _is_group_meeting_day_today(uow, target_branch_id or current_user.branch_id, target_date, client_meeting_day)
        sc_cycle = str((bd or {}).get("cycle") or "Weekly") if (has_real_loan and bd) else None
        sc_is_mtg = bool((bd or {}).get("is_meeting_today", is_grp_mtg_today_sc)) if (has_real_loan and bd) else is_grp_mtg_today_sc
        sc_ov_arrears = float((bd or {}).get("overdue_arrears") or 0.0) if (has_real_loan and bd) else 0.0
        sc_eff_mtg_day = _clean_meeting_day((bd or {}).get("meeting_day")) or client_meeting_day

        sc_locked, sc_lock_reason = _compute_off_meeting_lock(
            cycle=sc_cycle,
            is_meeting_today=sc_is_mtg,
            overdue_arrears=sc_ov_arrears,
            group_meeting_day=sc_eff_mtg_day,
            is_group_meeting_today=is_grp_mtg_today_sc,
            has_loan=bool(has_real_loan and bd),
        )
        sc_is_off_meeting_recovery = bool(has_real_loan and bd and not sc_is_mtg and sc_ov_arrears > 0.0)

        has_loan_or_sav_activity = (
            rep_amt > 0.0
            or is_not_paid
            or float(payload.savings_deposit or 0.0) > 0.0
            or float(payload.group_savings_deposit or 0.0) > 0.0
        )
        if sc_locked and has_loan_or_sav_activity:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=sc_lock_reason)

        if sc_is_off_meeting_recovery:
            if is_not_paid:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Cannot mark a client as NOT PAID on an off-meeting day.",
                )
            if str(sc_cycle or "").strip().lower() == "weekly" and (
                float(payload.savings_deposit or 0.0) > 0.0 or float(payload.group_savings_deposit or 0.0) > 0.0
            ) and rep_amt <= 0.0:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="On an off-meeting day, savings may only be recorded alongside an overdue loan arrears recovery payment.",
                )

        if has_real_loan and bd and str(sc_cycle or "").strip().lower() == "monthly" and not sc_is_mtg and is_not_paid:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Cannot mark a Monthly loan as NOT PAID outside its scheduled due window.",
            )

        if has_real_loan and bd:
            bd_due = float(bd.get("total_due_today") or 0.0)
            if expected_amt <= 0.0 or bd_due > 0.0:
                expected_amt = bd_due if bd_due > 0.0 else (rep_amt if rep_amt > 0.0 else 0.0)
            cur_inst_single = float(bd.get("current_installment") or 0.0)
            has_ovd_single = bool(bd.get("has_overdue"))
        elif expected_amt <= 0.0 and (rep_amt > 0.0 or is_not_paid):
            expected_amt = rep_amt if rep_amt > 0 else 0.0
            cur_inst_single = expected_amt

        if is_not_paid or rep_amt > 0.0:
            cls_res = RepaymentService.classify_repayment(
                amount_paid=0.0 if is_not_paid else rep_amt,
                total_due_today=expected_amt,
                current_installment=cur_inst_single,
                has_overdue=has_ovd_single,
            )
            p_status = "NOT_PAID" if is_not_paid else cls_res["status"]
            overdue_val = expected_amt if is_not_paid else cls_res["overdue_shortfall"]
            if sc_is_off_meeting_recovery and rep_amt > 0.0:
                note_val = _format_off_meeting_recovery_note(payload.note)
            else:
                note_val = payload.note or ("Marked NOT PAID (Single Client Collection)" if is_not_paid else "Single Client Collection")
        else:
            p_status = "PAID"
            overdue_val = 0.0
            note_val = payload.note or "Single Client Collection"

        prod_low = str(payload.loan_product or "60 day").lower()
        rep_12w = rep_24w = rep_60d = rep_120d = rep_mth = 0
        if not is_not_paid:
            if "12 week" in prod_low or "12w" in prod_low: rep_12w = rep_amt
            elif "24 week" in prod_low or "24w" in prod_low: rep_24w = rep_amt
            elif "60 day" in prod_low or "60-day" in prod_low: rep_60d = rep_amt
            elif "120 day" in prod_low or "120-day" in prod_low: rep_120d = rep_amt
            elif "month" in prod_low: rep_mth = rep_amt
            else: rep_60d = rep_amt

        has_valid_inline_grp_sav = bool(
            float(payload.group_savings_deposit or 0.0) > 0.0
            and payload.group_name
            and payload.group_name != "Ungrouped"
        )
        tx_type_single = (
            "Loan"
            if (rep_amt > 0 or is_not_paid)
            else ("Individual Savings Deposit" if payload.savings_deposit > 0 else ("Group Savings Deposit" if has_valid_inline_grp_sav else "Fee Payment"))
        )
        sav_remarks_sc = (
            "Off-Meeting Overdue Recovery — Personal Savings Deposit"
            if (sc_is_off_meeting_recovery and rep_amt > 0.0 and payload.savings_deposit > 0.0)
            else note_val
        )
        gsav_remarks_sc = (
            f"Off-Meeting Overdue Recovery — Group Savings Deposit from {payload.client_name}"
            if (sc_is_off_meeting_recovery and rep_amt > 0.0 and has_valid_inline_grp_sav)
            else f"Group Savings Deposit from {payload.client_name}"
        )

        records_to_insert = []
        if is_not_paid or payload.savings_deposit > 0 or has_valid_inline_grp_sav or rep_amt > 0 or payload.app_fee > 0 or payload.passbook_fee > 0 or payload.misc_fee > 0 or payload.credit_form_damage > 0 or payload.bonus > 0:
            sc_row = {
                "batch_id": sc_batch_id,
                "tx_id": str(uuid.uuid5(uuid.NAMESPACE_DNS, f"{sc_batch_id}_{payload.client_id}_rep")),
                "savings_tx_id": str(uuid.uuid5(uuid.NAMESPACE_DNS, f"{sc_batch_id}_{payload.client_id}_sav")),
                "misc_tx_id": str(uuid.uuid5(uuid.NAMESPACE_DNS, f"{sc_batch_id}_{payload.client_id}_misc")),
                "fee_reference": sc_batch_id,
                "Date": date_str,
                "Client ID": payload.client_id,
                "Client Name": payload.client_name,
                "Group Name": payload.group_name or "Ungrouped",
                "Group ID": payload.group_id or client_group_id,
                "group_id": payload.group_id or client_group_id,
                "Officer": target_officer_username,
                "Branch": target_branch_name,
                "client_id": payload.client_id,
                "id": payload.client_id,
                "loan_id": payload.loan_id or target_lid,
                "Amount Paid": rep_amt,
                "Transaction Type": tx_type_single,
                "Note": note_val,
                "savings_remarks": sav_remarks_sc,
                "Savings Amount": payload.savings_deposit,
                "Withdrawal Amount": 0.0,
                "Loan Repayment Amount": rep_amt,
                "Repayment 12 Weeks": rep_12w,
                "Repayment 24 Weeks": rep_24w,
                "Repayment 60 Days": rep_60d,
                "Repayment 120 Days": rep_120d,
                "Monthly": rep_mth,
                "App Fee": payload.app_fee,
                "Pass Book Bonus": payload.passbook_fee,
                "Misc Fees": payload.misc_fee,
                "Credit Form Damage": payload.credit_form_damage,
                "Bonus": payload.bonus,
                "Payment Status": p_status,
                "Expected Amount": expected_amt,
                "Overdue Amount": overdue_val,
                "mark_not_paid": is_not_paid,
                "actor_username": current_user.username,
                "actor_role": current_user.role,
            }
            if has_valid_inline_grp_sav:
                gsav_uuid_sc = str(uuid.uuid5(uuid.NAMESPACE_DNS, f"{sc_batch_id}_group_{payload.client_id}_sav"))
                sc_row.update({
                    "inline_group_savings_deposit": float(payload.group_savings_deposit),
                    "Group Savings Deposit": float(payload.group_savings_deposit),
                    "group_savings_tx_id": gsav_uuid_sc,
                    "group_savings_idempotency_key": gsav_uuid_sc,
                    "group_savings_remarks": gsav_remarks_sc,
                })
            records_to_insert.append(sc_row)

        if not records_to_insert:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="No collection amounts provided to submit.")

        from services.collection_batch_service import save_repayments
        try:
            receipt = save_repayments(records_to_insert, batch_id=sc_batch_id, allow_closed_date=allow_closed)
        except TypeError:
            receipt = save_repayments(records_to_insert, batch_id=sc_batch_id)
        sc_fees = (
            float(payload.app_fee or 0.0)
            + float(payload.passbook_fee or 0.0)
            + float(payload.misc_fee or 0.0)
            + float(payload.credit_form_damage or 0.0)
            + float(payload.bonus or 0.0)
        )
        fee_breakdown = [
            {"fee_type": f_t, "label": f_lbl, "amount": float(f_amt)}
            for f_t, f_lbl, f_amt in (
                ("PROCESSING_FEE", "Credit Form / App Fee", payload.app_fee or 0.0),
                ("PASSBOOK", "Pass Book", payload.passbook_fee or 0.0),
                ("MISC_FEE", "Misc Fee", payload.misc_fee or 0.0),
                ("CREDIT_FORM_DAMAGE", "Credit Form Damage", payload.credit_form_damage or 0.0),
                ("BONUS", "Bonus", payload.bonus or 0.0),
            )
            if float(f_amt) > 0.0
        ]
        if receipt:
            receipt["batch_id"] = sc_batch_id
            receipt["idempotency_key"] = payload.idempotency_key
            receipt["group_name"] = f"Single Client: {payload.client_name} ({payload.group_name})" if payload.group_name != "Ungrouped" else f"Single Client: {payload.client_name}"
            receipt["officer"] = target_officer_username
            receipt["branch"] = target_branch_name
            receipt["date"] = date_str
            receipt["timestamp"] = datetime.now().strftime("%d %b %Y, %I:%M %p")
            tot_rep_sc = float(receipt.get("total_repayment", 0.0) or 0.0)
            tot_sav_sc = float(receipt.get("total_savings", 0.0) or 0.0)
            tot_fees_sc = float(receipt.get("total_fees", sc_fees) or sc_fees)
            receipt["total_fees"] = tot_fees_sc
            receipt["fees_breakdown"] = fee_breakdown
            receipt["total_cash"] = float(receipt.get("total_cash") or 0.0)
            if receipt["total_cash"] < (tot_rep_sc + tot_sav_sc + tot_fees_sc):
                receipt["total_cash"] = tot_rep_sc + tot_sav_sc + tot_fees_sc

        resp = SingleClientSubmitResponse(
            success=True,
            receipt=receipt,
            message=f"Successfully posted single client collection for {payload.client_name}!",
            idempotency_key=payload.idempotency_key,
            batch_id=sc_batch_id
        )
        IdempotencyService.commit_result(uow, payload.idempotency_key, 200, resp)
        return resp
    except Exception as ex:
        try:
            status_c = getattr(ex, "status_code", 400)
            detail_m = getattr(ex, "detail", str(ex))
            IdempotencyService.record_failure(uow, payload.idempotency_key, str(detail_m), status_code=status_c)
        except Exception:
            pass
        raise


@router.post("/batch-submit", response_model=BatchCollectionResponse)
def submit_batch_collections(
    payload: BatchCollectionInput,
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Atomically posts group collections and returns receipt matching app.py L6081-6101 & save_repayments.
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, payload.date)

    # Rate limit check for rapid double-clicking
    from services.rate_limiter import get_financial_rate_limiter
    fin_limiter = get_financial_rate_limiter()
    is_limited, retry_after = fin_limiter.check_rate_limit(f"{current_user.id}:batch_collection")
    if is_limited:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Rapid submission detected. Please wait a moment before submitting another transaction.",
            headers={"Retry-After": str(retry_after)}
        )

    target_branch_id = current_user.branch_id
    target_branch_name = current_user.branch
    target_officer_username = current_user.username

    # Guard: verify all submitted clients belong to an authorized branch (supporting UUIDs, client_codes, -ASSET, and -L2 suffixes)
    submitted_client_ids = [item.client_id for item in payload.collections if item.client_id]
    if submitted_client_ids:
        def _is_uuid(val):
            try:
                uuid.UUID(str(val))
                return True
            except (ValueError, TypeError, AttributeError):
                return False

        stripped_map = {cid: _strip_synthetic_client_suffix(cid) for cid in submitted_client_ids if not str(cid).startswith("GROUP-")}
        uuid_cids = list({sv for sv in stripped_map.values() if _is_uuid(sv)})
        code_cids = list({sv for sv in stripped_map.values() if not _is_uuid(sv)})

        cid_branch_map = {}
        if uuid_cids:
            res_u = uow.client.table("clients").select("client_id, branch_id").in_("client_id", uuid_cids).execute()
            if res_u.data and isinstance(res_u.data, list) and len(res_u.data) > 0 and isinstance(res_u.data[0], dict):
                for r in res_u.data:
                    cid_branch_map[r["client_id"]] = r.get("branch_id")
        if code_cids:
            res_c = uow.client.table("clients").select("client_id, client_code, branch_id").in_("client_code", code_cids).execute()
            if res_c.data and isinstance(res_c.data, list) and len(res_c.data) > 0 and isinstance(res_c.data[0], dict):
                for r in res_c.data:
                    cid_branch_map[r.get("client_code")] = r.get("branch_id")
                    cid_branch_map[r.get("client_id")] = r.get("branch_id")

        if cid_branch_map:
            for item in payload.collections:
                if item.client_id and not item.client_id.startswith("GROUP-"):
                    stripped_id = stripped_map.get(item.client_id, item.client_id)
                    b_id = cid_branch_map.get(item.client_id) or cid_branch_map.get(stripped_id)
                    if not b_id:
                        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=f"Client {item.client_id} not found.")
                    check_branch_access(current_user, b_id, "submit collections for this client")

            first_b_id = next((v for v in cid_branch_map.values() if v), None)
            from config.roles import is_non_branch_label
            if first_b_id and (not target_branch_id or is_non_branch_label(current_user.branch)):
                target_branch_id = first_b_id
                try:
                    res_bn = uow.client.table("branches").select("name").eq("branch_id", first_b_id).execute()
                    if res_bn.data:
                        target_branch_name = res_bn.data[0]["name"]
                except Exception:
                    pass

    # Resolve officer assignment if submitting user is an Admin/BM/Director (handles disambiguated group labels)
    if current_user.role in ["Admin", "Super Admin", "Director", "BM", "Branch Manager", "AM", "Area Manager"] and payload.group_name and payload.group_name != "Ungrouped":
        try:
            g_res_data = []
            m_g = re.match(r"^(.+?)\s*\(\s*#(\d+)(?:\s*-\s*[^)]+)?\s*\)$", payload.group_name)
            if m_g:
                q_g = uow.client.table("groups").select("officer_id").eq("group_number", m_g.group(2).strip()).ilike("name", m_g.group(1).strip())
                if target_branch_id:
                    q_g = q_g.eq("branch_id", target_branch_id)
                g_res_data = q_g.execute().data or []
            if not g_res_data:
                q_g2 = uow.client.table("groups").select("officer_id").eq("name", payload.group_name)
                if target_branch_id:
                    q_g2 = q_g2.eq("branch_id", target_branch_id)
                g_res_data = q_g2.execute().data or []
            if g_res_data and g_res_data[0].get("officer_id"):
                off_uid = g_res_data[0]["officer_id"]
                res_u = uow.client.table("app_users").select("username").eq("id", off_uid).execute()
                if res_u.data and res_u.data[0].get("username"):
                    target_officer_username = res_u.data[0]["username"]
        except Exception:
            pass

    today_wat = BusinessDateService.get_nigeria_today()
    if target_date > today_wat:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail=f"Cannot submit batch collections for future date ({target_date.isoformat()}). Active calendar date is {today_wat.isoformat()}."
        )
    allow_closed = _resolve_late_entry_authorization(current_user, bool(getattr(payload, "is_late_entry", False)))
    is_open, open_reason = BusinessDateService.is_operational_open(uow, target_branch_id or current_user.branch_id, target_date)
    if not is_open and not allow_closed:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail=f"Cannot submit new collections today ({open_reason}).")

    from services.idempotency_service import IdempotencyService
    lock_res = IdempotencyService.acquire_lock(
        uow,
        payload.idempotency_key,
        "batch_collection",
        payload,
        user_id=current_user.id,
        branch_id=target_branch_id or current_user.branch_id,
    )
    if lock_res.get("action") == "REPLAY":
        cached = lock_res.get("response_body") or {}
        return BatchCollectionResponse(**cached)

    try:
        date_str = target_date.isoformat()
        batch_id = payload.batch_id or payload.idempotency_key

        # Resolve group ID & scheduled meeting day for strict off-meeting validation and tagging
        resolved_batch_grp_id = None
        grp_meeting_day_batch = None
        if payload.group_name and payload.group_name != "Ungrouped":
            try:
                m_grp_b = re.match(r"^(.+?)\s*\(\s*#(\d+)(?:\s*-\s*[^)]+)?\s*\)$", payload.group_name)
                if m_grp_b:
                    qg_b = uow.client.table("groups").select("group_id, meeting_day").eq("group_number", m_grp_b.group(2).strip()).ilike("name", m_grp_b.group(1).strip())
                    if target_branch_id:
                        qg_b = qg_b.eq("branch_id", target_branch_id)
                    g_rows_b = [r for r in (qg_b.limit(1).execute().data or []) if isinstance(r, dict) and r.get("group_id")]
                    if g_rows_b:
                        resolved_batch_grp_id = g_rows_b[0].get("group_id")
                        grp_meeting_day_batch = _clean_meeting_day(g_rows_b[0].get("meeting_day"))
                if not resolved_batch_grp_id:
                    qg2_b = uow.client.table("groups").select("group_id, meeting_day").eq("name", payload.group_name)
                    if target_branch_id:
                        qg2_b = qg2_b.eq("branch_id", target_branch_id)
                    g_rows2_b = [r for r in (qg2_b.limit(1).execute().data or []) if isinstance(r, dict) and r.get("group_id")]
                    if g_rows2_b:
                        resolved_batch_grp_id = g_rows2_b[0].get("group_id")
                        grp_meeting_day_batch = _clean_meeting_day(g_rows2_b[0].get("meeting_day"))
            except Exception:
                pass

        is_grp_meeting_today_batch = _is_group_meeting_day_today(
            uow, target_branch_id or current_user.branch_id, target_date, grp_meeting_day_batch
        )

        # Pre-fetch loans for items that provide a loan_id for authoritative off-meeting & arrears enforcement
        batch_loan_ids = [str(it.loan_id) for it in payload.collections if it.loan_id]
        batch_loans_by_id: Dict[str, dict] = {}
        if batch_loan_ids:
            try:
                lr_b = uow.client.table("loans").select(
                    "loan_id, client_id, branch_id, active_credit, total_due, loan_repay, status, is_deleted, "
                    "loan_amount, start_date, expected_end_date, created_at, extra_fields, "
                    "loan_products(name, repayment_cycle, installments)"
                ).in_("loan_id", list(dict.fromkeys(batch_loan_ids))).execute()
                for row in (getattr(lr_b, "data", None) or []):
                    if isinstance(row, dict) and row.get("loan_id") and not row.get("is_deleted"):
                        if str(row.get("status") or "").strip().lower() in {"active", "approved", "disbursed", "defaulter"}:
                            batch_loans_by_id[str(row["loan_id"])] = row
            except Exception:
                pass

        any_valid_off_meeting_recovery = False
        any_due_today_member = False
        to_insert = []

        for item in payload.collections:
            sav = float(item.savings_deposit_amount or 0)
            sav_wd = float(item.savings_withdrawal_amount or 0)
            is_marked_not_paid = bool(item.mark_not_paid)
            rep = 0.0 if is_marked_not_paid else float(item.loan_repayment_amount or 0)
            app = float(item.app_fee or 0)
            pb = float(item.passbook_bonus or 0)
            misc = float(item.misc_fees or 0)
            asset_cr = float(item.asset_credit_sales or 0)
            cc = float(item.cash_and_carry or 0)
            cfd = float(item.credit_form_damage or 0)
            bon = float(item.bonus or 0)
            exp_amt = float(item.expected_amount or 0)

            if asset_cr > 0 or cc > 0:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="Asset Loans and Cash & Carry sales must be recorded through Loan Origination using live branch stock selection.",
                )

            if sav == 0 and sav_wd == 0 and rep == 0 and app == 0 and pb == 0 and misc == 0 and asset_cr == 0 and cc == 0 and cfd == 0 and bon == 0:
                if not is_marked_not_paid:
                    continue

            l_row_b = batch_loans_by_id.get(str(item.loan_id)) if item.loan_id else None
            due_b = None
            if l_row_b is not None:
                try:
                    due_b = ScheduleService.get_loan_due_breakdown(
                        uow=uow,
                        loan_id=str(item.loan_id),
                        evaluation_date=target_date,
                        client_id=item.client_id,
                        loan_data=l_row_b,
                        meeting_day_str=grp_meeting_day_batch,
                    )
                except Exception:
                    due_b = None

            b_cycle = str((due_b or {}).get("cycle") or "Weekly") if (l_row_b and due_b) else None
            b_is_mtg = bool((due_b or {}).get("is_meeting_today", is_grp_meeting_today_batch)) if (l_row_b and due_b) else is_grp_meeting_today_batch
            b_ov_arrears = float((due_b or {}).get("overdue_arrears") or 0.0) if (l_row_b and due_b) else 0.0
            b_eff_mtg_day = _clean_meeting_day((due_b or {}).get("meeting_day")) or grp_meeting_day_batch

            b_locked, b_lock_reason = _compute_off_meeting_lock(
                cycle=b_cycle,
                is_meeting_today=b_is_mtg,
                overdue_arrears=b_ov_arrears,
                group_meeting_day=b_eff_mtg_day,
                is_group_meeting_today=is_grp_meeting_today_batch,
                has_loan=bool(l_row_b and due_b),
            )
            b_is_off_meeting_rec = bool(l_row_b and due_b and not b_is_mtg and b_ov_arrears > 0.0)

            if b_locked and (rep > 0 or is_marked_not_paid or sav > 0 or sav_wd > 0):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail=f"{item.client_name}: {b_lock_reason}",
                )
            if b_is_off_meeting_rec:
                if is_marked_not_paid:
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail=f"{item.client_name}: Cannot mark NOT PAID on an off-meeting day.",
                    )
                if str(b_cycle or "").strip().lower() == "weekly" and (sav > 0 or sav_wd > 0) and rep <= 0:
                    raise HTTPException(
                        status_code=status.HTTP_400_BAD_REQUEST,
                        detail=f"{item.client_name}: On an off-meeting day, savings may only be recorded alongside an overdue loan arrears recovery payment.",
                    )
                if rep > 0:
                    any_valid_off_meeting_recovery = True
            if l_row_b and due_b and str(b_cycle or "").strip().lower() == "monthly" and not b_is_mtg and is_marked_not_paid:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail=f"{item.client_name}: Cannot mark a Monthly loan NOT PAID outside its scheduled due window.",
                )
            if b_is_mtg:
                any_due_today_member = True

            cls_cur_inst = float((due_b or {}).get("current_installment") or exp_amt) if (l_row_b and due_b) else exp_amt
            cls_has_ov = bool((due_b or {}).get("has_overdue", False)) if (l_row_b and due_b) else False
            if l_row_b and due_b:
                bd_due_b = float(due_b.get("total_due_today") or 0.0)
                if bd_due_b > 0.0:
                    exp_amt = bd_due_b

            if is_marked_not_paid or rep > 0:
                cls_res = RepaymentService.classify_repayment(
                    amount_paid=0.0 if is_marked_not_paid else rep,
                    total_due_today=exp_amt,
                    current_installment=cls_cur_inst,
                    has_overdue=cls_has_ov,
                )
                p_status = "NOT_PAID" if is_marked_not_paid else cls_res["status"]
                overdue_val = exp_amt if is_marked_not_paid else cls_res["overdue_shortfall"]
                tx_type = "Loan"
                if b_is_off_meeting_rec and rep > 0:
                    row_note = f"Off-Meeting Overdue Recovery - {payload.group_name}"
                else:
                    row_note = f"Daily Collection - {payload.group_name}" if not is_marked_not_paid else "Marked NOT PAID (₦0 Collection)"
            else:
                # Savings-only, Fee-only, or Asset Cash entries do not record an unpaid loan mark
                p_status = "PAID"
                overdue_val = 0.0
                tx_type = "Individual Savings Deposit"
                row_note = f"Daily Collection - {payload.group_name}"

            b_sav_remarks = (
                "Off-Meeting Overdue Recovery — Personal Savings Deposit"
                if (b_is_off_meeting_rec and rep > 0 and sav > 0)
                else row_note
            )

            prod_low = str(item.loan_product or "60 day").lower()
            rep_12w = rep_24w = rep_60d = rep_120d = rep_mth = 0
            if not is_marked_not_paid:
                if "12 week" in prod_low or "12w" in prod_low: rep_12w = rep
                elif "24 week" in prod_low or "24w" in prod_low: rep_24w = rep
                elif "60 day" in prod_low or "60-day" in prod_low: rep_60d = rep
                elif "120 day" in prod_low or "120-day" in prod_low: rep_120d = rep
                elif "month" in prod_low: rep_mth = rep
                else: rep_60d = rep

            to_insert.append({
                "batch_id": batch_id,
                "Date": date_str,
                "Client ID": item.client_id,
                "Client Name": item.client_name,
                "loan_id": item.loan_id,
                "Officer": target_officer_username,
                "Branch": target_branch_name,
                "Amount Paid": rep,
                "Transaction Type": tx_type,
                "Note": row_note,
                "savings_remarks": b_sav_remarks,
                "Savings Amount": sav,
                "Withdrawal Amount": sav_wd,
                "Loan Repayment Amount": rep,
                "Repayment 12 Weeks": rep_12w,
                "Repayment 24 Weeks": rep_24w,
                "Repayment 60 Days": rep_60d,
                "Repayment 120 Days": rep_120d,
                "Monthly": rep_mth,
                "App Fee": app,
                "Pass Book Bonus": pb,
                "Misc Fees": misc,
                "Asset Credit Sales": asset_cr,
                "Cash and Carry": cc,
                "Credit Form Damage": cfd,
                "Bonus": bon,
                "Payment Status": p_status,
                "Expected Amount": exp_amt,
                "Overdue Amount": overdue_val,
                "mark_not_paid": is_marked_not_paid
            })

        g_dep = float(payload.group_savings_deposit or 0)
        g_wd = float(payload.group_savings_withdrawal or 0)
        if g_dep > 0 or g_wd > 0:
            if grp_meeting_day_batch and not is_grp_meeting_today_batch and not any_valid_off_meeting_recovery and not any_due_today_member:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail=f"Off-meeting day restriction ({payload.group_name} meets {grp_meeting_day_batch}): Group savings can only be recorded on the meeting day or alongside an overdue arrears recovery.",
                )
            gsav_note_batch = (
                f"Off-Meeting Overdue Recovery — Group Savings for {payload.group_name}"
                if (grp_meeting_day_batch and not is_grp_meeting_today_batch and any_valid_off_meeting_recovery)
                else f"Group Savings for {payload.group_name}"
            )
            grp_entry = {
                "batch_id": batch_id,
                "Date": date_str,
                "Client ID": f"GROUP-{payload.group_name}",
                "Client Name": f"{payload.group_name} Meeting",
                "Officer": target_officer_username,
                "Branch": target_branch_name,
                "Amount Paid": g_dep,
                "Transaction Type": "Group Meeting",
                "Note": gsav_note_batch,
                "Savings Amount": g_dep,
                "Withdrawal Amount": g_wd,
                "Group Savings Deposit": g_dep,
                "Group Savings Withdrawal": g_wd,
                "Loan Repayment Amount": 0
            }
            if resolved_batch_grp_id:
                grp_entry["group_id"] = resolved_batch_grp_id
            to_insert.append(grp_entry)

        if not to_insert:
            raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="No collection entries provided to save.")

        from services.collection_batch_service import save_repayments
        try:
            receipt = save_repayments(to_insert, batch_id=batch_id, allow_closed_date=allow_closed)
        except TypeError:
            receipt = save_repayments(to_insert, batch_id=batch_id)
        if receipt:
            receipt["batch_id"] = batch_id
            receipt["idempotency_key"] = payload.idempotency_key
            receipt["group_name"] = payload.group_name
            receipt["officer"] = target_officer_username
            receipt["branch"] = target_branch_name
            receipt["date"] = date_str
            receipt["timestamp"] = datetime.now().strftime("%d %b %Y, %I:%M %p")

        tot_fees = sum(
            float(item.app_fee or 0.0) +
            float(item.passbook_bonus or 0.0) +
            float(item.misc_fees or 0.0) +
            float(item.asset_credit_sales or 0.0) +
            float(item.cash_and_carry or 0.0) +
            float(item.credit_form_damage or 0.0) +
            float(item.bonus or 0.0)
            for item in payload.collections
        )
        tot_rep = float(receipt.get("total_repayment", 0.0)) if receipt else 0.0
        tot_sav = float(receipt.get("total_savings", 0.0)) if receipt else 0.0
        tot_cash_in = tot_rep + tot_sav + tot_fees
        if receipt:
            receipt["total_fees"] = tot_fees
            receipt["total_cash"] = tot_cash_in

        try:
            branch_id = target_branch_id or current_user.branch_id or (uow.cashbook._resolve_branch_id(target_branch_name) if hasattr(uow, 'cashbook') else None)
            officer_id = (uow.loans._resolve_officer_id(target_officer_username) if hasattr(uow, 'loans') else None) or current_user.id
            if branch_id and hasattr(uow, 'cashbook') and hasattr(uow.cashbook, 'rebuild_projection'):
                uow.cashbook.rebuild_projection(branch_id, target_date, officer_id=officer_id)
        except Exception:
            pass

        resp = BatchCollectionResponse(
            success=True,
            total_cash_in=tot_cash_in,
            total_repayments=tot_rep,
            total_savings=tot_sav,
            items_processed=len(to_insert),
            message=f"Successfully posted {len(to_insert)} collection entries for {payload.group_name}! (Total Cash In: ₦{tot_cash_in:,.2f})",
            receipt=receipt
        )
        IdempotencyService.commit_result(uow, payload.idempotency_key, 200, resp)
        return resp
    except Exception as ex:
        try:
            status_c = getattr(ex, "status_code", 400)
            detail_m = getattr(ex, "detail", str(ex))
            IdempotencyService.record_failure(uow, payload.idempotency_key, str(detail_m), status_code=status_c)
        except Exception:
            pass
        raise


@router.get("/transaction/{idempotency_key}")
def get_transaction_status(
    idempotency_key: str,
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Retrieves the authoritative commit status and cached receipt for a client transaction key.
    Enables safe mobile network failure recovery without creating duplicate financial transactions.
    """
    from services.idempotency_service import IdempotencyService
    record = IdempotencyService.get_transaction_status(uow, idempotency_key)
    if not record:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Transaction key not found.")
    IdempotencyService.assert_transaction_access(current_user, record)
    return {
        "idempotency_key": record.get("key"),
        "scope": record.get("scope"),
        "status": record.get("status"),
        "response_code": record.get("response_code"),
        "response_body": record.get("response_body"),
        "created_at": record.get("created_at"),
        "locked_at": record.get("locked_at")
    }


@router.get("/history", response_model=CollectionsHistoryResponse)
def get_collections_history(
    date_str: Optional[str] = Query(None, alias="date"),
    officer: Optional[str] = Query(None, alias="officer"),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns audit history matching app.py L6401-6978.
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, date_str)

    hist_date_str = target_date.isoformat()
    search_term = (search or "").strip().lower()

    is_manager = current_user.role in ["BM", "Branch Manager", "AM", "Area Manager", "Director", "Admin", "Super Admin"]
    available_officers: List[str] = []

    # Preload group id -> group name map to guarantee bulletproof group resolution (app.py L6457-6464)
    all_groups_map = {}
    try:
        g_res = uow.client.table("groups").select("group_id, name").execute()
        all_groups_map = {g["group_id"]: g["name"] for g in (g_res.data or []) if g.get("group_id") and g.get("name")}
    except Exception:
        pass

    # Preload user map for displaying officer names (app.py L6594-6601)
    hist_user_cache = {}
    try:
        for u in uow.users.find_all():
            u_nm = getattr(u, 'username', '') or ""
            f_nm = getattr(u, 'full_name', '') or ""
            hist_user_cache[u.id] = f"{u_nm} ({f_nm})" if u_nm and f_nm else (f_nm or u_nm or "Officer")
            if is_manager and u_nm and getattr(u, 'role', '') in ["CO", "Credit Officer", "Officer"] and getattr(u, 'branch_id', None) == current_user.branch_id:
                if u_nm not in available_officers:
                    available_officers.append(u_nm)
    except Exception:
        pass
    if is_manager:
        available_officers.sort()

    q_reps = uow.client.table("repayments").select(
        "id, client_id, amount_paid, transaction_type, date, created_at, note, officer_id, loan_id, payment_status, expected_amount, overdue_amount, "
        "clients(name, client_code, group_id, groups!clients_group_id_fkey(name)), loans(loan_amount, active_credit, loan_products(name))"
    )
    q_sav = uow.client.table("individual_savings").select(
        "id, client_id, deposit_amount, withdrawal_amount, posting_date, created_at, reference, remarks, officer_id, "
        "clients(name, client_code, group_id, groups!clients_group_id_fkey(name))"
    )
    q_gsav = uow.client.table("group_savings").select(
        "id, group_id, deposit_amount, withdrawal_amount, posting_date, created_at, reference, remarks, officer_id, groups(name)"
    )

    if not is_manager:
        officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id
        q_reps = q_reps.eq("officer_id", officer_id)
        q_sav = q_sav.eq("officer_id", officer_id)
        q_gsav = q_gsav.eq("officer_id", officer_id)
    else:
        if current_user.role in ["AM", "Area Manager"]:
            assigned_branch_ids = getattr(current_user, "assigned_branch_ids", [current_user.branch_id])
            if assigned_branch_ids:
                q_reps = q_reps.in_("branch_id", assigned_branch_ids)
                q_sav = q_sav.in_("branch_id", assigned_branch_ids)
                q_gsav = q_gsav.in_("branch_id", assigned_branch_ids)
        elif current_user.branch_id:
            q_reps = q_reps.eq("branch_id", current_user.branch_id)
            q_sav = q_sav.eq("branch_id", current_user.branch_id)
            q_gsav = q_gsav.eq("branch_id", current_user.branch_id)

        if officer and officer != "All Officers":
            target_uid = uow.loans._resolve_officer_id(officer)
            if target_uid:
                q_reps = q_reps.eq("officer_id", target_uid)
                q_sav = q_sav.eq("officer_id", target_uid)
                q_gsav = q_gsav.eq("officer_id", target_uid)

    from concurrent.futures import ThreadPoolExecutor

    with ThreadPoolExecutor(max_workers=3) as executor:
        f_reps = executor.submit(lambda: q_reps.gte("date", f"{hist_date_str}T00:00:00").lte("date", f"{hist_date_str}T23:59:59").order("created_at", desc=True).execute().data or [])
        f_sav = executor.submit(lambda: q_sav.eq("posting_date", hist_date_str).order("created_at", desc=True).execute().data or [])
        f_gsav = executor.submit(lambda: q_gsav.eq("posting_date", hist_date_str).order("created_at", desc=True).execute().data or [])

        reps_list = f_reps.result()
        sav_list = f_sav.result()
        gsav_list = f_gsav.result()

    approved_reversed_ids = set()
    reversal_entry_ids = set()
    try:
        res_app_corr = uow.client.table("correction_requests").select("record_id").eq("status", "Approved").execute()
        for c in (res_app_corr.data or []):
            if c.get("record_id"): approved_reversed_ids.add(str(c["record_id"]))
    except Exception:
        pass

    try:
        res_neg_sav = uow.client.table("individual_savings").select("id, remarks").eq("posting_date", hist_date_str).lt("deposit_amount", 0).execute()
        for r in (res_neg_sav.data or []):
            reversal_entry_ids.add(str(r["id"]))
            rem = str(r.get("remarks") or "")
            if "REVERSAL of " in rem:
                try:
                    target_id = rem.split("REVERSAL of ")[1].split(".")[0].split(" ")[0].strip()
                    if target_id: approved_reversed_ids.add(target_id)
                except Exception:
                    pass
    except Exception:
        pass

    try:
        res_neg_reps = uow.client.table("repayments").select("id, note").gte("date", f"{hist_date_str}T00:00:00").lte("date", f"{hist_date_str}T23:59:59").lt("amount_paid", 0).execute()
        for r in (res_neg_reps.data or []):
            reversal_entry_ids.add(str(r["id"]))
            note_text = str(r.get("note") or "")
            if "REVERSAL of " in note_text:
                try:
                    target_id = note_text.split("REVERSAL of ")[1].split(".")[0].split(" ")[0].strip()
                    if target_id: approved_reversed_ids.add(target_id)
                except Exception:
                    pass
    except Exception:
        pass

    clean_reps = []
    reversed_reps = []
    for r in reps_list:
        rid = str(r.get("id") or "")
        amt = float(r.get("amount_paid") or 0.0)
        note = str(r.get("note") or "")
        if rid in approved_reversed_ids or rid in reversal_entry_ids or amt < 0 or "REVERSAL of" in note or "CORRECTION:" in note:
            reversed_reps.append(r)
        else:
            clean_reps.append(r)

    clean_sav = []
    reversed_sav = []
    for s in sav_list:
        sid = str(s.get("id") or "")
        dep = float(s.get("deposit_amount") or 0.0)
        rem = str(s.get("remarks") or "")
        if sid in approved_reversed_ids or sid in reversal_entry_ids or dep <= 0 or "REVERSAL of" in rem or "CORRECTION:" in rem:
            reversed_sav.append(s)
        else:
            clean_sav.append(s)

    clean_gsav = []
    for g in gsav_list:
        gid = str(g.get("id") or "")
        dep = float(g.get("deposit_amount") or 0.0)
        rem = str(g.get("remarks") or "")
        if gid not in approved_reversed_ids and gid not in reversal_entry_ids and dep > 0 and "REVERSAL of" not in rem and "CORRECTION:" not in rem:
            clean_gsav.append(g)

    # Build client-level savings timestamp map to inherit real posting time for repayments
    client_sav_time_map: Dict[str, str] = {}
    for s in clean_sav:
        cid = str(s.get("client_id") or "")
        raw_created = s.get("created_at")
        c_time = str(raw_created)[11:16] if raw_created else ""
        if cid and c_time and c_time != "00:00" and cid not in client_sav_time_map:
            client_sav_time_map[cid] = c_time

    groups_agg = {}
    for r in clean_reps:
        c_dict = r.get("clients") or {} if isinstance(r.get("clients"), dict) else {}
        g_dict = c_dict.get("groups") or {} if isinstance(c_dict.get("groups"), dict) else {}
        g_name = g_dict.get("name") or all_groups_map.get(c_dict.get("group_id")) or "Ungrouped"
        amt = float(r.get("amount_paid") or 0.0)
        exp_amt = float(r.get("expected_amount") or 0.0)
        cid = str(r.get("client_id") or "")

        if g_name not in groups_agg:
            groups_agg[g_name] = {"tot_rep": 0.0, "mem_sav": 0.0, "grp_sav": 0.0, "paying": set(), "details": []}
        groups_agg[g_name]["tot_rep"] += amt
        if amt > 0 and cid: groups_agg[g_name]["paying"].add(cid)

        c_name = c_dict.get("name") or cid
        c_code = c_dict.get("client_code") or ""
        p_stat = str(r.get("payment_status") or ("PAID" if amt > 0 else "NOT_PAID")).upper()
        l_dict = r.get("loans") or {} if isinstance(r.get("loans"), dict) else {}
        p_dict = l_dict.get("loan_products") or {} if isinstance(l_dict.get("loan_products"), dict) else {}
        p_name = p_dict.get("name") or "Standard Loan"
        off_disp = hist_user_cache.get(r.get("officer_id"), current_user.username)
        raw_r_time = str(r.get("created_at") or "")[11:16]
        if not raw_r_time or raw_r_time == "00:00":
            t_str = client_sav_time_map.get(cid, "—")
        else:
            t_str = raw_r_time

        rep_note_val = str(r.get("note") or "")
        item_row = {
            "client_name": c_name, "client_code": c_code, "type": "Loan Repayment", "product": p_name,
            "expected_amount": exp_amt, "amount_paid": amt, "status": p_stat,
            "time": t_str, "officer": off_disp,
            "note": rep_note_val,
            "is_off_meeting_recovery": "off-meeting overdue recovery" in rep_note_val.lower(),
            "Client Name": c_name, "Client Code": c_code, "Type": "Loan Repayment", "Product": p_name,
            "Expected (₦)": exp_amt, "Amount Paid (₦)": amt, "Status": p_stat,
            "Time": t_str, "Officer": off_disp
        }
        groups_agg[g_name]["details"].append(item_row)

    for s in clean_sav:
        c_dict = s.get("clients") or {} if isinstance(s.get("clients"), dict) else {}
        g_dict = c_dict.get("groups") or {} if isinstance(c_dict.get("groups"), dict) else {}
        g_name = g_dict.get("name") or all_groups_map.get(c_dict.get("group_id")) or "Ungrouped"
        amt = float(s.get("deposit_amount") or 0.0)
        cid = str(s.get("client_id") or "")

        if g_name not in groups_agg:
            groups_agg[g_name] = {"tot_rep": 0.0, "mem_sav": 0.0, "grp_sav": 0.0, "paying": set(), "details": []}
        groups_agg[g_name]["mem_sav"] += amt
        if amt > 0 and cid: groups_agg[g_name]["paying"].add(cid)

        c_name = c_dict.get("name") or cid
        c_code = c_dict.get("client_code") or ""
        off_disp = hist_user_cache.get(s.get("officer_id"), current_user.username)
        raw_s_time = str(s.get("created_at") or "")[11:16]
        t_str = raw_s_time if raw_s_time and raw_s_time != "00:00" else "—"
        sav_rem_val = str(s.get("remarks") or s.get("reference") or "Individual Deposit")

        item_row = {
            "client_name": c_name, "client_code": c_code, "type": "Member Savings", "product": "Individual Savings",
            "expected_amount": 0.0, "amount_paid": amt, "status": "SAVINGS DEPOSIT",
            "time": t_str, "officer": off_disp,
            "remarks": sav_rem_val,
            "note": sav_rem_val,
            "is_off_meeting_recovery": "off-meeting overdue recovery" in sav_rem_val.lower(),
            "Client Name": c_name, "Client Code": c_code, "Type": "Member Savings", "Product": "Individual Savings",
            "Expected (₦)": 0.0, "Amount Paid (₦)": amt, "Status": "SAVINGS DEPOSIT",
            "Time": t_str, "Officer": off_disp
        }
        groups_agg[g_name]["details"].append(item_row)

    for g in clean_gsav:
        g_dict = g.get("groups") or {} if isinstance(g.get("groups"), dict) else {}
        g_name = g_dict.get("name") or all_groups_map.get(g.get("group_id")) or "Group Communal"
        amt = float(g.get("deposit_amount") or 0.0)

        if g_name not in groups_agg:
            groups_agg[g_name] = {"tot_rep": 0.0, "mem_sav": 0.0, "grp_sav": 0.0, "paying": set(), "details": []}
        groups_agg[g_name]["grp_sav"] += amt
        off_disp = hist_user_cache.get(g.get("officer_id"), current_user.username)
        t_str = str(g.get("created_at") or g.get("posting_date") or "")[11:16]
        gsav_rem_val = str(g.get("remarks") or "Group Communal Savings")

        item_row = {
            "client_name": f"{g_name} (Communal)", "client_code": "GROUP", "type": "Group Savings", "product": "Group Communal",
            "expected_amount": 0.0, "amount_paid": amt, "status": "GROUP SAVINGS",
            "time": t_str, "officer": off_disp,
            "remarks": gsav_rem_val,
            "note": gsav_rem_val,
            "is_off_meeting_recovery": "off-meeting overdue recovery" in gsav_rem_val.lower(),
            "Client Name": f"{g_name} (Communal)", "Client Code": "GROUP", "Type": "Group Savings", "Product": "Group Communal",
            "Expected (₦)": 0.0, "Amount Paid (₦)": amt, "Status": "GROUP SAVINGS",
            "Time": t_str, "Officer": off_disp
        }
        groups_agg[g_name]["details"].append(item_row)

    group_rows: List[GroupSummaryRow] = []
    for g_name, g_info in sorted(groups_agg.items(), key=lambda x: x[0]):
        tot_rep = g_info["tot_rep"]
        mem_sav = g_info["mem_sav"]
        grp_sav = g_info["grp_sav"]
        tot_sav = mem_sav + grp_sav
        tot_col = tot_rep + tot_sav

        if search_term:
            match_grp = (search_term in g_name.lower()) or any(
                search_term in str(m.get("client_name", "")).lower() or search_term in str(m.get("client_code", "")).lower()
                for m in g_info["details"]
            )
            if not match_grp: continue

        group_rows.append(GroupSummaryRow(
            group_name=g_name,
            total_repayment=tot_rep,
            member_savings=mem_sav,
            group_savings=grp_sav,
            total_savings=tot_sav,
            grand_total=tot_col,
            paying_members_count=len(g_info["paying"]),
            details=g_info["details"],
            items=g_info["details"]
        ))

    repayment_rows: List[RepaymentHistoryRow] = []
    for r in clean_reps:
        c_dict = r.get("clients") or {} if isinstance(r.get("clients"), dict) else {}
        g_dict = c_dict.get("groups") or {} if isinstance(c_dict.get("groups"), dict) else {}
        g_name_r = g_dict.get("name") or all_groups_map.get(c_dict.get("group_id")) or "Ungrouped"
        c_name = c_dict.get("name") or "Unknown"
        c_code = c_dict.get("client_code") or ""
        l_dict = r.get("loans") or {} if isinstance(r.get("loans"), dict) else {}
        p_dict = l_dict.get("loan_products") or {} if isinstance(l_dict.get("loan_products"), dict) else {}
        p_name = p_dict.get("name") or "Standard Loan"
        amt = float(r.get("amount_paid") or 0.0)
        exp_amt = float(r.get("expected_amount") or 0.0)
        p_stat = str(r.get("payment_status") or ("PAID" if amt > 0 else "NOT_PAID")).upper()
        ref_id = str(r.get("id") or "")
        off_disp = hist_user_cache.get(r.get("officer_id"), current_user.username)

        if search_term:
            if not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in g_name_r.lower() or search_term in ref_id.lower() or search_term in p_stat.lower() or search_term in off_disp.lower()):
                continue

        raw_r_time = str(r.get("created_at") or "")[11:16]
        cid_r = str(r.get("client_id") or "")
        if not raw_r_time or raw_r_time == "00:00":
            rep_time = client_sav_time_map.get(cid_r, "—")
        else:
            rep_time = raw_r_time

        repayment_rows.append(RepaymentHistoryRow(
            time=rep_time,
            officer=off_disp,
            client_id=cid_r or None,
            client_name=c_name,
            client_code=c_code,
            group_name=g_name_r,
            loan_id=str(r.get("loan_id") or "") or None,
            product=p_name,
            expected_amount=exp_amt,
            amount_paid=amt,
            status=p_stat,
            note=str(r.get("note") or "Loan"),
            ref_id=ref_id[:8]
        ))

    savings_rows: List[SavingsHistoryRow] = []
    for s in clean_sav:
        c_dict = s.get("clients") or {} if isinstance(s.get("clients"), dict) else {}
        g_dict = c_dict.get("groups") or {} if isinstance(c_dict.get("groups"), dict) else {}
        g_name_s = g_dict.get("name") or all_groups_map.get(c_dict.get("group_id")) or "Ungrouped"
        c_name = c_dict.get("name") or "Unknown"
        c_code = c_dict.get("client_code") or ""
        amt = float(s.get("deposit_amount") or 0.0)
        ref_id = str(s.get("id") or "")
        rem = str(s.get("remarks") or s.get("reference") or "Individual Deposit")
        off_disp = hist_user_cache.get(s.get("officer_id"), current_user.username)

        if search_term:
            if not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in g_name_s.lower() or search_term in ref_id.lower() or search_term in rem.lower() or search_term in off_disp.lower()):
                continue

        raw_s_time = str(s.get("created_at") or "")[11:16]
        sav_time = raw_s_time if raw_s_time and raw_s_time != "00:00" else "—"

        savings_rows.append(SavingsHistoryRow(
            time=sav_time,
            officer=off_disp,
            client_id=str(s.get("client_id") or "") or None,
            client_name=c_name,
            client_code=c_code,
            group_name=g_name_s,
            deposit_amount=amt,
            remarks=rem,
            ref_id=ref_id[:8]
        ))

    for g in clean_gsav:
        g_name = (g.get("groups") or {}).get("name") if isinstance(g.get("groups"), dict) else None
        if not g_name and g.get("group_id"):
            g_name = all_groups_map.get(g.get("group_id"))
        if not g_name:
            g_name = "Group Communal"
        c_name = f"{g_name} (Communal)"
        c_code = "GROUP"
        amt = float(g.get("deposit_amount") or 0.0)
        ref_id = str(g.get("id") or "")
        rem = str(g.get("remarks") or "Group Communal Savings")
        off_disp = hist_user_cache.get(g.get("officer_id"), current_user.username)

        if search_term:
            if not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in g_name.lower() or search_term in ref_id.lower() or search_term in rem.lower() or search_term in off_disp.lower()):
                continue

        raw_gs_time = str(g.get("created_at") or g.get("posting_date") or "")[11:16]
        savings_rows.append(SavingsHistoryRow(
            time=raw_gs_time if raw_gs_time and raw_gs_time != "00:00" else "—",
            officer=off_disp,
            client_id=None,
            client_name=c_name,
            client_code=c_code,
            group_name=g_name,
            deposit_amount=amt,
            remarks=rem,
            ref_id=ref_id[:8]
        ))

    reversed_rows: List[ReversedAuditRow] = []
    for rr in reversed_reps:
        c_dict = rr.get("clients") or {} if isinstance(rr.get("clients"), dict) else {}
        reversed_rows.append(ReversedAuditRow(
            type="Loan Repayment",
            client=f"{c_dict.get('name', 'Unknown')} ({c_dict.get('client_code', '')})",
            amount=abs(float(rr.get("amount_paid") or 0.0)),
            status="Reversed",
            ref_id=str(rr.get("id") or "")[:8],
            reason=str(rr.get("note") or "Reversed")
        ))
    for rs in reversed_sav:
        c_dict = rs.get("clients") or {} if isinstance(rs.get("clients"), dict) else {}
        reversed_rows.append(ReversedAuditRow(
            type="Savings Deposit",
            client=f"{c_dict.get('name', 'Unknown')} ({c_dict.get('client_code', '')})",
            amount=abs(float(rs.get("deposit_amount") or 0.0)),
            status="Reversed",
            ref_id=str(rs.get("id") or "")[:8],
            reason=str(rs.get("remarks") or "Reversed")
        ))

    eod_data = None
    eod_log = []
    try:
        q_eod = uow.client.table("co_cashbooks").select("*").eq("date", hist_date_str)
        if current_user.branch_id:
            q_eod = q_eod.eq("branch_id", current_user.branch_id)
        if not is_manager:
            officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id
            q_eod = q_eod.eq("officer_id", officer_id)
        elif officer and officer != "All Officers":
            t_uid = uow.loans._resolve_officer_id(officer)
            if t_uid: q_eod = q_eod.eq("officer_id", t_uid)

        res_eod = q_eod.execute()
        eod_entries = res_eod.data or []
        if eod_entries:
            eod_data = EodSummaryData(
                opening_cash=sum(float(r.get("opening_balance") or 0.0) for r in eod_entries),
                bank_deposit=sum(float(r.get("bank_deposit") or 0.0) for r in eod_entries),
                office_expenses=sum(float(r.get("office_expenses") or 0.0) for r in eod_entries),
                app_fee=sum(float(r.get("app_fee") or 0.0) for r in eod_entries),
                passbook=sum(float(r.get("passbook") or 0.0) for r in eod_entries),
                misc_fees=sum(float(r.get("misc_fees") or 0.0) for r in eod_entries),
                form_damage=sum(float(r.get("credit_form_damage") or 0.0) for r in eod_entries),
                bonus=sum(float(r.get("bonus") or 0.0) for r in eod_entries)
            )

        q_eod_hist = uow.client.table("co_cashbooks").select("*")
        if current_user.branch_id:
            q_eod_hist = q_eod_hist.eq("branch_id", current_user.branch_id)
        if not is_manager:
            officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id
            q_eod_hist = q_eod_hist.eq("officer_id", officer_id)
        elif officer and officer != "All Officers":
            t_uid = uow.loans._resolve_officer_id(officer)
            if t_uid: q_eod_hist = q_eod_hist.eq("officer_id", t_uid)

        res_eod_log = q_eod_hist.order("date", desc=True).limit(30).execute()
        for h in (res_eod_log.data or []):
            eod_log.append({
                "Date": h.get("date"),
                "Officer": hist_user_cache.get(h.get("officer_id"), current_user.username),
                "B/F Cash": float(h.get("opening_balance") or 0.0),
                "Bank Deposit": float(h.get("bank_deposit") or 0.0),
                "Expenses": float(h.get("office_expenses") or 0.0),
                "App Fee": float(h.get("app_fee") or 0.0),
                "Passbook": float(h.get("passbook") or 0.0),
                "Misc Fees": float(h.get("misc_fees") or 0.0),
                "Form Damage": float(h.get("credit_form_damage") or 0.0),
                "Bonus": float(h.get("bonus") or 0.0),
                "Closing Cash": float(h.get("closing_balance") or 0.0)
            })
    except Exception:
        pass

    # Itemized Client Fees Audit for selected date (all 5 Single-Collection fees + loan fees)
    fee_rows: List[FeeHistoryRow] = []
    tot_fees_amt = 0.0
    try:
        q_fees = uow.client.table("fees").select(
            "id, posting_date, client_id, officer_id, fee_type, amount, remarks, reference, created_at, clients(name, client_code)"
        ).eq("posting_date", hist_date_str)
        if not is_manager:
            officer_id_f = uow.loans._resolve_officer_id(current_user.username) or current_user.id
            q_fees = q_fees.eq("officer_id", officer_id_f)
        else:
            if current_user.role in ["AM", "Area Manager"]:
                assigned_bids_f = getattr(current_user, "assigned_branch_ids", [current_user.branch_id])
                if assigned_bids_f:
                    q_fees = q_fees.in_("branch_id", assigned_bids_f)
            elif current_user.branch_id:
                q_fees = q_fees.eq("branch_id", current_user.branch_id)
            if officer and officer != "All Officers":
                t_uid_f = uow.loans._resolve_officer_id(officer)
                if t_uid_f:
                    q_fees = q_fees.eq("officer_id", t_uid_f)

        fees_res = q_fees.order("created_at", desc=True).limit(500).execute()
        missing_fcids = {
            str(f.get("client_id"))
            for f in (fees_res.data or [])
            if f.get("client_id") and not f.get("clients")
        }
        fee_client_lookup = {}
        if missing_fcids:
            try:
                fc_res = uow.client.table("clients").select("client_id, name, client_code").in_("client_id", list(missing_fcids)).execute()
                fee_client_lookup = {str(c.get("client_id")): c for c in (fc_res.data or []) if c.get("client_id")}
            except Exception:
                pass

        fee_label_map = {
            "PROCESSING_FEE": "Credit Form / App Fee",
            "CREDIT_FORM": "Credit Form",
            "APP_FEE": "App Fee",
            "PASSBOOK": "Pass Book",
            "MISC_FEE": "Misc Fee (Misc Savings)",
            "CREDIT_FORM_DAMAGE": "Credit Form Damage",
            "BONUS": "Bonus",
        }
        import re as _re
        for f in (fees_res.data or []):
            c_obj = f.get("clients") if isinstance(f.get("clients"), dict) else fee_client_lookup.get(str(f.get("client_id") or ""), {})
            c_nm = str((c_obj or {}).get("name") or "Client")
            c_cd = (c_obj or {}).get("client_code")
            f_type = str(f.get("fee_type") or "FEE").upper()
            f_lbl = fee_label_map.get(f_type, f_type.replace("_", " ").title())
            f_amt = float(f.get("amount") or 0.0)
            col_off = hist_user_cache.get(f.get("officer_id"), current_user.username)
            rem_str = str(f.get("remarks") or "")
            mgr_off = None
            if f_type == "MISC_FEE":
                m_cust = _re.search(r"Custody:\s*([^|\)]+)", rem_str)
                if m_cust:
                    mgr_off = m_cust.group(1).strip()
            ref_str = str(f.get("reference") or f.get("id") or "")
            if search_term:
                hay = f"{c_nm} {c_cd or ''} {f_type} {f_lbl} {col_off} {rem_str} {ref_str}".lower()
                if search_term not in hay:
                    continue
            tot_fees_amt += f_amt
            fee_rows.append(FeeHistoryRow(
                id=str(f.get("id")) if f.get("id") else None,
                posting_date=str(f.get("posting_date") or hist_date_str),
                client_id=str(f.get("client_id")) if f.get("client_id") else None,
                client_name=c_nm,
                client_code=c_cd,
                fee_type=f_type,
                fee_label=f_lbl,
                amount=f_amt,
                collecting_officer=col_off,
                managing_officer=mgr_off,
                remarks=rem_str,
                reference=ref_str,
            ))
    except Exception:
        pass

    tot_reps_amt = sum(float(r.get("amount_paid") or 0.0) for r in clean_reps)
    tot_sav_amt = sum(float(s.get("deposit_amount") or 0.0) for s in clean_sav) + sum(float(g.get("deposit_amount") or 0.0) for g in clean_gsav)
    paid_cnt = sum(1 for r in clean_reps if float(r.get("amount_paid") or 0.0) > 0)
    not_paid_cnt = sum(1 for r in clean_reps if float(r.get("amount_paid") or 0.0) == 0)

    return CollectionsHistoryResponse(
        date=hist_date_str,
        total_repayments=tot_reps_amt,
        paid_repayments_count=paid_cnt,
        not_paid_repayments_count=not_paid_cnt,
        total_savings=tot_sav_amt,
        savings_deposits_count=len(clean_sav) + len(clean_gsav),
        total_fees=tot_fees_amt,
        grand_total_cash=tot_reps_amt + tot_sav_amt,
        groups=group_rows,
        repayments=repayment_rows,
        savings=savings_rows,
        fees=fee_rows,
        reversed_records=reversed_rows,
        eod_summary=eod_data,
        eod_log=eod_log,
        available_officers=available_officers
    )


@router.get("/reversal-options", response_model=ReversalCandidatesResponse)
def get_reversal_options(
    category: str = Query("Loan Repayments", description="'Loan Repayments', 'Savings Deposits', or 'Savings Withdrawals'"),
    date_str: Optional[str] = Query(None, alias="date"),
    all_recent: bool = Query(False),
    search: Optional[str] = Query(None),
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns transactions available to flag for reversal (Loan Repayments, Savings Deposits, Savings Withdrawals).
    """
    target_date = _resolve_target_date(uow, current_user.branch_id, date_str)

    corr_date_str = target_date.isoformat()
    officer_id = uow.loans._resolve_officer_id(current_user.username) or current_user.id
    is_manager = current_user.role in ["BM", "Branch Manager", "AM", "Area Manager", "Director", "Admin", "Super Admin"]
    search_term = (search or "").strip().lower()

    blocked_ids = set()
    try:
        res_reqs = uow.client.table("correction_requests").select("record_id").in_("status", ["Pending", "Processing", "Approved"]).execute()
        for r in (res_reqs.data or []):
            if r.get("record_id"): blocked_ids.add(str(r["record_id"]))
    except Exception:
        pass

    items = []
    if category == "Loan Repayments":
        q = uow.client.table("repayments").select("id, client_id, amount_paid, expected_amount, date, note, payment_status, clients(name, client_code)")
        if not is_manager:
            q = q.eq("officer_id", officer_id)
        elif current_user.branch_id:
            q = q.eq("branch_id", current_user.branch_id)
        if not all_recent:
            q = q.gte("date", f"{corr_date_str} 00:00:00").lte("date", f"{corr_date_str} 23:59:59")
        else:
            fourteen_days_ago = (target_date - timedelta(days=14)).isoformat()
            q = q.gte("date", f"{fourteen_days_ago} 00:00:00")

        records = q.order("date", desc=True).limit(500).execute().data or []
        for r in records:
            tx_id = str(r.get("id") or "")
            amt = float(r.get("amount_paid") or 0.0)
            note = str(r.get("note") or "")
            p_st = str(r.get("payment_status") or "").upper()
            note_up = note.upper()
            if (
                tx_id in blocked_ids
                or amt <= 0
                or "REVERSAL OF" in note_up
                or "CORRECTION:" in note_up
                or "LOAN_OFFSET" in note_up
                or "LOAN_OFFSET" in p_st
                or "LOAN OFFSET" in note_up
                or "SAVINGS OFFSET" in note_up
            ):
                continue

            c_dict = r.get("clients") or {} if isinstance(r.get("clients"), dict) else {}
            c_name = c_dict.get("name") or str(r.get("client_id") or "Unknown")
            c_code = c_dict.get("client_code") or "NO-CODE"
            tx_date = str(r.get("date", ""))[:10]

            if search_term and not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in tx_id.lower()):
                continue

            short_n = _short_name_mobile(c_name)
            amt_str = f"₦{amt:,.2f}" if (amt % 1 != 0) else f"₦{amt:,.0f}"
            label = f"{amt_str} | {c_code} | {short_n} (#{tx_id[:6]})"

            items.append(ReversalCandidateItem(
                ref_id=tx_id,
                client_name=c_name,
                client_code=c_code,
                amount=amt,
                date=tx_date,
                category="Loan Repayment",
                note=note or "Daily Collection",
                label=label
            ))
    elif category in ("Savings Withdrawals", "Savings Withdrawal"):
        fourteen_days_ago = (target_date - timedelta(days=14)).isoformat()
        reversed_refs = set()
        w_tables = [
            ("individual_savings", "id, client_id, officer_id, branch_id, withdrawal_amount, posting_date, reference, remarks, clients(name, client_code)", "Individual Withdrawal"),
            ("group_savings", "id, group_id, officer_id, branch_id, withdrawal_amount, posting_date, reference, remarks, groups(name)", "Group Withdrawal"),
            ("internal_savings", "id, officer_id, branch_id, withdrawal_amount, posting_date, reference, remarks", "Misc Withdrawal"),
            ("laps_savings", "id, client_id, officer_id, branch_id, withdrawal_amount, posting_date, reference, remarks", "LAPS Withdrawal"),
        ]
        all_rows_by_tbl = []
        candidate_w_ids: List[str] = []
        client_name_cache: Dict[str, dict] = {}
        try:
            q_cl = uow.client.table("clients").select("client_id, client_code, name")
            if current_user.branch_id:
                q_cl = q_cl.eq("branch_id", current_user.branch_id)
            c_rows = q_cl.execute().data or []
            for cr in c_rows:
                if cr.get("client_id"):
                    client_name_cache[str(cr["client_id"])] = cr
        except Exception:
            pass

        for tbl_name, sel_cols, cat_lbl in w_tables:
            try:
                q = uow.client.table(tbl_name).select(sel_cols).neq("withdrawal_amount", 0)
                if not is_manager:
                    q = q.eq("officer_id", officer_id)
                elif current_user.branch_id:
                    q = q.eq("branch_id", current_user.branch_id)
                if not all_recent:
                    q = q.eq("posting_date", corr_date_str)
                else:
                    q = q.gte("posting_date", fourteen_days_ago)
                rows = q.order("posting_date", desc=True).limit(200).execute().data or []
                for rw in rows:
                    ref_s = str(rw.get("reference") or "")
                    w_val = float(rw.get("withdrawal_amount") or 0.0)
                    rw_id = str(rw.get("id") or "")
                    if w_val < 0 or ref_s.startswith("REV-"):
                        if ref_s.startswith("REV-"):
                            reversed_refs.add(ref_s[4:])
                        reversed_refs.add(rw_id)
                    elif rw_id:
                        candidate_w_ids.append(rw_id)
                all_rows_by_tbl.append((tbl_name, cat_lbl, rows))
            except Exception:
                continue

        # Exclude compound withdrawals (LoanOffsetFromSavings, FeeOffsetFromSavings, SavingsTransferred, LapsTransferred, LapsRestoredToSavings)
        # that must never be reversed as a single cash vault inflow.
        compound_event_agg_ids = set()
        if candidate_w_ids:
            for idx_c in range(0, len(candidate_w_ids), 100):
                chunk = candidate_w_ids[idx_c:idx_c+100]
                try:
                    ev_res = uow.client.table("event_store").select("aggregate_id, event_type").in_("aggregate_id", chunk).execute()
                    for evr in (ev_res.data or []):
                        if evr.get("event_type") in (
                            "LoanOffsetFromSavings",
                            "FeeOffsetFromSavings",
                            "LoanOffset",
                            "FeeOffset",
                            "SavingsTransferred",
                            "LapsTransferred",
                            "LapsRestoredToSavings",
                        ):
                            compound_event_agg_ids.add(str(evr.get("aggregate_id")))
                except Exception:
                    pass

        compound_wr_refs = set()
        candidate_refs = []
        for _, _, rows in all_rows_by_tbl:
            for rw in rows:
                rf = str(rw.get("reference") or "").strip()
                if rf and not rf.startswith("REV-"):
                    candidate_refs.append(rf)
        if candidate_refs:
            compound_wr_ops = {
                "Loan Offset",
                "Asset Downpayment",
                "Loan Repayment / Asset Debt Offset",
                "Loan Repayment / Asset Debt Offset (Member Debt)",
                "Fee Payment",
                "Fee Payment from Savings",
                "Fee Payment from Group Savings",
                "Savings Transfer",
                "Transfer to Another Savings",
                "Another Member or Group Savings",
                "LAPS Transfer",
                "LAPS Reserve",
                "LAPS Reserve (Group Closed)",
                "Return to Savings",
                "Return to Client Savings",
                "LAPS Return to Customer Savings",
            }
            for idx_r in range(0, len(candidate_refs), 100):
                r_chunk = candidate_refs[idx_r:idx_r+100]
                try:
                    wr_res = uow.client.table("withdrawal_requests").select("reference, operation_type").in_("reference", r_chunk).execute()
                    for wrow in (wr_res.data or []):
                        if str(wrow.get("operation_type") or "").strip() in compound_wr_ops and wrow.get("reference"):
                            compound_wr_refs.add(str(wrow["reference"]))
                except Exception:
                    pass

        compound_markers = (
            "Auto-deducted Upfront Fees",
            "Loan Offset",
            "Loan offset",
            "Fee offset",
            "[LOAN OFFSET]",
            "[FEE PAYMENT]",
            "[SAVINGS TRANSFER]",
            "[LAPS TRANSFER]",
            "Transfer to LAPS",
            "LAPS transfer",
            "Transfer to Group",
            "Transfer to Individual",
            "Transferred from",
            "Restored from LAPS",
        )

        for tbl_name, cat_lbl, rows in all_rows_by_tbl:
            for s in rows:
                tx_id = str(s.get("id") or "")
                amt = float(s.get("withdrawal_amount") or 0.0)
                rem = str(s.get("remarks") or "")
                ref_s = str(s.get("reference") or "")
                is_compound = (
                    tx_id in compound_event_agg_ids
                    or (ref_s and ref_s in compound_wr_refs)
                    or ref_s.startswith("LOAN-OFFSET-")
                    or ref_s.startswith("FEE-OFFSET-")
                    or ref_s.startswith("SAV-XFER-")
                    or ref_s.startswith("LAPS-XFER-")
                    or ref_s.startswith("LAPS-RET-")
                    or any(m in rem for m in compound_markers)
                )
                if (
                    tx_id in blocked_ids
                    or tx_id in reversed_refs
                    or (ref_s and ref_s in reversed_refs)
                    or amt <= 0
                    or "REVERSAL of" in rem
                    or "CORRECTION:" in rem
                    or is_compound
                ):
                    continue
                if tbl_name == "group_savings":
                    g_dict = s.get("groups") or {} if isinstance(s.get("groups"), dict) else {}
                    c_name = f"{g_dict.get('name') or 'Group'} (Group)"
                    c_code = "GROUP"
                elif tbl_name == "internal_savings":
                    c_name = "Branch Misc Reserve"
                    c_code = "MISC"
                else:
                    c_dict = s.get("clients") or {} if isinstance(s.get("clients"), dict) else {}
                    cid = str(s.get("client_id") or "")
                    cached = client_name_cache.get(cid, {})
                    c_name = c_dict.get("name") or cached.get("name") or (f"Member {cid[:8]}" if cid else "Unknown")
                    c_code = c_dict.get("client_code") or cached.get("client_code") or "NO-CODE"

                tx_date = str(s.get("posting_date", ""))[:10]
                if search_term and not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in tx_id.lower() or search_term in ref_s.lower()):
                    continue

                short_n = _short_name_mobile(c_name)
                amt_str = f"₦{amt:,.2f}" if (amt % 1 != 0) else f"₦{amt:,.0f}"
                label = f"{amt_str} | {c_code} | {short_n} (#{tx_id[:6]})"

                items.append(ReversalCandidateItem(
                    ref_id=tx_id,
                    client_name=c_name,
                    client_code=c_code,
                    amount=amt,
                    date=tx_date,
                    category=cat_lbl,
                    note=rem or cat_lbl,
                    label=label
                ))
    else:
        fourteen_days_ago = (target_date - timedelta(days=14)).isoformat()
        d_tables = [
            ("individual_savings", "id, client_id, deposit_amount, posting_date, reference, remarks, clients(name, client_code)", "SavingsDeposit"),
            ("group_savings", "id, group_id, deposit_amount, posting_date, reference, remarks, groups(name)", "GroupSavings"),
            ("internal_savings", "id, client_id, deposit_amount, posting_date, reference, remarks", "MiscSavings"),
        ]
        for tbl_name, sel_cols, cat_code in d_tables:
            try:
                q = uow.client.table(tbl_name).select(sel_cols)
                if not is_manager:
                    q = q.eq("officer_id", officer_id)
                elif current_user.branch_id:
                    q = q.eq("branch_id", current_user.branch_id)
                if not all_recent:
                    q = q.eq("posting_date", corr_date_str)
                else:
                    q = q.gte("posting_date", fourteen_days_ago)

                records = q.order("posting_date", desc=True).limit(300).execute().data or []
                reversed_dep_refs = set()
                for rw in records:
                    ref_s = str(rw.get("reference") or "")
                    dep_v = float(rw.get("deposit_amount") or 0.0)
                    if dep_v < 0 or ref_s.startswith("REV-"):
                        if ref_s.startswith("REV-"):
                            reversed_dep_refs.add(ref_s[4:])
                        reversed_dep_refs.add(str(rw.get("id") or ""))

                for s in records:
                    tx_id = str(s.get("id") or "")
                    amt = float(s.get("deposit_amount") or 0.0)
                    rem = str(s.get("remarks") or "")
                    ref_s = str(s.get("reference") or "")
                    if (
                        tx_id in blocked_ids
                        or tx_id in reversed_dep_refs
                        or (ref_s and ref_s in reversed_dep_refs)
                        or amt <= 0
                        or "REVERSAL of" in rem
                        or "CORRECTION:" in rem
                    ):
                        continue

                    if tbl_name == "group_savings":
                        g_dict = s.get("groups") or {} if isinstance(s.get("groups"), dict) else {}
                        c_name = f"{g_dict.get('name') or 'Group'} (Group)"
                        c_code = "GROUP"
                    elif tbl_name == "internal_savings":
                        c_name = "Branch Misc Savings"
                        c_code = "MISC"
                    else:
                        c_dict = s.get("clients") or {} if isinstance(s.get("clients"), dict) else {}
                        c_name = c_dict.get("name") or str(s.get("client_id") or "Unknown")
                        c_code = c_dict.get("client_code") or "NO-CODE"
                    tx_date = str(s.get("posting_date", ""))[:10]

                    if search_term and not (search_term in c_name.lower() or search_term in c_code.lower() or search_term in tx_id.lower()):
                        continue

                    short_n = _short_name_mobile(c_name)
                    amt_str = f"₦{amt:,.2f}" if (amt % 1 != 0) else f"₦{amt:,.0f}"
                    label = f"{amt_str} | {c_code} | {short_n} (#{tx_id[:6]})"

                    items.append(ReversalCandidateItem(
                        ref_id=tx_id,
                        client_name=c_name,
                        client_code=c_code,
                        amount=amt,
                        date=tx_date,
                        category=cat_code,
                        note=rem or ("Group Deposit" if tbl_name == "group_savings" else ("Misc Deposit" if tbl_name == "internal_savings" else "Member Deposit")),
                        label=label
                    ))
            except Exception:
                continue

    return ReversalCandidatesResponse(category=category, items=items)


@router.get("/reversal-requests", response_model=SubmittedReversalsResponse)
def get_submitted_reversals(
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Returns history of submitted reversal requests matching app.py L7229-7258.
    """
    try:
        res = uow.client.table("correction_requests").select("*").eq("requested_by", current_user.id).order("created_at", desc=True).limit(20).execute()
        reqs = res.data or []
        if not reqs and current_user.username:
            res2 = uow.client.table("correction_requests").select("*").eq("requested_by", current_user.username).order("created_at", desc=True).limit(20).execute()
            reqs = res2.data or []
    except Exception:
        reqs = []

    items = []
    for r in reqs:
        items.append(SubmittedReversalItem(
            request_id=str(r.get("request_id") or r.get("id") or ""),
            date=str(r.get("created_at", ""))[:16].replace("T", " "),
            record_type=str(r.get("record_type") or "Repayment"),
            record_ref=str(r.get("record_id") or "")[:8],
            reason=str(r.get("reason") or ""),
            status=str(r.get("status") or "Pending"),
            approved_by=r.get("approved_by")
        ))

    return SubmittedReversalsResponse(requests=items)


@router.post("/reversal-request", response_model=ReversalRequestResponse)
def request_repayment_reversal(
    payload: ReversalRequestInput,
    current_user: CurrentUser = Depends(require_role(["CO", "Credit Officer", "Officer", "BM", "Branch Manager", "AM", "Area Manager", "Admin", "Super Admin"])),
    uow: SupabaseUnitOfWork = Depends(get_uow)
):
    """
    Submits a repayment reversal request for BM approval under Four-Eyes rule BR-ERR-001 (app.py L7204-7223).
    """
    rec_type = payload.record_type or "Repayment"
    req_id = CorrectionService.request_correction(
        uow=uow,
        record_id=payload.record_id,
        record_type=rec_type,
        reason=payload.reason,
        requested_by=current_user.id or current_user.username,
        branch_id=current_user.branch_id
    )

    msg_label = "Savings withdrawal" if "withdrawal" in rec_type.lower() else ("Savings deposit" if "saving" in rec_type.lower() else "Repayment")
    return ReversalRequestResponse(
        success=True,
        request_id=req_id,
        status="Pending",
        message=f"{msg_label} reversal request submitted to Branch Manager for approval."
    )


