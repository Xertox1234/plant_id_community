"""Pending forum content: one admin page, one Approve per thread (todo 423).

The owner's first moderation pass took four steps across three admin areas:
the pending count linked to a list, "Forum moderation queue" listed only
user-filed reports, and approving the topic left its opening post behind.
These pin the replacement: a single page that lists every pending topic and
post, an Approve that publishes a new topic together with its opening post,
the dashboard count that links to that page and counts exactly its rows, and
a Reports-menu name that can't be mistaken for it.

Content is driven through the real ``submit_for_moderation`` (spam the
heuristic holds), not hand-built workflow states.
"""

import pytest
from django.contrib.auth import get_user_model
from django.contrib.auth.models import Group, Permission
from django.db import connection
from django.test import Client, RequestFactory, override_settings
from django.test.utils import CaptureQueriesContext
from django.urls import reverse
from wagtail_forum.admin_views import (
    ModerationQueueMenuItem,
    PendingContentMenuItem,
    pending_posts,
)
from wagtail_forum.models import ForumProfile, Post, Topic
from wagtail_forum.tests.factories import make_forum
from wagtail_forum.wagtail_hooks import (
    _pending_moderation_count,
    register_moderation_queue_menu_item,
    register_pending_content_menu_item,
)
from wagtail_forum.workflow import (
    ensure_default_workflow,
    submit_edit_for_moderation,
    submit_for_moderation,
)

User = get_user_model()
pytestmark = pytest.mark.django_db

SPAM = "http://a.com http://b.com http://c.com http://d.com http://e.com http://f.com"


def _board():
    ensure_default_workflow()
    return make_forum(name="General", slug="general")


def _member(username):
    """Trust NEW (0): the trust-0 test account of the owner's walkthrough."""
    user = User.objects.create_user(username=username)
    ForumProfile.for_user(user)
    return user


def _body(text):
    return [{"type": "paragraph", "value": f"<p>{text}</p>"}]


def _pending_topic(author, board, title="Held topic", *, post_author=None):
    topic = Topic.objects.create(
        board=board,
        title=title,
        slug=title.lower().replace(" ", "-"),
        author=author,
        live=False,
    )
    post = Post(
        topic=topic,
        author=post_author or author,
        is_opening_post=True,
        body=_body(f"{title} body {SPAM}"),
    )
    post.save()
    assert submit_for_moderation(post, post_author or author) == "pending"
    topic.refresh_from_db()
    assert topic.live is False
    return topic, post


def _live_topic(author, board, title="Live topic"):
    topic = Topic.objects.create(
        board=board,
        title=title,
        slug=title.lower().replace(" ", "-"),
        author=author,
        live=False,
    )
    post = Post(topic=topic, author=author, is_opening_post=True, body=_body("ok"))
    post.save()
    assert submit_for_moderation(post, author) == "published"
    topic.refresh_from_db()
    return topic, post


def _pending_reply(author, topic, text="held reply"):
    reply = Post(topic=topic, author=author, body=_body(f"{text} {SPAM}"))
    reply.save()
    assert submit_for_moderation(reply, author) == "pending"
    return reply


def _pending_edit(author, post, text="held edit"):
    from wagtail_forum.blocks import ForumBodyBlock

    post.body = ForumBodyBlock().to_python(_body(f"{text} {SPAM}"))
    assert submit_edit_for_moderation(post, author) == "pending"
    post.refresh_from_db()
    assert post.live is True
    return post


def _moderator(username="moderator"):
    """A member of the host's bootstrapped "Forum Moderators" group, the real
    audience, so the gate is proven against what a deploy grants."""
    user = User.objects.create_user(username=username)
    user.groups.add(Group.objects.get(name="Forum Moderators"))
    return user


def _staff(username, *codenames):
    user = User.objects.create_user(username=username, is_staff=True)
    user.user_permissions.add(
        Permission.objects.get(
            content_type__app_label="wagtailadmin", codename="access_admin"
        )
    )
    for codename in codenames:
        user.user_permissions.add(
            Permission.objects.get(
                content_type__app_label="wagtail_forum", codename=codename
            )
        )
    return user


def _page_url():
    return reverse("wagtail_forum_pending:index")


def _approve_url(post):
    return reverse("wagtail_forum_pending:approve", args=[post.pk])


def _approve(client, post, revision=None):
    """POST Approve as the page's form does: with the revision the row shows."""
    if revision is None:
        post.refresh_from_db()
        revision = post.latest_revision_id or ""
    return client.post(_approve_url(post), {"revision": revision})


def _reject_url(post):
    return reverse("wagtail_forum_pending:reject", args=[post.pk])


def _row(html, post):
    """{column label: cell text} for ``post``'s own row of the pending page,
    found by its title link (every row has one), plus "_html" for the row's
    markup. None when the post has no row."""
    from bs4 import BeautifulSoup

    soup = BeautifulSoup(html, "html.parser")
    labels = [th.get_text(" ", strip=True) for th in soup.select("table thead th")]
    edit_url = reverse(Post.snippet_viewset.get_url_name("edit"), args=[post.pk])
    for tr in soup.select("table tbody tr"):
        if tr.find("a", href=edit_url) is None:
            continue
        cells = [td.get_text(" ", strip=True) for td in tr.find_all("td")]
        row = dict(zip(labels[-len(cells) :], cells))
        row["_html"] = str(tr)
        return row
    return None


def _messages(resp):
    return [str(m) for m in resp.wsgi_request._messages]


# --- One page lists every pending topic and post ----------------------------


def test_page_lists_new_topics_replies_and_held_edits_and_nothing_decided(client):
    board = _board()
    author = _member("newbie")
    held_topic, held_opening = _pending_topic(author, board, "Held topic")
    live_topic, live_opening = _live_topic(author, board, "Live topic")
    reply = _pending_reply(author, live_topic, "held reply")
    edited = _pending_edit(author, live_opening, "held edit")
    # Decided content is not pending: a clean live reply, and a post a
    # moderator took down.
    clean = Post(topic=live_topic, author=author, body=_body("clean reply"))
    clean.save()
    assert submit_for_moderation(clean, author) == "published"
    taken_down = Post(topic=live_topic, author=author, body=_body("taken down"))
    taken_down.save()
    submit_for_moderation(taken_down, author)
    taken_down.refresh_from_db()
    taken_down.unpublish()

    assert set(pending_posts().values_list("pk", flat=True)) == {
        held_opening.pk,
        reply.pk,
        edited.pk,
    }

    client.force_login(_moderator())
    resp = client.get(_page_url())

    assert resp.status_code == 200
    html = resp.content.decode()
    assert "Pending forum content" in html
    # Each row shows what is waiting: the body excerpt, the kind, the author
    # and their trust.
    assert "Held topic body" in html
    assert "held reply" in html
    # Each row's own Kind cell, not a substring of the whole page: "Edit" is
    # in Wagtail's chrome anyway (todo 495).
    assert _row(html, held_opening)["Kind"] == "New topic"
    assert _row(html, reply)["Kind"] == "Reply"
    assert _row(html, edited)["Kind"] == "Edit"
    assert "newbie" in html
    # The held EDIT's excerpt is the submitted revision, not the live body.
    assert "held edit" in html
    assert "clean reply" not in html
    assert "taken down" not in html
    assert html.count(">Approve<") == 3
    # The test client skips CSRF checks, so pin that each Approve form
    # really carries the token a browser needs.
    import re

    approve_forms = re.findall(
        r'action="[^"]*/approve/">\s*<input type="hidden" '
        r'name="csrfmiddlewaretoken" value="[^"]+"',
        html,
    )
    assert len(approve_forms) == 3


@override_settings(
    WAGTAILFORUM_SPAM_BACKEND="wagtail_forum.tests.api.test_topic_create.RaisingSpamBackend"
)
def test_page_lists_a_draft_whose_spam_backend_crashed():
    # The old dashboard count missed this one (the crash rolled the workflow
    # state back). Since todo 561 the spam check holds it with the error as
    # the task's comment, and it is a never-published draft either way.
    board = _board()
    author = _member("newbie")
    topic = Topic.objects.create(
        board=board, title="Crash", slug="crash", author=author, live=False
    )
    post = Post(topic=topic, author=author, is_opening_post=True, body=_body("x"))
    post.save()
    assert submit_for_moderation(post, author) == "pending"
    state = post.current_workflow_state
    assert state.status == state.STATUS_NEEDS_CHANGES

    assert list(pending_posts()) == [post]


