"""Tracked email through Resend's HTTP API (todo 740).

Over SMTP, Resend reports Amazon SES's Message-ID, not ours, and never gives
back its own email id, so no webhook event could find its row (todo 733's
prod read). These tests pin the API path: the id is stored, an event links by
that id or by the uuid tag (also when it beats the API's answer), our headers
still go out, and a refusal marks the row failed with the outbox outcome the
SMTP policy would give.
"""

import base64
import json
import time
from unittest.mock import MagicMock, patch

import pytest
import requests
from apps.core import email_feedback, resend_api
from apps.core.constants import RESEND_API_URL, RESEND_NOTIFICATION_TAG
from apps.core.models import EmailNotification, EmailProviderEvent, EmailSuppression
from apps.core.services.email_service import EmailOutcome, EmailService, EmailType
from django.conf import settings as django_settings
from django.contrib.auth import get_user_model
from django.core import mail
from django.utils import timezone
from rest_framework.test import APIClient

# Forum email goes only to a verified address (audit 2026-11-24 F211).
pytestmark = [pytest.mark.django_db, pytest.mark.usefixtures("verified_accounts")]

User = get_user_model()

# Obviously fake values: 24 "z" bytes as a whsec_ secret, and a key name.
SECRET = "whsec_" + base64.b64encode(b"z" * 24).decode()  # pragma: allowlist secret
TEST_KEY = "re_test_not_a_real_key"  # pragma: allowlist secret
WEBHOOK = "/api/v1/email/webhooks/resend/"
EMAIL_ID = "4ef9a1c0-0000-4000-8000-000000000740"


@pytest.fixture
def api_on(settings):
    settings.RESEND_API_KEY = TEST_KEY
    settings.RESEND_WEBHOOK_SECRET = SECRET
    settings.SITE_URL = "https://web.example"
    settings.API_PUBLIC_URL = ""


def _response(status=200, body=None):
    response = MagicMock()
    response.status_code = status
    if isinstance(body, Exception):
        response.json.side_effect = body
    else:
        response.json.return_value = {"id": EMAIL_ID} if body is None else body
    return response


def _post_event(event_type, *, svix_id, email_id=EMAIL_ID, tags=None, to="r@x.com"):
    data = {
        "email_id": email_id,
        # SES's form, which is what Resend reports (todo 733): never ours.
        "message_id": "<0100019b-ses@email.amazonses.com>",
        "from": django_settings.DEFAULT_FROM_EMAIL,
        "to": [to],
    }
    if tags is not None:
        data["tags"] = tags
    body = json.dumps(
        {"type": event_type, "created_at": timezone.now().isoformat(), "data": data}
    ).encode()
    ts = str(int(time.time()))
    return APIClient().post(
        WEBHOOK,
        data=body,
        content_type="application/json",
        HTTP_SVIX_ID=svix_id,
        HTTP_SVIX_TIMESTAMP=ts,
        HTTP_SVIX_SIGNATURE=email_feedback.sign(
            SECRET, msg_id=svix_id, timestamp=ts, body=body
        ),
    )


def _send(service=None, recipient="r@x.com", email_type=EmailType.COMMUNITY_UPDATE):
    service = service or EmailService()
    ok = service.send_email(
        email_type=email_type,
        recipient=recipient,
        subject="Hello",
        template_name="generic_notification",
        context={"notification_title": "Hello", "notification_message": "Hi"},
    )
    return ok, service


def test_the_key_is_never_read_from_the_environment_under_tests():
    # A key in a local backend/.env must not send real mail from pytest.
    assert django_settings.RESEND_API_KEY == ""
    assert not resend_api.enabled()


