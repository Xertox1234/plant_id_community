"""An event's forum thread through the events API, at the real URLs."""

import logging
import uuid

import pytest
from apps.events_host.models import EventThread
from apps.events_host.threads import start_thread
from django.contrib.auth import get_user_model
from django.test import override_settings
from drf_spectacular.generators import SchemaGenerator
from wagtail_events.models import Event
from wagtail_events.services import cancel_event, remove_event
from wagtail_events.tests.factories import make_category, make_event
from wagtail_forum.models import Topic
from wagtail_forum.tests.factories import hide_forum, make_forum
from wagtail_forum.workflow import ensure_default_workflow

from .test_api_mounted import DETAIL_QUERIES, EVENTS, create_body
from .test_threads import REFUSED, request_of, trusted_host

pytestmark = pytest.mark.django_db

ONE_TOPIC = override_settings(FORUM_RATELIMITS={"topic_create": "1/h"})
LINKS = " ".join(f"https://spam{n}.example.com/buy" for n in range(8))


@pytest.fixture
def host(db):
    ensure_default_workflow()
    user = trusted_host()
    user.is_premium = True
    user.save(update_fields=["is_premium"])
    return user


@pytest.fixture
def board(db):
    return make_forum(name="Local meetups", slug="meetups")


@pytest.fixture
def client(host, client_for):
    return client_for(host)


def create(client, key=None, **fields):
    make_category()
    headers = {"Idempotency-Key": str(key)} if key else {}
    return client.post(
        EVENTS, {**create_body(), **fields}, format="json", headers=headers
    )


def page(event):
    return f"{EVENTS}{event.slug}/"


def start(client, event, forum="meetups"):
    return client.post(f"{page(event)}thread/", {"forum": forum}, format="json")


def post_topic(client, slug="a-topic"):
    return client.post(
        "/api/v1/forum/boards/meetups/topics/",
        {
            "title": slug,
            "slug": slug,
            "body": [{"type": "paragraph", "value": "<p>hi</p>"}],
        },
        format="json",
    )


def discussion_of(client, event):
    response = client.get(page(event))
    assert response.status_code == 200, response.content
    return response.json()["discussion"]


def break_start(monkeypatch):
    def fail(*args, **kwargs):
        raise RuntimeError("no forum today")

    monkeypatch.setattr("apps.events_host.api.start_thread", fail)


# --- With a new event -------------------------------------------------------


def test_create_with_a_thread(client, board):
    response = create(client, forum="meetups")

    assert response.status_code == 201, response.content
    body, topic = response.json(), Topic.objects.get()
    assert body["thread_error"] is None
    assert body["discussion"] == {
        "state": "open",
        "url": f"/forum/{board.pk}-meetups/{topic.pk}-{topic.slug}",
        "place": "Local meetups",
        "replies": 0,
    }
    assert EventThread.objects.get().event.slug == body["slug"]


def test_create_without_a_forum(client, board):
    body = create(client).json()

    assert body["thread_error"] is None
    assert body["discussion"] == {"state": "available"}
    assert not Topic.objects.exists()


@pytest.mark.parametrize("forum", ["unknown", "", None, 7, ["meetups"], "nul\x00"])
def test_refused_forum_creates_no_event(forum, client, board):
    response = create(client, forum=forum)

    assert response.status_code == 400
    assert response.json()["errors"] == {"forum": [REFUSED]}
    assert not Event.objects.exists()


def test_a_member_who_may_not_create_is_refused_before_the_forum(
    board, make_user, client_for
):
    assert create(client_for(make_user("free")), forum="unknown").status_code == 403
    assert create(client_for(), forum="unknown").status_code == 401


def test_thread_failure_keeps_the_event(client, board, monkeypatch, caplog):
    break_start(monkeypatch)

    with caplog.at_level(logging.ERROR, logger="apps.events_host.api"):
        response = create(client, forum="meetups")

    assert response.status_code == 201, response.content
    body = response.json()
    assert body["thread_error"]["code"] == "failed"
    assert body["thread_error"]["message"]
    assert body["discussion"] == {"state": "available"}
    assert Event.objects.get().status == Event.LIVE
    assert [r for r in caplog.records if "[EVENTS]" in r.getMessage() and r.exc_info]


