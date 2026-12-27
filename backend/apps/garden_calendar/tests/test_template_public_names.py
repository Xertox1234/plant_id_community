"""Real names stay out of the public seasonal template responses: other people
see usernames only (owner decision 2026-12-24)."""

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

from ..models import SeasonalTemplate


class SeasonalTemplatePublicNamesTest(TestCase):
    def test_signed_out_list_shows_the_username_only(self):
        author = get_user_model().objects.create_user(
            username="fern_host",
            email="host@example.com",
            first_name="Orgfirst",
            last_name="Orglast",
        )
        SeasonalTemplate.objects.create(
            name="Spring watering",
            description="Water more as days get longer.",
            task_type="watering",
            season="spring",
            hardiness_zones=["5a"],
            start_month=4,
            created_by=author,
        )

        response = APIClient().get("/api/v1/calendar/api/templates/")

        self.assertEqual(response.status_code, 200)
        (template,) = response.json()["results"]
        self.assertEqual(
            template["created_by"],
            {
                "uuid": str(author.uuid),
                "username": "fern_host",
                "avatar_thumbnail": None,
            },
        )
        body = response.content.decode()
        for name in ("Orgfirst", "Orglast"):
            self.assertNotIn(name, body)
