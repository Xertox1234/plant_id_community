"""What an edit does to an event's dates and the replies on them."""

from dataclasses import replace
from datetime import date, datetime, time, timedelta
from zoneinfo import ZoneInfo

import pytest
from wagtail_events.models import Event, EventDate
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    EventError,
    cancel_date,
    create_event,
    set_attendance,
    update_date,
    update_event,
)
from wagtail_events.signals import ChangeKind
from wagtail_events.tests.factories import event_data, make_attendance, make_event

pytestmark = pytest.mark.django_db

SATURDAY = datetime(2027, 5, 1, 9)
UNTIL = date(2027, 5, 29)


def series(event, first=SATURDAY, weekdays=(5,), until=UNTIL, hours=4, interval=1):
    return event_data(
        event,
        start=first,
        end=first + timedelta(hours=hours),
        rule=RepeatRule(interval, weekdays, until),
    )


def on_saturdays(event, **changes):
    return series(event, **changes)


def on_sundays(event, **changes):
    return series(event, first=SATURDAY + timedelta(days=1), weekdays=(6,), **changes)


def once(event, start, hours=4):
    return event_data(event, start=start, end=start + timedelta(hours=hours), rule=None)


def day(event, number):
    return event.dates.get(local_date=date(2027, 5, number))


def days(event, **filters):
    rows = event.dates.filter(**filters).order_by("local_date")
    return [row.local_date.day for row in rows]


def save(event, data):
    return update_event(event, data, actor=event.host)


def refused(code, field, call, *args, **kwargs):
    with pytest.raises(EventError) as error:
        call(*args, **kwargs)
    assert (error.value.code, error.value.field) == (code, field)


def set_times(row, start, end, note=None):
    return update_date(row, start_time=start, end_time=end, note=note, actor=None)


# --- Single events ----------------------------------------------------------


def test_single_event_moves_in_place_and_keeps_its_attendance(single, attendee):
    row = single.dates.get()
    make_attendance(row, attendee)

    event = save(single, once(single, datetime(2027, 6, 5, 10)))

    moved = event.dates.get()
    assert moved.pk == row.pk
    assert moved.local_date == date(2027, 6, 5)
    assert (moved.starts_at.hour, moved.ends_at.hour) == (16, 20)
    assert event.first_start == "2027-06-05T10:00"
    assert moved.attendances.filter(user=attendee, status="attending").exists()


def test_started_single_event_may_only_change_its_end(single, clock):
    clock.move_to("2027-05-01 16:00:00")

    event = save(single, once(single, SATURDAY, hours=6))
    assert event.dates.get().ends_at.hour == 21

    later = once(single, SATURDAY + timedelta(hours=2))
    refused("already_started", "start", save, single, later)
    moved_zone = event_data(event, timezone="America/Toronto")
    refused("already_started", "timezone", save, single, moved_zone)


def test_all_dates_over_refuses_dates_but_saves_text(single, clock):
    clock.move_to("2030-01-01")

    refused("event_over", None, save, single, once(single, datetime(2030, 2, 1, 9)))
    event = save(single, event_data(single, title="Thanks for coming"))

    assert event.title == "Thanks for coming"


def test_series_that_is_over_cannot_be_extended(weekly_saturday, clock):
    clock.move_to("2027-06-01")
    longer = on_saturdays(weekly_saturday, until=date(2027, 7, 31))
    refused("event_over", None, save, weekly_saturday, longer)


def test_text_edit_ignores_how_the_schedule_is_written(single, clock):
    """Only a different time counts as a schedule change, not its format."""
    Event.objects.filter(pk=single.pk).update(first_start="2027-05-01T09:00:00")
    clock.move_to("2030-01-01")
    assert save(single, event_data(single, title="New")).title == "New"


def test_text_edit_leaves_dates_changed_by_hand(weekly_saturday):
    set_times(day(weekly_saturday, 8), time(11), time(15))
    before = list(weekly_saturday.dates.order_by("pk").values())
    save(weekly_saturday, event_data(weekly_saturday, title="New"))
    assert list(weekly_saturday.dates.order_by("pk").values()) == before


def test_ended_single_event_stays_over_beside_a_later_cancelled_date(
    weekly_saturday, attendee, clock
):
    make_attendance(day(weekly_saturday, 22), attendee)
    event = save(weekly_saturday, once(weekly_saturday, SATURDAY))
    assert day(event, 22).cancelled_by_rule
    clock.move_to("2027-05-02")

    for data in (
        once(event, SATURDAY, hours=48),
        once(event, datetime(2027, 5, 22, 9)),
    ):
        refused("event_over", None, save, event, data)


# --- Repeating events -------------------------------------------------------


def test_day_still_in_the_rule_keeps_its_row_and_takes_new_times(
    weekly_saturday, attendee
):
    rows = {row.local_date: row.pk for row in weekly_saturday.dates.all()}
    make_attendance(day(weekly_saturday, 8), attendee)

    event = save(weekly_saturday, on_saturdays(weekly_saturday, hours=5))

    assert {row.local_date: row.pk for row in event.dates.all()} == rows
    assert {row.ends_at.hour for row in event.dates.all()} == {20}
    assert day(event, 8).attendances.count() == 1


def test_time_changed_by_hand_survives_a_series_edit(weekly_saturday):
    changed = set_times(day(weekly_saturday, 8), time(11), time(15))
    assert changed.time_overridden

    later = on_saturdays(weekly_saturday, first=SATURDAY + timedelta(hours=1))
    event = save(weekly_saturday, later)

    hours = {row.local_date.day: row.starts_at.hour for row in event.dates.all()}
    assert hours == {1: 16, 8: 17, 15: 16, 22: 16, 29: 16}


