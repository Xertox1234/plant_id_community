"""Test factories. They write rows directly: tests of the models and the read
API must not depend on the write services."""

from datetime import UTC, datetime, timedelta
from zoneinfo import ZoneInfo

from wagtail_events.models import Attendance, Event, EventCategory, EventDate


def make_category(name="Market", slug="market", **fields):
    category, _ = EventCategory.objects.get_or_create(
        slug=slug, defaults={"name": name, **fields}
    )
    return category


def make_event(
    host=None, *, start="2027-05-01T09:00", hours=4, tz="America/Edmonton", **fields
):
    """A single (non-repeating) in-person event with its one date. ``start`` is
    local wall time in ``tz``; ``hours`` is added on the wall clock."""
    first_start = datetime.fromisoformat(start)
    first_end = first_start + timedelta(hours=hours)
    values = {
        "title": "Spring plant market",
        "venue_name": "Community hall",
        "city": "Calgary",
        "region": "AB",
        "country": "CA",
        **fields,
    }
    if "category" not in values:
        values["category"] = make_category()
    event = Event.objects.create(
        host=host,
        timezone=tz,
        first_start=first_start.isoformat(timespec="minutes"),
        first_end=first_end.isoformat(timespec="minutes"),
        **values,
    )
    zone = ZoneInfo(tz)
    EventDate.objects.create(
        event=event,
        local_date=first_start.date(),
        starts_at=first_start.replace(tzinfo=zone).astimezone(UTC),
        ends_at=first_end.replace(tzinfo=zone).astimezone(UTC),
    )
    return event


def make_attendance(event_date, user, status="attending"):
    return Attendance.objects.create(event_date=event_date, user=user, status=status)