# --- A single Approve publishes the topic together with its opening post ------


def test_one_approve_publishes_the_topic_and_its_opening_post(client):
    board = _board()
    author = _member("newbie")
    topic, post = _pending_topic(author, board)
    moderator = _moderator()
    client.force_login(moderator)

    resp = _approve(client, post)

    assert resp.status_code == 302
    assert resp["Location"] == _page_url()
    topic.refresh_from_db()
    post.refresh_from_db()
    assert topic.live is True
    assert post.live is True
    # The spam hold is cancelled, so the row and the dashboard count go.
    assert post.current_workflow_state is None
    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    # Both publishes are attributed to the moderator who approved them.
    from wagtail.log_actions import registry

    for obj in (post, topic):
        entry = registry.get_logs_for_instance(obj).filter(action="wagtail.publish")
        assert entry.get().user == moderator


def test_approve_publishes_the_thread_even_when_the_halves_have_different_authors(
    client,
):
    # The receiver's same-author guard stops an AUTHOR forcing someone
    # else's topic live. A moderator approving the thread is not that.
    board = _board()
    owner = _member("owner")
    other = _member("other")
    topic, post = _pending_topic(owner, board, post_author=other)
    client.force_login(_moderator())

    _approve(client, post)

    topic.refresh_from_db()
    post.refresh_from_db()
    assert topic.live is True
    assert post.live is True


def test_approve_of_a_held_edit_publishes_the_submitted_body(client):
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    client.force_login(_moderator())

    _approve(client, post)

    post.refresh_from_db()
    assert "held edit" in post.body.raw_data[0]["value"]
    assert post.has_unpublished_changes is False
    assert not pending_posts().exists()


def test_approve_of_a_reply_publishes_only_that_reply(client):
    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = _pending_reply(author, topic)
    other = _pending_reply(author, topic, "another")
    client.force_login(_moderator())

    _approve(client, reply)

    reply.refresh_from_db()
    other.refresh_from_db()
    assert reply.live is True
    assert other.live is False


def test_approve_of_content_no_longer_pending_publishes_nothing(client):
    # Todo 495 (finding 11): back to the pending page with an "already
    # decided" message, not the admin 404 page. It was a 404 before.
    board = _board()
    author = _member("newbie")
    _topic, live = _live_topic(author, board)
    live.unpublish()  # a moderator's take-down: decided, not pending
    client.force_login(_moderator())

    resp = _approve(client, live)

    assert resp.status_code == 302
    assert resp["Location"] == _page_url()
    assert any("already decided" in m for m in _messages(resp))
    live.refresh_from_db()
    assert live.live is False


def test_approve_refuses_a_revision_the_moderator_did_not_see(client):
    # The author edits a held post again after the page loaded: the new text
    # is held too, and the moderator's Approve is for the text they saw.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "first held edit")
    seen = post.latest_revision_id
    _pending_edit(author, post, "second held edit")
    assert post.latest_revision_id != seen
    client.force_login(_moderator())

    resp = _approve(client, post, revision=seen)

    assert resp.status_code == 302
    assert resp["Location"] == _page_url()
    post.refresh_from_db()
    assert "held edit" not in post.body.raw_data[0]["value"]
    assert list(pending_posts()) == [post]
    shown = client.get(_page_url()).content.decode()
    assert "changed after this page loaded" in shown
    assert "second held edit" in shown


def test_approve_without_the_revision_publishes_nothing(client):
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())

    resp = client.post(_approve_url(post))

    assert resp.status_code == 302
    post.refresh_from_db()
    assert post.live is False
    assert list(pending_posts()) == [post]


def test_a_second_approve_of_the_same_row_publishes_nothing_more(client):
    # A double-click, or a second moderator on a page loaded before the first
    # approved: the second request finds the post no longer pending.
    from wagtail.log_actions import registry

    board = _board()
    topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())
    post.refresh_from_db()
    seen = post.latest_revision_id

    first = _approve(client, post, revision=seen)
    second = _approve(client, post, revision=seen)

    assert first.status_code == 302
    # Todo 495 (finding 11): the second request lands back on the pending
    # page saying so, not on the admin 404 page (it was a 404 before).
    assert second.status_code == 302
    assert second["Location"] == _page_url()
    assert any("already decided" in m for m in _messages(second))
    for obj in (post, topic):
        assert (
            registry.get_logs_for_instance(obj).filter(action="wagtail.publish").count()
            == 1
        )


def _take_down_by_moderator(post):
    from wagtail.actions.unpublish import UnpublishAction

    UnpublishAction(post, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )


def _take_down_by_reports(post):
    from wagtail_forum.conf import get_setting
    from wagtail_forum.models import Report

    for i in range(get_setting("REPORT_AUTO_HIDE_THRESHOLD")):
        Report.file(post, _member(f"reporter{i}"), Report.SPAM)


@pytest.mark.parametrize("take_down", [_take_down_by_moderator, _take_down_by_reports])
def test_a_held_edit_taken_down_afterwards_is_not_pending_and_approve_refuses(
    client, take_down
):
    # A held edit leaves an active NEEDS_CHANGES state and UnpublishAction
    # does not cancel it. The post must still leave the queue, or one
    # Approve would publish content someone removed.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    assert post.current_workflow_state is not None
    assert list(pending_posts()) == [post]

    take_down(post)
    post.refresh_from_db()
    assert post.live is False
    assert post.current_workflow_state is not None  # the state survives

    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    client.force_login(_moderator())
    assert "held edit" not in client.get(_page_url()).content.decode()

    resp = _approve(client, post)

    # A redirect with "already decided" since todo 495 (a 404 before).
    assert resp.status_code == 302
    assert any("already decided" in m for m in _messages(resp))
    post.refresh_from_db()
    assert post.live is False
    assert "held edit" not in post.body.raw_data[0]["value"]


@pytest.mark.urls("wagtail_forum.tests.api.urls")
def test_a_held_edit_the_author_then_deletes_is_not_pending():
    from rest_framework.test import APIClient

    board = _board()
    author = _member("newbie")
    topic, _opening = _live_topic(author, board)
    reply = Post(topic=topic, author=author, body=_body("ok reply"))
    reply.save()
    assert submit_for_moderation(reply, author) == "published"
    _pending_edit(author, reply, "held edit")
    assert list(pending_posts()) == [reply]

    api = APIClient()
    api.force_authenticate(author)
    assert api.delete(f"/forum/posts/{reply.id}/").status_code == 204

    reply.refresh_from_db()
    assert reply.live is False
    assert reply.current_workflow_state is not None
    assert not pending_posts().exists()


def test_approve_is_post_only(client):
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())

    resp = client.get(_approve_url(post))

    assert resp.status_code == 405
    post.refresh_from_db()
    assert post.live is False


def test_reject_links_to_the_reject_confirmation_for_new_content_only(client):
    # Todo 495 (finding 7): Reject is the pending page's own view, carrying
    # the revision the row shows, no longer Wagtail's snippet delete view.
    board = _board()
    author = _member("newbie")
    topic, opening = _pending_topic(author, board)
    live_topic, live_opening = _live_topic(author, board)
    reply = _pending_reply(author, live_topic)
    _pending_edit(author, live_opening)
    client.force_login(_moderator())

    html = client.get(_page_url()).content.decode()

    for post in (opening, reply):
        post.refresh_from_db()
        expected = f'href="{_reject_url(post)}?revision={post.latest_revision_id}"'
        assert expected in _row(html, post)["_html"]
    # A held edit has no Reject: deleting would take the live post down.
    assert ">Reject<" not in _row(html, live_opening)["_html"]
    assert html.count(">Reject<") == 2
    snippet_delete = reverse(
        Topic.snippet_viewset.get_url_name("delete"), args=[topic.pk]
    )
    assert snippet_delete not in html