def test_dropped_day_with_someone_attending_is_cancelled(weekly_saturday, attendee):
    make_attendance(day(weekly_saturday, 8), attendee)

    event = save(weekly_saturday, on_sundays(weekly_saturday))

    row = day(event, 8)
    assert row.cancelled_at is not None and row.cancelled_by_rule
    assert days(event) == [2, 8, 9, 16, 23]


def test_dropped_day_with_nobody_attending_is_deleted(weekly_saturday, attendee):
    make_attendance(day(weekly_saturday, 8), attendee, "not_attending")
    event = save(weekly_saturday, on_sundays(weekly_saturday))
    assert days(event) == [2, 9, 16, 23]


def test_switching_weekday_and_back_restores_dates_and_attendees(
    weekly_saturday, attendee, sent
):
    first = weekly_saturday.dates.order_by("starts_at").first()
    set_attendance(first, attendee, "attending")
    update_event(
        weekly_saturday, on_sundays(weekly_saturday), actor=weekly_saturday.host
    )
    first.refresh_from_db()
    assert first.cancelled_at and first.cancelled_by_rule
    update_event(
        weekly_saturday, on_saturdays(weekly_saturday), actor=weekly_saturday.host
    )
    first.refresh_from_db()
    assert first.cancelled_at is None and not first.cancelled_by_rule
    assert first.attendances.filter(user=attendee, status="attending").exists()
    assert days(weekly_saturday) == [1, 8, 15, 22, 29]
    [restored] = sent[-1].dates
    assert (restored.date_id, restored.kind) == (first.pk, ChangeKind.RESTORED)
    assert not sent[-1].time_changed


@pytest.mark.parametrize("someone_attends", [True, False])
def test_day_the_host_cancelled_stays_cancelled_when_it_returns(
    weekly_saturday, attendee, someone_attends
):
    row = day(weekly_saturday, 8)
    if someone_attends:
        make_attendance(row, attendee)
    cancel_date(row, actor=weekly_saturday.host)

    save(weekly_saturday, on_sundays(weekly_saturday))
    event = save(weekly_saturday, on_saturdays(weekly_saturday, hours=5))

    returned = day(event, 8)
    assert returned.pk == row.pk
    assert returned.cancelled_at is not None and not returned.cancelled_by_rule
    assert returned.ends_at == row.ends_at


def test_started_dates_are_never_touched_by_a_rule_change(
    weekly_saturday, attendee, clock
):
    """Decision 3: a finished date and one in progress."""
    past, running = day(weekly_saturday, 1), day(weekly_saturday, 8)
    make_attendance(running, attendee)
    clock.move_to("2027-05-08 16:00:00")
    before = list(EventDate.objects.filter(pk__in=[past.pk, running.pk]).values())

    event = save(weekly_saturday, on_sundays(weekly_saturday, hours=5))

    after = EventDate.objects.filter(pk__in=[past.pk, running.pk]).values()
    assert list(after) == before
    # Sunday 2 May has passed, so it is not created.
    assert days(event) == [1, 8, 9, 16, 23]


def test_started_date_cancelled_by_a_rule_is_not_revived(
    weekly_saturday, attendee, clock
):
    make_attendance(day(weekly_saturday, 1), attendee)
    save(weekly_saturday, on_sundays(weekly_saturday))
    clock.move_to("2027-05-01 16:00:00")

    event = save(weekly_saturday, on_saturdays(weekly_saturday))

    assert day(event, 1).cancelled_at is not None
    assert days(event) == [1, 8, 15, 22, 29]


def test_new_time_already_past_today_leaves_today_alone(weekly_saturday, clock):
    clock.move_to("2027-05-01 14:00:00")  # 08:00, an hour before the start
    earlier = on_saturdays(weekly_saturday, first=SATURDAY - timedelta(hours=2))

    event = save(weekly_saturday, earlier)

    hours = {row.local_date.day: row.starts_at.hour for row in event.dates.all()}
    assert hours == {1: 15, 8: 13, 15: 13, 22: 13, 29: 13}


def test_series_left_with_no_date_to_come_is_refused(weekly_saturday, clock):
    # Friday 30 April, 10:00: a one-day series that began at 09:00 today.
    clock.move_to("2027-04-30 16:00:00")
    today = series(
        weekly_saturday,
        first=datetime(2027, 4, 30, 9),
        weekdays=(4,),
        until=date(2027, 4, 30),
    )
    refused("in_past", "until", save, weekly_saturday, today)
    assert weekly_saturday.dates.count() == 5


def test_ending_a_series_early_drops_only_dates_that_have_not_started(
    weekly_saturday, attendee, clock, sent
):
    make_attendance(day(weekly_saturday, 22), attendee)
    clock.move_to("2027-05-10")
    past = weekly_saturday.dates.filter(local_date__lte=date(2027, 5, 8))
    before = list(past.order_by("pk").values())

    data = on_saturdays(weekly_saturday, until=date(2027, 5, 9))
    event = save(weekly_saturday, data)

    assert list(past.order_by("pk").values()) == before
    assert days(event) == [1, 8, 22]
    assert day(event, 22).cancelled_by_rule
    assert event.repeat_until == date(2027, 5, 9)
    [change] = sent
    assert [row.kind for row in change.dates] == [ChangeKind.CANCELLED]


def test_ending_a_series_early_after_its_weekday_changed(weekly_saturday, clock):
    """None of the new rule's past days has a row, but the older dates do."""
    clock.move_to("2027-05-10")
    save(weekly_saturday, on_sundays(weekly_saturday))
    assert days(weekly_saturday) == [1, 8, 16, 23]

    event = save(weekly_saturday, on_sundays(weekly_saturday, until=date(2027, 5, 9)))

    assert days(event) == [1, 8]


