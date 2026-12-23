"""Every write to the events data, for the API, the admin and the host app.

Each function runs in one transaction. It locks the event row first, then its
dates, and decides on the locked rows, never on the instance it was given; the
returned instance is the saved one. A row deleted in the meantime raises the
model's ``DoesNotExist``.

Whoever calls these has already checked permission. ``actor`` is recorded, not
checked.

"Upcoming" means a date that has not ended. ``update_event`` never moves,
cancels, revives or deletes a started date of a repeating event; cancelling
and removing reach every upcoming date.
"""

import uuid
from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass, fields, replace
from datetime import datetime, time, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.core.exceptions import ValidationError
from django.db import models, transaction
from django.utils import timezone

from .conf import get_setting
from .models import Attendance, Event, EventCategory, EventDate, EventReport
from .places import COUNTRIES, REGIONS
from .recurrence import Occurrence, RepeatRule, ScheduleError, expand, occurrence
from .signals import ChangeKind, DateChange, EventChange, event_changed

MAX_YEARS_AHEAD = 5
PLACE_FIELDS = ("venue_name", "address", "city", "region", "country", "online_url")
# The EventData fields that are saved as they are; the rest are the schedule.
DETAIL_FIELDS = (
    "title",
    "description",
    "category",
    *PLACE_FIELDS,
    "external_url",
    "all_day",
)


class EventError(Exception):
    """A write the caller can explain to the member: ``code`` says what is
    wrong and ``field`` names the input to correct, if there is one."""

    def __init__(self, code: str, field: str | None = None) -> None:
        super().__init__(code if field is None else f"{code}: {field}")
        self.code = code
        self.field = field


class DailyLimitReached(EventError):
    def __init__(self) -> None:
        super().__init__("daily_limit")


@dataclass(frozen=True, kw_only=True)
class EventData:
    """What a host may edit. The cover image is not here: it has its own
    upload."""

    title: str
    category: EventCategory
    timezone: str
    start: datetime  # naive local wall times in ``timezone``
    end: datetime
    rule: RepeatRule | None = None
    description: str = ""
    venue_name: str = ""
    address: str = ""
    city: str = ""
    region: str = ""
    country: str = ""
    online_url: str = ""
    external_url: str = ""
    all_day: bool = False


# --- Events -----------------------------------------------------------------


@transaction.atomic
def create_event(
    host, data: EventData, *, client_key: uuid.UUID | None = None
) -> tuple[Event, bool]:
    """The event and whether this call created it. A ``client_key`` the host
    has used before returns that first event unchanged."""
    # One create at a time per host, so parallel requests cannot pass the limit
    # or use one key twice.
    host = get_user_model().objects.select_for_update().get(pk=host.pk)
    if client_key is not None:
        existing = Event.objects.filter(host=host, client_key=client_key).first()
        if existing is not None:
            return existing, False

    now = timezone.now()
    recent = Event.objects.filter(host=host, created_at__gt=now - timedelta(hours=24))
    if recent.count() >= get_setting("CREATE_DAILY_LIMIT"):
        raise DailyLimitReached

    data = _normalised(data)
    occurrences = _occurrences(data, now)
    event = Event(host=host, client_key=client_key)
    _set_details(event, data)
    _set_schedule(event, data)
    event.save()
    _create_dates(event, occurrences)
    return event, True


@transaction.atomic
def update_event(event: Event, data: EventData, *, actor) -> Event:
    event = _lock_live_event(event.pk)
    now = timezone.now()
    data = _normalised(data)
    old_place = _place(event)
    _set_details(event, data)
    place_changed = _place(event) != old_place

    changes: list[DateChange] = []
    time_changed = False
    if _schedule(data) != _stored_schedule(event):
        changes, time_changed = _reschedule(event, data, now)
    event.save()

    if place_changed:
        told = {change.date_id for change in changes}
        rows = _lock_dates(event, ends_at__gt=now, cancelled_at=None)
        attending = _attending_user_ids(rows)
        changes += [
            _date_change(row, ChangeKind.CHANGED, row.starts_at, attending)
            for row in rows
            if row.pk not in told
        ]
    _send(event, actor, changes, place_changed=place_changed, time_changed=time_changed)
    return event


