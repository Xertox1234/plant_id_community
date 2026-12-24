import pytest
from django.contrib.auth import get_user_model
from wagtail_events.models import Event
from wagtail_events.tests.api import hooks
from wagtail_events.tests.api.conftest import cancel, first_date, url
from wagtail_events.tests.factories import make_category, make_event

pytestmark = pytest.mark.usefixtures("clock")


def get(client):
    response = client.get(url("event-options"))
    assert response.status_code == 200, response.content
    return response.json()


def test_options_lists_categories_and_places(client_for, db):
    make_category(name="Other", slug="other", order=2)
    make_category(name="Market", slug="market", order=1)

    body = get(client_for())

    assert set(body) == {
        "can_create",
        "has_hosted",
        "categories",
        "countries",
        "cities",
    }
    assert body["categories"] == [
        {"slug": "market", "name": "Market"},
        {"slug": "other", "name": "Other"},
    ]
    assert [c["code"] for c in body["countries"]] == ["CA", "US", "MX"]
    assert body["countries"][0]["name"] == "Canada"
    assert {"code": "AB", "name": "Alberta"} in body["countries"][0]["regions"]
    assert body["cities"] == []


def test_can_create_follows_the_setting(client_for, member, settings):
    assert get(client_for(member))["can_create"] is True

    settings.WAGTAILEVENTS_CAN_CREATE = "wagtail_events.tests.api.hooks.can_create"
    premium = get_user_model().objects.create_user(username="premium")
    assert get(client_for(member))["can_create"] is False
    assert get(client_for(premium))["can_create"] is True


def test_can_create_false_when_signed_out(client_for, db, settings):
    assert get(client_for())["can_create"] is False
    settings.WAGTAILEVENTS_CAN_CREATE = "wagtail_events.tests.api.hooks.can_create"
    assert get(client_for())["can_create"] is False


def test_has_hosted_outlives_the_right_to_create(client_for, host, member, settings):
    settings.WAGTAILEVENTS_CAN_CREATE = "wagtail_events.tests.api.hooks.can_create"
    event = make_event(host, start="2027-04-10T09:00", status=Event.CANCELLED)
    make_event(None)

    lapsed = get(client_for(host))
    assert (lapsed["can_create"], lapsed["has_hosted"]) == (False, True)
    assert get(client_for(member))["has_hosted"] is False
    assert get(client_for())["has_hosted"] is False

    # One they may no longer open does not count.
    Event.objects.filter(pk=event.pk).update(status=Event.REMOVED)
    assert get(client_for(host))["has_hosted"] is False


def labels(client):
    return sorted(city["label"] for city in get(client)["cities"])


def test_only_cities_with_the_same_label_name_their_region(client_for, host):
    make_event(host, city="Springfield", region="IL", country="US")
    make_event(host, city="Springfield", region="MO", country="US")
    make_event(host, city="Calgary")

    assert labels(client_for()) == ["Calgary", "Springfield, IL", "Springfield, MO"]


def test_labels_that_differ_only_by_case_name_their_region(client_for, host):
    make_event(host, city="Springfield", region="IL", country="US")
    make_event(host, city="springfield", region="MO", country="US")

    assert labels(client_for()) == ["Springfield, IL", "springfield, MO"]


def test_same_label_and_region_code_also_name_the_country(client_for, host):
    # No two regions share a code today, so this writes one that is not listed.
    make_event(host, city="Springfield", region="IL", country="US")
    make_event(host, city="Springfield", region="IL", country="CA")
    make_event(host, city="Springfield", region="MO", country="US")

    assert labels(client_for()) == [
        "Springfield, IL, CA",
        "Springfield, IL, US",
        "Springfield, MO",
    ]


def test_cities_use_the_most_common_spelling_and_most_dates_first(client_for, host):
    # The busiest city sorts last by name, and its common spelling sorts after
    # the rare one, so neither alphabetical order can pass for a count.
    for city in ("Red Deer", "red deer", "red deer"):
        make_event(host, city=city)
    make_event(host, city="Calgary")

    assert get(client_for())["cities"] == [
        {"key": "CA|AB|red deer", "label": "red deer"},
        {"key": "CA|AB|calgary", "label": "Calgary"},
    ]


def test_cities_count_only_live_upcoming_dates_in_a_place(client_for, host):
    make_event(host, city="Past", start="2027-04-10T09:00")
    make_event(host, city="Gone", status=Event.REMOVED)
    make_event(host, city="Off", status=Event.CANCELLED)
    cancel(first_date(make_event(host, city="Skipped")))
    make_event(
        host,
        venue_name="",
        city="",
        region="",
        country="",
        online_url="https://example.com",
    )
    make_event(host, city="Running", start="2027-04-19T09:00", hours=72)

    assert [c["label"] for c in get(client_for())["cities"]] == ["Running"]


def test_cities_are_capped_at_50(client_for, host):
    for number in range(50):
        make_event(host, city=f"Town {number:02}")
    # Last by name, first by dates: the cap must keep it.
    for _ in range(2):
        make_event(host, city="Zama")

    cities = get(client_for())["cities"]

    assert len(cities) == 50
    assert cities[0]["label"] == "Zama"
    assert "Town 49" not in [city["label"] for city in cities]


def test_hidden_users_cities_left_out(client_for, host, member, settings):
    settings.WAGTAILEVENTS_HIDDEN_USER_IDS = (
        "wagtail_events.tests.api.hooks.hidden_user_ids"
    )
    make_event(host, city="Hidden")
    make_event(member, city="Shown")
    make_event(None, city="Orphan")
    hooks.HIDDEN.add(host.pk)
    try:
        body = get(client_for(member))
    finally:
        hooks.HIDDEN.clear()

    assert sorted(c["label"] for c in body["cities"]) == ["Orphan", "Shown"]
