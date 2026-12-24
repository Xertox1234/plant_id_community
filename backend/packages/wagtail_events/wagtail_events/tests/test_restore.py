"""Putting a cancelled event or date back on."""

from dataclasses import replace
from datetime import date, datetime, time, timedelta
from zoneinfo import ZoneInfo

import pytest
from django.db import connection
from django.test.utils import CaptureQueriesContext
from wagtail_events.models import Attendance, Event, EventDate
from wagtail_events.recurrence import RepeatRule
from wagtail_events.schedule import scheduled_times
from wagtail_events.services import (
    EventError,
    cancel_date,
    cancel_event,
    remove_event,
    restore_date,
    restore_event,
    update_date,
    update_event,
)
from wagtail_events.signals import ChangeKind
from wagtail_events.tests.factories import event_data, make_attendance, make_event

pytestmark = pytest.mark.django_db

EDMONTON = "America/Edmonton"
TORONTO = "America/Toronto"
FORTNIGHTLY = RepeatRule(2, (5,), date(2027, 5, 29))
HOUR = timedelta(hours=1)


def day(event, number):
    return event.dates.get(local_date=date(2027, 5, number))


def wall(moment, zone=EDMONTON):
    return moment.astimezone(ZoneInfo(zone)).time()


def edit(event, **changes):
    event.refresh_from_db()  # so that it keeps what an earlier edit saved
    return update_event(event, event_data(event, **changes), actor=None)


def later(event, by=HOUR):
    data = event_data(event)
    return update_event(
        event, replace(data, start=data.start + by, end=data.end + by), actor=None
    )


def marks(row):
    return (
        row.cancelled_at,
        row.cancelled_by_rule,
        row.cancelled_with_event,
        row.place_changed_while_off,
        row.time_changed_while_off,
    )


BACK_ON = (None, False, False, False, False)


def told_place(change):
    """What the edit did to the place, then what each date says of it."""
    return (
        change.place_changed,
        change.venue_changed,
        [row.place_changed_while_off for row in change.dates],
    )


# --- The whole event --------------------------------------------------------


def test_event_comes_back_with_the_dates_it_took_off(
    weekly_saturday, attendee, staff, sent
):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    cancel_event(weekly_saturday, actor=None)
    assert all(row.cancelled_with_event for row in weekly_saturday.dates.all())
    sent.clear()

    event = restore_event(weekly_saturday, actor=staff)

    assert event.status == Event.LIVE
    event.refresh_from_db()
    assert event.status == Event.LIVE
    rows = event.dates.order_by("starts_at")
    assert [marks(row) for row in rows] == [BACK_ON] * 5
    [change] = sent
    assert [told.date_id for told in change.dates] == [row.pk for row in rows]
    assert {told.kind for told in change.dates} == {ChangeKind.RESTORED}
    assert [told.attending_user_ids for told in change.dates] == [
        (attendee.pk,) if told.date_id == row.pk else () for told in change.dates
    ]
    assert change.actor_id == staff.pk
    assert (change.time_changed, change.place_changed) == (False, False)


def test_date_cancelled_earlier_stays_cancelled(weekly_saturday, sent):
    cancel_date(day(weekly_saturday, 8), actor=None)
    cancel_event(weekly_saturday, actor=None)

    event = restore_event(weekly_saturday, actor=None)

    off = event.dates.filter(cancelled_at__isnull=False)
    assert [row.local_date.day for row in off] == [8]
    assert off.get().pk not in [told.date_id for told in sent[-1].dates]


def test_date_dropped_by_the_rule_stays_cancelled(weekly_saturday, attendee):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    edit(weekly_saturday, rule=FORTNIGHTLY)
    cancel_event(weekly_saturday, actor=None)

    restore_event(weekly_saturday, actor=None)

    row.refresh_from_db()
    assert row.cancelled_at is not None and row.cancelled_by_rule


