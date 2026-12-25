"""An event and its one forum thread."""

import html
import threading
import time

import pytest
from apps.events_host.models import EventThread
from apps.events_host.threads import (
    ThreadRefused,
    forum_to_post_in,
    opening_body,
    start_thread,
)
from django.contrib.auth import get_user_model
from django.db import connection, transaction
from rest_framework.exceptions import ValidationError
from rest_framework.request import Request
from rest_framework.test import APIRequestFactory
from wagtail_events.models import Event
from wagtail_events.services import cancel_event, remove_event
from wagtail_events.tests.factories import make_event
from wagtail_forum.models import (
    ForumGrant,
    ForumProfile,
    ForumRole,
    Post,
    Topic,
    TrustLevel,
)
from wagtail_forum.plain_text import safe_strip_tags
from wagtail_forum.services.forum_permissions import set_grant
from wagtail_forum.tests.factories import make_category, make_forum
from wagtail_forum.workflow import ensure_default_workflow

REFUSED = "You can't post in that forum. Pick another."


def request_of(user):
    request = Request(APIRequestFactory().post("/"))
    request.user = user
    return request


def trusted_host(username="host"):
    user = get_user_model().objects.create_user(username=username)
    profile = ForumProfile.for_user(user)
    profile.trust_level = TrustLevel.MEMBER
    profile.save()
    return user


@pytest.fixture
def host(db):
    ensure_default_workflow()
    return trusted_host()


@pytest.fixture
def board(db):
    return make_forum(name="Meetups", slug="meetups")


def start(event, board):
    return start_thread(event, board, request_of(event.host))


def body_of(link):
    post = Post.objects.get(topic=link.topic, is_opening_post=True)
    return "".join(str(block["value"]) for block in post.body.raw_data)


# --- Starting a thread ------------------------------------------------------


def test_trusted_host_gets_a_live_thread(host, board):
    event = make_event(host, title="Riverside swap", description="Bring cuttings.")

    link = start(event, board)

    topic = Topic.objects.get()
    assert (link.event, link.topic) == (event, topic)
    assert topic.live is True
    assert (topic.author, topic.board) == (host, board)
    assert (topic.title, topic.slug) == ("Riverside swap", event.slug)
    assert "Bring cuttings." in body_of(link)


def test_new_host_gets_a_pending_thread(board, make_user):
    ensure_default_workflow()
    links = " ".join(f"https://spam{n}.example.com/buy" for n in range(8))
    event = make_event(make_user("new"), description=f"Buy now {links}")

    link = start(event, board)

    topic = Topic.objects.get()
    assert topic.live is False
    assert EventThread.objects.get(event=event) == link
    assert link.topic == topic


def test_second_call_returns_the_same_thread(host, board, monkeypatch):
    event = make_event(host)
    first = start(event, board)
    elsewhere = make_forum(name="Trades", slug="trades")

    def refuse(*args, **kwargs):
        raise AssertionError("validated a body that is not needed")

    monkeypatch.setattr("apps.events_host.threads.validate_forum_body", refuse)

    assert start(event, elsewhere).pk == first.pk
    assert Topic.objects.count() == 1


def test_a_cancelled_event_still_returns_its_thread(host, board):
    event = make_event(host)
    first = start(event, board)
    cancelled = cancel_event(event, actor=host)

    assert start(cancelled, board).pk == first.pk


def test_only_the_host_may_be_the_author(host, board, make_user):
    event = make_event(host)

    with pytest.raises(ValueError):
        start_thread(event, board, request_of(make_user("staff", is_staff=True)))

    assert not Topic.objects.exists()


@pytest.mark.parametrize("title", ["Plant swap", "植物交換会", "Ⅷ" * 120])
def test_events_with_one_title_all_get_threads(host, board, title):
    events = [make_event(host, title=title) for _ in range(6)]

    for event in events:
        start(event, board)

    topics = Topic.objects.filter(board=board, title=title)
    assert set(topics.values_list("slug", flat=True)) == {e.slug for e in events}


@pytest.mark.django_db(transaction=True)
def test_refuses_to_run_in_a_callers_transaction():
    ensure_default_workflow()
    event, board = make_event(trusted_host()), make_forum()

    with pytest.raises(RuntimeError, match="durable"), transaction.atomic():
        start(event, board)

    assert not Topic.objects.exists()


# --- The opening post -------------------------------------------------------


def test_description_is_text(host, board):
    event = make_event(host, description="<b>hi</b> & co\nsecond line")

    stored = body_of(start(event, board))

    assert "<b>" not in stored
    assert "<br>" in stored
    shown = html.unescape(safe_strip_tags(stored.replace("<br>", "\n")))
    assert "<b>hi</b> & co\nsecond line" in shown


def test_a_long_description_is_one_block(host, board):
    text = "\n\n".join(f"Paragraph {n}" for n in range(200))
    assert len(opening_body(text)) == 1

    stored = body_of(start(make_event(host, description=text), board))

    assert stored.count("<p>") == 200
    assert "Paragraph 199" in stored


@pytest.mark.parametrize("description", ["", " \n "])
def test_blank_description(host, board, description):
    stored = body_of(start(make_event(host, description=description), board))
    assert (
        safe_strip_tags(stored).strip()
        == "Ask questions and make plans for this event here."
    )


def test_post_has_no_date_or_address(host, board):
    event = make_event(host, address="12 Elm Street", description="Bring cuttings.")

    stored = body_of(start(event, board))

    assert safe_strip_tags(stored).strip() == "Bring cuttings."


