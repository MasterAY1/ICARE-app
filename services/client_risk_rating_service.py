"""
ClientRiskRatingService — Phase 8
Computes client risk ratings from collection performance data.
Ratings are computed, never manually entered.

Risk Rating Scale:
  95–100%  → [A+] Excellent — Eligible for upgrade
  85–94%   → [A] Good — Maintain current loan
  70–84%   → [B] Fair — Monitor closely
  50–69%   → [C] Risky — No loan increase
  Below 50% → [D] High Risk — Downgrade or decline

Inputs:
  - Collection performance (compliance %, paid/part/missed meetings)
  - Consecutive NOT_PAID records
  - Part-payment frequency
  - Loan completion history
  - Existing overdue balance
"""
from datetime import date, datetime
from typing import Dict, Any, Optional, List
from database.query_utils import fetch_all_paginated
from interfaces.unit_of_work import UnitOfWork


RATING_THRESHOLDS = [
    (95, "EXCELLENT", "A+", "Excellent — Eligible for upgrade"),
    (85, "GOOD", "A", "Good — Maintain current loan"),
    (70, "FAIR", "B", "Fair — Monitor closely"),
    (50, "RISKY", "C", "Risky — No loan increase"),
    (0,  "HIGH_RISK", "D", "High Risk — Downgrade or decline"),
]