@transaction.atomic
def cancel_event(event: Event, *, actor) -> Event:
    return _cancel_event(_lock_live_event(event.pk), actor)


@transaction.atomic
def remove_event(event: Event, *, actor) -> Event:
    """Staff take an event down, whatever its status. Its open reports are
    resolved as "removed"."""
    event = _lock_event(event.pk)
    now = timezone.now()
    event.status = Event.REMOVED
    event.save(update_fields=["status", "updated_at"])
    event.reports.filter(status=EventReport.OPEN).update(
        status=EventReport.REMOVED, resolved_by=actor, resolved_at=now
    )
    _cancel_upcoming_dates(event, ChangeKind.REMOVED, actor, now)
    return event


# --- One date ---------------------------------------------------------------


@transaction.atomic
def update_date(
    event_date: EventDate,
    *,
    start_time: time | None,
    end_time: time | None,
    note: str | None,
    actor,
) -> EventDate:
    """Change the local times or the note of one date. ``None`` leaves a value
    as it is, and so do times equal to the current ones. An end at or before
    the start is on the next day."""
    event, row = _lock_event_and_date(event_date)
    now = timezone.now()
    if row.cancelled_at is not None:
        raise EventError("date_cancelled")

    zone = ZoneInfo(event.timezone)
    old_start = row.starts_at.astimezone(zone).time()
    old_end = row.ends_at.astimezone(zone).time()
    new_start = old_start if start_time is None else _to_minute(start_time)
    new_end = old_end if end_time is None else _to_minute(end_time)
    time_changed = (new_start, new_end) != (old_start, old_end)
    old_starts_at = row.starts_at
    if time_changed:
        field = "start_time" if new_start != old_start else "end_time"
        if not event.repeat_interval:
            raise EventError("edit_event_instead", field)
        if row.starts_at <= now:
            raise EventError("already_started", field)
        start = datetime.combine(row.local_date, new_start)
        end = datetime.combine(row.local_date, new_end)
        if end <= start:
            end += timedelta(days=1)
        moved = occurrence(start, end, event.timezone)
        if moved.ends_at <= now:
            raise EventError("in_past", "end_time")
        row.starts_at, row.ends_at = moved.starts_at, moved.ends_at
        row.time_overridden = True

    if note is not None and note.strip() != row.note:
        if row.ends_at <= now:
            raise EventError("date_over", "note")
        row.note = _clean_text("note", note)
        _check_fields(row, ("note",))
    row.save()

    if time_changed:
        attending = _attending_user_ids([row])
        change = _date_change(row, ChangeKind.CHANGED, old_starts_at, attending)
        _send(event, actor, [change], time_changed=True)
    return row


@transaction.atomic
def cancel_date(event_date: EventDate, *, actor) -> EventDate:
    """Cancel one date of a repeating event. An event that does not repeat is
    its one date, so the whole event is cancelled."""
    event, row = _lock_event_and_date(event_date)
    now = timezone.now()
    if row.cancelled_at is not None:
        raise EventError("date_cancelled")
    if row.ends_at <= now:
        raise EventError("date_over")
    # An event that used to repeat may still have an older date under way,
    # which is not the event's own.
    if not event.repeat_interval and row.local_date == _first_start(event).date():
        _cancel_event(event, actor)
        row.refresh_from_db()
        return row
    _cancel_dates(event, [row], ChangeKind.CANCELLED, actor, now)
    return row


# --- Replies ----------------------------------------------------------------


@transaction.atomic
def set_attendance(event_date: EventDate, user, status: str) -> Attendance:
    row = _lock_date_open_for_replies(event_date)
    if status not in dict(Attendance.STATUS_CHOICES):
        raise EventError("invalid", "status")
    reply, _ = Attendance.objects.update_or_create(
        event_date=row, user=user, defaults={"status": status}
    )
    return reply


