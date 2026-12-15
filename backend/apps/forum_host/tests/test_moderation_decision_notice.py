"""The author sees a moderator's decision on their held post (owner decision
2026-12-15): a ``post_approved`` or ``post_rejected`` bell row and a visible
push, for both outcomes, under the member's push preference. A "pending"
status, and the API workflow's routine "published" (every trusted or clean
post), stay tray-silent with no row.

Driven through the real admin pending page where it matters, so the
package's ``moderator``/``topic_title`` kwargs and this host's receiver are
proven together.
"""

from unittest.mock import MagicMock, patch

import pytest
from apps.core.models import DeliveryIntent
from django.contrib.auth import get_user_model
from django.test import override_settings
from wagtail_forum.models import ForumProfile, Notification, NotificationVerb, Post
from wagtail_forum.tests.test_pending_content import (
    _approve,
    _board,
    _live_topic,
    _member,
    _moderator,
    _pending_edit,
    _pending_reply,
    _pending_topic,
    _reject_url,
)

User = get_user_model()
pytestmark = pytest.mark.django_db

DECIDED = (NotificationVerb.POST_APPROVED, NotificationVerb.POST_REJECTED)


@pytest.fixture
def pushes():
    """Every visible-notice enqueue ((task, event, recipients, payload,
    batch_id)) and every silent moderation_decided push."""
    sent = {"batch": [], "web": [], "silent": []}
    with (
        patch(
            "apps.forum_host.tasks.send_forum_push_batch.delay",
            side_effect=lambda e, pks, data, **kw: sent["batch"].append(
                (e, pks, data, kw.get("batch_id"))
            ),
        ),
        patch(
            "apps.forum_host.tasks.send_forum_web_push_batch.delay",
            side_effect=lambda e, pks, data, **kw: sent["web"].append(
                (e, pks, data, kw.get("batch_id"))
            ),
        ),
        patch(
            "apps.forum_host.tasks.send_forum_push.delay",
            side_effect=lambda e, pk, data, **kw: sent["silent"].append((e, pk)),
        ),
    ):
        yield sent


def _decided_rows(user):
    return list(Notification.objects.filter(recipient=user, verb__in=DECIDED))


def test_approve_writes_an_approved_row_and_a_visible_push(
    client, pushes, django_capture_on_commit_callbacks
):
    author = _member("newbie")
    topic, post = _pending_topic(author, _board(), "Held approve")
    client.force_login(_moderator())

    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, post)

    [row] = _decided_rows(author)
    assert row.verb == NotificationVerb.POST_APPROVED
    assert row.topic_id == topic.pk
    assert row.post_id == post.pk
    assert row.actor_id is None  # the moderator stays anonymous
    # The topic is live: its title is read from it, never snapshotted.
    assert row.subject_title is None
    assert row.read_at is None
    [(event, pks, data, batch_id)] = pushes["batch"]
    assert (event, pks) == ("post_approved", [author.pk])
    assert data == {
        "topic_id": str(topic.pk),
        "topic_title": "Held approve",
        "post_id": str(post.pk),
        "actor_name": "",
        "actor_id": "",
        "notification_id": str(row.pk),
    }
    assert DeliveryIntent.objects.filter(batch_id=batch_id).count() == 1
    # The client resync push is unchanged.
    assert pushes["silent"] == [("moderation_decided", author.pk)]


def test_reject_of_a_new_topic_writes_a_row_that_survives_the_delete(
    client, pushes, django_capture_on_commit_callbacks
):
    author = _member("newbie")
    topic, opening = _pending_topic(author, _board(), "Held reject")
    opening.refresh_from_db()
    client.force_login(_moderator())

    with django_capture_on_commit_callbacks(execute=True):
        client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert not Post.objects.filter(pk=opening.pk).exists()
    [row] = _decided_rows(author)
    assert row.verb == NotificationVerb.POST_REJECTED
    # Links nowhere: the post and its topic are gone.
    assert row.topic_id is None
    assert row.post_id is None
    assert row.actor_id is None
    assert row.subject_title == "Held reject"
    [(event, pks, data, _batch)] = pushes["batch"]
    assert (event, pks) == ("post_rejected", [author.pk])
    assert data["topic_id"] == "" and data["post_id"] == ""
    assert data["topic_title"] == "Held reject"
    assert "actor_id" in data