def test_ending_a_series_early_never_leaves_it_without_dates(weekly_saturday):
    """The start is before today, so its days were never created."""
    started = on_saturdays(weekly_saturday, first=SATURDAY - timedelta(days=14))
    save(weekly_saturday, started)
    shorter = replace(started, rule=replace(started.rule, until=date(2027, 4, 18)))
    refused("in_past", "until", save, weekly_saturday, shorter)


def stored(event):
    """The event and its dates as the database has them."""
    return (
        Event.objects.filter(pk=event.pk).values().get(),
        list(event.dates.order_by("pk").values()),
    )


def refused_whole(code, field, event, data, sent):
    """Refused, with nothing written and nobody told."""
    before = stored(event)
    sent.clear()
    refused(code, field, save, event, data)
    assert stored(event) == before
    assert sent == []


@pytest.mark.parametrize(
    ("now", "until", "code"),
    [
        # The 1st is still to come, but the host cancelled it.
        ("2027-04-20", date(2027, 5, 1), "date_cancelled"),
        # It is under way, or over, and never took place.
        ("2027-05-01 16:00:00", date(2027, 5, 1), "in_past"),
        ("2027-05-03", date(2027, 5, 2), "in_past"),
    ],
)
def test_a_series_is_not_shortened_to_dates_the_host_cancelled(
    weekly_saturday, attendee, clock, sent, now, until, code
):
    cancel_date(day(weekly_saturday, 1), actor=None)
    make_attendance(day(weekly_saturday, 8), attendee)
    clock.move_to(now)

    shorter = on_saturdays(weekly_saturday, until=until)

    refused_whole(code, "until", weekly_saturday, shorter, sent)


def test_a_series_is_not_shortened_to_dates_a_rule_cancelled(
    weekly_saturday, attendee, clock, sent
):
    """The 1st was dropped by a rule that began on the 2nd, and stayed off."""
    make_attendance(day(weekly_saturday, 1), attendee)
    event = save(weekly_saturday, on_sundays(weekly_saturday))
    clock.move_to("2027-05-01 16:00:00")
    event = save(event, on_saturdays(event))

    shorter = on_saturdays(event, until=date(2027, 5, 1))

    refused_whole("in_past", "until", event, shorter, sent)


def test_a_series_with_a_cancelled_date_can_be_shortened_to_the_others(
    weekly_saturday, clock
):
    cancel_date(day(weekly_saturday, 1), actor=None)
    event = save(weekly_saturday, on_saturdays(weekly_saturday, until=date(2027, 5, 8)))
    assert days(event, cancelled_at=None) == [8]

    # Once that one has run, the rest may go.
    event = save(event, on_saturdays(event))
    clock.move_to("2027-05-10")
    event = save(event, on_saturdays(event, until=date(2027, 5, 9)))
    assert days(event, cancelled_at=None) == [8]


# The 1st is over and the 8th is under way, or cancelled and still to come.
@pytest.mark.parametrize("last", ["under way", "cancelled"])
def test_new_times_that_reach_no_date_of_a_series_are_refused(
    weekly_saturday, clock, sent, last
):
    until = date(2027, 5, 8)
    event = save(weekly_saturday, on_saturdays(weekly_saturday, until=until))
    if last == "cancelled":
        cancel_date(day(event, 8), actor=None)
    clock.move_to("2027-05-08 16:00:00" if last == "under way" else "2027-05-02")

    longer = on_saturdays(event, until=until, hours=5)
    refused_whole("already_started", "end", event, longer, sent)
    hour_later = SATURDAY + timedelta(hours=1)
    later = on_saturdays(event, until=until, first=hour_later)
    refused_whole("already_started", "start", event, later, sent)
    zone = event_data(event, timezone=TORONTO)
    refused_whole("already_started", "timezone", event, zone, sent)
    both = replace(longer, timezone=TORONTO)
    refused_whole("already_started", "end", event, both, sent)

    assert save(event, event_data(event, title="Thanks")).title == "Thanks"


@pytest.mark.parametrize("repeats", [True, False])
def test_a_start_already_past_today_is_refused_for_todays_only_date(
    weekly_saturday, clock, sent, repeats
):
    """Nothing has started: it is the new start that is over."""
    until = date(2027, 5, 1)
    event = save(weekly_saturday, on_saturdays(weekly_saturday, until=until))
    clock.move_to("2027-05-01 14:00:00")  # 08:00, an hour before the start
    earlier = SATURDAY - timedelta(hours=2)
    data = (
        on_saturdays(event, until=until, first=earlier)
        if repeats
        else once(event, earlier)
    )

    refused_whole("in_past", "start", event, data, sent)


def test_ending_a_series_early_takes_no_new_end_time(weekly_saturday, clock, sent):
    clock.move_to("2027-05-10")
    until = date(2027, 5, 9)

    longer = on_saturdays(weekly_saturday, until=until, hours=5)

    refused_whole("already_started", "end", weekly_saturday, longer, sent)
    assert days(save(weekly_saturday, on_saturdays(weekly_saturday, until=until)))


def test_new_times_that_reach_one_date_of_a_series_are_taken(weekly_saturday, clock):
    until = date(2027, 5, 8)
    event = save(weekly_saturday, on_saturdays(weekly_saturday, until=until))
    clock.move_to("2027-05-02")

    event = save(event, on_saturdays(event, until=until, hours=5))
    assert [row.ends_at.hour for row in event.dates.order_by("pk")] == [19, 20]

    # Or a date that the same edit adds.
    clock.move_to("2027-05-08 16:00:00")
    event = save(event, on_saturdays(event, until=date(2027, 5, 15), hours=6))
    assert day(event, 15).ends_at.hour == 21


