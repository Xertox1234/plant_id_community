"""The event on its forum topic, at the real URL."""

from datetime import date

import pytest
from apps.events_host.models import EventThread
from apps.events_host.topics import TopicDetailView
from apps.forum_host.api import TopicDetailView as ThrottledTopicDetailView
from django.db import connection
from django.test import override_settings
from django.test.utils import CaptureQueriesContext
from drf_spectacular.generators import SchemaGenerator
from freezegun import freeze_time
from rest_framework.test import APIRequestFactory, force_authenticate
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail_events.api.serializers import (
    EventDateSerializer,
    EventSummarySerializer,
)
from wagtail_events.recurrence import RepeatRule
from wagtail_events.services import (
    cancel_date,
    cancel_event,
    remove_event,
    restore_date,
    restore_event,
    update_event,
)
from wagtail_events.tests.factories import event_data, make_attendance, make_event
from wagtail_forum.api.views import TopicDetailView as PackageTopicDetailView
from wagtail_forum.models import ForumProfile, Topic, UserBlock
from wagtail_forum.tests.factories import make_forum

pytestmark = pytest.mark.django_db

# Saturdays: May 1, 8, 15 and 22, 2027. The clock says April 20.
WEEKLY = RepeatRule(1, (5,), date(2027, 5, 22))


@pytest.fixture
def host(make_user):
    return make_user("host")


@pytest.fixture
def topic(host):
    return make_topic(host)


def make_topic(author, **fields):
    board = make_forum(name="Meetups", slug="meetups")
    values = {"title": "Market", "slug": "market", "live": True, **fields}
    return Topic.objects.create(board=board, author=author, **values)


def link(topic, event):
    EventThread.objects.create(event=event, topic=topic)
    return event


def url(topic):
    return f"/api/v1/forum/topics/{topic.pk}/"


def event_on(topic, client):
    response = client.get(url(topic))
    assert response.status_code == 200, response.content
    return response.json()["event"]


def rows(event):
    return list(event.dates.order_by("starts_at"))


def uuid_of(row):
    return str(row.uuid)


def add_cover(event):
    event.cover = get_image_model().objects.create(
        title="cover", file=get_test_image_file()
    )
    event.save(update_fields=["cover"])


# --- Topics without an event -------------------------------------------------


@pytest.mark.parametrize("signed_in", [False, True])
def test_topic_without_an_event_costs_no_extra_query(topic, make_user, signed_in):
    viewer = make_user("viewer") if signed_in else None

    def count(view):
        request = APIRequestFactory().get("/")
        if viewer is not None:
            force_authenticate(request, viewer)
        with CaptureQueriesContext(connection) as captured:
            response = view.as_view()(request, topic_id=topic.pk)
        assert response.status_code == 200
        return len(captured)

    # A member's first request also records that they were here.
    count(PackageTopicDetailView)

    assert count(TopicDetailView) == count(PackageTopicDetailView)


def test_every_other_field_is_as_before(topic):
    request = APIRequestFactory().get("/")
    before = PackageTopicDetailView.as_view()(request, topic_id=topic.pk).data
    after = dict(TopicDetailView.as_view()(request, topic_id=topic.pk).data)

    assert after.pop("event", "missing") is None
    assert after == dict(before)


# --- The card ----------------------------------------------------------------


