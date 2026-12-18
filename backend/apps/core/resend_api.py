"""Send one message through Resend's HTTP API (todo 740).

Why not SMTP for tracked email: over SMTP Resend sends through Amazon SES,
which replaces our Message-ID with its own, and the SMTP reply carries no
Resend email id. So no webhook event could be matched to its
``EmailNotification`` (todo 733's prod read, 2026-12-18). ``POST /emails``
returns the email id, and a tag set on the send comes back in every webhook
event as ``data.tags``.

Used only by ``EmailService.send_email`` and only while ``RESEND_API_KEY`` is
set (``enabled``). Untracked mail (``send_mail``, the digests, Django's and
Wagtail's own mail) stays on the configured SMTP mailer.

Nothing here logs: a failure is raised as ``ResendAPIError`` carrying only the
HTTP status and Resend's error name, never the response body, the request or
the key (todo 358: a ``requests`` exception's text can quote its URL).
"""

from __future__ import annotations

from typing import Any, Dict, Optional

import requests
from django.conf import settings

from .constants import (
    RESEND_API_TIMEOUT_SECONDS,
    RESEND_API_URL,
    RESEND_NOTIFICATION_TAG,
)

# Resend error names that a 422 can carry for a fault of our own sender
# configuration rather than of this message: retrying is the right answer,
# as for an SMTP 5.7.x (``classify_send_error``).
_CONFIG_FAULT_NAMES = frozenset({"invalid_from_address"})


class ResendAPIError(Exception):
    """A send Resend did not accept.

    ``status`` is the HTTP status, or None when no response came back
    (timeout, connection error). ``name`` is Resend's error name when its body
    had one, else the class name of the transport error. Neither can hold an
    address or the key."""

    def __init__(self, status: Optional[int], name: str = ""):
        self.status = status
        self.name = name
        super().__init__(f"status={status} name={name or '-'}")


def enabled() -> bool:
    """True when tracked email should go through the API."""
    return bool(getattr(settings, "RESEND_API_KEY", ""))


def is_permanent(exc: ResendAPIError) -> bool:
    """True only when Resend refused this message for good.

    A 422 is a message Resend cannot process (a malformed recipient, say);
    sending it again cannot help. Everything else is worth another attempt:
    no response, 429 rate limits, 5xx, and 400/401/403, which are faults of
    the key, the account or the sending domain (not verified, key revoked).
    During such an outage every queued row would otherwise fail for good, so
    they wait out the outbox backoff, as SMTP relay faults do. Not checked
    against a real refusal yet: the classes are from Resend's error docs."""
    return exc.status == 422 and exc.name not in _CONFIG_FAULT_NAMES


def _html_part(message) -> Optional[str]:
    for alternative in getattr(message, "alternatives", None) or []:
        content, mimetype = alternative[0], alternative[1]
        if mimetype == "text/html":
            return str(content)
    return None


def build_payload(message, *, notification_tag: str) -> Dict[str, Any]:
    """The ``POST /emails`` body for a Django ``EmailMultiAlternatives``.

    Keeps the message's own headers (our Message-ID, List-Unsubscribe and
    List-Unsubscribe-Post) and adds the tag that names the row."""
    payload: Dict[str, Any] = {
        "from": message.from_email,
        "to": list(message.to),
        "subject": message.subject,
        "text": message.body,
        "tags": [{"name": RESEND_NOTIFICATION_TAG, "value": notification_tag}],
    }
    html = _html_part(message)
    if html is not None:
        payload["html"] = html
    if message.cc:
        payload["cc"] = list(message.cc)
    if message.bcc:
        payload["bcc"] = list(message.bcc)
    if message.reply_to:
        payload["reply_to"] = list(message.reply_to)
    headers = {str(k): str(v) for k, v in (message.extra_headers or {}).items()}
    if headers:
        payload["headers"] = headers
    return payload


def _error_name(response) -> str:
    try:
        body = response.json()
    except ValueError:
        return ""
    name = body.get("name") if isinstance(body, dict) else None
    # Resend's names are short snake_case words; anything else is dropped so
    # an unexpected body can never reach a log or a row through here.
    if isinstance(name, str) and name.replace("_", "").isalnum() and len(name) <= 64:
        return name
    return ""


def send(message, *, notification_tag: str, idempotency_key: str) -> str:
    """Send ``message`` and return Resend's email id.

    Raises ``ResendAPIError`` for anything but a 200 with an id. The
    Idempotency-Key makes a repeat of this same request (same row) a no-op at
    Resend rather than a second email."""
    try:
        response = requests.post(
            RESEND_API_URL,
            json=build_payload(message, notification_tag=notification_tag),
            headers={
                "Authorization": f"Bearer {settings.RESEND_API_KEY}",
                "Idempotency-Key": idempotency_key,
            },
            timeout=RESEND_API_TIMEOUT_SECONDS,
        )
    except requests.RequestException as exc:
        raise ResendAPIError(None, type(exc).__name__) from None
    if response.status_code != 200:
        raise ResendAPIError(response.status_code, _error_name(response))
    try:
        body = response.json()
    except ValueError:
        raise ResendAPIError(response.status_code, "unreadable_body") from None
    email_id = body.get("id") if isinstance(body, dict) else None
    if not isinstance(email_id, str) or not email_id or len(email_id) > 64:
        raise ResendAPIError(response.status_code, "no_email_id")
    return email_id
