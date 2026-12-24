"""Who hears about an event change, and in what words."""

import uuid
from dataclasses import asdict, replace
from datetime import date, datetime, timedelta
from datetime import timezone as dt_timezone
from unittest.mock import patch
from zoneinfo import ZoneInfo

import pytest
from apps.core.models import DeliveryIntent
from apps.events_host import notices, tasks
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from freezegun import freeze_time
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    remove_event,
    restore_event,
    update_date,
    update_event,
)
from wagtail_events.signals import ChangeKind, DateChange, EventChange
from wagtail_events.tests.factories import event_data, make_attendance, make_event

Kind = DeliveryIntent.Kind
HOUR = timedelta(hours=1)
DAY = timedelta(days=1)
# Saturday 1 May 2027, 09:00 to 13:00 in Edmonton.
START = datetime(2027, 5, 1, 15, tzinfo=dt_timezone.utc)
END = START + 4 * HOUR
# "MDT" or "CST", as the installed time zone data has it: Alberta's clocks stopped
# changing in 2026.
ZONE = START.astimezone(ZoneInfo("America/Edmonton")).tzname()
HOST, EDITOR, MEMBER, OTHER = 1, 2, 3, 4
TITLE = "Spring plant market"


def date_row(
    kind, *, by=0, start=START, end=END, moved=0 * HOUR, end_moved=None, who, **marks
):
    """A date ``by`` days on, moved by ``moved`` (its end by ``end_moved``)."""
    start, end = start + by * DAY, end + by * DAY
    return DateChange(
        date_id=by + 1,
        kind=kind,
        old_starts_at=start,
        old_ends_at=end,
        starts_at=start + moved,
        ends_at=end + (moved if end_moved is None else end_moved),
        attending_user_ids=tuple(who),
        **marks,
    )


def change(*dates, **fields):
    values = {
        "change_id": uuid.uuid4(),
        "event_id": 1,
        "slug": "spring-plant-market-a1b2c3",
        "title": TITLE,
        "timezone": "America/Edmonton",
        "old_timezone": "America/Edmonton",
        "all_day": False,
        "old_all_day": False,
        "host_id": HOST,
        "actor_id": EDITOR,
        "venue_name": "Community hall",
        "city": "Calgary",
        "online": False,
        "place_changed": False,
        "venue_changed": False,
        "time_changed": False,
        **fields,
    }
    return EventChange(dates=dates, **values)


def rows(kind, count, **fields):
    fields.setdefault("who", [MEMBER])
    return [date_row(kind, by=7 * n, **fields) for n in range(count)]


REMOVED, CANCELLED = ChangeKind.REMOVED, ChangeKind.CANCELLED
CHANGED, RESTORED = ChangeKind.CHANGED, ChangeKind.RESTORED
MOVED = {"moved": HOUR}
PLACE = {"place_changed": True, "venue_changed": True}
# Only the address or the link.
DETAILS = {"place_changed": True}
PLACE_OFF = {"place_changed_while_off": True}
TIME_OFF = {"time_changed_while_off": True}
ONLINE = {**PLACE, "online": True, "venue_name": "", "city": ""}
ONLINE_TORONTO = {
    **ONLINE,
    "timezone": "America/Toronto",
    "old_timezone": "America/Toronto",
}
GONE = "This event was removed and won't take place."


@pytest.mark.parametrize(
    "kind, count, row, event, title, body",
    [
        (REMOVED, 1, {}, {}, "Cancelled", GONE),
        (REMOVED, 3, {}, {}, "Cancelled", GONE),
        (CANCELLED, 1, {}, {}, "Cancelled", "Sat, May 1, 9:00 AM is cancelled."),
        (
            CANCELLED,
            3,
            {},
            {},
            "Cancelled",
            "3 dates you planned to attend are cancelled.",
        ),
        (CHANGED, 1, MOVED, {}, "New time", "Now Sat, May 1, 10:00 AM."),
        (
            CHANGED,
            2,
            MOVED,
            {},
            "New time",
            "2 dates you planned to attend have new times.",
        ),
        (CHANGED, 1, {}, PLACE, "New place", "Now at Community hall, Calgary."),
        (CHANGED, 4, {}, PLACE, "New place", "Now at Community hall, Calgary."),
        (RESTORED, 1, {}, {}, "Back on", f"Sat, May 1, 9:00 AM {ZONE} is back on."),
        (RESTORED, 2, {}, {}, "Back on", "2 dates are back on."),
    ],
)
def test_copy_for_each_row(kind, count, row, event, title, body):
    notice = notices.compose(change(*rows(kind, count, **row), **event), MEMBER)
    assert (notice.title, notice.body) == (f"{title}: {TITLE}", body)
    assert notice.kind == kind.value
    assert notice.slug == "spring-plant-market-a1b2c3"
    assert notice.urgent is (kind in (REMOVED, CANCELLED))


