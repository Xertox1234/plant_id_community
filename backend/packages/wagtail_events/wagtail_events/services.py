"""Every write to the events data, for the API, the admin and the host app.

Each function runs in one transaction. It locks the event row first, then its
dates, and decides on the locked rows, never on the instance it was given; the
returned instance is the saved one. A row deleted in the meantime raises the
model's ``DoesNotExist``.

Whoever calls these has already checked permission. ``actor`` is recorded, not
checked.

"Upcoming" means a date that has not ended. ``update_event`` never moves,
cancels, revives or deletes a started date of a repeating event; cancelling,
putting back on and removing reach every upcoming date.
"""

import uuid
from collections.abc import Callable, Iterable
from dataclasses import fields, replace
from datetime import datetime, time, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.contrib.auth.base_user import AbstractBaseUser
from django.core.exceptions import ValidationError
from django.db import models, transaction
from django.utils import timezone

from .conf import get_setting
from .covers import delete_unused_cover
from .inputs import DailyLimitReached, EventData, EventError
from .models import Attendance, Event, EventDate, EventReport
from .places import COUNTRIES, REGIONS
from .recurrence import occurrence
from .schedule import (
    CANCEL_FIELDS,
    attending_user_ids,
    create_dates,
    date_change,
    drop_hand_set_times,
    first_start,
    lock_dates,
    planned_occurrences,
    put_back_on,
    reschedule,
    schedule_changed,
    scheduled_times,
    set_schedule,
)
from .signals import ChangeKind, DateChange, EventChange, event_changed

VENUE_FIELDS = ("venue_name", "city", "region", "country")
PLACE_FIELDS = (*VENUE_FIELDS, "address", "online_url")
# The EventData fields that are saved as they are; the rest are the schedule.
DETAIL_FIELDS = (
    "title",
    "description",
    "category",
    *PLACE_FIELDS,
    "external_url",
    "all_day",
)


# --- Events -----------------------------------------------------------------


@transaction.atomic
def create_event(
    host: AbstractBaseUser,
    data: EventData | Callable[[], EventData],
    *,
    client_key: uuid.UUID | None = None,
) -> tuple[Event, bool]:
    """The event and whether this call created it. A ``client_key`` the host
    has used before returns that first event unchanged, unless it has since
    been removed. ``data`` may be a function, called only if there is an event
    to create: a retry is then answered without reading its form.

    A repeating event may start in the past. Its dates already over are not
    stored, as nobody could have come; its rule still counts from its start."""
    # One create at a time per host, so parallel requests cannot pass the limit
    # or use one key twice. NO KEY: rows that only point at the host, such as
    # their replies, can still be inserted meanwhile.
    users = get_user_model().objects.select_for_update(no_key=True)
    host = users.get(pk=host.pk)
    if client_key is not None:
        existing = Event.objects.filter(host=host, client_key=client_key).first()
        if existing is not None:
            if existing.status == Event.REMOVED:
                raise EventError("not_live")
            return existing, False

    now = timezone.now()
    recent = Event.objects.filter(host=host, created_at__gt=now - timedelta(hours=24))
    if recent.count() >= get_setting("CREATE_DAILY_LIMIT"):
        raise DailyLimitReached

    data = _normalised(data() if callable(data) else data)
    occurrences = planned_occurrences(data, now)
    event = Event(host=host, client_key=client_key)
    _set_details(event, data)
    set_schedule(event, data)
    event.save()
    create_dates(event, (new for new in occurrences if new.ends_at > now))
    return event, True