def test_reject_never_targets_a_live_topic(client):
    # A topic can go live while its opening post is still a draft: here an
    # admin publishes the topic, and the same-author guard keeps the other
    # author's opening post a draft. That row is still pending, but deleting
    # the topic would remove a live thread, so it offers no Reject at all.
    board = _board()
    topic, opening = _pending_topic(
        _member("owner"), board, post_author=_member("other")
    )
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    topic.save_revision(user=admin).publish(user=admin)
    topic.refresh_from_db()
    opening.refresh_from_db()
    assert topic.live is True
    assert opening.live is False
    assert list(pending_posts()) == [opening]
    client.force_login(_moderator())

    html = client.get(_page_url()).content.decode()

    assert html.count(">Approve<") == 1
    assert _reject_url(opening) not in html
    assert ">Reject<" not in html
    # The row's kind says what it is (todo 495, finding 5): an opening post
    # under a live topic, not a new topic.
    assert _row(html, opening)["Kind"] == "Opening post"
    # And a hand-made Reject request deletes nothing either.
    resp = client.post(_reject_url(opening), {"revision": opening.latest_revision_id})
    assert resp.status_code == 302
    assert Topic.objects.filter(pk=topic.pk).exists()
    assert Post.objects.filter(pk=opening.pk).exists()


# --- Who can open it -------------------------------------------------------


def test_page_and_approve_need_the_publish_post_permission(client):
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    # change_post alone can edit a post but not publish one.
    client.force_login(_staff("editor", "change_post", "view_post"))

    page = client.get(_page_url())
    approve = _approve(client, post)

    assert page.status_code == 302
    assert page["Location"] == reverse("wagtailadmin_home")
    # Under require_admin_access a non-AJAX PermissionDenied always
    # redirects home, so 403 is unreachable (todo 495, finding 13).
    assert approve.status_code == 302
    assert approve["Location"] == reverse("wagtailadmin_home")
    post.refresh_from_db()
    assert post.live is False


def test_menu_item_is_shown_to_moderators_and_superusers_only():
    item = register_pending_content_menu_item()
    assert isinstance(item, PendingContentMenuItem)
    assert item.url == _page_url()

    factory = RequestFactory()

    def shown(user):
        request = factory.get("/")
        request.user = user
        return item.is_shown(request)

    assert shown(_moderator()) is True
    assert shown(User.objects.create_superuser(username="root", email="r@x.io"))
    assert shown(_staff("editor", "change_post")) is False


def test_page_query_count_does_not_grow_with_rows(client):
    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    _pending_reply(author, topic, "one")
    client.force_login(_moderator())
    client.get(_page_url())  # warm per-process caches

    with CaptureQueriesContext(connection) as one:
        client.get(_page_url())
    for i in range(3):
        _pending_reply(author, topic, f"more {i}")
    _pending_topic(_member("other"), board, "Second topic")
    with CaptureQueriesContext(connection) as five:
        client.get(_page_url())

    assert len(five) == len(one)


# --- The dashboard count links to that page ----------------------------------


def test_dashboard_count_links_to_the_pending_page_and_counts_its_rows(client):
    board = _board()
    author = _member("newbie")
    _pending_topic(author, board)
    live_topic, _ = _live_topic(author, board)
    _pending_reply(author, live_topic)
    client.force_login(User.objects.create_superuser(username="root", email="r@x"))

    resp = client.get(reverse("wagtailadmin_home"))

    assert resp.status_code == 200
    html = resp.content.decode()
    assert "2 Forum posts awaiting moderation" in html
    assert f'href="{_page_url()}"' in html
    assert _pending_moderation_count() == pending_posts().count() == 2


# --- The Reports menu names ---------------------------------------------------


def test_reports_menu_item_is_named_for_reported_content():
    item = register_moderation_queue_menu_item()

    assert isinstance(item, ModerationQueueMenuItem)
    assert item.label == "Reported forum content"
    assert "moderation queue" not in item.label.lower()
    # Pending content is its own, separately named item.
    assert register_pending_content_menu_item().label == "Pending forum content"


def test_reported_content_page_title_matches_its_menu_item(client):
    client.force_login(User.objects.create_superuser(username="root", email="r@x"))

    resp = client.get(reverse("wagtail_forum_reports:moderation_queue"))

    assert resp.status_code == 200
    assert "Reported forum content" in resp.content.decode()
    assert "Forum moderation queue" not in resp.content.decode()


# --- The owner's walkthrough, as far as the repo reaches ----------------------


def test_walkthrough_trust0_posts_moderator_approves_thread_is_complete_in_api(
    client,
):
    """A trust-0 account posts through the API the app uses, a moderator
    approves once on the pending page, and the topic-detail and post-list
    endpoints the app reads return the thread with its body. The on-device
    check itself is the owner's (todo 423's last criterion)."""
    from rest_framework.test import APIClient

    board = _board()
    author = _member("trust0")
    api = APIClient()
    api.force_authenticate(author)
    created = api.post(
        f"/api/v1/forum/boards/{board.slug}/topics/",
        {"title": "Video post", "slug": "video-post", "body": _body(f"look {SPAM}")},
        format="json",
    )
    assert created.status_code == 201, created.content
    assert created.data["status"] == "pending"
    topic = Topic.objects.get(pk=created.data["id"])
    opening = topic.posts.get(is_opening_post=True)

    client.force_login(_moderator())
    listing = client.get(_page_url()).content.decode()
    assert "Video post" in listing
    _approve(client, opening)

    reader = APIClient()
    detail = reader.get(f"/api/v1/forum/topics/{topic.pk}/")
    posts = reader.get(f"/api/v1/forum/topics/{topic.pk}/posts/")
    assert detail.status_code == 200
    assert posts.status_code == 200
    bodies = [p["body"][0]["value"] for p in posts.data["results"]]
    assert len(bodies) == 1 and "look" in bodies[0]


# --- Follow-ups from PR #886's review (todo 495) -----------------------------


def _hold_topic_edit(topic, title=f"Retitled {SPAM}"):
    """A spam-held edit of a live topic, as an admin's "submit for
    moderation" leaves it: the edit is only a revision, and the topic has its
    own NEEDS_CHANGES state (the heuristic screens the title)."""
    topic.title = title
    topic.save_revision()
    topic.get_workflow().start(topic, None)
    topic.refresh_from_db()
    assert topic.current_workflow_state is not None
    return topic


def _publish_logs(obj):
    from wagtail.log_actions import registry

    return registry.get_logs_for_instance(obj).filter(action="wagtail.publish")


def test_a_live_topics_own_held_edit_is_not_listed_and_never_published(client):
    # Finding 1, narrowed by the owner (2026-09-29): a row shows a post, so
    # approving a live topic's own held edit from it would publish topic
    # text the moderator never saw (a spam-held retitle). It used to stay
    # listed after "Published"; now it is not a row at all, and Approve on
    # its opening post publishes nothing.
    board = _board()
    author = _member("newbie")
    topic, opening = _live_topic(author, board)
    _hold_topic_edit(topic)

    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    client.force_login(_moderator())
    assert "Retitled" not in client.get(_page_url()).content.decode()

    resp = _approve(client, opening)

    assert resp.status_code == 302
    assert any("already decided" in m for m in _messages(resp))
    topic.refresh_from_db()
    assert topic.title == "Live topic"  # the held retitle did not go live
    assert topic.current_workflow_state is not None  # still held
    assert _publish_logs(opening).count() == 1


def test_a_live_opening_posts_held_edit_publishes_the_post_not_the_topic_edit(
    client,
):
    # The opening post's own held edit is still a row. Approving it publishes
    # that edit only: the topic's held retitle, which the row never showed,
    # stays a draft (owner decision 2026-09-29).
    board = _board()
    author = _member("newbie")
    topic, opening = _live_topic(author, board)
    _pending_edit(author, opening, "held opening edit")
    _hold_topic_edit(topic)
    assert list(pending_posts()) == [opening]
    client.force_login(_moderator())

    resp = _approve(client, opening)

    assert resp.status_code == 302
    opening.refresh_from_db()
    assert "held opening edit" in opening.body.raw_data[0]["value"]
    topic.refresh_from_db()
    assert topic.title == "Live topic"
    assert topic.current_workflow_state is not None
    assert not pending_posts().exists()


