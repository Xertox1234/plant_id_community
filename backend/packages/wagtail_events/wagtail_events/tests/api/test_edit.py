from datetime import date

import pytest
from wagtail_events.models import Event, EventDate
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import EventError, update_event
from wagtail_events.tests.api.conftest import (
    CAN_CREATE,
    cancel,
    first_date,
    form,
    invalid_shape,
    refused,
    url,
)
from wagtail_events.tests.factories import make_attendance, make_category, make_event

pytestmark = pytest.mark.usefixtures("clock")

SATURDAYS = RepeatRule(1, (5,), date(2027, 5, 29))
# What the event page shows that the form sends back.
FORM_FIELDS = (
    "title",
    "description",
    "venue_name",
    "address",
    "city",
    "region",
    "country",
    "online_url",
    "external_url",
    "timezone",
    "all_day",
    "start_date",
    "start_time",
    "end_date",
    "end_time",
    "repeat",
)


def edit(client, event, body):
    return client.patch(url("event-detail", event.slug), body, format="json")


def edit_date(client, event, row, body):
    return client.patch(url("event-date", event.slug, row.uuid), body, format="json")


def writes(client, event, row):
    """Every write only the host or staff may make."""
    return [
        edit(client, event, {"title": "Taken over"}),
        edit_date(client, event, row, {"note": "Taken over"}),
        client.post(url("event-date-cancel", event.slug, row.uuid)),
        # Last: nothing above works on a cancelled event.
        client.post(url("event-cancel", event.slug)),
    ]


def state(event):
    return (
        list(Event.objects.filter(pk=event.pk).values()),
        list(EventDate.objects.filter(event=event).order_by("pk").values()),
    )


def test_lapsed_premium_host_can_edit_and_cancel_but_not_create(
    client_for, host, settings
):
    settings.WAGTAILEVENTS_CAN_CREATE = CAN_CREATE
    event = make_event(host, rule=SATURDAYS)
    row = first_date(event)
    client = client_for(host)

    assert edit(client, event, {"title": "New"}).status_code == 200
    assert edit_date(client, event, row, {"note": "Gate B"}).status_code == 200
    assert (
        client.post(url("event-date-cancel", event.slug, row.uuid)).status_code == 200
    )
    assert client.post(url("event-cancel", event.slug)).status_code == 200
    response = client.post(url("event-list"), form(), format="json")
    assert response.status_code == 403


def test_other_member_403(client_for, host, member):
    event = make_event(host, rule=SATURDAYS)
    before = state(event)

    for response in writes(client_for(member), event, first_date(event)):
        assert response.status_code == 403, response.content
        assert response["Cache-Control"] == "private, no-store"
    assert state(event) == before


def test_permission_comes_before_validation(client_for, host, member):
    event = make_event(host)

    assert edit(client_for(member), event, []).status_code == 403


def test_staff_can_edit(client_for, host, staff):
    event = make_event(host, rule=SATURDAYS)

    for response in writes(client_for(staff), event, first_date(event)):
        assert response.status_code == 200, response.content
        assert response["Cache-Control"] == "private, no-store"


def test_staff_without_the_events_permission_403(client_for, host, bare_staff):
    event = make_event(host, rule=SATURDAYS)
    before = state(event)

    for response in writes(client_for(bare_staff), event, first_date(event)):
        assert response.status_code == 403, response.content
    assert state(event) == before


def test_the_permission_alone_is_not_enough(client_for, host, staff):
    """A member who holds it but may not enter the admin."""
    staff.is_staff = False
    staff.save(update_fields=["is_staff"])
    event = make_event(host)

    assert edit(client_for(staff), event, {"title": "New"}).status_code == 403


def test_a_host_who_is_bare_staff_keeps_their_own_event(client_for, bare_staff):
    event = make_event(bare_staff)

    assert edit(client_for(bare_staff), event, {"title": "New"}).status_code == 200


def test_only_staff_edit_an_event_with_no_host(client_for, member, staff):
    event = make_event(None)

    assert edit(client_for(member), event, {"title": "New"}).status_code == 403
    assert edit(client_for(staff), event, {"title": "New"}).status_code == 200


def test_signed_out_401(client_for, host):
    event = make_event(host)
    before = state(event)

    for response in writes(client_for(), event, first_date(event)):
        assert response.status_code == 401
    assert state(event) == before


