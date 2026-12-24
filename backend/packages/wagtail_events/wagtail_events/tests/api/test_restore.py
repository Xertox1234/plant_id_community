"""Putting a cancelled event or date back on through the API, and what the
event page tells its host about it."""

from datetime import date

import pytest
from django.contrib.auth import get_user_model
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    remove_event,
    update_event,
)
from wagtail_events.tests.api import hooks
from wagtail_events.tests.api.conftest import first_date, refused, url
from wagtail_events.tests.factories import event_data, make_attendance, make_event

pytestmark = pytest.mark.usefixtures("clock")


def page(client, event):
    response = client.get(url("event-detail", event.slug))
    assert response.status_code == 200, response.content
    return response.json()


def restore(client, event, row=None):
    if row is None:
        return client.post(url("event-restore", event.slug))
    return client.post(url("event-date-restore", event.slug, row.uuid))


def restorable(body):
    """The days the page offers to put back on."""
    rows = [*body["upcoming_dates"], *body["past_dates"], body["next_date"]]
    return [row["local_date"] for row in rows if row and row["can_restore"]]


def make_user(username):
    return get_user_model().objects.create_user(username=username)


# --- The two routes ----------------------------------------------------------


def test_host_cancels_an_event_and_puts_it_back_on(client_for, host, weekly_saturday):
    client = client_for(host)
    off = client.post(url("event-cancel", weekly_saturday.slug)).json()
    assert (off["status"], off["can_edit"], off["can_restore"]) == (
        "cancelled",
        True,
        True,
    )
    assert off["next_date"] is None

    response = restore(client, weekly_saturday)

    assert response.status_code == 200, response.content
    body = response.json()
    assert body == page(client, weekly_saturday)
    assert (body["status"], body["can_restore"]) == ("live", False)
    assert [row["cancelled"] for row in body["upcoming_dates"]] == [False] * 5
    refused(restore(client, weekly_saturday), 409, "not_cancelled")


def test_host_cancels_a_date_and_puts_it_back_on(client_for, host, weekly_saturday):
    client = client_for(host)
    row = first_date(weekly_saturday)
    off = client.post(url("event-date-cancel", weekly_saturday.slug, row.uuid)).json()
    assert restorable(off) == ["2027-05-01"]

    response = restore(client, weekly_saturday, row)

    assert response.status_code == 200, response.content
    body = response.json()
    assert body == page(client, weekly_saturday)
    assert body["next_date"]["uuid"] == str(row.uuid)
    assert restorable(body) == []
    refused(restore(client, weekly_saturday, row), 409, "not_cancelled")


def test_staff_may_restore_and_others_may_not(
    client_for, host, staff, bare_staff, member, weekly_saturday
):
    row = first_date(weekly_saturday)
    cancel_date(row, actor=host)
    for target in (row, None):
        if target is None:
            cancel_event(weekly_saturday, actor=host)
        assert restore(client_for(), weekly_saturday, target).status_code == 401
        for user in (member, bare_staff):
            response = restore(client_for(user), weekly_saturday, target)
            assert response.status_code == 403
        response = restore(client_for(staff), weekly_saturday, target)
        assert response.status_code == 200, response.content


def test_removed_event_404(client_for, host, staff, member, weekly_saturday):
    row = first_date(weekly_saturday)
    remove_event(weekly_saturday, actor=staff)

    for user in (host, staff, member):
        for target in (row, None):
            response = restore(client_for(user), weekly_saturday, target)
            assert response.status_code == 404


def test_date_of_another_event_404(client_for, host, weekly_saturday):
    other = first_date(make_event(host))

    assert restore(client_for(host), weekly_saturday, other).status_code == 404


def test_date_of_a_cancelled_event_409(client_for, host, weekly_saturday):
    cancel_event(weekly_saturday, actor=host)

    response = restore(client_for(host), weekly_saturday, first_date(weekly_saturday))

    refused(response, 409, "event_cancelled")


def drop_the_first_saturday(event, attendee):
    """The host cancels 1 May, then starts the series a week later."""
    row = first_date(event)
    make_attendance(row, attendee)
    cancel_date(row, actor=None)
    later = event_data(event)
    data = event_data(
        event,
        start=later.start.replace(day=8),
        end=later.end.replace(day=8),
    )
    update_event(event, data, actor=None)
    return row


def test_day_no_longer_in_the_schedule(client_for, host, member, weekly_saturday):
    row = drop_the_first_saturday(weekly_saturday, member)
    client = client_for(host)

    body = page(client, weekly_saturday)

    assert body["upcoming_dates"][0]["uuid"] == str(row.uuid)
    assert body["upcoming_dates"][0]["cancelled"] is True
    assert restorable(body) == []
    refused(restore(client, weekly_saturday, row), 409, "not_in_schedule")


def test_event_over_409(client_for, host, weekly_saturday, clock):
    cancel_event(weekly_saturday, actor=host)
    clock.move_to("2027-06-10")
    client = client_for(host)

    assert page(client, weekly_saturday)["can_restore"] is False
    refused(restore(client, weekly_saturday), 409, "event_over")


