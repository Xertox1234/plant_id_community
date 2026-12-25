import json
import uuid
from datetime import date

import pytest
from django.contrib.auth import get_user_model
from wagtail_events.models import Event, EventReport
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import set_attendance
from wagtail_events.tests.api import hooks
from wagtail_events.tests.api.conftest import cancel, first_date, url, with_cover
from wagtail_events.tests.factories import make_attendance, make_event

pytestmark = pytest.mark.usefixtures("clock")

SATURDAYS = RepeatRule(1, (5,), date(2027, 5, 29))


def get(client, event):
    response = client.get(url("event-detail", event.slug))
    assert response.status_code == 200, response.content
    return response.json()


def attendees(client, event, row):
    return client.get(url("event-date-attendees", event.slug, row.uuid))


def make_user(username, **fields):
    return get_user_model().objects.create_user(username=username, **fields)


def days(rows):
    return [row["local_date"] for row in rows]


def test_detail_shape(client_for, host, member):
    event = make_event(
        host,
        rule=SATURDAYS,
        address="12 Main St",
        description="Bring a bag.\nCash only.",
        external_url="https://example.com/market",
    )
    row = first_date(event)
    make_attendance(row, member)

    body = get(client_for(member), event)

    assert set(body) == {
        "slug", "title", "cover_url", "category", "venue_name", "city", "region",
        "country", "is_online", "timezone", "all_day", "status", "repeat_text",
        "host", "address", "description", "online_url", "external_url", "repeat",
        "can_edit", "has_reported", "next_date", "upcoming_dates", "past_dates",
        "upcoming_dates_count", "can_restore", "cancel_scope", "discussion",
        "start_date", "start_time", "end_date", "end_time",
    }  # fmt: skip
    assert body["address"] == "12 Main St"
    assert body["description"] == "Bring a bag.\nCash only."
    assert body["online_url"] == ""
    assert body["external_url"] == "https://example.com/market"
    assert body["repeat"] == {"interval": 1, "weekdays": [5], "until": "2027-05-29"}
    assert body["next_date"] == body["upcoming_dates"][0]
    assert body["past_dates"] == []
    assert body["upcoming_dates_count"] == 5
    assert body["upcoming_dates"][0] == {
        "uuid": str(row.uuid),
        "starts_at": "2027-05-01T15:00:00Z",
        "ends_at": "2027-05-01T19:00:00Z",
        "local_start": "2027-05-01T09:00",
        "local_end": "2027-05-01T13:00",
        "local_date": "2027-05-01",
        "cancelled": False,
        "note": "",
        "attending_count": 1,
        "my_reply": "attending",
        "can_restore": False,
    }


def test_single_event_does_not_repeat(client_for, host):
    assert get(client_for(), make_event(host))["repeat"] is None


def test_upcoming_dates_are_60_and_past_dates_the_last_10(client_for, host):
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    event = make_event(host, start="2027-04-01T09:00", rule=everyday)

    body = get(client_for(), event)

    assert len(body["upcoming_dates"]) == 60
    assert body["upcoming_dates_count"] == 104  # 20 April to 1 August
    assert body["upcoming_dates"][0]["local_date"] == "2027-04-20"
    assert len(body["past_dates"]) == 10
    assert days(body["past_dates"])[0] == "2027-04-19"
    assert days(body["past_dates"])[-1] == "2027-04-10"


def test_next_date_skips_cancelled_dates_even_past_the_first_60(client_for, host):
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    event = make_event(host, rule=everyday)
    for row in event.dates.order_by("starts_at")[:60]:
        cancel(row)

    body = get(client_for(), event)

    assert all(row["cancelled"] for row in body["upcoming_dates"])
    assert body["next_date"]["local_date"] == "2027-06-30"


def test_next_date_is_null_when_nothing_is_left(client_for, host):
    event = make_event(host, start="2027-04-10T09:00")

    assert get(client_for(), event)["next_date"] is None


def test_date_in_progress_is_the_next_date(client_for, host):
    event = make_event(host, start="2027-04-19T09:00", hours=72)

    assert get(client_for(), event)["next_date"]["local_date"] == "2027-04-19"


