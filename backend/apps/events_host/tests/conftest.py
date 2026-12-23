"""Shared fixtures. Time is frozen, so the fixed 2027 dates stay upcoming and
every request in a test shares one rate-limit window."""

import pytest
from django.contrib.auth import get_user_model
from django.core.cache import cache
from freezegun import freeze_time
from rest_framework.test import APIClient


@pytest.fixture(autouse=True)
def clean_events_state(settings, tmp_path):
    """Rate-limit counters live in the shared cache: start and end empty."""
    settings.MEDIA_ROOT = str(tmp_path)
    cache.clear()
    with freeze_time("2027-04-20 12:00:00"):
        yield
    cache.clear()


@pytest.fixture
def make_user(db):
    def build(username, **fields):
        return get_user_model().objects.create_user(username=username, **fields)

    return build


@pytest.fixture
def client_for():
    def build(user=None):
        client = APIClient()
        if user is not None:
            client.force_authenticate(user)
        return client

    return build
