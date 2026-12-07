"""
services/email_service.py
Transactional email delivery via Resend HTTPS API (port 443).
Compatible with Render free and paid tiers (avoids blocked SMTP ports).
Strict Zero-Emoji Governance. Never logs secrets or raw OTP codes.
"""
from __future__ import annotations

import html
import logging
import os
from typing import Any, Dict, Optional

import httpx

logger = logging.getLogger("icare.email")

RESEND_API_ENDPOINT = "https://api.resend.com/emails"


class EmailDeliveryError(RuntimeError):
    """Raised when Resend rejects or fails to deliver an email."""


class EmailNotConfiguredError(EmailDeliveryError):
    """Raised when RESEND_API_KEY or RESEND_FROM_EMAIL is missing."""


def mask_email(email: Optional[str]) -> str:
    """Masks local part of an email address safely for UI feedback (e.g. j***e@gmail.com)."""
    clean = str(email or "").strip()
    if "@" not in clean:
        return ""
    local, domain = clean.split("@", 1)
    if len(local) <= 1:
        masked_local = "*"
    elif len(local) == 2:
        masked_local = local[0] + "*"
    else:
        masked_local = local[0] + ("*" * min(len(local) - 2, 4)) + local[-1]
    return f"{masked_local}@{domain}"


def _build_corporate_html(
    *,
    heading: str,
    greeting_name: str,
    body_paragraphs: list[str],
    highlight_code: Optional[str] = None,
    footer_note: str = "If you did not request this action, contact your Administrator or Human Resources immediately.",
) -> str:
    safe_heading = html.escape(heading)
    safe_name = html.escape(greeting_name or "Team Member")
    safe_footer = html.escape(footer_note)
    paras_html = "".join(
        f'<p style="margin:0 0 12px 0;color:#334155;font-size:14px;line-height:1.55;">{html.escape(p)}</p>'
        for p in body_paragraphs
    )
    code_block = ""
    if highlight_code:
        safe_code = html.escape(highlight_code)
        code_block = (
            '<div style="margin:20px 0;padding:16px 20px;background:#F0FDF4;border:1px solid #BBF7D0;'
            'border-radius:10px;text-align:center;">'
            '<div style="font-size:11px;font-weight:700;letter-spacing:1.2px;color:#065F46;text-transform:uppercase;margin-bottom:6px;">'
            'One-Time Verification Code'
            '</div>'
            f'<div style="font-family:Consolas,Monaco,monospace;font-size:28px;font-weight:800;letter-spacing:6px;color:#064E3B;">{safe_code}</div>'
            '</div>'
        )
    return (
        '<!DOCTYPE html><html><body style="margin:0;padding:24px;background:#F8FAFC;'
        'font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,sans-serif;">'
        '<div style="max-width:520px;margin:0 auto;background:#FFFFFF;border:1px solid #E2E8F0;'
        'border-radius:14px;overflow:hidden;">'
        '<div style="background:#064E3B;padding:18px 24px;color:#FFFFFF;">'
        '<div style="font-size:11px;letter-spacing:1px;text-transform:uppercase;color:#A7F3D0;font-weight:700;">'
        'ICARE Core Banking'
        '</div>'
        f'<div style="font-size:18px;font-weight:800;margin-top:4px;">{safe_heading}</div>'
        '</div>'
        '<div style="padding:24px;">'
        f'<p style="margin:0 0 14px 0;color:#0F172A;font-size:14px;font-weight:600;">Hello {safe_name},</p>'
        f'{paras_html}'
        f'{code_block}'
        '<hr style="border:none;border-top:1px solid #E2E8F0;margin:20px 0 14px 0;" />'
        f'<p style="margin:0;color:#64748B;font-size:12px;line-height:1.5;">{safe_footer}</p>'
        '</div></div></body></html>'
    )