@pytest.mark.parametrize(
    "count, row, event, body",
    [
        # Only the end moved.
        (1, {"end_moved": HOUR}, {}, "Sat, May 1, 9:00 AM now ends at 2:00 PM."),
        # To another local day: with its day, and its time as for any timed date.
        (
            1,
            {"end_moved": 13 * HOUR},
            {},
            "Sat, May 1, 9:00 AM now ends Sun, May 2, 2:00 AM.",
        ),
        (
            2,
            {"end_moved": HOUR},
            {},
            "2 dates you planned to attend have new times.",
        ),
        # The time and the place.
        (
            1,
            MOVED,
            PLACE,
            "Now Sat, May 1, 10:00 AM. New place: Community hall, Calgary.",
        ),
        (1, MOVED, ONLINE_TORONTO, "Now Sat, May 1, 12:00 PM EDT. It's now online."),
        (
            2,
            MOVED,
            PLACE,
            "2 dates you planned to attend have new times. "
            "New place: Community hall, Calgary.",
        ),
        (
            2,
            MOVED,
            ONLINE,
            "2 dates you planned to attend have new times. It's now online.",
        ),
    ],
)
def test_new_times_copy(count, row, event, body):
    notice = notices.compose(change(*rows(CHANGED, count, **row), **event), MEMBER)
    assert (notice.title, notice.body) == (f"New time: {TITLE}", body)


ALL_DAY_START = datetime(2027, 5, 1, 6, tzinfo=dt_timezone.utc)


def test_all_day_copy_has_no_time_and_ends_on_its_last_day():
    one_day = {"start": ALL_DAY_START, "end": ALL_DAY_START + DAY}
    moved = change(*rows(CHANGED, 1, **one_day, moved=DAY), all_day=True)
    assert notices.compose(moved, MEMBER).body == "Now Sun, May 2."
    longer = change(*rows(CHANGED, 1, **one_day, end_moved=DAY), all_day=True)
    assert notices.compose(longer, MEMBER).body == "Sat, May 1 now ends Sun, May 2."


def test_online_event_place_change_says_online():
    notice = notices.compose(change(*rows(CHANGED, 1), **ONLINE), MEMBER)
    assert (notice.title, notice.body) == (f"New place: {TITLE}", "Now online.")


def test_a_place_without_a_city_is_the_venue_alone():
    moved = change(*rows(CHANGED, 1), **PLACE, city="")
    assert notices.compose(moved, MEMBER).body == "Now at Community hall."


def test_the_year_shows_when_it_is_not_this_one_in_the_event_zone():
    later = {"start": START + 365 * DAY, "end": END + 365 * DAY}
    timed = change(*rows(CANCELLED, 1, **later))
    assert "Sun, Apr 30, 2028, 9:00 AM is" in notices.compose(timed, MEMBER).body
    all_day = replace(timed, all_day=True, old_all_day=True)
    assert "Sun, Apr 30, 2028 is" in notices.compose(all_day, MEMBER).body
    # 1 January in UTC, still New Year's Eve in Edmonton.
    eve = datetime(2028, 1, 1, 5, 30, tzinfo=dt_timezone.utc)
    here = change(*rows(CANCELLED, 1, start=eve, end=eve + HOUR), old_all_day=True)
    with freeze_time("2027-12-20"):
        assert notices.compose(here, MEMBER).body == "Fri, Dec 31 is cancelled."