def test_cancelled_event_keeps_its_page(client_for, host):
    event = make_event(host, status=Event.CANCELLED)
    cancel(first_date(event))

    body = get(client_for(), event)

    assert body["status"] == "cancelled"
    assert body["next_date"] is None
    assert [row["cancelled"] for row in body["upcoming_dates"]] == [True]


def test_removed_event_is_404_for_host_and_public(client_for, host, staff, member):
    event = make_event(host, status=Event.REMOVED)
    row = first_date(event)
    make_attendance(row, member)

    for user in (None, host, staff, member):
        client = client_for(user)
        assert client.get(url("event-detail", event.slug)).status_code == 404
        if user is not None:
            assert attendees(client, event, row).status_code == 404


def test_unknown_and_malformed_addresses_are_404(client_for, host, member):
    event = make_event(host)
    other = make_event(host)
    client = client_for(member)

    missing = client.get(url("event-detail", "no-such-event"))
    assert missing.status_code == 404
    assert missing["Cache-Control"] == "private, no-store"
    assert attendees(client, event, first_date(other)).status_code == 404
    path = f"/events/{event.slug}/dates/not-a-uuid/attendees/"
    assert client.get(path).status_code == 404


def test_can_edit(client_for, host, staff, bare_staff, member):
    event = make_event(host)
    cancelled = make_event(host, status=Event.CANCELLED)

    def can_edit(user, of):
        return get(client_for(user), of)["can_edit"]

    assert can_edit(host, event) is True
    assert can_edit(staff, event) is True
    assert can_edit(bare_staff, event) is False
    assert can_edit(member, event) is False
    assert can_edit(None, event) is False
    # Its details; its dates only once it is back on.
    assert can_edit(host, cancelled) is True
    assert can_edit(staff, cancelled) is True
    assert can_edit(member, cancelled) is False


def test_has_reported_means_an_open_report_of_your_own(client_for, host, member):
    event = make_event(host)
    report = EventReport.objects.create(
        event=event, reporter=member, reason="spam", detail="secret-report-text"
    )

    assert get(client_for(member), event)["has_reported"] is True
    for user in (None, host):
        body = get(client_for(user), event)
        assert body["has_reported"] is False
        assert "secret-report-text" not in json.dumps(body)

    report.status = EventReport.DISMISSED
    report.save()
    assert get(client_for(member), event)["has_reported"] is False


def test_not_attending_never_shown_to_others(client_for, host, member):
    event = make_event(host)
    row = first_date(event)
    decliner = make_user("decliner")
    make_attendance(row, decliner, status="not_attending")

    for user in (host, member, None):
        client = client_for(user)
        bodies = [
            get(client, event),
            client.get(url("event-list")).json(),
            client.get(url("event-options")).json(),
        ]
        if user is not None:
            bodies.append(attendees(client, event, row).json())
        for body in bodies:
            text = json.dumps(body)
            assert "not_attending" not in text
            assert "decliner" not in text

    assert get(client_for(decliner), event)["next_date"]["my_reply"] == (
        "not_attending"
    )


def test_deleted_host_shows_deleted_card(client_for, host):
    event = make_event(host)
    host.delete()
    deleted = {"username": "", "display_name": "Deleted member", "avatar_url": None}

    assert get(client_for(), event)["host"] == deleted
    cards = client_for().get(url("event-list")).json()["results"]
    assert [card["event"]["host"] for card in cards] == [deleted]


def test_the_member_card_hook_gets_none_for_a_deleted_host(client_for, db, settings):
    settings.WAGTAILEVENTS_MEMBER_CARD = "wagtail_events.tests.api.hooks.member_card"
    hooks.CARD_CALLS.clear()
    event = make_event(None)

    assert get(client_for(), event)["host"] == {"handle": None}
    assert hooks.CARD_CALLS == [None]


def test_default_card_never_shows_a_full_name_or_email(client_for, db):
    host = make_user(
        "handle", first_name="Real", last_name="Name", email="real@example.com"
    )

    card = get(client_for(), make_event(host))["host"]

    assert card == {"username": "handle", "display_name": "handle", "avatar_url": None}