@pytest.mark.usefixtures("api_on")
class TestApiSend:
    def test_the_returned_id_is_stored_and_the_row_is_sent(self):
        with patch.object(
            resend_api.requests, "post", return_value=_response()
        ) as post:
            ok, service = _send()
        assert ok and service.last_outcome == EmailOutcome.SENT
        row = EmailNotification.objects.get()
        assert (row.status, row.provider_email_id) == ("sent", EMAIL_ID)
        assert row.sent_at is not None
        assert mail.outbox == []  # not also sent over SMTP

        (url,), kwargs = post.call_args
        assert url == RESEND_API_URL
        assert kwargs["headers"]["Authorization"] == f"Bearer {TEST_KEY}"
        assert kwargs["headers"]["Idempotency-Key"] == f"hpmd-{row.uuid.hex}"
        assert kwargs["timeout"] > 0
        payload = kwargs["json"]
        assert payload["to"] == ["r@x.com"]
        assert payload["subject"] == "Hello"
        assert payload["html"] and payload["text"]
        assert payload["tags"] == [
            {"name": RESEND_NOTIFICATION_TAG, "value": row.uuid.hex}
        ]

    def test_our_message_id_and_list_unsubscribe_headers_still_go_out(self):
        user = User.objects.create_user(
            username="reader",
            email="reader@x.com",
            password="pw-unused-1234",  # pragma: allowlist secret
        )
        with patch.object(
            resend_api.requests, "post", return_value=_response()
        ) as post:
            ok, _ = _send(recipient=user, email_type=EmailType.FORUM_REPLY)
        assert ok
        headers = post.call_args.kwargs["json"]["headers"]
        row = EmailNotification.objects.get()
        assert headers["Message-ID"] == row.message_id
        assert "List-Unsubscribe" in headers

    def test_a_suppressed_address_is_never_posted(self):
        """The mailer's backstop still applies: an address suppressed after
        send_email's own check is dropped before the request."""
        EmailSuppression.objects.create(
            address_hash=email_feedback.address_hash("r@x.com"),
            reason=EmailSuppression.Reason.HARD_BOUNCE,
        )
        with patch.object(email_feedback, "is_suppressed", return_value=False):
            with patch.object(resend_api.requests, "post") as post:
                ok, service = _send()
        assert not ok and service.last_outcome == EmailOutcome.SUPPRESSED
        post.assert_not_called()
        assert not EmailNotification.objects.exists()

    def test_attachments_keep_the_smtp_path(self):
        with patch.object(resend_api.requests, "post") as post:
            ok = EmailService().send_email(
                email_type=EmailType.COMMUNITY_UPDATE,
                recipient="r@x.com",
                subject="Hello",
                template_name="generic_notification",
                context={"notification_title": "Hello", "notification_message": "Hi"},
                attachments=[("a.txt", "hi", "text/plain")],
            )
        assert ok
        post.assert_not_called()
        assert len(mail.outbox) == 1


@pytest.mark.usefixtures("api_on")
class TestApiFailure:
    @pytest.mark.parametrize(
        "outcome, expected",
        [
            (_response(500, {"name": "application_error"}), EmailOutcome.TRANSIENT),
            (_response(429, {"name": "rate_limit_exceeded"}), EmailOutcome.TRANSIENT),
            (_response(403, {"name": "invalid_api_key"}), EmailOutcome.TRANSIENT),
            (_response(422, {"name": "validation_error"}), EmailOutcome.PERMANENT),
            # Our sender, not this message: retry like an SMTP 5.7.x.
            (
                _response(422, {"name": "invalid_from_address"}),
                EmailOutcome.TRANSIENT,
            ),
            (_response(200, {"no": "id"}), EmailOutcome.TRANSIENT),
            (_response(200, ValueError("not json")), EmailOutcome.TRANSIENT),
            (requests.Timeout("slow"), EmailOutcome.TRANSIENT),
            (requests.ConnectionError("down"), EmailOutcome.TRANSIENT),
        ],
    )
    def test_a_refusal_marks_the_row_failed_with_the_outbox_outcome(
        self, outcome, expected
    ):
        kwargs = (
            {"side_effect": outcome}
            if isinstance(outcome, Exception)
            else {"return_value": outcome}
        )
        with patch.object(resend_api.requests, "post", **kwargs):
            ok, service = _send()
        assert not ok and service.last_outcome == expected
        row = EmailNotification.objects.get()
        assert row.status == "failed"
        assert row.provider_email_id == ""
        assert row.error_message.startswith("resend_api status=")

    def test_the_error_text_never_carries_the_response_body(self):
        body = {"name": "validation_error", "message": "Invalid `to`: r@x.com"}
        with patch.object(
            resend_api.requests, "post", return_value=_response(422, body)
        ):
            _send()
        assert "r@x.com" not in EmailNotification.objects.get().error_message

    def test_an_unexpected_error_name_is_dropped(self):
        body = {"name": "has spaces <and> r@x.com"}
        with patch.object(
            resend_api.requests, "post", return_value=_response(500, body)
        ):
            _send()
        assert EmailNotification.objects.get().error_message == (
            "resend_api status=500 name=-"
        )


