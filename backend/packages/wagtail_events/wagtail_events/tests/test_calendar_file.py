from datetime import UTC, date, datetime, timedelta

import pytest
from wagtail_events.api.serializers import form_values
from wagtail_events.calendar_file import build
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import cancel_date, restore_date
from wagtail_events.tests.factories import make_event

NOW = datetime(2027, 4, 20, 12, tzinfo=UTC)
pytestmark = pytest.mark.django_db


@pytest.fixture
def event(clock):
    """Saturday 1 May 2027, 09:00 to 13:00 in Edmonton."""
    return make_event(description="Bring a pot.", address="1 Elm St")


def text_of(event, *, event_url="https://example.com/e", now=NOW):
    body = build(event, event.dates.order_by("starts_at"), event_url=event_url, now=now)
    return body.decode()


def lines_of(event, **kwargs):
    """The logical lines: unfolded."""
    return text_of(event, **kwargs).replace("\r\n ", "").split("\r\n")


def test_one_date_as_a_calendar(event):
    row = event.dates.get()

    assert lines_of(event) == [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//wagtail_events//EN",
        "CALSCALE:GREGORIAN",
        "BEGIN:VEVENT",
        f"UID:{row.uuid}@wagtail-events",
        "DTSTAMP:20270420T120000Z",
        "DTSTART:20270501T150000Z",
        "DTEND:20270501T190000Z",
        "SUMMARY:Spring plant market",
        "DESCRIPTION:Bring a pot.",
        "LOCATION:Community hall\\, 1 Elm St\\, Calgary\\, AB",
        f"URL:https://example.com/e?date={row.uuid}",
        "END:VEVENT",
        "END:VCALENDAR",
        "",
    ]


def test_lines_end_crlf_and_fold_at_75_bytes(event):
    event.title = "Échange de boutures à l'érablière — " * 3
    event.description = "🌱" * 60
    body = build(event, event.dates.all(), event_url="", now=NOW)

    assert body.endswith(b"\r\n")
    pieces = body[:-2].split(b"\r\n")
    assert all(b"\r" not in p and b"\n" not in p for p in pieces)
    assert max(len(p) for p in pieces) <= 75
    for piece in pieces:
        piece.decode()  # No character is split across two lines.
    assert any(piece.startswith(b" ") for piece in pieces)
    unfolded = body.replace(b"\r\n ", b"").decode()
    assert f"SUMMARY:{event.title}\r\n" in unfolded
    assert f"DESCRIPTION:{event.description}\r\n" in unfolded


@pytest.mark.parametrize("length", [66, 67, 68, 141, 142])
def test_folding_at_the_limit(event, length):
    event.title = "a" * length
    pieces = text_of(event).split("\r\n")

    assert max(len(p) for p in pieces) <= 75
    assert f"SUMMARY:{event.title}" in lines_of(event)
    # "SUMMARY:" is 8 bytes, so 67 fill one line and 141 two.
    folded = sum(p.startswith(" ") for p in pieces)
    assert folded == {66: 0, 67: 0, 68: 1, 141: 1, 142: 2}[length]


def test_text_cannot_add_calendar_lines(event):
    event.title = "Sale\r\nATTENDEE:mailto:x@example.com; big, one"
    body = build(event, event.dates.all(), event_url="", now=NOW).decode()
    assert "\r\nATTENDEE" not in body
    assert "SUMMARY:Sale\\nATTENDEE:mailto:x@example.com\\; big\\, one" in body.replace(
        "\r\n ", ""
    )


@pytest.mark.parametrize(
    "line_break", ["\r\n", "\n", "\r", "\x0b", "\x0c", "\x85", "\u2028", "\u2029"]
)
def test_every_kind_of_line_break_is_escaped(event, line_break):
    event.title = f"one{line_break}two"

    assert "SUMMARY:one\\ntwo" in lines_of(event)


def test_backslashes_and_control_characters(event):
    event.title = "a\\n;\x00b\x07c\x7f\x9fd\te"

    assert "SUMMARY:a\\\\n\\;bcde" in lines_of(event)


def test_a_url_cannot_add_lines_either(event):
    body = text_of(event, event_url="https://example.com/e\r\nATTENDEE:x")

    assert "\r\nATTENDEE" not in body


@pytest.mark.parametrize(
    "event_url, link",
    [
        ("https://example.com/e", "https://example.com/e?date={}"),
        ("https://example.com/?e=1", "https://example.com/?e=1&date={}"),
        ("https://example.com/e#when", "https://example.com/e?date={}#when"),
        ("https://example.com/?e=1#a?b", "https://example.com/?e=1&date={}#a?b"),
    ],
)
def test_each_date_links_to_itself(clock, event_url, link):
    event = make_event(rule=RepeatRule(1, (5,), date(2027, 5, 8)))
    first, second = event.dates.order_by("starts_at")

    links = [x for x in lines_of(event, event_url=event_url) if x.startswith("URL:")]

    assert links == [f"URL:{link.format(row.uuid)}" for row in (first, second)]


