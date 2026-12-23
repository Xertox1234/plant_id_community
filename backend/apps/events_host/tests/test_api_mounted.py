"""The events API as this app serves it: real URLs, settings and middleware."""

import pytest
from apps.events_host import api_urls
from apps.users.consent import record_policy_acceptance
from django.test import override_settings
from django.urls import include, path, resolve
from drf_spectacular.generators import SchemaGenerator
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail_events.api import urls as package_urls
from wagtail_events.tests.factories import make_attendance, make_event
from wagtail_forum.models import ForumProfile, UserBlock

pytestmark = pytest.mark.django_db

EVENTS = "/api/v1/events/"
ORIGIN = "https://web.test"


def create_body():
    return {
        "title": "Spring plant market",
        "category": "market",
        "venue_name": "Community hall",
        "city": "Calgary",
        "region": "AB",
        "country": "CA",
        "timezone": "America/Edmonton",
        "start_date": "2027-05-01",
        "start_time": "09:00",
        "end_date": "2027-05-01",
        "end_time": "13:00",
    }


def publish(client):
    return client.post(EVENTS, create_body(), format="json")


def routes(module):
    return {(str(p.pattern), p.name) for p in module.urlpatterns}


def test_every_package_route_is_mounted():
    assert routes(api_urls) == routes(package_urls)
    assert api_urls.app_name == package_urls.app_name


@pytest.mark.parametrize(
    "path, name",
    [
        (EVENTS, "event-list"),
        (f"{EVENTS}options/", "event-options"),
        (f"{EVENTS}a-b-123456/", "event-detail"),
        (f"{EVENTS}a-b-123456/calendar.ics", "event-calendar"),
    ],
)
def test_routes_are_under_api_v1_events(path, name):
    assert resolve(path).view_name == f"v1:wagtail_events_api:{name}"


@pytest.mark.parametrize(
    "fields, status",
    [({}, 403), ({"is_premium": True}, 201), ({"is_staff": True}, 201)],
)
def test_who_may_create(fields, status, make_user, client_for):
    response = publish(client_for(make_user("member", **fields)))

    assert response.status_code == status, response.content


def test_a_lapsed_host_may_edit_and_cancel_but_not_create(make_user, client_for):
    host = make_user("host", is_premium=True)
    slug = publish(client_for(host)).json()["slug"]
    host.is_premium = False
    host.save(update_fields=["is_premium"])
    client = client_for(host)

    edited = client.patch(f"{EVENTS}{slug}/", {"title": "New"}, format="json")
    cancelled = client.post(f"{EVENTS}{slug}/cancel/")
    refused = publish(client)

    assert edited.status_code == 200, edited.content
    assert cancelled.status_code == 200, cancelled.content
    assert refused.status_code == 403


@pytest.mark.parametrize("accepted", [False, True])
def test_a_session_that_owes_the_policy_is_treated_as_on_the_forum(
    accepted, make_user, client_for
):
    member = make_user("member", is_premium=True)
    other = make_user("other")
    if accepted:
        record_policy_acceptance(member)
    client = client_for()
    client.force_login(member)

    forum = client.post(f"/api/v1/forum/users/{other.username}/block/")
    events = publish(client)

    if accepted:
        assert (forum.status_code, events.status_code) == (200, 201)
    else:
        assert events.status_code == forum.status_code
        assert events.status_code in (401, 403)


def test_blocked_hosts_are_left_out_of_the_list(make_user, client_for):
    viewer, host = make_user("viewer"), make_user("host")
    make_event(host)
    UserBlock.objects.create(blocker=viewer, blocked=host)

    hidden = client_for(viewer).get(EVENTS)
    public = client_for().get(EVENTS)

    assert hidden.json()["results"] == []
    assert len(public.json()["results"]) == 1


def test_the_calendar_file_links_to_the_web_app(make_user, client_for):
    event = make_event(make_user("host"))

    with override_settings(
        WAGTAILEVENTS_EVENT_URL_TEMPLATE=f"{ORIGIN}/events/{{slug}}"
    ):
        body = client_for().get(f"{EVENTS}{event.slug}/calendar.ics").content

    assert f"{ORIGIN}/events/{event.slug}".encode() in body.replace(b"\r\n ", b"")


# --- No query per member card ------------------------------------------------


def member_with_avatar(make_user, username):
    """A member whose card walks every leg: user, forum profile, avatar."""
    user = make_user(username)
    profile = ForumProfile.for_user(user)
    profile.display_name = username.title()
    profile.avatar = get_image_model().objects.create(
        title=username, file=get_test_image_file()
    )
    profile.save()
    return user


@pytest.mark.parametrize("members", [1, 10])
def test_list_queries(members, make_user, client_for, django_assert_num_queries):
    for n in range(members):
        make_event(member_with_avatar(make_user, f"host{n}"))
    client = client_for(make_user("viewer"))

    with django_assert_num_queries(LIST_QUERIES):
        results = client.get(EVENTS).json()["results"]

    assert len(results) == members
    assert all(row["event"]["host"]["avatar_url"] for row in results)