@pytest.mark.usefixtures("api_on")
class TestEventLinking:
    def test_an_event_links_by_the_returned_email_id(self):
        with patch.object(resend_api.requests, "post", return_value=_response()):
            _send()
        _post_event(email_feedback.EVENT_DELIVERED, svix_id="d1")
        row = EmailNotification.objects.get()
        assert row.status == "delivered" and row.delivered_at is not None
        assert EmailProviderEvent.objects.get(svix_id="d1").notification == row

    def test_an_event_links_by_the_uuid_tag_alone(self):
        with patch.object(resend_api.requests, "post", return_value=_response()):
            _send()
        row = EmailNotification.objects.get()
        _post_event(
            email_feedback.EVENT_DELIVERED,
            svix_id="d2",
            email_id="some-other-id",
            tags={RESEND_NOTIFICATION_TAG: row.uuid.hex},
        )
        row.refresh_from_db()
        assert row.status == "delivered"

    def test_a_tagged_event_that_beats_the_response_keeps_its_status(self):
        """Delivered while the row is still pending: the send's own update
        must not pull it back to sent."""

        def deliver_first(*args, **kwargs):
            tag = kwargs["json"]["tags"][0]["value"]
            _post_event(
                email_feedback.EVENT_DELIVERED,
                svix_id="early",
                tags={RESEND_NOTIFICATION_TAG: tag},
            )
            return _response()

        with patch.object(resend_api.requests, "post", side_effect=deliver_first):
            ok, _ = _send()
        assert ok
        row = EmailNotification.objects.get()
        assert (row.status, row.provider_email_id) == ("delivered", EMAIL_ID)
        assert row.sent_at is not None
        assert EmailProviderEvent.objects.get(svix_id="early").notification == row

    def test_an_untagged_event_that_beats_the_response_is_linked_after(self):
        """Recorded with no row (no tag, id not stored yet), then linked once
        the send stores the id."""

        def deliver_first(*args, **kwargs):
            _post_event(email_feedback.EVENT_DELIVERED, svix_id="early")
            assert EmailProviderEvent.objects.get().notification is None
            return _response()

        with patch.object(resend_api.requests, "post", side_effect=deliver_first):
            _send()
        row = EmailNotification.objects.get()
        assert row.status == "delivered" and row.delivered_at is not None
        assert EmailProviderEvent.objects.get().notification == row


class TestTagParsing:
    def _parse(self, tags):
        return email_feedback.parse_event(
            {
                "type": "email.delivered",
                "created_at": "2026-12-18T10:00:00Z",
                "data": {"email_id": "x", "to": ["r@x.com"], "tags": tags},
            }
        )

    def test_the_documented_object_shape(self):
        value = "0" * 31 + "1"
        assert self._parse({RESEND_NOTIFICATION_TAG: value}).notification_tag == value

    def test_a_name_value_list_is_read_too(self):
        value = "0" * 31 + "2"
        tags = [{"name": "other", "value": "x"}]
        tags.append({"name": RESEND_NOTIFICATION_TAG, "value": value})
        assert self._parse(tags).notification_tag == value

    @pytest.mark.parametrize(
        "tags",
        [
            None,
            "a string",
            42,
            {RESEND_NOTIFICATION_TAG: "not-a-uuid"},
            {RESEND_NOTIFICATION_TAG: 7},
            {RESEND_NOTIFICATION_TAG: "a" * 500},
            [None, {"name": RESEND_NOTIFICATION_TAG}],
        ],
    )
    def test_another_shape_is_ignored_never_refused(self, tags):
        # The webhook is account-wide: another product's tags must not fail it.
        assert self._parse(tags).notification_tag == ""
