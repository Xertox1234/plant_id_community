"""The local demo seed: DEBUG only, the events of the mockups, told to nobody."""

import pytest
from apps.core.models import DeliveryIntent
from apps.events_host.models import EventThread
from django.core import mail
from django.core.management import call_command
from django.core.management.base import CommandError
from django.utils import timezone
from freezegun import freeze_time
from wagtail.images import get_image_model
from wagtail_events.models import Attendance, Event
from wagtail_events.tests.factories import make_attendance, make_event
from wagtail_forum.models import Forum, Topic
from wagtail_forum.tests.factories import make_forum

pytestmark = pytest.mark.django_db

EMAIL = "demo-host@example.com"


@pytest.fixture(autouse=True)
def debug(settings):
    settings.DEBUG = True


@pytest.fixture
def host(make_user):
    return make_user("demo_host", email=EMAIL)


def seed(email=EMAIL, **options):
    call_command("seed_events_demo", email=email, **options)


def test_refuses_without_debug_and_touches_nothing(settings, host):
    settings.DEBUG = False
    kept = make_event(host)

    with pytest.raises(CommandError, match="DEBUG"):
        seed(reset=True)

    assert list(Event.objects.all()) == [kept]


def test_an_unknown_host_is_an_error_and_is_not_created(django_user_model):
    with pytest.raises(CommandError, match="No account"):
        seed("nobody@example.com")

    assert not django_user_model.objects.filter(email="nobody@example.com").exists()


@pytest.mark.parametrize("email", ["", "  "])
def test_a_blank_email_picks_nobody(make_user, email):
    kept = make_event(make_user("no_email", email=email))

    with pytest.raises(CommandError, match="blank"):
        seed(email, reset=True)

    assert list(Event.objects.all()) == [kept]


def test_an_email_of_two_accounts_picks_neither(host, make_user):
    kept = [make_event(host), make_event(make_user("twin", email=EMAIL.upper()))]

    with pytest.raises(CommandError, match="2 accounts"):
        seed(reset=True)

    assert list(Event.objects.order_by("pk")) == kept


def test_premium_lets_the_host_publish_and_is_only_given_on_request(host):
    seed()
    host.refresh_from_db()
    assert not host.is_premium

    seed(reset=True, premium=True)
    host.refresh_from_db()
    assert host.is_premium


def test_makes_the_events_of_the_mockups(host):
    seed(email=EMAIL.upper())

    now = timezone.now()
    events = {event.title: event for event in Event.objects.filter(host=host)}
    assert len(events) == Event.objects.count() == 6

    market = events["Riverside Farmers Market"]
    first, second, _third, fourth, *_rest = market.dates.order_by("starts_at")
    assert market.repeat_interval == 1
    assert first.starts_at > now
    assert first.note and first.cancelled_at is None
    assert second.cancelled_at is not None and second.note
    assert market.dates.exclude(cancelled_at=None).count() == 1
    assert fourth.time_overridden

    sale = events["Holiday sale: 30% off all houseplants"]
    under_way = sale.dates.get()
    assert sale.all_day
    assert under_way.starts_at < now < under_way.ends_at

    assert events["Winter light for houseplants: live Q&A"].is_online
    assert events["Rare aroid market"].status == Event.CANCELLED
    without_photo = [event.title for event in events.values() if event.cover is None]
    assert without_photo == ["Cutting swap"]


def test_reset_leaves_one_set_and_nothing_else_of_the_hosts(host):
    make_event(host, title="Published by hand")
    seed(reset=True)
    titles = sorted(Event.objects.values_list("title", flat=True))
    images = get_image_model().objects.count()

    seed(reset=True)

    assert sorted(Event.objects.values_list("title", flat=True)) == titles
    assert "Published by hand" not in titles
    assert get_image_model().objects.count() == images == 5


def test_reset_keeps_other_hosts_events_and_the_hosts_replies_to_them(host, make_user):
    theirs = make_event(make_user("someone_else", email="else@example.com"))
    reply = make_attendance(theirs.dates.get(), host)

    seed(reset=True)

    assert Event.objects.filter(pk=theirs.pk).exists()
    assert Attendance.objects.filter(pk=reply.pk).exists()


def test_nobody_is_told(host, make_user, django_capture_on_commit_callbacks):
    member = make_user("demo_member", email="member@example.com")
    with django_capture_on_commit_callbacks(execute=True):
        seed()
        for event in Event.objects.filter(status=Event.LIVE):
            make_attendance(event.dates.filter(cancelled_at=None).last(), member)
        seed(reset=True)

    assert not DeliveryIntent.objects.exists()
    assert mail.outbox == []


def test_past_the_daily_limit_it_says_to_reset_and_adds_nothing(host, local_media):
    seed()
    files = sorted(local_media.rglob("*.jpg"))

    with pytest.raises(CommandError, match="--reset"):
        seed()

    assert Event.objects.count() == 6
    # A rollback does not reach the storage.
    assert files and sorted(local_media.rglob("*.jpg")) == files


@pytest.mark.parametrize(
    "now",
    [
        "2027-05-01 23:30:00",  # a Saturday, after the market has closed
        "2027-05-02 05:30:00",  # Sunday in UTC, still Saturday in Alberta
        "2027-12-31 20:00:00",
        "2028-02-29 18:00:00",
    ],
)
def test_the_dates_fit_whatever_the_day(host, now):
    with freeze_time(now):
        seed()

        market = Event.objects.get(title="Riverside Farmers Market")
        assert market.dates.count() == 18
        assert market.dates.filter(starts_at__gt=timezone.now()).count() == 18
        assert {row.local_date.weekday() for row in market.dates.all()} == {5}
        sale = Event.objects.get(title__startswith="Holiday sale").dates.get()
        assert sale.starts_at < timezone.now() < sale.ends_at


# --- The forum thread --------------------------------------------------------


def test_one_event_has_a_live_thread(host, client_for, settings):
    seed()
    settings.DEBUG = False  # The debug toolbar has no URLs in tests.

    link = EventThread.objects.get()
    assert link.event.title == "Riverside Farmers Market"
    assert link.topic.live
    page = client_for().get(f"/api/v1/events/{link.event.slug}/").json()
    assert page["discussion"]["state"] == "open"
    topic = client_for().get(f"/api/v1/forum/topics/{link.topic_id}/").json()
    assert topic["event"]["slug"] == link.event.slug


def test_the_thread_goes_in_a_forum_that_exists(host):
    closed = make_forum(name="Closed", slug="closed", position=0, is_closed=True)
    board = make_forum(name="Meetups", slug="meetups", position=1)

    seed()

    assert EventThread.objects.get().topic.board == board
    assert set(Forum.objects.filter(forum_type=Forum.FORUM)) == {closed, board}


def test_reset_leaves_one_thread_and_the_forums_other_topics(host):
    other = Topic.objects.create(
        board=make_forum(), author=host, title="Mine", slug="mine", live=True
    )
    seed()
    seed(reset=True)

    link = EventThread.objects.get()
    assert set(Topic.objects.all()) == {other, link.topic}


def test_a_thread_held_for_approval_is_said(host, monkeypatch, capsys):
    monkeypatch.setattr(
        "apps.events_host.threads.submit_topic", lambda opening, user: "pending"
    )

    seed()

    assert not EventThread.objects.get().topic.live
    assert "waits for a moderator" in capsys.readouterr().out
