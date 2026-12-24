from datetime import date, datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo

import pytest
from wagtail_events.recurrence import (
    Occurrence,
    RepeatRule,
    ScheduleError,
    expand,
    last_day,
    occurrence,
)

TORONTO = "America/Toronto"
# A Wednesday.
NINE = datetime(2027, 5, 5, 9)
TEN = datetime(2027, 5, 5, 10)


def weekly(until, weekdays=(2,), interval=1):
    return RepeatRule(interval, weekdays, until)


def test_nine_am_stays_nine_am_across_both_clock_changes():
    rule = RepeatRule(1, (5,), date(2027, 11, 20))
    rows = expand(datetime(2027, 3, 6, 9), datetime(2027, 3, 6, 13), TORONTO, rule)
    zone = ZoneInfo(TORONTO)
    assert {r.starts_at.astimezone(zone).time() for r in rows} == {time(9)}
    assert {r.ends_at.astimezone(zone).time() for r in rows} == {time(13)}
    assert {r.starts_at.hour for r in rows} == {13, 14}
    assert {r.starts_at.utcoffset() for r in rows} == {timedelta(0)}


def test_single_event_is_one_utc_row():
    assert expand(NINE, TEN, TORONTO, None) == [
        Occurrence(
            date(2027, 5, 5),
            datetime(2027, 5, 5, 13, tzinfo=timezone.utc),
            datetime(2027, 5, 5, 14, tzinfo=timezone.utc),
        )
    ]


def test_start_inside_the_spring_gap_still_ends_after_it_starts():
    row = occurrence(datetime(2027, 3, 14, 2, 30), datetime(2027, 3, 14, 3, 0), TORONTO)
    assert row.ends_at - row.starts_at == timedelta(minutes=30)


def test_a_time_that_happens_twice_means_the_first_one():
    row = occurrence(datetime(2027, 11, 7, 1, 30), datetime(2027, 11, 7, 4), TORONTO)
    assert row.starts_at == datetime(2027, 11, 7, 5, 30, tzinfo=timezone.utc)


def test_alberta_no_longer_changes_its_clocks():
    row = occurrence(
        datetime(2027, 11, 20, 9), datetime(2027, 11, 20, 13), "America/Edmonton"
    )
    assert row.starts_at.hour == 15  # 16 means the time zone data is out of date


def test_two_weekly_with_two_weekdays_counts_from_first_week():
    rows = expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 22), (2, 5), 2))
    assert [r.local_date.day for r in rows] == [5, 8, 19, 22]


def test_a_weekday_before_the_first_date_starts_in_a_later_week():
    rows = expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 24), (0, 2), 2))
    assert [r.local_date.day for r in rows] == [5, 17, 19]


def test_repeated_weekdays_give_one_row_per_date_in_order():
    rows = expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 12), (5, 2, 2)))
    assert [r.local_date.day for r in rows] == [5, 8, 12]


def test_until_is_inclusive():
    rows = expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 19)))
    assert [r.local_date.day for r in rows] == [5, 12, 19]
    rows = expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 18)))
    assert [r.local_date.day for r in rows] == [5, 12]


def test_occurrence_may_end_after_midnight():
    rows = expand(
        datetime(2027, 5, 5, 22),
        datetime(2027, 5, 6, 1),
        TORONTO,
        weekly(date(2027, 5, 12)),
    )
    assert [r.local_date for r in rows] == [date(2027, 5, 5), date(2027, 5, 12)]
    assert {r.ends_at - r.starts_at for r in rows} == {timedelta(hours=3)}


@pytest.mark.parametrize(
    "length, until, code",
    [
        (timedelta(days=60), None, None),
        (timedelta(days=61), None, "too_long"),
        (timedelta(days=60, minutes=1), None, "too_long"),
        (timedelta(hours=24), date(2027, 5, 12), None),
        (timedelta(hours=25), date(2027, 5, 12), "too_long"),
        (timedelta(hours=1), date(2028, 5, 5), None),
        (timedelta(hours=1), date(2028, 5, 6), "repeat_too_long"),
    ],
)
def test_limits(length, until, code):
    rule = None if until is None else weekly(until)
    if code is None:
        assert expand(NINE, NINE + length, TORONTO, rule)
    else:
        with pytest.raises(ScheduleError) as error:
            expand(NINE, NINE + length, TORONTO, rule)
        assert error.value.code == code


