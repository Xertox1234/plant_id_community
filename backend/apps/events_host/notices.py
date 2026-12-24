"""What a member is told when an event they planned to attend changes.

``on_event_changed`` receives the package's one signal per edit, inside the
edit's transaction. It words one notice per person, from the dates that person
attends, writes it to the delivery outbox and queues the sends
(``apps.events_host.tasks``) for after the commit.
"""

import logging
from collections import defaultdict
from collections.abc import Sequence
from dataclasses import asdict, dataclass, fields
from datetime import date, datetime
from typing import Any
from zoneinfo import ZoneInfo

from apps.core import delivery
from apps.core.notification_ops import log_broker_failure
from django.db import transaction
from django.utils import timezone
from wagtail_events.recurrence import last_day
from wagtail_events.signals import ChangeKind, DateChange, EventChange

logger = logging.getLogger(__name__)

# When one edit does several things to a person's dates, they hear the first.
KIND_ORDER = (
    ChangeKind.REMOVED,
    ChangeKind.CANCELLED,
    ChangeKind.CHANGED,
    ChangeKind.RESTORED,
)
# The date is off. These are emailed too, and may break quiet hours.
URGENT_KINDS = frozenset({ChangeKind.REMOVED, ChangeKind.CANCELLED})


@dataclass(frozen=True)
class Notice:
    """One person's notice, and the outbox payload. The text is finished here
    because the event may be deleted before the worker sends it."""

    slug: str
    kind: str
    title: str
    body: str
    urgent: bool
    starts_at: str  # ISO: the earliest date it is about

    @classmethod
    def from_payload(cls, payload: dict[str, Any]) -> "Notice":
        """Raises ``ValueError`` for a payload this version cannot read."""
        try:
            notice = cls(**{field.name: payload[field.name] for field in fields(cls)})
            datetime.fromisoformat(notice.starts_at)
        except (KeyError, TypeError) as exc:
            raise ValueError("not a notice payload") from exc
        return notice


def compose(change: EventChange, user_id: int) -> Notice | None:
    """What ``user_id`` is told about ``change``; None when that is nothing."""
    if user_id in (change.host_id, change.actor_id):
        return None
    dates = [row for row in change.dates if user_id in row.attending_user_ids]
    return _word(change, dates) if dates else None


def recipients_by_notice(change: EventChange) -> dict[Notice, list[int]]:
    """``compose`` for everyone attending, grouped by what they are told."""
    dates_by_user: dict[int, list[DateChange]] = defaultdict(list)
    for row in change.dates:
        for user_id in row.attending_user_ids:
            dates_by_user[user_id].append(row)
    groups: dict[Notice, list[int]] = defaultdict(list)
    for user_id in sorted(dates_by_user):
        if user_id not in (change.host_id, change.actor_id):
            groups[_word(change, dates_by_user[user_id])].append(user_id)
    return groups


def on_event_changed(sender: Any, change: EventChange, **kwargs: Any) -> None:
    """The ``event_changed`` receiver. The rows are written with the edit, so
    they exist exactly when it does; reconciliation sends any whose task is
    lost."""
    batches: list[tuple[str, str, list[int]]] = []
    for notice, user_ids in recipients_by_notice(change).items():
        kinds = [delivery.Kind.EVENT_PUSH, delivery.Kind.EVENT_WEB_PUSH]
        if notice.kind in URGENT_KINDS:
            kinds.append(delivery.Kind.EVENT_EMAIL)
        for kind in kinds:
            batch_id = delivery.record_batch(
                kind,
                notice.kind,
                user_ids,
                asdict(notice),
                subject_key=str(change.change_id),
            )
            if batch_id is not None:
                batches.append((kind, batch_id, user_ids))
    if batches:
        transaction.on_commit(lambda: _enqueue(batches))


def _enqueue(batches: list[tuple[str, str, list[int]]]) -> None:
    from .tasks import BATCH_TASKS, recipient_chunks

    for kind, batch_id, user_ids in batches:
        for chunk in recipient_chunks(user_ids):
            try:
                BATCH_TASKS[kind].delay(chunk, batch_id)
            except Exception:
                log_broker_failure(
                    logger, "[CELERY] events_host: failed to enqueue %s", kind
                )