def test_a_description_too_big_for_the_forum_keeps_the_event(client, board, caplog):
    with caplog.at_level(logging.INFO, logger="apps.events_host.api"):
        response = create(client, forum="meetups", description="🌱" * 10_000)

    assert response.status_code == 201, response.content
    assert response.json()["thread_error"] == {
        "code": "too_long",
        "message": "This description is too long for a forum post.",
    }
    assert Event.objects.get().status == Event.LIVE
    assert not Topic.objects.exists()
    # What a member typed is no fault of ours.
    assert not [r for r in caplog.records if r.name == "apps.events_host.api"]


def test_no_free_slug_on_create_keeps_the_event(client, board, monkeypatch):
    monkeypatch.setattr("wagtail_forum.services.topics.MAX_SLUG_ATTEMPTS", 0)

    response = create(client, forum="meetups")

    assert response.status_code == 201, response.content
    assert response.json()["thread_error"]["code"] == "failed"
    assert Event.objects.get().status == Event.LIVE


@pytest.mark.parametrize("repeat_in", ["meetups", "trades"])
@pytest.mark.parametrize("first_fails", [False, True])
def test_repeated_key_makes_one_event_and_one_thread(
    first_fails, repeat_in, client, board, monkeypatch
):
    make_forum(name="Trades", slug="trades")
    key = uuid.uuid4()
    with monkeypatch.context() as patched:
        if first_fails:
            break_start(patched)
        first = create(client, key, forum="meetups")
    again = create(client, key, forum=repeat_in)

    assert (first.status_code, again.status_code) == (201, 200)
    assert first.json()["slug"] == again.json()["slug"]
    assert again.json()["thread_error"] is None
    assert again.json()["discussion"]["state"] == "open"
    assert Event.objects.count() == Topic.objects.count() == 1
    started_in = repeat_in if first_fails else "meetups"
    assert Topic.objects.get().board.slug == started_in


def test_a_repeated_key_with_a_refused_forum(client, board):
    key = uuid.uuid4()
    create(client, key)

    response = create(client, key, forum="unknown")

    assert response.status_code == 400
    assert response.json()["errors"] == {"forum": [REFUSED]}


def test_a_repeated_key_without_a_forum_starts_nothing(client, board):
    key = uuid.uuid4()
    create(client, key)

    again = create(client, key)

    assert again.status_code == 200
    assert again.json()["thread_error"] is None
    assert not Topic.objects.exists()


def test_a_repeated_key_for_a_cancelled_event(client, host, board):
    key = uuid.uuid4()
    create(client, key)
    cancel_event(Event.objects.get(), actor=host)

    again = create(client, key, forum="meetups")

    assert again.status_code == 200
    assert again.json()["thread_error"]["code"] == "not_live"
    assert again.json()["discussion"] is None


# --- Later ------------------------------------------------------------------


def test_starting_one_later(client, host, board):
    event = make_event(host)

    first, again = start(client, event), start(client, event)

    assert (first.status_code, again.status_code) == (201, 200), first.content
    assert first.json()["slug"] == event.slug
    assert first.json()["discussion"]["state"] == "open"
    assert again.json()["discussion"] == first.json()["discussion"]
    assert "thread_error" not in first.json()
    assert Topic.objects.count() == 1


def test_only_the_host_starts_a_thread(host, board, make_user, client_for):
    event = make_event(host)
    admin = get_user_model().objects.create_superuser(username="admin")

    statuses = [
        start(client_for(user), event).status_code
        for user in (admin, make_user("other"), None)
    ]

    assert statuses == [403, 403, 401]
    assert not Topic.objects.exists()


def test_an_event_without_a_host_has_nobody_to_start_one(board, make_user, client_for):
    event = make_event(None)

    assert start(client_for(make_user("other")), event).status_code == 403
    assert start(client_for(), event).status_code == 401
    assert discussion_of(client_for(), event) is None


def test_unknown_and_removed_events_are_404(client, host, board):
    event = make_event(host)
    remove_event(event, actor=None)

    assert start(client, event).status_code == 404
    event.slug = "no-such-event"
    assert start(client, event).status_code == 404