# --- Refusals ---------------------------------------------------------------


def cancelled(host):
    return cancel_event(make_event(host), actor=host)


def removed(host):
    return remove_event(make_event(host), actor=None)


def over(host):
    return make_event(host, start="2027-04-01T09:00")


@pytest.mark.parametrize(
    ("build", "code"),
    [(cancelled, "not_live"), (removed, "not_live"), (over, "event_over")],
)
def test_refusals(host, board, build, code):
    event = build(host)

    with pytest.raises(ThreadRefused) as refusal:
        start(event, board)

    assert refusal.value.code == code
    assert not Topic.objects.exists()
    assert not EventThread.objects.exists()


def test_an_event_changed_since_it_was_read_is_refused(host, board):
    stale = make_event(host)
    cancel_event(stale, actor=host)
    assert stale.status == Event.LIVE

    with pytest.raises(ThreadRefused) as refusal:
        start(stale, board)

    assert refusal.value.code == "not_live"


# --- Which forum ------------------------------------------------------------


def test_forum_to_post_in(host, board):
    assert forum_to_post_in(request_of(host), "meetups") == board


@pytest.mark.parametrize(
    "slug",
    [
        "unknown",
        "hidden",
        "closed",
        "read-only",
        "locked",
        "a-category",
        "",
        "nul\x00",
        "\ud800",
        7,
        None,
        ["meetups"],
    ],
)
def test_forum_to_post_in_refusals(host, board, slug):
    make_forum(name="Hidden", slug="hidden", is_hidden=True)
    make_forum(name="Closed", slug="closed", is_closed=True)
    make_category(name="A category", slug="a-category")
    read_only = make_forum(name="Read only", slug="read-only")
    set_grant(read_only, ForumGrant.MEMBERS, ForumRole.READ_ONLY)
    make_forum(name="Locked", slug="locked", password_hash="x")

    with pytest.raises(ValidationError) as refusal:
        forum_to_post_in(request_of(host), slug)

    assert refusal.value.detail == {"forum": [REFUSED]}


# --- When one side goes -----------------------------------------------------


def test_event_deleted_keeps_topic(host, board):
    event = make_event(host)
    start(event, board)

    event.delete()

    assert not EventThread.objects.exists()
    assert Topic.objects.count() == 1


def test_topic_deleted_keeps_event(host, board):
    event = make_event(host)
    start(event, board)

    Topic.objects.get().delete()

    assert not EventThread.objects.exists()
    assert Event.objects.filter(pk=event.pk).exists()


# --- At the same time -------------------------------------------------------


class Call(threading.Thread):
    """``work`` on a connection of its own, with what it returned or raised."""

    def __init__(self, work):
        super().__init__(daemon=True)
        self.work, self.result, self.error, self.pid = work, None, None, None

    def run(self):
        try:
            with connection.cursor() as cursor:
                cursor.execute("SELECT pg_backend_pid()")
                self.pid = cursor.fetchone()[0]
            self.result = self.work()
        except Exception as error:
            self.error = error
        finally:
            connection.close()

    def wait_until_blocked(self):
        """Until PostgreSQL has it waiting for a lock."""
        for _ in range(200):
            if self.pid is not None:
                with connection.cursor() as cursor:
                    cursor.execute("SELECT pg_blocking_pids(%s)", [self.pid])
                    if cursor.fetchone()[0]:
                        return
            if not self.is_alive():
                break
            time.sleep(0.05)
        raise AssertionError(f"never waited: {self.result!r} {self.error!r}")


@pytest.mark.django_db(transaction=True)
def test_two_calls_at_once_make_one_thread(monkeypatch):
    ensure_default_workflow()
    event, board = make_event(trusted_host()), make_forum()
    # Both have found no thread by the time either takes a lock.
    both = threading.Barrier(2, timeout=20)
    monkeypatch.setattr(
        "apps.events_host.threads.validate_forum_body",
        lambda body, *args, **kwargs: both.wait() is not None and body,
    )
    calls = [
        Call(lambda: start(Event.objects.get(pk=event.pk), board)) for _ in range(2)
    ]
    for call in calls:
        call.start()
    for call in calls:
        call.join(30)

    assert [call.error for call in calls] == [None, None]
    assert calls[0].result.pk == calls[1].result.pk
    assert Topic.objects.count() == 1
    assert EventThread.objects.count() == 1


@pytest.mark.django_db(transaction=True)
def test_waits_for_a_cancel_under_way():
    ensure_default_workflow()
    host, board = trusted_host(), make_forum()
    event = make_event(host)
    call = Call(lambda: start(event, board))

    with transaction.atomic():
        cancel_event(event, actor=host)
        call.start()
        call.wait_until_blocked()
    call.join(30)

    assert isinstance(call.error, ThreadRefused)
    assert call.error.code == "not_live"
    assert not Topic.objects.exists()


@pytest.mark.django_db(transaction=True)
def test_locks_the_host_before_the_event():
    """Account deletion locks the member, then their events. The opposite order
    would deadlock with it."""
    ensure_default_workflow()
    host, board = trusted_host(), make_forum()
    event = make_event(host)
    call = Call(lambda: start(event, board))

    with transaction.atomic():
        get_user_model().objects.select_for_update().get(pk=host.pk)
        call.start()
        call.wait_until_blocked()
        # Free, or this raises.
        Event.objects.select_for_update(nowait=True).get(pk=event.pk)
    call.join(30)

    assert call.error is None
    assert Topic.objects.count() == 1
