from typing import List, Optional, Dict, Any
from domain.entities.user import User
from mappers.base_mappers import UserMapper
from interfaces.user_repository import UserRepository
from database.repositories.base_repository import BaseRepository
from config.roles import (
    get_default_ho_unit,
    get_role_org_scope,
    is_operational_branch_row,
    ORG_SCOPE_AREA,
    ORG_SCOPE_BRANCH,
    ORG_SCOPE_HEAD_OFFICE,
)


class SupabaseUserRepository(BaseRepository[User], UserRepository):
    def __init__(self, client):
        super().__init__(client)
        self.table_name = "app_users"
        self.columns = (
            "*, "
            "branches!app_users_branch_id_fkey(name), "
            "head_office_units!app_users_head_office_unit_id_fkey(unit_id, code, name), "
            "user_roles(role_id, roles(name))"
        )

    def find_by_id(self, id: str) -> Optional[User]:
        query = self.client.table(self.table_name).select(self.columns).eq("id", id)
        res = self._execute(query)
        data = self._single_or_none(res.data)
        return UserMapper.to_domain(data) if data else None

    def find_by_username(self, username: str) -> Optional[User]:
        clean = (username or "").strip()
        if not clean:
            return None
        query = self.client.table(self.table_name).select(self.columns).ilike("username", clean)
        res = self._execute(query)
        data = self._single_or_none(res.data)
        if not data:
            # Allow login via full_name (case-insensitive)
            query_fn = self.client.table(self.table_name).select(self.columns).ilike("full_name", clean)
            res_fn = self._execute(query_fn)
            data = self._single_or_none(res_fn.data)
        if not data:
            # Allow login via phone number in extra_fields
            query_ph = self.client.table(self.table_name).select(self.columns).contains("extra_fields", {"phone": clean})
            res_ph = self._execute(query_ph)
            data = self._single_or_none(res_ph.data)
        return UserMapper.to_domain(data) if data else None

    def find_all(self) -> List[User]:
        query = self.client.table(self.table_name).select(self.columns)
        res = self._execute(query)
        return [UserMapper.to_domain(d) for d in res.data]

    def find_by_branch_id(self, branch_id: str) -> List[User]:
        """Return all users that belong to the given branch."""
        query = self.client.table(self.table_name).select(self.columns).eq("branch_id", branch_id)
        res = self._execute(query)
        return [UserMapper.to_domain(d) for d in res.data]

    def find_by_branch_ids(self, branch_ids: List[str]) -> List[User]:
        """Return all users belonging to any of the specified branches in a single query."""
        if not branch_ids:
            return []
        query = self.client.table(self.table_name).select(self.columns).in_("branch_id", branch_ids)
        res = self._execute(query)
        return [UserMapper.to_domain(d) for d in res.data]

    # ------------------------------------------------------------------
    # Area-Manager branch assignments
    # ------------------------------------------------------------------

    def load_am_assignments(self, am_id: str) -> list:
        """Return list of ``{"branch_id": ..., "name": ...}`` for an Area Manager (operational branches only)."""
        query = (
            self.client.table("area_manager_assignments")
            .select("branch_id, branches(name, code, is_operational)")
            .eq("am_id", am_id)
        )
        res = self._execute(query)
        results = []
        for row in (res.data or []):
            bid = row.get("branch_id")
            if not bid:
                continue
            b = row.get("branches")
            if isinstance(b, list):
                b = b[0] if b else {}
            if isinstance(b, dict) and b and not is_operational_branch_row(b):
                continue
            b_name = b.get("name") if isinstance(b, dict) else None
            results.append({
                "branch_id": str(bid),
                "name": str(b_name or ""),
            })
        return results

    def save_am_assignments(self, am_id: str, branch_ids: list) -> bool:
        """Replace all branch assignments for an Area Manager."""
        # Delete existing
        del_query = (
            self.client.table("area_manager_assignments")
            .delete()
            .eq("am_id", am_id)
        )
        self._execute(del_query)

        if not branch_ids:
            return True

        # Insert new
        rows = [{"am_id": am_id, "branch_id": bid} for bid in branch_ids]
        ins_query = self.client.table("area_manager_assignments").insert(rows)
        res = self._execute(ins_query)
        return len(res.data) > 0

    # ------------------------------------------------------------------
    # User activation / deactivation
    # ------------------------------------------------------------------

    def activate_user(self, user_id: str) -> bool:
        """Set ``is_active = True`` for the given user."""
        query = self.client.table(self.table_name).update({"is_active": True}).eq("id", user_id)
        res = self._execute(query)
        return len(res.data) > 0

    def deactivate_user(self, user_id: str) -> bool:
        """Set ``is_active = False`` for the given user."""
        query = self.client.table(self.table_name).update({"is_active": False}).eq("id", user_id)
        res = self._execute(query)
        return len(res.data) > 0

    # ------------------------------------------------------------------
    # Timestamp helpers
    # ------------------------------------------------------------------

    def update_last_login(self, user_id: str) -> None:
        """Set ``last_login`` to the current server timestamp."""
        query = self.client.table(self.table_name).update({"last_login": "now()"}).eq("id", user_id)
        self._execute(query)

    def update_last_activity(self, user_id: str) -> None:
        """Set ``last_activity`` to the current server timestamp."""
        query = self.client.table(self.table_name).update({"last_activity": "now()"}).eq("id", user_id)
        self._execute(query)

    # ------------------------------------------------------------------
    # Internal helpers (unchanged)
    # ------------------------------------------------------------------

    _branch_cache = {}

    def list_head_office_units(self) -> List[Dict[str, Any]]:
        """Return active Head Office controlling units ordered for display."""
        try:
            res = (
                self.client.table("head_office_units")
                .select("unit_id, code, name, description, is_active, sort_order")
                .eq("is_active", True)
                .order("sort_order")
                .execute()
            )
            return list(getattr(res, "data", None) or [])
        except Exception:
            return []

    def _resolve_ho_unit_id(self, role_name: str, unit_id: Optional[str] = None) -> Optional[str]:
        clean_uid = str(unit_id or "").strip()
        if clean_uid:
            try:
                res = (
                    self.client.table("head_office_units")
                    .select("unit_id, is_active")
                    .eq("unit_id", clean_uid)
                    .limit(1)
                    .execute()
                )
                rows = getattr(res, "data", None) or []
                if rows:
                    if rows[0].get("is_active") is False:
                        raise ValueError("Selected Head Office unit is inactive.")
                    return str(rows[0]["unit_id"])
                all_units = self.list_head_office_units()
                if all_units:
                    raise ValueError(f"Head Office unit '{clean_uid}' not found.")
            except ValueError:
                raise
            except Exception:
                pass
            return clean_uid

        default_unit = get_default_ho_unit(role_name)
        if default_unit:
            return default_unit["unit_id"]
        return None

    def _resolve_branch_id(self, branch_name: str) -> Optional[str]:
        if not branch_name:
            return None
        clean_val = str(branch_name).strip()
        if clean_val.lower() in ("head office", "headquarters", "headoffice"):
            raise ValueError("Head Office is a controlling unit and cannot be assigned as an operational branch.")
        import uuid
        try:
            u = uuid.UUID(clean_val)
            if u.int != 0:
                try:
                    res_uuid = (
                        self.client.table("branches")
                        .select("branch_id, name, code, is_operational")
                        .eq("branch_id", str(u))
                        .limit(1)
                        .execute()
                    )
                    rows_u = getattr(res_uuid, "data", None) or []
                    if rows_u and not is_operational_branch_row(rows_u[0]):
                        raise ValueError("Head Office is a controlling unit and cannot be assigned as an operational branch.")
                except ValueError:
                    raise
                except Exception:
                    pass
                return str(u)
        except (ValueError, TypeError, AttributeError):
            pass
        b_key = clean_val.lower()
        if hasattr(self, "_branch_cache") and b_key in self._branch_cache:
            return self._branch_cache[b_key]
        try:
            res = (
                self.client.table("branches")
                .select("branch_id, name, code, is_operational")
                .eq("name", clean_val)
                .execute()
            )
            if res.data:
                if not is_operational_branch_row(res.data[0]):
                    raise ValueError("Head Office is a controlling unit and cannot be assigned as an operational branch.")
                bid = res.data[0]["branch_id"]
                if hasattr(self, "_branch_cache"):
                    self._branch_cache[b_key] = bid
                return bid
            res_ci = (
                self.client.table("branches")
                .select("branch_id, name, code, is_operational")
                .ilike("name", clean_val)
                .execute()
            )
            if res_ci.data:
                if not is_operational_branch_row(res_ci.data[0]):
                    raise ValueError("Head Office is a controlling unit and cannot be assigned as an operational branch.")
                bid = res_ci.data[0]["branch_id"]
                if hasattr(self, "_branch_cache"):
                    self._branch_cache[b_key] = bid
                return bid
        except ValueError:
            raise
        except Exception as e:
            raise ValueError(f"Failed to resolve branch_id for {branch_name}: {str(e)}")
        raise ValueError(f"Branch '{branch_name}' not found")

    def _upsert_user_role(self, user_id: str, role_name: str) -> None:
        role_map = {
            "Super Admin": "e2a16d8a-940b-411a-828b-b892ad9622d1",
            "Admin": "59539343-690a-4286-9467-854728562d5f",
            "Director": "8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e01",
            "Auditor": "8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e02",
            "HR": "8c1d4e20-6a3b-4f12-9c8e-1a2b3c4d5e03",
            "Area Manager": "b0c790ef-8bfa-4cda-92ee-63c631a7428f",
            "Branch Manager": "3ea1496a-0498-4a1d-872a-1c7ecdf77b06",
            "Credit Officer": "bd8790ee-c0eb-485a-8b6a-93f54519965d",
            "Account Manager": "d04a628a-789a-411d-b8aa-3dfc8296a2bf",
            "Procurement Officer": "7b9e4a12-5c38-4d91-9a2e-6f1c8d3b5e70",
            "Asset Manager": "7b9e4a12-5c38-4d91-9a2e-6f1c8d3b5e70",
        }
        role_id = role_map.get(role_name)
        if not role_id and role_name:
            try:
                res_r = (
                    self.client.table("roles")
                    .select("role_id")
                    .ilike("name", role_name.strip())
                    .limit(1)
                    .execute()
                )
                if res_r.data:
                    role_id = res_r.data[0].get("role_id")
            except Exception:
                pass
        if not role_id:
            raise ValueError(f"Cannot resolve authoritative role_id for role '{role_name}'.")
        self.client.table("user_roles").upsert({"user_id": user_id, "role_id": role_id}).execute()

    def replace_user_role(self, user_id: str, role_name: str) -> str:
        """
        Safely replaces all entries in ``user_roles`` for ``user_id`` with the resolved
        authoritative ``role_id`` from ``public.roles``. Never guesses or leaves duplicate roles.
        """
        clean_role = str(role_name or "").strip()
        if not clean_role:
            raise ValueError("Target role is required.")
        res_r = (
            self.client.table("roles")
            .select("role_id, name")
            .ilike("name", clean_role)
            .limit(1)
            .execute()
        )
        if not getattr(res_r, "data", None):
            raise ValueError(f"Role '{clean_role}' does not exist in public.roles.")
        role_id = res_r.data[0].get("role_id")
        canonical_name = str(res_r.data[0].get("name") or clean_role)
        if not role_id:
            raise ValueError(f"Role '{clean_role}' is missing role_id.")

        prior_res = self.client.table("user_roles").select("role_id").eq("user_id", user_id).execute()
        prior_rows = getattr(prior_res, "data", None) or []

        self._execute(self.client.table("user_roles").delete().eq("user_id", user_id))
        try:
            self._execute(self.client.table("user_roles").insert({"user_id": user_id, "role_id": role_id}))
        except Exception:
            if prior_rows:
                try:
                    self._execute(
                        self.client.table("user_roles").insert(
                            [{"user_id": user_id, "role_id": r["role_id"]} for r in prior_rows if r.get("role_id")]
                        )
                    )
                except Exception:
                    pass
            raise
        return canonical_name

    # ------------------------------------------------------------------
    # CRUD (unchanged)
    # ------------------------------------------------------------------

    def create(self, entity: User) -> User:
        org_scope = get_role_org_scope(entity.role)
        if org_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA):
            branch_id = None
            ho_unit_id = self._resolve_ho_unit_id(entity.role, getattr(entity, "head_office_unit_id", None))
        else:
            branch_id = self._resolve_branch_id(entity.branch_name)
            if not branch_id:
                raise ValueError(f"An operational branch is required for role '{entity.role}'.")
            ho_unit_id = None

        data = {
            "username": entity.username,
            "full_name": entity.full_name,
            "password_hash": entity.password_hash,
            "branch_id": branch_id,
            "org_scope": org_scope,
            "head_office_unit_id": ho_unit_id,
            "is_active": True,
        }
        if entity.id:
            data["id"] = entity.id
        query = self.client.table(self.table_name).insert(data)
        res = self._execute(query)
        inserted = self._single_or_none(res.data)
        if inserted:
            entity.id = inserted.get("id")
            self._upsert_user_role(entity.id, entity.role)
            return self.find_by_id(entity.id) or entity
        return entity

    def update(self, entity: User) -> User:
        org_scope = get_role_org_scope(entity.role)
        if org_scope in (ORG_SCOPE_HEAD_OFFICE, ORG_SCOPE_AREA):
            branch_id = None
            ho_unit_id = self._resolve_ho_unit_id(entity.role, getattr(entity, "head_office_unit_id", None))
        else:
            branch_id = self._resolve_branch_id(entity.branch_name)
            if not branch_id and getattr(entity, "branch_id", None):
                branch_id = str(entity.branch_id).strip() or None
            if not branch_id:
                raise ValueError(f"An operational branch is required for role '{entity.role}'.")
            ho_unit_id = None

        data = {
            "username": entity.username,
            "full_name": entity.full_name,
            "branch_id": branch_id,
            "org_scope": org_scope,
            "head_office_unit_id": ho_unit_id,
        }
        query = self.client.table(self.table_name).update(data).eq("id", entity.id)
        self._execute(query)
        self._upsert_user_role(entity.id, entity.role)
        return self.find_by_id(entity.id) or entity

    def update_password(self, username: str, password_hash: str) -> bool:
        query = self.client.table(self.table_name).update({"password_hash": password_hash}).eq("username", username)
        res = self._execute(query)
        return len(res.data) > 0

    def update_extra_fields(self, user_id: str, extra_fields: dict) -> bool:
        """Persists updated JSONB extra_fields (such as MFA status or allowed products) for a user."""
        query = self.client.table(self.table_name).update({"extra_fields": extra_fields}).eq("id", user_id)
        res = self._execute(query)
        return len(res.data) > 0

    def delete(self, id: str) -> bool:
        user = self.find_by_id(id)
        if not user:
            return False
        query = self.client.table(self.table_name).delete().eq("id", id)
        self._execute(query)
        # Verify the user is gone
        return self.find_by_id(id) is None
