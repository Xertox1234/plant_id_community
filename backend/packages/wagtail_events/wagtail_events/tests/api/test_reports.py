import pytest
from wagtail_events.models import Event, EventReport
from wagtail_events.tests.api.conftest import (
    CAN_CREATE,
    invalid_shape,
    refused,
    url,
)
from wagtail_events.tests.factories import make_event

pytestmark = pytest.mark.usefixtures("clock")


@pytest.fixture
def event(host):
    return make_event(host)


def report(client, event, body=None):
    if body is None:
        body = {"reason": "spam", "detail": "An advert."}
    return client.post(url("event-report", event.slug), body, format="json")


def test_report_once(client_for, event, member):
    client = client_for(member)

    first = report(client, event)
    again = report(client, event, {"reason": "unsafe", "detail": "Changed."})

    assert (first.status_code, again.status_code) == (201, 200), again.content
    assert first.json() == again.json() == {"reported": True}
    assert first["Cache-Control"] == again["Cache-Control"] == "private, no-store"
    row = EventReport.objects.get()
    assert (row.reason, row.detail, row.reporter) == ("spam", "An advert.", member)


def test_detail_is_optional(client_for, event, member):
    assert report(client_for(member), event, {"reason": "other"}).status_code == 201


def test_report_does_not_hide_the_event(client_for, event, member):
    report(client_for(member), event)

    page = client_for().get(url("event-detail", event.slug))
    assert page.status_code == 200
    assert len(client_for().get(url("event-list")).json()["results"]) == 1


def test_report_a_cancelled_event(client_for, event, member):
    Event.objects.update(status=Event.CANCELLED)

    assert report(client_for(member), event).status_code == 201


def test_report_needs_no_creation_permission(client_for, event, member, settings):
    settings.WAGTAILEVENTS_CAN_CREATE = CAN_CREATE

    assert report(client_for(member), event).status_code == 201


def test_report_signed_out_401(client_for, event):
    assert report(client_for(), event).status_code == 401
    assert not EventReport.objects.exists()


def test_host_cannot_report_their_own_event(client_for, event, host):
    refused(report(client_for(host), event), 400, "own_event")
    assert not EventReport.objects.exists()


def test_report_bad_reason_400(client_for, event, member):
    response = report(client_for(member), event, {"reason": "boring"})

    refused(response, 400, "invalid", "reason")


def test_report_detail_too_long_400(client_for, event, member):
    body = {"reason": "spam", "detail": "x" * 1001}

    refused(report(client_for(member), event, body), 400, "invalid", "detail")


@pytest.mark.parametrize(
    ("body", "field"),
    [
        ({}, "reason"),
        ({"reason": None}, "reason"),
        ({"reason": "spam", "detail": []}, "detail"),
        ([], "non_field_errors"),
    ],
)
def test_report_of_the_wrong_shape_400(client_for, event, member, body, field):
    invalid_shape(report(client_for(member), event, body), field)