def test_cancelled_wins_over_changed():
    """And the count is of the cancelled dates only."""
    edit = change(*rows(CHANGED, 3, **MOVED), date_row(CANCELLED, by=30, who=[MEMBER]))
    notice = notices.compose(edit, MEMBER)
    assert notice.kind == "cancelled"
    assert notice.body == (
        "Mon, May 31, 9:00 AM is cancelled. "
        "Other dates you planned to attend have changed too."
    )


def test_each_kind_wins_in_order():
    order = [REMOVED, CANCELLED, RESTORED, CHANGED]
    for n, first in enumerate(order):
        edit = change(
            *[date_row(kind, who=[MEMBER], moved=HOUR) for kind in reversed(order[n:])]
        )
        assert notices.compose(edit, MEMBER).kind == first.value


def test_back_on_is_said_before_new_time():
    """And the new time is only mentioned."""
    edit = change(
        date_row(CHANGED, by=0, moved=HOUR, who=[MEMBER]),
        date_row(RESTORED, by=7, who=[MEMBER]),
    )
    notice = notices.compose(edit, MEMBER)
    assert (notice.title, notice.body) == (
        f"Back on: {TITLE}",
        f"Sat, May 8, 9:00 AM {ZONE} is back on. "
        "Other dates you planned to attend have changed too.",
    )


def test_time_or_place_is_decided_from_the_persons_own_dates():
    edit = change(
        date_row(CHANGED, by=0, moved=HOUR, who=[MEMBER]),
        date_row(CHANGED, by=7, who=[OTHER]),
        **PLACE,
    )
    assert notices.compose(edit, MEMBER).title == f"New time: {TITLE}"
    assert notices.compose(edit, OTHER).title == f"New place: {TITLE}"


def test_new_times_count_only_the_dates_that_moved():
    edit = change(
        date_row(CHANGED, by=0, who=[MEMBER]),
        date_row(CHANGED, by=7, moved=HOUR, who=[MEMBER]),
        **PLACE,
    )
    notice = notices.compose(edit, MEMBER)
    assert notice.body == (
        "Now Sat, May 8, 10:00 AM. New place: Community hall, Calgary."
    )
    assert notice.date_ids == (8,)


@pytest.mark.parametrize("moved", [HOUR, -HOUR])
@pytest.mark.parametrize("kind", [CANCELLED, REMOVED, CHANGED, RESTORED])
def test_starts_at_is_the_earliest_of_the_old_and_new_starts(kind, moved):
    edit = change(*reversed(rows(kind, 2, moved=moved)))
    want = START + min(moved, 0 * HOUR)
    assert notices.compose(edit, MEMBER).starts_at == want.isoformat()


@pytest.mark.parametrize("kind", [CANCELLED, REMOVED, CHANGED, RESTORED])
def test_a_start_already_past_gives_way_unless_the_date_is_off(kind):
    under_way = date_row(kind, start=START, end=START + DAY, who=[MEMBER])
    tomorrow = date_row(kind, by=1, who=[MEMBER])
    with freeze_time(START + HOUR):
        both = notices.compose(change(under_way, tomorrow), MEMBER)
        alone = notices.compose(change(under_way), MEMBER)
    want = START if both.urgent else START + DAY
    assert both.starts_at == want.isoformat()
    assert alone.starts_at == START.isoformat()


@pytest.mark.parametrize("wins", [RESTORED, CHANGED, CANCELLED])
def test_the_dates_brought_back_are_listed_whatever_wins(wins):
    edit = change(
        date_row(wins, by=0, moved=HOUR, who=[MEMBER, OTHER]),
        date_row(RESTORED, by=7, who=[MEMBER]),
    )
    want = (1, 8) if wins == RESTORED else (8,)
    assert notices.compose(edit, MEMBER).restored_ids == want
    assert notices.compose(edit, OTHER).restored_ids == want[:-1]