def test_a_held_edit_in_a_taken_down_topic_is_not_pending_and_approve_refuses(
    client,
):
    # Approve would publish the edit into the hidden thread, and Reject has
    # nothing it may delete (the post was published), so the edit is left
    # out while the topic is down, and listed again once it is restored.
    from wagtail.actions.unpublish import UnpublishAction

    board = _board()
    author = _member("newbie")
    topic, opening = _live_topic(author, board)
    reply = Post(topic=topic, author=author, body=_body("clean reply"))
    reply.save()
    assert submit_for_moderation(reply, author) == "published"
    reply.refresh_from_db()
    _pending_edit(author, reply, "held reply edit")
    _pending_edit(author, opening, "held opening edit")
    assert set(pending_posts()) == {reply, opening}

    UnpublishAction(topic, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )
    topic.refresh_from_db()
    assert topic.live is False
    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    client.force_login(_moderator())

    for post, text in ((reply, "held reply edit"), (opening, "held opening edit")):
        resp = _approve(client, post)
        assert resp.status_code == 302
        post.refresh_from_db()
        assert text not in post.body.raw_data[0]["value"]
        assert post.current_workflow_state is not None

    topic.save_revision().publish(skip_permission_checks=True)
    assert set(pending_posts()) == {reply, opening}


def test_approve_allowed_refuses_any_row_under_a_taken_down_topic():
    # The view's second line of defence behind pending_posts(): nothing is
    # approved into a taken-down topic, whatever the row.
    from wagtail.actions.unpublish import UnpublishAction
    from wagtail_forum.admin_views import _approve_allowed

    board = _board()
    author = _member("newbie")
    topic, opening = _live_topic(author, board)
    assert _approve_allowed(opening)
    UnpublishAction(topic, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )
    opening.topic.refresh_from_db()
    assert not _approve_allowed(opening)


def test_a_taken_down_topic_with_a_held_edit_is_not_pending_and_stays_down(client):
    # Approving the row would publish the topic's latest revision, so a
    # taken-down topic must not be listed through its own state.
    from wagtail.actions.unpublish import UnpublishAction

    board = _board()
    author = _member("newbie")
    topic, opening = _live_topic(author, board)
    _hold_topic_edit(topic)
    UnpublishAction(topic, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )
    topic.refresh_from_db()
    assert topic.live is False
    assert topic.current_workflow_state is not None  # the state survives

    assert not pending_posts().exists()
    client.force_login(_moderator())
    resp = _approve(client, opening)

    assert resp.status_code == 302
    topic.refresh_from_db()
    assert topic.live is False


def test_an_edit_whose_moderation_step_crashed_is_listed_and_approvable(client):
    # Finding 2: the API tells the author "pending"; the page must list it.
    # The crash used to roll the workflow state back and leave no state; since
    # todo 561 the spam check holds the edit with the error as its comment,
    # and Approve publishes the revision that task state holds.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    with override_settings(
        WAGTAILFORUM_SPAM_BACKEND="wagtail_forum.tests.api.test_topic_create.RaisingSpamBackend"
    ):
        _pending_edit(author, post, "crashed edit")
    state = post.current_workflow_state
    assert state.status == state.STATUS_NEEDS_CHANGES
    assert state.current_task_state.revision_id == post.latest_revision_id
    assert post.has_unpublished_changes is True

    assert list(pending_posts()) == [post]
    client.force_login(_moderator())
    html = client.get(_page_url()).content.decode()
    assert _row(html, post)["Kind"] == "Edit"
    assert "crashed edit" in _row(html, post)["Pending content"]

    _approve(client, post)

    post.refresh_from_db()
    assert "crashed edit" in post.body.raw_data[0]["value"]
    assert not pending_posts().exists()


def test_approving_a_held_edit_keeps_reactions_added_meanwhile(client):
    # Finding 3: the held revision snapshotted reaction_counts = {}.
    from wagtail_forum.models import Reaction

    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = Post(topic=topic, author=author, body=_body("ok reply"))
    reply.save()
    assert submit_for_moderation(reply, author) == "published"
    _pending_edit(author, reply, "held edit")
    Reaction.objects.create(post=reply, user=_member("fan"), reaction_type="like")
    Reaction.recount(reply)
    client.force_login(_moderator())

    _approve(client, reply)

    reply.refresh_from_db()
    assert "held edit" in reply.body.raw_data[0]["value"]
    assert reply.reaction_counts == {"like": 1}


def _live_opening_post_under_a_draft_topic(board):
    """Todo 422's repair case, reached by nothing else: the opening post went
    live, but its topic (another author's, so the receiver's same-author
    guard held it back) never did. No workflow state on either half, nothing
    unpublished on the post: only pending_posts()'s second clause lists it."""
    topic, opening = _pending_topic(
        _member("owner"), board, post_author=_member("other")
    )
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    opening.refresh_from_db()
    opening.save_revision(user=admin).publish(user=admin)
    opening.refresh_from_db()
    topic.refresh_from_db()
    assert opening.live is True
    assert topic.live is False and topic.first_published_at is None
    assert opening.current_workflow_state is None
    assert topic.current_workflow_state is None
    assert opening.has_unpublished_changes is False
    return topic, opening


def test_a_live_opening_post_under_a_never_published_topic_is_pending(client):
    # Finding 13: a fixture that reaches the second clause alone.
    board = _board()
    _topic, opening = _live_opening_post_under_a_draft_topic(board)

    assert list(pending_posts()) == [opening]
    client.force_login(_moderator())
    assert _row(client.get(_page_url()).content.decode(), opening)["Kind"] == (
        "New topic"
    )


def test_approve_publishes_only_the_topic_for_an_already_live_opening_post(client):
    # Finding 4: republishing the post's older revision would revert its
    # row-only fields; only the topic is waiting.
    board = _board()
    topic, opening = _live_opening_post_under_a_draft_topic(board)
    assert _publish_logs(opening).count() == 1
    client.force_login(_moderator())

    _approve(client, opening)

    topic.refresh_from_db()
    assert topic.live is True
    assert _publish_logs(opening).count() == 1
    assert not pending_posts().exists()


def test_an_unreadable_pending_body_is_flagged_not_replaced_by_the_live_one(
    client, caplog
):
    # Finding 6: the fallback showed the approved text as if it were pending.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    revision = post.latest_revision
    revision.content["body"] = "{not json"
    revision.save(update_fields=["content"])
    client.force_login(_moderator())

    with caplog.at_level("WARNING", logger="wagtail_forum"):
        html = client.get(_page_url()).content.decode()

    cell = _row(html, post)["Pending content"]
    assert "could not be read" in cell
    assert "ok" not in cell  # the live body
    assert any("unreadable" in r.getMessage() for r in caplog.records)


def test_reject_rechecks_the_row_and_deletes_nothing_once_it_was_approved(client):
    # Finding 7: the page loaded, a second moderator approved the topic, then
    # the first confirmed Reject. The old delete-view link hard-deleted the
    # now-live thread.
    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board)
    opening.refresh_from_db()
    seen = opening.latest_revision_id
    first, second = Client(), Client()
    first.force_login(_moderator("first-mod"))
    second.force_login(_moderator("second-mod"))
    confirm = first.get(f"{_reject_url(opening)}?revision={seen}")
    assert confirm.status_code == 200

    _approve(second, opening, revision=seen)
    resp = first.post(_reject_url(opening), {"revision": seen})

    assert resp.status_code == 302
    assert resp["Location"] == _page_url()
    assert any("already decided" in m for m in _messages(resp))
    topic.refresh_from_db()
    assert topic.live is True
    assert Post.objects.filter(pk=opening.pk).exists()


