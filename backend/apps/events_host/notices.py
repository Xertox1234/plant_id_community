"""What a member is told when an event they planned to attend changes.

``on_event_changed`` receives the package's one signal per edit, inside the
edit's transaction. It words one notice per person, from the dates that person
attends, writes it to the delivery outbox and queues the sends
(``apps.events_host.tasks``) for after the commit.
"""

import logging
from collections import defaultdict
from collections.abc import Iterable, Sequence
from dataclasses import asdict, dataclass, fields
from datetime import date, datetime, timedelta
from typing import Any
from zoneinfo import ZoneInfo

from apps.core import delivery
from apps.core.notification_ops import log_broker_failure
from celery.exceptions import SoftTimeLimitExceeded
from django.db import connection, transaction
from django.utils import timezone
from wagtail_events.recurrence import last_day
from wagtail_events.signals import ChangeKind, DateChange, EventChange

logger = logging.getLogger(__name__)

# When one edit does several things to a person's dates, they hear the first.
KIND_ORDER = (
    ChangeKind.REMOVED,
    ChangeKind.CANCELLED,
    ChangeKind.RESTORED,
    ChangeKind.CHANGED,
)
# The date is off. These may break quiet hours.
URGENT_KINDS = frozenset({ChangeKind.REMOVED, ChangeKind.CANCELLED})
# Whether the date is on or off. These are emailed too.
EMAILED_KINDS = URGENT_KINDS | {ChangeKind.RESTORED}


@dataclass(frozen=True)
class Notice:
    """One person's notice, and the outbox payload. The text is finished here
    because the event may be deleted before the worker sends it."""

    change_id: str
    slug: str
    kind: str
    title: str
    body: str
    urgent: bool
    # ISO: the earliest old or new start of the person's dates in this edit. When
    # not urgent, a start already past counts only if there is no other.
    starts_at: str
    date_ids: tuple[int, ...]  # the dates it counts
    restored_ids: tuple[int, ...]  # the dates it brings back, counted or not
    tells: tuple[str, ...]  # what it states: "status", "time", "place", "venue"
    # It says more than that dates are off or back on. A "back on" without news
    # is not sent to someone who never heard of the cancellation.
    news: bool

    @classmethod
    def from_payload(cls, payload: dict[str, Any]) -> "Notice":
        """Raises ``ValueError`` for a payload this version cannot read."""
        try:
            # Rows from before ``news`` have none, and are sent.
            payload = {"news": True, **payload}
            values = {field.name: payload[field.name] for field in fields(cls)}
            for name in ("date_ids", "restored_ids", "tells"):  # JSON has no tuples
                values[name] = tuple(values[name])
            notice = cls(**values)
            datetime.fromisoformat(notice.starts_at)
        except (KeyError, TypeError) as exc:
            raise ValueError("not a notice payload") from exc
        return notice

    def overtaken_by(self, later: Sequence["Notice"]) -> bool:
        """Whether ``later`` notices of the same event to the same person, oldest
        first, leave this one with nothing true or new to say about any of its
        dates. A cancellation counts for the dates not brought back since, and is
        itself overtaken for a date that any later edit brought back."""
        covered: set[int] = set()
        restored: set[int] = set()
        for notice in reversed(later):
            if set(self.tells) <= set(notice.tells):
                covered.update(notice.date_ids)
            elif notice.kind in URGENT_KINDS:
                covered.update(set(notice.date_ids) - restored)
            restored.update(notice.restored_ids)
            if self.urgent:
                covered.update(notice.restored_ids)
        return covered.issuperset(self.date_ids)


def compose(change: EventChange, user_id: int) -> Notice | None:
    """What ``user_id`` is told about ``change``; None when that is nothing."""
    if user_id in (change.host_id, change.actor_id):
        return None
    dates = [row for row in change.dates if user_id in row.attending_user_ids]
    return _word(change, dates) if dates else None


