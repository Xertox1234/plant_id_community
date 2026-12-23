from datetime import date, timedelta

import pytest
from django.contrib.auth import get_user_model
from django.utils import timezone
from wagtail_events.models import Event
from wagtail_events.recurrence import RepeatRule
from wagtail_events.tests.api import hooks
from wagtail_events.tests.api.conftest import (
    cancel,
    first_date,
    url,
    with_cover,
)
from wagtail_events.tests.factories import (
    make_attendance,
    make_category,
    make_event,
)

pytestmark = pytest.mark.usefixtures("clock")

SATURDAYS = RepeatRule(1, (5,), date(2027, 5, 29))


@pytest.fixture
def hidden(settings):
    settings.WAGTAILEVENTS_HIDDEN_USER_IDS = (
        "wagtail_events.tests.api.hooks.hidden_user_ids"
    )
    hooks.HIDDEN.clear()
    yield hooks.HIDDEN
    hooks.HIDDEN.clear()


def get(client, **params):
    response = client.get(url("event-list"), params)
    assert response.status_code == 200, response.content
    return response.json()


def titles(client, **params):
    return [card["event"]["title"] for card in get(client, **params)["results"]]


def test_card_shape(client_for, host, member):
    category = make_category(name="Farmers market", slug="farmers-market")
    event = make_event(host, category=category, address="12 Main St")
    row = first_date(event)
    make_attendance(row, member)

    (card,) = get(client_for(member))["results"]

    assert card == {
        "uuid": str(row.uuid),
        "starts_at": "2027-05-01T15:00:00Z",
        "ends_at": "2027-05-01T19:00:00Z",
        "local_start": "2027-05-01T09:00",
        "local_end": "2027-05-01T13:00",
        "local_date": "2027-05-01",
        "cancelled": False,
        "note": "",
        "attending_count": 1,
        "my_reply": "attending",
        "event": {
            "slug": event.slug,
            "title": "Spring plant market",
            "cover_url": None,
            "category": {"slug": "farmers-market", "name": "Farmers market"},
            "venue_name": "Community hall",
            "city": "Calgary",
            "region": "AB",
            "country": "CA",
            "is_online": False,
            "timezone": "America/Edmonton",
            "all_day": False,
            "status": "live",
            "repeat_text": "",
            "host": {"username": "host", "display_name": "host", "avatar_url": None},
        },
    }


def test_cover_is_an_absolute_rendition_url(client_for, host):
    event = make_event(host)
    image = with_cover(event)

    (card,) = get(client_for())["results"]

    rendition = image.get_rendition("fill-800x450")
    assert card["event"]["cover_url"] == f"http://testserver{rendition.url}"


def test_cover_with_a_lost_file_is_left_out(client_for, host):
    event = make_event(host)
    image = with_cover(event, rendered=False)
    image.file.storage.delete(image.file.name)

    (card,) = get(client_for())["results"]

    assert card["event"]["cover_url"] is None


@pytest.mark.parametrize(
    ("interval", "weekdays", "text"),
    [
        (1, (5,), "Every Saturday until May 29, 2027"),
        (2, (5,), "Every other Saturday until May 29, 2027"),
        (1, (5, 6), "Every Saturday and Sunday until May 29, 2027"),
        (1, (2, 4, 5), "Every Wednesday, Friday and Saturday until May 29, 2027"),
    ],
)
def test_repeat_text(client_for, host, interval, weekdays, text):
    make_event(host, rule=RepeatRule(interval, weekdays, date(2027, 5, 29)))

    assert get(client_for())["results"][0]["event"]["repeat_text"] == text


def test_online_event(client_for, host):
    make_event(
        host,
        venue_name="",
        city="",
        region="",
        country="",
        online_url="https://example.com/live",
    )

    assert get(client_for())["results"][0]["event"]["is_online"] is True


