"""The one signal an edit sends."""

from dataclasses import replace
from datetime import date, datetime, time, timedelta

import pytest
from django.db import connection
from django.test.utils import CaptureQueriesContext
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    EventError,
    cancel_date,
    cancel_event,
    remove_event,
    update_date,
    update_event,
)
from wagtail_events.signals import ChangeKind, event_changed
from wagtail_events.tests.factories import event_data, make_attendance, make_event

pytestmark = pytest.mark.django_db

HOUR = timedelta(hours=1)


def later(event, by=HOUR):
    data = event_data(event)
    return replace(data, start=data.start + by, end=data.end + by)


def kinds(change):
    return [row.kind for row in change.dates]


def test_one_signal_per_edit_with_many_dates(weekly_saturday, attendee, staff, sent):
    row = weekly_saturday.dates.order_by("starts_at").first()
    make_attendance(row, attendee)

    event = update_event(weekly_saturday, later(weekly_saturday), actor=staff)

    [change] = sent
    assert (change.event_id, change.slug, change.title, change.timezone) == (
        event.pk,
        event.slug,
        event.title,
        "America/Edmonton",
    )
    assert (change.host_id, change.actor_id) == (event.host_id, staff.pk)
    assert (change.venue_name, change.city) == ("Community hall", "Calgary")
    assert (change.time_changed, change.place_changed) == (True, False)
    assert kinds(change) == [ChangeKind.CHANGED] * 5
    first = change.dates[0]
    assert (first.date_id, first.attending_user_ids) == (row.pk, (attendee.pk,))
    assert first.old_starts_at == row.starts_at
    assert first.starts_at == row.starts_at + HOUR

    update_event(event, later(event), actor=staff)
    assert sent[1].change_id != change.change_id


def test_title_only_edit_sends_no_signal(weekly_saturday, sent):
    data = event_data(weekly_saturday, title="New name", description="More")
    update_event(weekly_saturday, data, actor=None)
    assert sent == []


@pytest.mark.parametrize(
    "changes",
    [
        {"venue_name": "Library"},
        {"address": "1 Main St"},
        {"city": "Edmonton"},
        {"country": "US", "region": "MT"},
        {"online_url": "https://example.com/live"},
    ],
)
def test_place_fields_mark_the_place_changed(single, sent, changes):
    update_event(single, event_data(single, **changes), actor=None)
    [change] = sent
    assert (change.place_changed, change.time_changed) == (True, False)


def test_venue_edit_marks_every_upcoming_live_date_changed(
    weekly_saturday, clock, sent
):
    rows = list(weekly_saturday.dates.order_by("starts_at"))
    cancel_date(rows[3], actor=None)
    sent.clear()
    clock.move_to("2027-05-08 16:00:00")  # the first is over, the second running

    data = event_data(weekly_saturday, venue_name="Library")
    update_event(weekly_saturday, data, actor=None)

    [change] = sent
    assert change.venue_name == "Library"
    assert [row.date_id for row in change.dates] == [rows[1].pk, rows[2].pk, rows[4].pk]
    assert set(kinds(change)) == {ChangeKind.CHANGED}
    assert all(row.starts_at == row.old_starts_at for row in change.dates)


def test_venue_edit_after_the_event_sends_no_signal(single, clock, sent):
    clock.move_to("2027-06-01")
    update_event(single, event_data(single, venue_name="Library"), actor=None)
    assert sent == []


def test_note_only_edit_sends_no_signal(weekly_saturday, sent):
    row = weekly_saturday.dates.first()
    update_date(row, start_time=None, end_time=None, note="Indoors", actor=None)
    assert sent == []


def test_new_times_for_one_date_send_that_date(weekly_saturday, attendee, sent):
    row = weekly_saturday.dates.order_by("starts_at")[1]
    make_attendance(row, attendee)
    update_date(row, start_time=time(10), end_time=None, note=None, actor=attendee)

    [change] = sent
    [changed] = change.dates
    assert (change.time_changed, change.actor_id) == (True, attendee.pk)
    assert (changed.date_id, changed.kind) == (row.pk, ChangeKind.CHANGED)
    assert changed.starts_at - changed.old_starts_at == HOUR
    assert changed.attending_user_ids == (attendee.pk,)


def test_end_only_change_of_a_running_event_is_a_time_change(single, clock, sent):
    clock.move_to("2027-05-01 16:00:00")
    data = event_data(single, end=datetime(2027, 5, 1, 15))
    update_event(single, data, actor=None)
    [change] = sent
    assert change.time_changed and kinds(change) == [ChangeKind.CHANGED]


def test_time_zone_edit_is_a_time_change(single, sent):
    data = event_data(single, timezone="America/Toronto")
    update_event(single, data, actor=None)
    [change] = sent
    assert (change.timezone, change.time_changed) == ("America/Toronto", True)
    assert change.dates[0].starts_at - change.dates[0].old_starts_at == -2 * HOUR


