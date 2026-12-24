"""The member's two switches for event notices, and their unsubscribe list.

Email is asserted through ``EmailService.send_email``, the one door every
notice goes through, so the gates are proven by what reaches the outbox.
"""

import re
from urllib.parse import parse_qs, urlsplit

from allauth.account.models import EmailAddress
from apps.core.services.email_service import (
    SUPPRESSED_PREFERENCE,
    SUPPRESSED_UNVERIFIED,
    EmailService,
    EmailType,
)
from apps.users.email_unsubscribe import LISTS, make_token, stop_all_optional_email
from django.contrib.auth import get_user_model
from django.core import mail
from django.core.cache import cache
from django.db import connection
from django.test import TestCase, override_settings
from django.urls import reverse
from rest_framework.test import APIClient

User = get_user_model()

SITE = "https://houseplant-md.test"
LIST = "event_notice"


def _member(username="guest", *, verified=True):
    user = User.objects.create_user(username=username, email=f"{username}@example.com")
    if verified:
        EmailAddress.objects.create(
            user=user, email=user.email, verified=True, primary=True
        )
    return user


def _send_event_email(user):
    service = EmailService()
    sent = service.send_email(
        email_type=EmailType.EVENT_NOTICE,
        recipient=user,
        subject="Your event was cancelled",
        template_name="generic_notification",
    )
    return sent, service


class EventNoticePreferenceTest(TestCase):
    def test_both_on_by_default(self):
        user = _member()
        user.refresh_from_db()
        self.assertIs(user.event_push_notifications, True)
        self.assertIs(user.event_email_notifications, True)

    def test_profile_api_reads_and_updates_both(self):
        user = _member()
        client = APIClient()
        client.force_authenticate(user)
        fields = ("event_push_notifications", "event_email_notifications")
        data = client.get("/api/v1/auth/user/").data
        for field in fields:
            self.assertIs(data[field], True)

        for field in fields:
            response = client.patch(
                "/api/v1/auth/user/update/", {field: False}, format="json"
            )
            self.assertEqual(response.status_code, 200, response.data)

        user.refresh_from_db()
        data = client.get("/api/v1/auth/user/").data
        for field in fields:
            self.assertIs(getattr(user, field), False)
            self.assertIs(data[field], False)


@override_settings(SITE_URL=SITE, API_PUBLIC_URL="")
class EventNoticeEmailTest(TestCase):
    def test_event_email_ignores_the_forum_switch(self):
        user = _member()
        user.forum_notifications = False
        user.save(update_fields=["forum_notifications"])

        sent, _ = _send_event_email(user)

        self.assertTrue(sent)
        self.assertEqual([m.to for m in mail.outbox], [[user.email]])

    def test_event_email_off_when_its_own_switch_is_off(self):
        user = _member()
        user.event_email_notifications = False
        user.save(update_fields=["event_email_notifications"])

        sent, service = _send_event_email(user)

        self.assertFalse(sent)
        self.assertEqual(service.last_suppression_reason, SUPPRESSED_PREFERENCE)
        self.assertEqual(mail.outbox, [])

    def test_event_email_off_when_master_email_switch_is_off(self):
        user = _member()
        user.email_notifications = False
        user.save(update_fields=["email_notifications"])

        sent, service = _send_event_email(user)

        self.assertFalse(sent)
        self.assertEqual(service.last_suppression_reason, SUPPRESSED_PREFERENCE)
        self.assertEqual(mail.outbox, [])

    def test_event_email_needs_a_verified_address(self):
        unverified = _member("unverified", verified=False)
        verified = _member("verified")

        sent, service = _send_event_email(unverified)
        self.assertFalse(sent)
        self.assertEqual(service.last_suppression_reason, SUPPRESSED_UNVERIFIED)
        self.assertEqual(mail.outbox, [])

        sent, _ = _send_event_email(verified)
        self.assertTrue(sent)
        self.assertEqual([m.to for m in mail.outbox], [[verified.email]])


@override_settings(SITE_URL=SITE, API_PUBLIC_URL="")
class EventNoticeUnsubscribeTest(TestCase):
    def setUp(self):
        cache.clear()  # the per-IP rate limiter's counter lives in the cache
        self.user = _member()
        self.client = APIClient()

    def _post(self, name, token):
        response = self.client.post(
            reverse(f"v1:users:{name}"), {"token": token}, format="json"
        )
        self.assertEqual(response.status_code, 200, response.content)
        return response.data

    def test_unsubscribe_link_turns_off_event_email_only(self):
        _send_event_email(self.user)
        header = mail.outbox[0].extra_headers["List-Unsubscribe"]
        (url,) = re.findall(r"<([^>]+)>", header)
        token = parse_qs(urlsplit(url).query)["token"][0]

        check = self._post("email_unsubscribe_check", token)
        self.assertEqual(check["list"], LIST)
        self.assertEqual(
            check["label"],
            "Email when an event you're attending is cancelled or back on",
        )
        self.assertTrue(check["subscribed"])

        self.assertFalse(self._post("email_unsubscribe", token)["subscribed"])

        self.user.refresh_from_db()
        self.assertFalse(self.user.event_email_notifications)
        self.assertTrue(self.user.event_push_notifications)
        self.assertTrue(self.user.email_notifications)
        self.assertTrue(self.user.forum_notifications)

    def test_unsubscribe_does_not_leave_the_user_object_stale(self):
        LISTS[LIST].unsubscribe(self.user)

        self.assertFalse(self.user.event_email_notifications)
        self.assertFalse(LISTS[LIST].is_subscribed(self.user))

    def test_stop_all_covers_event_email(self):
        self._post("email_unsubscribe_all", make_token(self.user, LIST))
        self.user.refresh_from_db()

        sent, service = _send_event_email(self.user)

        self.assertFalse(sent)
        self.assertEqual(service.last_suppression_reason, SUPPRESSED_PREFERENCE)
        self.assertEqual(mail.outbox, [])
        self.assertIn("event email", LISTS["all_optional"].label)

    def test_stop_all_keeps_the_push_switch(self):
        stop_all_optional_email(self.user)

        self.user.refresh_from_db()
        self.assertTrue(self.user.event_push_notifications)


class PreviousReleaseTests(TestCase):
    def test_the_database_fills_the_switches_in_by_itself(self):
        """While a deploy runs, the old code still inserts accounts, and it
        names neither column (migration 0027)."""
        with connection.cursor() as cursor:
            cursor.execute(
                "SELECT column_name, column_default FROM information_schema.columns "
                "WHERE table_name = %s AND column_name = ANY(%s)",
                [
                    User._meta.db_table,
                    ["event_email_notifications", "event_push_notifications"],
                ],
            )
            defaults = dict(cursor.fetchall())
        self.assertEqual(
            defaults,
            {"event_email_notifications": "true", "event_push_notifications": "true"},
        )
