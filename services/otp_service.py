"""
services/otp_service.py
Cryptographic single-use 6-digit Email OTP lifecycle backed by `auth_verification_tokens`.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import re
import secrets
from typing import Any, Dict, Optional, Tuple

from auth.session import get_auth_secret

PURPOSE_EMAIL_VERIFY = "EMAIL_VERIFY"
PURPOSE_PASSWORD_RESET = "PASSWORD_RESET"
PURPOSE_LOGIN_2FA_EMAIL = "LOGIN_2FA_EMAIL"

OTP_TTL_SECONDS = 600  # 10 minutes
OTP_RESEND_COOLDOWN_SECONDS = 60
OTP_MAX_ATTEMPTS = 5
EMAIL_REGEX = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


class OtpError(ValueError):
    """Base error for OTP validation/cooldown rejections."""


class OtpCooldownError(OtpError):
    def __init__(self, retry_after_seconds: int):
        self.retry_after_seconds = max(int(retry_after_seconds), 1)
        super().__init__(
            f"Please wait {self.retry_after_seconds} seconds before requesting another verification code."
        )


class OtpSchemaNotReadyError(RuntimeError):
    """Raised when phase22_email_otp_and_hr_governance.sql has not been applied yet."""


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _parse_iso(raw: Any) -> Optional[datetime]:
    if not raw:
        return None
    if isinstance(raw, datetime):
        return raw if raw.tzinfo else raw.replace(tzinfo=timezone.utc)
    try:
        s = str(raw).strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        dt = datetime.fromisoformat(s)
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except Exception:
        return None


def _is_missing_table_error(exc: Exception) -> bool:
    low = str(exc).lower()
    return (
        "auth_verification_tokens" in low
        and ("does not exist" in low or "pgrst" in low or "42p01" in low or "not found" in low)
    )


def generate_numeric_otp(digits: int = 6) -> str:
    upper = 10 ** digits
    return f"{secrets.randbelow(upper):0{digits}d}"


def hash_otp(user_id: str, purpose: str, code: str) -> str:
    secret = get_auth_secret().encode("utf-8")
    clean_code = str(code or "").strip()
    msg = f"{str(user_id).strip().lower()}:{str(purpose).strip().upper()}:{clean_code}".encode("utf-8")
    return hmac.new(secret, msg, hashlib.sha256).hexdigest()


class OtpService:
    """Manages issuance, cooldowns, hashing, and single-use consumption of 6-digit Email OTPs."""

    @staticmethod
    def is_email_taken_by_other(uow: Any, email: str, exclude_user_id: str) -> bool:
        clean_email = str(email or "").strip().lower()
        if not clean_email:
            return False

        # Prefer indexed column check, falling back seamlessly to users directory scan
        try:
            res = (
                uow.client.table("app_users")
                .select("id, email, is_deleted")
                .ilike("email", clean_email)
                .execute()
            )
            for row in (getattr(res, "data", None) or []):
                if row.get("is_deleted") is True:
                    continue
                if str(row.get("id") or "") != str(exclude_user_id):
                    return True
        except Exception:
            pass

        try:
            for u in uow.users.find_all():
                if str(getattr(u, "id", "") or "") == str(exclude_user_id):
                    continue
                if getattr(u, "is_deleted", False) is True:
                    continue
                extra = getattr(u, "extra_fields", None) or {}
                candidate = str(getattr(u, "email", None) or extra.get("email") or "").strip().lower()
                if candidate == clean_email:
                    return True
        except Exception:
            pass
        return False

    @classmethod
    def issue_otp(
        cls,
        uow: Any,
        *,
        user_id: str,
        purpose: str,
        target_email: str,
        requested_ip: Optional[str] = None,
        enforce_cooldown: bool = True,
        ttl_seconds: int = OTP_TTL_SECONDS,
    ) -> str:
        clean_uid = str(user_id).strip()
        clean_purpose = str(purpose).strip().upper()
        clean_email = str(target_email).strip().lower()
        if not clean_email or not EMAIL_REGEX.match(clean_email):
            raise OtpError("Enter a valid email address.")

        now = _utc_now()
        try:
            latest_res = (
                uow.client.table("auth_verification_tokens")
                .select("id, created_at, consumed_at")
                .eq("user_id", clean_uid)
                .eq("purpose", clean_purpose)
                .is_("consumed_at", "null")
                .order("created_at", desc=True)
                .limit(1)
                .execute()
            )
        except Exception as exc:
            if _is_missing_table_error(exc):
                raise OtpSchemaNotReadyError(
                    "Email verification storage is not initialized yet. Apply phase22 database migration first."
                ) from exc
            raise

        latest_rows = getattr(latest_res, "data", None) or []
        if enforce_cooldown and latest_rows:
            created_at = _parse_iso(latest_rows[0].get("created_at"))
            if created_at is not None:
                elapsed = (now - created_at).total_seconds()
                if 0 <= elapsed < OTP_RESEND_COOLDOWN_SECONDS:
                    raise OtpCooldownError(int(OTP_RESEND_COOLDOWN_SECONDS - elapsed) + 1)

        # Invalidate all prior unconsumed OTPs for the same user + purpose
        now_iso = now.isoformat()
        try:
            (
                uow.client.table("auth_verification_tokens")
                .update({"consumed_at": now_iso})
                .eq("user_id", clean_uid)
                .eq("purpose", clean_purpose)
                .is_("consumed_at", "null")
                .execute()
            )
        except Exception as exc:
            if _is_missing_table_error(exc):
                raise OtpSchemaNotReadyError(
                    "Email verification storage is not initialized yet. Apply phase22 database migration first."
                ) from exc

        code = generate_numeric_otp(6)
        code_hash = hash_otp(clean_uid, clean_purpose, code)
        expires_at = (now + timedelta(seconds=int(ttl_seconds))).isoformat()

        (
            uow.client.table("auth_verification_tokens")
            .insert(
                {
                    "user_id": clean_uid,
                    "purpose": clean_purpose,
                    "target_email": clean_email,
                    "code_hash": code_hash,
                    "attempts": 0,
                    "max_attempts": OTP_MAX_ATTEMPTS,
                    "expires_at": expires_at,
                    "requested_ip": str(requested_ip or "")[:64] or None,
                    "created_at": now_iso,
                }
            )
            .execute()
        )
        return code

    @classmethod
    def verify_otp(
        cls,
        uow: Any,
        *,
        user_id: str,
        purpose: str,
        code: str,
        expected_email: Optional[str] = None,
    ) -> Tuple[bool, Optional[Dict[str, Any]], str]:
        clean_uid = str(user_id).strip()
        clean_purpose = str(purpose).strip().upper()
        clean_code = str(code or "").strip().replace(" ", "").replace("-", "")
        if not (clean_code.isdigit() and len(clean_code) == 6):
            return False, None, "Enter the 6-digit verification code."

        try:
            res = (
                uow.client.table("auth_verification_tokens")
                .select("*")
                .eq("user_id", clean_uid)
                .eq("purpose", clean_purpose)
                .is_("consumed_at", "null")
                .order("created_at", desc=True)
                .limit(1)
                .execute()
            )
        except Exception as exc:
            if _is_missing_table_error(exc):
                raise OtpSchemaNotReadyError(
                    "Email verification storage is not initialized yet. Apply phase22 database migration first."
                ) from exc
            raise

        rows = getattr(res, "data", None) or []
        if not rows:
            return False, None, "No active verification code found. Request a new code."

        row = rows[0]
        now = _utc_now()
        expires_at = _parse_iso(row.get("expires_at"))
        if expires_at is None or expires_at <= now:
            uow.client.table("auth_verification_tokens").update({"consumed_at": now.isoformat()}).eq("id", row["id"]).execute()
            return False, None, "Verification code has expired. Request a new code."

        attempts = int(row.get("attempts") or 0)
        max_attempts = int(row.get("max_attempts") or OTP_MAX_ATTEMPTS)
        if attempts >= max_attempts:
            uow.client.table("auth_verification_tokens").update({"consumed_at": now.isoformat()}).eq("id", row["id"]).execute()
            return False, None, "Maximum verification attempts reached. Request a new code."

        if expected_email:
            if str(row.get("target_email") or "").strip().lower() != str(expected_email).strip().lower():
                return False, None, "Verification code does not match the specified email."

        expected_hash = str(row.get("code_hash") or "")
        candidate_hash = hash_otp(clean_uid, clean_purpose, clean_code)
        if not hmac.compare_digest(candidate_hash, expected_hash):
            new_attempts = attempts + 1
            upd: Dict[str, Any] = {"attempts": new_attempts}
            if new_attempts >= max_attempts:
                upd["consumed_at"] = now.isoformat()
            uow.client.table("auth_verification_tokens").update(upd).eq("id", row["id"]).execute()
            remaining = max(max_attempts - new_attempts, 0)
            if remaining == 0:
                return False, None, "Too many incorrect codes. Request a new verification code."
            return False, None, f"Invalid verification code ({remaining} attempts remaining)."

        uow.client.table("auth_verification_tokens").update({"consumed_at": now.isoformat()}).eq("id", row["id"]).execute()
        return True, row, "Verified"