def test_reject_refuses_a_revision_the_moderator_did_not_see(client):
    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = _pending_reply(author, topic)
    seen = reply.latest_revision_id
    # The held reply is edited and screened again, so the row now stands for
    # the new held revision. (A draft saved over a held revision without a
    # new screen does not change what the row stands for since todo 561: the
    # row is the revision its task state holds.)
    reply.body = [{"type": "paragraph", "value": f"<p>edited again {SPAM}</p>"}]
    reply.save_revision(user=author)
    reply.current_workflow_state.cancel(user=author)
    reply.get_workflow().start(reply, None)
    client.force_login(_moderator())

    resp = client.post(_reject_url(reply), {"revision": seen})

    assert resp.status_code == 302
    assert any("changed after this page loaded" in m for m in _messages(resp))
    assert Post.objects.filter(pk=reply.pk).exists()


def test_a_forum_moderator_clicks_through_the_title_and_reject_links(client):
    # Findings 8 and 13 (the todo 345 shape): follow the links a "Forum
    # Moderators" member is given, not just their href strings, and a real
    # Reject lands back on the pending page.
    from bs4 import BeautifulSoup
    from wagtail.log_actions import registry

    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board)
    moderator = _moderator()
    client.force_login(moderator)
    row = BeautifulSoup(
        _row(client.get(_page_url()).content.decode(), opening)["_html"], "html.parser"
    )

    title_href = row.find("a", href=_post_edit_url(opening))["href"]
    assert client.get(title_href).status_code == 200

    reject_href = row.find("a", class_="no")["href"]
    confirm = client.get(reject_href)
    assert confirm.status_code == 200
    form = BeautifulSoup(confirm.content, "html.parser").find(
        "form", action=_reject_url(opening)
    )
    data = {
        i["name"]: i.get("value", "") for i in form.find_all("input") if i.get("name")
    }
    resp = client.post(form["action"], data)

    assert resp.status_code == 302
    assert resp["Location"] == _page_url()
    assert not Topic.objects.filter(pk=topic.pk).exists()
    assert not Post.objects.filter(pk=opening.pk).exists()
    assert not pending_posts().exists()
    deleted = registry.get_logs_for_instance(topic).filter(action="wagtail.delete")
    assert deleted.get().user == moderator


def _post_edit_url(post):
    return reverse(Post.snippet_viewset.get_url_name("edit"), args=[post.pk])


def test_reject_needs_the_delete_permission_on_what_it_deletes(client):
    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board)
    opening.refresh_from_db()
    client.force_login(
        _staff("publisher", "publish_post", "publish_topic", "change_post")
    )

    html = client.get(_page_url()).content.decode()
    resp = client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert ">Approve<" in _row(html, opening)["_html"]
    assert ">Reject<" not in html
    assert resp.status_code == 302
    assert resp["Location"] == reverse("wagtailadmin_home")
    assert Topic.objects.filter(pk=topic.pk).exists()


def test_a_held_reply_in_a_taken_down_topic_offers_only_reject(client):
    # Finding 9 (owner decision 2026-09-29): keep it listed, Reject only.
    # Approve would publish it into the hidden topic and send subscribers a
    # link that 404s.
    from wagtail.actions.unpublish import UnpublishAction
    from wagtail_forum.signals import reply_added

    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = _pending_reply(author, topic)
    UnpublishAction(topic, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )
    assert list(pending_posts()) == [reply]
    client.force_login(_moderator())

    row = _row(client.get(_page_url()).content.decode(), reply)
    assert ">Approve<" not in row["_html"]
    assert ">Reject<" in row["_html"]

    fired = []
    reply_added.connect(lambda **kw: fired.append(kw), weak=False, dispatch_uid="t495")
    try:
        resp = _approve(client, reply)
    finally:
        reply_added.disconnect(dispatch_uid="t495")

    assert resp.status_code == 302
    assert any("taken down" in m for m in _messages(resp))
    reply.refresh_from_db()
    assert reply.live is False
    assert fired == []
    assert list(pending_posts()) == [reply]


def test_publish_post_without_publish_topic_cannot_open_or_approve(client):
    # Finding 10: Approve publishes the topic with skip_permission_checks, so
    # publish_post alone must not let a user publish topics.
    board = _board()
    topic, post = _pending_topic(_member("newbie"), board)
    user = _staff("postonly", "publish_post", "change_post", "view_post")
    client.force_login(user)

    page = client.get(_page_url())
    approve = _approve(client, post)

    assert page.status_code == 302
    assert page["Location"] == reverse("wagtailadmin_home")
    assert approve.status_code == 302
    assert approve["Location"] == reverse("wagtailadmin_home")
    topic.refresh_from_db()
    post.refresh_from_db()
    assert topic.live is False and post.live is False
    request = RequestFactory().get("/")
    request.user = user
    assert register_pending_content_menu_item().is_shown(request) is False


def test_dashboard_pending_item_is_only_for_users_who_can_open_the_page(client):
    # Finding 12: anyone else got a link that bounced, and paid for the count.
    from unittest import mock

    board = _board()
    _pending_topic(_member("newbie"), board)
    client.force_login(_staff("editor", "change_post", "view_post"))

    with mock.patch(
        "wagtail_forum.wagtail_hooks._pending_moderation_count", return_value=5
    ) as count:
        resp = client.get(reverse("wagtailadmin_home"))

    assert resp.status_code == 200
    assert "awaiting moderation" not in resp.content.decode()
    count.assert_not_called()


def test_pending_page_lists_the_oldest_submission_first(client):
    # Finding 13: default_ordering = "submitted_at" (the latest revision's
    # time), not the post's own created_at.
    from datetime import timedelta

    from django.utils import timezone
    from wagtail.models import Revision

    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    made_first = _pending_reply(author, topic, "made first")
    made_second = _pending_reply(author, topic, "made second")
    now = timezone.now()
    Revision.objects.filter(pk=made_second.latest_revision_id).update(
        created_at=now - timedelta(hours=2)
    )
    Revision.objects.filter(pk=made_first.latest_revision_id).update(
        created_at=now - timedelta(hours=1)
    )
    client.force_login(_moderator())

    html = client.get(_page_url()).content.decode()

    assert html.index("made second") < html.index("made first")


def test_pending_page_breaks_submission_ties_by_pk():
    # Finding 13: two rows submitted in the same instant must not flip
    # between pages of the pagination.
    from types import SimpleNamespace

    from django.db.models import F
    from wagtail_forum.admin_views import PendingContentView

    rows = Post.objects.annotate(submitted_at=F("latest_revision__created_at"))
    for ordering in ("submitted_at", "-submitted_at"):
        view = SimpleNamespace(ordering=ordering)
        ordered = PendingContentView.order_queryset(view, rows)
        assert ordered.query.order_by == (ordering, "pk")


def test_approve_locks_the_post_row_before_it_looks_the_post_up(client):
    # Finding 13: pin the lock itself. Real concurrent requests need
    # django_db(transaction=True), which docs/rules/testing.md bans (its
    # flush deletes Wagtail's root page), so this pins the order that makes a
    # concurrent Approve safe: SELECT ... FOR UPDATE on the post row first,
    # then the pending lookup, which then sees what the other one committed.
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())
    post.refresh_from_db()

    with CaptureQueriesContext(connection) as queries:
        _approve(client, post)

    sql = [q["sql"] for q in queries.captured_queries]
    lock = next(
        i
        for i, s in enumerate(sql)
        if "FOR UPDATE" in s and s.startswith('SELECT "wagtail_forum_post"')
    )
    lookup = next(i for i, s in enumerate(sql) if "wagtailcore_workflowstate" in s)
    assert lock < lookup


# --- Follow-ups from PR #895's review (todo 499) -----------------------------


def _moderator_saves_a_draft(post, text="moderator draft"):
    """A moderator's "Save draft" on the post's snippet edit view: the action
    that view runs, carrying the edit its form would. A live post keeps its
    row, so this leaves an unpublished revision by the moderator and no
    workflow state, the same shape a crashed edit leaves."""
    from wagtail.actions.edit import EditAction
    from wagtail_forum.blocks import ForumBodyBlock

    draft = post.get_latest_revision_as_object()
    draft.body = ForumBodyBlock().to_python(_body(text))
    EditAction(draft, user=_moderator("drafting-mod")).execute(
        skip_permission_checks=True
    )
    post.refresh_from_db()
    assert post.has_unpublished_changes is True
    assert post.current_workflow_state is None
    return post


