"""The web's tab-close care log: a CORS-simple form POST, CSRF still enforced.

The web sends the log it holds when a tab is hidden or closed with
``fetch(..., {keepalive: true})``. A keepalive request that needs a CORS
preflight (a JSON body, an ``X-CSRFToken`` header) is not reliably sent
cross-origin, and the web app and the API are on different origins in
production. So that one request is a CORS "simple" request: a form-encoded
body carrying ``activity`` and ``csrfmiddlewaretoken``, no custom header.

These tests pin that the API accepts it with no server change (DRF's default
``FormParser`` reads the body; Django's CSRF check reads the form field) and
that the CSRF check still refuses it without the token. Real cookie JWT
authentication and ``enforce_csrf_checks=True``: ``force_authenticate`` would
skip the authenticator, and with it the CSRF check.
"""

import pytest
from apps.garden_calendar.models import CareLog
from apps.garden_calendar.services.my_plants import create_plant
from apps.users.constants import LEGAL_POLICY_VERSION
from django.contrib.auth import get_user_model
from django.test import override_settings
from rest_framework.test import APIClient
from rest_framework_simplejwt.tokens import RefreshToken

pytestmark = pytest.mark.django_db

BASE = "/api/v1/calendar/api/my-plants/"
FORM = "application/x-www-form-urlencoded"
# The web app's origin in production is not the API's: the browser sends it
# in ``Origin`` with the cross-origin keepalive POST.
WEB_ORIGIN = "https://web.example.test"


@pytest.fixture
def user():
    u = get_user_model().objects.create_user(
        username="unload-owner", email="unload-owner@example.com", password="x" * 16
    )
    u.policy_version_accepted = LEGAL_POLICY_VERSION
    u.save(update_fields=["policy_version_accepted"])
    return u


@pytest.fixture
def cookie_client(user):
    client = APIClient(enforce_csrf_checks=True)
    client.cookies["access_token"] = str(RefreshToken.for_user(user).access_token)
    return client


def _csrf_token(client: APIClient) -> str:
    response = client.get("/api/csrf/")
    assert response.status_code == 200
    return response.json()["csrfToken"]


def test_form_encoded_log_with_the_token_is_accepted(cookie_client, user):
    plant = create_plant(user, "Monstera")
    token = _csrf_token(cookie_client)

    response = cookie_client.post(
        f"{BASE}{plant.uuid}/log/",
        data=f"activity=watering&csrfmiddlewaretoken={token}",
        content_type=FORM,
    )

    assert response.status_code == 201, response.content
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1


def test_form_encoded_log_without_the_token_is_refused(cookie_client, user):
    plant = create_plant(user, "Monstera")
    _csrf_token(cookie_client)  # the cookie is set; the form field is not

    response = cookie_client.post(
        f"{BASE}{plant.uuid}/log/", data="activity=watering", content_type=FORM
    )

    assert response.status_code == 403
    assert not CareLog.objects.filter(plant=plant).exists()


@override_settings(CSRF_TRUSTED_ORIGINS=[WEB_ORIGIN])
def test_cross_origin_log_from_the_trusted_web_origin_is_accepted(cookie_client, user):
    plant = create_plant(user, "Monstera")
    token = _csrf_token(cookie_client)

    response = cookie_client.post(
        f"{BASE}{plant.uuid}/log/",
        data=f"activity=watering&csrfmiddlewaretoken={token}",
        content_type=FORM,
        secure=True,
        HTTP_ORIGIN=WEB_ORIGIN,
    )

    assert response.status_code == 201, response.content
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1


@override_settings(CSRF_TRUSTED_ORIGINS=[WEB_ORIGIN])
def test_cross_origin_log_from_an_untrusted_origin_is_refused_even_with_the_token(
    cookie_client, user
):
    plant = create_plant(user, "Monstera")
    token = _csrf_token(cookie_client)

    response = cookie_client.post(
        f"{BASE}{plant.uuid}/log/",
        data=f"activity=watering&csrfmiddlewaretoken={token}",
        content_type=FORM,
        secure=True,
        HTTP_ORIGIN="https://untrusted.example.test",
    )

    assert response.status_code == 403
    assert not CareLog.objects.filter(plant=plant).exists()
