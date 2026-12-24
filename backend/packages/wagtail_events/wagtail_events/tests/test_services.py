"""Creating, cancelling, replying and reporting. Schedule edits and the signal
have their own files."""

import uuid
from datetime import date, datetime, time, timedelta

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from wagtail_events.models import (
    Attendance,
    Event,
    EventCategory,
    EventDate,
    EventReport,
)
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    DailyLimitReached,
    EventData,
    EventError,
    cancel_date,
    cancel_event,
    clear_attendance,
    create_event,
    dismiss_report,
    file_report,
    remove_event,
    restore_event,
    set_attendance,
    update_date,
    update_event,
)
from wagtail_events.tests.factories import (
    event_data,
    make_attendance,
    make_category,
    make_event,
)

pytestmark = [pytest.mark.django_db, pytest.mark.usefixtures("clock")]


def form(**changes):
    values = {
        "title": "Spring plant market",
        "category": make_category(),
        "venue_name": "Community hall",
        "city": "Calgary",
        "region": "AB",
        "country": "CA",
        "timezone": "America/Edmonton",
        "start": datetime(2027, 5, 1, 9),
        "end": datetime(2027, 5, 1, 13),
    }
    return EventData(**{**values, **changes})


def refused(code, field, call, *args, **kwargs):
    with pytest.raises(EventError) as error:
        call(*args, **kwargs)
    assert (error.value.code, error.value.field) == (code, field)


# --- Creating ---------------------------------------------------------------


def test_create_saves_the_event_and_every_date(host, sent):
    rule = RepeatRule(2, (6, 5, 5), date(2027, 5, 16))
    event, created = create_event(host, form(rule=rule, description=" Plants. "))

    assert created
    event = Event.objects.get(pk=event.pk)
    assert (event.host, event.status) == (host, Event.LIVE)
    assert event.description == "Plants."
    assert (event.first_start, event.first_end) == (
        "2027-05-01T09:00",
        "2027-05-01T13:00",
    )
    assert (event.repeat_interval, event.repeat_weekdays, event.repeat_until) == (
        2,
        [5, 6],
        date(2027, 5, 16),
    )
    days = event.dates.order_by("starts_at").values_list("local_date", flat=True)
    assert [day.day for day in days] == [1, 2, 15, 16]
    assert sent == []


def test_eleventh_event_in_24_hours_is_refused(host, attendee, clock):
    for _ in range(10):
        create_event(host, form())

    with pytest.raises(DailyLimitReached) as error:
        create_event(host, form())
    assert (error.value.code, error.value.field) == ("daily_limit", None)
    assert Event.objects.count() == 10

    create_event(attendee, form())
    clock.tick(timedelta(hours=24))
    create_event(host, form())