class EmailService:
    """Thin, fail-closed wrapper around the Resend HTTPS API."""

    @staticmethod
    def _get_config() -> tuple[str, str, Optional[str]]:
        api_key = os.getenv("RESEND_API_KEY", "").strip()
        from_email = os.getenv("RESEND_FROM_EMAIL", "").strip()
        reply_to = os.getenv("RESEND_REPLY_TO", "").strip() or None
        return api_key, from_email, reply_to

    @classmethod
    def is_configured(cls) -> bool:
        api_key, from_email, _ = cls._get_config()
        return bool(api_key and from_email)

    @classmethod
    def send_email(
        cls,
        *,
        to_email: str,
        subject: str,
        html_body: str,
        text_body: str,
    ) -> Dict[str, Any]:
        api_key, from_email, reply_to = cls._get_config()
        if not api_key or not from_email:
            raise EmailNotConfiguredError(
                "Email delivery is not configured on the server. Set RESEND_API_KEY and RESEND_FROM_EMAIL."
            )

        clean_to = str(to_email or "").strip()
        if not clean_to or "@" not in clean_to:
            raise EmailDeliveryError("Recipient email address is invalid.")

        payload: Dict[str, Any] = {
            "from": from_email,
            "to": [clean_to],
            "subject": subject,
            "html": html_body,
            "text": text_body,
        }
        if reply_to:
            payload["reply_to"] = reply_to

        try:
            resp = httpx.post(
                RESEND_API_ENDPOINT,
                headers={
                    "Authorization": f"Bearer {api_key}",
                    "Content-Type": "application/json",
                },
                json=payload,
                timeout=10.0,
            )
        except httpx.HTTPError as exc:
            logger.error("Resend network transport error sending '%s' to %s: %s", subject, mask_email(clean_to), exc)
            raise EmailDeliveryError("Could not reach the email delivery service. Please try again shortly.") from exc

        if resp.status_code >= 400:
            err_msg = ""
            try:
                body = resp.json()
                err_msg = str(body.get("message") or body.get("error") or "")
            except Exception:
                err_msg = (resp.text or "")[:160]
            logger.error("Resend rejected email '%s' (%s): %s", subject, resp.status_code, err_msg)
            raise EmailDeliveryError(f"Email delivery failed (HTTP {resp.status_code}).")

        try:
            return dict(resp.json())
        except Exception:
            return {"status": "sent"}

    @classmethod
    def send_email_verification_otp(
        cls,
        *,
        to_email: str,
        full_name: str,
        code: str,
        ttl_minutes: int = 10,
    ) -> Dict[str, Any]:
        subject = "Verify Your ICARE Recovery Email Address"
        paras = [
            "Enter the 6-digit verification code below in Settings to confirm this email address for account recovery and two-factor verification.",
            f"This code expires in {ttl_minutes} minutes and can only be used once.",
        ]
        text = (
            f"Hello {full_name or 'Team Member'},\n\n"
            f"Your ICARE email verification code is: {code}\n"
            f"This code expires in {ttl_minutes} minutes.\n"
        )
        html_body = _build_corporate_html(
            heading="Confirm Your Email Address",
            greeting_name=full_name,
            body_paragraphs=paras,
            highlight_code=code,
        )
        return cls.send_email(to_email=to_email, subject=subject, html_body=html_body, text_body=text)

    @classmethod
    def send_login_2fa_otp(
        cls,
        *,
        to_email: str,
        full_name: str,
        code: str,
        ttl_minutes: int = 10,
    ) -> Dict[str, Any]:
        subject = "Your ICARE Sign-In Verification Code"
        paras = [
            "A sign-in attempt requires your two-factor email verification code.",
            f"Enter this 6-digit code to finish signing in. It expires in {ttl_minutes} minutes.",
        ]
        text = (
            f"Hello {full_name or 'Team Member'},\n\n"
            f"Your ICARE 2FA sign-in code is: {code}\n"
            f"Expires in {ttl_minutes} minutes.\n"
        )
        html_body = _build_corporate_html(
            heading="Sign-In Two-Factor Verification",
            greeting_name=full_name,
            body_paragraphs=paras,
            highlight_code=code,
        )
        return cls.send_email(to_email=to_email, subject=subject, html_body=html_body, text_body=text)

    @classmethod
    def send_password_reset_otp(
        cls,
        *,
        to_email: str,
        full_name: str,
        username: str,
        code: str,
        ttl_minutes: int = 10,
        initiated_by: Optional[str] = None,
    ) -> Dict[str, Any]:
        subject = "ICARE Password Reset Verification Code"
        actor_line = (
            f"An administrator ({initiated_by}) initiated a password reset for account @{username}."
            if initiated_by
            else f"A password reset was requested for your account (@{username})."
        )
        paras = [
            actor_line,
            f"Enter the 6-digit verification code below on the Forgot Password screen to choose a new password. The code expires in {ttl_minutes} minutes.",
        ]
        text = (
            f"Hello {full_name or username},\n\n"
            f"{actor_line}\n"
            f"Your password reset code is: {code}\n"
            f"Expires in {ttl_minutes} minutes.\n"
        )
        html_body = _build_corporate_html(
            heading="Password Reset Code",
            greeting_name=full_name or username,
            body_paragraphs=paras,
            highlight_code=code,
        )
        return cls.send_email(to_email=to_email, subject=subject, html_body=html_body, text_body=text)

    @classmethod
    def send_password_changed_alert(
        cls,
        *,
        to_email: str,
        full_name: str,
        username: str,
    ) -> Dict[str, Any]:
        subject = "Security Alert: Your ICARE Password Was Changed"
        paras = [
            f"The password for account @{username} was just updated, and all previous active sessions were signed out.",
            "If this was you, no further action is needed.",
        ]
        text = (
            f"Hello {full_name or username},\n\n"
            f"Your ICARE account (@{username}) password was changed and previous sessions were revoked.\n"
            "If you did not perform this change, contact your Administrator or Human Resources immediately.\n"
        )
        html_body = _build_corporate_html(
            heading="Password Changed Notification",
            greeting_name=full_name or username,
            body_paragraphs=paras,
            highlight_code=None,
        )
        return cls.send_email(to_email=to_email, subject=subject, html_body=html_body, text_body=text)