@pytest.mark.parametrize("who", ["host", "staff", "member"])
def test_removed_event_404(client_for, request, who):
    user = request.getfixturevalue(who)
    event = make_event(request.getfixturevalue("host"), status=Event.REMOVED)
    row = first_date(event)
    client = client_for(user)

    for response in writes(client, event, row):
        assert response.status_code == 404, response.content
    attendance = url("event-date-attendance", event.slug, row.uuid)
    assert client.put(attendance, {"status": "attending"}).status_code == 404
    assert client.delete(attendance).status_code == 404
    report = url("event-report", event.slug)
    assert client.post(report, {"reason": "spam"}).status_code == 404


def test_date_from_another_event_404(client_for, host):
    event = make_event(host, rule=SATURDAYS)
    row = first_date(make_event(host, rule=SATURDAYS))
    client = client_for(host)

    assert edit_date(client, event, row, {"note": "x"}).status_code == 404
    assert (
        client.post(url("event-date-cancel", event.slug, row.uuid)).status_code == 404
    )
    attendance = url("event-date-attendance", event.slug, row.uuid)
    assert client.put(attendance, {"status": "attending"}).status_code == 404
    assert client.delete(attendance).status_code == 404


@pytest.mark.parametrize(
    "fields",
    [
        {},
        {"rule": SATURDAYS},
        {"hours": 16},  # over midnight
        {"all_day": True, "start": "2027-05-01T00:00", "hours": 48},
    ],
)
def test_sending_the_page_back_changes_nothing(client_for, host, sent, fields):
    fields = {"description": "Two\nlines", **fields}
    event = make_event(host, **fields)
    make_attendance(first_date(event), host)
    client = client_for(host)
    page = client.get(url("event-detail", event.slug)).json()
    body = {name: page[name] for name in FORM_FIELDS}
    body["category"] = page["category"]["slug"]
    dates = state(event)[1]

    response = edit(client, event, body)

    assert response.status_code == 200, response.content
    assert response.json() == page
    assert state(event)[1] == dates
    assert sent == []


def test_partial_edit_keeps_unsent_fields_and_the_repeat(client_for, host):
    event = make_event(host, rule=SATURDAYS, address="12 Main St")
    client = client_for(host)
    before = client.get(url("event-detail", event.slug)).json()

    response = edit(client, event, {"title": "Autumn market"})

    assert response.status_code == 200, response.content
    assert response.json() == {**before, "title": "Autumn market"}
    assert EventDate.objects.count() == 5


def test_edit_one_part_of_the_schedule(client_for, host, sent):
    event = make_event(host)

    response = edit(client_for(host), event, {"end_time": "15:00"})

    assert response.status_code == 200, response.content
    assert response.json()["start_time"] == "09:00"
    assert response.json()["end_time"] == "15:00"
    assert response.json()["upcoming_dates"][0]["local_end"] == "2027-05-01T15:00"
    assert len(sent) == 1


def test_repeat_null_stops_the_repeat(client_for, host):
    event = make_event(host, rule=SATURDAYS)

    response = edit(client_for(host), event, {"repeat": None})

    assert response.status_code == 200, response.content
    assert response.json()["repeat"] is None
    assert EventDate.objects.count() == 1


@pytest.mark.parametrize(
    ("repeat", "missing"),
    [
        ({"interval": 2}, ["weekdays"]),
        ({"weekdays": [5]}, ["interval"]),
        ({}, ["interval", "weekdays"]),
    ],
)
def test_part_of_a_repeat_rule_400(client_for, host, repeat, missing):
    event = make_event(host, rule=SATURDAYS)
    client = client_for(host)

    patched = edit(client, event, {"repeat": repeat})
    created = client.post(url("event-list"), form(repeat=repeat), format="json")

    expected = {"repeat": {name: ["This field is required."] for name in missing}}
    for response in (patched, created):
        assert response.status_code == 400, response.content
        assert response.json()["errors"] == expected


def test_a_repeat_rule_without_an_end_400(client_for, host):
    event = make_event(host, rule=SATURDAYS)

    response = edit(
        client_for(host), event, {"repeat": {"interval": 1, "weekdays": [5]}}
    )

    refused(response, 400, "repeat_end_missing", "repeat.until")


@pytest.mark.parametrize(
    ("times", "field"),
    [
        ({}, "start_time"),
        ({"start_time": "09:00"}, "end_time"),
        ({"end_time": "13:00"}, "start_time"),
    ],
)
def test_turning_all_day_off_needs_both_times(client_for, host, times, field):
    event = make_event(host, all_day=True, start="2027-05-01T00:00", hours=24)

    response = edit(client_for(host), event, {"all_day": False, **times})

    refused(response, 400, "required", field)