@pytest.mark.parametrize("first, other", [(CANCELLED, CHANGED), (RESTORED, CHANGED)])
def test_other_dates_that_changed_are_mentioned(first, other):
    edit = change(
        date_row(other, by=0, moved=HOUR, who=[MEMBER]),
        date_row(first, by=7, moved=HOUR, who=[MEMBER, OTHER]),
        **PLACE,
    )
    notice, plain = (notices.compose(edit, who) for who in (MEMBER, OTHER))
    more = " Other dates you planned to attend have changed too."
    assert notice.body == plain.body + more
    assert notice.date_ids == (8,)
    # The date it only mentions is sooner.
    assert notice.starts_at == START.isoformat()


@pytest.mark.parametrize(
    "kind, row, event, tells",
    [
        (CANCELLED, {}, {}, ("status",)),
        (REMOVED, {}, {}, ("status",)),
        (RESTORED, {}, {}, ("status",)),
        (RESTORED, {}, PLACE, ("place", "status", "venue")),
        (CHANGED, MOVED, {}, ("time",)),
        (CHANGED, MOVED, PLACE, ("place", "time", "venue")),
        (CHANGED, MOVED, DETAILS, ("place", "time")),
        (CHANGED, {}, PLACE, ("place", "venue")),
        (CHANGED, {}, DETAILS, ("place",)),
    ],
)
def test_what_a_notice_tells(kind, row, event, tells):
    notice = notices.compose(change(*rows(kind, 2, **row), **event), MEMBER)
    assert (notice.tells, notice.date_ids) == (tells, (1, 8))


@pytest.mark.parametrize(
    "dates, event, news",
    [
        ([(RESTORED, {})], {}, False),
        ([(RESTORED, {}), (RESTORED, MOVED)], {}, True),
        ([(RESTORED, {"end_moved": HOUR})], {}, True),
        ([(RESTORED, {})], DETAILS, True),
        ([(RESTORED, TIME_OFF)], {}, True),
        ([(RESTORED, {}), (RESTORED, PLACE_OFF)], {}, True),
        # Its body then says that other dates have changed too.
        ([(RESTORED, {}), (CHANGED, MOVED)], {}, True),
        ([(CHANGED, MOVED)], {}, True),
        ([(CHANGED, {})], PLACE, True),
        ([(CANCELLED, {})], PLACE, False),
        ([(CANCELLED, {}), (CHANGED, MOVED)], {}, False),
        ([(REMOVED, {})], {}, False),
    ],
)
def test_which_notices_have_news(dates, event, news):
    own = [
        date_row(kind, by=7 * n, who=[MEMBER], **row)
        for n, (kind, row) in enumerate(dates)
    ]
    # Another person's date is no news to this one.
    other = date_row(CHANGED, by=70, moved=HOUR, who=[OTHER])
    assert notices.compose(change(*own, other, **event), MEMBER).news is news


def test_a_payload_from_before_news_reads_as_news():
    payload = asdict(notices.compose(change(*rows(RESTORED, 1)), MEMBER))
    assert payload.pop("news") is False
    assert notices.Notice.from_payload(payload).news is True


def test_a_restore_tells_the_time_only_when_it_gives_one():
    one = change(*rows(RESTORED, 1))
    assert notices.compose(one, MEMBER).tells == ("status", "time")
    all_day = replace(one, all_day=True, old_all_day=True)
    assert notices.compose(all_day, MEMBER).tells == ("status",)


@pytest.mark.parametrize(
    "event, added",
    [
        (PLACE, " New place: Community hall, Calgary."),
        (ONLINE, " It's now online."),
        (DETAILS, " The address or link has changed too."),
    ],
)
def test_a_restored_date_names_a_new_place(event, added):
    # Two dates, so that no online zone label is in the way.
    edit = change(*rows(RESTORED, 2), **event)
    assert notices.compose(edit, MEMBER).body == "2 dates are back on." + added


@pytest.mark.parametrize("row", [MOVED, {"end_moved": HOUR}, TIME_OFF])
@pytest.mark.parametrize(
    "event, added",
    [
        ({}, ""),
        (PLACE, " New place: Community hall, Calgary."),
    ],
)
def test_several_restored_dates_say_that_a_time_is_new(row, event, added):
    """One of the two is back at the time it had."""
    dates = [
        date_row(RESTORED, by=0, who=[MEMBER]),
        date_row(RESTORED, by=7, who=[MEMBER], **row),
    ]
    notice = notices.compose(change(*dates, **event), MEMBER)
    assert notice.body == "2 dates are back on, with new times." + added
    assert "time" not in notice.tells