@transaction.atomic
def update_event(
    event: Event,
    data: EventData | Callable[[Event], EventData],
    *,
    actor: AbstractBaseUser | None,
) -> Event:
    """``data`` may be a function of the locked event, so that a partial edit
    keeps what another edit has just saved. A cancelled event takes new details
    but no new schedule: its dates come back at the times they have now."""
    event = lock_editable_event(event.pk)
    now = timezone.now()
    data = _normalised(data(event) if callable(data) else data)
    if event.status == Event.CANCELLED:
        if schedule_changed(event, data) or data.all_day != event.all_day:
            raise EventError("event_cancelled")
    old_place, old_venue = _place(event), _venue(event)
    old_timezone, old_all_day = event.timezone, event.all_day
    _set_details(event, data)
    place_changed = _place(event) != old_place

    changes: list[DateChange] = []
    time_changed = place_changed_while_off = False
    if schedule_changed(event, data):
        changes, time_changed, place_changed_while_off = reschedule(event, data, now)
    if event.all_day:
        # Any a new schedule did not reach: a date left over from a repeat
        # rule, or every one of them when only the all-day flag changed.
        dropped = drop_hand_set_times(event, now)
        changes += dropped
        time_changed = time_changed or bool(dropped)
    event.save()

    if place_changed:
        told = {change.date_id for change in changes}
        rows = lock_dates(event, ends_at__gt=now, cancelled_at=None)
        attending = attending_user_ids(rows)
        changes += [
            date_change(
                row, ChangeKind.CHANGED, (row.starts_at, row.ends_at), attending
            )
            for row in rows
            if row.pk not in told
        ]
        # The cancelled ones are told if they are put back on.
        event.dates.filter(ends_at__gt=now, cancelled_at__isnull=False).update(
            place_changed_while_off=True
        )
    _send(
        event,
        actor,
        changes,
        old_timezone=old_timezone,
        old_all_day=old_all_day,
        place_changed=place_changed or place_changed_while_off,
        venue_changed=_venue(event) != old_venue or place_changed_while_off,
        time_changed=time_changed,
    )
    return event


@transaction.atomic
def cancel_event(event: Event, *, actor: AbstractBaseUser | None) -> Event:
    """Refused once every date has ended: it took place."""
    event = lock_live_event(event.pk)
    if not event.dates.filter(ends_at__gt=timezone.now()).exists():
        raise EventError("event_over")
    return cancel_locked_event(event, actor)


@transaction.atomic
def restore_event(event: Event, *, actor: AbstractBaseUser | None) -> Event:
    """Put a cancelled event back on, with the upcoming dates that were
    cancelled with it. A date cancelled before that stays cancelled."""
    event = _lock_event(event.pk)
    if event.status == Event.LIVE:
        raise EventError("not_cancelled")
    if event.status != Event.CANCELLED:
        raise EventError("not_live")
    upcoming = lock_dates(event, ends_at__gt=timezone.now())
    if not upcoming:
        raise EventError("event_over")
    event.status = Event.LIVE
    event.save(update_fields=["status", "updated_at"])

    rows = [row for row in upcoming if row.cancelled_with_event]
    place_changed = False
    for row in rows:
        if put_back_on(row):
            place_changed = True
    EventDate.objects.bulk_update(rows, CANCEL_FIELDS)
    attending = attending_user_ids(rows)
    _send(
        event,
        actor,
        [
            date_change(
                row, ChangeKind.RESTORED, (row.starts_at, row.ends_at), attending
            )
            for row in rows
        ],
        place_changed=place_changed,
        venue_changed=place_changed,
    )
    return event


@transaction.atomic
def remove_event(event: Event, *, actor: AbstractBaseUser | None) -> Event:
    """Staff take an event down, whatever its status. Its open reports are
    resolved as "removed", and its cover is taken off it and deleted unless
    something else uses it: a photo keeps its public address while it exists."""
    event = _lock_event(event.pk)
    now = timezone.now()
    cover = event.cover
    event.status = Event.REMOVED
    event.cover = None
    event.save(update_fields=["status", "cover", "updated_at"])
    if cover is not None:
        delete_unused_cover(cover, any_collection=event.erase_after is not None)
    event.reports.filter(status=EventReport.OPEN).update(
        status=EventReport.REMOVED, resolved_by=actor, resolved_at=now
    )
    rows = lock_dates(event, ends_at__gt=now, cancelled_at=None)
    _cancel_dates(event, rows, ChangeKind.REMOVED, actor, now)
    return event


# --- One date ---------------------------------------------------------------