@transaction.atomic
def clear_attendance(event_date: EventDate, user) -> None:
    row = _lock_date_open_for_replies(event_date)
    row.attendances.filter(user=user).delete()


# --- Reports ----------------------------------------------------------------


@transaction.atomic
def file_report(
    event: Event, reporter, *, reason: str, detail: str
) -> tuple[EventReport, bool]:
    """The member's open report on this event and whether this call created it.
    One they already have is returned unchanged. Works on a cancelled event
    too."""
    event = _lock_event(event.pk)
    if event.status == Event.REMOVED:
        raise EventError("not_live")
    existing = event.reports.filter(reporter=reporter, status=EventReport.OPEN).first()
    if existing is not None:
        return existing, False
    report = EventReport(
        event=event,
        reporter=reporter,
        reason=reason,
        detail=_clean_text("detail", detail),
    )
    _check_fields(report, ("reason", "detail"))
    report.save()
    return report, True


@transaction.atomic
def dismiss_report(report: EventReport, *, actor) -> None:
    """Close an open report without acting on the event. A report that is
    already resolved keeps its outcome."""
    _lock_event(report.event_id)
    EventReport.objects.filter(pk=report.pk, status=EventReport.OPEN).update(
        status=EventReport.DISMISSED, resolved_by=actor, resolved_at=timezone.now()
    )


# --- Locks ------------------------------------------------------------------


def _lock_event(pk: int) -> Event:
    return Event.objects.select_for_update().get(pk=pk)


def _lock_live_event(pk: int) -> Event:
    event = _lock_event(pk)
    if event.status != Event.LIVE:
        raise EventError("not_live")
    return event


def _lock_dates(event: Event, **filters) -> list[EventDate]:
    rows = EventDate.objects.select_for_update().filter(event=event, **filters)
    return list(rows.order_by("starts_at", "pk"))


def _lock_event_and_date(event_date: EventDate) -> tuple[Event, EventDate]:
    event = _lock_live_event(event_date.event_id)
    row = EventDate.objects.select_for_update().get(pk=event_date.pk, event=event)
    return event, row


def _lock_date_open_for_replies(event_date: EventDate) -> EventDate:
    _, row = _lock_event_and_date(event_date)
    if row.cancelled_at is not None:
        raise EventError("date_cancelled")
    if row.ends_at <= timezone.now():
        raise EventError("date_over")
    return row


# --- Checking input ---------------------------------------------------------


def _to_minute(moment):
    return moment.replace(second=0, microsecond=0)


def _clean_text(field: str, value: str) -> str:
    value = value.strip()
    # PostgreSQL stores neither NUL nor half a surrogate pair; both can arrive
    # in JSON, and would otherwise fail in the database driver.
    if any(char == "\x00" or "\ud800" <= char <= "\udfff" for char in value):
        raise EventError("invalid", field)
    return value


def _check_fields(instance: models.Model, names: Iterable[str]) -> None:
    """The model's own field checks, for ``names`` only."""
    checked = [instance._meta.get_field(name) for name in names]
    for field in checked:
        # Django enforces a TextField's max_length in forms only.
        limit = getattr(field, "max_length", None)
        if isinstance(field, models.TextField) and limit is not None:
            if len(getattr(instance, field.name)) > limit:
                raise EventError("invalid", field.name)
    others = {field.name for field in instance._meta.fields} - {
        field.name for field in checked
    }
    try:
        instance.clean_fields(exclude=others)
    except ValidationError as error:
        raise EventError("invalid", next(iter(error.message_dict))) from error


def _normalised(data: EventData) -> EventData:
    """The input as it will be compared and stored: text stripped, times to the
    minute, weekdays in order."""
    text: dict[str, Any] = {
        field.name: _clean_text(field.name, getattr(data, field.name))
        for field in fields(data)
        if field.type is str and field.name != "timezone"
    }
    rule = data.rule
    if rule is not None:
        if rule.interval not in (1, 2):
            raise EventError("invalid", "interval")
        if not rule.weekdays or not set(rule.weekdays) <= set(range(7)):
            raise EventError("invalid", "weekdays")
        rule = replace(rule, weekdays=tuple(sorted(set(rule.weekdays))))
    return replace(
        data,
        **text,
        timezone=data.timezone.strip(),
        start=_to_minute(data.start),
        end=_to_minute(data.end),
        rule=rule,
    )


