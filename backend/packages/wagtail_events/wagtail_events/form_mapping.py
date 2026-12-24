"""How a form of an event's inputs maps to the services and back, for the API
and the admin: the values an edit form starts from, the ``EventData`` it
submits, what to say when a service refuses it and which input to name. No
REST framework here: the admin works without it."""

from datetime import date, datetime, time, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from django.utils import timezone
from django.utils.translation import gettext_lazy as _

from .models import Event
from .recurrence import RepeatRule
from .services import DETAIL_FIELDS, EventData, EventError

# What a member is shown for each code.
MESSAGES = {
    "invalid": _("Check this value."),
    "required": _("This is needed unless the event lasts all day."),
    "in_past": _("This is in the past."),
    "too_far_ahead": _("This is too far ahead."),
    "end_before_start": _("The end must be after the start."),
    "too_long": _("The event is too long."),
    "repeat_end_missing": _("Say when the repeat ends."),
    "repeat_too_long": _("An event can repeat for up to a year."),
    "first_date_not_in_rule": _("The first date is not one of the repeat days."),
    "unknown_timezone": _("Unknown time zone."),
    "not_live": _("This event has been cancelled or removed."),
    "already_started": _("This has already started."),
    "event_over": _("This event is over."),
    "date_cancelled": _("This date is cancelled."),
    "date_over": _("This date is over."),
    "not_cancelled": _("This is not cancelled."),
    "event_cancelled": _("Put the event back on first."),
    "not_in_schedule": _("That day is no longer in the schedule."),
    "edit_event_instead": _("Change the event's own times instead."),
    "all_day_event": _("An all-day event has no times to change."),
    "daily_limit": _("You have created too many events today."),
    "own_event": _("You cannot report your own event."),
}
# The services' field names that the API's inputs spell differently. ``start``
# and ``end`` each stand for two inputs; see ``input_name``.
INPUT_NAMES = {
    "start": "start_date",
    "end": "end_date",
    "until": "repeat.until",
    "interval": "repeat.interval",
    "weekdays": "repeat.weekdays",
}


def form_values(event: Event) -> dict[str, Any]:
    """The event's own start and end as the form holds them. The inverse of the
    dates and times in ``event_data``."""
    start = datetime.fromisoformat(event.first_start)
    end = datetime.fromisoformat(event.first_end)
    if event.all_day:
        # Stored to midnight after the last day; a minute back is that day.
        end -= timedelta(minutes=1)
    return {
        "start_date": start.date(),
        "start_time": None if event.all_day else start.time(),
        "end_date": end.date(),
        "end_time": None if event.all_day else end.time(),
    }


def stored_values(event: Event) -> dict[str, Any]:
    """A saved event in the shape of a validated ``EventInputSerializer``."""
    repeat = None
    if event.repeat_interval:
        repeat = {
            "interval": event.repeat_interval,
            "weekdays": event.repeat_weekdays,
            "until": event.repeat_until,
        }
    return {
        **{name: getattr(event, name) for name in DETAIL_FIELDS},
        "category": event.category,
        "timezone": event.timezone,
        "repeat": repeat,
        **form_values(event),
    }


def event_data(values: dict[str, Any]) -> EventData:
    """What the services take, from the form's values."""
    start_date, end_date = values["start_date"], values["end_date"]
    if values.get("all_day"):
        if end_date == date.max:  # There is no midnight after it.
            raise EventError("too_far_ahead", "end")
        start = datetime.combine(start_date, time.min)
        end = datetime.combine(end_date + timedelta(days=1), time.min)
    else:
        for name in ("start_time", "end_time"):
            if values.get(name) is None:
                raise EventError("required", name)
        start = datetime.combine(start_date, values["start_time"])
        end = datetime.combine(end_date, values["end_time"])

    rule = None
    repeat = values.get("repeat")
    if repeat is not None:
        rule = RepeatRule(
            repeat["interval"],
            tuple(repeat["weekdays"]),
            repeat.get("until"),
        )
    return EventData(
        category=values["category"],
        timezone=values["timezone"],
        start=start,
        end=end,
        rule=rule,
        **{
            name: values[name]
            for name in DETAIL_FIELDS
            if name in values and name != "category"
        },
    )


def input_name(
    error: EventError, data: EventData | None, stored: dict[str, Any] | None
) -> str | None:
    """The API's name for the input to correct. ``data`` is the form that was
    judged and ``stored``, for an edit, the values it replaces. Never raises,
    whatever the form holds."""
    if error.field is None:
        return None
    if data is None or error.field not in ("start", "end", "until"):
        return INPUT_NAMES.get(error.field, error.field)
    part = error.field
    if stored is not None:
        dates, times = _changed(data, stored)
        moved = dates | times
        all_day_switched = data.all_day != stored["all_day"]
        if (
            error.code == "in_past"
            and data.timezone != stored["timezone"]
            and not moved
            and not all_day_switched
            and _rule(data) == _stored_rule(stored)
        ):
            return "timezone"
        if part == "end" and "end" not in moved and "start" in moved:
            part = "start"  # The end stayed; the start ran into it.
        if part in times and part not in dates:
            return f"{part}_time"
        if part in dates and part not in times:
            return f"{part}_date"
        if part == "start" and not moved and all_day_switched:
            return "all_day"
    if part == "until":
        return INPUT_NAMES[part]
    if part == "end" and not data.all_day:
        # Which of the two is wrong on a new form, or when both changed.
        if error.code == "end_before_start" and data.start.date() == data.end.date():
            return "end_time"
        # "In the past" is only said once the zone has been loaded.
        if error.code == "in_past" and data.end.date() == _today(data.timezone):
            return "end_time"
    return f"{part}_date"


def _today(zone: str) -> date:
    return timezone.now().astimezone(ZoneInfo(zone)).date()


def _rule(data: EventData) -> tuple | None:
    rule = data.rule
    if rule is None:
        return None
    return (rule.interval, set(rule.weekdays), rule.until)


def _stored_rule(stored: dict[str, Any]) -> tuple | None:
    repeat = stored["repeat"]
    return repeat and (repeat["interval"], set(repeat["weekdays"]), repeat["until"])


def _changed(data: EventData, stored: dict[str, Any]) -> tuple[set[str], set[str]]:
    """Which of "start" and "end" have another date, and which another time."""
    dates, times = set(), set()
    for part, moment in (("start", data.start), ("end", data.end)):
        if data.all_day and part == "end":
            moment -= timedelta(minutes=1)  # As ``form_values`` reads it.
        if moment.date() != stored[f"{part}_date"]:
            dates.add(part)
        # An all-day form has no times.
        minute = moment.time().replace(second=0, microsecond=0)
        if not data.all_day and minute != stored[f"{part}_time"]:
            times.add(part)
    return dates, times