def test_reject_of_a_reply_keeps_the_live_topic_and_snapshots_nothing(
    client, pushes, django_capture_on_commit_callbacks
):
    """The thread survives a rejected reply, so the row keeps its topic (its
    title stays live) and stores no copy of someone else's title; the push
    still opens nothing."""
    board = _board()
    topic, _ = _live_topic(_member("owner"), board, "Live thread")
    replier = _member("replier")
    reply = _pending_reply(replier, topic)
    client.force_login(_moderator())

    with django_capture_on_commit_callbacks(execute=True):
        client.post(_reject_url(reply), {"revision": reply.latest_revision_id})

    [row] = _decided_rows(replier)
    assert row.verb == NotificationVerb.POST_REJECTED
    assert (row.topic_id, row.post_id) == (topic.pk, None)
    assert row.subject_title is None
    [(_event, _pks, data, _batch)] = pushes["batch"]
    assert (data["topic_id"], data["post_id"]) == ("", "")


def test_approve_of_a_held_reply_end_to_end(
    client, pushes, django_capture_on_commit_callbacks
):
    board = _board()
    topic, _ = _live_topic(_member("owner2"), board, "Busy thread")
    replier = _member("replier2")
    reply = _pending_reply(replier, topic)
    client.force_login(_moderator())

    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, reply)

    reply.refresh_from_db()
    assert reply.live is True
    [row] = _decided_rows(replier)
    assert row.verb == NotificationVerb.POST_APPROVED
    assert (row.topic_id, row.post_id) == (topic.pk, reply.pk)
    assert row.subject_title is None
    # Publishing the reply also tells the thread's followers (reply_added).
    [(event, pks, data, batch_id)] = [
        b for b in pushes["batch"] if b[0] == "post_approved"
    ]
    assert pks == [replier.pk]
    assert data["topic_id"] == str(topic.pk)
    assert data["post_id"] == str(reply.pk)
    assert data["topic_title"] == "Busy thread"
    assert DeliveryIntent.objects.filter(batch_id=batch_id).count() == 1


def test_pending_and_routine_published_write_no_row_and_no_visible_push(
    pushes, django_capture_on_commit_callbacks
):
    """The API workflow sends "pending" for a held post and "published" for
    every trusted or clean one: no decision by anyone."""
    board = _board()
    held_author = _member("held")
    clean_author = _member("clean")

    with django_capture_on_commit_callbacks(execute=True):
        _pending_topic(held_author, board, "Held")
        _live_topic(clean_author, board, "Clean")

    assert _decided_rows(held_author) == []
    assert _decided_rows(clean_author) == []
    assert pushes["batch"] == [] and pushes["web"] == []
    assert sorted(pushes["silent"]) == sorted(
        [
            ("moderation_decided", held_author.pk),
            ("moderation_decided", clean_author.pk),
        ]
    )


def test_a_moderator_pending_status_still_shows_nothing(
    pushes, django_capture_on_commit_callbacks
):
    from apps.forum_host.notifications import dispatch

    author = _member("newbie")
    _topic, post = _pending_topic(author, _board())
    pushes["silent"].clear()

    with django_capture_on_commit_callbacks(execute=True):
        dispatch(
            "moderation_decided",
            obj=post,
            status="pending",
            moderator=_moderator(),
            topic_title="Held topic",
        )

    assert _decided_rows(author) == []
    assert pushes["batch"] == []


def test_a_second_approval_replaces_the_first_row(
    client, pushes, django_capture_on_commit_callbacks
):
    """A held edit of an approved post is decided again: that is news too, so
    the old row is replaced by an unread one and a second push is recorded
    (its own outbox row, not swallowed by the first one's)."""
    author = _member("newbie")
    _topic, post = _pending_topic(author, _board(), "Twice")
    client.force_login(_moderator())
    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, post)
    [first] = _decided_rows(author)
    first.read_at = first.created_at
    first.save()

    post.refresh_from_db()
    _pending_edit(author, post)
    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, post)

    [second] = _decided_rows(author)
    assert second.pk != first.pk
    assert second.read_at is None
    batch_ids = [b for _e, _p, _d, b in pushes["batch"]]
    assert len(batch_ids) == 2 and all(batch_ids)
    assert DeliveryIntent.objects.filter(batch_id__in=batch_ids).count() == 2


# ---- delivery: the real send tasks --------------------------------------------


def _fcm_send(event, user, data, *, batch_id=None):
    mock_fcm = MagicMock()
    mock_fcm.send.return_value = "ok"
    with (
        patch("apps.core.firebase_config.is_firebase_available", return_value=True),
        patch("apps.core.firebase_config.get_fcm_client", return_value=mock_fcm),
    ):
        from apps.forum_host.tasks import send_forum_push_batch

        send_forum_push_batch(event, [user.pk], data, batch_id=batch_id)
    return mock_fcm


def _outbox_batch(event, user, data):
    """The outbox row dispatch writes for this push, as the real path does."""
    from apps.core import delivery

    return delivery.record_batch(
        delivery.Kind.FORUM_PUSH, event, [user.pk], data, subject_key=f"{event}:t"
    )


