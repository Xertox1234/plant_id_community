"""Fixtures for the service tests. Time is frozen, so the fixed 2027 dates stay
upcoming whatever year the tests run in."""

from datetime import date

import pytest
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Permission
from freezegun import freeze_time
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.signals import event_changed
from wagtail_events.tests.factories import make_event
from wagtail_events.tests.media import local_media  # noqa: F401

NOW = "2027-04-20 12:00:00"
SATURDAYS = RepeatRule(1, (5,), date(2027, 5, 29))


@pytest.fixture
def clock():
    with freeze_time(NOW) as frozen:
        yield frozen


@pytest.fixture
def host(db):
    return get_user_model().objects.create_user(username="host")


@pytest.fixture
def attendee(db):
    return get_user_model().objects.create_user(username="attendee")


@pytest.fixture
def bare_staff(db):
    """Staff with no permission for events."""
    return get_user_model().objects.create_user(username="bare", is_staff=True)


@pytest.fixture
def staff(db):
    """Staff who may change events, in the admin as in the API."""
    user = get_user_model().objects.create_user(username="staff", is_staff=True)
    user.user_permissions.add(
        Permission.objects.get(
            content_type__app_label="wagtail_events", codename="change_event"
        )
    )
    return user


@pytest.fixture
def single(clock, host):
    """Saturday 1 May 2027, 09:00 to 13:00 in Edmonton (15:00 to 19:00 UTC)."""
    return make_event(host)


@pytest.fixture
def weekly_saturday(clock, host):
    """The same hours on 1, 8, 15, 22 and 29 May 2027."""
    return make_event(host, rule=SATURDAYS)


@pytest.fixture
def sent():
    """Every EventChange sent during the test."""
    changes = []

    def receive(sender, change, **kwargs):
        assert sender is Event
        changes.append(change)

    event_changed.connect(receive)
    yield changes
    event_changed.disconnect(receive)