def test_dates_over_by_now_stay_cancelled(weekly_saturday, clock, sent):
    cancel_event(weekly_saturday, actor=None)
    clock.move_to("2027-05-08 16:00:00")  # the first is over, the second running

    event = restore_event(weekly_saturday, actor=None)

    on = event.dates.filter(cancelled_at=None).order_by("starts_at")
    assert [row.local_date.day for row in on] == [8, 15, 22, 29]
    assert [told.date_id for told in sent[-1].dates] == [row.pk for row in on]


def test_event_with_no_date_of_its_own_to_restore_sends_nothing(weekly_saturday, sent):
    for row in weekly_saturday.dates.all():
        cancel_date(row, actor=None)
    cancel_event(weekly_saturday, actor=None)
    sent.clear()

    event = restore_event(weekly_saturday, actor=None)

    assert event.status == Event.LIVE
    assert not event.dates.filter(cancelled_at=None).exists()
    assert sent == []


def test_single_event_round_trip(single, sent):
    before = single.dates.get()
    cancel_date(before, actor=None)

    event = restore_event(single, actor=None)

    row = event.dates.get()
    assert event.status == Event.LIVE
    assert (row.pk, row.starts_at, row.ends_at) == (
        before.pk,
        before.starts_at,
        before.ends_at,
    )
    assert marks(row) == BACK_ON
    assert [change.dates[0].kind for change in sent] == [
        ChangeKind.CANCELLED,
        ChangeKind.RESTORED,
    ]


def test_restored_event_says_the_place_changed_while_it_was_off(weekly_saturday, sent):
    cancel_event(weekly_saturday, actor=None)
    edit(weekly_saturday, venue_name="Library")

    event = restore_event(weekly_saturday, actor=None)

    assert told_place(sent[-1]) == (False, False, [True] * 5)
    assert not event.dates.filter(place_changed_while_off=True).exists()


# --- One date ---------------------------------------------------------------


def test_date_comes_back_at_the_events_new_time(weekly_saturday, attendee, sent):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    cancel_date(row, actor=None)
    later(weekly_saturday)
    sent.clear()

    restored = restore_date(row, actor=None)

    assert (wall(restored.starts_at), wall(restored.ends_at)) == (time(10), time(14))
    row.refresh_from_db()
    assert (row.starts_at, row.ends_at) == (restored.starts_at, restored.ends_at)
    assert marks(row) == BACK_ON
    [change] = sent
    [told] = change.dates
    assert (told.date_id, told.kind) == (row.pk, ChangeKind.RESTORED)
    assert (wall(told.old_starts_at), wall(told.old_ends_at)) == (time(9), time(13))
    assert (wall(told.starts_at), wall(told.ends_at)) == (time(10), time(14))
    assert told.attending_user_ids == (attendee.pk,)
    assert change.time_changed


def test_date_comes_back_at_its_own_unchanged_time(weekly_saturday, sent):
    row = cancel_date(day(weekly_saturday, 8), actor=None)
    restored = restore_date(row, actor=None)
    assert (restored.starts_at, restored.ends_at) == (row.starts_at, row.ends_at)
    assert not sent[-1].time_changed


def test_hand_set_time_survives_cancel_zone_edit_and_restore(weekly_saturday):
    row = day(weekly_saturday, 8)
    update_date(row, start_time=time(11), end_time=time(15), note=None, actor=None)
    cancel_date(row, actor=None)
    edit(weekly_saturday, timezone=TORONTO)

    restored = restore_date(row, actor=None)

    assert wall(restored.starts_at, TORONTO) == time(11)
    assert wall(restored.ends_at, TORONTO) == time(15)
    assert restored.time_overridden


@pytest.fixture
def own_time_today(weekly_saturday, attendee, clock):
    """8 May at 11:00 to 12:00 by hand, now 10:30: in Toronto 11:00 is over."""
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    update_date(row, start_time=time(11), end_time=time(12), note=None, actor=None)
    clock.move_to("2027-05-08 16:30:00")
    row.refresh_from_db()
    return row


def test_zone_edit_does_not_move_a_cancelled_dates_own_time_into_the_past(
    weekly_saturday, own_time_today
):
    cancel_date(own_time_today, actor=None)
    edit(weekly_saturday, timezone=TORONTO)

    restored = restore_date(own_time_today, actor=None)

    assert restored.cancelled_at is None
    assert (restored.starts_at, restored.ends_at) == (
        own_time_today.starts_at,
        own_time_today.ends_at,
    )