def test_a_moderators_draft_of_a_live_post_is_not_pending(client):
    # Finding 1: the crashed-edit clause matched this too, and one Approve by
    # any other moderator published the work in progress as the author's.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _moderator_saves_a_draft(post)

    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    client.force_login(_moderator())

    resp = _approve(client, post)

    assert any("already decided" in m for m in _messages(resp))
    post.refresh_from_db()
    assert "moderator draft" not in post.body.raw_data[0]["value"]
    assert post.has_unpublished_changes is True  # still the moderator's draft


def test_a_held_edit_whose_workflow_was_cancelled_is_not_pending(client):
    # Finding 1: a cancelled workflow leaves the author's revision unpublished
    # with no state, so only the task state that revision already has tells
    # it from a crash. The default spam workflow never offers Cancel (it has
    # no requester, and its task is already rejected), so cancel it the way a
    # host's human-review workflow or the shell would.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    post.current_workflow_state.cancel(user=_moderator("cancelling-mod"))
    post.refresh_from_db()
    assert post.has_unpublished_changes is True
    assert post.current_workflow_state is None
    assert post.latest_revision.user == author

    assert not pending_posts().exists()
    client.force_login(_moderator())

    _approve(client, post)

    post.refresh_from_db()
    assert "held edit" not in post.body.raw_data[0]["value"]


def test_a_draft_opening_post_under_a_taken_down_topic_is_not_pending(client):
    # Finding 2 (owner decision 2026-10-02): test_reject_never_targets_a_live_
    # topic's fixture plus a take-down. The row had no Approve (the topic is
    # down) and no Reject (the topic is not pending), and it held the
    # dashboard count up until the topic came back.
    from wagtail.actions.unpublish import UnpublishAction

    board = _board()
    topic, opening = _pending_topic(
        _member("owner"), board, post_author=_member("other")
    )
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    topic.save_revision(user=admin).publish(user=admin)
    topic.refresh_from_db()  # publish() saved a copy; this one still reads draft
    UnpublishAction(topic, user=_moderator("takedown-mod")).execute(
        skip_permission_checks=True
    )
    topic.refresh_from_db()
    opening.refresh_from_db()
    assert topic.live is False and topic.first_published_at is not None
    assert opening.live is False and opening.first_published_at is None

    assert not pending_posts().exists()
    assert _pending_moderation_count() == 0
    client.force_login(_moderator())
    assert _row(client.get(_page_url()).content.decode(), opening) is None
    approve = _approve(client, opening)
    reject = client.post(_reject_url(opening), {"revision": opening.latest_revision_id})
    assert any("already decided" in m for m in _messages(approve))
    assert any("already decided" in m for m in _messages(reject))
    opening.refresh_from_db()
    assert opening.live is False
    assert Topic.objects.filter(pk=topic.pk).exists()

    # Restored, the thread is back to an opening post under a live topic.
    topic.save_revision(user=admin).publish(user=admin)
    assert list(pending_posts()) == [opening]


def _sql_of(call):
    with CaptureQueriesContext(connection) as queries:
        call()
    return [q["sql"] for q in queries.captured_queries]


def _first(sql, matches):
    """Index of the first statement ``matches`` accepts, or None."""
    return next((i for i, s in enumerate(sql) if matches(s)), None)


def _locks(table):
    return lambda s: "FOR UPDATE" in s and s.startswith(f'SELECT "{table}"')


def _locks_a_thread(s):
    return _locks("wagtail_forum_post")(s) and '"wagtail_forum_post"."topic_id" = ' in s


def _pending_lookup(s):
    return "wagtailcore_workflowstate" in s


def test_approve_locks_the_post_then_its_topic_before_the_lookup(client):
    # Finding 3: pin the topic lock and the post-then-topic order, which is
    # also the order of the API writes (lock the post, then update the
    # topic's counters).
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())
    post.refresh_from_db()

    sql = _sql_of(lambda: _approve(client, post))

    order = [
        _first(sql, _locks("wagtail_forum_post")),
        _first(sql, _locks("wagtail_forum_topic")),
        _first(sql, _pending_lookup),
    ]
    assert None not in order and order == sorted(order), order


def test_reject_of_a_new_topic_locks_its_whole_thread_before_the_topic(client):
    # Finding 3: deleting a topic deletes every post in it while the topic
    # row is already held. Reject locks the thread's posts first, in pk
    # order, so an Approve or Reject of a reply there (post, then topic)
    # waits on its post rather than deadlocking against the cascade.
    board = _board()
    author = _member("newbie")
    topic, opening = _pending_topic(author, board)
    # Only the admin can add a post to a topic that was never published.
    Post.objects.create(topic=topic, author=author, body=_body("draft"), live=False)
    client.force_login(_moderator())
    opening.refresh_from_db()

    sql = _sql_of(
        lambda: client.post(
            _reject_url(opening), {"revision": opening.latest_revision_id}
        )
    )

    order = [
        _first(sql, _locks("wagtail_forum_post")),
        _first(sql, _locks_a_thread),
        _first(sql, _locks("wagtail_forum_topic")),
        _first(sql, _pending_lookup),
    ]
    assert None not in order and order == sorted(order), order
    assert not Topic.objects.filter(pk=topic.pk).exists()


def test_approve_clears_an_active_state_with_nothing_unpublished(client):
    # Finding 4: the guard's third operand. A workflow started on the live
    # revision itself leaves an active state with nothing unpublished, and
    # publishing that revision again is what cancels it: without the operand
    # the row could never leave the queue.
    board = _board()
    topic, _ = _live_topic(_member("newbie"), board)
    root = User.objects.create_superuser(username="root", email="r@x.io")
    reply = Post(topic=topic, author=root, body=_body(f"live {SPAM}"))
    reply.save()
    assert submit_for_moderation(reply, root) == "published"  # bypasses moderation
    reply.get_workflow().start(reply, None)  # the spam check holds the live text
    reply.refresh_from_db()
    assert reply.live is True and reply.has_unpublished_changes is False
    assert reply.current_workflow_state is not None
    assert list(pending_posts()) == [reply]
    client.force_login(_moderator())

    _approve(client, reply)

    reply.refresh_from_db()
    assert reply.current_workflow_state is None
    assert not pending_posts().exists()


def _live_reply_with_a_held_edit_and_a_new_reaction(board):
    """A held edit's revision snapshotted reaction_counts = {}; a reaction
    added while it waits is counted on the live row only."""
    from wagtail_forum.models import Reaction

    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = Post(topic=topic, author=author, body=_body("ok reply"))
    reply.save()
    assert submit_for_moderation(reply, author) == "published"
    _pending_edit(author, reply, "held edit")
    Reaction.objects.create(post=reply, user=_member("fan"), reaction_type="like")
    Reaction.recount(reply)
    return reply


def test_any_publish_of_a_held_edit_keeps_the_live_reaction_counts():
    # Finding 5: only the pending page's Approve recounted. revision.publish()
    # is where every route ends: the snippet editor's Publish, a workflow's
    # finish action, a revert, and Approve itself.
    reply = _live_reply_with_a_held_edit_and_a_new_reaction(_board())

    reply.latest_revision.publish(user=_moderator(), skip_permission_checks=True)

    reply.refresh_from_db()
    assert "held edit" in reply.body.raw_data[0]["value"]
    assert reply.reaction_counts == {"like": 1}


def test_the_editor_draft_of_a_held_edit_carries_the_live_reaction_counts():
    # Finding 5: the snippet editor builds its form from this object and
    # saves its Publish as a new revision of it, so it must not carry the
    # held revision's snapshot either.
    reply = _live_reply_with_a_held_edit_and_a_new_reaction(_board())

    assert reply.get_latest_revision_as_object().reaction_counts == {"like": 1}


