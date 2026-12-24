"""Shared fixtures. Time is frozen, so the fixed 2027 dates stay upcoming and
every request in a test shares one rate-limit window."""

from unittest.mock import patch

import pytest
from django.contrib.auth import get_user_model
from django.core.cache import cache
from freezegun import freeze_time
from rest_framework.test import APIClient
from wagtail_events.tests.media import local_media  # noqa: F401


@pytest.fixture(autouse=True)
def clean_events_state(local_media):  # noqa: F811
    """Rate-limit counters live in the shared cache: start and end empty."""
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


@pytest.fixture(autouse=True)
def run_event_tasks_inline():
    """``.delay`` runs the task in-process, retries included: tests have no
    worker and must never publish to a broker."""
    from apps.events_host import tasks

    patches = [
        patch.object(
            task,
            "delay",
            side_effect=lambda *a, _t=task, **kw: _t.apply(args=a, kwargs=kw),
        )
        for task in (
            tasks.send_event_push_batch,
            tasks.send_event_push_to_device,
            tasks.send_event_web_push_batch,
            tasks.send_event_email_batch,
        )
    ]
    for each in patches:
        each.start()
    yield
    for each in patches:
        each.stop()