def _check_place(event: Event) -> None:
    if not event.venue_name and not event.online_url:
        raise EventError("invalid", "venue_name")
    # An online event may leave the place out, but not give half of one: the
    # city filter is built from all three.
    if not (event.venue_name or event.city or event.region or event.country):
        return
    if not event.city:
        raise EventError("invalid", "city")
    if event.country not in COUNTRIES:
        raise EventError("invalid", "country")
    if event.region not in REGIONS[event.country]:
        raise EventError("invalid", "region")


def _set_details(event: Event, data: EventData) -> None:
    for name in DETAIL_FIELDS:
        setattr(event, name, getattr(data, name))
    _check_fields(event, DETAIL_FIELDS)
    _check_place(event)


def _place(event: Event) -> tuple[str, ...]:
    return tuple(getattr(event, name) for name in PLACE_FIELDS)


# --- The schedule -----------------------------------------------------------


def _first_start(event: Event) -> datetime:
    return datetime.fromisoformat(event.first_start)


def _schedule(data: EventData) -> tuple:
    rule = data.rule
    return (
        data.start,
        data.end,
        data.timezone,
        (rule.interval, rule.weekdays, rule.until) if rule else None,
    )


def _stored_schedule(event: Event) -> tuple:
    """The event's schedule in the shape of ``_schedule``. Values are compared,
    not text, so a text edit never counts as a schedule change."""
    rule = (
        event.repeat_interval,
        tuple(sorted(set(event.repeat_weekdays))),
        event.repeat_until,
    )
    return (
        _first_start(event),
        datetime.fromisoformat(event.first_end),
        event.timezone,
        rule if event.repeat_interval else None,
    )


def _set_schedule(event: Event, data: EventData) -> None:
    event.first_start = data.start.isoformat(timespec="minutes")
    event.first_end = data.end.isoformat(timespec="minutes")
    event.timezone = data.timezone
    event.repeat_interval = data.rule.interval if data.rule else 0
    event.repeat_weekdays = list(data.rule.weekdays) if data.rule else []
    event.repeat_until = data.rule.until if data.rule else None


def _occurrences(
    data: EventData, now: datetime, *, may_be_over: bool = False
) -> list[Occurrence]:
    """Every occurrence of a normalised schedule that is within bounds."""
    # Computed on 28 February when today is 29 February.
    latest_day = min(now.day, 28) if now.month == 2 else now.day
    latest = now.replace(year=now.year + MAX_YEARS_AHEAD, day=latest_day)
    # A rough check first: expand() overflows at the ends of the calendar.
    if data.start.year > latest.year + 1:
        raise EventError("too_far_ahead", "start")
    if data.start.year < now.year - 2:
        raise EventError("in_past", "start")
    try:
        occurrences = expand(data.start, data.end, data.timezone, data.rule)
    except ScheduleError as error:
        raise EventError(error.code, _schedule_field(error.code, data)) from error
    if occurrences[0].starts_at > latest:
        raise EventError("too_far_ahead", "start")
    if occurrences[-1].ends_at <= now and not may_be_over:
        raise EventError("in_past", "until" if data.rule else "end")
    return occurrences


def _schedule_field(code: str, data: EventData) -> str:
    # Also the code for a repeat that ends before the first date.
    if code == "end_before_start":
        return "end" if data.end <= data.start else "until"
    return {
        "too_long": "end",
        "repeat_end_missing": "until",
        "repeat_too_long": "until",
        "first_date_not_in_rule": "start",
        "unknown_timezone": "timezone",
    }[code]


def _create_dates(event: Event, occurrences: Iterable[Occurrence]) -> None:
    EventDate.objects.bulk_create(
        EventDate(
            event=event,
            local_date=new.local_date,
            starts_at=new.starts_at,
            ends_at=new.ends_at,
        )
        for new in occurrences
    )