def test_new_times_are_taken_beside_a_date_to_come_set_by_hand(weekly_saturday, clock):
    """It keeps its own times, but nothing has started that would forbid them."""
    until = date(2027, 5, 8)
    event = save(weekly_saturday, on_saturdays(weekly_saturday, until=until))
    set_times(day(event, 8), time(11), time(15))
    clock.move_to("2027-05-02")

    event = save(event, on_saturdays(event, until=until, hours=5))

    assert event.first_end == "2027-05-01T14:00"
    assert day(event, 8).ends_at.hour == 21


def test_moving_the_start_so_the_event_is_over_is_refused(weekly_saturday, clock):
    clock.move_to("2027-05-10")
    earlier = on_saturdays(
        weekly_saturday, first=SATURDAY - timedelta(hours=1), until=date(2027, 5, 9)
    )
    refused("in_past", "until", save, weekly_saturday, earlier)
    zone = replace(
        on_saturdays(weekly_saturday, until=date(2027, 5, 9)),
        timezone="America/Toronto",
    )
    refused("in_past", "until", save, weekly_saturday, zone)


def test_turning_the_repeat_off_after_the_first_date_ends_the_series(
    weekly_saturday, clock
):
    clock.move_to("2027-05-10")
    event = save(weekly_saturday, once(weekly_saturday, SATURDAY))
    assert days(event, cancelled_at=None) == [1, 8]


@pytest.fixture
def published_late(clock, host):
    """Saturdays from 6 February to 29 May, published on 20 April: the dates
    before that were never stored."""
    first = datetime(2027, 2, 6, 9)
    data = event_data(
        make_event(host),
        start=first,
        end=first + timedelta(hours=4),
        rule=RepeatRule(1, (5,), UNTIL),
    )
    event, _ = create_event(host, data)
    return event


def stored_days(event, **filters):
    rows = event.dates.filter(**filters).order_by("local_date")
    return [f"{row.local_date:%m-%d}" for row in rows]


def test_a_rule_change_brings_back_no_date_from_before_publishing(published_late):
    longer = event_data(published_late, rule=RepeatRule(1, (5, 6), date(2027, 5, 2)))

    save(published_late, longer)

    assert stored_days(published_late) == ["04-24", "04-25", "05-01", "05-02"]


def test_a_time_change_reaches_every_date_published_late(published_late):
    start = datetime(2027, 2, 6, 10)

    save(published_late, event_data(published_late, start=start))

    hours = {row.starts_at.hour for row in published_late.dates.all()}
    assert hours == {16}
    assert published_late.dates.count() == 6


@pytest.mark.parametrize("how", ["repeat off", "until"])
def test_a_series_published_late_can_be_ended_once_it_has_run(
    published_late, clock, how
):
    """Its first date, which the rule still starts from, has no row."""
    rule = None if how == "repeat off" else RepeatRule(1, (5,), date(2027, 4, 18))
    ended = event_data(published_late, rule=rule)
    code = "already_started" if rule is None else "in_past"
    refused(code, "start" if rule is None else "until", save, published_late, ended)

    clock.move_to("2027-04-26")
    event = save(published_late, ended)

    assert stored_days(event) == ["04-24"]
    assert event.status == Event.LIVE


def test_a_series_published_late_is_not_ended_with_only_a_cancelled_date(
    published_late, clock
):
    cancel_date(published_late.dates.get(local_date=date(2027, 4, 24)), actor=None)
    clock.move_to("2027-04-26")
    ended = event_data(published_late, rule=None)

    refused("already_started", "start", save, published_late, ended)


@pytest.mark.parametrize("first", ["moved", "set by hand", "cancelled"])
def test_repeat_off_after_a_first_date_that_differs_from_the_rule(
    weekly_saturday, attendee, clock, sent, first
):
    """The host changed neither the start nor the end in this edit."""
    if first == "set by hand":
        set_times(day(weekly_saturday, 1), time(11), time(12))
    elif first == "cancelled":
        cancel_date(day(weekly_saturday, 1), actor=None)
    make_attendance(day(weekly_saturday, 22), attendee)
    clock.move_to("2027-05-03")
    if first == "moved":
        later = SATURDAY + timedelta(hours=1)
        save(weekly_saturday, on_saturdays(weekly_saturday, first=later))
        weekly_saturday.refresh_from_db()
    clock.move_to("2027-05-10")
    sent.clear()
    started = weekly_saturday.dates.filter(local_date__lte=date(2027, 5, 8))
    before = list(started.order_by("pk").values())

    event = save(weekly_saturday, event_data(weekly_saturday, rule=None))

    assert event.repeat_interval == 0
    assert list(started.order_by("pk").values()) == before
    assert days(event) == [1, 8, 22]
    [change] = sent
    [dropped] = change.dates
    assert dropped.date_id == day(event, 22).pk
    assert (dropped.kind, dropped.attending_user_ids) == (
        ChangeKind.CANCELLED,
        (attendee.pk,),
    )


def test_repeat_off_needs_a_started_date_that_is_still_on(weekly_saturday, clock):
    cancel_date(day(weekly_saturday, 1), actor=None)
    clock.move_to("2027-05-03")

    ended = event_data(weekly_saturday, rule=None)

    refused("date_cancelled", "start", save, weekly_saturday, ended)
    assert days(weekly_saturday, cancelled_at=None) == [8, 15, 22, 29]


def test_repeat_off_waits_for_a_first_date_set_to_end_later(weekly_saturday, clock):
    """Over by the rule, but not yet by the hours the host set."""
    set_times(day(weekly_saturday, 1), time(11), time(17))
    clock.move_to("2027-05-01 20:00:00")
    ended = event_data(weekly_saturday, rule=None)

    refused("already_started", "start", save, weekly_saturday, ended)

    clock.move_to("2027-05-01 23:00:00")
    assert days(save(weekly_saturday, ended)) == [1]