def test_upcoming_is_by_start_and_past_is_newest_first(client_for, host):
    for title, start in [
        ("later", "2027-05-08T09:00"),
        ("soon", "2027-05-01T09:00"),
        ("old", "2027-03-01T09:00"),
        ("recent", "2027-04-10T09:00"),
    ]:
        make_event(host, title=title, start=start)
    client = client_for()

    assert titles(client) == ["soon", "later"]
    assert titles(client, when="upcoming") == ["soon", "later"]
    assert titles(client, when="past") == ["recent", "old"]


def test_multi_day_event_in_progress_is_upcoming(client_for, host):
    make_event(host, title="sale", start="2027-04-18T09:00", hours=24 * 10)
    client = client_for()

    assert titles(client) == ["sale"]
    assert titles(client, when="past") == []


def test_weekly_event_appears_once_per_date(client_for, host):
    make_event(host, rule=SATURDAYS)

    cards = get(client_for())["results"]

    assert [card["local_date"] for card in cards] == [
        "2027-05-01",
        "2027-05-08",
        "2027-05-15",
        "2027-05-22",
        "2027-05-29",
    ]


def test_cancelled_dates_hidden_from_upcoming_but_shown_in_attending(
    client_for, host, member
):
    event = make_event(host, rule=SATURDAYS)
    row = first_date(event)
    make_attendance(row, member)
    cancel(row)
    client = client_for(member)

    assert "2027-05-01" not in [c["local_date"] for c in get(client)["results"]]
    (card,) = get(client, mine="attending")["results"]
    assert (card["local_date"], card["cancelled"]) == ("2027-05-01", True)


def test_cancelled_dates_hidden_from_past_but_shown_when_hosting(client_for, host):
    cancel(first_date(make_event(host, start="2027-04-10T09:00")))
    client = client_for(host)

    assert titles(client, when="past") == []
    (card,) = get(client, mine="hosting", when="past")["results"]
    assert card["cancelled"] is True


def test_removed_event_hidden_everywhere(client_for, host, member):
    for start in ("2027-05-01T09:00", "2027-04-10T09:00"):
        event = make_event(host, start=start, status=Event.REMOVED)
        make_attendance(first_date(event), member)

    for user in (None, member, host):
        client = client_for(user)
        assert titles(client) == []
        assert titles(client, when="past") == []
    assert titles(client_for(member), mine="attending") == []
    assert titles(client_for(host), mine="hosting") == []
    assert titles(client_for(host), mine="hosting", when="past") == []


def test_category_filter(client_for, host):
    make_event(host, title="market")
    make_event(host, title="promo", category=make_category(slug="store-promo"))
    client = client_for()

    assert titles(client, category="store-promo") == ["promo"]
    assert titles(client, category="no-such-category") == []


def test_event_filter_reaches_every_date_of_the_event_page(
    client_for, host, member, hidden
):
    """A blocked host's page is open, cancelled dates and all, so this is too."""
    everyday = RepeatRule(1, tuple(range(7)), date(2027, 7, 31))
    event = make_event(host, start="2027-04-10T09:00", rule=everyday)
    make_event(host, title="another")
    cancel(event.dates.get(local_date=date(2027, 4, 25)))
    hidden.add(host.pk)
    client = client_for(member)
    page = client.get(url("event-detail", event.slug)).json()

    pages = walk(client, f"{url('event-list')}?event={event.slug}", "next")
    cards = [card for page in pages for card in page["results"]]

    assert len(cards) == page["upcoming_dates_count"] == 103
    assert [c["uuid"] for c in cards[:60]] == [
        row["uuid"] for row in page["upcoming_dates"]
    ]
    assert sum(card["cancelled"] for card in cards) == 1
    assert len({card["uuid"] for card in cards}) == 103
    past = get(client, event=event.slug, when="past")["results"]
    assert [c["uuid"] for c in past] == [row["uuid"] for row in page["past_dates"]]