@pytest.mark.parametrize("members", [1, 10])
def test_detail_queries(members, make_user, client_for, django_assert_num_queries):
    event = make_event(member_with_avatar(make_user, "host"))
    for n in range(members):
        attendee = member_with_avatar(make_user, f"member{n}")
        make_attendance(event.dates.get(), attendee)
    client = client_for(make_user("viewer"))

    with django_assert_num_queries(DETAIL_QUERIES) as captured:
        body = client.get(f"{EVENTS}{event.slug}/").json()

    assert body["host"]["avatar_url"]
    assert body["next_date"]["attending_count"] == members
    # The host's card came with the event: nothing reads a profile by itself.
    assert not [
        q["sql"]
        for q in captured.captured_queries
        if q["sql"].startswith('SELECT "wagtail_forum_forumprofile"')
        or q["sql"].startswith('SELECT "wagtailimages_image"')
    ]


@pytest.mark.parametrize("members", [1, 10])
def test_attendee_queries(members, make_user, client_for, django_assert_num_queries):
    event = make_event(make_user("host"))
    date = event.dates.get()
    for n in range(members):
        make_attendance(date, member_with_avatar(make_user, f"member{n}"))
    client = client_for(make_user("viewer"))

    with django_assert_num_queries(ATTENDEE_QUERIES):
        url = f"{EVENTS}{event.slug}/dates/{date.uuid}/attendees/"
        results = client.get(url).json()["results"]

    assert len(results) == members
    assert all(card["avatar_url"] for card in results)


LIST_QUERIES = 2  # the viewer's blocks, the dates
DETAIL_QUERIES = 5
ATTENDEE_QUERIES = 4


# --- The web app -------------------------------------------------------------


@override_settings(CORS_ALLOWED_ORIGINS=[ORIGIN], CORS_ALLOW_ALL_ORIGINS=False)
def test_preflight_permits_the_idempotency_key(client):
    response = client.options(
        EVENTS,
        HTTP_ORIGIN=ORIGIN,
        HTTP_ACCESS_CONTROL_REQUEST_METHOD="POST",
        HTTP_ACCESS_CONTROL_REQUEST_HEADERS="idempotency-key",
    )

    assert response["Access-Control-Allow-Origin"] == ORIGIN
    allowed = response["Access-Control-Allow-Headers"].lower().split(", ")
    assert "idempotency-key" in allowed


@override_settings(
    CORS_ALLOWED_ORIGINS=[ORIGIN],
    CORS_ALLOW_ALL_ORIGINS=False,
    EVENT_RATELIMITS={"create": "1/h"},
)
def test_the_browser_may_read_retry_after(make_user, client_for):
    client = client_for(make_user("member", is_premium=True))
    client.post(EVENTS, {}, format="json", HTTP_ORIGIN=ORIGIN)

    response = client.post(EVENTS, {}, format="json", HTTP_ORIGIN=ORIGIN)

    assert response.status_code == 429
    exposed = response["Access-Control-Expose-Headers"].lower().split(", ")
    assert "retry-after" in exposed


# --- The two 429s of creating ------------------------------------------------


def test_the_daily_limit_and_the_rate_limit_differ_by_code(make_user, client_for):
    client = client_for(make_user("member", is_premium=True))
    with override_settings(
        WAGTAILEVENTS_CREATE_DAILY_LIMIT=1, EVENT_RATELIMITS={"create": "2/h"}
    ):
        first = publish(client)
        daily = publish(client)
        rate = publish(client)

    assert first.status_code == 201, first.content
    assert (daily.status_code, daily.json()["code"]) == (429, "daily_limit")
    assert (rate.status_code, rate.json()["code"]) == (429, "rate_limit_exceeded")
    assert rate["Retry-After"] == "3600"


def test_the_schema_documents_one_429_for_both():
    paths = SchemaGenerator().get_schema(request=None, public=True)["paths"]
    create = paths["/events/"]["post"]
    refusal = create["responses"]["429"]

    assert refusal["content"]["application/json"]["schema"] == {
        "$ref": "#/components/schemas/EventError"
    }
    header = refusal["headers"]["Retry-After"]
    assert header["schema"] == {"type": "integer"}
    assert "daily_limit" in header["description"]
    assert "rate_limit_exceeded" in header["description"]
    # The package's own documentation of the operation is still there.
    assert "Idempotency-Key" in [p["name"] for p in create["parameters"]]
    assert set(create["responses"]) >= {"200", "201", "400", "401", "403", "409"}


@pytest.mark.parametrize(
    "path, method",
    [
        ("/events/{slug}/", "patch"),
        ("/events/{slug}/cover/", "put"),
        ("/events/{slug}/dates/{date_uuid}/attendance/", "delete"),
        ("/events/{slug}/calendar.ics", "get"),
    ],
)
def test_the_schema_documents_the_other_limits(path, method):
    paths = SchemaGenerator().get_schema(request=None, public=True)["paths"]

    assert "Retry-After" in paths[path][method]["responses"]["429"]["headers"]
    assert "429" not in paths["/events/{slug}/"]["get"]["responses"]


def test_the_host_annotation_leaves_the_package_schema_alone():
    """The host's Retry-After header is declared on its subclass only."""
    patterns = [path("api/v1/", include("wagtail_events.api.urls"))]
    paths = SchemaGenerator(patterns=patterns).get_schema(request=None, public=True)[
        "paths"
    ]

    assert "headers" not in paths["/events/"]["post"]["responses"]["429"]
