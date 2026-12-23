"""MEMBER_SELECT_RELATED: what the host's member card reads comes with the
member, wherever hosts or attendees are loaded."""

import pytest
from django.contrib.auth import get_user_model
from wagtail_events.conf import get_setting
from wagtail_events.tests.factories import make_attendance, make_event

from .conftest import first_date, url

pytestmark = pytest.mark.django_db

# Wagtail's own one-to-one from the user, so any Wagtail host has it.
RELATION = "wagtail_userprofile"
LOADED: list[bool] = []


def card(user, request):
    LOADED.append(getattr(type(user), RELATION).is_cached(user))
    return {}


def test_nothing_extra_is_joined_by_default():
    assert get_setting("MEMBER_SELECT_RELATED") == []


@pytest.mark.parametrize("route", ["list", "detail", "attendees"])
def test_members_arrive_with_their_relations(route, settings, client_for, member):
    settings.WAGTAILEVENTS_MEMBER_CARD = f"{__name__}.card"
    settings.WAGTAILEVENTS_MEMBER_SELECT_RELATED = [RELATION]
    host = get_user_model().objects.create_user(username="host")
    event = make_event(host, start="2099-05-01T09:00")
    make_attendance(first_date(event), member)
    urls = {
        "list": url("event-list"),
        "detail": url("event-detail", event.slug),
        "attendees": url("event-date-attendees", event.slug, first_date(event).uuid),
    }
    LOADED.clear()

    assert client_for(member).get(urls[route]).status_code == 200

    assert LOADED == [True]
