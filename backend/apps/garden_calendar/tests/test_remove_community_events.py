"""0011 removes the old community events: ``wagtail_events`` replaced them.

The migration tests run inside the test's own transaction, not with
``django_db(transaction=True)``, which flushes Wagtail's seeded rows and
breaks later tests (docs/rules/testing.md). PostgreSQL rolls the table
changes back with everything else, so the schema is never left behind.
"""

from datetime import timedelta

import pytest
from apps.garden_calendar.models import Plant
from apps.users.constants import DELETED_ACCOUNT_REASON_SELF
from apps.users.deletion import erase_django_data, request_account_deletion
from django.contrib.auth import get_user_model
from django.db import connection
from django.db.migrations.executor import MigrationExecutor
from django.urls import resolve
from django.utils import timezone

pytestmark = pytest.mark.django_db

BEFORE = ("garden_calendar", "0010_myplantsaction")
AFTER = ("garden_calendar", "0011_remove_community_events")
TABLES = {"garden_calendar_communityevent", "garden_calendar_eventattendee"}


def _tables():
    return TABLES & set(connection.introspection.table_names())


def _migrate(target):
    executor = MigrationExecutor(connection)
    executor.migrate([target])
    return MigrationExecutor(connection).loader.project_state([target]).apps


def test_the_old_events_route_is_gone():
    # A path no app serves falls through to Wagtail's catch-all.
    assert resolve("/api/v1/calendar/api/events/").url_name == "wagtail_serve"


def test_both_tables_are_dropped():
    assert _tables() == set()


def test_going_back_recreates_empty_tables():
    old_apps = _migrate(BEFORE)

    assert _tables() == TABLES
    for model in ("CommunityEvent", "EventAttendee"):
        assert old_apps.get_model("garden_calendar", model).objects.count() == 0

    _migrate(AFTER)
    assert _tables() == set()


def test_the_migration_refuses_when_an_event_exists():
    old_apps = _migrate(BEFORE)
    host = get_user_model().objects.create_user(
        username="old-host", email="old-host@example.com"
    )
    Event = old_apps.get_model("garden_calendar", "CommunityEvent")
    event = Event.objects.create(
        organizer_id=host.pk,
        title="Plant swap",
        description="Bring cuttings.",
        event_type="plant_swap",
        start_datetime=timezone.now() + timedelta(days=3),
    )
    old_apps.get_model("garden_calendar", "EventAttendee").objects.create(
        event=event, user_id=host.pk
    )

    with pytest.raises(RuntimeError, match="1 events and 1 replies are still stored"):
        _migrate(AFTER)

    assert _tables() == TABLES
    assert Event.objects.filter(pk=event.pk).exists()


def test_an_account_can_still_be_erased():
    User = get_user_model()
    user = User.objects.create_user(username="leaver", email="leaver@example.com")
    plant = Plant.objects.create(
        owner=user, common_name="Pothos", planted_date=timezone.now().date()
    )

    record = request_account_deletion(user, DELETED_ACCOUNT_REASON_SELF)
    erase_django_data(record)

    assert not User.objects.filter(pk=user.pk).exists()
    assert not Plant.objects.filter(pk=plant.pk).exists()