@transaction.atomic
def update_date(
    event_date: EventDate,
    *,
    start_time: time | None,
    end_time: time | None,
    note: str | None,
    actor: AbstractBaseUser | None,
) -> EventDate:
    """Change the local times or the note of one date. ``None`` leaves a value
    as it is, and so do times equal to the current ones. An end at or before
    the start is on the next day, but one time sent alone may not newly push
    the date over midnight. A date of an all-day event takes no times, and
    neither does a cancelled date, which still takes a note."""
    event = lock_editable_event(event_date.event_id)
    row = _lock_date(event, event_date)
    now = timezone.now()

    zone = ZoneInfo(event.timezone)
    old_start = row.starts_at.astimezone(zone).time()
    old_end = row.ends_at.astimezone(zone).time()
    new_start = old_start if start_time is None else _to_minute(start_time)
    new_end = old_end if end_time is None else _to_minute(end_time)
    time_changed = (new_start, new_end) != (old_start, old_end)
    old_times = (row.starts_at, row.ends_at)
    if time_changed:
        field = "start_time" if new_start != old_start else "end_time"
        if row.cancelled_at is not None:
            raise EventError("date_cancelled", field)
        if event.all_day:
            raise EventError("all_day_event", field)
        if not event.repeat_interval:
            raise EventError("edit_event_instead", field)
        if row.starts_at <= now:
            raise EventError("already_started", field)
        start = datetime.combine(row.local_date, new_start)
        end = datetime.combine(row.local_date, new_end)
        if end <= start:
            one_time = start_time is None or end_time is None
            if one_time and old_end > old_start:
                sent = "end_time" if start_time is None else "start_time"
                raise EventError("end_before_start", sent)
            end += timedelta(days=1)
        moved = occurrence(start, end, event.timezone)
        # The date has not started, so only a new start can be past, and an end
        # after a start to come is to come too.
        if moved.starts_at <= now:
            raise EventError("in_past", "start_time")
        row.starts_at, row.ends_at = moved.starts_at, moved.ends_at
        row.time_overridden = True

    if note is not None and note.strip() != row.note:
        if row.ends_at <= now:
            raise EventError("date_over", "note")
        row.note = _clean_text("note", note)
        _check_fields(row, ("note",))
    row.save()

    if time_changed:
        attending = attending_user_ids([row])
        change = date_change(row, ChangeKind.CHANGED, old_times, attending)
        _send(event, actor, [change], time_changed=True)
    return row


@transaction.atomic
def cancel_date(event_date: EventDate, *, actor: AbstractBaseUser | None) -> EventDate:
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
    if not event.repeat_interval and row.local_date == first_start(event).date():
        cancel_locked_event(event, actor)
        row.refresh_from_db()
        return row
    _cancel_dates(event, [row], ChangeKind.CANCELLED, actor, now)
    return row


@transaction.atomic
def restore_date(event_date: EventDate, *, actor: AbstractBaseUser | None) -> EventDate:
    """Put one cancelled date of a live event back on, at the times the event
    now has on that day. It keeps its own times if the host set them by hand,
    or if either start has passed."""
    event = _lock_event(event_date.event_id)
    if event.status == Event.CANCELLED:
        raise EventError("event_cancelled")
    if event.status != Event.LIVE:
        raise EventError("not_live")
    row = _lock_date(event, event_date)
    now = timezone.now()
    if row.cancelled_at is None:
        raise EventError("not_cancelled")
    if row.ends_at <= now:
        raise EventError("date_over")
    scheduled = scheduled_times(event).get(row.local_date)
    if scheduled is None:
        raise EventError("not_in_schedule")

    old_times = (row.starts_at, row.ends_at)
    if not row.time_overridden and min(row.starts_at, scheduled.starts_at) > now:
        row.starts_at, row.ends_at = scheduled.starts_at, scheduled.ends_at
    place_changed = put_back_on(row)
    row.save()
    attending = attending_user_ids([row])
    _send(
        event,
        actor,
        [date_change(row, ChangeKind.RESTORED, old_times, attending)],
        place_changed=place_changed,
        venue_changed=place_changed,
        time_changed=(row.starts_at, row.ends_at) != old_times,
    )
    return row


# --- Replies ----------------------------------------------------------------


@transaction.atomic
def set_attendance(
    event_date: EventDate, user: AbstractBaseUser, status: str
) -> Attendance:
    row = _lock_date_open_for_replies(event_date)
    if status not in dict(Attendance.STATUS_CHOICES):
        raise EventError("invalid", "status")
    # The ignores here and below: mypy resolves AUTH_USER_MODEL to one host's
    # model, while these take any.
    reply, _ = Attendance.objects.update_or_create(
        event_date=row,
        user=user,  # type: ignore[misc]
        defaults={"status": status},
    )
    return reply


@transaction.atomic
def clear_attendance(event_date: EventDate, user: AbstractBaseUser) -> None:
    row = _lock_date_open_for_replies(event_date)
    row.attendances.filter(user=user).delete()  # type: ignore[misc]


# --- Reports ----------------------------------------------------------------


