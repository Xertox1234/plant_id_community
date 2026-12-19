"""
The old UserPlant route is retired (My Plants slice 4, web).

``plant-identification/plants/`` served the web's old "My Plants" page and its
"Save to My Collection" button. Both now use ``calendar/api/my-plants/``. The
``UserPlant`` model, its data and ``auth/me/collections/`` stay.
"""

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework.test import APIClient

User = get_user_model()


class UserPlantsRouteGoneTests(TestCase):
    def test_user_plants_route_is_gone(self):
        user = User.objects.create_user(
            username="plant_owner", email="owner@example.com", password="x" * 20
        )
        client = APIClient()
        client.force_authenticate(user=user)

        self.assertEqual(
            client.get("/api/v1/plant-identification/plants/").status_code, 404
        )
        self.assertEqual(
            client.post(
                "/api/v1/plant-identification/plants/", {"nickname": "x"}
            ).status_code,
            404,
        )