def test_daily_limit_is_a_setting(host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    create_event(host, form())
    refused("daily_limit", None, create_event, host, form())


def test_rejected_form_does_not_use_the_daily_limit(host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    for _ in range(3):
        refused("invalid", "title", create_event, host, form(title=" "))
    create_event(host, form())


def test_parallel_creates_cannot_pass_the_limit(host):
    with CaptureQueriesContext(connection) as queries:
        create_event(host, form(), client_key=uuid.uuid4())

    sql = [q["sql"] for q in queries if q["sql"].startswith("SELECT")]
    users = f'FROM "{get_user_model()._meta.db_table}"'
    events = f'FROM "{Event._meta.db_table}"'
    # Not FOR UPDATE, which would also hold up every insert that only points at
    # the host: a reply or a post of theirs.
    lock = next(i for i, q in enumerate(sql) if users in q and "FOR NO KEY UPDATE" in q)
    reads = [i for i, q in enumerate(sql) if events in q]
    # Both the key lookup and the count happen while the host row is locked.
    assert len(reads) == 2
    assert lock < min(reads)


def test_same_client_key_returns_the_same_event(host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    key = uuid.uuid4()
    first, _ = create_event(host, form(), client_key=key)

    # Before the limit is checked, and before the form is.
    again, created = create_event(host, form(title=""), client_key=key)

    assert (again.pk, again.title, created) == (first.pk, first.title, False)
    assert Event.objects.count() == 1


def test_same_client_key_from_another_host_makes_a_new_event(host, attendee):
    key = uuid.uuid4()
    first, _ = create_event(host, form(), client_key=key)
    second, created = create_event(attendee, form(), client_key=key)
    assert created and second.pk != first.pk


# --- Validation (decision 1) ------------------------------------------------


@pytest.mark.parametrize(
    "changes, field",
    [
        ({"title": "   "}, "title"),
        ({"title": "x" * 121}, "title"),
        ({"title": "a\x00b"}, "title"),
        ({"title": "a\ud800b"}, "title"),
        ({"description": "x" * 10_001}, "description"),
        ({"venue_name": "x" * 121}, "venue_name"),
        ({"venue_name": "  "}, "venue_name"),
        ({"address": "x" * 201}, "address"),
        ({"city": " "}, "city"),
        ({"city": "x" * 81}, "city"),
        ({"region": ""}, "region"),
        ({"region": "TX"}, "region"),
        ({"country": ""}, "country"),
        ({"country": "FR"}, "country"),
        ({"online_url": "javascript:alert(1)"}, "online_url"),
        ({"online_url": "ftp://example.com/a"}, "online_url"),
        ({"external_url": "not a link"}, "external_url"),
        ({"category": None}, "category"),
    ],
)
def test_bad_fields_are_named(host, changes, field):
    refused("invalid", field, create_event, host, form(**changes))
    event = make_event(host)
    refused(
        "invalid",
        field,
        update_event,
        event,
        event_data(event, **changes),
        actor=host,
    )


def test_a_category_that_is_gone_is_named(host):
    gone = make_category(slug="gone")
    EventCategory.objects.filter(pk=gone.pk).delete()
    refused("invalid", "category", create_event, host, form(category=gone))


def test_text_is_stripped_before_saving(host):
    event, _ = create_event(
        host,
        form(
            title=" Market ",
            venue_name=" Hall ",
            city=" Calgary ",
            external_url=" https://example.com/shop ",
        ),
    )
    event.refresh_from_db()
    assert (event.title, event.venue_name, event.city, event.external_url) == (
        "Market",
        "Hall",
        "Calgary",
        "https://example.com/shop",
    )


ONLINE = {
    "venue_name": " ",
    "city": "",
    "region": "",
    "country": "",
    "online_url": "https://example.com/live",
}


def test_online_event_needs_no_place(host):
    event, _ = create_event(host, form(**ONLINE))
    assert (event.venue_name, event.city_key) == ("", "")


@pytest.mark.parametrize(
    "part, field",
    [
        ({"address": "1 Main St"}, "city"),
        ({"region": "AB"}, "city"),
        ({"country": "CA"}, "city"),
        ({"city": "Calgary", "country": "CA"}, "region"),
    ],
)
def test_online_event_with_part_of_a_place_is_refused(host, part, field):
    refused("invalid", field, create_event, host, form(**{**ONLINE, **part}))


def test_online_event_with_half_a_place_is_refused(host):
    refused(
        "invalid", "country", create_event, host, form(**{**ONLINE, "city": "Calgary"})
    )


START, END = datetime(2027, 5, 1, 9), datetime(2027, 5, 1, 13)


def weekly(until=date(2027, 5, 29), weekdays=(5,), interval=1):
    return RepeatRule(interval, weekdays, until)


@pytest.mark.parametrize(
    "changes, code, field",
    [
        ({"end": START}, "end_before_start", "end"),
        ({"end": START, "rule": weekly()}, "end_before_start", "end"),
        ({"rule": weekly(date(2027, 4, 30))}, "end_before_start", "until"),
        ({"end": START + timedelta(days=61)}, "too_long", "end"),
        ({"end": START + timedelta(hours=25), "rule": weekly()}, "too_long", "end"),
        ({"rule": weekly(None)}, "repeat_end_missing", "until"),
        ({"rule": weekly(date(2028, 5, 2))}, "repeat_too_long", "until"),
        ({"rule": weekly(weekdays=(6,))}, "first_date_not_in_rule", "start"),
        ({"timezone": "Mars/Olympus"}, "unknown_timezone", "timezone"),
        ({"timezone": "x" * 300}, "unknown_timezone", "timezone"),
        ({"rule": weekly(interval=3)}, "invalid", "interval"),
        ({"rule": weekly(interval=0)}, "invalid", "interval"),
        ({"rule": weekly(weekdays=())}, "invalid", "weekdays"),
        ({"rule": weekly(weekdays=(5, 7))}, "invalid", "weekdays"),
        # Decision 2, and the ends of the calendar.
        (
            {"start": datetime(2032, 4, 21), "end": datetime(2032, 4, 22)},
            "too_far_ahead",
            "start",
        ),
        (
            {"start": datetime(9999, 12, 31, 20), "end": datetime.max},
            "too_far_ahead",
            "start",
        ),
        ({"start": datetime.min, "end": datetime(1, 1, 1, 1)}, "in_past", "start"),
        (
            {"start": datetime(2027, 4, 19, 9), "end": datetime(2027, 4, 19, 13)},
            "in_past",
            "end",
        ),
        (
            {
                "start": datetime(2027, 4, 3, 9),
                "end": datetime(2027, 4, 3, 13),
                "rule": weekly(date(2027, 4, 19)),
            },
            "in_past",
            "until",
        ),
    ],
)
def test_schedule_errors_name_their_field(host, changes, code, field):
    refused(code, field, create_event, host, form(**changes))
    event = make_event(host)
    refused(code, field, update_event, event, event_data(event, **changes), actor=host)


def test_a_start_five_years_ahead_is_allowed(host):
    start = datetime(2032, 4, 20, 5)
    create_event(host, form(start=start, end=start + timedelta(hours=1)))


def test_an_event_already_running_can_be_created(host):
    event, _ = create_event(
        host, form(start=datetime(2027, 4, 19), end=datetime(2027, 4, 30))
    )
    assert event.dates.count() == 1


def test_create_leaves_out_the_dates_already_over(host, sent):
    """A series that began ten weeks ago, published only now."""
    first = datetime(2027, 2, 6, 9)
    data = form(
        start=first, end=first + timedelta(hours=4), rule=weekly(date(2027, 5, 8))
    )

    event, _ = create_event(host, data)

    days = event.dates.order_by("starts_at").values_list("local_date", flat=True)
    assert list(days) == [
        date(2027, 4, 24),
        date(2027, 5, 1),
        date(2027, 5, 8),
    ]
    assert event.first_start == "2027-02-06T09:00"
    assert sent == []


def test_create_keeps_the_date_under_way(host, clock):
    clock.move_to("2027-05-08 16:00:00")

    event, _ = create_event(host, form(rule=weekly()))

    days = event.dates.order_by("starts_at").values_list("local_date", flat=True)
    assert [day.day for day in days] == [8, 15, 22, 29]


# --- Cancelling and removing ------------------------------------------------


def test_an_event_that_is_over_cannot_be_cancelled_but_can_be_removed(
    weekly_saturday, staff, clock, sent
):
    clock.move_to("2027-05-29 19:00:00")  # the last date ends

    refused("event_over", None, cancel_event, weekly_saturday, actor=staff)

    weekly_saturday.refresh_from_db()
    assert weekly_saturday.status == Event.LIVE
    assert remove_event(weekly_saturday, actor=staff).status == Event.REMOVED
    assert sent == []


def test_an_event_cancelled_before_it_was_over_is_still_not_live(single, staff, clock):
    cancel_event(single, actor=staff)
    clock.move_to("2027-05-02")

    refused("not_live", None, cancel_event, single, actor=staff)


def test_cancel_event_cancels_dates_that_have_not_ended(weekly_saturday, clock):
    clock.move_to("2027-05-08 16:00:00")  # during the second date

    event = cancel_event(weekly_saturday, actor=weekly_saturday.host)

    assert event.status == Event.CANCELLED
    rows = event.dates.order_by("starts_at")
    assert [bool(row.cancelled_at) for row in rows] == [False, True, True, True, True]
    assert not any(row.cancelled_by_rule for row in rows)


def test_remove_event_resolves_open_reports(weekly_saturday, attendee, staff):
    report, _ = file_report(weekly_saturday, attendee, reason="spam", detail="")
    closed, _ = file_report(weekly_saturday, staff, reason="spam", detail="")
    dismiss_report(closed, actor=staff)

    event = remove_event(weekly_saturday, actor=staff)

    assert event.status == Event.REMOVED
    assert not event.dates.filter(cancelled_at=None).exists()
    report.refresh_from_db()
    closed.refresh_from_db()
    assert (report.status, report.resolved_by) == (EventReport.REMOVED, staff)
    assert report.resolved_at is not None
    assert closed.status == EventReport.DISMISSED


def test_remove_event_leaves_ended_dates(weekly_saturday, staff, clock):
    clock.move_to("2027-05-01 19:00:00")
    event = remove_event(weekly_saturday, actor=staff)
    assert event.dates.get(cancelled_at=None).local_date == date(2027, 5, 1)


@pytest.mark.parametrize("end_event", [cancel_event, remove_event])
def test_cancelled_or_removed_event_takes_no_cancelling_or_replies(
    weekly_saturday, attendee, staff, end_event
):
    row = weekly_saturday.dates.first()
    make_attendance(row, attendee)
    end_event(weekly_saturday, actor=staff)

    # weekly_saturday still says "live": the locked row decides.
    refused("not_live", None, cancel_event, weekly_saturday, actor=staff)
    refused("not_live", None, cancel_date, row, actor=staff)
    refused("not_live", None, set_attendance, row, attendee, "attending")
    refused("not_live", None, clear_attendance, row, attendee)
    assert remove_event(weekly_saturday, actor=staff).status == Event.REMOVED


# --- Editing what is cancelled ----------------------------------------------


def set_date(row, start=None, end=None, note=None):
    return update_date(row, start_time=start, end_time=end, note=note, actor=None)


def test_details_of_a_cancelled_event_can_change(weekly_saturday, sent):
    cancel_event(weekly_saturday, actor=None)
    sent.clear()
    changes = {"title": "Swap", "address": "1 Main St", "description": "Bring pots."}

    # weekly_saturday still says "live": the locked row decides.
    event = update_event(
        weekly_saturday, event_data(weekly_saturday, **changes), actor=None
    )

    assert event.status == Event.CANCELLED
    event.refresh_from_db()
    assert {name: getattr(event, name) for name in changes} == changes
    assert event.status == Event.CANCELLED
    assert not event.dates.filter(cancelled_at=None).exists()
    assert sent == []

    restore_event(event, actor=None)
    [change] = sent
    assert all(row.place_changed_while_off for row in change.dates)


@pytest.mark.parametrize(
    "changes",
    [
        {"start": datetime(2027, 5, 1, 8)},
        {"end": datetime(2027, 5, 1, 14)},
        {"rule": RepeatRule(2, (5,), date(2027, 5, 29))},
        {"rule": None},
        {"timezone": "America/Toronto"},
        {"all_day": True},
    ],
    ids=["start", "end", "rule", "no-rule", "zone", "all-day"],
)
def test_dates_of_a_cancelled_event_cannot(weekly_saturday, sent, changes):
    set_date(weekly_saturday.dates.first(), time(11), time(15))
    cancel_event(weekly_saturday, actor=None)
    sent.clear()
    before = [list(model.objects.values()) for model in (Event, EventDate)]

    data = event_data(weekly_saturday, title="Swap", venue_name="Library", **changes)
    refused("event_cancelled", None, update_event, weekly_saturday, data, actor=None)

    assert [list(model.objects.values()) for model in (Event, EventDate)] == before
    assert sent == []


@pytest.mark.parametrize("whole_event", [True, False])
def test_note_on_a_cancelled_date(weekly_saturday, clock, sent, whole_event):
    row = weekly_saturday.dates.get(local_date=date(2027, 5, 8))
    if whole_event:
        cancel_event(weekly_saturday, actor=None)
    else:
        cancel_date(row, actor=None)
    sent.clear()

    clock.move_to("2027-05-08 18:59:00")  # its last minute
    # A form sends the times too; unchanged, they are not an edit.
    set_date(row, time(9), time(13), note=" Moved to June. ")

    row.refresh_from_db()
    assert row.note == "Moved to June."
    assert row.cancelled_at is not None
    assert sent == []

    clock.move_to("2027-05-08 19:00:00")
    refused("date_over", "note", set_date, row, note="Too late")


@pytest.mark.parametrize("whole_event", [True, False])
def test_times_on_a_cancelled_date_are_refused(weekly_saturday, whole_event):
    row = weekly_saturday.dates.first()
    if whole_event:
        cancel_event(weekly_saturday, actor=None)
    else:
        cancel_date(row, actor=None)
    before = EventDate.objects.filter(pk=row.pk).values().get()

    refused("date_cancelled", "start_time", set_date, row, time(10), note="Hi")
    refused("date_cancelled", "end_time", set_date, row, None, time(14))

    assert EventDate.objects.filter(pk=row.pk).values().get() == before


@pytest.mark.parametrize("cancelled_first", [True, False])
def test_removed_event_is_never_editable(weekly_saturday, cancelled_first):
    if cancelled_first:
        cancel_event(weekly_saturday, actor=None)
    remove_event(weekly_saturday, actor=None)

    # weekly_saturday still says "live": the locked row decides.
    data = event_data(weekly_saturday, title="Swap")
    refused("not_live", None, update_event, weekly_saturday, data, actor=None)
    row = weekly_saturday.dates.first()
    refused("not_live", None, set_date, row, note="Hi")


# --- Replies ----------------------------------------------------------------


def test_reply_can_change_and_clear(single, attendee):
    row = single.dates.get()

    assert set_attendance(row, attendee, "attending").status == "attending"
    assert set_attendance(row, attendee, "not_attending").status == "not_attending"
    assert Attendance.objects.get().status == "not_attending"

    clear_attendance(row, attendee)
    clear_attendance(row, attendee)
    assert not Attendance.objects.exists()


def test_reply_refused_after_date_ends(single, attendee, clock):
    row = single.dates.get()
    clock.move_to("2027-05-01 18:59:00")
    set_attendance(row, attendee, "attending")

    clock.move_to("2027-05-01 19:00:00")
    refused("date_over", None, set_attendance, row, attendee, "not_attending")
    refused("date_over", None, clear_attendance, row, attendee)
    assert Attendance.objects.get().status == "attending"


def test_reply_refused_on_cancelled_date(weekly_saturday, attendee):
    row = weekly_saturday.dates.first()
    set_attendance(row, attendee, "attending")
    cancel_date(row, actor=weekly_saturday.host)

    refused("date_cancelled", None, set_attendance, row, attendee, "attending")
    refused("date_cancelled", None, clear_attendance, row, attendee)
    assert Attendance.objects.count() == 1


@pytest.mark.parametrize("status", ["maybe", "", None])
def test_unknown_reply_is_refused(single, attendee, status):
    refused("invalid", "status", set_attendance, single.dates.get(), attendee, status)


# --- Reports ----------------------------------------------------------------


def test_second_open_report_returns_the_first_unchanged(single, attendee, staff):
    first, created = file_report(
        single, attendee, reason="spam", detail=" Looks fake. "
    )
    assert created
    again, created = file_report(single, attendee, reason="unsafe", detail="Other")

    assert (again, created) == (first, False)
    assert (again.reason, again.detail) == ("spam", "Looks fake.")

    dismiss_report(first, actor=staff)
    second, created = file_report(single, attendee, reason="unsafe", detail="")
    assert created and second != first


def test_report_works_on_a_cancelled_event_but_not_a_removed_one(
    single, attendee, staff
):
    cancel_event(single, actor=staff)
    file_report(single, attendee, reason="spam", detail="")
    remove_event(single, actor=staff)
    refused("not_live", None, file_report, single, attendee, reason="spam", detail="")


@pytest.mark.parametrize(
    "reason, detail, field",
    [
        ("rude", "", "reason"),
        ("", "", "reason"),
        ("spam", "x" * 1001, "detail"),
        ("spam", "a\x00b", "detail"),
    ],
)
def test_bad_report_is_refused(single, attendee, reason, detail, field):
    refused(
        "invalid", field, file_report, single, attendee, reason=reason, detail=detail
    )


def test_dismiss_works_whatever_the_event_status(single, attendee, staff):
    report, _ = file_report(single, attendee, reason="spam", detail="")
    cancel_event(single, actor=staff)
    dismiss_report(report, actor=staff)
    report.refresh_from_db()
    assert (report.status, report.resolved_by) == (EventReport.DISMISSED, staff)
    assert report.resolved_at is not None


def test_dismiss_leaves_a_resolved_report_alone(single, attendee, staff):
    report, _ = file_report(single, attendee, reason="spam", detail="")
    remove_event(single, actor=staff)
    dismiss_report(report, actor=attendee)
    report.refresh_from_db()
    assert (report.status, report.resolved_by) == (EventReport.REMOVED, staff)


# --- Locking and permissions ------------------------------------------------


@pytest.mark.parametrize(
    "write, locks_date",
    [
        (lambda e, r, u: update_event(e, event_data(e, title="New"), actor=u), False),
        (lambda e, r, u: cancel_event(e, actor=u), True),
        (lambda e, r, u: remove_event(e, actor=u), True),
        (
            lambda e, r, u: update_date(
                r, start_time=None, end_time=None, note="Hi", actor=u
            ),
            True,
        ),
        (lambda e, r, u: cancel_date(r, actor=u), True),
        (lambda e, r, u: set_attendance(r, u, "attending"), True),
        (lambda e, r, u: clear_attendance(r, u), True),
        (lambda e, r, u: file_report(e, u, reason="spam", detail=""), False),
    ],
)
def test_every_write_locks_the_event_first(
    weekly_saturday, attendee, write, locks_date
):
    row = weekly_saturday.dates.first()
    with CaptureQueriesContext(connection) as queries:
        write(weekly_saturday, row, attendee)

    selects = [q["sql"] for q in queries if q["sql"].startswith("SELECT")]
    locks = [sql for sql in selects if "FOR UPDATE" in sql]
    assert selects[0] == locks[0]
    assert 'FROM "wagtail_events_event"' in locks[0]
    dates = [sql for sql in locks[1:] if 'FROM "wagtail_events_eventdate"' in sql]
    assert bool(dates) == locks_date


def test_dismiss_locks_the_event_first(single, attendee, staff):
    report, _ = file_report(single, attendee, reason="spam", detail="")
    with CaptureQueriesContext(connection) as queries:
        dismiss_report(report, actor=staff)
    reads = [q["sql"] for q in queries if "wagtail_events" in q["sql"]]
    assert 'FROM "wagtail_events_event"' in reads[0] and "FOR UPDATE" in reads[0]
    assert "wagtail_events_eventreport" in reads[1]


def test_permissions_are_left_to_the_caller(single, attendee):
    """Decision 12: a member who is not the host is not refused here."""
    event = update_event(single, event_data(single, title="Theirs"), actor=attendee)
    assert event.title == "Theirs"


def test_create_reads_the_form_only_when_it_will_create(host):
    key = uuid.uuid4()
    first, _ = create_event(host, form(), client_key=key)

    def unread():
        raise AssertionError("a retry needs no form")

    assert create_event(host, unread, client_key=key) == (first, False)
    assert create_event(host, lambda: form(title="Second"))[0].title == "Second"


def test_a_retry_of_a_removed_event_is_refused(host, staff):
    key = uuid.uuid4()
    event, _ = create_event(host, form(), client_key=key)
    remove_event(event, actor=staff)

    refused("not_live", None, create_event, host, form(), client_key=key)


def test_update_can_build_the_form_from_the_locked_row(host):
    event, _ = create_event(host, form())
    stale = Event.objects.get(pk=event.pk)
    Event.objects.filter(pk=event.pk).update(description="Written meanwhile")

    saved = update_event(
        stale, lambda stored: event_data(stored, title="New title"), actor=host
    )

    assert (saved.title, saved.description) == ("New title", "Written meanwhile")


def test_a_host_cannot_report_their_own_event(single, host):
    refused("own_event", None, file_report, single, host, reason="spam", detail="")
    assert not EventReport.objects.exists()
