"""
SupabaseAuditViewRepository — Phase 8.1
Provides read-only access to virtual audit ledgers across Fee, Treasury, Savings,
Loans, Collection Performance, and Cashbook sub-systems.
Supports strict parameter filtering (branch_id, officer_id, client_id, date_from, date_to).
"""
from typing import List, Dict, Any, Optional
from datetime import date
from database.repositories.base_repository import BaseRepository


class SupabaseAuditViewRepository(BaseRepository):
    """Read-only repository for Audit Center virtual ledgers."""

    def __init__(self, client):
        super().__init__(client)

    # -------------------------------------------------------------------------
    # 1. Fee Audit Ledgers (backed by public.fees via fee_type)
    # -------------------------------------------------------------------------
    def get_fee_ledger(
        self,
        fee_type: str,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        client_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 200
    ) -> List[Dict[str, Any]]:
        """
        Fetch authoritative fee audit records across event_store, financial_ledger_entries,
        and fees table with full branch, officer, client, and date filtering.
        """
        records: List[Dict[str, Any]] = []
        seen_keys = set()

        # 1. First, check public.fees table if records exist
        try:
            query = self.client.table("fees").select("*")
            if fee_type and fee_type != "ALL":
                if fee_type == "PROCESSING_FEE":
                    query = query.in_("fee_type", ["PROCESSING_FEE", "CREDIT_FORM", "APP_FEE", "APPLICATION_FEE"])
                else:
                    query = query.eq("fee_type", fee_type)
            if branch_id and branch_id != "All":
                if isinstance(branch_id, list):
                    valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                    if valid_bids:
                        query = query.in_("branch_id", valid_bids)
                else:
                    query = query.eq("branch_id", branch_id)
            if officer_id and officer_id != "All":
                query = query.eq("officer_id", officer_id)
            if client_id:
                query = query.eq("client_id", client_id)
            if date_from:
                query = query.gte("posting_date", date_from.isoformat() if isinstance(date_from, date) else str(date_from))
            if date_to:
                query = query.lte("posting_date", date_to.isoformat() if isinstance(date_to, date) else str(date_to))

            res = query.order("created_at", desc=True).limit(limit).execute()
            for r in (res.data or []):
                seen_keys.add(f"fees_{r.get('id')}")
                records.append(r)
        except Exception:
            pass

        # Branch & Officer resolution helpers
        branch_id_to_name = {}
        officer_id_to_names = {}
        try:
            res_b = self.client.table("branches").select("branch_id, name").execute()
            for b in (res_b.data or []):
                if b.get("branch_id") and b.get("name"):
                    branch_id_to_name[str(b["branch_id"])] = str(b["name"])
        except Exception:
            pass

        try:
            res_u = self.client.table("app_users").select("id, username, full_name").execute()
            for u in (res_u.data or []):
                u_id = str(u.get("id"))
                uname = str(u.get("username") or "")
                fname = str(u.get("full_name") or "")
                officer_id_to_names[u_id] = {uname.lower(), fname.lower(), u_id.lower()}
        except Exception:
            pass

        def matches_branch(ev_b, target_b):
            if not target_b or target_b in ["All", "All Branches", "All Assigned Branches"]:
                return True
            if isinstance(target_b, list):
                if not ev_b:
                    return True
                for tb in target_b:
                    if str(ev_b).lower() == str(tb).lower():
                        return True
                    if str(tb) in branch_id_to_name and branch_id_to_name[str(tb)].lower() == str(ev_b).lower():
                        return True
                    if str(ev_b) in branch_id_to_name and branch_id_to_name[str(ev_b)].lower() == str(tb).lower():
                        return True
                return False
            if not ev_b:
                return True
            if str(ev_b).lower() == str(target_b).lower():
                return True
            if str(target_b) in branch_id_to_name and branch_id_to_name[str(target_b)].lower() == str(ev_b).lower():
                return True
            if str(ev_b) in branch_id_to_name and branch_id_to_name[str(ev_b)].lower() == str(target_b).lower():
                return True
            return False

        def matches_officer(ev_off, target_off):
            if not target_off or target_off in ["All", "All Officers"]:
                return True
            if not ev_off:
                return True
            t_str = str(target_off).lower()
            e_str = str(ev_off).lower()
            if t_str == e_str:
                return True
            if str(target_off) in officer_id_to_names:
                if e_str in officer_id_to_names[str(target_off)]:
                    return True
            for uid, names in officer_id_to_names.items():
                if t_str in names and e_str in names:
                    return True
            return False

        # 2. Query event_store for FeeCharged and LoanDisbursed events
        try:
            q_ev = self.client.table("event_store").select("*").in_("event_type", ["FeeCharged", "LoanDisbursed"])
            res_ev = q_ev.limit(limit * 5).execute()
            for ev in (res_ev.data or []):
                ev_type = ev.get("event_type")
                payload = ev.get("payload") or {}
                
                ev_branch = payload.get("branch_id") or payload.get("branch")
                ev_officer = payload.get("officer_id") or payload.get("officer")
                ev_client = payload.get("client_id") or payload.get("client") or payload.get("client_name")
                if not ev_client:
                    narr_text = str(payload.get("narration") or "")
                    if " from " in narr_text:
                        ev_client = narr_text.split(" from ")[-1].strip()
                    elif " for client " in narr_text:
                        ev_client = narr_text.split(" for client ")[-1].strip()
                ev_date = str(payload.get("date") or str(ev.get("created_at") or "")[:10])[:10]
                ev_ref = payload.get("reference") or ev.get("event_id")[:8]
                
                # Filter by date range
                if date_from:
                    d_from_str = date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10]
                    if ev_date and ev_date < d_from_str:
                        continue
                if date_to:
                    d_to_str = date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10]
                    if ev_date and ev_date > d_to_str:
                        continue
                
                # Filter by branch if specified
                if not matches_branch(ev_branch, branch_id):
                    continue
                # Filter by officer if specified
                if not matches_officer(ev_officer, officer_id):
                    continue
                # Filter by client if specified
                if client_id and ev_client and ev_client != client_id:
                    continue

                fee_items = []
                if ev_type == "FeeCharged":
                    cls_val = payload.get("classification") or ""
                    narr = str(payload.get("narration") or "").upper()
                    
                    if cls_val in ["MARKUP_11", "MARKUP_20", "CONTINGENCY", "PASSBOOK", "CREDIT_FORM_DAMAGE", "BONUS"]:
                        f_t = cls_val
                    elif "11%" in narr or "MARKUP (11%)" in narr or "12W" in narr or "60D" in narr or "3M" in narr:
                        f_t = "MARKUP_11"
                    elif "20%" in narr or "MARKUP (20%)" in narr or "24W" in narr or "120D" in narr or "6M" in narr:
                        f_t = "MARKUP_20"
                    elif "CONTINGENCY" in narr:
                        f_t = "CONTINGENCY"
                    elif "PASSBOOK" in narr:
                        f_t = "PASSBOOK"
                    elif "DAMAGE" in narr or "CFD" in narr:
                        f_t = "CREDIT_FORM_DAMAGE"
                    elif "BONUS" in narr:
                        f_t = "BONUS"
                    elif "MISC" in narr or "RISK PREMIUM" in narr:
                        continue  # Excluded: Misc Savings belong in Savings Ledger (Tab 4) per BR-SAV-001
                    else:
                        f_t = "PROCESSING_FEE"  # Unified Processing / Credit Form / App Fee
                        
                    fee_items.append((f_t, float(payload.get("amount") or 0.0), payload.get("narration") or f"{f_t} transaction"))

                elif ev_type == "LoanDisbursed":
                    cont_fee = float(payload.get("contingency_fee") or 0.0)
                    if cont_fee > 0:
                        fee_items.append(("CONTINGENCY", cont_fee, f"Upfront Contingency fee for {ev_ref}"))
                    markup_fee = float(payload.get("markup_amount") or 0.0)
                    if markup_fee > 0:
                        p_type = str(payload.get("product_type") or "")
                        dur = payload.get("duration") or 12
                        m_t = "MARKUP_20" if ("24" in p_type or "20" in p_type or "120" in p_type or "6m" in p_type.lower() or dur == 24) else "MARKUP_11"
                        fee_items.append((m_t, markup_fee, f"Upfront Markup for {ev_ref}"))

                for f_t, f_amt, f_narr in fee_items:
                    if f_amt <= 0:
                        continue
                    # Match fee type filter
                    if fee_type and fee_type != "ALL":
                        if fee_type == "PROCESSING_FEE" and f_t not in ["PROCESSING_FEE", "CREDIT_FORM", "APP_FEE"]:
                            continue
                        elif fee_type != "PROCESSING_FEE" and f_t != fee_type:
                            continue

                    k = f"ev_{ev.get('event_id')}_{f_t}"
                    if k in seen_keys:
                        continue
                    seen_keys.add(k)

                    b_val = ev_branch
                    for b_uuid, b_nm in branch_id_to_name.items():
                        if b_nm.lower() == str(ev_branch).lower():
                            b_val = b_uuid
                            break

                    records.append({
                        "id": ev.get("event_id"),
                        "fee_type": f_t,
                        "amount": f_amt,
                        "branch_id": b_val,
                        "officer_id": ev_officer,
                        "client_id": ev_client,
                        "posting_date": ev_date,
                        "reference": ev_ref,
                        "remarks": f_narr,
                        "created_at": ev.get("created_at")
                    })
        except Exception:
            pass

        return records[:limit]

    # -------------------------------------------------------------------------
    # 2. Treasury Audit Ledgers (backed by public.treasury_transactions, event_store & cashbooks)
    # -------------------------------------------------------------------------
    def get_treasury_ledger(
        self,
        transaction_type: str,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 200
    ) -> List[Dict[str, Any]]:
        """
        Fetch authoritative treasury records across treasury_transactions operational table,
        event_store domain events, and cashbooks with full branch, officer, date range, and category filtering.
        """
        records: List[Dict[str, Any]] = []
        seen_keys = set()

        # 1. First, check public.treasury_transactions table
        try:
            query = self.client.table("treasury_transactions").select("*")
            if transaction_type and transaction_type != "ALL":
                if isinstance(transaction_type, list):
                    query = query.in_("transaction_type", transaction_type)
                else:
                    query = query.eq("transaction_type", transaction_type)
            if branch_id and branch_id != "All":
                if isinstance(branch_id, list):
                    valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                    if valid_bids:
                        query = query.in_("branch_id", valid_bids)
                else:
                    query = query.eq("branch_id", branch_id)
            if officer_id and officer_id != "All":
                query = query.eq("officer_id", officer_id)
            if date_from:
                query = query.gte("posting_date", date_from.isoformat() if isinstance(date_from, date) else str(date_from))
            if date_to:
                query = query.lte("posting_date", date_to.isoformat() if isinstance(date_to, date) else str(date_to))

            res = query.order("created_at", desc=True).limit(limit).execute()
            for r in (res.data or []):
                seen_keys.add(f"tr_{r.get('id')}")
                records.append(r)
        except Exception:
            pass

        # Branch & Officer resolution helpers
        branch_id_to_name = {}
        officer_id_to_names = {}
        try:
            res_b = self.client.table("branches").select("branch_id, name").execute()
            for b in (res_b.data or []):
                if b.get("branch_id") and b.get("name"):
                    branch_id_to_name[str(b["branch_id"])] = str(b["name"])
        except Exception:
            pass

        try:
            res_u = self.client.table("app_users").select("id, username, full_name").execute()
            for u in (res_u.data or []):
                u_id = str(u.get("id"))
                uname = str(u.get("username") or "")
                fname = str(u.get("full_name") or "")
                officer_id_to_names[u_id] = {uname.lower(), fname.lower(), u_id.lower()}
        except Exception:
            pass

        def matches_branch(ev_b, target_b):
            if not target_b or target_b in ["All", "All Branches", "All Assigned Branches"]:
                return True
            if isinstance(target_b, list):
                if not ev_b:
                    return True
                for tb in target_b:
                    if str(ev_b).lower() == str(tb).lower():
                        return True
                    if str(tb) in branch_id_to_name and branch_id_to_name[str(tb)].lower() == str(ev_b).lower():
                        return True
                    if str(ev_b) in branch_id_to_name and branch_id_to_name[str(ev_b)].lower() == str(tb).lower():
                        return True
                return False
            if not ev_b:
                return True
            if str(ev_b).lower() == str(target_b).lower():
                return True
            if str(target_b) in branch_id_to_name and branch_id_to_name[str(target_b)].lower() == str(ev_b).lower():
                return True
            if str(ev_b) in branch_id_to_name and branch_id_to_name[str(ev_b)].lower() == str(target_b).lower():
                return True
            return False

        def matches_officer(ev_off, target_off):
            if not target_off or target_off in ["All", "All Officers"]:
                return True
            if not ev_off:
                return True
            t_str = str(target_off).lower()
            e_str = str(ev_off).lower()
            if t_str == e_str:
                return True
            if str(target_off) in officer_id_to_names:
                if e_str in officer_id_to_names[str(target_off)]:
                    return True
            for uid, names in officer_id_to_names.items():
                if t_str in names and e_str in names:
                    return True
            return False

        # 2. Query event_store for Treasury Domain Events
        t_events = [
            "BankDeposited", "BankWithdrawn", "ExpenseRecorded", "SalaryPaid",
            "CashTransferred_HO_In", "CashTransferred_HO_Out", "AssetProgramFunded", "ProductFinanceFunded"
        ]
        try:
            q_ev = self.client.table("event_store").select("*").in_("event_type", t_events)
            res_ev = q_ev.limit(limit * 5).execute()
            for ev in (res_ev.data or []):
                ev_type = ev.get("event_type")
                payload = ev.get("payload") or {}
                
                ev_branch = payload.get("branch_id") or payload.get("branch")
                ev_officer = payload.get("officer_id") or payload.get("officer")
                ev_date = str(payload.get("date") or str(ev.get("created_at") or "")[:10])[:10]
                ev_ref = payload.get("reference") or ev.get("event_id")[:8]
                amt = float(payload.get("amount") or 0.0)
                
                if amt <= 0:
                    continue

                # Filter by date range
                if date_from:
                    d_from_str = date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10]
                    if ev_date and ev_date < d_from_str:
                        continue
                if date_to:
                    d_to_str = date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10]
                    if ev_date and ev_date > d_to_str:
                        continue
                
                # Filter by branch if specified
                if not matches_branch(ev_branch, branch_id):
                    continue
                # Filter by officer if specified
                if not matches_officer(ev_officer, officer_id):
                    continue

                # Determine transaction category
                tx_type = payload.get("transaction_type")
                if not tx_type:
                    if ev_type == "BankDeposited":
                        tx_type = "BANK_DEPOSIT"
                    elif ev_type == "BankWithdrawn":
                        tx_type = "BANK_WITHDRAWAL"
                    elif ev_type == "ExpenseRecorded":
                        tx_type = "OFFICE_EXPENSE"
                    elif ev_type == "SalaryPaid":
                        tx_type = "STAFF_SALARY"
                    elif ev_type == "CashTransferred_HO_In":
                        tx_type = "HO_TRANSFER_IN"
                    elif ev_type == "CashTransferred_HO_Out":
                        tx_type = "HO_TRANSFER_OUT"
                    elif ev_type == "AssetProgramFunded":
                        tx_type = "ASSET_PROGRAM"
                    elif ev_type == "ProductFinanceFunded":
                        tx_type = "PRODUCT_FINANCE"
                    else:
                        tx_type = "TREASURY"
                tx_type = str(tx_type).upper()

                # Filter by category
                if transaction_type and transaction_type != "ALL":
                    if isinstance(transaction_type, list):
                        if tx_type not in [t.upper() for t in transaction_type]:
                            continue
                    elif tx_type != transaction_type.upper():
                        continue

                k = f"tr_{ev.get('event_id')}"
                if k in seen_keys:
                    continue
                seen_keys.add(k)
                seen_keys.add(f"op_{ev_date}_{tx_type}_{amt}")

                b_val = ev_branch
                for b_uuid, b_nm in branch_id_to_name.items():
                    if b_nm.lower() == str(ev_branch).lower():
                        b_val = b_uuid
                        break

                records.append({
                    "id": ev.get("event_id"),
                    "transaction_type": tx_type,
                    "amount": amt,
                    "branch_id": b_val,
                    "officer_id": ev_officer,
                    "posting_date": ev_date,
                    "reference": ev_ref,
                    "narration": payload.get("narration") or payload.get("remarks") or f"{tx_type} transaction",
                    "created_at": ev.get("created_at")
                })
        except Exception:
            pass

        # 3. Query co_cashbooks for Cashbook-recorded Treasury entries (Bank Withdrawal, Expenses, Salary)
        try:
            q_co = self.client.table("co_cashbooks").select("*")
            if branch_id and branch_id != "All":
                q_co = q_co.eq("branch_id", branch_id)
            if officer_id and officer_id != "All":
                q_co = q_co.eq("officer_id", officer_id)
            if date_from:
                q_co = q_co.gte("date", date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10])
            if date_to:
                q_co = q_co.lte("date", date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10])
            for cb in (q_co.execute().data or []):
                d_str = str(cb.get("date"))[:10]
                cb_b = cb.get("branch_id")
                cb_o = cb.get("officer_id") or cb.get("officer")
                cb_id = cb.get("id")

                # Bank Withdrawal
                bw = float(cb.get("bank_withdrawal") or 0.0)
                if bw > 0 and (transaction_type in ["ALL", "BANK_WITHDRAWAL"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_BANK_WITHDRAWAL_{bw}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"cb_bw_{cb_id}",
                            "transaction_type": "BANK_WITHDRAWAL",
                            "amount": bw,
                            "branch_id": cb_b,
                            "officer_id": cb_o,
                            "posting_date": d_str,
                            "reference": f"BW-{d_str.replace('-', '')}",
                            "narration": f"Bank withdrawal for loan disbursements on {d_str}",
                            "created_at": cb.get("created_at") or f"{d_str}T12:00:00"
                        })

                # Expenses
                exp = float(cb.get("expenses") or 0.0)
                if exp > 0 and (transaction_type in ["ALL", "OFFICE_EXPENSE"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_OFFICE_EXPENSE_{exp}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"cb_exp_{cb_id}",
                            "transaction_type": "OFFICE_EXPENSE",
                            "amount": exp,
                            "branch_id": cb_b,
                            "officer_id": cb_o,
                            "posting_date": d_str,
                            "reference": f"EXP-{d_str.replace('-', '')}",
                            "narration": f"Office expenses recorded on {d_str}",
                            "created_at": cb.get("created_at") or f"{d_str}T12:00:00"
                        })

                # Salary
                sal = float(cb.get("salary") or 0.0)
                if sal > 0 and (transaction_type in ["ALL", "STAFF_SALARY"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_STAFF_SALARY_{sal}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"cb_sal_{cb_id}",
                            "transaction_type": "STAFF_SALARY",
                            "amount": sal,
                            "branch_id": cb_b,
                            "officer_id": cb_o,
                            "posting_date": d_str,
                            "reference": f"SAL-{d_str.replace('-', '')}",
                            "narration": f"Staff salary payment on {d_str}",
                            "created_at": cb.get("created_at") or f"{d_str}T12:00:00"
                        })
        except Exception:
            pass

        # 4. Query master_cashbook for Inter-Branch & Head Office Transfers
        try:
            q_mc = self.client.table("master_cashbook").select("*")
            if branch_id and branch_id != "All":
                q_mc = q_mc.eq("branch_id", branch_id)
            if date_from:
                q_mc = q_mc.gte("date", date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10])
            if date_to:
                q_mc = q_mc.lte("date", date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10])
            for mc in (q_mc.execute().data or []):
                d_str = str(mc.get("date"))[:10]
                mc_b = mc.get("branch_id")
                mc_id = mc.get("id")

                ho_in = float(mc.get("funds_received_ho") or 0.0)
                if ho_in > 0 and (transaction_type in ["ALL", "HO_TRANSFER_IN"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_HO_TRANSFER_IN_{ho_in}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"mc_hoi_{mc_id}",
                            "transaction_type": "HO_TRANSFER_IN",
                            "amount": ho_in,
                            "branch_id": mc_b,
                            "officer_id": None,
                            "posting_date": d_str,
                            "reference": f"HO-IN-{d_str.replace('-', '')}",
                            "narration": f"Funds received from Head Office on {d_str}",
                            "created_at": mc.get("created_at") or f"{d_str}T12:00:00"
                        })

                ho_out = float(mc.get("fund_transferred_ho") or 0.0)
                if ho_out > 0 and (transaction_type in ["ALL", "HO_TRANSFER_OUT"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_HO_TRANSFER_OUT_{ho_out}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"mc_hoo_{mc_id}",
                            "transaction_type": "HO_TRANSFER_OUT",
                            "amount": ho_out,
                            "branch_id": mc_b,
                            "officer_id": None,
                            "posting_date": d_str,
                            "reference": f"HO-OUT-{d_str.replace('-', '')}",
                            "narration": f"Funds transferred to Head Office on {d_str}",
                            "created_at": mc.get("created_at") or f"{d_str}T12:00:00"
                        })

                br_in = float(mc.get("funds_received_other_branch") or 0.0)
                if br_in > 0 and (transaction_type in ["ALL", "BRANCH_TRANSFER_IN"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_BRANCH_TRANSFER_IN_{br_in}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"mc_bri_{mc_id}",
                            "transaction_type": "BRANCH_TRANSFER_IN",
                            "amount": br_in,
                            "branch_id": mc_b,
                            "officer_id": None,
                            "posting_date": d_str,
                            "reference": f"BR-IN-{d_str.replace('-', '')}",
                            "narration": f"Funds received from other branch on {d_str}",
                            "created_at": mc.get("created_at") or f"{d_str}T12:00:00"
                        })

                br_out = float(mc.get("fund_transferred_other_branch") or 0.0)
                if br_out > 0 and (transaction_type in ["ALL", "BRANCH_TRANSFER_OUT"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_BRANCH_TRANSFER_OUT_{br_out}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"mc_bro_{mc_id}",
                            "transaction_type": "BRANCH_TRANSFER_OUT",
                            "amount": br_out,
                            "branch_id": mc_b,
                            "officer_id": None,
                            "posting_date": d_str,
                            "reference": f"BR-OUT-{d_str.replace('-', '')}",
                            "narration": f"Funds transferred to other branch on {d_str}",
                            "created_at": mc.get("created_at") or f"{d_str}T12:00:00"
                        })

                # Other Area Transfers
                other_area = float(mc.get("fund_to_other_area") or 0.0)
                if other_area > 0 and (transaction_type in ["ALL", "OTHER_AREA_TRANSFER"] if isinstance(transaction_type, str) else True):
                    k = f"op_{d_str}_OTHER_AREA_TRANSFER_{other_area}"
                    if k not in seen_keys:
                        seen_keys.add(k)
                        records.append({
                            "id": f"mc_oat_{mc_id}",
                            "transaction_type": "OTHER_AREA_TRANSFER",
                            "amount": other_area,
                            "branch_id": mc_b,
                            "officer_id": None,
                            "posting_date": d_str,
                            "reference": f"AREA-{d_str.replace('-', '')}",
                            "narration": f"Funds transferred to other operational area on {d_str}",
                            "created_at": mc.get("created_at") or f"{d_str}T12:00:00"
                        })
        except Exception:
            pass

        # 5. Query loans for Product Finance & Asset Program original principal disbursements
        if transaction_type in ["ALL", "PRODUCT_FINANCE", "ASSET_PROGRAM"] or (isinstance(transaction_type, list) and any(t in ["PRODUCT_FINANCE", "ASSET_PROGRAM"] for t in transaction_type)):
            try:
                prods_res = self.client.table("loan_products").select("product_id, name").execute()
                asset_prod_ids = set()
                for p in (prods_res.data or []):
                    if "asset" in str(p.get("name") or "").lower():
                        asset_prod_ids.add(str(p.get("product_id")))

                q_ln = self.client.table("loans").select("*").in_("status", ["Active", "Disbursed", "Completed", "Closed"])
                if branch_id and branch_id != "All":
                    q_ln = q_ln.eq("branch_id", branch_id)
                if officer_id and officer_id != "All":
                    q_ln = q_ln.eq("officer_id", officer_id)
                if date_from:
                    d_from_iso = date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10]
                    q_ln = q_ln.gte("disbursement_date", d_from_iso)
                if date_to:
                    d_to_iso = date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10]
                    q_ln = q_ln.lte("disbursement_date", d_to_iso)

                for ln in (q_ln.limit(limit * 2).execute().data or []):
                    # Exclude historical legacy onboarding loans
                    ef = ln.get("extra_fields") or {}
                    if isinstance(ef, str):
                        try:
                            import json
                            ef = json.loads(ef)
                        except Exception:
                            ef = {}
                    if ef.get("is_legacy") is True:
                        continue

                    l_id = str(ln.get("loan_id"))
                    p_id = str(ln.get("product_id"))
                    amt = float(ln.get("loan_amount") or 0.0)
                    if amt <= 0:
                        continue
                    d_str = str(ln.get("disbursement_date") or ln.get("created_at"))[:10]
                    ln_b = ln.get("branch_id")
                    ln_o = ln.get("officer_id") or ln.get("created_by")

                    is_asset = p_id in asset_prod_ids
                    t_type = "ASSET_PROGRAM" if is_asset else "PRODUCT_FINANCE"

                    if transaction_type and transaction_type != "ALL":
                        if isinstance(transaction_type, list):
                            if t_type not in [t.upper() for t in transaction_type]:
                                continue
                        elif t_type != transaction_type.upper():
                            continue

                    k = f"loan_{t_type}_{l_id}"
                    if k in seen_keys:
                        continue
                    seen_keys.add(k)

                    records.append({
                        "id": l_id,
                        "transaction_type": t_type,
                        "amount": amt,
                        "branch_id": ln_b,
                        "officer_id": ln_o,
                        "posting_date": d_str,
                        "reference": f"LN-{l_id[:8]}",
                        "narration": f"{'Asset Program' if is_asset else 'Product Finance'} loan principal disbursed (₦{amt:,.2f})",
                        "created_at": ln.get("created_at") or f"{d_str}T12:00:00"
                    })
            except Exception:
                pass

        records.sort(key=lambda x: str(x.get("posting_date") or x.get("created_at") or ""), reverse=True)
        return records[:limit]

    # -------------------------------------------------------------------------
    # 3. Operational Loan Audit Ledgers
    # -------------------------------------------------------------------------
    def get_loan_disbursements(
        self,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        product_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 200,
        include_legacy: bool = False
    ) -> List[Dict[str, Any]]:
        """Fetch disbursed/active/completed loan records (excluding legacy onboarding by default)."""
        query = self.client.table("loans").select("*").in_("status", ["Disbursed", "Active", "Completed", "Closed"])
        if branch_id and branch_id != "All":
            if isinstance(branch_id, list):
                valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                if valid_bids:
                    query = query.in_("branch_id", valid_bids)
            else:
                query = query.eq("branch_id", branch_id)
        if officer_id and officer_id != "All":
            query = query.eq("officer_id", officer_id)
        if product_id and product_id != "All":
            query = query.eq("product_id", product_id)
        if date_from:
            d_from_iso = date_from.isoformat() if isinstance(date_from, date) else str(date_from)[:10]
            query = query.gte("disbursement_date", d_from_iso)
        if date_to:
            d_to_iso = date_to.isoformat() if isinstance(date_to, date) else str(date_to)[:10]
            query = query.lte("disbursement_date", d_to_iso)

        query = query.order("disbursement_date", desc=True).limit(limit * 2)
        res = query.execute()
        raw_loans = res.data or []

        if not include_legacy:
            filtered = []
            for ln in raw_loans:
                ef = ln.get("extra_fields") or {}
                if isinstance(ef, str):
                    try:
                        import json
                        ef = json.loads(ef)
                    except Exception:
                        ef = {}
                if ef.get("is_legacy") is True:
                    continue
                filtered.append(ln)
            return filtered[:limit]
        return raw_loans[:limit]

    def get_loan_repayments(
        self,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        product_id: Optional[str] = None,
        client_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 200
    ) -> List[Dict[str, Any]]:
        """Fetch repayment records from public.repayments."""
        query = self.client.table("repayments").select("*")
        if branch_id and branch_id != "All":
            if isinstance(branch_id, list):
                valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                if valid_bids:
                    query = query.in_("branch_id", valid_bids)
            else:
                query = query.eq("branch_id", branch_id)
        if officer_id and officer_id != "All":
            query = query.eq("officer_id", officer_id)
        if client_id:
            query = query.eq("client_id", client_id)
        if product_id and product_id != "All":
            try:
                l_q = self.client.table("loans").select("loan_id").eq("product_id", product_id)
                if branch_id and branch_id != "All":
                    if isinstance(branch_id, list):
                        valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                        if valid_bids:
                            l_q = l_q.in_("branch_id", valid_bids)
                    else:
                        l_q = l_q.eq("branch_id", branch_id)
                l_res = l_q.execute()
                matching_loan_ids = [str(l["loan_id"]) for l in (l_res.data or []) if l.get("loan_id")]
                if not matching_loan_ids:
                    return []
                query = query.in_("loan_id", matching_loan_ids)
            except Exception:
                pass
        if date_from:
            query = query.gte("date", date_from.isoformat() if isinstance(date_from, date) else date_from)
        if date_to:
            query = query.lte("date", date_to.isoformat() if isinstance(date_to, date) else date_to)

        query = query.order("created_at", desc=True).limit(limit)
        res = query.execute()
        return res.data or []

    # -------------------------------------------------------------------------
    # 4. Savings Audit Ledgers
    # -------------------------------------------------------------------------
    def get_savings_ledger(
        self,
        savings_table: str,  # "ALL", "individual_savings", "group_savings", "internal_savings", "laps_savings"
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 500
    ) -> List[Dict[str, Any]]:
        """Fetch savings records from specified savings ledger table or all savings tables."""
        table_aliases = {
            "ALL": "ALL",
            "all": "ALL",
            "individual_savings": "individual_savings",
            "Individual Savings": "individual_savings",
            "group_savings": "group_savings",
            "Group Savings": "group_savings",
            "internal_savings": "internal_savings",
            "misc_savings": "internal_savings",
            "Misc Savings": "internal_savings",
            "laps_savings": "laps_savings",
            "Laps Savings": "laps_savings"
        }
        target_table = table_aliases.get(savings_table)
        if not target_table:
            raise ValueError(f"Invalid savings table: {savings_table}")

        tables_to_query = (
            [
                ("individual_savings", "Individual Savings"),
                ("group_savings", "Group Savings"),
                ("internal_savings", "Misc Savings"),
                ("laps_savings", "Laps Savings")
            ]
            if target_table == "ALL"
            else [
                (
                    target_table,
                    "Individual Savings" if target_table == "individual_savings"
                    else "Group Savings" if target_table == "group_savings"
                    else "Misc Savings" if target_table == "internal_savings"
                    else "Laps Savings"
                )
            ]
        )

        all_records = []
        d_from_iso = date_from.isoformat() if isinstance(date_from, date) else (str(date_from)[:10] if date_from else None)
        d_to_iso = date_to.isoformat() if isinstance(date_to, date) else (str(date_to)[:10] if date_to else None)

        for tbl, ledger_label in tables_to_query:
            try:
                query = self.client.table(tbl).select("*")
                if branch_id and branch_id != "All":
                    if isinstance(branch_id, list):
                        valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                        if valid_bids:
                            query = query.in_("branch_id", valid_bids)
                    else:
                        query = query.eq("branch_id", branch_id)
                if officer_id and officer_id != "All":
                    query = query.eq("officer_id", officer_id)
                if d_from_iso:
                    query = query.gte("posting_date", d_from_iso)
                if d_to_iso:
                    query = query.lte("posting_date", d_to_iso)

                query = query.order("posting_date", desc=True).limit(limit)
                res = query.execute()
                for row in (res.data or []):
                    row["_ledger_type"] = ledger_label
                    all_records.append(row)
            except Exception:
                pass

        all_records.sort(key=lambda x: str(x.get("posting_date") or x.get("created_at") or ""), reverse=True)
        return all_records[:limit]

    # -------------------------------------------------------------------------
    # 5. Collection Performance Audit Ledgers
    # -------------------------------------------------------------------------
    def get_collection_performance(
        self,
        branch_id: Optional[str] = None,
        officer_id: Optional[str] = None,
        client_id: Optional[str] = None,
        date_from: Optional[date] = None,
        date_to: Optional[date] = None,
        limit: int = 500
    ) -> List[Dict[str, Any]]:
        """
        Fetch collection performance records comparing expected collections against actual payments.
        Queries public.collection_performance, falling back to public.repayments if table is empty.
        """
        d_from_iso = date_from.isoformat() if isinstance(date_from, date) else (str(date_from)[:10] if date_from else None)
        d_to_iso = date_to.isoformat() if isinstance(date_to, date) else (str(date_to)[:10] if date_to else None)

        branch_officer_ids = []
        if branch_id and branch_id not in ["All", "All Branches", "All Assigned Branches"]:
            try:
                q_off = self.client.table("app_users").select("id")
                if isinstance(branch_id, list):
                    valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                    if valid_bids:
                        q_off = q_off.in_("branch_id", valid_bids)
                    else:
                        q_off = None
                else:
                    q_off = q_off.eq("branch_id", branch_id)
                if q_off:
                    res_off = q_off.execute()
                    branch_officer_ids = [str(u["id"]) for u in (res_off.data or []) if u.get("id")]
            except Exception:
                pass

        cp_records: List[Dict[str, Any]] = []
        fallback_bid = branch_id[0] if isinstance(branch_id, list) and branch_id else (branch_id if isinstance(branch_id, str) else None)

        # 1. First, attempt query on public.collection_performance
        try:
            query_cp = self.client.table("collection_performance").select("*")
            if officer_id and officer_id not in ["All", "All Officers"]:
                query_cp = query_cp.eq("officer_id", officer_id)
            elif branch_officer_ids:
                query_cp = query_cp.in_("officer_id", branch_officer_ids)

            if client_id:
                query_cp = query_cp.eq("client_id", client_id)
            if d_from_iso:
                query_cp = query_cp.gte("meeting_date", d_from_iso)
            if d_to_iso:
                query_cp = query_cp.lte("meeting_date", d_to_iso)

            res_cp = query_cp.order("meeting_date", desc=True).limit(limit).execute()
            for r in (res_cp.data or []):
                if branch_id and not r.get("branch_id"):
                    r["branch_id"] = fallback_bid
                cp_records.append(r)
        except Exception:
            cp_records = []

        # 2. If collection_performance yielded no records, query repayments as authoritative fallback
        if not cp_records:
            try:
                query_rep = self.client.table("repayments").select("*")
                if branch_id and branch_id not in ["All", "All Branches", "All Assigned Branches"]:
                    if isinstance(branch_id, list):
                        valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                        if valid_bids:
                            query_rep = query_rep.in_("branch_id", valid_bids)
                    else:
                        query_rep = query_rep.eq("branch_id", branch_id)
                if officer_id and officer_id not in ["All", "All Officers"]:
                    query_rep = query_rep.eq("officer_id", officer_id)
                elif branch_officer_ids:
                    query_rep = query_rep.in_("officer_id", branch_officer_ids)

                if client_id:
                    query_rep = query_rep.eq("client_id", client_id)
                if d_from_iso:
                    query_rep = query_rep.gte("date", d_from_iso)
                if d_to_iso:
                    query_rep = query_rep.lte("date", f"{d_to_iso}T23:59:59")

                res_rep = query_rep.order("date", desc=True).limit(limit).execute()
                for r in (res_rep.data or []):
                    paid = float(r.get("amount_paid") or 0.0)
                    expected = float(r.get("expected_amount") or 0.0)

                    status = r.get("payment_status")
                    if not status or status.upper() not in ["PAID", "PART_PAYMENT", "NOT_PAID"]:
                        if expected > 0:
                            ratio = (paid / expected) * 100.0
                            status = "PAID" if ratio >= 99.0 else ("PART_PAYMENT" if paid > 0 else "NOT_PAID")
                        else:
                            status = "PAID" if paid > 0 else "NOT_PAID"

                    m_date = str(r.get("date") or r.get("created_at") or "")[:10]
                    cp_records.append({
                        "id": r.get("id"),
                        "client_id": r.get("client_id"),
                        "loan_id": r.get("loan_id"),
                        "officer_id": r.get("officer_id"),
                        "branch_id": r.get("branch_id") or fallback_bid,
                        "meeting_date": m_date,
                        "date": m_date,
                        "expected_amount": expected,
                        "amount_paid": paid,
                        "collected_amount": paid,
                        "status": status,
                        "remarks": r.get("note") or r.get("transaction_type") or "Meeting repayment",
                        "created_at": r.get("created_at")
                    })
            except Exception:
                pass

        self._append_elapsed_schedule_misses(
            cp_records=cp_records,
            branch_id=branch_id,
            officer_id=officer_id,
            client_id=client_id,
            d_from_iso=d_from_iso,
            d_to_iso=d_to_iso,
        )

        cp_records.sort(key=lambda x: str(x.get("meeting_date") or x.get("date") or x.get("created_at") or ""), reverse=True)
        return cp_records[:limit]

    def _append_elapsed_schedule_misses(
        self,
        cp_records: List[Dict[str, Any]],
        branch_id: Optional[Any] = None,
        officer_id: Optional[str] = None,
        client_id: Optional[str] = None,
        d_from_iso: Optional[str] = None,
        d_to_iso: Optional[str] = None,
    ) -> None:
        """
        Merges unlogged overdue/missed loan_schedule installments into collection performance
        read results so Audit Center matches Portfolio, Risk Rating, and Overdue Monitor
        even before or between automated sweeps. Never modifies DB or includes future dates.
        """
        try:
            from services.business_date_service import BusinessDateService
            from services.schedule_service import ScheduleService

            eval_date = BusinessDateService.get_nigeria_today()
            eval_iso = eval_date.isoformat()
            upper_iso = min(d_to_iso, eval_iso) if d_to_iso else eval_iso

            statuses = list(ScheduleService.OPEN_LOAN_STATUSES) + ["Completed", "COMPLETED", "Closed", "CLOSED"]
            q_loans = (
                self.client.table("loans")
                .select(
                    "loan_id, client_id, branch_id, officer_id, status, is_deleted, "
                    "extra_fields, loan_products(name, repayment_cycle)"
                )
                .in_("status", statuses)
            )
            if branch_id and branch_id not in ["All", "All Branches", "All Assigned Branches"]:
                if isinstance(branch_id, list):
                    valid_bids = [b for b in branch_id if b and b not in ["All", "All Branches", "All Assigned Branches"]]
                    if valid_bids:
                        q_loans = q_loans.in_("branch_id", valid_bids)
                else:
                    q_loans = q_loans.eq("branch_id", branch_id)
            if officer_id and officer_id not in ["All", "All Officers"]:
                q_loans = q_loans.eq("officer_id", officer_id)
            if client_id:
                q_loans = q_loans.eq("client_id", client_id)

            res_loans = q_loans.execute()
            raw_loans = getattr(res_loans, "data", None)
            if not isinstance(raw_loans, list) or not raw_loans:
                return

            loans_by_id: Dict[str, Dict[str, Any]] = {}
            for l in raw_loans:
                if not isinstance(l, dict) or l.get("is_deleted"):
                    continue
                lid = str(l.get("loan_id") or "")
                if lid:
                    loans_by_id[lid] = l
            if not loans_by_id:
                return

            seen_keys = {
                (str(r.get("loan_id") or ""), str(r.get("meeting_date") or r.get("date") or "")[:10])
                for r in cp_records
                if isinstance(r, dict) and r.get("loan_id")
            }

            loan_ids = list(loans_by_id.keys())
            for i in range(0, len(loan_ids), 100):
                chunk = loan_ids[i:i + 100]
                q_sch = (
                    self.client.table("loan_schedule")
                    .select("id, loan_id, due_date, total_due, paid_amount, status")
                    .in_("loan_id", chunk)
                    .lte("due_date", upper_iso)
                )
                if d_from_iso:
                    q_sch = q_sch.gte("due_date", d_from_iso)
                res_sch = q_sch.execute()
                for s in (getattr(res_sch, "data", None) or []):
                    if not isinstance(s, dict):
                        continue
                    s_lid = str(s.get("loan_id") or "")
                    d_due = ScheduleService._parse_date(s.get("due_date"))
                    if not s_lid or not d_due:
                        continue
                    d_iso = d_due.isoformat()
                    if d_from_iso and d_iso < d_from_iso:
                        continue
                    if d_iso > upper_iso:
                        continue
                    if (s_lid, d_iso) in seen_keys:
                        continue

                    l_meta = loans_by_id.get(s_lid)
                    if not l_meta:
                        continue
                    cycle = ScheduleService.resolve_loan_cycle(l_meta)
                    if not ScheduleService.is_installment_overdue(d_due, eval_date, cycle):
                        continue

                    total_due = float(s.get("total_due") or 0.0)
                    paid_amt = float(s.get("paid_amount") or 0.0)
                    if total_due <= 0.0 or paid_amt >= (total_due - 0.01):
                        continue

                    seen_keys.add((s_lid, d_iso))
                    status = "PART_PAYMENT" if paid_amt > 0.01 else "NOT_PAID"
                    cp_records.append({
                        "id": f"sched-{s.get('id') or f'{s_lid}-{d_iso}'}",
                        "client_id": l_meta.get("client_id"),
                        "loan_id": s_lid,
                        "officer_id": l_meta.get("officer_id"),
                        "branch_id": l_meta.get("branch_id"),
                        "meeting_date": d_iso,
                        "date": d_iso,
                        "expected_amount": round(total_due, 2),
                        "amount_paid": round(paid_amt, 2),
                        "collected_amount": round(paid_amt, 2),
                        "status": status,
                        "remarks": "Missed scheduled installment",
                        "created_at": None,
                    })
        except Exception:
            pass


    # -------------------------------------------------------------------------
    # Read-only mutation safeguards
    # -------------------------------------------------------------------------
    def create(self, entity: Any) -> Any:
        raise NotImplementedError("Audit views are strictly read-only.")

    def update(self, entity: Any) -> Any:
        raise NotImplementedError("Audit views are strictly read-only.")

    def delete(self, id: str) -> bool:
        raise NotImplementedError("Audit views are strictly read-only.")