class ClientRiskRatingService:

    @staticmethod
    def _derive_qualification_tier(
        historical_missed_count: int,
        past_defaulter_flags: int,
        current_overdue_amount: float,
        on_time_pct: float,
    ) -> Dict[str, Any]:
        """
        Canonical borrower credit-history underwriting rules (never erased after recovery):
          - Active overdue > 0 OR >= 5 missed installments OR >= 2 past Defaulter flags
              -> Grade D | NOT_QUALIFIED | 0.0x | Upgrade Blocked
          - 3-4 missed installments OR 1 past Defaulter flag
              -> Grade C | DOWNGRADE | 0.75x (-25%) | Upgrade Blocked
          - 1-2 recovered misses (and 0 past Defaulter flags)
              -> Grade B | REPEAT | 1.0x (Same Amount) | Upgrade Blocked
          - 0 missed installments & 0 past Defaulter flags (& >=95% on-time)
              -> Grade A+ | UPGRADE | 1.5x (+50%)
        """
        if current_overdue_amount > 0.01 or historical_missed_count >= 5 or past_defaulter_flags >= 2:
            return {
                "risk_grade": "D",
                "rating_score": "HIGH_RISK",
                "qualification_action": "NOT_QUALIFIED",
                "eligibility_multiplier": 0.0,
                "upgrade_blocked": True,
                "recommendation": "Not Qualified / Decline",
            }
        if historical_missed_count >= 3 or past_defaulter_flags == 1:
            return {
                "risk_grade": "C",
                "rating_score": "RISKY",
                "qualification_action": "DOWNGRADE",
                "eligibility_multiplier": 0.75,
                "upgrade_blocked": True,
                "recommendation": "Downgrade (-25%)",
            }
        if historical_missed_count >= 1:
            return {
                "risk_grade": "B",
                "rating_score": "FAIR",
                "qualification_action": "REPEAT",
                "eligibility_multiplier": 1.0,
                "upgrade_blocked": True,
                "recommendation": "Repeat Same Amount (No Upgrade)",
            }
        if on_time_pct >= 95.0:
            return {
                "risk_grade": "A+",
                "rating_score": "EXCELLENT",
                "qualification_action": "UPGRADE",
                "eligibility_multiplier": 1.5,
                "upgrade_blocked": False,
                "recommendation": "Eligible for Upgrade (+50%)",
            }
        return {
            "risk_grade": "A",
            "rating_score": "GOOD",
            "qualification_action": "UPGRADE",
            "eligibility_multiplier": 1.25,
            "upgrade_blocked": False,
            "recommendation": "Good Standing (+25%)",
        }

    @classmethod
    def compute_permanent_credit_history(
        cls,
        uow: UnitOfWork,
        client_id: str,
        evaluation_date: Optional[date] = None,
        preloaded_loans: Optional[List[dict]] = None,
        preloaded_schedules: Optional[List[dict]] = None,
        preloaded_repayments: Optional[List[dict]] = None,
        preloaded_recoveries: Optional[List[dict]] = None,
        preloaded_status_history: Optional[List[dict]] = None,
    ) -> Dict[str, Any]:
        """
        Aggregates permanent borrower repayment discipline across ALL non-deleted loans
        (Active, Defaulter, Completed, Closed). Past misses and Defaulter flags remain
        permanently visible even after full overdue recovery and loan payoff.
        """
        from services.schedule_service import ScheduleService

        eval_date = evaluation_date or ScheduleService._get_wat_today()
        if isinstance(eval_date, datetime):
            eval_date = eval_date.date()

        # 1. Load all client loans (excluding deleted & rejected/cancelled)
        if preloaded_loans is not None:
            raw_loans = preloaded_loans
        else:
            raw_loans = []
            try:
                raw_loans = fetch_all_paginated(
                    uow.client.table("loans")
                    .select(
                        "loan_id, client_id, branch_id, active_credit, total_due, loan_repay, loan_amount, "
                        "status, is_deleted, start_date, created_at, extra_fields, "
                        "loan_products(name, repayment_cycle, installments)"
                    )
                    .eq("client_id", str(client_id))
                )
            except Exception:
                raw_loans = []

        valid_loans = [
            l for l in (raw_loans or [])
            if isinstance(l, dict)
            and not l.get("is_deleted")
            and str(l.get("status") or "").strip().lower() not in ("rejected", "cancelled")
        ]
        loan_ids = [str(l.get("loan_id") or l.get("id")) for l in valid_loans if (l.get("loan_id") or l.get("id"))]

        # 2. Load schedules across all loans
        sched_by_lid: Dict[str, List[dict]] = {}
        if preloaded_schedules is not None:
            for r in preloaded_schedules:
                if isinstance(r, dict):
                    lid = str(r.get("loan_id") or "")
                    sched_by_lid.setdefault(lid, []).append(r)
        elif loan_ids:
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                try:
                    sch_rows = fetch_all_paginated(
                        uow.client.table("loan_schedule")
                        .select("loan_id, installment_number, due_date, total_due, paid_amount, paid_date, status")
                        .in_("loan_id", chunk)
                        .order("installment_number")
                    )
                    for r in sch_rows:
                        if isinstance(r, dict) and r.get("loan_id"):
                            sched_by_lid.setdefault(str(r["loan_id"]), []).append(r)
                except Exception:
                    try:
                        sch_rows = fetch_all_paginated(
                            uow.client.table("loan_schedule")
                            .select("loan_id, installment_number, due_date, total_due, paid_amount, status")
                            .in_("loan_id", chunk)
                            .order("installment_number")
                        )
                        for r in sch_rows:
                            if isinstance(r, dict) and r.get("loan_id"):
                                sched_by_lid.setdefault(str(r["loan_id"]), []).append(r)
                    except Exception:
                        pass

        # 3. Load repayments across client's loans
        reps_by_lid: Dict[str, List[dict]] = {}
        if preloaded_repayments is not None:
            for r in preloaded_repayments:
                if isinstance(r, dict):
                    lid = str(r.get("loan_id") or "")
                    reps_by_lid.setdefault(lid, []).append(r)
        elif loan_ids:
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                try:
                    rep_rows = fetch_all_paginated(
                        uow.client.table("repayments")
                        .select("id, loan_id, date, amount_paid, payment_status, note")
                        .in_("loan_id", chunk)
                    )
                    for r in rep_rows:
                        if isinstance(r, dict) and r.get("loan_id"):
                            reps_by_lid.setdefault(str(r["loan_id"]), []).append(r)
                except Exception:
                    try:
                        rep_rows = fetch_all_paginated(
                            uow.client.table("repayments")
                            .select("id, loan_id, amount_paid")
                            .in_("loan_id", chunk)
                        )
                        for r in rep_rows:
                            if isinstance(r, dict) and r.get("loan_id"):
                                reps_by_lid.setdefault(str(r["loan_id"]), []).append(r)
                    except Exception:
                        pass

        # 4. Load permanent recovery records
        if preloaded_recoveries is not None:
            rec_rows = [r for r in preloaded_recoveries if isinstance(r, dict)]
        else:
            rec_rows = []
            try:
                rec_rows = [
                    r for r in fetch_all_paginated(
                        uow.client.table("loan_overdue_recovery_records")
                        .select("id, loan_id, recovery_date, recovered_amount, recovery_type")
                        .eq("client_id", str(client_id))
                    )
                    if isinstance(r, dict)
                ]
            except Exception:
                rec_rows = []

        rec_by_lid: Dict[str, List[dict]] = {}
        for r in rec_rows:
            rec_by_lid.setdefault(str(r.get("loan_id") or ""), []).append(r)

        # 5. Load client_status_history to count permanent Defaulter transitions
        past_defaulter_flags = 0
        defaulter_flagged_loans = set()
        status_history_rows = preloaded_status_history
        if status_history_rows is None and getattr(uow, "client", None):
            try:
                from services.client_status_service import ClientStatusService
                res_sh = (
                    uow.client.table("client_status_history")
                    .select("old_status_id, new_status_id, trigger_reference, reason, changed_at")
                    .eq("client_id", str(client_id))
                    .execute()
                )
                raw_sh = getattr(res_sh, "data", None)
                status_history_rows = raw_sh if isinstance(raw_sh, list) else []
                if status_history_rows:
                    ClientStatusService.get_all_statuses(uow)
                    for row in status_history_rows:
                        if not isinstance(row, dict):
                            continue
                        new_name = ""
                        if isinstance(row.get("new_status"), dict):
                            new_name = str(row["new_status"].get("name") or "")
                        elif row.get("new_status_name"):
                            new_name = str(row["new_status_name"])
                        elif row.get("new_status_id"):
                            new_name = ClientStatusService.resolve_status_name(uow, str(row["new_status_id"]))
                        if new_name.strip().lower() == "defaulter":
                            past_defaulter_flags += 1
                            if row.get("trigger_reference"):
                                defaulter_flagged_loans.add(str(row["trigger_reference"]))
            except Exception:
                status_history_rows = []
        elif isinstance(status_history_rows, list):
            for row in status_history_rows:
                if not isinstance(row, dict):
                    continue
                new_name = str(
                    row.get("new_status_name")
                    or (row.get("new_status") or {}).get("name")
                    or ""
                ).strip().lower()
                if new_name == "defaulter":
                    past_defaulter_flags += 1
                    if row.get("trigger_reference"):
                        defaulter_flagged_loans.add(str(row["trigger_reference"]))

        # Also count any loan row whose own status is Defaulter if not already in status history
        for l in valid_loans:
            lid = str(l.get("loan_id") or l.get("id") or "")
            if str(l.get("status") or "").strip().lower() == "defaulter" and lid not in defaulter_flagged_loans:
                past_defaulter_flags += 1
                defaulter_flagged_loans.add(lid)

        # 6. Compute permanent elapsed/on-time/missed statistics & live arrears
        elapsed_installments = 0
        on_time_installments = 0
        historical_missed_count = 0
        current_overdue_amount = 0.0
        current_missed_count = 0
        loans_completed = 0
        last_loan_amount = 0.0

        for l in valid_loans:
            lid = str(l.get("loan_id") or l.get("id") or "")
            l_stat = str(l.get("status") or "").strip().lower()
            l_amt = float(l.get("loan_amount") or 0.0)
            if l_stat in ("completed", "closed"):
                loans_completed += 1
            if l_stat != "pending" and l_amt > last_loan_amount:
                last_loan_amount = l_amt

            cycle = ScheduleService.resolve_loan_cycle(l)
            l_sched = sched_by_lid.get(lid, [])
            l_reps = reps_by_lid.get(lid, [])
            l_recs = rec_by_lid.get(lid, [])
            rep_sum = sum(float(r.get("amount_paid") or 0.0) for r in l_reps)

            # Live current overdue for open loans
            if l_stat in ("active", "disbursed", "approved", "defaulter"):
                bd = ScheduleService.get_loan_due_breakdown(
                    uow=uow,
                    loan_id=lid,
                    evaluation_date=eval_date,
                    client_id=client_id,
                    loan_data=l,
                    schedule_rows=l_sched if l_sched else None,
                    total_paid_sch=rep_sum,
                )
                current_overdue_amount += float(bd.get("overdue_arrears") or 0.0)
                current_missed_count += int(bd.get("missed_installments_count") or 0)

            # Track unique missed events per loan cleanly without double-counting recovery vs miss
            missed_markers = set()
            reversed_rep_notes = " ".join(
                str(r.get("note") or "") for r in l_reps if float(r.get("amount_paid") or 0.0) < 0
            )

            # (a) Schedule rows: late paid (paid_date > deadline) OR unpaid past deadline
            if l_sched:
                sch_paid_tot = sum(float(r.get("paid_amount") or 0.0) for r in l_sched)
                use_waterflow_fallback = (sch_paid_tot == 0.0 and rep_sum > 0.0)
                rem_cash = rep_sum if use_waterflow_fallback else 0.0
                for s_row in sorted(l_sched, key=lambda r: (r.get("installment_number") or 0, str(r.get("due_date") or ""))):
                    d_due = ScheduleService._parse_date(s_row.get("due_date"))
                    if not d_due:
                        continue
                    deadline = ScheduleService.overdue_deadline(d_due, cycle)
                    t_due = float(s_row.get("total_due") or 0.0)
                    if use_waterflow_fallback:
                        cov = min(rem_cash, t_due)
                        rem_cash = max(0.0, rem_cash - cov)
                        p_amt = cov
                    else:
                        p_amt = float(s_row.get("paid_amount") or 0.0)
                    d_paid = ScheduleService._parse_date(s_row.get("paid_date"))
                    row_stat = str(s_row.get("status") or "").strip().lower()

                    if eval_date > deadline:
                        elapsed_installments += 1
                        is_unpaid = p_amt < (t_due - 0.01) or row_stat in ("overdue", "partial")
                        is_late_paid = (d_paid is not None and d_paid > deadline)
                        if is_unpaid or is_late_paid:
                            missed_markers.add(d_due.isoformat())
                        else:
                            on_time_installments += 1
                    elif d_due <= eval_date <= deadline and p_amt >= (t_due - 0.01) and t_due > 0:
                        elapsed_installments += 1
                        on_time_installments += 1

            # (b) Explicit NOT_PAID / PART_PAID / OVERDUE marks on repayments table (not reversed)
            explicit_rep_miss_dates = set()
            for r_row in l_reps:
                r_id = str(r_row.get("id") or "")
                if r_id and r_id in reversed_rep_notes:
                    continue
                r_amt = float(r_row.get("amount_paid") or 0.0)
                if r_amt < 0:
                    continue
                p_stat = str(r_row.get("payment_status") or "").strip().upper()
                if p_stat in ("NOT_PAID", "PART_PAID", "PART_PAYMENT", "OVERDUE"):
                    r_dt = ScheduleService._parse_date(r_row.get("date"))
                    if r_dt:
                        explicit_rep_miss_dates.add(r_dt.isoformat())

            missed_markers.update(explicit_rep_miss_dates)

            # (c) Each recovery record implies at least one missed obligation even if paid_date was NULL
            miss_cnt_loan = max(len(missed_markers), len(l_recs))
            historical_missed_count += miss_cnt_loan
            if len(missed_markers) < miss_cnt_loan:
                # Backfill elapsed on-time adjustment when misses came purely from recovery history
                on_time_installments = max(0, on_time_installments - (miss_cnt_loan - len(missed_markers)))
                elapsed_installments = max(elapsed_installments, miss_cnt_loan)

        historical_recovered_count = len(rec_rows)
        historical_recovered_amount = round(sum(float(r.get("recovered_amount") or 0.0) for r in rec_rows), 2)
        if elapsed_installments > 0:
            clean_on_time = max(0, elapsed_installments - historical_missed_count)
            on_time_pct = round(min(100.0, (clean_on_time / elapsed_installments) * 100.0), 1)
        else:
            on_time_pct = 0.0 if historical_missed_count > 0 else 100.0

        tier = cls._derive_qualification_tier(
            historical_missed_count=historical_missed_count,
            past_defaulter_flags=past_defaulter_flags,
            current_overdue_amount=round(current_overdue_amount, 2),
            on_time_pct=on_time_pct,
        )
        max_recommended_amount = round(last_loan_amount * tier["eligibility_multiplier"], -3) if last_loan_amount > 0 else 0.0

        return {
            "client_id": str(client_id),
            "total_loans_evaluated": len(valid_loans),
            "loans_completed": loans_completed,
            "last_loan_amount": round(last_loan_amount, 2),
            "elapsed_installments": elapsed_installments,
            "on_time_installments": max(0, elapsed_installments - historical_missed_count) if elapsed_installments > 0 else 0,
            "on_time_pct": on_time_pct,
            "historical_missed_count": historical_missed_count,
            "historical_recovered_count": historical_recovered_count,
            "historical_recovered_amount": historical_recovered_amount,
            "past_defaulter_flags": past_defaulter_flags,
            "current_overdue_amount": round(current_overdue_amount, 2),
            "current_missed_count": current_missed_count,
            "risk_grade": tier["risk_grade"],
            "rating_score": tier["rating_score"],
            "qualification_action": tier["qualification_action"],
            "eligibility_multiplier": tier["eligibility_multiplier"],
            "upgrade_blocked": tier["upgrade_blocked"],
            "recommendation": tier["recommendation"],
            "max_recommended_amount": max_recommended_amount,
        }

    @staticmethod
    def compute_risk_rating(
        uow: UnitOfWork,
        client_id: str,
        loan_id: str,
        evaluation_date: Optional[date] = None
    ) -> Dict[str, Any]:
        """
        Compute a client's risk rating for a given loan using:
          1. Collection Performance & elapsed loan_schedule compliance %
          2. Consecutive missed meetings
          3. Part-payment frequency
          4. Loan completion history
          5. Current overdue arrears
        """

        # 0. Fetch target loan metadata once and resolve evaluation date
        loan_data: Dict[str, Any] = {}
        try:
            res_l = (
                uow.client.table("loans")
                .select(
                    "loan_id, client_id, branch_id, active_credit, total_due, loan_amount, loan_repay, status, start_date, extra_fields, loan_products(name, repayment_cycle, installments)"
                )
                .eq("loan_id", loan_id)
                .execute()
            )
            if isinstance(getattr(res_l, "data", None), list) and res_l.data:
                loan_data = res_l.data[0]
        except Exception:
            loan_data = {}

        eval_date = evaluation_date
        if eval_date is None:
            branch_id = loan_data.get("branch_id") if isinstance(loan_data, dict) else None
            if branch_id:
                try:
                    from services.business_date_service import BusinessDateService
                    eval_date = BusinessDateService.get_business_date(uow, branch_id)
                except Exception:
                    eval_date = date.today()
            else:
                eval_date = date.today()
        elif isinstance(eval_date, datetime):
            eval_date = eval_date.date()
        eval_date_str = eval_date.isoformat()

        # 1. Collection Performance Metrics + explicit recorded meeting dates
        compliance = uow.collection_performance.get_client_compliance_history(
            client_id=client_id,
            loan_id=loan_id
        )
        compliance_pct = compliance.get("compliance_pct", 0.0)
        paid_meetings = compliance.get("paid_count", 0)
        part_payments = compliance.get("part_payment_count", 0)
        missed_meetings = compliance.get("not_paid_count", 0)
        consecutive_missed = compliance.get("consecutive_missed", 0)
        total_expected = compliance.get("total_expected", 0.0)
        total_paid = compliance.get("total_paid", 0.0)

        explicit_cp_dates = set()
        try:
            cp_repo = getattr(uow, "collection_performance", None)
            if cp_repo and hasattr(cp_repo, "find_by_client"):
                cp_recs = cp_repo.find_by_client(client_id=client_id, loan_id=loan_id)
                if isinstance(cp_recs, list):
                    for r in cp_recs:
                        if isinstance(r, dict) and r.get("meeting_date"):
                            explicit_cp_dates.add(str(r["meeting_date"]).split("T")[0][:10])
        except Exception:
            pass

        # Fetch loan schedule rows & lifetime repayments for authoritative schedule reconciliation
        schedule_rows = []
        try:
            res_sch = (
                uow.client.table("loan_schedule")
                .select("loan_id, installment_number, due_date, total_due, paid_amount, status")
                .eq("loan_id", loan_id)
                .order("installment_number")
                .execute()
            )
            if isinstance(getattr(res_sch, "data", None), list):
                schedule_rows = res_sch.data
        except Exception:
            schedule_rows = []

        rep_paid = 0.0
        try:
            rep_res = uow.client.table("repayments").select("amount_paid").eq("loan_id", loan_id).execute()
            if isinstance(getattr(rep_res, "data", None), list):
                rep_paid = sum(float(r.get("amount_paid") or 0.0) for r in rep_res.data)
        except Exception:
            rep_paid = 0.0

        if schedule_rows:
            sch_paid = sum(float(r.get("paid_amount") or 0.0) for r in schedule_rows)
            authoritative_paid = max(sch_paid, rep_paid)
            sorted_rows = sorted(
                schedule_rows,
                key=lambda r: (r.get("installment_number") or 0, str(r.get("due_date") or "")),
            )
            remaining_cash = authoritative_paid
            eval_count = 0
            s_paid_meetings = 0
            s_part_payments = 0
            s_missed_meetings = 0
            s_streak = 0
            s_total_expected = 0.0
            s_total_paid = 0.0

            for row in sorted_rows:
                due_dt_str = str(row.get("due_date") or "").split("T")[0][:10]
                if not due_dt_str:
                    continue
                row_due = float(row.get("total_due") or 0.0)
                covered = min(remaining_cash, row_due)
                remaining_cash = max(0.0, remaining_cash - covered)

                is_evaluated = (due_dt_str < eval_date_str) or (
                    due_dt_str == eval_date_str and (covered > 0.01 or due_dt_str in explicit_cp_dates)
                )
                if not is_evaluated:
                    continue

                eval_count += 1
                s_total_expected += row_due
                s_total_paid += covered
                if row_due > 0 and covered >= (row_due - 0.01):
                    s_paid_meetings += 1
                    s_streak = 0
                elif covered > 0.01:
                    s_part_payments += 1
                    s_streak = 0
                else:
                    s_missed_meetings += 1
                    s_streak += 1

            if eval_count > 0:
                paid_meetings = s_paid_meetings
                part_payments = s_part_payments
                missed_meetings = s_missed_meetings
                consecutive_missed = s_streak
                total_expected = round(s_total_expected, 2)
                total_paid = round(s_total_paid, 2)
                compliance_pct = (s_total_paid / s_total_expected * 100.0) if s_total_expected > 0 else 0.0

        # 2. Loan Completion History — count of completed loans for this client
        loans_completed = 0
        try:
            res = uow.client.table("loans").select("loan_id") \
                .eq("client_id", client_id) \
                .in_("status", ["Completed", "Closed"]) \
                .execute()
            loans_completed = len(res.data) if res.data else 0
        except Exception:
            pass

        # 3. Current Overdue Arrears (from ScheduleService waterflow breakdown, never active_credit balance)
        overdue_balance = 0.0
        try:
            if loan_data:
                from services.schedule_service import ScheduleService
                due_info = ScheduleService.get_loan_due_breakdown(
                    uow,
                    loan_id,
                    eval_date,
                    client_id=client_id,
                    loan_data=loan_data,
                    schedule_rows=schedule_rows if schedule_rows else None,
                    total_paid_sch=rep_paid,
                )
                overdue_balance = float(due_info.get("overdue_arrears") or 0.0)
        except Exception:
            overdue_balance = 0.0

        # 4. Apply Penalty Adjustments to compliance_pct
        adjusted_score = compliance_pct

        # Penalty for consecutive misses (each consecutive miss reduces score by 5 points)
        if consecutive_missed > 0:
            adjusted_score = max(0, adjusted_score - (consecutive_missed * 5))

        # Bonus for loan completion history (each completed loan adds 1 point, max 5)
        completion_bonus = min(loans_completed, 5)
        adjusted_score = min(100, adjusted_score + completion_bonus)

        # 5. Determine Rating
        rating_score = "HIGH_RISK"
        rating_token = "D"
        rating_label = "High Risk — Downgrade or decline"
        for threshold, score, token, label in RATING_THRESHOLDS:
            if adjusted_score >= threshold:
                rating_score = score
                rating_token = token
                rating_label = label
                break

        # 5b. Reconcile Permanent Credit & Overdue History (recovered misses & past Defaulter flags remain visible)
        credit_history = ClientRiskRatingService.compute_permanent_credit_history(
            uow=uow,
            client_id=client_id,
            evaluation_date=eval_date,
        )
        # Apply ceiling from permanent borrower discipline so recovered multi-time defaulters
        # cannot receive false A+ / Upgrade recommendations.
        tier_rank = {"EXCELLENT": 4, "GOOD": 3, "FAIR": 2, "RISKY": 1, "HIGH_RISK": 0}
        hist_score = credit_history.get("rating_score", rating_score)
        if tier_rank.get(hist_score, 4) < tier_rank.get(rating_score, 0):
            rating_score = hist_score
            for _th, sc, tk, lbl in RATING_THRESHOLDS:
                if sc == rating_score:
                    rating_token = tk
                    rating_label = lbl
                    break

        # 6. Upgrade Eligibility (must pass BOTH current loan check AND permanent history check)
        eligible_for_upgrade = (
            rating_score == "EXCELLENT"
            and consecutive_missed == 0
            and overdue_balance <= 0.01
            and not credit_history.get("upgrade_blocked", False)
        )

        # 7. Recommended Maximum Next Loan
        recommended_max_loan = ClientRiskRatingService._recommend_max_loan(
            uow, client_id, loan_id, rating_score, loans_completed
        )
        if credit_history.get("upgrade_blocked") and credit_history.get("last_loan_amount", 0.0) > 0:
            cap_amt = credit_history.get("max_recommended_amount", 0.0)
            recommended_max_loan = min(recommended_max_loan, cap_amt) if cap_amt > 0 else 0.0

        return {
            "client_id": client_id,
            "loan_id": loan_id,
            "compliance_pct": round(compliance_pct, 2),
            "adjusted_score": round(adjusted_score, 2),
            "paid_meetings": paid_meetings,
            "part_payment_meetings": part_payments,
            "missed_meetings": missed_meetings,
            "consecutive_missed": consecutive_missed,
            "total_expected": total_expected,
            "total_paid": total_paid,
            "loans_completed": loans_completed,
            "overdue_balance": overdue_balance,
            "rating_score": rating_score,
            "rating_tier": rating_token,
            "rating_emoji": rating_token,
            "rating_label": rating_label,
            "eligible_for_upgrade": eligible_for_upgrade,
            "recommended_max_loan": recommended_max_loan,
            "qualification_action": credit_history.get("qualification_action", "UPGRADE"),
            "eligibility_multiplier": credit_history.get("eligibility_multiplier", 1.5),
            "historical_missed_count": credit_history.get("historical_missed_count", missed_meetings),
            "historical_recovered_count": credit_history.get("historical_recovered_count", 0),
            "past_defaulter_flags": credit_history.get("past_defaulter_flags", 0),
            "on_time_pct": credit_history.get("on_time_pct", round(compliance_pct, 1)),
            "recommendation": credit_history.get("recommendation", rating_label),
            "credit_history": credit_history,
        }

    @staticmethod
    def _recommend_max_loan(
        uow: UnitOfWork,
        client_id: str,
        loan_id: str,
        rating_score: str,
        loans_completed: int
    ) -> float:
        """
        Calculate recommended maximum next loan amount based on:
          - Current loan amount
          - Risk rating
          - Loan completion count
        """
        current_amount = 0.0
        try:
            res = uow.client.table("loans").select("loan_amount") \
                .eq("loan_id", loan_id).execute()
            if res.data:
                current_amount = float(res.data[0].get("loan_amount") or 0.0)
        except Exception:
            pass

        multipliers = {
            "EXCELLENT": 1.5,   # 50% increase
            "GOOD": 1.25,       # 25% increase
            "FAIR": 1.0,        # Same amount
            "RISKY": 0.75,      # 25% decrease
            "HIGH_RISK": 0.0    # No loan
        }
        multiplier = multipliers.get(rating_score, 1.0)

        # Additional boost for repeat borrowers (max 10% extra for 3+ completed loans)
        if loans_completed >= 3 and rating_score in ("EXCELLENT", "GOOD"):
            multiplier += 0.10

        return round(current_amount * multiplier, -3)  # Round to nearest 1000

    @staticmethod
    def get_branch_risk_distribution(
        uow: UnitOfWork,
        branch_id: Any = None
    ) -> Dict[str, Any]:
        """
        Get risk rating distribution for all active loans in a branch, area, or enterprise.
        Returns count per rating category for director/BM dashboards.
        """
        distribution = {
            "EXCELLENT": 0,
            "GOOD": 0,
            "FAIR": 0,
            "RISKY": 0,
            "HIGH_RISK": 0,
            "total_clients": 0
        }

        try:
            q = uow.client.table("loans").select("loan_id, client_id, is_deleted")
            if isinstance(branch_id, (list, tuple, set)):
                bids = [str(b) for b in branch_id if b]
                if not bids:
                    return distribution
                q = q.in_("branch_id", bids)
            elif branch_id and str(branch_id).upper() not in ("ALL", "ALL BRANCHES"):
                q = q.eq("branch_id", str(branch_id))
            q = q.in_("status", ["Active", "ACTIVE", "Approved", "Disbursed", "Defaulter", "DEFAULTER"])
            raw_loans = fetch_all_paginated(q)

            active_loans = [l for l in raw_loans if isinstance(l, dict) and not l.get("is_deleted")]
            distribution["total_clients"] = len(active_loans)

            for loan in active_loans:
                try:
                    rating = ClientRiskRatingService.compute_risk_rating(
                        uow, loan["client_id"], loan["loan_id"]
                    )
                    score = rating.get("rating_score", "HIGH_RISK")
                    if score in distribution:
                        distribution[score] += 1
                except Exception:
                    distribution["HIGH_RISK"] += 1

        except Exception:
            pass

        return distribution