@pytest.mark.parametrize("late", [True, False], ids=["late", "ordinary"])
def test_an_end_change_that_reaches_no_date_is_refused(request, clock, sent, late):
    event = request.getfixturevalue("published_late" if late else "weekly_saturday")
    # The one stored date that has started is under way.
    clock.move_to("2027-04-24 16:00:00" if late else "2027-05-08 16:00:00")
    longer = datetime.fromisoformat(event.first_end) + timedelta(hours=1)
    both = event_data(event, rule=None, end=longer)
    refused("already_started", "start", save, event, both)
    event = save(event, event_data(event, rule=None))
    sent.clear()
    before = list(event.dates.order_by("pk").values())

    for change in (
        {"end": longer},
        {"timezone": "America/Toronto"},
        {"start": datetime(2027, 6, 5, 9), "end": datetime(2027, 6, 5, 13)},
    ):
        refused("event_over", None, save, event, event_data(event, **change))

    assert list(event.dates.order_by("pk").values()) == before
    assert sent == []
    assert save(event, event_data(event, title="Thanks")).title == "Thanks"


def test_a_series_published_late_does_not_become_an_event_with_no_date(clock, host):
    """Its first date, stretched past now, would be under way without a row."""
    first = datetime(2027, 4, 10, 9)
    rule = RepeatRule(1, (5,), UNTIL)
    data = event_data(
        make_event(host), start=first, end=first + timedelta(hours=4), rule=rule
    )
    event, _ = create_event(host, data)
    clock.move_to("2027-04-26")

    stretched = replace(data, rule=None, end=first + timedelta(days=30))

    refused("already_started", "start", save, event, stretched)


def test_running_single_event_can_be_ended_early(single, attendee, clock, sent):
    make_attendance(single.dates.get(), attendee)
    clock.move_to("2027-05-01 18:00:00")

    event = save(single, once(single, SATURDAY, hours=2))

    assert event.dates.get().ends_at.hour == 17
    [change] = sent
    assert change.time_changed
    assert change.dates[0].attending_user_ids == (attendee.pk,)


def wall(row, zone):
    return [
        moment.astimezone(ZoneInfo(zone)).strftime("%d %H:%M")
        for moment in (row.starts_at, row.ends_at)
    ]


TORONTO = "America/Toronto"


def test_time_zone_edit_keeps_the_wall_time_set_by_hand(
    weekly_saturday, attendee, sent
):
    row = set_times(day(weekly_saturday, 8), time(11), time(15))
    make_attendance(row, attendee)
    sent.clear()

    event = save(weekly_saturday, event_data(weekly_saturday, timezone=TORONTO))

    moved = day(event, 8)
    assert wall(moved, TORONTO) == ["08 11:00", "08 15:00"]
    assert (moved.pk, moved.time_overridden) == (row.pk, True)
    [change] = sent
    assert change.time_changed and len(change.dates) == 5
    [told] = [entry for entry in change.dates if entry.date_id == row.pk]
    assert told.kind == ChangeKind.CHANGED
    assert (told.old_starts_at, told.starts_at) == (row.starts_at, moved.starts_at)
    assert told.attending_user_ids == (attendee.pk,)


def test_late_time_set_by_hand_stays_on_its_day_after_a_time_zone_edit(
    weekly_saturday,
):
    set_times(day(weekly_saturday, 8), time(23), time(1))
    event = save(weekly_saturday, event_data(weekly_saturday, timezone=TORONTO))
    row = day(event, 8)
    assert wall(row, TORONTO) == ["08 23:00", "09 01:00"]

    row = set_times(row, None, time(2))

    assert row.local_date == date(2027, 5, 8)
    assert wall(row, TORONTO) == ["08 23:00", "09 02:00"]


def test_time_set_by_hand_that_the_new_zone_skips_still_ends_after_it_starts(
    clock, host
):
    # Clocks go forward in Toronto at 02:00 on Sunday 14 March 2027, and in
    # Regina never.
    clock.move_to("2027-03-01")
    rule = RepeatRule(1, (6,), date(2027, 3, 21))
    event = make_event(host, start="2027-03-07T09:00", tz="America/Regina", rule=rule)
    row = event.dates.get(local_date=date(2027, 3, 14))
    set_times(row, time(2, 30), time(3))

    save(event, event_data(event, timezone=TORONTO))

    row.refresh_from_db()
    assert row.ends_at - row.starts_at == timedelta(minutes=30)
    assert wall(row, TORONTO) == ["14 03:30", "14 04:00"]


@pytest.mark.parametrize("zone_edit", ["with the drop", "while dropped", "on return"])
def test_revived_time_set_by_hand_keeps_its_wall_time_across_a_time_zone_edit(
    weekly_saturday, attendee, sent, zone_edit
):
    event = weekly_saturday
    row = set_times(day(event, 8), time(23), time(1))
    make_attendance(row, attendee)
    zone = event.timezone
    sent.clear()

    if zone_edit == "with the drop":
        zone = TORONTO
    save(event, replace(on_sundays(event), timezone=zone))
    [cancelled] = [c for c in sent[0].dates if c.date_id == row.pk]
    assert cancelled.kind == ChangeKind.CANCELLED
    assert cancelled.starts_at == cancelled.old_starts_at == row.starts_at
    if zone_edit == "while dropped":
        zone = TORONTO
        save(event, replace(on_sundays(event), timezone=zone))
        assert row.pk not in [change.date_id for change in sent[-1].dates]
    event = save(event, replace(on_saturdays(event), timezone=TORONTO))

    returned = day(event, 8)
    assert returned.cancelled_at is None and returned.time_overridden
    assert wall(returned, TORONTO) == ["08 23:00", "09 01:00"]
    [restored] = [c for c in sent[-1].dates if c.date_id == row.pk]
    assert restored.kind == ChangeKind.RESTORED
    assert restored.starts_at == returned.starts_at


