"""Real names stay out of the public community event responses: other people
see usernames only (owner decision 2026-12-24)."""

from datetime import timedelta

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from ..models import CommunityEvent, EventAttendee

User = get_user_model()


class CommunityEventPublicNamesTest(TestCase):
    def setUp(self):
        organizer = User.objects.create_user(
            username="fern_host",
            email="host@example.com",
            first_name="Orgfirst",
            last_name="Orglast",
        )
        attendee = User.objects.create_user(
            username="moss_guest",
            email="guest@example.com",
            first_name="Guestfirst",
            last_name="Guestlast",
        )
        start = timezone.now() + timedelta(days=3)
        self.event = CommunityEvent.objects.create(
            organizer=organizer,
            title="Plant swap",
            description="Bring cuttings.",
            event_type="plant_swap",
            start_datetime=start,
            end_datetime=start + timedelta(hours=2),
            privacy_level="public",
        )
        EventAttendee.objects.create(event=self.event, user=attendee, status="going")
        self.client = APIClient()

    def _assert_usernames_only(self, url, usernames):
        response = self.client.get(url)
        self.assertEqual(response.status_code, 200)
        body = response.content.decode()
        for username in usernames:
            self.assertIn(username, body)
        for name in ("Orgfirst", "Orglast", "Guestfirst", "Guestlast"):
            self.assertNotIn(name, body)

    def test_signed_out_list_shows_usernames_only(self):
        self._assert_usernames_only("/api/v1/calendar/api/events/", ["fern_host"])

    def test_signed_out_detail_shows_usernames_only(self):
        self._assert_usernames_only(
            f"/api/v1/calendar/api/events/{self.event.pk}/",
            ["fern_host", "moss_guest"],
        )