def test_turning_all_day_on(client_for, host):
    event = make_event(host)

    response = edit(client_for(host), event, {"all_day": True})

    assert response.status_code == 200, response.content
    event.refresh_from_db()
    assert (event.first_start, event.first_end) == (
        "2027-05-01T00:00",
        "2027-05-02T00:00",
    )


def test_unknown_fields_are_ignored(client_for, host):
    event = make_event(host)

    response = edit(client_for(host), event, {"status": "removed", "host": 999})

    assert response.status_code == 200
    event.refresh_from_db()
    assert (event.status, event.host) == (Event.LIVE, host)


def test_category_is_written_as_its_slug(client_for, host):
    event = make_event(host)
    make_category(slug="swap")

    response = edit(client_for(host), event, {"category": "swap"})

    assert response.json()["category"]["slug"] == "swap"


def test_edit_cancelled_event(client_for, host):
    event = make_event(host, status=Event.CANCELLED)

    response = edit(client_for(host), event, {"title": "New"})

    assert response.status_code == 200, response.content
    assert (response.json()["title"], response.json()["status"]) == ("New", "cancelled")


def test_cancel_returns_the_page_and_twice_is_409(client_for, host):
    event = make_event(host)
    client = client_for(host)

    response = client.post(url("event-cancel", event.slug))

    assert response.status_code == 200, response.content
    assert response.json() == client.get(url("event-detail", event.slug)).json()
    assert response.json()["status"] == "cancelled"
    assert response.json()["can_edit"] is False
    refused(client.post(url("event-cancel", event.slug)), 409, "not_live")


def test_a_moved_series_is_ended_and_then_keeps_its_times(client_for, host, clock):
    event = make_event(host, rule=SATURDAYS)
    client = client_for(host)
    clock.move_to("2027-05-03")
    moved = {"start_time": "10:00", "end_time": "14:00"}
    assert edit(client, event, moved).status_code == 200
    clock.move_to("2027-05-10")

    response = edit(client, event, {"repeat": None})

    assert response.status_code == 200, response.content
    body = response.json()
    assert (body["repeat"], body["upcoming_dates"]) == (None, [])
    starts = [row["local_start"] for row in body["past_dates"]]
    assert starts == ["2027-05-08T10:00", "2027-05-01T09:00"]


def test_an_ended_series_published_late_takes_text_but_no_times(
    client_for, host, clock
):
    client = client_for(host)
    repeat = {"interval": 1, "weekdays": [5], "until": "2027-05-29"}
    body = form(start_date="2027-02-06", end_date="2027-02-06", repeat=repeat)
    slug = client.post(url("event-list"), body, format="json").json()["slug"]
    event = Event.objects.get(slug=slug)
    clock.move_to("2027-04-24 16:00:00")
    both = edit(client, event, {"repeat": None, "end_time": "14:00"})
    refused(both, 409, "already_started", both.json()["field"])
    assert edit(client, event, {"repeat": None}).status_code == 200

    refused(edit(client, event, {"end_time": "14:00"}), 409, "event_over")

    for text in (
        {"title": "Thanks"},
        {"venue_name": "Old hall"},
        {"description": "It was fun."},
    ):
        response = edit(client, event, text)
        assert response.status_code == 200, response.content
        assert response.json().items() >= text.items()


def test_cancelling_an_event_that_is_over_409(client_for, host, clock):
    event = make_event(host, rule=SATURDAYS)
    client = client_for(host)
    path = url("event-cancel", event.slug)

    clock.move_to("2027-05-29 19:00:00")
    refused(client.post(path), 409, "event_over")

    clock.move_to("2027-05-29 18:59:00")  # one date is not over yet
    assert client.post(path).status_code == 200


def test_cancel_one_date(client_for, host):
    event = make_event(host, rule=SATURDAYS)
    row = first_date(event)
    client = client_for(host)
    path = url("event-date-cancel", event.slug, row.uuid)

    response = client.post(path)

    assert response.status_code == 200, response.content
    assert response.json() == client.get(url("event-detail", event.slug)).json()
    assert response.json()["upcoming_dates"][0]["cancelled"] is True
    assert response.json()["status"] == "live"
    refused(client.post(path), 409, "date_cancelled")