def _reschedule(
    event: Event, data: EventData, now: datetime
) -> tuple[list[DateChange], bool]:
    """Move ``event``, still holding its old schedule, and its dates to the
    schedule in ``data``. Returns what happened to each date and whether any
    live date's times moved."""
    rows = _lock_dates(event)
    if all(row.ends_at <= now for row in rows):
        raise EventError("event_over")

    own_row = None
    if not event.repeat_interval and data.rule is None:
        old_day = _first_start(event).date()
        own_row = next((row for row in rows if row.local_date == old_day), None)
    if own_row is not None and own_row.starts_at <= now:
        if data.start != _first_start(event):
            raise EventError("already_started", "start")
        if data.timezone != event.timezone:
            raise EventError("already_started", "timezone")

    start_changed = (data.start, data.timezone) != (_first_start(event), event.timezone)
    # A host may end an event early, but not move it into the past.
    occurrences = _occurrences(data, now, may_be_over=not start_changed)
    _set_schedule(event, data)
    # Dates left over from a repeat rule may hold the new day. Then the days
    # are matched up as for a repeating event.
    new_day = occurrences[0].local_date
    if own_row is not None and not any(
        row.local_date == new_day for row in rows if row is not own_row
    ):
        return _move_single_date(own_row, occurrences[0])
    if data.rule is None:
        _check_single_day(rows, occurrences[0], now)
    elif not any(new.starts_at > now for new in occurrences):
        # Dates that have started are never created, so there must be one here
        # already: on a day of the new rule or, when a series is only ended
        # early, any that has started.
        days = {new.local_date for new in occurrences}
        if not any(
            row.local_date in days or (row.starts_at <= now and not start_changed)
            for row in rows
        ):
            raise EventError("in_past", "until")
    return _match_dates(event, rows, occurrences, now)


def _move_single_date(row: EventDate, new: Occurrence) -> tuple[list[DateChange], bool]:
    old_starts_at = row.starts_at
    moved = (row.starts_at, row.ends_at) != (new.starts_at, new.ends_at)
    row.local_date = new.local_date
    row.starts_at, row.ends_at = new.starts_at, new.ends_at
    row.time_overridden = False
    row.save()
    if not moved:
        return [], False
    attending = _attending_user_ids([row])
    return [_date_change(row, ChangeKind.CHANGED, old_starts_at, attending)], True


def _check_single_day(rows: list[EventDate], new: Occurrence, now: datetime) -> None:
    """Refuse to leave a single event whose one date is cancelled, missing or
    at other times than the event's own."""
    row = next((row for row in rows if row.local_date == new.local_date), None)
    if row is not None and row.cancelled_at is not None:
        if not row.cancelled_by_rule or row.starts_at <= now:
            raise EventError("date_cancelled", "start")
    if new.starts_at <= now or (row is not None and row.starts_at <= now):
        if row is None or (row.starts_at, row.ends_at) != (new.starts_at, new.ends_at):
            raise EventError("already_started", "start")


