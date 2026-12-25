"""An event's dates as an iCalendar file (RFC 5545).

It holds what anyone may read on the event page and nothing about people.
"""

import unicodedata
from collections.abc import Iterable
from datetime import UTC, datetime, timedelta
from uuid import UUID
from zoneinfo import ZoneInfo

from .models import Event, EventDate
from .recurrence import last_day

LINE_BYTES = 75


def build(
    event: Event, dates: Iterable[EventDate], *, event_url: str, now: datetime
) -> bytes:
    """One VEVENT for each of ``dates``, in the order given. Each links to
    ``event_url`` opened at its date."""
    lines = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//wagtail_events//EN",
        "CALSCALE:GREGORIAN",
    ]
    place = (event.venue_name, event.address, event.city, event.region)
    location = event.online_url if event.is_online else ", ".join(filter(None, place))
    for row in dates:
        # The uuid alone identifies the date, so importing again updates it.
        lines += ["BEGIN:VEVENT", f"UID:{row.uuid}@wagtail-events"]
        lines.append(f"DTSTAMP:{_utc(now)}")
        lines += _times(event, row)
        lines.append(f"SUMMARY:{_text(event.title)}")
        description = "\n\n".join(
            part for part in (event.description, row.note) if part
        )
        if description:
            lines.append(f"DESCRIPTION:{_text(description)}")
        if location:
            lines.append(f"LOCATION:{_text(location)}")
        if event_url:
            # A URI is not escaped, only kept to its own line.
            lines.append(f"URL:{_printable(at_date(event_url, row.uuid))}")
        if row.cancelled_at is not None:
            lines.append("STATUS:CANCELLED")
        lines.append("END:VEVENT")
    lines.append("END:VCALENDAR")
    return b"".join(_folded(line) + b"\r\n" for line in lines)


def at_date(url: str, date_uuid: UUID) -> str:
    """The event page at ``url``, opened at one of its dates. ``url`` may already
    hold a query or a fragment."""
    base, mark, fragment = url.partition("#")
    return f"{base}{'&' if '?' in base else '?'}date={date_uuid}{mark}{fragment}"


def _times(event: Event, row: EventDate) -> list[str]:
    if not event.all_day:
        return [f"DTSTART:{_utc(row.starts_at)}", f"DTEND:{_utc(row.ends_at)}"]
    zone = ZoneInfo(event.timezone)
    start = row.starts_at.astimezone(zone)
    # DTEND is the day after the last.
    after = last_day(row.ends_at, zone) + timedelta(days=1)
    return [f"DTSTART;VALUE=DATE:{start:%Y%m%d}", f"DTEND;VALUE=DATE:{after:%Y%m%d}"]


def _utc(moment: datetime) -> str:
    return f"{moment.astimezone(UTC):%Y%m%dT%H%M%SZ}"


def _printable(value: str) -> str:
    return "".join(char for char in value if unicodedata.category(char) != "Cc")


def _text(value: str) -> str:
    """``value`` as a TEXT value: it cannot end its line or its property."""
    value = value.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,")
    # splitlines() knows every character that breaks a line.
    return "\\n".join(_printable(line) for line in value.splitlines())


def _folded(line: str) -> bytes:
    """``line`` in pieces of at most 75 bytes, each a whole number of
    characters. The space that marks a continuation counts."""
    pieces = [b""]
    for char in line:
        encoded = char.encode()
        if len(pieces[-1]) + len(encoded) > LINE_BYTES:
            pieces.append(b" ")
        pieces[-1] += encoded
    return b"\r\n".join(pieces)
