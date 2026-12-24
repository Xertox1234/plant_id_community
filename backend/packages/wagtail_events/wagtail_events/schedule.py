"""An event's schedule and the dates it produces.

For ``services``: the functions here run inside a service's transaction, with
the event row already locked, and send nothing. They return what happened to each
date, for the service to send. Only ``scheduled_times``, which reads nothing but
the event it is given, is for the API too.
"""

from collections import defaultdict
from collections.abc import Iterable
from datetime import date, datetime
from zoneinfo import ZoneInfo

from .inputs import EventData, EventError
from .models import Attendance, Event, EventDate
from .recurrence import Occurrence, RepeatRule, ScheduleError, expand, occurrence
from .signals import ChangeKind, DateChange

MAX_YEARS_AHEAD = 5
# What ``put_back_on`` clears.
CANCEL_FIELDS = (
    "cancelled_at",
    "cancelled_by_rule",
    "cancelled_with_event",
    "place_changed_while_off",
    "time_changed_while_off",
)


def lock_dates(event: Event, **filters) -> list[EventDate]:
    rows = EventDate.objects.select_for_update().filter(event=event, **filters)
    return list(rows.order_by("starts_at", "pk"))


def attending_user_ids(rows: Iterable[EventDate]) -> dict[int, tuple[int, ...]]:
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


def date_change(
    row: EventDate,
    kind: ChangeKind,
    old_times: tuple[datetime, datetime],
    attending: dict[int, tuple[int, ...]],
) -> DateChange:
    """``old_times`` are the start and end before the write; ``row`` has the new
    ones and, for a restored date, still the marks ``put_back_on`` clears."""
    return DateChange(
        date_id=row.pk,
        kind=kind,
        old_starts_at=old_times[0],
        old_ends_at=old_times[1],
        starts_at=row.starts_at,
        ends_at=row.ends_at,
        attending_user_ids=attending.get(row.pk, ()),
        place_changed_while_off=row.place_changed_while_off,
        time_changed_while_off=row.time_changed_while_off,
    )


def put_back_on(row: EventDate) -> None:
    """Clear every mark of being cancelled, for the caller to save."""
    row.cancelled_at = None
    row.cancelled_by_rule = False
    row.cancelled_with_event = False
    row.place_changed_while_off = False
    row.time_changed_while_off = False


def first_start(event: Event) -> datetime:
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
        first_start(event),
        datetime.fromisoformat(event.first_end),
        event.timezone,
        rule if event.repeat_interval else None,
    )


def schedule_changed(event: Event, data: EventData) -> bool:
    return _schedule(data) != _stored_schedule(event)


def set_schedule(event: Event, data: EventData) -> None:
    event.first_start = data.start.isoformat(timespec="minutes")
    event.first_end = data.end.isoformat(timespec="minutes")
    event.timezone = data.timezone
    event.repeat_interval = data.rule.interval if data.rule else 0
    event.repeat_weekdays = list(data.rule.weekdays) if data.rule else []
    event.repeat_until = data.rule.until if data.rule else None


def scheduled_times(event: Event) -> dict[date, Occurrence]:
    """The event's current schedule by local day, days already over too."""
    rule = None
    if event.repeat_interval:
        rule = RepeatRule(
            event.repeat_interval, tuple(event.repeat_weekdays), event.repeat_until
        )
    start, end = first_start(event), datetime.fromisoformat(event.first_end)
    return {row.local_date: row for row in expand(start, end, event.timezone, rule)}