# --- the words ------------------------------------------------------------------


def _word(change: EventChange, dates: Sequence[DateChange]) -> Notice:
    """The notice for a person attending ``dates``, which is not empty."""
    kind = min((row.kind for row in dates), key=KIND_ORDER.index)
    dates = [row for row in dates if row.kind == kind]
    label, body = _copy(change, kind, dates)
    urgent = kind in URGENT_KINDS
    return Notice(
        slug=change.slug,
        kind=kind.value,
        title=f"{label}: {_one_line(change.title)}",
        body=body,
        urgent=urgent,
        starts_at=min(
            row.old_starts_at if urgent else row.starts_at for row in dates
        ).isoformat(),
    )


def _copy(
    change: EventChange, kind: ChangeKind, dates: Sequence[DateChange]
) -> tuple[str, str]:
    """The title's label and the body."""
    if kind == ChangeKind.REMOVED:
        return "Cancelled", "This event was removed and won't take place."
    if kind == ChangeKind.CANCELLED:
        if len(dates) > 1:
            return (
                "Cancelled",
                f"{len(dates)} dates you planned to attend are cancelled.",
            )
        # The date keeps the instant it had, so it shows on the clock its
        # members knew, even when the same edit changed the zone.
        when = _Clock(change.old_timezone, change.all_day).start(dates[0].old_starts_at)
        return "Cancelled", f"{when} is cancelled."
    clock = _Clock(change.timezone, change.all_day)
    if kind == ChangeKind.RESTORED:
        if len(dates) > 1:
            return "Back on", f"{len(dates)} dates are back on."
        return "Back on", f"{clock.start(dates[0].starts_at)} is back on."

    place = ", ".join(filter(None, map(_one_line, (change.venue_name, change.city))))
    # Another person's date may have moved when none of this person's did.
    moved = [
        row for row in dates if _start_moved(row) or row.ends_at != row.old_ends_at
    ]
    if not moved:
        return "New place", "Now online." if change.online else f"Now at {place}."
    if len(moved) > 1:
        body = f"{len(moved)} dates you planned to attend have new times."
    elif _start_moved(moved[0]):
        body = f"Now {clock.start(moved[0].starts_at)}."
    else:
        body = clock.new_end(moved[0])
    if change.place_changed:
        body += " It's now online." if change.online else f" New place: {place}."
    return "New time", body


def _start_moved(row: DateChange) -> bool:
    moved: bool = row.starts_at != row.old_starts_at
    return moved


def _one_line(text: str) -> str:
    """Member-written text on one line: a line break in it would reach the
    email subject."""
    return " ".join(text.split())


class _Clock:
    """Dates as they read in an event's zone, like "Sat, May 1, 9:00 AM"."""

    def __init__(self, zone: str, all_day: bool):
        self.zone = ZoneInfo(zone)
        self.all_day = all_day
        self.this_year = timezone.now().astimezone(self.zone).year

    def start(self, moment: datetime) -> str:
        local = moment.astimezone(self.zone)
        if self.all_day:
            return self._day(local)
        return f"{self._day(local)}, {self._time(local)}"

    def new_end(self, row: DateChange) -> str:
        """The body for a date of which only the end moved."""
        start, end = (at.astimezone(self.zone) for at in (row.starts_at, row.ends_at))
        if self.all_day:
            until = self._day(last_day(row.ends_at, self.zone))
        elif start.date() == end.date():
            until = f"at {self._time(end)}"
        else:
            until = f"{self._day(end)}, {self._time(end)}"
        return f"{self.start(row.starts_at)} now ends {until}."

    # Not ``%-d`` and ``%-I``: not every platform has them.

    def _day(self, local: date) -> str:
        year = "" if local.year == self.this_year else f", {local.year}"
        return f"{local:%a, %b} {local.day}{year}"

    def _time(self, local: datetime) -> str:
        return f"{local.hour % 12 or 12}:{local:%M %p}"