@pytest.mark.parametrize(
    "row, event, body",
    [
        (
            {"end_moved": -HOUR},
            {},
            f"9:00 AM {ZONE} is back on. It now ends at 12:00 PM {ZONE}.",
        ),
        (MOVED, {}, f"10:00 AM {ZONE} is back on. It now ends at 2:00 PM {ZONE}."),
        # Its stored times say nothing of the change.
        (TIME_OFF, {}, f"9:00 AM {ZONE} is back on. It now ends at 1:00 PM {ZONE}."),
        (
            {"end_moved": 13 * HOUR},
            {},
            f"9:00 AM {ZONE} is back on. It now ends Sun, May 2, 2:00 AM {ZONE}.",
        ),
        (
            {"end_moved": -HOUR, **PLACE_OFF},
            {},
            f"9:00 AM {ZONE} is back on. It now ends at 12:00 PM {ZONE}. "
            "New place: Community hall, Calgary.",
        ),
    ],
)
def test_one_restored_date_gives_its_new_end(row, event, body):
    notice = notices.compose(change(*rows(RESTORED, 1, **row), **event), MEMBER)
    assert notice.body == f"Sat, May 1, {body}"


@pytest.mark.parametrize(
    "days, row, ends",
    [
        (2, TIME_OFF, " It now ends Sun, May 2."),
        (1, TIME_OFF, ""),
        (1, {"moved": DAY}, ""),
        (1, {"end_moved": DAY}, " It now ends Sun, May 2."),
        # Shortened from two days by this edit.
        (2, {"end_moved": -DAY}, " It now ends the same day."),
    ],
)
def test_a_restored_all_day_date_gives_its_last_day(days, row, ends):
    dates = {"start": ALL_DAY_START, "end": ALL_DAY_START + days * DAY, **row}
    edit = change(*rows(RESTORED, 1, **dates), all_day=True, old_all_day=True)
    notice = notices.compose(edit, MEMBER)
    day = "Sun, May 2" if row.get("moved") else "Sat, May 1"
    assert notice.body == f"{day} is back on.{ends}"
    assert notice.news


def test_an_all_day_date_cut_to_one_day_names_that_day():
    dates = {"start": ALL_DAY_START, "end": ALL_DAY_START + 2 * DAY, "end_moved": -DAY}
    edit = change(*rows(CHANGED, 1, **dates), all_day=True, old_all_day=True)
    assert notices.compose(edit, MEMBER).body == "Sat, May 1 now ends Sat, May 1."


def test_a_place_changed_while_off_is_told_to_those_of_that_date():
    edit = change(
        date_row(RESTORED, by=0, who=[MEMBER], **PLACE_OFF),
        date_row(CHANGED, by=7, moved=HOUR, who=[MEMBER, OTHER]),
        date_row(RESTORED, by=14, who=[5]),
    )
    member, other, third = (notices.compose(edit, pk) for pk in (MEMBER, OTHER, 5))
    assert member.body == (
        f"Sat, May 1, 9:00 AM {ZONE} is back on. New place: Community hall, Calgary. "
        "Other dates you planned to attend have changed too."
    )
    assert member.tells == ("place", "status", "time", "venue")
    assert other.body == "Now Sat, May 8, 10:00 AM."
    assert other.tells == ("time",)
    assert third.body == f"Sat, May 15, 9:00 AM {ZONE} is back on."
    assert third.news is False


def test_a_venue_changed_while_off_outweighs_an_address_fix_now():
    edit = change(*rows(RESTORED, 2, **PLACE_OFF), **DETAILS)
    assert notices.compose(edit, MEMBER).body == (
        "2 dates are back on. New place: Community hall, Calgary."
    )


