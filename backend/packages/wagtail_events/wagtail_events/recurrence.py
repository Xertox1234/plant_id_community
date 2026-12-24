"""Turns an event's local wall times and repeat rule into UTC occurrences.

`start` and `end` are naive wall times in `zone`, as the host typed them.
Lengths are measured on those wall times, so a clock change never makes a
legal event illegal. Standard library only.
"""

from collections.abc import Iterator
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo

MAX_SINGLE_LENGTH = timedelta(days=60)
MAX_REPEAT_LENGTH = timedelta(hours=24)


@dataclass(frozen=True)
class RepeatRule:
    interval: int  # 1 or 2 weeks
    weekdays: tuple[int, ...]  # Monday = 0
    until: date | None  # inclusive; a rule without one is refused


@dataclass(frozen=True)
class Occurrence:
    local_date: date
    starts_at: datetime  # aware UTC
    ends_at: datetime


class ScheduleError(ValueError):
    """A schedule the host can correct; `code` says what is wrong."""

    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def occurrence(start: datetime, end: datetime, zone: str) -> Occurrence:
    """The one occurrence of an event that does not repeat."""
    _check_length(start, end, MAX_SINGLE_LENGTH)
    return _to_utc(start, end, _load_zone(zone))


def expand(
    start: datetime, end: datetime, zone: str, rule: RepeatRule | None
) -> list[Occurrence]:
    """Every occurrence, in date order; `start` is the first one."""
    if rule is None:
        return [occurrence(start, end, zone)]
    _check_length(start, end, MAX_REPEAT_LENGTH)
    until = _check_rule(start.date(), rule)
    info = _load_zone(zone)
    length = end - start
    rows = []
    for day in _rule_dates(start.date(), rule, until):
        local_start = datetime.combine(day, start.time())
        rows.append(_to_utc(local_start, local_start + length, info))
    return rows


def _check_length(start: datetime, end: datetime, limit: timedelta) -> None:
    if end <= start:
        raise ScheduleError("end_before_start")
    if end - start > limit:
        raise ScheduleError("too_long")


def _check_rule(first: date, rule: RepeatRule) -> date:
    """The last day the rule may reach."""
    # A programming error or an unvalidated caller, so plain ValueError.
    if rule.interval not in (1, 2):
        raise ValueError(f"interval must be 1 or 2, not {rule.interval!r}")
    if not rule.weekdays or not set(rule.weekdays) <= set(range(7)):
        raise ValueError(f"weekdays must be from 0 to 6, not {rule.weekdays!r}")
    if rule.until is None:
        raise ScheduleError("repeat_end_missing")
    if rule.until < first:
        raise ScheduleError("end_before_start")
    if rule.until > _one_year_after(first):
        raise ScheduleError("repeat_too_long")
    if first.weekday() not in rule.weekdays:
        raise ScheduleError("first_date_not_in_rule")
    return rule.until


def _one_year_after(day: date) -> date:
    if (day.month, day.day) == (2, 29):
        return date(day.year + 1, 2, 28)
    return day.replace(year=day.year + 1)


def _rule_dates(first: date, rule: RepeatRule, until: date) -> Iterator[date]:
    week = first - timedelta(days=first.weekday())
    weekdays = sorted(set(rule.weekdays))
    while week <= until:
        for weekday in weekdays:
            day = week + timedelta(days=weekday)
            if first <= day <= until:
                yield day
        week += timedelta(weeks=rule.interval)


def _load_zone(name: str) -> ZoneInfo:
    try:
        return ZoneInfo(name)
    # Unknown name (a KeyError), empty or path-like (ValueError), or a name
    # the file system refuses (OSError).
    except (KeyError, ValueError, OSError) as error:
        raise ScheduleError("unknown_timezone") from error


def wall_to_utc(wall: datetime, zone: ZoneInfo) -> datetime:
    """A naive wall time as it is stored. A doubled time is its first; one a
    clock change skips lands as much later as was skipped."""
    return wall.replace(tzinfo=zone, fold=0).astimezone(timezone.utc)


def last_day(ends_at: datetime, zone: ZoneInfo) -> date:
    """The last day of an all-day event's date. It ends at the midnight after
    that day, which where a clock change skips it reads as a later time. A date
    that ran before the event became all-day keeps its hours and ends during
    its last day."""
    end = ends_at.astimezone(zone).date()
    if ends_at == wall_to_utc(datetime.combine(end, time.min), zone):
        end -= timedelta(days=1)
    return end


def _to_utc(start: datetime, end: datetime, zone: ZoneInfo) -> Occurrence:
    starts_at = wall_to_utc(start, zone)
    ends_at = wall_to_utc(end, zone)
    # A start skipped by a spring clock change lands later than it reads, and
    # can reach or pass the end.
    if ends_at <= starts_at:
        ends_at = starts_at + (end - start)
    return Occurrence(start.date(), starts_at, ends_at)