def compose_all(change: EventChange) -> dict[int, Notice]:
    """``compose`` for everyone who is told something, by user id."""
    dates_by_user: dict[int, list[DateChange]] = defaultdict(list)
    for row in change.dates:
        for user_id in row.attending_user_ids:
            dates_by_user[user_id].append(row)
    return {
        user_id: _word(change, dates_by_user[user_id])
        for user_id in sorted(dates_by_user)
        if user_id not in (change.host_id, change.actor_id)
    }


def on_event_changed(sender: Any, change: EventChange, **kwargs: Any) -> None:
    """The ``event_changed`` receiver. The rows are written with the edit, so
    they exist exactly when it does; reconciliation sends any whose task is
    lost."""
    everyone = compose_all(change)
    there = _hold_accounts(everyone)
    everyone = {pk: notice for pk, notice in everyone.items() if pk in there}
    emailed = {pk: note for pk, note in everyone.items() if note.kind in EMAILED_KINDS}
    batches: list[tuple[str, str, list[int]]] = []
    # Phone push first: its rows are the record a later attempt on any channel
    # is checked against (``tasks._overtaken``).
    for kind, notices in (
        (delivery.Kind.EVENT_PUSH, everyone),
        (delivery.Kind.EVENT_WEB_PUSH, everyone),
        (delivery.Kind.EVENT_EMAIL, emailed),
    ):
        batch_id = delivery.record_each(
            kind,
            "event_notice",
            {pk: asdict(notice) for pk, notice in notices.items()},
            subject_key=str(change.change_id),
        )
        if batch_id is not None:
            batches.append((kind, batch_id, list(notices)))
    if batches:
        transaction.on_commit(lambda: _enqueue(batches))


# Who still has an account. An outbox row for one deleted since the attendees
# were read would fail its foreign key at COMMIT and undo the host's edit, so
# each row is held until then. KEY SHARE is the weakest lock a deletion waits
# for, and the one the foreign key takes itself: it lets sign-ins and
# ``create_event`` (NO KEY UPDATE) through, and other edits. Django has no
# option for it. It waits for a row that is locked, never skips it: skipping
# would lose that person's notice.
#
# Lock order. An edit holds its event, then its dates, and comes here last. The
# deletion job (``apps.users.deletion``) holds the user, then the events that
# user hosts, and comes here too when it cancels them.
#
# * Two edits: only shared locks meet here, so neither waits, also when two
#   hosts attend each other's events.
# * An edit and the deletion of someone attending: the edit waits. The job wants
#   that person's own events, never this one, whose host is not told. They can
#   still deadlock over a row both change, for example that person's "not
#   attending" reply on a date the edit deletes, the event itself when they
#   uploaded its cover, or their report on an event that staff remove.
# * Two deletions of hosts who attend each other's events: each holds its own
#   user and wants the other's. A deadlock.
#
# The foreign key took the same locks at COMMIT, so none of these deadlocks is new.
# PostgreSQL ends one of the two transactions, whichever finds the deadlock, and
# nothing of it stays: an edit answers with an error and can be sent again; a
# deletion step is not recorded, and its task runs it again. The notices are
# written in the same transaction, so nobody is told of what did not happen.
HOLD_ACCOUNTS = "SELECT id FROM auth_user WHERE id = ANY(%s) ORDER BY id FOR KEY SHARE"


def _hold_accounts(user_ids: Iterable[int]) -> set[int]:
    wanted = list(user_ids)
    if not wanted:
        return set()
    with connection.cursor() as cursor:
        cursor.execute(HOLD_ACCOUNTS, [wanted])
        return {pk for (pk,) in cursor.fetchall()}


def _enqueue(batches: list[tuple[str, str, list[int]]]) -> None:
    from .tasks import BATCH_TASKS, recipient_chunks

    for kind, batch_id, user_ids in batches:
        for chunk in recipient_chunks(user_ids):
            try:
                BATCH_TASKS[kind].delay(chunk, batch_id)
            except SoftTimeLimitExceeded:
                raise
            except Exception:
                log_broker_failure(
                    logger, "[CELERY] events_host: failed to enqueue %s", kind
                )