def test_time_zone_edit_moves_the_hand_set_time_of_a_date_the_host_cancelled(
    weekly_saturday, sent
):
    row = set_times(day(weekly_saturday, 8), time(11), time(15))
    cancel_date(row, actor=None)

    event = save(weekly_saturday, event_data(weekly_saturday, timezone=TORONTO))

    moved = day(event, 8)
    assert wall(moved, TORONTO) == ["08 11:00", "08 15:00"]
    assert moved.cancelled_at is not None and moved.time_overridden
    assert row.pk not in [change.date_id for change in sent[-1].dates]


# --- Between single and repeating (decision 10) -----------------------------


def test_single_event_made_weekly_keeps_its_date(single, attendee):
    row = single.dates.get()
    make_attendance(row, attendee)
    event = save(single, on_saturdays(single))
    assert days(event) == [1, 8, 15, 22, 29]
    assert day(event, 1).pk == row.pk
    assert event.repeat_interval == 1


def test_weekly_event_made_single_keeps_the_matching_day(weekly_saturday, attendee):
    make_attendance(day(weekly_saturday, 8), attendee)
    row = day(weekly_saturday, 15)

    event = save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 15, 10)))

    assert days(event, cancelled_at=None) == [15]
    assert day(event, 15).pk == row.pk
    assert day(event, 15).starts_at.hour == 16
    assert day(event, 8).cancelled_by_rule
    assert (event.repeat_interval, event.repeat_weekdays, event.repeat_until) == (
        0,
        [],
        None,
    )


def test_becoming_single_drops_the_time_set_by_hand(weekly_saturday, sent):
    set_times(day(weekly_saturday, 8), time(11), time(15))

    event = save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 8, 9)))

    row = event.dates.get()
    assert (row.starts_at.hour, row.ends_at.hour) == (15, 19)
    assert not row.time_overridden
    assert sent[-1].time_changed


def test_becoming_single_at_the_time_set_by_hand_moves_nothing(weekly_saturday, sent):
    set_times(day(weekly_saturday, 8), time(11), time(15))
    sent.clear()

    event = save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 8, 11)))

    row = event.dates.get()
    assert (row.starts_at.hour, row.time_overridden) == (17, False)
    assert sent == []


def test_single_event_with_older_rows_still_moves_its_own_date(
    weekly_saturday, attendee, clock
):
    make_attendance(day(weekly_saturday, 22), attendee)
    clock.move_to("2027-05-02")
    save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 15, 9)))
    row = day(weekly_saturday, 15)
    make_attendance(row, attendee)

    event = save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 16, 9)))

    assert days(event) == [1, 16, 22]
    assert day(event, 16).pk == row.pk

    # The 22nd still holds a cancelled row, so that one comes back instead.
    event = save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 22, 9)))
    assert days(event, cancelled_at=None) == [1, 22]
    assert day(event, 16).cancelled_by_rule


def test_weekly_event_cannot_become_single_on_a_day_the_host_cancelled(
    weekly_saturday,
):
    cancel_date(day(weekly_saturday, 8), actor=None)
    data = once(weekly_saturday, datetime(2027, 5, 8, 9))
    refused("date_cancelled", "start", save, weekly_saturday, data)


def test_weekly_event_cannot_become_single_at_a_time_already_started(
    weekly_saturday, clock
):
    clock.move_to("2027-05-08 16:00:00")
    # Today's date is running, so its times cannot follow the new ones.
    later = once(weekly_saturday, datetime(2027, 5, 8, 12))
    refused("already_started", "start", save, weekly_saturday, later)
    # Friday has no row, and one that has begun is never created.
    running = once(weekly_saturday, datetime(2027, 5, 7, 9), hours=48)
    refused("already_started", "start", save, weekly_saturday, running)

    same = once(weekly_saturday, datetime(2027, 5, 8, 9))
    assert days(save(weekly_saturday, same)) == [1, 8]


# --- One date (decisions 7 and 8) -------------------------------------------


def test_update_date_changes_time_and_note_of_one_date(weekly_saturday):
    row = set_times(day(weekly_saturday, 8), time(20), time(1), note=" Indoors ")

    row.refresh_from_db()
    assert row.starts_at.isoformat() == "2027-05-09T02:00:00+00:00"
    assert row.ends_at - row.starts_at == timedelta(hours=5)
    assert (row.local_date, row.note) == (date(2027, 5, 8), "Indoors")
    assert row.time_overridden
    assert weekly_saturday.dates.filter(time_overridden=True).count() == 1


def test_sending_the_same_times_is_not_a_time_change(weekly_saturday, clock):
    clock.move_to("2027-05-01 16:00:00")
    row = set_times(day(weekly_saturday, 1), time(9), time(13), note="Indoors")
    assert (row.note, row.time_overridden) == ("Indoors", False)


def test_started_date_keeps_its_times_but_takes_a_note_until_it_ends(
    weekly_saturday, clock
):
    row = day(weekly_saturday, 1)
    clock.move_to("2027-05-01 15:00:00")
    refused("already_started", "start_time", set_times, row, time(10), time(13))
    refused("already_started", "end_time", set_times, row, None, time(14))
    assert set_times(row, None, None, note="Hall B").note == "Hall B"

    clock.move_to("2027-05-01 19:00:00")
    refused("date_over", "note", set_times, row, None, None, note="Too late")