def test_failed_edit_sends_no_signal(weekly_saturday, sent):
    data = replace(later(weekly_saturday), title="")
    with pytest.raises(EventError):
        update_event(weekly_saturday, data, actor=None)
    assert sent == []


class NoticeFailed(Exception):
    pass


def test_failing_receiver_rolls_the_edit_back(weekly_saturday):
    def fail(**kwargs):
        raise NoticeFailed

    before = list(weekly_saturday.dates.order_by("pk").values())
    event_changed.connect(fail)
    try:
        with pytest.raises(NoticeFailed):
            update_event(weekly_saturday, later(weekly_saturday), actor=None)
        with pytest.raises(NoticeFailed):
            cancel_event(weekly_saturday, actor=None)
    finally:
        event_changed.disconnect(fail)

    assert list(weekly_saturday.dates.order_by("pk").values()) == before
    weekly_saturday.refresh_from_db()
    assert weekly_saturday.status == Event.LIVE
    assert weekly_saturday.first_start == "2027-05-01T09:00"


def test_attending_ids_exclude_not_attending(single, attendee, staff, sent):
    row = single.dates.get()
    make_attendance(row, attendee)
    make_attendance(row, staff, "not_attending")
    cancel_event(single, actor=None)
    assert sent[0].dates[0].attending_user_ids == (attendee.pk,)


def test_deleted_date_without_attendees_is_not_in_the_signal(
    weekly_saturday, attendee, sent
):
    row = weekly_saturday.dates.order_by("starts_at")[1]
    make_attendance(row, attendee)
    data = event_data(
        weekly_saturday,
        start=datetime(2027, 5, 2, 9),
        end=datetime(2027, 5, 2, 13),
        rule=RepeatRule(1, (6,), date(2027, 5, 29)),
    )
    update_event(weekly_saturday, data, actor=None)

    [change] = sent
    [cancelled] = change.dates
    assert (cancelled.date_id, cancelled.kind) == (row.pk, ChangeKind.CANCELLED)
    assert cancelled.attending_user_ids == (attendee.pk,)
    assert not change.time_changed


def test_date_the_host_cancelled_is_never_in_the_signal(weekly_saturday, sent):
    """Decision 11, for a venue and a time edit together."""
    row = weekly_saturday.dates.order_by("starts_at")[1]
    cancel_date(row, actor=None)
    assert kinds(sent.pop()) == [ChangeKind.CANCELLED]

    data = replace(later(weekly_saturday), venue_name="Library")
    update_event(weekly_saturday, data, actor=None)

    [change] = sent
    assert len(change.dates) == 4
    assert row.pk not in [changed.date_id for changed in change.dates]
    before = row.starts_at
    row.refresh_from_db()
    assert row.starts_at == before


def test_cancel_and_remove_each_send_their_kind_once(
    weekly_saturday, host, clock, sent
):
    clock.move_to("2027-05-01 16:00:00")  # the first date is running
    cancel_event(weekly_saturday, actor=host)
    assert [kinds(change) for change in sent] == [[ChangeKind.CANCELLED] * 5]
    assert not (sent[0].time_changed or sent[0].place_changed)

    # Every date is already cancelled, so there is nobody left to tell.
    remove_event(weekly_saturday, actor=host)
    assert len(sent) == 1

    remove_event(make_event(host, start="2027-06-05T09:00"), actor=host)
    assert kinds(sent[1]) == [ChangeKind.REMOVED]


@pytest.mark.parametrize(
    "end_event, kind",
    [(cancel_event, ChangeKind.CANCELLED), (remove_event, ChangeKind.REMOVED)],
)
def test_ending_a_multi_day_event_in_progress_tells_its_attendees(
    clock, host, attendee, sent, end_event, kind
):
    promo = make_event(host, hours=24 * 30)
    row = promo.dates.get()
    make_attendance(row, attendee)
    clock.move_to("2027-05-10")

    end_event(promo, actor=host)

    [change] = sent
    [ended] = change.dates
    assert (ended.kind, ended.attending_user_ids) == (kind, (attendee.pk,))
    row.refresh_from_db()
    assert row.cancelled_at is not None


@pytest.mark.parametrize(
    "until, weekdays, dates, shorten_queries",
    [(date(2027, 5, 29), (5,), 5, 12), (date(2028, 4, 30), (5, 6), 106, 13)],
)
def test_queries_do_not_grow_with_the_number_of_dates(
    clock, host, attendee, staff, until, weekdays, dates, shorten_queries
):
    event = make_event(host, rule=RepeatRule(1, weekdays, until))
    assert event.dates.count() == dates
    for row in event.dates.order_by("-starts_at")[:2]:
        make_attendance(row, attendee)
        make_attendance(row, staff)

    moved = later(event)
    with CaptureQueriesContext(connection) as move:
        update_event(event, moved, actor=host)
    # Keeps two dates, cancels two, deletes the rest and creates some.
    shorter = replace(moved, rule=RepeatRule(1, (2, 5), date(2027, 5, 12)))
    with CaptureQueriesContext(connection) as shorten:
        update_event(event, shorter, actor=host)
    with CaptureQueriesContext(connection) as cancel:
        cancel_event(event, actor=host)

    # Django deletes in batches of 100, hence one more for 106 dates. One of the
    # 8 that cancel asks whether any date is still to end.
    assert [len(move), len(shorten), len(cancel)] == [8, shorten_queries, 8]


