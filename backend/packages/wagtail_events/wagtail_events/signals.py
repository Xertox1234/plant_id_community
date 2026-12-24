"""The one signal the package sends when an edit affects upcoming dates.

``event_changed`` is sent with ``Signal.send`` inside the transaction of the
write that caused it, so a receiver that raises rolls the edit back. A receiver
that hands off to a worker or the network should use ``transaction.on_commit``.
"""

from dataclasses import dataclass
from datetime import datetime
from enum import StrEnum
from uuid import UUID

from django.dispatch import Signal


class ChangeKind(StrEnum):
    CANCELLED = "cancelled"
    CHANGED = "changed"
    RESTORED = "restored"
    REMOVED = "removed"


@dataclass(frozen=True)
class DateChange:
    date_id: int
    kind: ChangeKind
    old_starts_at: datetime
    old_ends_at: datetime
    starts_at: datetime
    ends_at: datetime
    # Read before any row is deleted. Members who said "not attending" are out.
    attending_user_ids: tuple[int, ...]
    # For a restored date: what earlier edits changed while it was off, which
    # nobody was told. Whichever part of the event's place changed.
    place_changed_while_off: bool = False
    # Its start or end. The old times above are then not the ones its members
    # knew.
    time_changed_while_off: bool = False


@dataclass(frozen=True)
class EventChange:
    change_id: UUID  # new for each edit
    event_id: int
    slug: str
    title: str
    timezone: str
    # The zone before this edit. A cancelled date keeps the instant it had there.
    old_timezone: str
    all_day: bool
    old_all_day: bool
    host_id: int | None
    actor_id: int | None
    venue_name: str
    city: str
    online: bool  # only online: ``Event.is_online``
    # In this edit. What changed while a date was off is on its ``DateChange``.
    place_changed: bool
    # The venue, city, region or country changed, or it moved online or back.
    # False with ``place_changed``: only the address or the link did.
    venue_changed: bool
    # The start or the end of a date moved, in this edit.
    time_changed: bool
    dates: tuple[DateChange, ...]  # never empty, by start


# send(sender=Event, change=EventChange)
event_changed = Signal()
