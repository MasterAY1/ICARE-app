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
from typing import Dict, Any, Optional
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

        # 6. Upgrade Eligibility
        eligible_for_upgrade = (
            rating_score == "EXCELLENT"
            and consecutive_missed == 0
            and overdue_balance <= 0.01
        )

        # 7. Recommended Maximum Next Loan
        recommended_max_loan = ClientRiskRatingService._recommend_max_loan(
            uow, client_id, loan_id, rating_score, loans_completed
        )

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
            "recommended_max_loan": recommended_max_loan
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
            q = uow.client.table("loans").select("loan_id, client_id")
            if isinstance(branch_id, (list, tuple, set)):
                bids = [str(b) for b in branch_id if b]
                if not bids:
                    return distribution
                q = q.in_("branch_id", bids)
            elif branch_id and str(branch_id).upper() not in ("ALL", "ALL BRANCHES"):
                q = q.eq("branch_id", str(branch_id))
            res = q.in_("status", ["Active", "Approved"]).execute()

            active_loans = res.data or []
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