def _assert_suppressed(batch_id):
    [intent] = DeliveryIntent.objects.filter(batch_id=batch_id)
    assert intent.status == DeliveryIntent.Status.SUPPRESSED


def _with_token(user):
    profile = ForumProfile.for_user(user)
    profile.fcm_token = f"tok-{user.username}"
    profile.save()
    return profile


def test_a_rejection_push_is_visible_after_the_thread_is_gone():
    author = _member("rejected-push")
    _with_token(author)
    data = {
        "topic_id": "",
        "topic_title": "Gone topic",
        "post_id": "",
        "actor_name": "",
        "actor_id": "",
    }

    mock_fcm = _fcm_send("post_rejected", author, data)

    mock_fcm.send.assert_called_once()
    kwargs = mock_fcm.Message.call_args.kwargs
    assert kwargs["data"]["event"] == "post_rejected"
    assert "actor_id" not in kwargs["data"]
    notification = mock_fcm.Notification.call_args.kwargs
    assert notification["title"] == 'Your post in "Gone topic" was not approved'
    assert notification["body"] == "A moderator reviewed it and did not publish it"


def test_an_approval_push_is_visible_and_names_the_topic():
    author = _member("approved-push")
    _with_token(author)
    topic, post = _live_topic(author, _board(), "Now live")

    mock_fcm = _fcm_send(
        "post_approved",
        author,
        {
            "topic_id": str(topic.pk),
            "topic_title": "Now live",
            "post_id": str(post.pk),
            "actor_name": "",
            "actor_id": "",
        },
    )

    mock_fcm.send.assert_called_once()
    notification = mock_fcm.Notification.call_args.kwargs
    assert notification["title"] == 'Your post in "Now live" was approved'


@pytest.mark.parametrize("verb", ["post_approved", "post_rejected"])
def test_the_push_respects_the_members_opt_out(verb):
    author = _member(f"opted-out-{verb}")
    profile = _with_token(author)
    profile.notification_preferences = {verb: {"push": False}}
    profile.save()
    data = {
        "topic_id": "",
        "topic_title": "T",
        "post_id": "",
        "actor_name": "",
        "actor_id": "",
    }
    batch_id = _outbox_batch(verb, author, data)

    mock_fcm = _fcm_send(
        verb,
        author,
        data,
        batch_id=batch_id,
    )

    mock_fcm.send.assert_not_called()
    _assert_suppressed(batch_id)


def test_an_opted_out_member_still_gets_the_bell_row(
    client, pushes, django_capture_on_commit_callbacks
):
    # In-app is always on, as for every verb; only the push is a preference.
    author = _member("opted-out-row")
    profile = ForumProfile.for_user(author)
    profile.notification_preferences = {"post_rejected": {"push": False}}
    profile.save()
    _topic, opening = _pending_topic(author, _board(), "Quiet")
    opening.refresh_from_db()
    client.force_login(_moderator())

    with django_capture_on_commit_callbacks(execute=True):
        client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert [r.verb for r in _decided_rows(author)] == ["post_rejected"]


def test_forum_notifications_off_suppresses_the_push():
    author = _member("master-off")
    _with_token(author)
    author.forum_notifications = False
    author.save()
    data = {
        "topic_id": "",
        "topic_title": "T",
        "post_id": "",
        "actor_name": "",
        "actor_id": "",
    }
    batch_id = _outbox_batch("post_rejected", author, data)

    mock_fcm = _fcm_send(
        "post_rejected",
        author,
        data,
        batch_id=batch_id,
    )

    mock_fcm.send.assert_not_called()
    _assert_suppressed(batch_id)


def test_a_moderator_deciding_their_own_held_post_is_told_nothing(
    pushes, django_capture_on_commit_callbacks
):
    from apps.forum_host.notifications import dispatch

    mod = _moderator()
    topic, post = _live_topic(mod, _board(), "My own")

    with django_capture_on_commit_callbacks(execute=True):
        dispatch(
            "moderation_decided",
            obj=post,
            status="published",
            moderator=mod,
            topic_title="My own",
        )

    assert _decided_rows(mod) == []
    assert pushes["batch"] == []


# ---- privacy: no copy of someone else's title outlives them (2026-12-15) ------

NEEDLE = "Zqvlantern fern"


def _erase(user):
    from apps.users.constants import DELETED_ACCOUNT_REASON_SELF
    from apps.users.deletion import email_hash, erase_django_data
    from apps.users.models import DeletedAccount

    erase_django_data(
        DeletedAccount.objects.create(
            user_id=user.pk,
            email=user.email,
            email_hash=email_hash(user.email or f"{user.pk}@x.test"),
            reason=DELETED_ACCOUNT_REASON_SELF,
        )
    )