def test_nor_that_of_a_date_the_rule_drops(weekly_saturday, own_time_today):
    edit(weekly_saturday, rule=FORTNIGHTLY, timezone=TORONTO)
    edit(weekly_saturday, rule=WEEKLY)

    row = day(weekly_saturday, 8)
    assert row.cancelled_at is None
    assert (row.starts_at, row.ends_at) == (
        own_time_today.starts_at,
        own_time_today.ends_at,
    )


def test_running_date_comes_back_at_its_own_times(weekly_saturday, clock, sent):
    row = cancel_date(day(weekly_saturday, 8), actor=None)
    later(weekly_saturday)
    clock.move_to("2027-05-08 15:30:00")  # 09:30: only the new start is to come

    restored = restore_date(row, actor=None)

    assert restored.cancelled_at is None
    assert (restored.starts_at, restored.ends_at) == (row.starts_at, row.ends_at)
    assert not sent[-1].time_changed


def test_date_keeps_its_times_when_the_scheduled_start_has_passed(
    weekly_saturday, clock
):
    row = cancel_date(day(weekly_saturday, 8), actor=None)
    later(weekly_saturday, by=-HOUR)
    clock.move_to("2027-05-08 14:30:00")  # 08:30: the new start is past

    restored = restore_date(row, actor=None)

    assert (restored.starts_at, restored.ends_at) == (row.starts_at, row.ends_at)


def test_day_dropped_from_the_rule_is_refused(weekly_saturday, sent):
    row = cancel_date(day(weekly_saturday, 8), actor=None)
    edit(weekly_saturday, rule=FORTNIGHTLY)
    sent.clear()

    with pytest.raises(EventError) as error:
        restore_date(row, actor=None)

    assert error.value.code == "not_in_schedule"
    row.refresh_from_db()
    assert row.cancelled_at is not None
    assert sent == []


@pytest.mark.parametrize("moved", [True, False])
def test_place_changed_while_off_is_sent_with_the_restore(weekly_saturday, sent, moved):
    row = cancel_date(day(weekly_saturday, 8), actor=None)
    # An edit of the text, or of the place to what it was, is no change.
    edit(
        weekly_saturday,
        title="Swap",
        venue_name="Library" if moved else " Community hall",
    )
    row.refresh_from_db()
    assert row.place_changed_while_off is moved
    assert weekly_saturday.dates.filter(place_changed_while_off=True).count() == moved

    restored = restore_date(row, actor=None)

    assert told_place(sent[-1]) == (False, False, [moved])
    restored.refresh_from_db()
    assert marks(restored) == BACK_ON


def test_a_place_changed_while_off_is_told_of_that_date_only(
    weekly_saturday, attendee, sent
):
    """The edit that brings it back also moves the others."""
    row = dropped_by_rule(weekly_saturday, attendee)
    edit(weekly_saturday, venue_name="Library")
    data = event_data(weekly_saturday)
    edit(weekly_saturday, rule=WEEKLY, start=data.start + HOUR, end=data.end + HOUR)

    change = sent[-1]
    assert (change.place_changed, change.venue_changed) == (False, False)
    assert {told.date_id: told.place_changed_while_off for told in change.dates} == {
        each.pk: each.pk == row.pk
        for each in weekly_saturday.dates.exclude(local_date__day__in=[22])
    }


def _cancelled(event, row):
    cancel_date(row, actor=None)


def _dropped(event, row):
    edit(event, rule=FORTNIGHTLY)


def _to_toronto(event):
    edit(event, timezone=TORONTO)


def _to_all_day(event):
    start = datetime(2027, 5, 1)
    edit(event, start=start, end=start + timedelta(days=1), all_day=True)


def _only_all_day(event):
    """The schedule stays: only the flag changes."""
    edit(event, all_day=True)