def _match_dates(
    event: Event, rows: list[EventDate], occurrences: list[Occurrence], now: datetime
) -> tuple[list[DateChange], bool]:
    """Match existing dates to a new rule by local day."""
    attending = _attending_user_ids(rows)
    unmatched = {new.local_date: new for new in occurrences}
    changes: list[DateChange] = []
    to_save: list[EventDate] = []
    to_delete: list[int] = []
    time_changed = False

    for row in rows:
        new = unmatched.pop(row.local_date, None)
        if row.starts_at <= now:
            continue
        if new is None:
            if row.cancelled_at is not None:
                # Kept, so a day the host cancelled stays cancelled if a later
                # rule brings it back.
                continue
            if row.pk not in attending:
                to_delete.append(row.pk)
                continue
            row.cancelled_at = now
            row.cancelled_by_rule = True
            to_save.append(row)
            changes.append(
                _date_change(row, ChangeKind.CANCELLED, row.starts_at, attending)
            )
            continue

        if row.cancelled_at is not None and not row.cancelled_by_rule:
            continue
        old_times = (row.starts_at, row.ends_at)
        cleared = row.time_overridden and not event.repeat_interval
        if cleared:
            # The one date of a single event has the event's own times.
            row.time_overridden = False
        times = old_times if row.time_overridden else (new.starts_at, new.ends_at)
        if times[0] <= now:
            # Today's date is still to come and the new time has passed.
            continue
        restored = row.cancelled_at is not None
        if times == old_times and not restored:
            if cleared:
                to_save.append(row)
            continue
        time_changed = time_changed or times != old_times
        row.starts_at, row.ends_at = times
        row.cancelled_at = None
        row.cancelled_by_rule = False
        to_save.append(row)
        kind = ChangeKind.RESTORED if restored else ChangeKind.CHANGED
        changes.append(_date_change(row, kind, old_times[0], attending))

    EventDate.objects.filter(pk__in=to_delete).delete()
    EventDate.objects.bulk_update(
        to_save,
        [
            "starts_at",
            "ends_at",
            "time_overridden",
            "cancelled_at",
            "cancelled_by_rule",
        ],
    )
    _create_dates(event, (new for new in unmatched.values() if new.starts_at > now))
    return changes, time_changed


# --- Cancelling and telling -------------------------------------------------


def _cancel_event(event: Event, actor) -> Event:
    event.status = Event.CANCELLED
    event.save(update_fields=["status", "updated_at"])
    _cancel_upcoming_dates(event, ChangeKind.CANCELLED, actor, timezone.now())
    return event


def _cancel_upcoming_dates(
    event: Event, kind: ChangeKind, actor, now: datetime
) -> None:
    rows = _lock_dates(event, ends_at__gt=now, cancelled_at=None)
    _cancel_dates(event, rows, kind, actor, now)


def _cancel_dates(
    event: Event, rows: list[EventDate], kind: ChangeKind, actor, now: datetime
) -> None:
    for row in rows:
        row.cancelled_at = now
    EventDate.objects.filter(pk__in=[row.pk for row in rows]).update(cancelled_at=now)
    attending = _attending_user_ids(rows)
    _send(
        event,
        actor,
        [_date_change(row, kind, row.starts_at, attending) for row in rows],
    )


def _attending_user_ids(rows: Iterable[EventDate]) -> dict[int, tuple[int, ...]]:
    """Who is attending, by date id. Dates nobody attends are left out."""
    replies = Attendance.objects.filter(
        event_date__in=[row.pk for row in rows], status=Attendance.ATTENDING
    )
    found = defaultdict(list)
    for date_id, user_id in replies.order_by("user_id").values_list(
        "event_date_id", "user_id"
    ):
        found[date_id].append(user_id)
    return {date_id: tuple(user_ids) for date_id, user_ids in found.items()}


def _date_change(
    row: EventDate,
    kind: ChangeKind,
    old_starts_at: datetime,
    attending: dict[int, tuple[int, ...]],
) -> DateChange:
    return DateChange(
        date_id=row.pk,
        kind=kind,
        old_starts_at=old_starts_at,
        starts_at=row.starts_at,
        attending_user_ids=attending.get(row.pk, ()),
    )


def _send(
    event: Event,
    actor,
    changes: list[DateChange],
    *,
    place_changed: bool = False,
    time_changed: bool = False,
) -> None:
    """Send the one signal for this write, unless no date is affected. The
    last step of the transaction: a receiver that raises undoes it."""
    if not changes:
        return
    change = EventChange(
        change_id=uuid.uuid4(),
        event_id=event.pk,
        slug=event.slug,
        title=event.title,
        timezone=event.timezone,
        host_id=event.host_id,
        actor_id=actor.pk if actor is not None else None,
        venue_name=event.venue_name,
        city=event.city,
        place_changed=place_changed,
        time_changed=time_changed,
        dates=tuple(sorted(changes, key=lambda row: (row.starts_at, row.date_id))),
    )
    event_changed.send(sender=Event, change=change)