def test_only_the_address_or_link_changed():
    notice = notices.compose(change(*rows(CHANGED, 1), **DETAILS), MEMBER)
    assert (notice.title, notice.body) == (
        f"Place updated: {TITLE}",
        "The address or link has changed. See the event page.",
    )
    moved = notices.compose(change(*rows(CHANGED, 1, **MOVED), **DETAILS), MEMBER)
    assert (moved.title, moved.body) == (
        f"New time: {TITLE}",
        "Now Sat, May 1, 10:00 AM. The address or link has changed too.",
    )


@pytest.mark.parametrize(
    "zone, label",
    [
        ("America/Toronto", "11:00 AM EDT"),
        ("Asia/Kathmandu", "8:45 PM GMT+5:45"),
        ("America/Sao_Paulo", "12:00 PM GMT-3"),
    ],
)
def test_online_dates_name_their_zone(zone, label):
    """An online event has no place to take the zone from."""
    online = {"online": True, "venue_name": "", "city": ""}
    edit = change(*rows(CANCELLED, 1), **online, timezone=zone, old_timezone=zone)
    assert notices.compose(edit, MEMBER).body == f"Sat, May 1, {label} is cancelled."
    all_day = replace(edit, all_day=True, old_all_day=True)
    assert notices.compose(all_day, MEMBER).body == "Sat, May 1 is cancelled."


def test_a_new_zone_is_named():
    zones = {"timezone": "America/Halifax", "old_timezone": "America/Toronto"}
    moved = change(*rows(CHANGED, 1, moved=-HOUR), **zones)
    assert notices.compose(moved, MEMBER).body == "Now Sat, May 1, 11:00 AM ADT."
    dropped = change(*rows(CANCELLED, 1), **zones)
    assert (
        notices.compose(dropped, MEMBER).body
        == "Sat, May 1, 11:00 AM EDT is cancelled."
    )
    longer = change(*rows(CHANGED, 1, end_moved=13 * HOUR), **zones)
    assert notices.compose(longer, MEMBER).body == (
        "Sat, May 1, 12:00 PM ADT now ends Sun, May 2, 5:00 AM ADT."
    )


def test_a_cancelled_date_reads_as_it_did_before_the_event_became_all_day():
    edit = change(*rows(CANCELLED, 1), all_day=True)
    assert notices.compose(edit, MEMBER).body == "Sat, May 1, 9:00 AM is cancelled."


def test_the_title_is_one_line():
    edit = change(*rows(CANCELLED, 1), title="Plants\r\nBcc: x@example.com\u2028!")
    assert (
        notices.compose(edit, MEMBER).title == "Cancelled: Plants Bcc: x@example.com !"
    )


def test_a_stranger_the_host_and_the_editor_get_no_notice():
    edit = change(*rows(CANCELLED, 1, who=[HOST, EDITOR, MEMBER]))
    assert notices.compose(edit, MEMBER) is not None
    for user_id in (HOST, EDITOR, OTHER):
        assert notices.compose(edit, user_id) is None


# --- through the package's own edits -------------------------------------------


@pytest.fixture
def people(make_user):
    return {name: make_user(name) for name in ("host", "fern", "moss", "staff")}


@pytest.fixture
def series(people):
    """Saturdays 1, 8, 15, 22 and 29 May 2027."""
    return make_event(people["host"], rule=RepeatRule(1, (5,), date(2027, 5, 29)))


def attend(event, user, *indexes, status="attending"):
    dates = list(event.dates.order_by("starts_at"))
    for index in indexes:
        make_attendance(dates[index], user, status=status)


def intents(**filters):
    return DeliveryIntent.objects.filter(**filters)


def later(event):
    data = event_data(event)
    return replace(data, start=data.start + HOUR, end=data.end + HOUR)


def test_one_notice_per_person_for_many_dates(series, people):
    attend(series, people["fern"], 0, 1, 2)
    cancel_event(series, actor=None)

    assert intents().count() == 3
    for kind in (Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL):
        row = intents(kind=kind).get()
        assert (row.recipient_id, row.event) == (people["fern"].pk, "event_notice")
        assert row.payload["body"] == "3 dates you planned to attend are cancelled."
        assert set(row.payload) == {
            "slug",
            "kind",
            "title",
            "body",
            "urgent",
            "starts_at",
            "change_id",
            "date_ids",
            "restored_ids",
            "tells",
            "news",
        }
        assert row.payload["change_id"] == row.subject_key