def test_hidden_users_event_page_still_opens(client_for, host, member, settings):
    settings.WAGTAILEVENTS_HIDDEN_USER_IDS = (
        "wagtail_events.tests.api.hooks.hidden_user_ids"
    )
    event = make_event(host)
    make_attendance(first_date(event), host)
    hooks.HIDDEN.add(host.pk)
    try:
        body = get(client_for(member), event)
    finally:
        hooks.HIDDEN.clear()

    assert body["next_date"]["attending_count"] == 1


def test_attendees_need_sign_in_and_omit_hidden_users(
    client_for, host, member, settings
):
    settings.WAGTAILEVENTS_HIDDEN_USER_IDS = (
        "wagtail_events.tests.api.hooks.hidden_user_ids"
    )
    event = make_event(host)
    row = first_date(event)
    blocked = make_user("blocked")
    make_attendance(row, blocked)
    make_attendance(row, member)

    refused = attendees(client_for(), event, row)
    assert refused.status_code == 401
    hooks.HIDDEN.add(blocked.pk)
    try:
        response = attendees(client_for(member), event, row)
    finally:
        hooks.HIDDEN.clear()

    assert response.json() == {
        "next": None,
        "previous": None,
        "results": [
            {"username": "member", "display_name": "member", "avatar_url": None}
        ],
    }


@pytest.fixture
def blocks(settings):
    """``hide(HIDDEN)`` is whom the viewer blocked, ``HIDDEN_BY`` who blocked
    the viewer."""
    for name in ("HIDDEN_USER_IDS", "HIDDEN_BY_USER_IDS"):
        path = f"wagtail_events.tests.api.hooks.{name.lower()}"
        setattr(settings, f"WAGTAILEVENTS_{name}", path)
    hooks.HIDDEN.clear()
    hooks.HIDDEN_BY.clear()
    yield hooks
    hooks.HIDDEN.clear()
    hooks.HIDDEN_BY.clear()


@pytest.mark.parametrize("viewer", ["member", "host"])
def test_attendee_names_follow_blocks_in_both_directions(
    client_for, request, host, blocks, viewer
):
    event = make_event(host)
    row = first_date(event)
    blocked, blocker = make_user("blocked"), make_user("blocker")
    for user in (blocked, blocker, make_user("other")):
        make_attendance(row, user)
    blocks.HIDDEN.add(blocked.pk)
    blocks.HIDDEN_BY.add(blocker.pk)
    client = client_for(request.getfixturevalue(viewer))

    names = [c["username"] for c in attendees(client, event, row).json()["results"]]

    # The host sees whom they blocked, on their own event only.
    assert names == (["blocked", "other"] if viewer == "host" else ["other"])
    assert get(client, event)["next_date"]["attending_count"] == 3


def test_a_host_who_blocked_the_viewer_is_still_named_on_the_event(
    client_for, host, member, blocks
):
    event = make_event(host)
    blocks.HIDDEN_BY.add(host.pk)
    client = client_for(member)

    assert get(client, event)["host"]["username"] == "host"
    cards = client.get(url("event-list")).json()["results"]
    assert [card["event"]["host"]["username"] for card in cards] == ["host"]


@pytest.mark.parametrize("state", ["upcoming", "past", "cancelled"])
def test_attendees_in_reply_order_for_any_date(client_for, host, clock, state):
    start = "2027-04-10T09:00" if state == "past" else "2027-05-01T09:00"
    event = make_event(host, start=start)
    row = first_date(event)
    second, first, out = make_user("a"), make_user("b"), make_user("c")
    make_attendance(row, first)
    clock.tick()
    make_attendance(row, second)
    make_attendance(row, out, status="not_attending")
    if state == "cancelled":
        cancel(row)

    response = attendees(client_for(host), event, row)

    assert [card["username"] for card in response.json()["results"]] == ["b", "a"]


def test_attendees_come_in_pages_of_50(client_for, host, clock):
    event = make_event(host)
    row = first_date(event)
    for number in range(55):
        make_attendance(row, make_user(f"user-{number:02}"))
    client = client_for(host)

    first_page = attendees(client, event, row).json()
    second_page = client.get(first_page["next"]).json()

    names = [c["username"] for c in first_page["results"] + second_page["results"]]
    assert len(first_page["results"]) == 50
    assert names == [f"user-{number:02}" for number in range(55)]
    assert second_page["next"] is None
    assert client.get(second_page["previous"]).json()["results"] == (
        first_page["results"]
    )