def test_reject_confirmation_without_a_revision_says_so(client):
    # Finding 6: a missing ?revision= was read as "" and reported as changed
    # after the page loaded.
    board = _board()
    _topic, opening = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())

    resp = client.get(_reject_url(opening))

    assert resp.status_code == 302
    assert any("did not name the revision" in m for m in _messages(resp))
    assert not any("changed after" in m for m in _messages(resp))


def test_reject_confirmation_of_a_row_with_no_reject_says_why(client):
    # Finding 6: a held edit is still pending; it just offers no Reject. It
    # was reported as "already decided, changed or removed".
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post)
    client.force_login(_moderator())

    resp = client.get(f"{_reject_url(post)}?revision={post.latest_revision_id}")

    assert resp.status_code == 302
    assert any("has no Reject" in m for m in _messages(resp))
    assert not any("already decided" in m for m in _messages(resp))
    assert list(pending_posts()) == [post]


def test_a_new_topics_held_retitle_is_the_title_shown_and_published(client):
    # Finding 7, checked: a never-published topic's row IS its pending title.
    # Wagtail's EditAction writes a non-live object's row on every save, so
    # the Topic column, the Reject confirmation and what Approve publishes
    # (the topic's row) are one title, even with the retitle held.
    from wagtail.actions.edit import EditAction

    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board)
    retitle = f"Retitled {SPAM}"
    topic.title = retitle
    EditAction(topic, user=_moderator("editing-mod")).execute(
        skip_permission_checks=True
    )
    topic.get_workflow().start(topic, None)  # the heuristic holds the title
    topic.refresh_from_db()
    assert topic.current_workflow_state is not None
    assert topic.title == retitle
    opening.refresh_from_db()
    client.force_login(_moderator())

    row = _row(client.get(_page_url()).content.decode(), opening)
    confirm = client.get(
        f"{_reject_url(opening)}?revision={opening.latest_revision_id}"
    )
    _approve(client, opening)

    assert row["Topic"] == retitle
    assert retitle in confirm.content.decode()
    topic.refresh_from_db()
    assert topic.live is True and topic.title == retitle


# --- Todo 561: PR #952 review follow-ups ------------------------------------

RAISING_BACKEND = "wagtail_forum.tests.api.test_topic_create.RaisingSpamBackend"


def _draft_over_held_edit(post, text):
    """A moderator's "Save draft" (EditAction) on a post whose edit is held."""
    from wagtail.actions.edit import EditAction
    from wagtail_forum.blocks import ForumBodyBlock

    draft = post.get_latest_revision_as_object()
    draft.body = ForumBodyBlock().to_python(_body(text))
    EditAction(draft, user=_moderator("drafting-mod")).execute(
        skip_permission_checks=True
    )
    post.refresh_from_db()
    assert post.current_workflow_state is not None  # still held
    return post


def test_approve_of_a_held_edit_publishes_the_held_revision_not_a_later_draft(client):
    # Finding 1 (owner decision 2026-10-11): a moderator's "Save draft" over a
    # held edit kept the row listed, and Approve published the draft as the
    # author's. The row stands for the revision the task state holds.
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    held = post.current_workflow_state.current_task_state.revision_id
    _draft_over_held_edit(post, "moderator draft")
    assert post.latest_revision_id != held
    client.force_login(_moderator())

    html = client.get(_page_url()).content.decode()
    row = _row(html, post)
    assert "held edit" in row["Pending content"]
    assert f'value="{held}"' in row["_html"]

    resp = _approve(client, post, revision=held)

    assert any("Published" in m for m in _messages(resp))
    post.refresh_from_db()
    assert "held edit" in post.body.raw_data[0]["value"]
    assert "moderator draft" not in post.body.raw_data[0]["value"]
    assert not pending_posts().exists()


def test_approve_naming_the_later_draft_over_a_held_edit_publishes_nothing(client):
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post, "held edit")
    _draft_over_held_edit(post, "moderator draft")
    client.force_login(_moderator())

    resp = _approve(client, post, revision=post.latest_revision_id)

    assert any("changed after this page loaded" in m for m in _messages(resp))
    post.refresh_from_db()
    assert "held edit" not in post.body.raw_data[0]["value"]


def test_a_moderators_draft_of_their_own_live_post_is_not_pending():
    # Finding 1: the old crash clause keyed on revision.user == author, so a
    # moderator's draft of their OWN post was listed, and another moderator's
    # Approve published the work in progress.
    board = _board()
    mod = _moderator("author-mod")
    _topic, post = _live_topic(mod, board)
    from wagtail.actions.edit import EditAction
    from wagtail_forum.blocks import ForumBodyBlock

    draft = post.get_latest_revision_as_object()
    draft.body = ForumBodyBlock().to_python(_body("work in progress"))
    EditAction(draft, user=mod).execute(skip_permission_checks=True)
    post.refresh_from_db()
    assert post.has_unpublished_changes is True

    assert not pending_posts().exists()


def test_a_moderators_crashed_edit_of_a_members_post_is_listed():
    # Finding 1: the revision is saved as the moderator, so the old clause
    # (revision.user == author) dropped it while the API answered "pending".
    from wagtail_forum.blocks import ForumBodyBlock

    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    post.body = ForumBodyBlock().to_python(_body("moderator's crashed edit"))
    with override_settings(WAGTAILFORUM_SPAM_BACKEND=RAISING_BACKEND):
        assert submit_edit_for_moderation(post, _moderator()) == "pending"

    assert list(pending_posts()) == [post]


def test_a_crashed_edit_of_an_account_deleted_authors_post_is_listed():
    from wagtail_forum.blocks import ForumBodyBlock

    board = _board()
    author = _member("leaving")
    _topic, post = _live_topic(author, board)
    Post.objects.filter(pk=post.pk).update(author=None)
    post.refresh_from_db()
    post.body = ForumBodyBlock().to_python(_body("crashed edit"))
    with override_settings(WAGTAILFORUM_SPAM_BACKEND=RAISING_BACKEND):
        assert submit_edit_for_moderation(post, _member("someone")) == "pending"

    assert list(pending_posts()) == [post]


def test_reject_post_without_a_revision_says_so_and_deletes_nothing(client):
    # Finding 4: the POST twin of the GET test above. Without the POST's own
    # "revision is None" check it fell through to "changed after".
    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())

    resp = client.post(_reject_url(opening))

    assert resp.status_code == 302
    assert any("did not name the revision" in m for m in _messages(resp))
    assert not any("changed after" in m for m in _messages(resp))
    assert Topic.objects.filter(pk=topic.pk).exists()


def test_reject_post_of_a_held_edit_says_it_has_no_reject(client):
    board = _board()
    author = _member("newbie")
    _topic, post = _live_topic(author, board)
    _pending_edit(author, post)
    client.force_login(_moderator())

    resp = client.post(_reject_url(post), {"revision": post.latest_revision_id})

    assert any("has no Reject" in m for m in _messages(resp))
    post.refresh_from_db()
    assert post.live is True


def test_reject_post_of_an_opening_post_under_a_live_topic_says_it_has_no_reject(
    client,
):
    board = _board()
    topic, opening = _pending_topic(
        _member("owner"), board, post_author=_member("other")
    )
    admin = User.objects.create_superuser(username="root", email="r@x.io")
    topic.save_revision(user=admin).publish(user=admin)
    opening.refresh_from_db()
    client.force_login(_moderator())

    resp = client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert any("has no Reject" in m for m in _messages(resp))
    assert Post.objects.filter(pk=opening.pk).exists()


def test_reject_of_a_held_reply_never_locks_its_whole_thread(client):
    # Finding 4: only an opening post's Reject may delete its topic, so only
    # it locks the thread. A reply's Reject locks that reply and the topic.
    board = _board()
    author = _member("newbie")
    topic, _opening = _live_topic(author, board)
    reply = _pending_reply(author, topic)
    client.force_login(_moderator())

    sql = _sql_of(
        lambda: client.post(_reject_url(reply), {"revision": reply.latest_revision_id})
    )

    assert _first(sql, _locks("wagtail_forum_post")) is not None
    assert _first(sql, _locks_a_thread) is None
    assert not Post.objects.filter(pk=reply.pk).exists()