def test_edit_one_date(client_for, host, sent):
    event = make_event(host, rule=SATURDAYS)
    row = first_date(event)
    client = client_for(host)

    response = edit_date(client, event, row, {"start_time": "10:00", "note": "Gate B"})

    assert response.status_code == 200, response.content
    page = client.get(url("event-detail", event.slug)).json()
    assert response.json() == page["upcoming_dates"][0]
    assert response.json()["local_start"] == "2027-05-01T10:00"
    assert response.json()["local_end"] == "2027-05-01T13:00"
    assert response.json()["note"] == "Gate B"
    assert len(sent) == 1

    cleared = edit_date(client, event, row, {"note": ""})
    assert cleared.json()["note"] == ""
    assert cleared.json()["local_start"] == "2027-05-01T10:00"


def test_cancelled_date_takes_a_note_but_no_times(client_for, host):
    event = make_event(host, rule=SATURDAYS)
    row = first_date(event)
    cancel(row)

    client = client_for(host)

    assert edit_date(client, event, row, {"note": "x"}).json()["note"] == "x"
    response = edit_date(client, event, row, {"start_time": "10:00"})
    refused(response, 409, "date_cancelled", "start_time")


@pytest.mark.parametrize(
    ("now", "body", "code", "field"),
    [
        ("2027-05-01 16:00", {"start_time": "10:00"}, "already_started", "start_time"),
        ("2027-05-01 16:00", {"end_time": "14:00"}, "already_started", "end_time"),
        ("2027-05-02 16:00", {"note": "x"}, "date_over", "note"),
    ],
)
def test_date_that_has_started(client_for, host, clock, now, body, code, field):
    event = make_event(host, rule=SATURDAYS)
    clock.move_to(now)

    response = edit_date(client_for(host), event, first_date(event), body)

    refused(response, 409, code, field)


def test_date_of_a_single_event_takes_its_times_from_the_event(client_for, host):
    event = make_event(host)

    response = edit_date(
        client_for(host), event, first_date(event), {"start_time": "10:00"}
    )

    refused(response, 409, "edit_event_instead", "start_time")


def test_event_over_409(client_for, host, clock):
    event = make_event(host)
    clock.move_to("2027-06-01")

    response = edit(client_for(host), event, {"start_date": "2027-07-01"})

    refused(response, 409, "event_over")


def test_note_too_long_400(client_for, host):
    event = make_event(host)

    response = edit_date(
        client_for(host), event, first_date(event), {"note": "x" * 141}
    )

    refused(response, 400, "invalid", "note")


def test_date_deleted_while_it_is_being_edited_404(client_for, host, monkeypatch):
    event = make_event(host, rule=SATURDAYS)

    def gone(event_date, **kwargs):
        raise EventDate.DoesNotExist

    monkeypatch.setattr("wagtail_events.api.views.cancel_date", gone)
    path = url("event-date-cancel", event.slug, first_date(event).uuid)

    assert client_for(host).post(path).status_code == 404


def test_a_code_with_no_message_is_still_a_400(client_for, host, monkeypatch):
    event = make_event(host)

    def refuse(event, **kwargs):
        raise EventError("brand_new")

    monkeypatch.setattr("wagtail_events.api.views.cancel_event", refuse)

    response = client_for(host).post(url("event-cancel", event.slug))

    refused(response, 400, "brand_new")


def test_bad_date_uuid_404(client_for, host):
    event = make_event(host)

    response = client_for(host).post(f"/events/{event.slug}/dates/not-a-uuid/cancel/")

    assert response.status_code == 404


def test_edit_invalid_time_400(client_for, host):
    event = make_event(host)

    invalid_shape(edit(client_for(host), event, {"start_time": "25:00"}), "start_time")


ALL_DAY_SERIES = {"all_day": True, "start": "2027-05-01T00:00", "hours": 24}


@pytest.mark.parametrize("name", ["start_time", "end_time"])
def test_a_date_of_an_all_day_event_takes_no_times(client_for, host, sent, name):
    event = make_event(host, rule=SATURDAYS, **ALL_DAY_SERIES)
    row = first_date(event)
    client = client_for(host)
    before = state(event)

    response = edit_date(client, event, row, {name: "12:00"})

    refused(response, 409, "all_day_event", name)
    assert state(event) == before
    assert sent == []
    assert edit_date(client, event, row, {"note": "Gate B"}).status_code == 200


def test_turning_all_day_on_drops_a_dates_own_times(client_for, host):
    event = make_event(host, rule=SATURDAYS)
    client = client_for(host)
    edit_date(client, event, first_date(event), {"start_time": "11:00"})

    response = edit(client, event, {"all_day": True})

    assert response.status_code == 200, response.content
    first = response.json()["upcoming_dates"][0]
    assert (first["local_start"], first["local_end"]) == (
        "2027-05-01T00:00",
        "2027-05-02T00:00",
    )
    assert not first_date(event).time_overridden