def test_event_whose_dates_were_cancelled_one_by_one(client_for, host, weekly_saturday):
    client = client_for(host)
    rows = list(weekly_saturday.dates.order_by("starts_at"))
    for row in rows:
        cancel_date(row, actor=host)
    days = [str(row.local_date) for row in rows]

    body = page(client, weekly_saturday)
    assert (body["status"], body["can_restore"]) == ("live", False)
    assert restorable(body) == days

    off = client.post(url("event-cancel", weekly_saturday.slug)).json()
    assert (off["status"], off["can_restore"]) == ("cancelled", True)
    assert restorable(off) == []

    response = restore(client, weekly_saturday)

    assert response.status_code == 200, response.content
    body = response.json()
    assert (body["status"], body["can_restore"]) == ("live", False)
    assert [row["cancelled"] for row in body["upcoming_dates"]] == [True] * 5
    assert restorable(body) == days


# --- What the page offers -----------------------------------------------------


def test_only_who_may_manage_is_offered_a_restore(
    client_for, host, staff, bare_staff, member, weekly_saturday
):
    viewers = {host: True, staff: True, bare_staff: False, member: False, None: False}
    cancel_date(first_date(weekly_saturday), actor=host)
    for user, may in viewers.items():
        body = page(client_for(user), weekly_saturday)
        assert restorable(body) == (["2027-05-01"] if may else [])
        assert body["can_restore"] is False  # The event itself is on.

    cancel_event(weekly_saturday, actor=host)
    for user, may in viewers.items():
        body = page(client_for(user), weekly_saturday)
        assert body["can_restore"] is may
        # The event has to come back on first.
        assert restorable(body) == []


def test_a_cancelled_date_that_has_ended_is_not_offered(
    client_for, host, weekly_saturday, clock
):
    cancel_date(first_date(weekly_saturday), actor=host)
    clock.move_to("2027-05-03")

    body = page(client_for(host), weekly_saturday)

    assert [row["cancelled"] for row in body["past_dates"]] == [True]
    assert restorable(body) == []


def listed(client, event, **params):
    """Every date of the event, from the list."""
    address, params = url("event-list"), {"event": event.slug, **params}
    rows = []
    while address:
        body = client.get(address, params).json()
        rows += body["results"]
        address, params = body["next"], None
    return rows


def test_the_list_of_one_events_dates_says_which_can_come_back(
    client_for, host, member, clock
):
    """The page shows the first 60; the rest are only in the list."""
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    event = make_event(host, rule=everyday)
    rows = list(event.dates.order_by("starts_at"))
    for row in (rows[0], rows[3], rows[80]):
        cancel_date(row, actor=host)
    clock.move_to("2027-05-02T12:00")  # The first is over.
    client = client_for(host)

    dates = listed(client, event)
    offered = [row["uuid"] for row in dates if row["can_restore"]]
    assert offered == [str(rows[3].uuid), str(rows[80].uuid)]
    assert restorable(page(client, event)) == [str(rows[3].local_date)]
    past = listed(client, event, when="past")
    assert [row["can_restore"] for row in past] == [False]
    for viewer in (client_for(member), client_for()):
        assert [row["can_restore"] for row in listed(viewer, event)] == [False] * 92

    assert restore(client, event, rows[80]).status_code == 200
    cancel_event(event, actor=host)
    assert not any(row["can_restore"] for row in listed(client, event))


def test_the_list_does_not_offer_a_day_that_left_the_schedule(
    client_for, host, member, weekly_saturday
):
    row = drop_the_first_saturday(weekly_saturday, member)

    dates = listed(client_for(host), weekly_saturday)

    shown = {r["uuid"]: r["can_restore"] for r in dates}
    assert shown[str(row.uuid)] is False


@pytest.mark.parametrize("count", [2, 15])
def test_the_one_event_lists_query_count_does_not_grow(
    client_for, host, count, django_assert_num_queries
):
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 5, count))
    event = make_event(host, rule=everyday)
    for row in event.dates.all():
        cancel_date(row, actor=host)
    client = client_for(host)

    with django_assert_num_queries(1):
        dates = client.get(url("event-list"), {"event": event.slug}).json()["results"]

    assert [row["can_restore"] for row in dates] == [True] * count


def test_the_lists_dates_do_not_say(client_for, host, weekly_saturday):
    rows = client_for(host).get(url("event-list")).json()["results"]

    assert rows
    assert all("can_restore" not in row for row in rows)


def test_a_changed_note_answers_with_the_date_as_the_page_shows_it(
    client_for, host, weekly_saturday, clock
):
    row = first_date(weekly_saturday)
    cancel_date(row, actor=host)
    client = client_for(host)
    address = url("event-date", weekly_saturday.slug, row.uuid)

    changed = client.patch(address, {"note": "Snow"}, format="json").json()

    assert changed["can_restore"] is True
    assert changed == page(client, weekly_saturday)["upcoming_dates"][0]

    clock.move_to("2027-05-03")  # Over: nothing to change, nor to put back on.
    same = client.patch(address, {"note": "Snow"}, format="json").json()
    assert same == page(client, weekly_saturday)["past_dates"][0]
    assert same["can_restore"] is False


