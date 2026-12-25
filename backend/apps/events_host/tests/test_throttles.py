"""The rate limits this app adds to the events API, through the real URLs."""

import uuid

import pytest
from apps.events_host import api_urls
from apps.events_host.constants import DEFAULT_EVENT_RATELIMITS
from django.contrib.auth.models import Permission
from django.test import override_settings
from django.urls import get_resolver
from wagtail_events.tests.factories import make_event

pytestmark = pytest.mark.django_db

UNSAFE = {"post", "put", "patch", "delete"}
# Every limited operation: its rate name, method and path under the event.
OPERATIONS = [
    ("create", "post", ""),
    ("edit", "patch", "{slug}/"),
    ("edit", "post", "{slug}/cancel/"),
    ("restore", "post", "{slug}/restore/"),
    ("edit", "patch", "{slug}/dates/{date}/"),
    ("edit", "post", "{slug}/dates/{date}/cancel/"),
    ("restore", "post", "{slug}/dates/{date}/restore/"),
    ("cover", "put", "{slug}/cover/"),
    ("cover", "delete", "{slug}/cover/"),
    ("attendance", "put", "{slug}/dates/{date}/attendance/"),
    ("attendance", "delete", "{slug}/dates/{date}/attendance/"),
    ("report", "post", "{slug}/report/"),
    ("calendar", "get", "{slug}/calendar.ics"),
]


def one_an_hour(*names):
    return override_settings(EVENT_RATELIMITS={name: "1/h" for name in names})


@pytest.fixture
def host(make_user):
    return make_user("host", is_premium=True)


@pytest.fixture
def event(host):
    return make_event(host)


def send(client, event, method, path, **extra):
    date = event.dates.order_by("starts_at").first()
    url = "/api/v1/events/" + path.format(
        slug=event.slug, date=date.uuid if date else uuid.uuid4()
    )
    if path.endswith("cover/"):
        return getattr(client, method)(url, **extra)
    return getattr(client, method)(url, {}, format="json", **extra)


def assert_limited(response, retry_after="3600"):
    assert response.status_code == 429, response.content
    assert response.json()["code"] == "rate_limit_exceeded"
    assert response["Retry-After"] == retry_after


def test_rates_are_the_agreed_ones():
    assert DEFAULT_EVENT_RATELIMITS == {
        "create": "30/h",
        "edit": "60/h",
        "restore": "10/h",
        "cover": "20/h",
        "attendance": "60/m",
        "report": "10/h",
        "calendar": "60/m",
    }


def test_every_write_method_is_throttled():
    """Every unsafe handler on a mounted view is named in the marker the schema
    reads, and no other method but the calendar download is. Starting a thread
    counts in code (``test_thread_api``), as only a start spends."""
    marked = set()
    for pattern in api_urls.urlpatterns:
        view = pattern.callback.view_class
        throttled = getattr(view, "_forum_throttled_methods", set())
        unsafe = {m.upper() for m in UNSAFE if hasattr(view, m)}
        if pattern.name == "event-thread":
            assert (unsafe, throttled) == ({"POST"}, set())
            continue
        assert unsafe <= throttled, f"{pattern.name}: unthrottled {unsafe - throttled}"
        marked |= {(pattern.name, method) for method in throttled - unsafe}
    assert marked == {("event-calendar", "GET")}
    assert get_resolver().resolve("/api/v1/events/").func.view_class.__module__ == (
        "apps.events_host.api"
    )


@pytest.mark.parametrize("name, method, path", OPERATIONS)
def test_each_operation_has_its_rate(name, method, path, event, host, client_for):
    client = client_for(host)
    with one_an_hour(name):
        first = send(client, event, method, path)
        second = send(client, event, method, path)

    assert first.status_code != 429, first.content
    assert_limited(second)


def test_throttled_request_is_429_with_retry_after(event, host, client_for):
    client = client_for(host)
    with override_settings(EVENT_RATELIMITS={"report": "1/m"}):
        send(client, event, "post", "{slug}/report/")
        response = send(client, event, "post", "{slug}/report/")

    assert_limited(response, "60")


@pytest.mark.parametrize(
    "name, first, second",
    [
        ("edit", ("patch", "{slug}/"), ("post", "{slug}/cancel/")),
        ("edit", ("post", "{slug}/cancel/"), ("patch", "{slug}/dates/{date}/")),
        (
            "edit",
            ("patch", "{slug}/dates/{date}/"),
            ("post", "{slug}/dates/{date}/cancel/"),
        ),
        (
            "restore",
            ("post", "{slug}/restore/"),
            ("post", "{slug}/dates/{date}/restore/"),
        ),
        ("cover", ("put", "{slug}/cover/"), ("delete", "{slug}/cover/")),
        (
            "attendance",
            ("put", "{slug}/dates/{date}/attendance/"),
            ("delete", "{slug}/dates/{date}/attendance/"),
        ),
    ],
)
def test_one_budget_covers_the_routes_under_a_name(
    name, first, second, event, host, client_for
):
    client = client_for(host)
    with one_an_hour(name):
        send(client, event, *first)
        response = send(client, event, *second)

    assert_limited(response)


def test_each_name_and_each_member_counts_apart(event, host, client_for, make_user):
    other = make_user("staff", is_staff=True)
    other.user_permissions.add(Permission.objects.get(codename="change_event"))
    with one_an_hour("edit", "cover"):
        send(client_for(host), event, "patch", "{slug}/")
        cover = send(client_for(host), event, "delete", "{slug}/cover/")
        others = send(client_for(other), event, "patch", "{slug}/")
        again = send(client_for(host), event, "patch", "{slug}/")

    assert cover.status_code == 200, cover.content
    assert others.status_code == 200, others.content
    assert_limited(again)


def test_restoring_does_not_spend_the_edit_budget(event, host, client_for):
    """Each one may email everyone attending, so it has its own, smaller one."""
    client = client_for(host)
    with one_an_hour("edit", "restore"):
        send(client, event, "post", "{slug}/cancel/")
        restored = send(client, event, "post", "{slug}/restore/")
        again = send(client, event, "post", "{slug}/restore/")

    assert restored.status_code == 200, restored.content
    assert_limited(again)


def test_calendar_counts_by_client_address(event, client_for):
    client = client_for()
    with one_an_hour("calendar"):
        first = send(client, event, "get", "{slug}/calendar.ics")
        again = send(client, event, "get", "{slug}/calendar.ics")
        elsewhere = send(
            client, event, "get", "{slug}/calendar.ics", REMOTE_ADDR="203.0.113.9"
        )

    assert first.status_code == 200
    assert_limited(again)
    assert elsewhere.status_code == 200


def test_public_reads_are_not_limited(event, client_for):
    client = client_for()
    every_name = one_an_hour(*DEFAULT_EVENT_RATELIMITS)
    with every_name:
        for path in ("", "options/", "{slug}/"):
            for _ in range(3):
                assert send(client, event, "get", path).status_code == 200


def test_a_refused_member_spends_nothing(event, client_for, make_user):
    """Permission is checked before the counter."""
    free = client_for(make_user("free"))
    with one_an_hour("create"):
        responses = [send(free, event, "post", "") for _ in range(3)]

    assert [r.status_code for r in responses] == [403, 403, 403]
