import uuid
from datetime import date

import pytest
from django.contrib.auth import get_user_model
from wagtail_events.models import Event, EventDate
from wagtail_events.tests.api.conftest import (
    CAN_CREATE,
    first_date,
    form,
    invalid_shape,
    refused,
    url,
)
from wagtail_events.tests.factories import make_event

pytestmark = pytest.mark.usefixtures("clock")

SATURDAYS = {"interval": 1, "weekdays": [5], "until": "2027-05-29"}
KEY = "0b0f6c1e-8a53-4a1e-9d36-2f6b0d7f3a10"


def create(client, body, **headers):
    return client.post(url("event-list"), body, format="json", headers=headers)


def test_create_returns_the_event_page(client_for, host):
    response = create(client_for(host), form(description="Bring a bag."))

    assert response.status_code == 201, response.content
    assert response["Cache-Control"] == "private, no-store"
    event = Event.objects.get()
    body = response.json()
    assert body == client_for(host).get(url("event-detail", event.slug)).json()
    assert body["can_edit"] is True
    assert body["description"] == "Bring a bag."
    assert (body["start_date"], body["start_time"]) == ("2027-05-01", "09:00")
    assert (body["end_date"], body["end_time"]) == ("2027-05-01", "13:00")
    assert first_date(event).starts_at.isoformat() == "2027-05-01T15:00:00+00:00"
    assert event.host == host


def test_create_a_repeating_event(client_for, host):
    response = create(client_for(host), form(repeat=SATURDAYS))

    assert response.status_code == 201, response.content
    assert response.json()["repeat"] == SATURDAYS
    assert EventDate.objects.count() == 5


def test_member_without_permission_403(client_for, host, settings):
    settings.WAGTAILEVENTS_CAN_CREATE = CAN_CREATE

    response = create(client_for(host), form())

    assert response.status_code == 403
    assert response["Cache-Control"] == "private, no-store"
    assert not Event.objects.exists()


def test_member_the_host_allows_can_create(client_for, settings, db):
    settings.WAGTAILEVENTS_CAN_CREATE = CAN_CREATE
    premium = get_user_model().objects.create_user(username="premium")

    assert create(client_for(premium), form()).status_code == 201


def test_signed_out_401(client_for, db):
    response = create(client_for(), form())

    assert response.status_code == 401
    assert response["Cache-Control"] == "private, no-store"
    assert not Event.objects.exists()


def test_retry_with_same_key_creates_one_event(client_for, host):
    client = client_for(host)
    first = create(client, form(), **{"Idempotency-Key": KEY})

    again = create(client, form(title="Another"), **{"Idempotency-Key": KEY})

    assert (first.status_code, again.status_code) == (201, 200), again.content
    assert again.json() == first.json()
    assert Event.objects.get().client_key == uuid.UUID(KEY)


@pytest.mark.parametrize(
    "body", [{}, [], "x", {"title": None, "start_date": "nope", "timezone": []}]
)
def test_retry_is_answered_whatever_the_new_body_says(client_for, host, body):
    client = client_for(host)
    create(client, form(), **{"Idempotency-Key": KEY})

    again = create(client, body, **{"Idempotency-Key": KEY})

    assert again.status_code == 200, again.content
    assert again.json()["slug"] == Event.objects.get().slug


def test_retry_after_the_event_was_removed_409(client_for, host):
    client = client_for(host)
    create(client, form(), **{"Idempotency-Key": KEY})
    Event.objects.update(status=Event.REMOVED)

    refused(create(client, form(), **{"Idempotency-Key": KEY}), 409, "not_live")
    assert Event.objects.count() == 1


def test_the_same_key_from_another_member_is_another_event(client_for, host, member):
    create(client_for(host), form(), **{"Idempotency-Key": KEY})

    response = create(client_for(member), form(), **{"Idempotency-Key": KEY})

    assert response.status_code == 201
    assert Event.objects.count() == 2


@pytest.mark.parametrize("key", ["abc", "", "1" * 5000])
def test_non_uuid_key_400(client_for, host, key):
    response = create(client_for(host), form(), **{"Idempotency-Key": key})

    invalid_shape(response, "Idempotency-Key")
    assert not Event.objects.exists()


