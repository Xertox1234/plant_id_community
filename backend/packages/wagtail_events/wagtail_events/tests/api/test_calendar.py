import uuid
from datetime import date

import pytest
from freezegun import freeze_time
from wagtail_events.recurrence import RepeatRule
from wagtail_events.tests.api.conftest import cancel, first_date, url
from wagtail_events.tests.factories import make_attendance, make_event

pytestmark = pytest.mark.usefixtures("clock")

SATURDAYS = RepeatRule(1, (5,), date(2027, 5, 15))


@pytest.fixture
def event(clock, host):
    """1, 8 and 15 May 2027."""
    return make_event(host, rule=SATURDAYS)


def fetch(client, event, **extra):
    return client.get(url("event-calendar", event.slug), **extra)


def starts(response):
    assert response.status_code == 200, response.content
    return [
        line.split(":")[1][:8]
        for line in response.content.decode().split("\r\n")
        if line.startswith("DTSTART")
    ]


def test_the_download_needs_no_sign_in(client_for, event, settings):
    settings.WAGTAILEVENTS_EVENT_URL_TEMPLATE = "https://example.com/events/{slug}"

    response = fetch(client_for(), event)

    assert starts(response) == ["20270501", "20270508", "20270515"]
    assert response["Content-Type"] == "text/calendar; charset=utf-8"
    assert response["Content-Disposition"] == (
        f'attachment; filename="{event.slug}.ics"'
    )
    assert "Cache-Control" not in response
    assert "Authorization" in response["Vary"]
    body = response.content.decode().replace("\r\n ", "")
    links = [line for line in body.split("\r\n") if line.startswith("URL:")]
    assert links == [
        f"URL:https://example.com/events/{event.slug}?date={row.uuid}"
        for row in event.dates.order_by("starts_at")
    ]


def test_no_url_without_the_setting(client_for, event):
    assert "URL:" not in fetch(client_for(), event).content.decode()


def test_it_holds_nothing_about_people(client_for, host, attendee, event):
    make_attendance(first_date(event), attendee)

    signed_out = fetch(client_for(), event)
    signed_in = fetch(client_for(attendee), event)

    assert signed_in.content == signed_out.content
    assert signed_in["Cache-Control"] == "private, no-store"
    body = signed_out.content.decode()
    for word in ("ATTENDEE", "ORGANIZER", "attendee", "host"):
        assert word not in body


def test_without_a_date_ended_dates_are_left_out(client_for, event):
    cancel(event.dates.order_by("starts_at")[1])

    with freeze_time("2027-05-01 20:00:00"):
        response = fetch(client_for(), event)

    assert starts(response) == ["20270508", "20270515"]
    assert response.content.decode().count("STATUS:CANCELLED") == 1


def test_a_date_that_is_under_way_is_still_there(client_for, event):
    with freeze_time("2027-05-01 16:00:00"):
        assert starts(fetch(client_for(), event))[0] == "20270501"


def test_one_date_may_be_past(client_for, event):
    row = first_date(event)

    with freeze_time("2027-06-01"):
        response = fetch(client_for(), event, data={"date": str(row.uuid)})

    assert starts(response) == ["20270501"]


def test_no_matching_date_is_404(client_for, host, event):
    other = make_event(host)

    for value in (str(first_date(other).uuid), str(uuid.uuid4()), "nonsense", ""):
        response = fetch(client_for(), event, data={"date": value})
        assert response.status_code == 404, value
        assert response["Content-Type"] == "application/json"
        assert response["Cache-Control"] == "private, no-store"
    with freeze_time("2027-06-01"):
        assert fetch(client_for(), event).status_code == 404


def test_removed_event_404(client_for, host, staff, event):
    row = first_date(event)
    event.status = "removed"
    event.save(update_fields=["status"])

    for user in (None, host, staff):
        assert fetch(client_for(user), event).status_code == 404
        response = fetch(client_for(user), event, data={"date": str(row.uuid)})
        assert response.status_code == 404


@pytest.mark.parametrize(
    "accept",
    [
        "text/calendar",
        "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "application/xml",
        "*/*",
    ],
)
def test_any_accept_header_is_answered(client_for, event, accept):
    response = fetch(client_for(), event, HTTP_ACCEPT=accept)

    assert response.status_code == 200
    assert response["Content-Type"] == "text/calendar; charset=utf-8"


def test_a_format_parameter_is_ignored(client_for, event):
    response = fetch(client_for(), event, data={"format": "ics"})

    assert response.status_code == 200