def test_reject_of_a_new_topic_locks_its_thread_in_pk_order(client):
    # Finding 4: the pk order is what keeps two whole-thread locks from
    # deadlocking each other.
    board = _board()
    author = _member("newbie")
    topic, opening = _pending_topic(author, board)
    Post.objects.create(topic=topic, author=author, body=_body("draft"), live=False)
    client.force_login(_moderator())
    opening.refresh_from_db()

    sql = _sql_of(
        lambda: client.post(
            _reject_url(opening), {"revision": opening.latest_revision_id}
        )
    )

    thread_lock = sql[_first(sql, _locks_a_thread)]
    # The statement selects only the pk, so Postgres SQL names it `1`; without
    # `.order_by("pk")` it would be Post.Meta.ordering, created_at.
    assert thread_lock.startswith('SELECT "wagtail_forum_post"."id" AS "pk" ')
    assert "ORDER BY 1 ASC FOR UPDATE" in thread_lock


def test_approve_without_a_revision_says_so(client):
    # Finding 7: Approve read a missing revision field as a change.
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board)
    client.force_login(_moderator())

    resp = client.post(_approve_url(post))

    assert any("did not name the revision" in m for m in _messages(resp))
    assert not any("changed after" in m for m in _messages(resp))
    post.refresh_from_db()
    assert post.live is False


def test_approve_and_reject_name_their_row_for_assistive_tech(client):
    # F69: every row's controls were just "Approve" / "Reject"; a screen
    # reader tabbing through the buttons could not tell which post each acts
    # on. Each now carries the row's excerpt as visually hidden text.
    from bs4 import BeautifulSoup

    board = _board()
    author = _member("newbie")
    _topic, opening = _pending_topic(author, board, "Held topic")
    live_topic, _live_opening = _live_topic(author, board, "Live topic")
    reply = _pending_reply(author, live_topic, "held reply")
    client.force_login(_moderator())
    html = client.get(_page_url()).content.decode()

    for post, excerpt in ((opening, "Held topic body"), (reply, "held reply")):
        row = BeautifulSoup(_row(html, post)["_html"], "html.parser")
        approve = row.find("form").find("button")
        reject = row.find("a", class_="no")
        for control in (approve, reject):
            # w-sr-only, not visuallyhidden: Wagtail 8.1 styles only the
            # former, so the latter would print the excerpt on the button.
            assert control.find(class_="visuallyhidden") is None
            hidden = control.find(class_="w-sr-only")
            assert hidden is not None, f"{control.get_text()!r} names no row"
            assert excerpt in hidden.get_text()


# --- The author hears the admin decision (F10) ------------------------------


@pytest.fixture
def decisions():
    """Every moderation_decided sent while the test runs, as what a receiver
    could read off the instance at that moment."""
    from wagtail_forum.signals import moderation_decided

    sent = []

    def receiver(sender, obj, status, **kwargs):
        sent.append(
            {
                "sender": sender,
                "pk": obj.pk,
                "topic_id": obj.topic_id,
                "author_id": obj.author_id,
                "status": status,
            }
        )

    moderation_decided.connect(receiver, weak=False)
    yield sent
    moderation_decided.disconnect(receiver)


def _decision(post, status):
    return {
        "sender": Post,
        "pk": post.pk,
        "topic_id": post.topic_id,
        "author_id": post.author_id,
        "status": status,
    }


def test_approve_tells_the_author_once(client, decisions):
    board = _board()
    author = _member("newbie")
    topic, post = _pending_topic(author, board)
    decisions.clear()  # submit_for_moderation's own "pending"
    client.force_login(_moderator())

    resp = _approve(client, post)

    assert resp.status_code == 302
    assert decisions == [_decision(post, "published")]


def test_approve_of_a_reply_tells_its_author_once(client, decisions):
    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = _pending_reply(_member("replier"), topic)
    decisions.clear()
    client.force_login(_moderator())

    _approve(client, reply)

    assert decisions == [_decision(reply, "published")]


def test_reject_of_a_new_topic_tells_the_author_about_their_post(client, decisions):
    # The target is the topic, deleted with its opening post; the notice is
    # still about the post the author submitted.
    board = _board()
    author = _member("newbie")
    topic, opening = _pending_topic(author, board)
    opening.refresh_from_db()
    decisions.clear()
    client.force_login(_moderator())

    resp = client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert resp.status_code == 302
    assert not Topic.objects.filter(pk=topic.pk).exists()
    assert decisions == [_decision(opening, "rejected")]


def test_reject_of_a_reply_names_the_deleted_post(client, decisions):
    # The target is the post itself, and Model.delete() nulls its pk: the
    # notice must still carry the original one.
    board = _board()
    author = _member("newbie")
    topic, _ = _live_topic(author, board)
    reply = _pending_reply(_member("replier"), topic)
    expected = _decision(reply, "rejected")
    decisions.clear()
    client.force_login(_moderator())

    resp = client.post(_reject_url(reply), {"revision": reply.latest_revision_id})

    assert resp.status_code == 302
    assert not Post.objects.filter(pk=expected["pk"]).exists()
    assert decisions == [expected]
    assert expected["pk"] is not None


def test_a_request_that_decides_nothing_tells_nobody(client, decisions):
    board = _board()
    author = _member("newbie")
    topic, opening = _pending_topic(author, board)
    opening.refresh_from_db()
    seen = opening.latest_revision_id
    _live, live_opening = _live_topic(author, board, "Live topic")
    held_edit = _pending_edit(author, live_opening)
    client.force_login(_moderator())
    decisions.clear()

    # No revision named, a revision the moderator did not see, a held edit
    # (no Reject): nothing decided.
    client.post(_approve_url(opening))
    client.post(_reject_url(opening))
    _approve(client, opening, revision=str(seen) + "0")
    client.post(_reject_url(opening), {"revision": str(seen) + "0"})
    client.post(_reject_url(held_edit), {"revision": held_edit.latest_revision_id})
    assert decisions == []

    # The real decision, then a double-click of Approve and a late Reject:
    # only the first one is news.
    _approve(client, opening, revision=seen)
    _approve(client, opening, revision=seen)
    client.post(_reject_url(opening), {"revision": seen})

    assert decisions == [_decision(opening, "published")]


# --- A moderator's decision says who decided (2026-12-15) ---------------------


@pytest.fixture
def decision_kwargs():
    """The moderator and title each moderation_decided carries (None when
    the sender passed none)."""
    from wagtail_forum.signals import moderation_decided

    sent = []

    def receiver(sender, obj, status, **kwargs):
        moderator = kwargs.get("moderator")
        sent.append(
            (
                status,
                getattr(moderator, "pk", None),
                kwargs.get("topic_title"),
            )
        )

    moderation_decided.connect(receiver, weak=False)
    yield sent
    moderation_decided.disconnect(receiver)


def test_approve_names_the_moderator_and_the_title(client, decision_kwargs):
    board = _board()
    _topic, post = _pending_topic(_member("newbie"), board, "Held approve")
    moderator = _moderator()
    client.force_login(moderator)
    decision_kwargs.clear()

    _approve(client, post)

    assert decision_kwargs == [("published", moderator.pk, "Held approve")]


def test_reject_of_a_new_topic_carries_the_title_captured_before_the_delete(
    client, decision_kwargs
):
    board = _board()
    topic, opening = _pending_topic(_member("newbie"), board, "Held reject")
    opening.refresh_from_db()
    moderator = _moderator()
    client.force_login(moderator)
    decision_kwargs.clear()

    client.post(_reject_url(opening), {"revision": opening.latest_revision_id})

    assert not Topic.objects.filter(pk=topic.pk).exists()
    assert decision_kwargs == [("rejected", moderator.pk, "Held reject")]


def test_the_api_workflow_names_no_moderator(decision_kwargs):
    # Routine routing (a held post, a trusted post): no decision by anyone,
    # so a host must not tell the author anything visible.
    board = _board()
    _pending_topic(_member("newbie"), board)
    _live_topic(_member("trusted"), board)

    assert [(s, m) for s, m, _t in decision_kwargs] == [
        ("pending", None),
        ("published", None),
    ]
