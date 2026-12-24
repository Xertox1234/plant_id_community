"""Who hears about an event change, and in what words."""

import uuid
from dataclasses import replace
from datetime import date, datetime, timedelta
from datetime import timezone as dt_timezone

import pytest
from apps.core.models import DeliveryIntent
from apps.events_host import notices
from django.db import connection
from django.test.utils import CaptureQueriesContext
from freezegun import freeze_time
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    remove_event,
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
HOST, EDITOR, MEMBER, OTHER = 1, 2, 3, 4
TITLE = "Spring plant market"


def date_row(kind, *, by=0, start=START, end=END, moved=0 * HOUR, end_moved=None, who):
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
        "host_id": HOST,
        "actor_id": EDITOR,
        "venue_name": "Community hall",
        "city": "Calgary",
        "online": False,
        "place_changed": False,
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
PLACE = {"place_changed": True}
ONLINE = {"place_changed": True, "online": True, "venue_name": "", "city": ""}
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
        (RESTORED, 1, {}, {}, "Back on", "Sat, May 1, 9:00 AM is back on."),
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
        (1, MOVED, ONLINE, "Now Sat, May 1, 10:00 AM. It's now online."),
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
    all_day = change(*rows(CANCELLED, 1, **later), all_day=True)
    assert "Sun, Apr 30, 2028 is" in notices.compose(all_day, MEMBER).body
    # 1 January in UTC, still New Year's Eve in Edmonton.
    eve = datetime(2028, 1, 1, 5, 30, tzinfo=dt_timezone.utc)
    here = change(*rows(CANCELLED, 1, start=eve, end=eve + HOUR), all_day=True)
    with freeze_time("2027-12-20"):
        assert notices.compose(here, MEMBER).body == "Fri, Dec 31 is cancelled."


def test_cancelled_wins_over_changed():
    """And the count is of the cancelled dates only."""
    edit = change(*rows(CHANGED, 3, **MOVED), date_row(CANCELLED, by=30, who=[MEMBER]))
    notice = notices.compose(edit, MEMBER)
    assert notice.kind == "cancelled"
    assert notice.body == "Mon, May 31, 9:00 AM is cancelled."


def test_each_kind_wins_in_order():
    order = [REMOVED, CANCELLED, CHANGED, RESTORED]
    for n, first in enumerate(order):
        edit = change(
            *[date_row(kind, who=[MEMBER], moved=HOUR) for kind in reversed(order[n:])]
        )
        assert notices.compose(edit, MEMBER).kind == first.value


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
    # The unmoved date is sooner, and its place is new too.
    assert notice.starts_at == START.isoformat()


@pytest.mark.parametrize(
    "kind, starts_at",
    [(CANCELLED, START), (REMOVED, START), (CHANGED, START + HOUR)],
)
def test_starts_at_is_the_earliest_counted_date(kind, starts_at):
    edit = change(*reversed(rows(kind, 2, moved=HOUR)))
    assert notices.compose(edit, MEMBER).starts_at == starts_at.isoformat()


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
        assert (row.recipient_id, row.event) == (people["fern"].pk, "cancelled")
        assert row.payload["body"] == "3 dates you planned to attend are cancelled."
        assert set(row.payload) == {
            "slug",
            "kind",
            "title",
            "body",
            "urgent",
            "starts_at",
        }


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


def test_changes_push_only_cancellations_also_email(series, people):
    attend(series, people["fern"], 0)
    both = {Kind.EVENT_PUSH, Kind.EVENT_WEB_PUSH}

    update_event(series, later(series), actor=None)
    assert set(intents().values_list("kind", flat=True)) == both
    intents().delete()

    series.refresh_from_db()
    remove_event(series, actor=None)
    assert set(intents().values_list("kind", flat=True)) == both | {Kind.EVENT_EMAIL}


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
    assert bodies == {
        people["fern"].pk: "Sat, May 29, 9:00 AM is cancelled.",
        people["moss"].pk: "Now Sat, May 1, 9:00 AM.",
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


def test_queries_do_not_grow_with_the_people(series, make_user):
    def queries_for(count, prefix):
        for n in range(count):
            attend(series, make_user(f"{prefix}{n}"), 0)
        row = series.dates.order_by("starts_at").first()
        edit = change(
            date_row(
                CANCELLED,
                who=row.attendances.values_list("user_id", flat=True),
            )
        )
        with CaptureQueriesContext(connection) as queries:
            notices.on_event_changed(Event, change=edit)
        return len(queries)

    assert queries_for(2, "a") == queries_for(20, "b")