def test_daily_limit_429(client_for, host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    client = client_for(host)
    create(client, form())

    refused(create(client, form()), 429, "daily_limit")


def test_a_rejected_form_does_not_use_the_daily_limit(client_for, host, settings):
    settings.WAGTAILEVENTS_CREATE_DAILY_LIMIT = 1
    client = client_for(host)

    assert create(client, form(title=None)).status_code == 400
    assert create(client, form(city="")).status_code == 400
    assert create(client, form()).status_code == 201


def test_region_must_belong_to_country_400(client_for, host):
    response = create(client_for(host), form(region="AB", country="US"))

    refused(response, 400, "invalid", "region")


@pytest.mark.parametrize("missing", ["city", "region", "country"])
def test_venue_needs_city_region_country(client_for, host, missing):
    response = create(client_for(host), form(**{missing: ""}))

    refused(response, 400, "invalid", missing)


@pytest.mark.parametrize("field", ["online_url", "external_url"])
def test_javascript_url_400(client_for, host, field):
    response = create(client_for(host), form(**{field: "javascript:alert(1)"}))

    refused(response, 400, "invalid", field)


@pytest.mark.parametrize(
    ("changes", "code", "field"),
    [
        ({"start_date": "2020-05-01"}, "in_past", "start_date"),
        ({"start_date": "0001-01-01"}, "in_past", "start_date"),
        ({"start_date": "9999-12-31"}, "too_far_ahead", "start_date"),
        (
            {"start_date": "2027-04-01", "end_date": "2027-04-01"},
            "in_past",
            "end_date",
        ),
        ({"end_time": "08:00"}, "end_before_start", "end_time"),
        # 06:00 in Edmonton, so 01:00 to 05:00 today is over.
        (
            {"start_date": "2027-04-20", "end_date": "2027-04-20",
             "start_time": "01:00", "end_time": "05:00"},
            "in_past",
            "end_time",
        ),
        ({"end_date": "2027-04-30"}, "end_before_start", "end_date"),
        ({"end_date": "2027-08-01"}, "too_long", "end_date"),
        ({"end_date": "9999-12-31"}, "too_long", "end_date"),
        (
            {"all_day": True, "end_date": "9999-12-31"},
            "too_far_ahead",
            "end_date",
        ),
        ({"timezone": "Mars/Base"}, "unknown_timezone", "timezone"),
        ({"timezone": ""}, "unknown_timezone", "timezone"),
        (
            {"repeat": {"interval": 1, "weekdays": [5]}},
            "repeat_end_missing",
            "repeat.until",
        ),
        (
            {"repeat": {**SATURDAYS, "until": "2029-05-29"}},
            "repeat_too_long",
            "repeat.until",
        ),
        (
            {"repeat": {**SATURDAYS, "until": "2027-04-01"}},
            "end_before_start",
            "repeat.until",
        ),
        (
            {"repeat": {**SATURDAYS, "weekdays": [1]}},
            "first_date_not_in_rule",
            "start_date",
        ),
        ({"repeat": {**SATURDAYS, "interval": 3}}, "invalid", "repeat.interval"),
        ({"repeat": {**SATURDAYS, "weekdays": []}}, "invalid", "repeat.weekdays"),
        ({"repeat": {**SATURDAYS, "weekdays": [7]}}, "invalid", "repeat.weekdays"),
        ({"venue_name": "", "city": "", "region": "", "country": ""}, "invalid",
         "venue_name"),
        ({"title": ""}, "invalid", "title"),
        ({"title": "x" * 121}, "invalid", "title"),
        ({"description": "x" * 10_001}, "invalid", "description"),
        ({"start_time": None}, "required", "start_time"),
        ({"end_time": None}, "required", "end_time"),
    ],
)  # fmt: skip
def test_schedule_error_names_its_field(client_for, host, changes, code, field):
    refused(create(client_for(host), form(**changes)), 400, code, field)
    assert not Event.objects.exists()


@pytest.mark.parametrize(
    "name", ["title", "category", "timezone", "start_date", "end_date"]
)
def test_required_fields(client_for, host, name):
    body = form()
    del body[name]

    invalid_shape(create(client_for(host), body), name)


def test_unknown_category_400(client_for, host):
    invalid_shape(create(client_for(host), form(category="nope")), "category")


@pytest.mark.parametrize("times", [{}, {"start_time": None, "end_time": None}])
def test_all_day_event_covers_the_last_day(client_for, host, times):
    body = form(all_day=True, end_date="2027-05-02")
    del body["start_time"], body["end_time"]

    response = create(client_for(host), {**body, **times})

    assert response.status_code == 201, response.content
    event = Event.objects.get()
    assert (event.first_start, event.first_end) == (
        "2027-05-01T00:00",
        "2027-05-03T00:00",
    )
    page = response.json()
    assert (page["start_date"], page["end_date"]) == ("2027-05-01", "2027-05-02")
    assert (page["start_time"], page["end_time"]) == (None, None)
    assert first_date(event).local_date == date(2027, 5, 1)


def test_an_old_series_has_no_past_dates(client_for, host):
    """Every Saturday since ten weeks ago: nobody came to those."""
    client = client_for(host)
    repeat = {"interval": 1, "weekdays": [5], "until": "2027-05-08"}
    body = form(start_date="2027-02-06", end_date="2027-02-06", repeat=repeat)

    page = create(client, body)

    assert page.status_code == 201, page.content
    page = page.json()
    assert page["past_dates"] == []
    assert client.get(url("event-list"), {"when": "past"}).json()["results"] == []
    upcoming = client.get(url("event-list")).json()["results"]
    days = ["2027-04-24", "2027-05-01", "2027-05-08"]
    assert [card["local_date"] for card in upcoming] == days
    assert [row["local_date"] for row in page["upcoming_dates"]] == days
    assert page["start_date"] == "2027-02-06"


def test_all_day_ignores_times(client_for, host):
    response = create(client_for(host), form(all_day=True))

    assert response.status_code == 201, response.content
    assert Event.objects.get().first_end == "2027-05-02T00:00"


def test_sent_times_keep_no_zone(client_for, host):
    response = create(
        client_for(host), form(start_time="09:00+02:00", end_time="13:00Z")
    )

    assert response.status_code == 201, response.content
    assert response.json()["start_time"] == "09:00"


def test_fields_the_form_does_not_take_are_ignored(client_for, host):
    other = make_event(host)

    response = create(
        client_for(host), form(slug=other.slug, status="removed", host=999)
    )

    assert response.status_code == 201, response.content
    event = Event.objects.exclude(pk=other.pk).get()
    assert (event.status, event.host) == (Event.LIVE, host)
    assert event.slug != other.slug