def _bell_text(user):
    from rest_framework.test import APIClient

    api = APIClient()
    api.force_authenticate(user)
    resp = api.get("/api/v1/forum/notifications/")
    assert resp.status_code == 200
    return resp.content.decode()


def test_erasing_the_threads_author_leaves_no_title_on_anothers_decided_rows(
    client, pushes, django_capture_on_commit_callbacks
):
    """B's approved reply and B's rejected reply on A's topic: once A's
    account is erased, B's bell names A's topic nowhere."""
    owner = _member("thread-owner")
    topic, _ = _live_topic(owner, _board(), NEEDLE)
    replier = _member("thread-replier")
    approved = _pending_reply(replier, topic, "keep me")
    rejected = _pending_reply(replier, topic, "drop me")
    client.force_login(_moderator())
    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, approved)
        rejected.refresh_from_db()
        client.post(_reject_url(rejected), {"revision": rejected.latest_revision_id})
    assert sorted(r.verb for r in _decided_rows(replier)) == [
        "post_approved",
        "post_rejected",
    ]
    assert NEEDLE in _bell_text(replier)

    _erase(owner)

    assert len(_decided_rows(replier)) == 2
    assert all(r.subject_title is None for r in _decided_rows(replier))
    assert NEEDLE not in _bell_text(replier)


def test_erasure_clears_a_title_snapshot_kept_on_the_topics_rows():
    """Defence in depth: whatever stored a title on a row of the erased
    thread, the erasure clears it."""
    owner = _member("snap-owner")
    topic, _ = _live_topic(owner, _board(), NEEDLE)
    reader = _member("snap-reader")
    row = Notification.objects.create(
        recipient=reader,
        verb=NotificationVerb.POST_APPROVED,
        topic=topic,
        subject_title=NEEDLE,
    )

    _erase(owner)

    row.refresh_from_db()
    assert row.subject_title is None


def test_a_renamed_topic_shows_its_new_title_on_the_decided_row(
    client, pushes, django_capture_on_commit_callbacks
):
    owner = _member("rename-owner")
    topic, _ = _live_topic(owner, _board(), "Old name")
    replier = _member("rename-replier")
    reply = _pending_reply(replier, topic)
    client.force_login(_moderator())
    with django_capture_on_commit_callbacks(execute=True):
        _approve(client, reply)

    topic.title = "New name"
    topic.save()

    body = _bell_text(replier)
    assert "New name" in body and "Old name" not in body


def test_a_rejected_new_topic_keeps_its_own_title_in_the_bell(
    client, pushes, django_capture_on_commit_callbacks
):
    author = _member("own-title")
    _topic, opening = _pending_topic(author, _board(), "My own words")
    opening.refresh_from_db()
    client.force_login(_moderator())
    with django_capture_on_commit_callbacks(execute=True):
        client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert '"subject_title":"My own words"' in _bell_text(author)


@override_settings(
    VAPID_PUBLIC_KEY="BPub",
    VAPID_PRIVATE_KEY="priv",  # pragma: allowlist secret
    VAPID_CLAIMS_EMAIL="ops@example.com",
    SITE_URL="https://web.example",
)
def test_two_rejections_are_two_browser_notifications(
    client, pushes, django_capture_on_commit_callbacks
):
    """Both rejected pushes have no topic or post, so a tag built from those
    would let the second replace the first in the browser's tray."""
    from apps.forum_host.tasks import send_forum_web_push_batch
    from apps.users.models import PushSubscription

    author = _member("two-rejections")
    PushSubscription.objects.create(
        user=author,
        endpoint="https://fcm.googleapis.com/fcm/send/two-rejections",
        p256dh_key="BPk-key",
        auth_key="auth-secret",  # pragma: allowlist secret
    )
    client.force_login(_moderator())
    board = _board()
    for title in ("First held", "Second held"):
        _topic, opening = _pending_topic(author, board, title)
        opening.refresh_from_db()
        with django_capture_on_commit_callbacks(execute=True):
            client.post(_reject_url(opening), {"revision": opening.latest_revision_id})
    assert len(pushes["web"]) == 2

    sent = []
    with patch(
        "apps.users.services.NotificationService.send_web_push_notification",
        side_effect=lambda sub, **kw: sent.append(kw) or True,
    ):
        for event, pks, data, batch_id in pushes["web"]:
            send_forum_web_push_batch(event, pks, data, batch_id=batch_id)

    assert [kw["data"]["url"] for kw in sent] == ["/forum", "/forum"]
    tags = {kw["tag"] for kw in sent}
    rows = {f"forum-post_rejected-n{r.pk}" for r in _decided_rows(author)}
    assert tags == rows and len(tags) == 2