def planned_occurrences(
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


def create_dates(event: Event, occurrences: Iterable[Occurrence]) -> None:
    EventDate.objects.bulk_create(
        EventDate(
            event=event,
            local_date=new.local_date,
            starts_at=new.starts_at,
            ends_at=new.ends_at,
        )
        for new in occurrences
    )


def reschedule(
    event: Event, data: EventData, now: datetime
) -> tuple[list[DateChange], bool]:
    """Move ``event``, still holding its old schedule, and its dates to the
    schedule in ``data``. Returns what happened to each date and whether any live
    date's times moved."""
    rows = lock_dates(event)
    if all(row.ends_at <= now for row in rows):
        raise EventError("event_over")

    old_start, old_end = first_start(event), datetime.fromisoformat(event.first_end)
    own_row = None
    if not event.repeat_interval and data.rule is None:
        own_row = next((r for r in rows if r.local_date == old_start.date()), None)
        # A series published after its first date never stored that date.
        own = own_row or occurrence(old_start, old_end, event.timezone)
        # The check above also counts dates left over from a repeat rule.
        if own.ends_at <= now:
            raise EventError("event_over")
    if own_row is not None and own_row.starts_at <= now:
        if data.start != old_start:
            raise EventError("already_started", "start")
        if data.timezone != event.timezone:
            raise EventError("already_started", "timezone")

    start_changed = (data.start, data.timezone) != (old_start, event.timezone)
    times_changed = start_changed or data.end != old_end
    # A host may end an event early, but not move it into the past.
    occurrences = planned_occurrences(data, now, may_be_over=not start_changed)
    old_zone = event.timezone
    set_schedule(event, data)
    # Dates left over from a repeat rule may hold the new day. Then the days
    # are matched up as for a repeating event.
    new_day = occurrences[0].local_date
    if own_row is not None and not any(
        row.local_date == new_day for row in rows if row is not own_row
    ):
        return _move_single_date(own_row, occurrences[0])
    if data.rule is None:
        _check_single_day(rows, occurrences[0], now, times_changed=times_changed)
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
    result = _match_dates(event, rows, occurrences, now, old_zone)
    if data.rule is not None:
        changed = None
        if data.start != old_start:
            changed = "start"
        elif data.end != old_end:
            changed = "end"
        elif start_changed:
            changed = "timezone"
        _check_series(rows, occurrences, now, changed)
    return result


def _move_single_date(row: EventDate, new: Occurrence) -> tuple[list[DateChange], bool]:
    old_times = (row.starts_at, row.ends_at)
    moved = old_times != (new.starts_at, new.ends_at)
    row.local_date = new.local_date
    row.starts_at, row.ends_at = new.starts_at, new.ends_at
    row.time_overridden = False
    row.save()
    if not moved:
        return [], False
    attending = attending_user_ids([row])
    return [date_change(row, ChangeKind.CHANGED, old_times, attending)], True


def _check_single_day(
    rows: list[EventDate], new: Occurrence, now: datetime, *, times_changed: bool
) -> None:
    """Refuse to leave a single event whose one date is cancelled, missing or
    at other times than the event's own. A series whose first date is over may
    still be ended early, whatever became of that date: only its dates to come
    are dropped, so one that has started must still be on."""
    row = next((row for row in rows if row.local_date == new.local_date), None)
    first_over = new.ends_at <= now and (row is None or row.ends_at <= now)
    if first_over and not times_changed:
        if any(row.starts_at <= now and row.cancelled_at is None for row in rows):
            return
    if row is not None and row.cancelled_at is not None:
        if not row.cancelled_by_rule or row.starts_at <= now:
            raise EventError("date_cancelled", "start")
    if new.starts_at <= now or (row is not None and row.starts_at <= now):
        if row is None or (row.starts_at, row.ends_at) != (new.starts_at, new.ends_at):
            if row is not None and row.starts_at > now:
                # Its date is today and to come: only the new start is over.
                raise EventError("in_past", "start")
            raise EventError("already_started", "start")


def _check_series(
    rows: list[EventDate],
    occurrences: list[Occurrence],
    now: datetime,
    changed: str | None,
) -> None:
    """Refuse to leave a series with every date cancelled, or with new times
    that none of its dates has. ``rows`` are the dates as ``_match_dates`` left
    them: only then is it known which are on. The service's transaction undoes
    what it wrote. ``changed`` is the field with the new times, if any."""
    times = {new.local_date: (new.starts_at, new.ends_at) for new in occurrences}
    to_come = {new.local_date for new in occurrences if new.starts_at > now}
    if to_come - {row.local_date for row in rows}:
        return  # A date was added: it is on, at the new times.
    # One to come on a day no longer in the rule was deleted.
    left = [
        row
        for row in rows
        if row.cancelled_at is None
        and (row.starts_at <= now or row.local_date in times)
    ]
    if not left:
        # Every day still to come is one the host cancelled.
        raise EventError("date_cancelled" if to_come else "in_past", "until")
    # A date to come that the host gave its own times keeps them, and that is no
    # reason to refuse the series new ones.
    if changed and not any(
        times.get(row.local_date) == (row.starts_at, row.ends_at)
        or (row.starts_at > now and row.time_overridden)
        for row in left
    ):
        if any(row.starts_at > now for row in left):
            # Today's, still to come: it kept its times as the new start is over.
            raise EventError("in_past", "start")
        raise EventError("already_started", changed)


def _hand_set_times(
    row: EventDate, old_zone: str, new_zone: str
) -> tuple[datetime, datetime]:
    """The times the host set for this date, read on the clock in ``old_zone``
    and meant in ``new_zone``."""
    if new_zone == old_zone:
        return row.starts_at, row.ends_at
    zone = ZoneInfo(old_zone)
    start = row.starts_at.astimezone(zone).replace(tzinfo=None)
    end = row.ends_at.astimezone(zone).replace(tzinfo=None)
    moved = occurrence(start, end, new_zone)
    return moved.starts_at, moved.ends_at


def _store_times(row: EventDate, starts_at: datetime, ends_at: datetime) -> None:
    """Mark a cancelled date whose times this changes: its members are told when
    it is put back on."""
    if (starts_at, ends_at) == (row.starts_at, row.ends_at):
        return
    row.starts_at, row.ends_at = starts_at, ends_at
    if row.cancelled_at is not None:
        row.time_changed_while_off = True


def _move_hand_set_times(
    row: EventDate, old_zone: str, new_zone: str, now: datetime
) -> None:
    """For a cancelled date. If the start has already passed in ``new_zone``, the
    times are kept, as for a date that is on, so that it can still come back."""
    times = _hand_set_times(row, old_zone, new_zone)
    if times[0] > now:
        _store_times(row, *times)


def _take_event_times(row: EventDate, event: Event, now: datetime) -> None:
    """Give ``row`` the event's own times on its day, in place of hand-set
    ones. If that start has already passed, the times are kept and only the
    hand-set mark goes, so the date still counts as to come."""
    length = datetime.fromisoformat(event.first_end) - first_start(event)
    start = datetime.combine(row.local_date, first_start(event).time())
    own = occurrence(start, start + length, event.timezone)
    if own.starts_at > now:
        _store_times(row, own.starts_at, own.ends_at)
    row.time_overridden = False


def drop_hand_set_times(event: Event, now: datetime) -> list[DateChange]:
    """For an all-day event, which has no clock times of its own for one date.
    Returns what happened to each date still on."""
    rows = lock_dates(event, time_overridden=True, starts_at__gt=now)
    attending = attending_user_ids(rows)
    changes = []
    for row in rows:
        old_times = (row.starts_at, row.ends_at)
        _take_event_times(row, event, now)
        if row.cancelled_at is None and (row.starts_at, row.ends_at) != old_times:
            changes.append(date_change(row, ChangeKind.CHANGED, old_times, attending))
    EventDate.objects.bulk_update(
        rows, ["starts_at", "ends_at", "time_overridden", "time_changed_while_off"]
    )
    return changes


def _match_dates(
    event: Event,
    rows: list[EventDate],
    occurrences: list[Occurrence],
    now: datetime,
    old_zone: str,
) -> tuple[list[DateChange], bool]:
    """Match existing dates to a new rule by local day. Returns what
    ``reschedule`` does."""
    attending = attending_user_ids(rows)
    unmatched = {new.local_date: new for new in occurrences}
    changes: list[DateChange] = []
    to_save: list[EventDate] = []
    to_delete: list[int] = []
    time_changed = False

    for row in rows:
        new = unmatched.pop(row.local_date, None)
        if row.starts_at <= now:
            continue
        # An all-day event has no clock times of its own for one date.
        drop_times = row.time_overridden and event.all_day
        if row.cancelled_at is not None and not row.cancelled_by_rule:
            # Kept cancelled, so a day the host cancelled stays cancelled if a
            # later rule brings it back. Only the host puts it back on.
            if drop_times:
                _take_event_times(row, event, now)
                to_save.append(row)
            elif row.time_overridden:
                _move_hand_set_times(row, old_zone, event.timezone, now)
                to_save.append(row)
            continue
        old_times = (row.starts_at, row.ends_at)
        if new is None:
            if row.cancelled_at is None:
                if row.pk not in attending:
                    to_delete.append(row.pk)
                    continue
                row.cancelled_at = now
                row.cancelled_by_rule = True
                changes.append(
                    date_change(row, ChangeKind.CANCELLED, old_times, attending)
                )
            if drop_times:
                _take_event_times(row, event, now)
            elif row.time_overridden:
                # Should the day return, it returns at the time the host set.
                _move_hand_set_times(row, old_zone, event.timezone, now)
            to_save.append(row)
            continue

        cleared = drop_times or (row.time_overridden and not event.repeat_interval)
        if cleared:
            # The one date of a single event has the event's own times too.
            row.time_overridden = False
        times = (
            _hand_set_times(row, old_zone, event.timezone)
            if row.time_overridden
            else (new.starts_at, new.ends_at)
        )
        if times[0] <= now:
            # Today's date is still to come and the new time has passed.
            if cleared:
                to_save.append(row)
            continue
        restored = row.cancelled_at is not None
        if times == old_times and not restored:
            if cleared:
                to_save.append(row)
            continue
        time_changed = time_changed or times != old_times
        row.starts_at, row.ends_at = times
        kind = ChangeKind.RESTORED if restored else ChangeKind.CHANGED
        changes.append(date_change(row, kind, old_times, attending))
        put_back_on(row)
        to_save.append(row)

    EventDate.objects.filter(pk__in=to_delete).delete()
    EventDate.objects.bulk_update(
        to_save,
        ["starts_at", "ends_at", "time_overridden", *CANCEL_FIELDS],
    )
    create_dates(event, (new for new in unmatched.values() if new.starts_at > now))
    return changes, time_changed