# --- the words ------------------------------------------------------------------


def _word(change: EventChange, dates: Sequence[DateChange]) -> Notice:
    """The notice for a person attending ``dates``, which is not empty."""
    kind = min((row.kind for row in dates), key=KIND_ORDER.index)
    counted = [row for row in dates if row.kind == kind]
    tells = {"status"}
    if kind == ChangeKind.CHANGED:
        # Another person's date may have moved when none of this person's did.
        moved = [row for row in counted if _moved(row)]
        counted = moved or counted
        tells = {"time"} if moved else set()
    elif kind == ChangeKind.RESTORED and len(counted) == 1 and not change.all_day:
        tells.add("time")
    if kind not in URGENT_KINDS:
        # While a date was off, whichever part of the place changed.
        off = any(row.place_changed_while_off for row in counted)
        if change.place_changed or off:
            tells.add("place")
        if change.venue_changed or off:
            tells.add("venue")
    label, body = _copy(change, kind, counted, tells)
    others = any(row.kind != kind for row in dates)
    if others:
        body += " Other dates you planned to attend have changed too."
    starts = [at for row in dates for at in (row.old_starts_at, row.starts_at)]
    if kind not in URGENT_KINDS:
        now = timezone.now()
        starts = [at for at in starts if at > now] or starts
    return Notice(
        change_id=str(change.change_id),
        slug=change.slug,
        kind=kind.value,
        title=f"{label}: {_one_line(change.title)}",
        body=body,
        urgent=kind in URGENT_KINDS,
        starts_at=min(starts).isoformat(),
        date_ids=tuple(sorted(row.date_id for row in counted)),
        restored_ids=tuple(
            sorted(row.date_id for row in dates if row.kind == ChangeKind.RESTORED)
        ),
        tells=tuple(sorted(tells)),
        news=kind == ChangeKind.CHANGED
        or (
            kind == ChangeKind.RESTORED
            and ("place" in tells or others or any(map(_moved, counted)))
        ),
    )


def _copy(
    change: EventChange, kind: ChangeKind, dates: Sequence[DateChange], tells: set[str]
) -> tuple[str, str]:
    """The title's label and the body, about the counted ``dates``."""
    # An online event has no place to take the zone from, and after a zone edit
    # the old and the new clock could be confused.
    named = change.online or change.timezone != change.old_timezone
    if kind == ChangeKind.REMOVED:
        return "Cancelled", "This event was removed and won't take place."
    if kind == ChangeKind.CANCELLED:
        if len(dates) > 1:
            return (
                "Cancelled",
                f"{len(dates)} dates you planned to attend are cancelled.",
            )
        # The date keeps the instant it had, so it shows on the clock its
        # members knew, even when the same edit changed the zone or all-day.
        clock = _Clock(change.old_timezone, change.old_all_day, named)
        return "Cancelled", f"{clock.start(dates[0].old_starts_at)} is cancelled."

    # The zone may have changed while a date was off. Its members would then read
    # the same clock time and think that nothing had moved.
    named = named or (kind == ChangeKind.RESTORED and any(map(_moved, dates)))
    clock = _Clock(change.timezone, change.all_day, named)
    place = ", ".join(filter(None, map(_one_line, (change.venue_name, change.city))))
    if tells <= {"place", "venue"}:
        if "venue" not in tells:
            return (
                "Place updated",
                "The address or link has changed. See the event page.",
            )
        if change.online:
            return "New place", "Now online."
        at = "at" if _one_line(change.venue_name) else "in"
        return "New place", f"Now {at} {place}."
    if kind == ChangeKind.RESTORED:
        label = "Back on"
        if len(dates) > 1:
            times = ", with new times" if any(map(_moved, dates)) else ""
            body = f"{len(dates)} dates are back on{times}."
        else:
            body = clock.back_on(dates[0])
    else:
        label = "New time"
        if len(dates) > 1:
            body = f"{len(dates)} dates you planned to attend have new times."
        elif _start_moved(dates[0]):
            body = f"Now {clock.start(dates[0].starts_at)}."
        else:
            body = clock.new_end(dates[0])
    if "place" in tells:
        if "venue" not in tells:
            body += " The address or link has changed too."
        else:
            body += " It's now online." if change.online else f" New place: {place}."
    return label, body