def test_a_repeated_reply_keeps_its_place(client_for, host, clock):
    row = first_date(make_event(host))
    first, second = make_user("first"), make_user("second")
    set_attendance(row, first, "attending")
    set_attendance(row, second, "attending")
    clock.tick()
    set_attendance(row, first, "attending")

    response = attendees(client_for(host), row.event, row)

    assert [c["username"] for c in response.json()["results"]] == ["first", "second"]


@pytest.mark.parametrize("count", [2, 12])
def test_detail_query_count(client_for, host, member, count, django_assert_num_queries):
    event = make_event(
        host, start="2027-04-01T09:00", rule=RepeatRule(1, (3,), date(2027, 6, 24))
    )
    with_cover(event)
    for row in event.dates.all():
        for number in range(count):
            user, _ = get_user_model().objects.get_or_create(username=f"u{number}")
            make_attendance(row, user)
    client = client_for(member)

    # 1: event with category and host, 2: cover, 3: its renditions,
    # 4: the viewer's report, 5: upcoming dates, 6: past dates, 7: next date
    with django_assert_num_queries(7):
        body = get(client, event)

    assert body["past_dates"] and body["upcoming_dates"]


def test_counting_more_dates_than_are_listed_is_one_query(
    client_for, host, django_assert_num_queries
):
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    event = make_event(host, rule=everyday)

    # As above, signed out and without a cover, so 1 and 5 to 7; then
    # 8: the count, needed only when the list is full
    with django_assert_num_queries(5):
        body = get(client_for(), event)

    assert body["upcoming_dates_count"] == 93


@pytest.fixture
def daily(host):
    """19 dates past, 104 to come: the page lists the last 10 and the next 60."""
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 8, 1))
    return make_event(host, start="2027-04-01T09:00", rule=everyday)


def asking(client, event, wanted):
    response = client.get(url("event-detail", event.slug), {"date": str(wanted)})
    assert response.status_code == 200, response.content
    return response.json()


@pytest.mark.parametrize(
    "day, listed, length",
    [("2027-07-20", "upcoming_dates", 61), ("2027-04-03", "past_dates", 11)],
)
def test_a_date_past_the_limits_is_added_when_asked_for(
    client_for, member, daily, day, listed, length
):
    row = daily.dates.get(local_date=day)
    make_attendance(row, member)
    client = client_for(member)
    plain = get(client, daily)

    body = asking(client, daily, row.uuid)

    assert len(body[listed]) == length
    added = body[listed].pop()
    assert body == plain  # The true total too.
    assert added["uuid"] == str(row.uuid)
    assert set(added) == set(plain["upcoming_dates"][0])
    assert (added["attending_count"], added["my_reply"]) == (1, "attending")


def test_an_added_date_says_whether_it_can_be_restored(client_for, host, member, daily):
    row = daily.dates.get(local_date="2027-07-20")
    cancel(row)

    for user, may in ((host, True), (member, False)):
        added = asking(client_for(user), daily, row.uuid)["upcoming_dates"][-1]
        assert (added["cancelled"], added["can_restore"]) == (True, may)


def test_the_next_date_past_the_limit_is_added_when_asked_for(client_for, daily):
    for row in daily.dates.filter(local_date__gte="2027-04-20").order_by("starts_at")[
        :60
    ]:
        cancel(row)
    next_date = get(client_for(), daily)["next_date"]

    body = asking(client_for(), daily, next_date["uuid"])

    assert body["upcoming_dates"][60:] == [next_date]


def test_a_date_that_is_not_the_events_is_ignored(client_for, host, daily):
    client = client_for()
    plain = get(client, daily)
    other = first_date(make_event(host, start="2027-07-20T09:00"))

    for wanted in (other.uuid, uuid.uuid4(), "not-a-uuid", "", "\x00"):
        assert asking(client, daily, wanted) == plain


