from dataclasses import dataclass
from typing import Optional
from datetime import datetime

@dataclass
class User:
    id: str
    username: str
    full_name: str
    role: str
    branch_name: str
    password_hash: str
    created_at: Optional[datetime]
    branch_id: str = ""
    is_active: bool = True
    last_login: Optional[datetime] = None
    last_activity: Optional[datetime] = None
    extra_fields: Optional[dict] = None
    org_scope: str = "BRANCH"
    head_office_unit_id: Optional[str] = None
    head_office_unit_name: str = ""
    head_office_unit_code: str = ""