@pytest.mark.parametrize("body", [{}, {"forum": "unknown"}, {"forum": None}])
def test_a_forum_is_needed(body, client, host, board):
    url = f"{page(make_event(host))}thread/"

    response = client.post(url, body, format="json")

    assert response.status_code == 400
    assert list(response.json()["errors"]) == ["forum"]
    assert client.post(url, ["meetups"], format="json").status_code == 400
    assert not Topic.objects.exists()


@pytest.mark.parametrize("code", ["not_live", "event_over"])
def test_an_event_that_cannot_have_one_is_409(code, client, host, board):
    if code == "not_live":
        event = cancel_event(make_event(host), actor=host)
    else:
        event = make_event(host, start="2027-04-01T09:00")

    response = start(client, event)

    assert response.status_code == 409, response.content
    assert response.json() == {
        "error": True,
        "message": response.json()["message"],
        "code": code,
        "field": None,
        "status_code": 409,
    }


def test_a_description_too_big_for_the_forum_is_400(client, host, board):
    event = make_event(host, description="🌱" * 10_000)

    response = start(client, event)

    assert response.status_code == 400, response.content
    body = response.json()
    assert list(body["errors"]) == ["non_field_errors"]
    assert body["message"] == body["errors"]["non_field_errors"][0]


def test_a_description_that_is_a_malformed_link(client, host, board):
    event = make_event(host, description="http://[::1")

    response = start(client, event)

    assert response.status_code == 201, response.content
    assert Topic.objects.get().live


def test_no_free_slug_is_409_and_another_forum_works(
    client, host, board, make_user, monkeypatch
):
    monkeypatch.setattr("wagtail_forum.services.topics.MAX_SLUG_ATTEMPTS", 1)
    make_forum(name="Trades", slug="trades")
    event = make_event(host)
    Topic.objects.create(
        board=board, author=make_user("other"), title="Taken", slug=event.slug
    )

    response = start(client, event)

    assert response.status_code == 409, response.content
    body = response.json()
    assert (body["error"], body["code"], body["status_code"]) == (True, "failed", 409)
    assert "another forum" in body["message"]
    assert not EventThread.objects.exists()
    assert start(client, event, "trades").status_code == 201


# --- One budget with the forum ----------------------------------------------


def assert_limited(response):
    assert response.status_code == 429, response.content
    assert response.json()["code"] == "rate_limit_exceeded"
    assert response["Retry-After"] == "3600"


def test_budget_is_shared_with_the_forum(client, host, board, client_for):
    with ONE_TOPIC:
        assert post_topic(client).status_code == 201
        assert_limited(start(client, make_event(host)))

        other = trusted_host("other")
        assert start(client_for(other), make_event(other)).status_code == 201
        assert_limited(post_topic(client_for(other)))


def test_create_spends_the_same_budget(client, board):
    with ONE_TOPIC:
        assert create(client, forum="meetups").json()["thread_error"] is None
        assert_limited(post_topic(client))


def test_limited_create_still_publishes(client, board):
    with ONE_TOPIC:
        post_topic(client)
        response = create(client, forum="meetups")

    assert response.status_code == 201, response.content
    assert response.json()["thread_error"]["code"] == "rate_limited"
    assert response.json()["thread_error"]["message"]
    assert response.json()["discussion"] == {"state": "available"}


def test_what_starts_no_thread_spends_nothing(client, host, board, make_user):
    threaded = make_event(host)
    start_thread(threaded, board, request_of(host))
    key = uuid.uuid4()
    with ONE_TOPIC:
        create(client, key)
        event = Event.objects.get(client_key=key)
        start_thread(event, board, request_of(host))
        assert create(client, key, forum="meetups").status_code == 200
        assert create(client, forum="unknown").status_code == 400
        assert start(client, threaded).status_code == 200
        assert start(client, threaded, "unknown").status_code == 400
        assert start(client, make_event(make_user("other"))).status_code == 403

        assert post_topic(client).status_code == 201


# --- What each viewer is told -----------------------------------------------


def put_in_state(state, host, board):
    if state == "available":
        return make_event(host)
    if state == "pending":  # Held by the forum's own spam check.
        host.wagtail_forum_profile.trust_level = 0
        host.wagtail_forum_profile.save()
        event = make_event(host, description=f"Buy now {LINKS}")
    else:
        event = make_event(host)
    topic = start_thread(event, board, request_of(host)).topic
    if state == "hidden":
        topic.unpublish()
    return event


