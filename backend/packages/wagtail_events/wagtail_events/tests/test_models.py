import re
import uuid
from datetime import UTC, datetime, timedelta

import pytest
from django.apps import apps
from django.contrib.auth import get_user_model
from django.core import checks
from django.core.exceptions import ValidationError
from django.db import IntegrityError, connection, transaction
from wagtail_events.models import Event, EventDate, EventReport
from wagtail_events.tests.factories import make_attendance, make_event

pytestmark = pytest.mark.django_db

User = get_user_model()


def _user(username="member"):
    return User.objects.create_user(username=username)


def _refused(write):
    with pytest.raises(IntegrityError), transaction.atomic():
        write()


def test_factory_stores_local_times_and_utc_dates():
    event = make_event()

    assert (event.first_start, event.first_end) == (
        "2027-05-01T09:00",
        "2027-05-01T13:00",
    )
    date = event.dates.get()
    assert date.starts_at == datetime(2027, 5, 1, 15, tzinfo=UTC)
    assert date.ends_at - date.starts_at == timedelta(hours=4)


def test_old_code_can_insert_a_date_without_the_columns_it_does_not_know():
    """While a deploy runs, the previous release still inserts dates, and it
    names none of the columns of migration 0002."""
    row = make_event().dates.get()
    new = {
        "cancelled_with_event",
        "place_changed_while_off",
        "time_changed_while_off",
    }
    columns = [
        field.column
        for field in EventDate._meta.concrete_fields
        if field.column not in new
    ]
    values = [getattr(row, column) for column in columns]
    row.delete()

    names = ", ".join(columns)
    places = ", ".join(["%s"] * len(columns))
    with connection.cursor() as cursor:
        cursor.execute(
            f"INSERT INTO wagtail_events_eventdate ({names}) VALUES ({places})", values
        )

    row = EventDate.objects.get()
    assert [getattr(row, name) for name in new] == [False] * 3


def test_save_sets_city_key_and_keeps_it_current():
    event = make_event(city="  Montréal ", region="QC")
    assert event.city_key == "CA|QC|montreal"

    event.city, event.region = "Laval", "QC"
    event.save(update_fields=["city", "region"])
    event.refresh_from_db()
    assert event.city_key == "CA|QC|laval"


def test_online_event_has_no_city_key():
    event = make_event(
        venue_name="",
        city="",
        region="",
        country="",
        online_url="https://example.com/live",
    )

    assert event.city_key == ""


def test_event_needs_venue_or_online_url():
    _refused(lambda: make_event(venue_name=""))


@pytest.mark.parametrize("field", ["online_url", "external_url"])
def test_links_must_be_http_or_https(field):
    event = make_event()
    setattr(event, field, "https://example.com/a")
    event.full_clean()

    setattr(event, field, "ftp://example.com/a")
    with pytest.raises(ValidationError) as error:
        event.full_clean()
    assert list(error.value.message_dict) == [field]


def test_one_date_per_local_day():
    date = make_event().dates.get()

    _refused(
        lambda: EventDate.objects.create(
            event=date.event,
            local_date=date.local_date,
            starts_at=date.starts_at + timedelta(hours=5),
            ends_at=date.ends_at + timedelta(hours=5),
        )
    )


@pytest.mark.parametrize("length", [timedelta(0), timedelta(hours=-1)])
def test_date_must_end_after_it_starts(length):
    date = make_event().dates.get()
    date.ends_at = date.starts_at + length

    _refused(date.save)


def test_one_reply_per_member_per_date():
    date = make_event().dates.get()
    member = _user()
    make_attendance(date, member)

    _refused(lambda: make_attendance(date, member, "not_attending"))


def test_one_open_report_per_member():
    event = make_event()
    member = _user()

    def report(**fields):
        return EventReport.objects.create(
            event=event, reporter=member, reason="spam", **fields
        )

    first = report()
    _refused(report)

    # Only the open one is unique: once resolved, the member may report again.
    first.status = "dismissed"
    first.save()
    report()


def test_deleting_host_keeps_event_with_null_host():
    host = _user("host")
    event = make_event(host, client_key=uuid.uuid4())

    host.delete()

    event.refresh_from_db()
    assert event.host is None


def test_client_key_is_unique_per_host_only():
    key = uuid.uuid4()
    host = _user("host")
    make_event(host, client_key=key)

    _refused(lambda: make_event(host, client_key=key))
    make_event(_user("other"), client_key=key)
    # Events whose hosts are gone never collide, and no key is not a key.
    make_event(client_key=key)
    make_event(client_key=key)
    make_event(host)
    make_event(host)


def test_slug_never_equals_plain_title():
    assert re.fullmatch(r"new-[a-z0-9]{6}", make_event(title="New").slug)
    assert re.fullmatch(r"event-[a-z0-9]{6}", make_event(title="🌱🌿").slug)


def test_slug_fits_its_column_and_survives_a_rename():
    event = make_event(title="x" * 120)
    slug = event.slug
    assert len(slug) == 120

    event.title = "Renamed"
    event.save()

    assert event.slug == slug
    assert Event.objects.get(pk=event.pk).slug == slug


def test_related_names_do_not_clash_with_garden_calendar():
    taken = {"organized_events", "event_attendances"}
    names = [
        field.remote_field.related_name
        for model in apps.get_app_config("wagtail_events").get_models()
        for field in model._meta.get_fields()
        if field.many_to_one and field.related_model is User
    ]

    assert {"hosted_events", "event_replies", "filed_event_reports"} <= set(names)
    assert not taken & set(names)
    # fields.E30x is a reverse accessor or query name clash with any installed app.
    errors = checks.run_checks(tags=[checks.Tags.models])
    assert [e for e in errors if str(e.id).startswith("fields.E30")] == []
