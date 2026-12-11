from typing import List, Optional
from datetime import datetime
from domain.entities.repayment import Repayment
from domain.queries import RepaymentFilter
from mappers.base_mappers import RepaymentMapper
from interfaces.repayment_repository import RepaymentRepository
from database.repositories.base_repository import BaseRepository
from core.exceptions import RepositoryError
from services.reference_cache_service import ReferenceCacheService

class SupabaseRepaymentRepository(BaseRepository[Repayment], RepaymentRepository):
    _branch_cache = {}

    def __init__(self, client):
        super().__init__(client)
        self.table_name = "repayments"
        self.columns = "id,date,loan_id,client_id,amount_paid,officer_id,branch_id,note,transaction_type,payment_status,expected_amount,overdue_amount,created_at,clients(name,client_code),branches(name),app_users(username, full_name)"

    def _resolve_branch_id(self, branch_name: str) -> str:
        if not branch_name:
            raise ValueError("Branch name cannot be empty when resolving branch_id")
        import uuid
        try:
            u = uuid.UUID(str(branch_name).strip())
            if u.int != 0:
                return str(u)
        except (ValueError, TypeError, AttributeError):
            pass
        b_key = str(branch_name).strip().lower()
        def _fetch_branch_db(bname: str):
            res = self.client.table("branches").select("branch_id").eq("name", bname).execute()
            if res.data:
                return res.data[0]
            res_ci = self.client.table("branches").select("branch_id").ilike("name", bname).execute()
            if res_ci.data:
                return res_ci.data[0]
            return None
        try:
            cached_b = ReferenceCacheService.get_branch_by_name(branch_name, _fetch_branch_db)
            if cached_b and "branch_id" in cached_b:
                return cached_b["branch_id"]
        except Exception:
            pass
        if hasattr(self, "_branch_cache") and b_key in self._branch_cache:
            return self._branch_cache[b_key]
        try:
            res = self.client.table("branches").select("branch_id").eq("name", branch_name).execute()
            if res.data:
                bid = res.data[0]["branch_id"]
                if hasattr(self, "_branch_cache"): self._branch_cache[b_key] = bid
                return bid
            res_ci = self.client.table("branches").select("branch_id").ilike("name", branch_name).execute()
            if res_ci.data:
                bid = res_ci.data[0]["branch_id"]
                if hasattr(self, "_branch_cache"): self._branch_cache[b_key] = bid
                return bid
        except Exception as e:
            raise ValueError(f"Failed to resolve branch_id for {branch_name}: {str(e)}")
        raise ValueError(f"Branch '{branch_name}' not found")

    def _resolve_officer_id(self, username: str) -> str:
        if not username:
            raise ValueError("Username cannot be empty when resolving officer_id")
        import uuid
        try:
            uuid.UUID(str(username))
            return str(username)
        except (ValueError, TypeError):
            pass
        try:
            res = self.client.table("app_users").select("id").eq("username", username).execute()
            if res.data:
                return res.data[0]["id"]
            res_full = self.client.table("app_users").select("id").eq("full_name", username).execute()
            if res_full.data:
                return res_full.data[0]["id"]
            res_suffix = self.client.table("app_users").select("id, username").ilike("username", f"*_{username}").execute()
            if res_suffix.data:
                if len(res_suffix.data) == 1:
                    return res_suffix.data[0]["id"]
                raise ValueError(f"Ambiguous officer suffix '{username}'; supply branch-qualified username.")
        except Exception as e:
            raise ValueError(f"Failed to resolve officer_id for {username}: {str(e)}")
        raise ValueError(f"Officer '{username}' not found")

    def _resolve_loan_id(self, client_id: str) -> Optional[str]:
        if not client_id:
            return None
        # Check if it's already a loan_id (uuid)
        try:
            res = self.client.table("loans").select("loan_id").eq("loan_id", client_id).execute()
            if res.data:
                return client_id
        except Exception:
            pass
            
        # Resolve client_code to database client UUID first if needed
        import uuid
        def clean_uuid(val):
            try:
                uuid.UUID(str(val))
                return str(val)
            except ValueError:
                return None
        
        c_uuid = clean_uuid(client_id)
        if not c_uuid and not str(client_id).startswith('GROUP-') and not str(client_id).startswith('GLOBAL-'):
            try:
                res_c = self.client.table("clients").select("client_id").eq("client_code", client_id).execute()
                if res_c.data:
                    c_uuid = res_c.data[0]["client_id"]
            except Exception:
                pass
        else:
            c_uuid = client_id
            
        if not c_uuid:
            return None

        # Resolve by client open loan (Active, Disbursed, Approved, or Defaulter)
        try:
            res = (
                self.client.table("loans")
                .select("loan_id, status, is_deleted")
                .eq("client_id", c_uuid)
                .in_("status", ["Active", "ACTIVE", "Defaulter", "DEFAULTER", "Disbursed", "Approved"])
                .execute()
            )
            open_rows = [r for r in (res.data or []) if not r.get("is_deleted")]
            if open_rows:
                return open_rows[0]["loan_id"]
            # Fallback to any non-deleted loan for client
            res = self.client.table("loans").select("loan_id, is_deleted").eq("client_id", c_uuid).limit(5).execute()
            fb_rows = [r for r in (res.data or []) if not r.get("is_deleted")]
            if fb_rows:
                return fb_rows[0]["loan_id"]
        except Exception:
            pass
        return None

    def find_by_id(self, id: str) -> Optional[Repayment]:
        query = self.client.table(self.table_name).select(self.columns).eq("id", id)
        res = self._execute(query)
        data = self._single_or_none(res.data)
        return RepaymentMapper.to_domain(data) if data else None

    def find_all(self) -> List[Repayment]:
        query = self.client.table(self.table_name).select(self.columns)
        res = self._execute(query)
        return [RepaymentMapper.to_domain(d) for d in res.data]

    def find_by_loan(self, loan_id: str) -> List[Repayment]:
        resolved_loan = self._resolve_loan_id(loan_id)
        if not resolved_loan:
            return []
        query = self.client.table(self.table_name).select(self.columns).eq("loan_id", resolved_loan)
        res = self._execute(query)
        return [RepaymentMapper.to_domain(d) for d in res.data]

    def find_recent(self, filters: RepaymentFilter) -> List[Repayment]:
        query = self.client.table(self.table_name).select(self.columns)
        if filters.branch:
            branch_id = self._resolve_branch_id(filters.branch)
            query = query.eq("branch_id", branch_id)
        if filters.officer:
            officer_id = self._resolve_officer_id(filters.officer)
            query = query.eq("officer_id", officer_id)
        if filters.loan_id:
            resolved_loan = self._resolve_loan_id(filters.loan_id)
            if resolved_loan:
                query = query.eq("loan_id", resolved_loan)
        if filters.start_date:
            query = query.gte("date", filters.start_date)
        if filters.end_date:
            query = query.lte("date", filters.end_date)
        
        start = (filters.page - 1) * filters.size
        end = start + filters.size - 1
        query = query.order("date", desc=True)
        
        if filters.size <= 1000:
            query = query.range(start, end)
            res = self._execute(query)
            return [RepaymentMapper.to_domain(d) for d in res.data]
        else:
            from database.query_utils import fetch_all_paginated
            all_records = fetch_all_paginated(query, step=1000)
            sliced = all_records[start:end+1]
            return [RepaymentMapper.to_domain(d) for d in sliced]

    def _prepare_db_data(self, entity: Repayment, pre_resolved: Optional[dict] = None) -> dict:
        import uuid
        def clean_uuid(val):
            if not val or val in ["None", "null", "undefined"]:
                return None
            val_str = str(val).strip()
            if val_str.startswith("GROUP-") or val_str.startswith("GLOBAL-"):
                return None
            try:
                return str(uuid.UUID(val_str))
            except ValueError:
                return None

        pr = pre_resolved or {}
        pr_b = pr.get("branches", {})
        pr_o = pr.get("officers", {})
        pr_c = pr.get("clients", {})
        pr_l = pr.get("loans", {})
        pr_lbc = pr.get("loans_by_client", {})

        branch_id = entity.extra_fields.get("branch_id") or pr_b.get(entity.branch) or self._resolve_branch_id(entity.branch)
        officer_id = entity.extra_fields.get("officer_id") or pr_o.get(entity.credit_officer) or self._resolve_officer_id(entity.credit_officer)

        amt = float(entity.amount_paid or 0.0)
        if amt <= 0 and entity.loan_repayment_amount > 0:
            amt = float(entity.loan_repayment_amount)
        if amt < 0:
            amt = 0.0

        c_id = entity.client_id
        c_id_clean = clean_uuid(c_id) or pr_c.get(str(c_id))
        if not c_id_clean and c_id and not clean_uuid(c_id):
            try:
                res_c = self.client.table("clients").select("client_id").eq("client_code", c_id).execute()
                if res_c.data:
                    c_id_clean = res_c.data[0]["client_id"]
            except Exception:
                pass

        resolved_loan = clean_uuid(entity.loan_id) or pr_l.get(str(entity.loan_id)) or pr_lbc.get(c_id_clean)
        if not resolved_loan:
            resolved_loan = self._resolve_loan_id(entity.loan_id)
            if not resolved_loan and c_id_clean:
                resolved_loan = self._resolve_loan_id(c_id_clean)
        resolved_loan_clean = clean_uuid(resolved_loan)

        created_at_val = None
        if getattr(entity, "created_at", None):
            if isinstance(entity.created_at, str):
                created_at_val = entity.created_at
            elif hasattr(entity.created_at, "isoformat"):
                created_at_val = entity.created_at.isoformat()
        if not created_at_val:
            created_at_val = datetime.now().isoformat()

        db_dict = {
            "date": entity.payment_date.isoformat() if entity.payment_date else None,
            "created_at": created_at_val,
            "loan_id": resolved_loan_clean,
            "client_id": c_id_clean,
            "amount_paid": amt,
            "officer_id": officer_id,
            "branch_id": branch_id,
            "payment_status": entity.payment_status or "PAID",
            "expected_amount": entity.expected_amount or 0.0,
            "overdue_amount": entity.overdue_amount or 0.0,
            "note": entity.note or "",
            "transaction_type": entity.transaction_type or "Loan"
        }
        idem_key = getattr(entity, "idempotency_key", None) or (entity.extra_fields.get("idempotency_key") if hasattr(entity, "extra_fields") and isinstance(entity.extra_fields, dict) else None)
        if idem_key:
            db_dict["idempotency_key"] = str(idem_key).strip()
        if entity.id:
            db_dict["id"] = entity.id
        return db_dict

    def create(self, entity: Repayment) -> Repayment:
        data = self._prepare_db_data(entity)
        if "id" in data and not data["id"]:
            del data["id"]
        print(f"[SAVINGS TRACE] RepaymentRepository create called. Data: {data}")
        query = self.client.table(self.table_name).insert(data)
        res = self._execute(query)
        print(f"[SAVINGS TRACE] SQL Insert Result for repayments: {res.data}")
        inserted = self._single_or_none(res.data)
        return RepaymentMapper.to_domain(inserted) if inserted else entity

    def create_many(self, repayments: List[Repayment]) -> None:
        if not repayments:
            return

        import uuid
        def _is_uuid(val):
            if not val or val in ["None", "null", "undefined"]:
                return False
            try:
                uuid.UUID(str(val).strip())
                return True
            except ValueError:
                return False

        # Batch resolve branch IDs, officer IDs, client codes, and loan IDs ahead of iteration
        pre_resolved = {
            "branches": {},
            "officers": {},
            "clients": {},
            "loans": {},
            "loans_by_client": {}
        }

        # 1. Distinct branches
        branches_to_resolve = set()
        for r in repayments:
            b_name = r.branch or (r.extra_fields.get("branch") if hasattr(r, "extra_fields") and isinstance(r.extra_fields, dict) else None)
            if b_name and not _is_uuid(b_name):
                branches_to_resolve.add(str(b_name).strip())
        for b_name in branches_to_resolve:
            try:
                pre_resolved["branches"][b_name] = self._resolve_branch_id(b_name)
            except Exception:
                pass

        # 2. Distinct officers
        officers_to_resolve = set()
        for r in repayments:
            off_name = r.credit_officer or (r.extra_fields.get("officer") if hasattr(r, "extra_fields") and isinstance(r.extra_fields, dict) else None)
            if off_name and not _is_uuid(off_name):
                officers_to_resolve.add(str(off_name).strip())
        for off_name in officers_to_resolve:
            try:
                pre_resolved["officers"][off_name] = self._resolve_officer_id(off_name)
            except Exception:
                pass

        # 3. Batch resolve non-UUID client codes
        client_codes_to_resolve = set()
        for r in repayments:
            cid = str(r.client_id or "").strip()
            if cid and not _is_uuid(cid) and not cid.startswith("GROUP-") and not cid.startswith("GLOBAL-"):
                client_codes_to_resolve.add(cid)
        if client_codes_to_resolve:
            try:
                res_c = self.client.table("clients").select("client_id, client_code").in_("client_code", list(client_codes_to_resolve)).execute()
                for c in (res_c.data or []):
                    pre_resolved["clients"][c["client_code"]] = c["client_id"]
            except Exception:
                pass

        # 4. Batch resolve client UUIDs to active loans
        clients_needing_loan = set()
        for r in repayments:
            lid = str(r.loan_id or "") if _is_uuid(r.loan_id) else None
            cid = str(r.client_id or "") if _is_uuid(r.client_id) else pre_resolved["clients"].get(str(r.client_id))
            if (not lid or lid == cid) and cid:
                clients_needing_loan.add(cid)
        if clients_needing_loan:
            try:
                res_l = self.client.table("loans").select("loan_id, client_id").in_("client_id", list(clients_needing_loan)).in_("status", ["Active", "Approved", "ACTIVE"]).execute()
                for l in (res_l.data or []):
                    pre_resolved["loans_by_client"][l["client_id"]] = l["loan_id"]
            except Exception:
                pass

        data = [self._prepare_db_data(R, pre_resolved=pre_resolved) for R in repayments]
        for d in data:
            if "id" in d and not d["id"]:
                del d["id"]
        query = self.client.table(self.table_name).insert(data)
        self._execute(query)

    def update(self, entity: Repayment) -> Repayment:
        data = self._prepare_db_data(entity)
        rep_id = data.pop("id")
        query = self.client.table(self.table_name).update(data).eq("id", rep_id)
        res = self._execute(query)
        updated = self._single_or_none(res.data)
        return RepaymentMapper.to_domain(updated) if updated else entity

    def delete(self, id: str) -> bool:
        query = self.client.table(self.table_name).delete().eq("id", id)
        res = self._execute(query)
        return len(res.data) > 0