@pytest.mark.parametrize("viewer", ["host", "member", "moderator", "signed out"])
@pytest.mark.parametrize("state", ["open", "pending", "hidden", "available"])
def test_states_by_viewer(state, viewer, host, board, make_user, client_for):
    event = put_in_state(state, host, board)
    Topic.objects.update(reply_count=2)
    user = {
        "host": lambda: host,
        "member": lambda: make_user("member"),
        "moderator": lambda: get_user_model().objects.create_superuser(username="mod"),
        "signed out": lambda: None,
    }[viewer]()

    seen = discussion_of(client_for(user), event)

    if state == "open":
        assert seen == {
            "state": "open",
            "url": Topic.objects.get().get_absolute_url(),
            "place": "Local meetups",
            "replies": 2,
        }
    else:
        assert seen == ({"state": state} if viewer == "host" else None)


@pytest.mark.parametrize("viewer", ["host", "member", "signed out"])
def test_thread_in_a_forum_the_viewer_cannot_see(
    viewer, host, board, make_user, client_for
):
    event = put_in_state("open", host, board)
    hide_forum(board)
    user = {"host": host, "member": make_user("member"), "signed out": None}[viewer]

    assert discussion_of(client_for(user), event) is None


@pytest.mark.parametrize("why", ["cancelled", "over"])
def test_nothing_is_available_for_an_event_that_cannot_have_one(
    why, client, host, board
):
    if why == "cancelled":
        event = cancel_event(make_event(host), actor=host)
    else:
        event = make_event(host, start="2027-04-01T09:00")

    assert discussion_of(client, event) is None


def test_edit_cancel_and_restore_keep_the_link(client, host, board):
    event = make_event(host)
    link = start(client, event).json()["discussion"]["url"]

    answers = [
        client.patch(page(event), {"title": "New title"}, format="json"),
        client.post(f"{page(event)}cancel/"),
        client.post(f"{page(event)}restore/"),
    ]

    assert [a.status_code for a in answers] == [200, 200, 200]
    assert [a.json()["discussion"]["url"] for a in answers] == [link] * 3


def test_a_thread_costs_other_viewers_no_more_queries(
    host, board, make_user, client_for, django_assert_num_queries
):
    event = put_in_state("open", host, board)
    client = client_for(make_user("viewer"))

    with django_assert_num_queries(DETAIL_QUERIES):
        assert discussion_of(client, event)["state"] == "open"


# Nobody signed out has reported it. The host also has the two counts of what
# cancelling would reach, and, without a thread to read, asks if one exists and if
# one can be started.
@pytest.mark.parametrize(
    "state, who, queries",
    [
        ("open", "signed out", DETAIL_QUERIES - 1),
        ("available", "signed out", DETAIL_QUERIES - 1),
        ("open", "host", DETAIL_QUERIES + 2),
        ("available", "host", DETAIL_QUERIES + 4),
    ],
)
def test_queries_for_other_viewers(
    state, who, queries, host, board, client_for, django_assert_num_queries
):
    event = put_in_state(state, host, board)
    client = client_for(host if who == "host" else None)

    with django_assert_num_queries(queries):
        discussion_of(client, event)


# --- The schema -------------------------------------------------------------


def test_the_schema_has_both_ways_to_start_one():
    schema = SchemaGenerator().get_schema(request=None, public=True)
    components = schema["components"]["schemas"]
    created = schema["paths"]["/events/"]["post"]
    later = schema["paths"]["/events/{slug}/thread/"]["post"]

    def body(operation, status):
        content = operation["responses"][status]["content"]["application/json"]
        return content["schema"]["$ref"].rsplit("/", 1)[-1]

    assert body(created, "201") == body(created, "200") == "EventCreated"
    assert set(components["EventCreated"]["properties"]) == {
        *components["EventDetail"]["properties"],
        "thread_error",
    }
    assert "thread_error" in components["EventCreated"]["required"]
    assert "forum" in components["EventCreateRequest"]["properties"]
    assert "forum" not in components["EventCreateRequest"]["required"]
    assert body(later, "201") == body(later, "200") == "EventDetail"
    assert set(later["responses"]) == {
        *("200", "201", "400", "401", "403", "404", "409", "429")
    }
    assert "Retry-After" in later["responses"]["429"]["description"]