def test_event_filter_shows_a_cancelled_event_and_no_removed_one(client_for, host):
    cancelled = make_event(host, title="cancelled", status=Event.CANCELLED)
    cancel(first_date(cancelled))
    removed = make_event(host, status=Event.REMOVED)
    client = client_for()

    assert titles(client, event=cancelled.slug) == ["cancelled"]
    # Like a category nobody has made.
    assert titles(client, event=removed.slug) == []
    assert titles(client, event="no-such-event") == []


def test_event_filter_combines_with_mine(client_for, host, member):
    event = make_event(host, title="wanted", rule=SATURDAYS)
    make_attendance(first_date(event), member)
    make_attendance(first_date(make_event(host, title="other")), member)

    cards = get(client_for(member), event=event.slug, mine="attending")["results"]

    assert [card["local_date"] for card in cards] == ["2027-05-01"]


def test_city_filter_matches_any_spelling(client_for, host):
    make_event(host, title="one", city="Montréal", region="QC")
    make_event(host, title="two", city="  MONTREAL ", region="QC")
    make_event(host, title="three", city="Calgary")

    assert sorted(titles(client_for(), city="CA|QC|montreal")) == ["one", "two"]


def test_mine_requires_sign_in(client_for, db):
    for mine in ("attending", "hosting"):
        response = client_for().get(url("event-list"), {"mine": mine})
        assert response.status_code == 401


def test_mine_combines_with_the_other_filters(client_for, host, member):
    promo = make_category(slug="store-promo")
    wanted = make_event(
        member, title="wanted", start="2027-04-10T09:00", category=promo
    )
    make_event(member, title="upcoming", category=promo)
    make_event(member, title="market", start="2027-04-10T09:00")
    make_event(
        member,
        title="elsewhere",
        start="2027-04-10T09:00",
        category=promo,
        city="Edmonton",
    )
    other = make_event(host, title="not mine", start="2027-04-10T09:00", category=promo)
    make_attendance(first_date(wanted), host)
    make_attendance(first_date(other), member, status="not_attending")
    filters = {"when": "past", "category": "store-promo", "city": "CA|AB|calgary"}

    assert titles(client_for(member), mine="hosting", **filters) == ["wanted"]
    assert titles(client_for(host), mine="attending", **filters) == ["wanted"]
    assert titles(client_for(member), mine="attending", **filters) == []


def test_hidden_users_events_left_out(client_for, host, member, hidden):
    event = make_event(host, title="hidden")
    make_event(member, title="shown")
    make_event(None, title="nobody's", start="2027-05-02T09:00")
    make_attendance(first_date(event), member)
    make_attendance(first_date(event), host)
    hidden.add(host.pk)
    client = client_for(member)

    assert titles(client) == ["shown", "nobody's"]
    (card,) = get(client, mine="attending")["results"]
    assert (card["event"]["title"], card["attending_count"]) == ("hidden", 2)
    # Signed out, there is nobody to hide from, so the host is not asked.
    assert "hidden" in titles(client_for())


def test_local_times_use_the_event_zone(client_for, host):
    make_event(host, start="2027-05-01T09:00", tz="America/Toronto")

    (card,) = get(client_for())["results"]

    assert card["starts_at"] == "2027-05-01T13:00:00Z"
    assert card["local_start"] == "2027-05-01T09:00"
    assert card["local_end"] == "2027-05-01T13:00"


def test_all_day_local_end_is_the_midnight_after_the_last_day(client_for, host):
    make_event(host, start="2027-05-01T00:00", hours=48, all_day=True)

    (card,) = get(client_for())["results"]

    assert card["local_start"] == "2027-05-01T00:00"
    assert card["local_end"] == "2027-05-03T00:00"


def walk(client, link, direction):
    pages = []
    while link:
        response = client.get(link)
        assert response.status_code == 200, response.content
        pages.append(response.json())
        link = pages[-1][direction]
    return pages