@pytest.mark.parametrize(
    "start, end",
    [
        (time(6), time(7)),  # over already
        (time(6), None),  # under way
        (time(8), time(13)),  # starting this minute
    ],
)
def test_one_dates_start_cannot_move_into_the_past(weekly_saturday, clock, start, end):
    clock.move_to("2027-05-01 14:00:00")  # 08:00 in Edmonton
    row = day(weekly_saturday, 1)

    refused("in_past", "start_time", set_times, row, start, end)

    assert set_times(row, time(8, 1), None).starts_at.minute == 1


def test_only_the_end_of_todays_date_can_change(weekly_saturday, clock):
    clock.move_to("2027-05-01 14:00:00")

    row = set_times(day(weekly_saturday, 1), None, time(10))

    assert (row.starts_at.hour, row.ends_at.hour) == (15, 16)


def test_cancelled_date_refuses_edits_and_a_second_cancel(weekly_saturday):
    row = day(weekly_saturday, 8)
    cancelled = cancel_date(row, actor=None)
    assert cancelled.cancelled_at is not None and not cancelled.cancelled_by_rule
    refused("date_cancelled", None, set_times, row, None, None, note="Hi")
    refused("date_cancelled", None, cancel_date, row, actor=None)


@pytest.mark.parametrize("note", ["x" * 141, "a\x00b"])
def test_bad_note_is_refused(weekly_saturday, note):
    row = day(weekly_saturday, 8)
    refused("invalid", "note", set_times, row, None, None, note=note)


def test_single_event_date_takes_a_note_but_not_new_times(single):
    row = single.dates.get()
    refused("edit_event_instead", "start_time", set_times, row, time(10), None)
    assert set_times(row, time(9), time(13), note="Indoors").note == "Indoors"


def test_cancel_date_cancels_only_that_date_of_a_series(weekly_saturday):
    cancel_date(day(weekly_saturday, 8), actor=weekly_saturday.host)
    weekly_saturday.refresh_from_db()
    assert weekly_saturday.status == Event.LIVE
    assert days(weekly_saturday, cancelled_at=None) == [1, 15, 22, 29]


def test_cancel_date_works_until_the_date_ends(weekly_saturday, attendee, clock, sent):
    first, second = day(weekly_saturday, 1), day(weekly_saturday, 8)
    make_attendance(first, attendee)
    clock.move_to("2027-05-01 18:59:00")
    assert cancel_date(first, actor=None).cancelled_at is not None
    [change] = sent
    assert [row.attending_user_ids for row in change.dates] == [(attendee.pk,)]

    clock.move_to("2027-05-08 19:00:00")
    refused("date_over", None, cancel_date, second, actor=None)


def test_cancel_date_refuses_the_ended_date_of_a_single_event(single, clock):
    clock.move_to("2027-05-01 19:00:00")
    refused("date_over", None, cancel_date, single.dates.get(), actor=None)
    single.refresh_from_db()
    assert single.status == Event.LIVE


def test_cancel_date_of_a_single_event_cancels_the_event(single, clock):
    row = cancel_date(single.dates.get(), actor=single.host)
    single.refresh_from_db()
    assert single.status == Event.CANCELLED
    assert row.cancelled_at is not None

    clock.move_to("2027-05-01 16:00:00")
    running = make_event(single.host)
    cancel_date(running.dates.get(), actor=single.host)
    running.refresh_from_db()
    assert running.status == Event.CANCELLED


def test_date_of_a_former_series_does_not_cancel_the_event(weekly_saturday, clock):
    clock.move_to("2027-05-08 16:00:00")  # the 1st is over, the 8th running
    save(weekly_saturday, once(weekly_saturday, datetime(2027, 5, 15, 9)))

    refused("date_over", None, cancel_date, day(weekly_saturday, 1), actor=None)
    cancel_date(day(weekly_saturday, 8), actor=None)

    weekly_saturday.refresh_from_db()
    assert weekly_saturday.status == Event.LIVE
    assert days(weekly_saturday, cancelled_at=None) == [1, 15]


# --- All-day events have no clock times of their own -------------------------

MIDNIGHT = datetime(2027, 5, 1)


def all_day(event, weekdays=(5,), **changes):
    data = series(event, first=MIDNIGHT, weekdays=weekdays, hours=24)
    return replace(data, all_day=True, **changes)


def clock_times(row):
    zone = ZoneInfo(row.event.timezone)
    start, end = (moment.astimezone(zone) for moment in (row.starts_at, row.ends_at))
    return (start.time(), end.time(), row.time_overridden)


WHOLE_DAY = (time(0), time(0), False)


@pytest.mark.parametrize(
    ("times", "field"),
    [((None, time(12)), "end_time"), ((time(9), None), "start_time")],
)
def test_a_date_of_an_all_day_event_takes_no_times(weekly_saturday, times, field):
    event = save(weekly_saturday, all_day(weekly_saturday))
    row = day(event, 8)

    refused("all_day_event", field, set_times, row, *times)

    assert clock_times(day(event, 8)) == WHOLE_DAY


def test_a_date_of_an_all_day_event_still_takes_a_note(weekly_saturday):
    event = save(weekly_saturday, all_day(weekly_saturday))

    row = set_times(day(event, 8), time(0), time(0), note="Indoors")

    assert (row.note, row.time_overridden) == ("Indoors", False)


def test_turning_all_day_on_drops_times_set_by_hand(weekly_saturday, attendee, sent):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    set_times(row, time(17), time(19))
    set_times(day(weekly_saturday, 15), time(17), time(19))
    cancel_date(day(weekly_saturday, 15), actor=None)
    sent.clear()

    event = save(weekly_saturday, all_day(weekly_saturday))

    assert clock_times(day(event, 8)) == WHOLE_DAY
    assert clock_times(day(event, 15)) == WHOLE_DAY
    assert day(event, 15).cancelled_at is not None
    assert [change.pk for change in event.dates.filter(time_overridden=True)] == []
    (signal,) = sent
    assert row.pk in [change.date_id for change in signal.dates]