def test_card_fields(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    add_cover(event)

    card = event_on(topic, client_for())

    assert set(card) == {
        *EventSummarySerializer.Meta.fields,
        "ended",
        "next_date",
        "last_date",
    }
    assert (card["slug"], card["title"]) == (event.slug, event.title)
    assert card["status"] == "live"
    assert card["category"]["slug"] == "market"
    assert card["host"]["username"] == "host"
    assert card["cover_url"].startswith("http")
    assert card["repeat_text"] == "Every Saturday until May 22, 2027"
    assert card["ended"] is False
    assert set(card["next_date"]) == set(EventDateSerializer.Meta.fields)
    assert card["next_date"]["uuid"] == uuid_of(rows(event)[0])
    assert card["next_date"]["local_start"] == "2027-05-01T09:00"
    assert card["last_date"] is None


def test_next_and_last_date_part_way_through(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    dates = rows(event)

    with freeze_time("2027-05-10"):
        card = event_on(topic, client_for())

    assert card["last_date"]["uuid"] == uuid_of(dates[1])
    assert card["next_date"]["uuid"] == uuid_of(dates[2])


def test_a_date_under_way_is_still_the_next_one(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))

    # 11:00 in Edmonton; it runs from 9 to 13.
    with freeze_time("2027-05-01 17:00:00"):
        card = event_on(topic, client_for())

    assert card["next_date"]["uuid"] == uuid_of(rows(event)[0])
    assert card["last_date"] is None


def test_next_date_skips_a_cancelled_one(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    first, second, *_ = rows(event)
    cancel_date(first, actor=host)

    assert event_on(topic, client_for())["next_date"]["uuid"] == uuid_of(second)

    restore_date(first, actor=host)

    assert event_on(topic, client_for())["next_date"]["uuid"] == uuid_of(first)


def test_event_edited_shows_on_the_next_read(topic, host, client_for):
    event = link(topic, make_event(host))
    client = client_for()
    event_on(topic, client)

    update_event(event, event_data(event, title="Moved market"), actor=host)

    assert event_on(topic, client)["title"] == "Moved market"
    assert client.get(url(topic)).json()["title"] == "Market"


def test_cancelled_then_put_back_on(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    cancel_event(event, actor=host)

    card = event_on(topic, client_for())

    assert card["status"] == "cancelled"
    assert card["title"] == event.title
    assert (card["next_date"], card["ended"]) == (None, False)

    restore_event(event, actor=host)

    card = event_on(topic, client_for())
    assert card["status"] == "live"
    assert card["next_date"]["uuid"] == uuid_of(rows(event)[0])


def test_all_over(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))

    with freeze_time("2027-06-01"):
        card = event_on(topic, client_for())

    assert card["ended"] is True
    assert card["next_date"] is None
    assert card["last_date"]["uuid"] == uuid_of(rows(event)[-1])


def test_every_remaining_date_cancelled(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    first, *rest = rows(event)
    for row in rest:
        cancel_date(row, actor=host)

    with freeze_time("2027-05-03"):
        card = event_on(topic, client_for())

    assert (card["status"], card["ended"]) == ("live", False)
    assert card["next_date"] is None
    assert card["last_date"]["uuid"] == uuid_of(first)


def test_last_date_skips_a_cancelled_one(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    first, second, *_ = rows(event)
    cancel_date(second, actor=host)

    with freeze_time("2027-05-10"):
        card = event_on(topic, client_for())

    assert card["last_date"]["uuid"] == uuid_of(first)


def test_cancelled_before_its_first_date_and_now_over(topic, host, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    cancel_event(event, actor=host)

    with freeze_time("2027-06-01"):
        card = event_on(topic, client_for())

    assert (card["status"], card["ended"]) == ("cancelled", True)
    assert (card["next_date"], card["last_date"]) == (None, None)


def test_removed_event_says_only_that(topic, host, client_for):
    event = link(topic, make_event(host))
    remove_event(event, actor=None)

    for user in (None, host):
        assert event_on(topic, client_for(user)) == {"status": "removed"}


def test_deleted_event_leaves_the_topic(topic, host, client_for):
    link(topic, make_event(host)).delete()

    assert event_on(topic, client_for()) is None


# --- The viewer --------------------------------------------------------------


@pytest.mark.parametrize("removed", [False, True])
def test_viewer_who_blocked_the_host(removed, topic, host, make_user, client_for):
    event = link(topic, make_event(host))
    if removed:
        remove_event(event, actor=None)
    viewer = make_user("viewer")
    UserBlock.objects.create(blocker=viewer, blocked=host)

    assert event_on(topic, client_for(viewer)) is None
    assert event_on(topic, client_for(make_user("other"))) is not None


def test_viewer_whom_the_host_blocked(topic, host, make_user, client_for):
    """Sees the event here, as in the events list."""
    event = link(topic, make_event(host))
    viewer = make_user("viewer")
    UserBlock.objects.create(blocker=host, blocked=viewer)

    assert event_on(topic, client_for(viewer))["slug"] == event.slug


def test_my_reply_is_the_viewers(topic, host, make_user, client_for):
    event = link(topic, make_event(host, rule=WEEKLY))
    first, second, *_ = rows(event)
    going, staying = make_user("going"), make_user("staying")
    make_attendance(first, going)
    make_attendance(first, staying, "not_attending")
    make_attendance(second, going, "not_attending")

    def replies(user):
        card = event_on(topic, client_for(user))
        return card["next_date"]["my_reply"], card["next_date"]["attending_count"]

    assert replies(going) == ("attending", 1)
    assert replies(staying) == ("not_attending", 1)
    assert replies(host) == (None, 1)
    assert replies(None) == (None, 1)

    with freeze_time("2027-05-03"):
        card = event_on(topic, client_for(going))
    assert card["last_date"]["my_reply"] == "attending"
    assert card["next_date"]["my_reply"] == "not_attending"


# --- The response ------------------------------------------------------------


# The dates still to end, and those over. Signed in, first the viewer's blocks.
@pytest.mark.parametrize("signed_in, extra", [(False, 2), (True, 3)])
@pytest.mark.parametrize("now", ["2027-04-20", "2027-05-10", "2027-06-01"])
def test_queries_for_an_event(
    signed_in, extra, now, topic, host, make_user, client_for
):
    ForumProfile.for_user(host)
    client = client_for(make_user("viewer") if signed_in else None)

    def count():
        with CaptureQueriesContext(connection) as captured:
            event_on(topic, client)
        return len(captured)

    with freeze_time(now):
        count()  # A member's first request also records that they were here.
        without = count()
        event = link(topic, make_event(host, rule=WEEKLY))
        assert count() == without + extra

        # A cover costs nothing once its rendition is made and cached.
        add_cover(event)
        count()
        assert count() == without + extra


# Signed in, the viewer's blocks.
@pytest.mark.parametrize(
    "why, signed_in", [("removed", False), ("removed", True), ("blocked", True)]
)
def test_queries_for_an_event_with_no_card(
    why, signed_in, topic, host, make_user, client_for
):
    ForumProfile.for_user(host)
    viewer = make_user("viewer")
    client = client_for(viewer if signed_in else None)

    def count():
        with CaptureQueriesContext(connection) as captured:
            card = event_on(topic, client)
        return len(captured), card

    count()  # A member's first request also records that they were here.
    without, _ = count()
    event = link(topic, make_event(host))
    if why == "removed":
        remove_event(event, actor=None)
    else:
        UserBlock.objects.create(blocker=viewer, blocked=host)

    shown = {"status": "removed"} if why == "removed" else None
    assert count() == (without + signed_in, shown)


def test_response_is_private(topic, host, make_user, client_for):
    link(topic, make_event(host))

    for user in (None, make_user("viewer")):
        response = client_for(user).get(url(topic))
        assert response["Cache-Control"] == "private, no-store"


@override_settings(FORUM_RATELIMITS={"topic_detail": "2/m"})
def test_still_throttled(topic, host, client_for):
    link(topic, make_event(host))
    client = client_for()

    statuses = [client.get(url(topic)).status_code for _ in range(3)]

    assert statuses == [200, 200, 429]
    assert issubclass(TopicDetailView, ThrottledTopicDetailView)
    assert "GET" in TopicDetailView._forum_throttled_methods


def test_a_topic_that_is_not_live_stays_hidden(host, client_for):
    topic = make_topic(host, live=False)
    link(topic, make_event(host))

    assert client_for(host).get(url(topic)).status_code == 404


def test_schema_has_the_three_shapes():
    schema = SchemaGenerator().get_schema(request=None, public=True)
    components = schema["components"]["schemas"]
    operation = next(
        path["get"]
        for path in schema["paths"].values()
        if path.get("get", {}).get("operationId") == "forum_topics_retrieve"
    )

    answer = operation["responses"]["200"]["content"]["application/json"]["schema"]
    assert answer == {"$ref": "#/components/schemas/TopicDetail"}
    assert "429" in operation["responses"]
    assert "peek" in {parameter["name"] for parameter in operation["parameters"]}
    event = components["TopicDetail"]["properties"]["event"]
    assert event["nullable"] is True
    assert {"$ref": "#/components/schemas/TopicEvent"} in event["allOf"]
    assert components["TopicEvent"]["oneOf"] == [
        {"$ref": "#/components/schemas/TopicEventCard"},
        {"$ref": "#/components/schemas/TopicEventRemoved"},
    ]
    assert list(components["TopicEventRemoved"]["properties"]) == ["status"]