@transaction.atomic
def file_report(
    event: Event, reporter: AbstractBaseUser, *, reason: str, detail: str
) -> tuple[EventReport, bool]:
    """The member's open report on this event and whether this call created it.
    One they already have is returned unchanged. Works on a cancelled event
    too. A host cannot report their own."""
    event = _lock_event(event.pk)
    if event.status == Event.REMOVED:
        raise EventError("not_live")
    if event.host_id == reporter.pk:
        raise EventError("own_event")
    existing = event.reports.filter(
        reporter=reporter,  # type: ignore[misc]
        status=EventReport.OPEN,
    ).first()
    if existing is not None:
        return existing, False
    report = EventReport(
        event=event,
        reporter=reporter,  # type: ignore[misc]
        reason=reason,
        detail=_clean_text("detail", detail),
    )
    _check_fields(report, ("reason", "detail"))
    report.save()
    return report, True


@transaction.atomic
def dismiss_report(report: EventReport, *, actor: AbstractBaseUser | None) -> None:
    """Close an open report without acting on the event. A report that is
    already resolved keeps its outcome."""
    _lock_event(report.event_id)
    EventReport.objects.filter(pk=report.pk, status=EventReport.OPEN).update(
        status=EventReport.DISMISSED, resolved_by=actor, resolved_at=timezone.now()
    )


# --- Locks ------------------------------------------------------------------


def _lock_event(pk: int) -> Event:
    return Event.objects.select_for_update().get(pk=pk)


def lock_live_event(pk: int) -> Event:
    event = _lock_event(pk)
    if event.status != Event.LIVE:
        raise EventError("not_live")
    return event


def lock_editable_event(pk: int) -> Event:
    """A live or a cancelled event."""
    event = _lock_event(pk)
    if event.status == Event.REMOVED:
        raise EventError("not_live")
    return event


def _lock_date(event: Event, event_date: EventDate) -> EventDate:
    return EventDate.objects.select_for_update().get(pk=event_date.pk, event=event)


def _lock_event_and_date(event_date: EventDate) -> tuple[Event, EventDate]:
    event = lock_live_event(event_date.event_id)
    return event, _lock_date(event, event_date)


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
    # An online event may leave the place out, but not give part of one: the
    # city filter is built from city, region and country.
    if not any(
        (event.venue_name, event.address, event.city, event.region, event.country)
    ):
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


def _venue(event: Event) -> tuple[str, ...]:
    return tuple(getattr(event, name) for name in VENUE_FIELDS)


# --- Cancelling and telling -------------------------------------------------


def cancel_locked_event(event: Event, actor: AbstractBaseUser | None) -> Event:
    """For a caller that has locked ``event`` and found it live. Sends nothing
    when every date has ended."""
    event.status = Event.CANCELLED
    event.save(update_fields=["status", "updated_at"])
    now = timezone.now()
    rows = lock_dates(event, ends_at__gt=now, cancelled_at=None)
    _cancel_dates(event, rows, ChangeKind.CANCELLED, actor, now, with_event=True)
    return event


def _cancel_dates(
    event: Event,
    rows: list[EventDate],
    kind: ChangeKind,
    actor: AbstractBaseUser | None,
    now: datetime,
    *,
    with_event: bool = False,
) -> None:
    for row in rows:
        row.cancelled_at = now
        row.cancelled_with_event = with_event
    EventDate.objects.filter(pk__in=[row.pk for row in rows]).update(
        cancelled_at=now, cancelled_with_event=with_event
    )
    attending = attending_user_ids(rows)
    _send(
        event,
        actor,
        [
            date_change(row, kind, (row.starts_at, row.ends_at), attending)
            for row in rows
        ],
    )


def _send(
    event: Event,
    actor: AbstractBaseUser | None,
    changes: list[DateChange],
    *,
    old_timezone: str | None = None,
    old_all_day: bool | None = None,
    place_changed: bool = False,
    venue_changed: bool = False,
    time_changed: bool = False,
) -> None:
    """Send the one signal for this write, unless no date is affected. The
    last step of the transaction: a receiver that raises undoes it.
    ``old_timezone`` and ``old_all_day`` are given by a write that may change
    them."""
    if not changes:
        return
    change = EventChange(
        change_id=uuid.uuid4(),
        event_id=event.pk,
        slug=event.slug,
        title=event.title,
        timezone=event.timezone,
        old_timezone=old_timezone or event.timezone,
        all_day=event.all_day,
        old_all_day=event.all_day if old_all_day is None else old_all_day,
        host_id=event.host_id,
        actor_id=actor.pk if actor is not None else None,
        venue_name=event.venue_name,
        city=event.city,
        online=event.is_online,
        place_changed=place_changed,
        venue_changed=venue_changed,
        time_changed=time_changed,
        dates=tuple(sorted(changes, key=lambda row: (row.starts_at, row.date_id))),
    )
    event_changed.send(sender=Event, change=change)