@pytest.mark.parametrize("when", ["upcoming", "past"])
def test_cursor_pages_do_not_repeat_dates_with_equal_starts(client_for, host, when):
    start = "2027-05-01T09:00" if when == "upcoming" else "2027-04-10T09:00"
    events = [make_event(host, start=start) for _ in range(45)]
    expected = {str(first_date(event).uuid) for event in events}
    client = client_for()

    forward = walk(client, f"{url('event-list')}?when={when}", "next")
    back = walk(client, forward[-1]["previous"], "previous")

    def uuids(pages):
        return [card["uuid"] for page in pages for card in page["results"]]

    assert [len(page["results"]) for page in forward] == [20, 20, 5]
    assert sorted(uuids(forward)) == sorted(expected)
    assert uuids(reversed(back)) == uuids(forward[:-1])


def cursor(text):
    from base64 import b64encode

    return b64encode(text.encode()).decode()


@pytest.mark.parametrize(
    "value",
    [
        "not base64!",
        cursor("not json"),
        cursor("[1]"),
        cursor('{"o":["starts_at","id"],"p":["2027-05-01T00:00:00+00:00"]}'),
        cursor('{"o":["starts_at","id"],"p":["soon",1]}'),
        cursor('{"o":["starts_at","id"],"p":["2027-05-01T00:00:00",1]}'),
        cursor('{"o":["starts_at","id"],"p":["2027-13-01T00:00:00+00:00",1]}'),
        cursor('{"o":["starts_at","id"],"p":["9999-12-31T23:00:00-10:00",1]}'),
        cursor('{"o":["starts_at","id"],"p":["2027-05-01T00:00:00+00:00",1e999]}'),
        cursor(
            '{"o":["starts_at","id"],"p":["2027-05-01T00:00:00+00:00",'
            "99999999999999999999]}"
        ),
        cursor('{"o":["starts_at","id"],"p":["2027-05-01T00:00:00+00:00",null]}'),
        cursor('{"o":["starts_at","id"],"r":7}'),
        # A cursor from the past list, used on the upcoming one.
        cursor('{"o":["-starts_at","-id"],"p":["2027-05-01T00:00:00+00:00",1]}'),
    ],
)
def test_a_bad_cursor_is_404(client_for, host, value):
    make_event(host)

    response = client_for().get(url("event-list"), {"cursor": value})

    assert response.status_code == 404


@pytest.mark.parametrize(
    "params",
    [
        {"when": "soon"},
        {"mine": "everything"},
        {"category": "not a slug"},
        {"category": "a\x00b"},
        {"event": "not a slug"},
        {"event": "a\x00b"},
        {"city": "a\x00b"},
        {"city": "x" * 256},
    ],
)
def test_bad_filter_values_are_400(client_for, member, params):
    response = client_for(member).get(url("event-list"), params)

    assert response.status_code == 400
    assert response["Cache-Control"] == "private, no-store"


def build_listed(count, viewer):
    """``count`` dates, each with its own event, host, cover and reply."""
    start = timezone.now() + timedelta(days=10)
    for number in range(count):
        host = get_user_model().objects.create_user(username=f"host-{number}")
        event = make_event(host, start=start.strftime("%Y-%m-%dT09:00"))
        with_cover(event)
        make_attendance(first_date(event), viewer)


@pytest.mark.parametrize("count", [5, 20])
def test_list_query_count(client_for, member, hidden, count, django_assert_num_queries):
    build_listed(count, member)
    client = client_for(member)

    # 1: the dates, joined to event, category and host, with count and reply
    # 2: their covers
    # 3: the covers' renditions
    with django_assert_num_queries(3):
        cards = get(client)["results"]

    assert len(cards) == count
    assert all(card["event"]["cover_url"] for card in cards)


def test_only_attending_replies_are_counted(client_for, host, member):
    row = first_date(make_event(host))
    make_attendance(row, member)
    make_attendance(row, host, status="not_attending")

    (card,) = get(client_for(member))["results"]

    assert card["attending_count"] == 1