def test_each_person_hears_only_about_their_dates(series, people):
    attend(series, people["fern"], 0)
    attend(series, people["moss"], 1)
    cancel_date(series.dates.order_by("starts_at")[1], actor=None)

    assert set(intents().values_list("recipient_id", flat=True)) == {people["moss"].pk}


def test_two_people_with_different_dates_get_their_own_text(series, people):
    attend(series, people["fern"], 0)
    attend(series, people["moss"], 1, 2)
    cancel_event(series, actor=None)

    bodies = dict(
        intents(kind=Kind.EVENT_PUSH).values_list("recipient_id", "payload__body")
    )
    assert bodies == {
        people["fern"].pk: "Sat, May 1, 9:00 AM is cancelled.",
        people["moss"].pk: "2 dates you planned to attend are cancelled.",
    }
    subject_keys = set(intents().values_list("subject_key", flat=True))
    assert len(subject_keys) == 1


def test_not_attending_members_hear_nothing(series, people):
    attend(series, people["fern"], 0, status="not_attending")
    cancel_event(series, actor=None)
    assert not intents().exists()


def test_host_and_the_person_who_edited_hear_nothing(series, people):
    for name in ("host", "staff", "fern"):
        attend(series, people[name], 0)
    cancel_event(series, actor=people["staff"])
    assert set(intents().values_list("recipient_id", flat=True)) == {people["fern"].pk}


def test_a_change_is_not_emailed_but_a_removal_is(series, people):
    attend(series, people["fern"], 0)
    both = {Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH}

    update_event(series, later(series), actor=None)
    assert set(intents().values_list("kind", flat=True)) == both
    intents().delete()

    series.refresh_from_db()
    remove_event(series, actor=None)
    assert set(intents().values_list("kind", flat=True)) == both | {Kind.EVENT_EMAIL}


def test_restore_is_emailed_to_those_attending(series, people):
    attend(series, people["fern"], 0)
    attend(series, people["moss"], 0, status="not_attending")
    cancel_event(series, actor=None)
    intents().delete()
    restore_event(series, actor=None)

    email = intents(kind=Kind.EVENT_EMAIL).get()
    assert email.recipient_id == people["fern"].pk
    assert email.payload["title"] == f"Back on: {TITLE}"
    assert email.payload["body"] == f"Sat, May 1, 9:00 AM {ZONE} is back on."
    # It wakes nobody.
    assert email.payload["urgent"] is False


def test_a_cancelled_date_shows_the_clock_its_members_knew(series, people):
    """The edit moves the series to another zone and drops the last date."""
    attend(series, people["fern"], 4)
    attend(series, people["moss"], 0)
    data = event_data(
        series, timezone="America/Toronto", rule=RepeatRule(1, (5,), date(2027, 5, 22))
    )
    update_event(series, data, actor=None)

    bodies = dict(
        intents(kind=Kind.EVENT_PUSH).values_list("recipient_id", "payload__body")
    )
    # Named, as the edit changed the zone. Which name depends on the zone data.
    old_zone = START.astimezone(ZoneInfo("America/Edmonton")).tzname()
    assert bodies == {
        people["fern"].pk: f"Sat, May 29, 9:00 AM {old_zone} is cancelled.",
        people["moss"].pk: "Now Sat, May 1, 9:00 AM EDT.",
    }


def test_a_longer_date_says_when_it_ends(series, people):
    attend(series, people["fern"], 0)
    row = series.dates.order_by("starts_at").first()
    start = datetime(2027, 5, 1, 15).time()
    update_date(row, start_time=None, end_time=start, note=None, actor=None)
    assert (
        intents(kind=Kind.EVENT_PUSH).get().payload["body"]
        == "Sat, May 1, 9:00 AM now ends at 3:00 PM."
    )


def test_a_removed_event_keeps_its_page_state_out_of_the_payload(series, people):
    attend(series, people["fern"], 0)
    remove_event(series, actor=None)
    assert Event.objects.get().status == Event.REMOVED
    assert intents(kind=Kind.EVENT_EMAIL).get().payload["body"] == GONE