# --- What a cancellation would reach -------------------------------------------


def scope(client, event):
    return page(client, event)["cancel_scope"]


def test_scope_counts_each_member_once_and_only_dates_still_on(
    client_for, host, member, weekly_saturday, clock, settings
):
    settings.WAGTAILEVENTS_HIDDEN_USER_IDS = (
        "wagtail_events.tests.api.hooks.hidden_user_ids"
    )
    rows = list(weekly_saturday.dates.order_by("starts_at"))
    hidden = make_user("hidden")
    for row in rows[1:4]:
        make_attendance(row, member)
    make_attendance(rows[2], hidden)
    make_attendance(rows[2], host)
    make_attendance(rows[2], make_user("decliner"), status="not_attending")
    make_attendance(rows[0], make_user("was-there"))
    make_attendance(rows[4], make_user("off"))
    cancel_date(rows[4], actor=host)
    clock.move_to("2027-05-03")  # The first is over, the last is cancelled.

    hooks.HIDDEN.add(hidden.pk)
    try:
        assert scope(client_for(host), weekly_saturday) == {"dates": 3, "people": 2}
    finally:
        hooks.HIDDEN.clear()


def test_scope_counts_dates_past_the_first_60(client_for, host):
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    event = make_event(host, rule=everyday)
    make_attendance(event.dates.order_by("starts_at").last(), make_user("late"))

    assert scope(client_for(host), event) == {"dates": 93, "people": 1}


def test_scope_of_an_event_with_no_host(client_for, member, staff):
    event = make_event(None)
    make_attendance(first_date(event), member)

    assert scope(client_for(staff), event) == {"dates": 1, "people": 1}


def test_scope_is_for_managers_of_a_live_event_with_a_date_on(
    client_for, host, staff, member, weekly_saturday
):
    off = make_event(host, status=Event.CANCELLED)
    everyone_off = make_event(host)
    everyone_off.dates.update(cancelled_at="2027-04-20T00:00Z")
    over = make_event(host, start="2027-04-10T09:00")

    assert scope(client_for(staff), weekly_saturday) == {"dates": 5, "people": 0}
    assert scope(client_for(), weekly_saturday) is None
    assert scope(client_for(member), weekly_saturday) is None
    assert scope(client_for(host), off) is None
    assert scope(client_for(host), everyone_off) is None
    assert scope(client_for(host), over) is None
    cancel_event(weekly_saturday, actor=host)
    assert scope(client_for(host), weekly_saturday) is None


@pytest.mark.parametrize("until", [date(2027, 5, 8), date(2027, 6, 26)])
def test_query_count_does_not_grow_with_the_dates(
    client_for, host, member, until, django_assert_num_queries
):
    event = make_event(host, rule=RepeatRule(1, (5,), until))
    rows = list(event.dates.order_by("starts_at"))
    for row in rows:
        make_attendance(row, member)
    for row in rows[1:]:
        cancel_date(row, actor=host)
    client = client_for(host)

    # 1: the event, 2: the viewer's report, 3: upcoming dates, 4: past dates,
    # 5: next date, 6 and 7: the dates and people a cancellation would reach
    with django_assert_num_queries(7):
        body = page(client, event)

    assert len(restorable(body)) == len(rows) - 1


def test_the_schedule_is_worked_out_once_and_only_when_needed(
    client_for, host, member, weekly_saturday, monkeypatch
):
    from wagtail_events.api import views

    calls = []
    original = views.scheduled_times

    def counted(event):
        calls.append(event)
        return original(event)

    monkeypatch.setattr(views, "scheduled_times", counted)

    page(client_for(host), weekly_saturday)
    assert calls == []
    for row in weekly_saturday.dates.order_by("starts_at")[:3]:
        cancel_date(row, actor=host)
    page(client_for(member), weekly_saturday)
    assert calls == []
    page(client_for(host), weekly_saturday)
    assert len(calls) == 1


# --- Editing what is cancelled --------------------------------------------------


def test_a_cancelled_event_takes_details_but_no_dates(
    client_for, host, weekly_saturday
):
    cancel_event(weekly_saturday, actor=host)
    client = client_for(host)
    address = url("event-detail", weekly_saturday.slug)

    edited = client.patch(address, {"address": "New hall"}, format="json")
    moved = client.patch(address, {"start_time": "10:00"}, format="json")

    assert edited.status_code == 200, edited.content
    assert edited.json()["address"] == "New hall"
    refused(moved, 409, "event_cancelled")
    weekly_saturday.refresh_from_db()
    assert weekly_saturday.status == Event.CANCELLED
    assert weekly_saturday.first_start == "2027-05-01T09:00"