# Both run across a Toronto clock change, so elapsed time is an hour off the
# length the host typed.
def test_length_limits_are_measured_on_wall_times():
    occurrence(datetime(2027, 10, 1, 9), datetime(2027, 11, 30, 9), TORONTO)
    rule = weekly(date(2027, 11, 6), (5,))
    assert expand(datetime(2027, 11, 6, 9), datetime(2027, 11, 7, 9), TORONTO, rule)


def test_a_year_from_29_february_is_28_february():
    start, end = datetime(2028, 2, 29, 9), datetime(2028, 2, 29, 10)
    rows = expand(start, end, TORONTO, weekly(date(2029, 2, 28), (1,)))
    assert rows[-1].local_date == date(2029, 2, 27)
    with pytest.raises(ScheduleError) as error:
        expand(start, end, TORONTO, weekly(date(2029, 3, 1), (1,)))
    assert error.value.code == "repeat_too_long"


@pytest.mark.parametrize(
    "start, end, zone, rule, code",
    [
        (NINE, NINE + timedelta(days=61), TORONTO, None, "too_long"),
        (NINE, TEN, TORONTO, weekly(date(2028, 5, 6)), "repeat_too_long"),
        (TEN, NINE, TORONTO, None, "end_before_start"),
        (NINE, NINE, TORONTO, None, "end_before_start"),
        (NINE, NINE, TORONTO, weekly(date(2027, 5, 12)), "end_before_start"),
        (NINE, TEN, TORONTO, weekly(date(2027, 5, 4)), "end_before_start"),
        (NINE, TEN, TORONTO, weekly(None), "repeat_end_missing"),
        (NINE, TEN, TORONTO, weekly(date(2027, 5, 12), (3,)), "first_date_not_in_rule"),
        (NINE, TEN, "Mars/Olympus", None, "unknown_timezone"),
        (NINE, TEN, "", None, "unknown_timezone"),
        (NINE, TEN, "../etc/passwd", None, "unknown_timezone"),
        (NINE, TEN, "/etc/passwd", None, "unknown_timezone"),
        (NINE, TEN, "America", None, "unknown_timezone"),
        (NINE, TEN, "a" * 300, None, "unknown_timezone"),
        (NINE, TEN, "a\x00b", None, "unknown_timezone"),
    ],
)
def test_each_error_code(start, end, zone, rule, code):
    with pytest.raises(ScheduleError) as error:
        expand(start, end, zone, rule)
    assert error.value.code == code


@pytest.mark.parametrize(
    "interval, weekdays",
    [(0, (2,)), (3, (2,)), (-1, (2,)), (1, ()), (1, (2, 7)), (1, (-1, 2))],
)
def test_impossible_rules_are_programming_errors(interval, weekdays):
    with pytest.raises(ValueError):
        expand(NINE, TEN, TORONTO, weekly(date(2027, 5, 12), weekdays, interval))


@pytest.mark.parametrize(
    "ends_at, zone, day",
    [
        # Midnight after the last day.
        (datetime(2027, 5, 3, 6, tzinfo=timezone.utc), "America/Edmonton", (5, 2)),
        # During the last day: it ran before the event became all-day.
        (datetime(2027, 5, 2, 20, tzinfo=timezone.utc), "America/Edmonton", (5, 2)),
        # A clock change skips that midnight, so it reads 01:00.
        (datetime(2027, 4, 29, 22, tzinfo=timezone.utc), "Africa/Cairo", (4, 29)),
    ],
)
def test_last_day_of_an_all_day_date(ends_at, zone, day):
    assert last_day(ends_at, ZoneInfo(zone)) == date(2027, *day)