@pytest.mark.parametrize("change_times", [_to_toronto, _to_all_day])
@pytest.mark.parametrize("take_off", [_cancelled, _dropped])
def test_times_changed_while_off_are_told_with_the_restore(
    weekly_saturday, attendee, sent, take_off, change_times
):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    update_date(row, start_time=time(11), end_time=time(12), note=None, actor=None)
    take_off(weekly_saturday, row)
    change_times(weekly_saturday)
    row.refresh_from_db()
    assert row.time_changed_while_off

    if take_off is _cancelled:
        restore_date(row, actor=None)
    else:
        edit(weekly_saturday, rule=WEEKLY)

    [told] = [told for told in sent[-1].dates if told.date_id == row.pk]
    assert told.kind == ChangeKind.RESTORED
    assert told.time_changed_while_off
    row.refresh_from_db()
    assert marks(row) == BACK_ON

    # The marks are gone, so a second round has nothing to add.
    restore_date(cancel_date(row, actor=None), actor=None)
    [told] = sent[-1].dates
    assert not told.time_changed_while_off


@pytest.mark.parametrize("zone, moved", [(TORONTO, True), (EDMONTON, False)])
def test_an_edit_that_drops_a_date_and_changes_its_times(
    weekly_saturday, attendee, sent, zone, moved
):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    update_date(row, start_time=time(11), end_time=time(12), note=None, actor=None)
    edit(weekly_saturday, rule=FORTNIGHTLY, timezone=zone)

    [told] = [told for told in sent[-1].dates if told.date_id == row.pk]
    assert (told.kind, told.time_changed_while_off) == (ChangeKind.CANCELLED, False)
    row.refresh_from_db()
    assert row.time_changed_while_off is moved


def test_the_all_day_flag_alone_marks_a_cancelled_date(weekly_saturday):
    row = day(weekly_saturday, 8)
    update_date(row, start_time=time(11), end_time=time(12), note=None, actor=None)
    on = day(weekly_saturday, 15)
    update_date(on, start_time=time(11), end_time=time(12), note=None, actor=None)
    cancel_date(row, actor=None)
    _only_all_day(weekly_saturday)
    row.refresh_from_db()
    on.refresh_from_db()
    assert wall(row.starts_at) == wall(on.starts_at) == time(9)
    assert row.time_changed_while_off
    assert not on.time_changed_while_off


def test_a_time_that_stays_leaves_no_mark(weekly_saturday, own_time_today):
    """Its start is over in the new zone, so it keeps its times."""
    cancel_date(own_time_today, actor=None)
    edit(weekly_saturday, timezone=TORONTO)
    own_time_today.refresh_from_db()
    assert not own_time_today.time_changed_while_off


@pytest.mark.parametrize("change_times", [_to_toronto, _to_all_day, _only_all_day])
def test_times_changed_while_off_cost_the_same_for_any_number_of_dates(
    host, clock, change_times
):
    def cost(until):
        event = make_event(host, rule=RepeatRule(1, (5,), until))
        rows = list(event.dates.order_by("starts_at"))
        for row in rows[1:]:
            update_date(
                row, start_time=time(11), end_time=time(12), note=None, actor=None
            )
            cancel_date(row, actor=None)
        with CaptureQueriesContext(connection) as queries:
            change_times(event)
        marked = event.dates.filter(time_changed_while_off=True)
        assert marked.count() == len(rows) - 1
        return len(queries)

    assert cost(date(2027, 5, 15)) == cost(date(2027, 7, 31))


def test_place_change_does_not_mark_a_date_that_is_over(weekly_saturday, clock):
    row = cancel_date(day(weekly_saturday, 1), actor=None)
    clock.move_to("2027-05-02")
    edit(weekly_saturday, venue_name="Library")
    row.refresh_from_db()
    assert not row.place_changed_while_off


# --- A date a repeat rule brings back ---------------------------------------


def dropped_by_rule(event, attendee):
    row = day(event, 8)
    make_attendance(row, attendee)
    edit(event, rule=FORTNIGHTLY)
    return row


WEEKLY = replace(FORTNIGHTLY, interval=1)