def test_a_dropped_day_comes_back_without_its_hand_set_time(weekly_saturday, attendee):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    set_times(row, time(17), time(19))
    once_a_fortnight = all_day(
        weekly_saturday, rule=RepeatRule(2, (5,), date(2027, 5, 29))
    )
    event = save(weekly_saturday, once_a_fortnight)
    assert day(event, 8).cancelled_by_rule
    assert clock_times(day(event, 8)) == WHOLE_DAY

    event = save(event, all_day(event))

    assert day(event, 8).cancelled_at is None
    assert clock_times(day(event, 8)) == WHOLE_DAY


def test_all_day_drops_times_even_when_the_schedule_is_the_same(clock, host):
    # Midnight to midnight already, so only the flag changes.
    event = make_event(
        host, start="2027-05-01T00:00", hours=24, rule=RepeatRule(1, (5,), UNTIL)
    )
    set_times(day(event, 8), time(17), time(19))

    event = save(event, event_data(event, all_day=True))

    assert clock_times(day(event, 8)) == WHOLE_DAY


def test_all_day_leaves_a_started_date_alone(weekly_saturday, clock):
    set_times(day(weekly_saturday, 1), time(17), time(19))
    clock.move_to("2027-05-02 00:00")

    event = save(weekly_saturday, all_day(weekly_saturday))

    assert clock_times(day(event, 1)) == (time(17), time(19), True)


def test_all_day_from_today_keeps_todays_times_but_not_as_hand_set(
    weekly_saturday, clock
):
    set_times(day(weekly_saturday, 1), time(17), time(19))

    # 06:00 in Edmonton: today's date is still to come, its midnight is not.
    clock.move_to("2027-05-01 12:00")
    event = save(weekly_saturday, all_day(weekly_saturday))

    assert clock_times(day(event, 1)) == (time(17), time(19), False)


# --- One time of one date ----------------------------------------------------


@pytest.mark.parametrize(
    ("times", "field"),
    [((time(14), None), "start_time"), ((None, time(8)), "end_time")],
)
def test_one_time_may_not_push_a_date_over_midnight(weekly_saturday, times, field):
    row = day(weekly_saturday, 8)

    refused("end_before_start", field, set_times, row, *times)

    assert clock_times(day(weekly_saturday, 8)) == (time(9), time(13), False)


def test_both_times_may_run_over_midnight_and_then_change_one_at_a_time(
    weekly_saturday,
):
    row = set_times(day(weekly_saturday, 8), time(22), time(2))
    assert clock_times(row) == (time(22), time(2), True)

    assert clock_times(set_times(row, time(21), None))[:2] == (time(21), time(2))
    assert clock_times(set_times(row, None, time(3)))[:2] == (time(21), time(3))


def leftover(event, number):
    """A date of a former series: set by hand, cancelled, and still there after
    the repeat was turned off."""
    set_times(day(event, number), time(17), time(19))
    cancel_date(day(event, number), actor=None)
    return save(event, once(event, SATURDAY))


def all_day_once(event):
    return replace(once(event, MIDNIGHT, hours=24), all_day=True)


def test_all_day_drops_the_time_on_a_former_series_date(weekly_saturday, sent):
    event = leftover(weekly_saturday, 15)
    sent.clear()

    event = save(event, all_day_once(event))

    assert clock_times(day(event, 15)) == WHOLE_DAY
    assert day(event, 15).cancelled_at is not None
    (signal,) = sent
    assert [change.date_id for change in signal.dates] == [day(event, 1).pk]


def test_a_title_edit_saves_when_over_whatever_is_left_over(
    weekly_saturday, clock, sent
):
    event = save(leftover(weekly_saturday, 15), all_day_once(weekly_saturday))
    # As a row written before times were dropped may still be.
    event.dates.filter(local_date=date(2027, 5, 15)).update(time_overridden=True)
    clock.move_to("2027-05-05")
    sent.clear()

    event = save(event, event_data(event, title="Past market"))

    assert event.title == "Past market"
    assert clock_times(day(event, 15)) == WHOLE_DAY
    assert sent == []


# 06:00 in Edmonton on 8 May: that date is still to come, its midnight is not.
@pytest.mark.parametrize("cancelled_by", ["host", "rule"])
def test_all_day_from_today_leaves_a_cancelled_date_to_come(
    weekly_saturday, attendee, clock, cancelled_by
):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    set_times(row, time(17), time(19))
    if cancelled_by == "host":
        cancel_date(day(weekly_saturday, 8), actor=None)
        data = all_day(weekly_saturday)
    else:
        data = all_day(weekly_saturday, rule=RepeatRule(2, (5,), UNTIL))
    clock.move_to("2027-05-08 12:00")

    event = save(weekly_saturday, data)

    assert day(event, 8).cancelled_at is not None
    assert clock_times(day(event, 8)) == (time(17), time(19), False)


def test_a_rule_can_still_restore_todays_date_after_all_day(
    weekly_saturday, attendee, clock
):
    row = day(weekly_saturday, 8)
    make_attendance(row, attendee)
    set_times(row, time(17), time(19))
    clock.move_to("2027-05-08 12:00")
    fortnightly = all_day(weekly_saturday, rule=RepeatRule(2, (5,), UNTIL))
    event = save(weekly_saturday, fortnightly)

    event = save(event, on_saturdays(event))

    assert day(event, 8).cancelled_at is None
    assert clock_times(day(event, 8)) == (time(9), time(13), False)