def test_one_insert_and_one_task_per_channel_however_many_texts(
    make_user, people, django_capture_on_commit_callbacks
):
    """Everyone attends different dates, so everyone's text differs."""

    def cost(count):
        event = make_event(people["host"], rule=RepeatRule(1, (5,), date(2027, 7, 31)))
        for n in range(count):
            attend(event, make_user(f"p{count}-{n}"), n)
        intents().delete()
        with patch.object(tasks.send_event_push_batch, "delay") as push, patch.object(
            tasks.send_event_web_push_batch, "delay"
        ) as web, patch.object(tasks.send_event_email_batch, "delay") as email:
            with django_capture_on_commit_callbacks(execute=True):
                with CaptureQueriesContext(connection) as queries:
                    cancel_event(event, actor=None)
        bodies = set(intents().values_list("payload__body", flat=True))
        assert len(bodies) == count
        inserts = [q for q in queries if "INSERT" in q["sql"]]
        calls = [task.call_count for task in (push, web, email)]
        return len(inserts), len(queries), calls

    few, many = cost(2), cost(12)
    assert few == many
    assert (many[0], many[2]) == (3, [1, 1, 1])


def test_an_attendee_whose_account_goes_during_the_edit_does_not_undo_it(
    series, people, monkeypatch
):
    """The deletion commits after the edit has read who is attending. The
    outbox row's foreign key is only checked at commit."""
    attend(series, people["fern"], 0)
    attend(series, people["moss"], 0)
    real = notices.compose_all

    def deleted_meanwhile(change):
        everyone = real(change)
        assert people["fern"].pk in everyone
        get_user_model().objects.filter(pk=people["fern"].pk).delete()
        return everyone

    monkeypatch.setattr(notices, "compose_all", deleted_meanwhile)

    cancel_event(series, actor=None)

    connection.check_constraints()  # As the commit does.
    assert Event.objects.get().status == Event.CANCELLED
    assert sorted(intents().values_list("kind", "recipient_id")) == [
        (kind, people["moss"].pk)
        for kind in sorted((Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH, Kind.EVENT_EMAIL))
    ]


def test_the_people_told_are_held_with_one_lock_that_waits(series, people):
    """The weakest lock that stops a deletion, so an ordinary save of an account
    is not in its way; never SKIP LOCKED, which would lose a notice."""
    for name in ("moss", "fern"):
        attend(series, people[name], 0)
    with CaptureQueriesContext(connection) as queries:
        cancel_event(series, actor=None)

    [lock] = [q["sql"] for q in queries if "auth_user" in q["sql"]]
    assert lock.endswith("ORDER BY id FOR KEY SHARE")


def test_an_edit_nobody_hears_about_locks_nobody(series, people):
    attend(series, people["host"], 0)
    with CaptureQueriesContext(connection) as queries:
        cancel_event(series, actor=None)
    assert not [q for q in queries if "auth_user" in q["sql"]]


@pytest.fixture
def hybrid(people):
    """In a city, with an address and a link to join from home, but no name for
    the venue."""
    event = make_event(
        people["host"],
        venue_name="",
        address="12 Main St",
        online_url="https://example.com/live",
    )
    attend(event, people["fern"], 0)
    return event


def test_an_event_in_a_city_without_a_venue_name_is_not_online(hybrid):
    data = event_data(hybrid, city="Edmonton", address="1 Elm St")
    update_event(hybrid, data, actor=None)

    payload = intents(kind=Kind.EVENT_PUSH).get().payload
    assert payload["title"] == f"New place: {TITLE}"
    assert payload["body"] == "Now in Edmonton."


def test_a_new_time_and_a_new_city_without_a_venue_name(hybrid):
    data = replace(later(hybrid), city="Edmonton")
    update_event(hybrid, data, actor=None)

    # No zone either: that is for events with no place to take it from.
    assert (
        intents(kind=Kind.EVENT_PUSH).get().payload["body"]
        == "Now Sat, May 1, 10:00 AM. New place: Edmonton."
    )
