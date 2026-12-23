"""Test factories. They write rows directly: tests of the models and the read
API must not depend on the write services."""

from dataclasses import fields
from datetime import datetime, timedelta

from wagtail_events.models import Attendance, Event, EventCategory, EventDate
from wagtail_events.recurrence import RepeatRule, expand
from wagtail_events.services import EventData


def make_category(name=None, slug="market", **fields):
    name = name or slug.replace("-", " ").capitalize()
    category, _ = EventCategory.objects.get_or_create(
        slug=slug, defaults={"name": name, **fields}
    )
    return category


def make_event(
    host=None,
    *,
    start="2027-05-01T09:00",
    hours=4,
    tz="America/Edmonton",
    rule: RepeatRule | None = None,
    **fields,
):
    """An in-person event with its dates: one, or every date of ``rule``.
    ``start`` is local wall time in ``tz``; ``hours`` is added on the wall
    clock."""
    first_start = datetime.fromisoformat(start)
    first_end = first_start + timedelta(hours=hours)
    values = {
        "title": "Spring plant market",
        "venue_name": "Community hall",
        "city": "Calgary",
        "region": "AB",
        "country": "CA",
        "repeat_interval": rule.interval if rule else 0,
        "repeat_weekdays": list(rule.weekdays) if rule else [],
        "repeat_until": rule.until if rule else None,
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
    EventDate.objects.bulk_create(
        EventDate(
            event=event,
            local_date=row.local_date,
            starts_at=row.starts_at,
            ends_at=row.ends_at,
        )
        for row in expand(first_start, first_end, tz, rule)
    )
    return event


def make_attendance(event_date, user, status="attending"):
    return Attendance.objects.create(event_date=event_date, user=user, status=status)


def event_data(event, **changes):
    """The event's stored values as EventData, with ``changes`` on top."""
    values = {
        field.name: getattr(event, field.name)
        for field in fields(EventData)
        if field.name not in ("start", "end", "rule")
    }
    values["start"] = datetime.fromisoformat(event.first_start)
    values["end"] = datetime.fromisoformat(event.first_end)
    values["rule"] = (
        RepeatRule(
            event.repeat_interval, tuple(event.repeat_weekdays), event.repeat_until
        )
        if event.repeat_interval
        else None
    )
    return EventData(**{**values, **changes})