def _start_moved(row: DateChange) -> bool:
    moved: bool = row.starts_at != row.old_starts_at
    return moved


def _moved(row: DateChange) -> bool:
    """The start or the end, in this edit or while the date was off."""
    moved: bool = (
        _start_moved(row)
        or row.ends_at != row.old_ends_at
        or row.time_changed_while_off
    )
    return moved


def _one_line(text: str) -> str:
    """Member-written text on one line: a line break in it would reach the
    email subject."""
    return " ".join(text.split())


class _Clock:
    """Dates as they read in an event's zone, like "Sat, May 1, 9:00 AM", or
    "Sat, May 1, 9:00 AM MDT" when the zone is ``named``."""

    def __init__(self, zone: str, all_day: bool, named: bool):
        self.zone = ZoneInfo(zone)
        self.all_day = all_day
        self.named = named
        self.this_year = timezone.now().astimezone(self.zone).year

    def start(self, moment: datetime) -> str:
        local = moment.astimezone(self.zone)
        if self.all_day:
            return self._day(local)
        return f"{self._day(local)}, {self._time(local)}"

    def new_end(self, row: DateChange) -> str:
        """The body for a date of which only the end moved."""
        return f"{self.start(row.starts_at)} now ends {self.end(row)}."

    def back_on(self, row: DateChange) -> str:
        """The body for one restored date, with its end if its times are new."""
        body = f"{self.start(row.starts_at)} is back on."
        if not _moved(row):
            return body
        first = row.starts_at.astimezone(self.zone).date()
        if self.all_day and last_day(row.ends_at, self.zone) == first:
            # One day is what a date without an end says, unless this edit took
            # days off. By length: its old times may be on another zone's clock,
            # and a day can have 25 hours.
            if row.old_ends_at - row.old_starts_at <= timedelta(hours=25):
                return body
            return f"{body} It now ends the same day."
        return f"{body} It now ends {self.end(row)}."

    def end(self, row: DateChange) -> str:
        """Like "at 1:00 PM", "Sun, May 2, 2:00 AM" or, all day, "Sun, May 2"."""
        start, end = (at.astimezone(self.zone) for at in (row.starts_at, row.ends_at))
        if self.all_day:
            return self._day(last_day(row.ends_at, self.zone))
        if start.date() == end.date():
            return f"at {self._time(end)}"
        return f"{self._day(end)}, {self._time(end)}"

    # Not ``%-d`` and ``%-I``: not every platform has them.

    def _day(self, local: date) -> str:
        year = "" if local.year == self.this_year else f", {local.year}"
        return f"{local:%a, %b} {local.day}{year}"

    def _time(self, local: datetime) -> str:
        zone = f" {_zone_label(local)}" if self.named else ""
        return f"{local.hour % 12 or 12}:{local:%M %p}{zone}"


def _zone_label(local: datetime) -> str:
    """Like "MDT", or "GMT-3" for a zone with no lettered abbreviation."""
    name = local.tzname() or ""
    if name.isalpha():
        return name
    minutes = int((local.utcoffset() or timedelta()).total_seconds() // 60)
    hours, rest = divmod(abs(minutes), 60)
    return f"GMT{'-' if minutes < 0 else '+'}{hours}" + (f":{rest:02}" if rest else "")
