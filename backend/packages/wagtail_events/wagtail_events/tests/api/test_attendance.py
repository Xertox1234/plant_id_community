import pytest
from wagtail_events.models import Attendance, Event
from wagtail_events.tests.api.conftest import (
    CAN_CREATE,
    cancel,
    first_date,
    invalid_shape,
    refused,
    url,
)
from wagtail_events.tests.factories import make_attendance, make_event

pytestmark = pytest.mark.usefixtures("clock")


@pytest.fixture
def event(host):
    return make_event(host)


def attendance(event):
    return url("event-date-attendance", event.slug, first_date(event).uuid)


def reply(client, event, status="attending"):
    return client.put(attendance(event), {"status": status}, format="json")


def test_reply_then_change_then_clear(client_for, event, host, member):
    make_attendance(first_date(event), host)
    client = client_for(member)

    response = reply(client, event)
    assert response.status_code == 200, response.content
    assert response.json() == {"attending_count": 2, "my_reply": "attending"}
    assert response["Cache-Control"] == "private, no-store"

    changed = reply(client, event, "not_attending")
    assert changed.json() == {"attending_count": 1, "my_reply": "not_attending"}

    cleared = client.delete(attendance(event))
    assert cleared.status_code == 200
    assert cleared.json() == {"attending_count": 1, "my_reply": None}
    assert cleared["Cache-Control"] == "private, no-store"
    assert Attendance.objects.count() == 1


def test_reply_needs_no_creation_permission(client_for, event, member, settings):
    settings.WAGTAILEVENTS_CAN_CREATE = CAN_CREATE

    assert reply(client_for(member), event).status_code == 200


def test_reply_signed_out_401(client_for, event):
    assert reply(client_for(), event).status_code == 401
    assert client_for().delete(attendance(event)).status_code == 401
    assert not Attendance.objects.exists()


def test_reply_to_cancelled_date_409(client_for, event, member):
    cancel(first_date(event))
    client = client_for(member)

    refused(reply(client, event), 409, "date_cancelled")
    refused(client.delete(attendance(event)), 409, "date_cancelled")


def test_reply_to_cancelled_event_409(client_for, event, member):
    Event.objects.update(status=Event.CANCELLED)

    refused(reply(client_for(member), event), 409, "not_live")


def test_reply_to_a_date_that_is_over_409(client_for, event, member, clock):
    clock.move_to("2027-06-01")

    refused(reply(client_for(member), event), 409, "date_over")


def test_reply_twice_is_one_row(client_for, event, member):
    client = client_for(member)
    reply(client, event)

    response = reply(client, event)

    assert response.json() == {"attending_count": 1, "my_reply": "attending"}
    assert Attendance.objects.count() == 1


def test_unknown_status_400(client_for, event, member):
    refused(reply(client_for(member), event, "maybe"), 400, "invalid", "status")


@pytest.mark.parametrize("status", [None, [], {}])
def test_status_of_the_wrong_type_400(client_for, event, member, status):
    invalid_shape(reply(client_for(member), event, status), "status")
