"""No input may make a write fail with a 500."""

import json
from datetime import date

import pytest
from wagtail_events.models import Event, EventReport
from wagtail_events.recurrence import RepeatRule
from wagtail_events.tests.api.conftest import first_date, form, url
from wagtail_events.tests.factories import make_event

pytestmark = pytest.mark.usefixtures("clock")

# Each is put into every field in turn. Raw JSON, so that NUL, half a surrogate
# pair and numbers no client library would send arrive as written.
VALUES = [
    "null",
    "[]",
    "{}",
    "[null]",
    "true",
    "-1",
    "1.5",
    "1e400",
    "NaN",
    "1" + "0" * 400,
    "1" * 5000,
    '""',
    '"\\u0000"',
    '"\\ud800"',
    '"' + "x" * 100_000 + '"',
    "[" + "1," * 100_000 + "1]",
    '"9999-12-31"',
    '"0001-01-01"',
    '"2027-02-30"',
    '"24:00"',
    '"America"',
    '"../etc/passwd"',
    '{"interval": null, "weekdays": null, "until": null}',
    '{"interval": 1, "weekdays": "5", "until": "2027-05-29"}',
    '{"interval": 1, "weekdays": [null], "until": "2027-05-29"}',
    '{"interval": "1", "weekdays": [5], "until": 7}',
]
EVENT_FIELDS = [
    "title", "description", "category", "venue_name", "address", "city",
    "region", "country", "online_url", "external_url", "timezone", "all_day",
    "start_date", "start_time", "end_date", "end_time", "repeat",
]  # fmt: skip
BODIES = [
    "",
    "null",
    "[]",
    '"x"',
    "7",
    "{",
    "[" * 200_000 + "]" * 200_000,
    "1" * 5000,
]


def send(client, method, path, body):
    """Every one of these must be read and then accepted or refused: a 404, 405
    or 415 would mean the input was never looked at."""
    response = getattr(client, method)(path, body, content_type="application/json")
    assert response.status_code in {200, 201, 400, 409}, (
        body[:200],
        response.content[:500],
    )
    return response


def with_field(base, name, value):
    rest = json.dumps({key: val for key, val in base.items() if key != name})
    return f'{rest[:-1]}{", " if len(rest) > 2 else ""}"{name}": {value}}}'


@pytest.fixture
def event(host):
    return make_event(host, rule=RepeatRule(1, (5,), date(2027, 5, 29)))


@pytest.mark.parametrize("name", EVENT_FIELDS)
def test_create_field(client_for, host, name, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1000
    client = client_for(host)
    base = form()

    for value in VALUES:
        send(client, "post", url("event-list"), with_field(base, name, value))


@pytest.mark.parametrize("name", EVENT_FIELDS)
def test_edit_field(client_for, host, event, name):
    client = client_for(host)

    for value in VALUES:
        send(client, "patch", url("event-detail", event.slug),
             with_field({}, name, value))  # fmt: skip


@pytest.mark.parametrize("name", ["start_time", "end_time", "note"])
def test_date_edit_field(client_for, host, event, name):
    client = client_for(host)
    path = url("event-date", event.slug, first_date(event).uuid)

    for value in VALUES:
        send(client, "patch", path, with_field({}, name, value))


def test_other_writes(client_for, host, member, event):
    client = client_for(member)
    row = first_date(event)

    for value in VALUES:
        send(client, "put", url("event-date-attendance", event.slug, row.uuid),
             with_field({}, "status", value))  # fmt: skip
        for name in ("reason", "detail"):
            # An open report would answer before the next input is read.
            EventReport.objects.all().delete()
            send(client, "post", url("event-report", event.slug),
                 with_field({"reason": "spam"}, name, value))  # fmt: skip


@pytest.mark.parametrize("body", BODIES, ids=lambda body: body[:10] or "empty")
def test_body_that_is_not_an_object(client_for, host, member, event, body):
    row = first_date(event)
    writes = [
        (host, "post", url("event-list")),
        (host, "patch", url("event-detail", event.slug)),
        (host, "patch", url("event-date", event.slug, row.uuid)),
        (member, "put", url("event-date-attendance", event.slug, row.uuid)),
        (member, "post", url("event-report", event.slug)),
    ]

    for user, method, path in writes:
        response = send(client_for(user), method, path, body)
        # An empty body is an empty edit, which changes nothing.
        allowed = {200, 400} if body == "" else {400}
        assert response.status_code in allowed, (path, response.content[:500])
    assert Event.objects.count() == 1


@pytest.mark.parametrize("key", ["\x00", "é" * 10, "{" * 1000])
def test_strange_idempotency_key(client_for, host, key):
    response = client_for(host).post(
        url("event-list"), form(), format="json", HTTP_IDEMPOTENCY_KEY=key
    )

    assert response.status_code == 400


def test_a_form_post_is_not_accepted(client_for, host):
    response = client_for(host).post(url("event-list"), form(), format="multipart")

    assert response.status_code == 415
    assert not Event.objects.exists()


# The schedule is judged as a whole, and in an order: a zone is loaded only
# after the length is checked. So a bad zone meets each other field.
ZONES = ["Mars/Base", "", "../etc/passwd", "America", "Pacific/Kiritimati"]
SCHEDULE_VALUES = {
    "start_date": ["2027-05-02", "2027-04-01", "0001-01-01", "9999-12-31"],
    "start_time": ["14:00", "00:00", None],
    "end_date": ["2027-04-30", "2027-04-01", "2027-08-01", "9999-12-31"],
    "end_time": ["08:00", "23:59", None],
    "repeat": [
        None,
        {},
        {"interval": 1, "weekdays": [5], "until": "2027-04-01"},
        {"interval": 1, "weekdays": [1], "until": "2027-05-29"},
        {"interval": 3, "weekdays": [], "until": None},
    ],
}


@pytest.mark.parametrize("name", SCHEDULE_VALUES)
def test_a_zone_together_with_a_schedule_field(client_for, host, event, name, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1000
    client = client_for(host)

    for zone in ZONES:
        for value in SCHEDULE_VALUES[name]:
            for all_day in (False, True):
                pair = {"timezone": zone, name: value, "all_day": all_day}
                send(client, "post", url("event-list"), json.dumps(form(**pair)))
                send(
                    client,
                    "patch",
                    url("event-detail", event.slug),
                    json.dumps(pair),
                )