def test_a_long_link_and_place_are_folded(event):
    event.address = "1 Elm Street, the door behind the greenhouse " * 2
    pieces = text_of(event, event_url=f"https://example.com/{'e' * 60}").split("\r\n")

    assert max(len(piece) for piece in pieces) <= 75
    lines = lines_of(event, event_url=f"https://example.com/{'e' * 60}")
    assert f"URL:https://example.com/{'e' * 60}?date={event.dates.get().uuid}" in lines
    assert any(x.startswith("LOCATION:") and x.endswith("Calgary\\, AB") for x in lines)


def test_times_are_utc(event):
    lines = lines_of(event, now=NOW.astimezone(datetime.now().astimezone().tzinfo))

    assert "DTSTART:20270501T150000Z" in lines
    assert "DTEND:20270501T190000Z" in lines
    assert "DTSTAMP:20270420T120000Z" in lines
    assert not any("TZID" in line for line in lines)


@pytest.mark.parametrize("zone", ["America/Edmonton", "Australia/Sydney"])
def test_all_day_uses_date_values(clock, zone):
    event = make_event(start="2027-05-01T00:00", hours=48, tz=zone, all_day=True)

    lines = lines_of(event)

    assert "DTSTART;VALUE=DATE:20270501" in lines
    assert "DTEND;VALUE=DATE:20270503" in lines  # The day after the last.


@pytest.mark.parametrize(
    "zone,day,after",
    [
        # Midnight does not exist at the end of these days.
        ("Africa/Cairo", "2027-04-29", "20270430"),
        ("America/Santiago", "2027-09-04", "20270905"),
        # Nor at the start of this one.
        ("America/Santiago", "2027-09-05", "20270906"),
    ],
)
def test_all_day_next_to_a_skipped_midnight(clock, zone, day, after):
    event = make_event(start=f"{day}T00:00", hours=24, tz=zone, all_day=True)

    lines = lines_of(event)

    assert f"DTSTART;VALUE=DATE:{day.replace('-', '')}" in lines
    assert f"DTEND;VALUE=DATE:{after}" in lines
    # The edit form reads the wall time as typed, so it has no such error.
    assert form_values(event)["end_date"] == date.fromisoformat(day)


def test_an_old_timed_date_of_an_all_day_event_still_ends_after_it_starts(clock):
    event = make_event(all_day=True)  # Its one date runs 09:00 to 13:00.

    lines = lines_of(event)

    assert "DTSTART;VALUE=DATE:20270501" in lines
    assert "DTEND;VALUE=DATE:20270502" in lines


def test_cancelled_date_has_status_cancelled(clock):
    event = make_event(rule=RepeatRule(1, (5,), date(2027, 5, 8)))
    first = event.dates.order_by("starts_at").first()
    first.cancelled_at = NOW
    first.save(update_fields=["cancelled_at"])

    events = text_of(event).split("BEGIN:VEVENT")[1:]

    assert ["STATUS:CANCELLED" in block for block in events] == [True, False]


def test_restored_date_keeps_its_uid_and_loses_its_status(clock):
    event = make_event(rule=RepeatRule(1, (5,), date(2027, 5, 8)))
    before = lines_of(event)
    row = cancel_date(event.dates.order_by("starts_at").first(), actor=None)
    assert "STATUS:CANCELLED" in lines_of(event)

    restore_date(row, actor=None)

    assert f"UID:{row.uuid}@wagtail-events" in before
    assert lines_of(event) == before


def test_uid_is_stable_per_date(clock):
    event = make_event(rule=RepeatRule(1, (5,), date(2027, 5, 15)))

    def uids():
        return [line for line in lines_of(event) if line.startswith("UID:")]

    before = uids()
    assert len(set(before)) == 3
    event.title = "Renamed"
    for row in event.dates.all():
        row.starts_at += timedelta(hours=1)
        row.ends_at += timedelta(hours=1)
        row.save()
    assert uids() == before


def test_description_carries_the_note_of_its_date(event):
    row = event.dates.get()
    row.note = "Use the back door"
    row.save(update_fields=["note"])

    assert "DESCRIPTION:Bring a pot.\\n\\nUse the back door" in lines_of(event)

    event.description = ""
    assert "DESCRIPTION:Use the back door" in lines_of(event)


def test_online_url_is_the_location_without_a_venue(clock):
    event = make_event(
        venue_name="",
        city="",
        region="",
        country="",
        online_url="https://meet.example.com/a,b",
    )

    lines = lines_of(event, event_url="")

    assert "LOCATION:https://meet.example.com/a\\,b" in lines
    assert not any(line.startswith(("URL", "DESCRIPTION")) for line in lines)


@pytest.mark.parametrize(
    "place, location",
    [
        ({"venue_name": "Hall", "address": "1 Elm St"}, "Hall, 1 Elm St, Calgary, AB"),
        ({"venue_name": "Hall"}, "Hall, Calgary, AB"),
        ({"venue_name": "", "address": "12 Main St"}, "12 Main St, Calgary, AB"),
        ({"venue_name": ""}, "Calgary, AB"),
        ({"venue_name": "Hall", "region": ""}, "Hall, Calgary"),
    ],
)
def test_the_location_is_the_whole_place(clock, place, location):
    """The link is only another way to take part."""
    event = make_event(online_url="https://meet.example.com/a", **place)
    location = location.replace(",", "\\,")

    assert f"LOCATION:{location}" in lines_of(event, event_url="")