def test_only_reading_the_page_takes_a_date(client_for, host, daily):
    row = daily.dates.get(local_date="2027-07-20")
    path = f"{url('event-detail', daily.slug)}?date={row.uuid}"

    body = client_for(host).patch(path, {"title": "New"}, format="json").json()

    assert body["title"] == "New"
    assert len(body["upcoming_dates"]) == 60


@pytest.mark.parametrize(
    "day, queries",
    [("2027-04-20", 5), ("2027-04-19", 5), ("2027-07-20", 6), ("2027-04-03", 6)],
)
def test_only_a_date_past_the_limits_costs_a_query(
    client_for, daily, day, queries, django_assert_num_queries
):
    row = daily.dates.get(local_date=day)
    client = client_for()

    with django_assert_num_queries(queries):
        asking(client, daily, row.uuid)


def test_a_date_costs_no_query_when_every_date_is_listed(
    client_for, host, django_assert_num_queries
):
    event = make_event(host)

    with django_assert_num_queries(4):
        asking(client_for(), event, uuid.uuid4())


@pytest.mark.parametrize("count", [3, 30])
def test_attendee_query_count(client_for, host, count, django_assert_num_queries):
    event = make_event(host)
    row = first_date(event)
    for number in range(count):
        make_attendance(row, make_user(f"user-{number}"))
    client = client_for(host)

    # 1: the event, 2: the date, 3: replies joined to their users
    with django_assert_num_queries(3):
        response = attendees(client, event, row)

    assert len(response.json()["results"]) == count


def private_and_vary(response):
    assert response["Cache-Control"] == "private, no-store"
    vary = {part.strip() for part in response["Vary"].split(",")}
    assert {"Cookie", "Authorization"} <= vary


def test_signed_in_responses_are_private_no_store(client_for, host, member):
    event = make_event(host)
    client = client_for(member)

    for path in (
        url("event-list"),
        url("event-options"),
        url("event-detail", event.slug),
        url("event-date-attendees", event.slug, first_date(event).uuid),
        url("event-detail", "missing"),
    ):
        private_and_vary(client.get(path))
    private_and_vary(client.get(url("event-list"), {"when": "never"}))
    private_and_vary(client.post(url("event-list")))


def test_signed_out_responses_vary_on_cookie_and_authorization(client_for, host):
    event = make_event(host)
    client = client_for()

    for path in (
        url("event-list"),
        url("event-options"),
        url("event-detail", event.slug),
    ):
        response = client.get(path)
        assert response.status_code == 200
        vary = {part.strip() for part in response["Vary"].split(",")}
        assert {"Cookie", "Authorization"} <= vary
        assert "private" not in response.get("Cache-Control", "")
    # An error is never stored, whoever asked.
    private_and_vary(client.get(url("event-list"), {"mine": "hosting"}))


def test_methods_without_a_handler_are_405(client_for, host):
    event = make_event(host)
    client = client_for(host)

    assert client.delete(url("event-list")).status_code == 405
    for method in (client.post, client.put, client.delete):
        assert method(url("event-detail", event.slug)).status_code == 405


def test_route_names():
    from wagtail_events.api import urls

    assert urls.app_name == "wagtail_events_api"
    assert {pattern.name for pattern in urls.urlpatterns} == {
        "event-list",
        "event-options",
        "event-detail",
        "event-cancel",
        "event-restore",
        "event-report",
        "event-date",
        "event-date-cancel",
        "event-date-restore",
        "event-date-attendance",
        "event-date-attendees",
        "event-cover",
        "event-calendar",
    }


# --- The host's discussion --------------------------------------------------


def test_without_a_hook_discussion_is_null(client_for, host, settings):
    settings.WAGTAILEVENTS_DISCUSSION = None

    assert get(client_for(host), make_event(host))["discussion"] is None


def test_the_hook_is_asked_once_for_the_page_and_its_viewer(
    client_for, host, member, settings
):
    settings.WAGTAILEVENTS_DISCUSSION = "wagtail_events.tests.api.hooks.discussion"
    event = make_event(host)
    hooks.DISCUSSIONS.clear()

    body = get(client_for(member), event)

    assert body["discussion"] == {
        "state": "open",
        "url": "/talk/1",
        "place": "Talk",
        "replies": 2,
    }
    assert hooks.DISCUSSIONS == [(event.slug, member)]