@pytest.mark.parametrize("moved", [True, False])
def test_rule_edit_that_restores_a_date_says_the_place_changed(
    weekly_saturday, attendee, sent, moved
):
    row = dropped_by_rule(weekly_saturday, attendee)
    if moved:
        edit(weekly_saturday, venue_name="Library")
    sent.clear()

    edit(weekly_saturday, rule=WEEKLY)

    [change] = sent
    # The place did not change in this edit, so no other date is told.
    [told] = change.dates
    assert (told.date_id, told.kind) == (row.pk, ChangeKind.RESTORED)
    assert told_place(change) == (False, False, [moved])
    row.refresh_from_db()
    assert marks(row) == BACK_ON


def test_edit_that_restores_a_date_and_moves_the_place_leaves_no_mark(
    weekly_saturday, attendee, sent
):
    row = dropped_by_rule(weekly_saturday, attendee)

    edit(weekly_saturday, rule=WEEKLY, address="1 Main St")

    # This edit's own notice says which part of the place changed.
    assert (sent[-1].place_changed, sent[-1].venue_changed) == (True, False)
    row.refresh_from_db()
    assert marks(row) == BACK_ON


# --- Replies, refusals and the schedule -------------------------------------


def test_replies_survive(weekly_saturday, attendee, host):
    make_attendance(day(weekly_saturday, 1), attendee)
    make_attendance(day(weekly_saturday, 8), attendee)
    make_attendance(day(weekly_saturday, 8), host, "not_attending")
    before = list(Attendance.objects.order_by("pk").values())

    restore_date(cancel_date(day(weekly_saturday, 8), actor=None), actor=None)
    restore_event(cancel_event(weekly_saturday, actor=None), actor=None)

    assert list(Attendance.objects.order_by("pk").values()) == before


def _live(event, clock):
    return restore_event, event


def _removed(event, clock):
    return restore_event, remove_event(event, actor=None)


def _all_over(event, clock):
    cancel_event(event, actor=None)
    clock.move_to("2027-06-01")
    return restore_event, event


def _date_on(event, clock):
    return restore_date, day(event, 8)


def _date_over(event, clock):
    row = cancel_date(day(event, 8), actor=None)
    clock.move_to("2027-05-09")
    return restore_date, row


def _date_of_cancelled_event(event, clock):
    cancel_event(event, actor=None)
    return restore_date, day(event, 8)


def _date_of_removed_event(event, clock):
    remove_event(event, actor=None)
    return restore_date, day(event, 8)


@pytest.mark.parametrize(
    "arrange, code",
    [
        (_live, "not_cancelled"),
        (_removed, "not_live"),
        (_all_over, "event_over"),
        (_date_on, "not_cancelled"),
        (_date_over, "date_over"),
        (_date_of_cancelled_event, "event_cancelled"),
        (_date_of_removed_event, "not_live"),
    ],
)
def test_refusals(weekly_saturday, clock, sent, arrange, code):
    call, target = arrange(weekly_saturday, clock)
    sent.clear()
    status = Event.objects.get(pk=weekly_saturday.pk).status
    dates = list(EventDate.objects.order_by("pk").values())

    with pytest.raises(EventError) as error:
        call(target, actor=None)

    assert error.value.code == code
    assert Event.objects.get(pk=weekly_saturday.pk).status == status
    assert list(EventDate.objects.order_by("pk").values()) == dates
    assert sent == []


@pytest.mark.parametrize("now", ["2027-05-10", "2040-01-01"])
def test_scheduled_times_of_a_schedule_in_the_past(weekly_saturday, clock, now):
    clock.move_to(now)

    times = scheduled_times(weekly_saturday)

    assert [found.day for found in times] == [1, 8, 15, 22, 29]
    row = day(weekly_saturday, 8)
    found = times[row.local_date]
    assert (found.starts_at, found.ends_at) == (row.starts_at, row.ends_at)


def test_scheduled_times_of_a_single_event(clock, host):
    event = make_event(host, start="2027-05-01T09:00", hours=72)
    [(local_date, found)] = scheduled_times(event).items()
    assert local_date == datetime(2027, 5, 1).date()
    assert found.ends_at - found.starts_at == timedelta(hours=72)