def test_a_date_carries_its_old_and_new_end(weekly_saturday, sent):
    row = weekly_saturday.dates.order_by("starts_at").first()
    update_date(row, start_time=None, end_time=time(14), note=None, actor=None)

    [changed] = sent[0].dates
    assert (changed.old_starts_at, changed.old_ends_at) == (row.starts_at, row.ends_at)
    assert (changed.starts_at, changed.ends_at) == (row.starts_at, row.ends_at + HOUR)


def test_a_single_event_carries_its_old_and_new_end(single, sent):
    row = single.dates.get()
    update_event(single, later(single), actor=None)

    [changed] = sent[0].dates
    assert changed.old_ends_at == row.ends_at
    assert changed.ends_at == row.ends_at + HOUR


def test_a_moved_series_carries_each_old_and_new_end(weekly_saturday, sent):
    ends = list(weekly_saturday.dates.order_by("pk").values_list("ends_at", flat=True))
    update_event(weekly_saturday, later(weekly_saturday), actor=None)

    assert [row.old_ends_at for row in sent[0].dates] == ends
    assert [row.ends_at for row in sent[0].dates] == [end + HOUR for end in ends]


def test_making_an_event_all_day_reports_the_hand_set_end(weekly_saturday, sent):
    row = weekly_saturday.dates.order_by("starts_at").first()
    update_date(row, start_time=None, end_time=time(15), note=None, actor=None)
    row.refresh_from_db()
    sent.clear()

    update_event(weekly_saturday, event_data(weekly_saturday, all_day=True), actor=None)

    [change] = sent
    [changed] = change.dates
    assert change.all_day is True
    assert changed.old_ends_at == row.ends_at
    assert changed.ends_at == row.ends_at - 2 * HOUR


def test_a_dropped_date_keeps_its_old_instant_and_the_old_zone(
    weekly_saturday, attendee, sent
):
    """Its members knew it on the clock of the zone the edit replaced."""
    row = weekly_saturday.dates.order_by("starts_at").last()
    make_attendance(row, attendee)
    data = event_data(
        weekly_saturday,
        timezone="America/Toronto",
        rule=RepeatRule(1, (5,), date(2027, 5, 22)),
    )
    update_event(weekly_saturday, data, actor=None)

    [change] = sent
    assert change.old_timezone == "America/Edmonton"
    assert change.timezone == "America/Toronto"
    [dropped] = [r for r in change.dates if r.kind == ChangeKind.CANCELLED]
    assert (dropped.starts_at, dropped.ends_at) == (row.starts_at, row.ends_at)
    assert (dropped.old_starts_at, dropped.old_ends_at) == (row.starts_at, row.ends_at)


def test_the_old_zone_equals_the_zone_when_it_did_not_change(single, sent):
    update_event(single, later(single), actor=None)
    cancel_event(single, actor=None)
    assert {(c.old_timezone, c.timezone) for c in sent} == {("America/Edmonton",) * 2}


def test_online_means_no_venue(single, sent):
    update_event(single, event_data(single, venue_name="Library"), actor=None)
    data = event_data(
        single,
        **dict.fromkeys(("venue_name", "address", "city", "region", "country"), ""),
        online_url="https://example.com/live",
    )
    update_event(single, data, actor=None)
    assert [change.online for change in sent] == [False, True]
    assert [change.all_day for change in sent] == [False, False]


def test_an_event_in_a_city_is_not_online_for_want_of_a_venue_name(single, sent):
    link = "https://example.com/live"
    data = event_data(single, venue_name="", online_url=link)
    update_event(single, data, actor=None)
    [change] = sent
    assert (change.online, change.venue_changed) == (False, True)


@pytest.mark.parametrize(
    "changes, venue_changed",
    [
        ({"venue_name": "Library"}, True),
        ({"city": "Edmonton"}, True),
        ({"country": "US", "region": "MT"}, True),
        ({"address": "1 Main St"}, False),
        ({"online_url": "https://example.com/live"}, False),
    ],
)
def test_an_address_or_link_is_not_a_new_venue(changes, venue_changed, single, sent):
    update_event(single, event_data(single, **changes), actor=None)
    [change] = sent
    assert (change.place_changed, change.venue_changed) == (True, venue_changed)


def test_the_old_all_day_setting_is_kept(weekly_saturday, attendee, sent):
    row = weekly_saturday.dates.order_by("starts_at").last()
    make_attendance(row, attendee)
    data = event_data(
        weekly_saturday, all_day=True, rule=RepeatRule(1, (5,), date(2027, 5, 22))
    )
    event = update_event(weekly_saturday, data, actor=None)
    cancel_event(event, actor=None)
    assert [(c.old_all_day, c.all_day) for c in sent] == [(False, True), (True, True)]