@pytest.mark.parametrize("name", ["start_time", "end_time"])
def test_one_time_that_crosses_midnight_400(client_for, host, name):
    event = make_event(host, rule=SATURDAYS)
    value = {"start_time": "14:00", "end_time": "08:00"}[name]

    response = edit_date(client_for(host), event, first_date(event), {name: value})

    refused(response, 400, "end_before_start", name)


# 2027-05-01 09:00 to 13:00 in Edmonton; 16:00 UTC is 10:00 there.
@pytest.mark.parametrize(
    ("now", "body", "code", "field"),
    [
        ("2027-05-01 16:00", {"start_time": "11:00"}, "already_started", "start_time"),
        ("2027-05-01 16:00", {"start_date": "2027-05-02",
         "end_date": "2027-05-02"}, "already_started", "start_date"),
        ("2027-05-01 16:00", {"all_day": True}, "already_started", "all_day"),
        ("2027-04-20 12:00", {"start_time": "14:00"}, "end_before_start",
         "start_time"),
        ("2027-04-20 12:00", {"end_time": "08:00"}, "end_before_start", "end_time"),
        ("2027-04-20 12:00", {"start_date": "2027-05-02"}, "end_before_start",
         "start_date"),
        ("2027-04-20 12:00", {"end_date": "2027-04-30"}, "end_before_start",
         "end_date"),
        ("2027-04-20 12:00", {"start_date": "2027-01-01"}, "too_long",
         "start_date"),
    ],
)  # fmt: skip
def test_an_edit_names_the_input_that_is_wrong(
    client_for, host, clock, now, body, code, field
):
    event = make_event(host)
    clock.move_to(now)

    response = edit(client_for(host), event, body)

    status = 409 if code == "already_started" else 400
    refused(response, status, code, field)


def test_the_edit_keeps_what_was_saved_after_the_view_read_the_event(
    client_for, host, monkeypatch
):
    event = make_event(host)

    def meanwhile(stale, data, *, actor):
        Event.objects.filter(pk=stale.pk).update(description="Written meanwhile")
        return update_event(stale, data, actor=actor)

    monkeypatch.setattr("wagtail_events.api.views.update_event", meanwhile)

    response = edit(client_for(host), event, {"title": "New title"})

    assert response.status_code == 200, response.content
    event.refresh_from_db()
    assert (event.title, event.description) == ("New title", "Written meanwhile")


def test_a_title_edit_after_a_former_series_went_all_day(client_for, host, clock):
    event = make_event(host, rule=SATURDAYS)
    later = event.dates.get(local_date=date(2027, 5, 15))
    client = client_for(host)
    edit_date(client, event, later, {"start_time": "17:00", "end_time": "19:00"})
    client.post(url("event-date-cancel", event.slug, later.uuid))
    assert edit(client, event, {"repeat": None}).status_code == 200
    assert edit(client, event, {"all_day": True}).status_code == 200
    later.refresh_from_db()
    assert not later.time_overridden
    clock.move_to("2027-05-05")

    response = edit(client, event, {"title": "Past market"})

    assert response.status_code == 200, response.content


# 06:00 on 1 May in Edmonton, where 09:00 to 13:00 is still to come. In Tokyo
# that morning is over.
@pytest.mark.parametrize(
    "fields",
    [{}, {"rule": RepeatRule(1, (5,), date(2027, 5, 1))}],
    ids=["single", "series"],
)
def test_a_zone_change_that_puts_the_event_in_the_past(client_for, host, clock, fields):
    event = make_event(host, **fields)
    clock.move_to("2027-05-01 12:00")

    response = edit(client_for(host), event, {"timezone": "Asia/Tokyo"})

    refused(response, 400, "in_past", "timezone")


def test_a_repeat_on_an_event_too_long_to_repeat(client_for, host):
    event = make_event(host, hours=48)
    rule = {"interval": 1, "weekdays": [5], "until": "2027-05-29"}

    response = edit(client_for(host), event, {"repeat": rule})

    refused(response, 400, "too_long", "end_date")


BAD_ZONES = ["Mars/Base", "", "../etc/passwd"]


@pytest.mark.parametrize("zone", BAD_ZONES)
def test_a_bad_zone_and_a_bad_end(client_for, host, zone):
    event = make_event(host)
    client = client_for(host)
    bad = {"timezone": zone, "end_time": "08:00"}

    patched = edit(client, event, bad)
    created = client.post(url("event-list"), form(**bad), format="json")

    refused(patched, 400, "end_before_start", "end_time")
    refused(created, 400, "end_before_start", "end_time")
