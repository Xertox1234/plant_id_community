"""A cover that only an unpublished draft uses, given up by its event. Here
rather than in the package because the drafts are the blog's and the forum's."""

import logging
from datetime import date, timedelta

import pytest
from apps.blog.models import BlogIndexPage, BlogPostPage
from django.db import connection
from django.utils import timezone
from wagtail.images import get_image_model
from wagtail.models import Collection, ReferenceIndex, Revision, Site
from wagtail_events import covers
from wagtail_events.erasure import erase_user_events, release_held_events
from wagtail_events.images import replace_cover
from wagtail_events.models import Event, EventReport
from wagtail_events.services import remove_event
from wagtail_events.tests import image_files as files
from wagtail_events.tests.factories import make_event
from wagtail_forum.models import Forum, Post, Topic

pytestmark = pytest.mark.django_db

DAY = timedelta(days=1)


@pytest.fixture
def event(make_user):
    return make_event(make_user("host"))


@pytest.fixture
def cover(event):
    replace_cover(event, files.jpeg(), event.host)
    event.refresh_from_db()
    return event.cover


@pytest.fixture
def post(make_user):
    page = BlogPostPage(
        title="Repotting",
        author=make_user("writer"),
        publish_date=date(2027, 4, 1),
        introduction="<p>Hello</p>",
        content_blocks=[("heading", "Hello")],
    )
    Site.objects.get(is_default_site=True).root_page.add_child(instance=page)
    return page


def embed(image):
    return f'<p><embed embedtype="image" id="{image.pk}" format="left" alt="A"/></p>'


def spotlight(image):
    return (
        "plant_spotlight",
        {
            "plant_name": "Fern",
            "description": "<p>A fern</p>",
            "care_difficulty": "easy",
            "image": image,
        },
    )


def give_up(event, how):
    """Two ways for an event to stop using its cover for good."""
    if how == "removed":  # from the cover collection
        remove_event(event, actor=None)
        return
    EventReport.objects.create(event=event, reason=EventReport.UNSAFE)
    erase_user_events(event.host, hold_until=timezone.now())
    image = get_image_model().objects.get(pk=event.cover_id)
    image.collection = Collection.get_first_root_node().add_child(name="Evidence")
    image.save(update_fields=["collection"])
    assert release_held_events(timezone.now()) == 1


def survives(image):
    return get_image_model().objects.filter(pk=image.pk).exists()


BOTH = pytest.mark.parametrize("how", ["removed", "held and moved"])


@BOTH
@pytest.mark.parametrize("place", ["rich text", "paragraph", "image block", "photo"])
def test_a_cover_used_only_in_a_pages_draft_stays(event, cover, post, place, how):
    if place == "rich text":
        post.introduction = embed(cover)
    elif place == "paragraph":
        post.content_blocks = [("paragraph", embed(cover))]
    elif place == "image block":
        post.content_blocks = [spotlight(cover)]
    else:
        post.featured_image = cover
    post.save_revision()

    give_up(event, how)

    assert survives(cover)


@BOTH
def test_a_cover_used_only_in_a_snippets_draft_stays(event, cover, make_user, how):
    author = make_user("author")
    topic = Topic.objects.create(
        board=Forum.objects.create(name="Ferns", slug="ferns"),
        title="T",
        slug="t",
        author=author,
    )
    reply = Post.objects.create(topic=topic, author=author, body=[("heading", "Hi")])
    image = {"image": cover.pk, "alt_text": "A fern", "decorative": False}
    reply.body = [{"type": "image", "value": image}]
    reply.save_revision()

    give_up(event, how)

    assert survives(cover)


@BOTH
def test_a_scheduled_revision_keeps_a_cover_that_the_latest_has_not(
    event, cover, post, how
):
    post.introduction = embed(cover)
    post.save_revision(approved_go_live_at=timezone.now() + DAY)
    post.introduction = "<p>Hello</p>"
    post.save_revision()

    give_up(event, how)

    assert survives(cover)


@BOTH
@pytest.mark.parametrize("then", ["drafted", "published"])
def test_an_old_revision_does_not_keep_a_cover(event, cover, post, how, then):
    post.introduction = embed(cover)
    post.save_revision()
    post.introduction = "<p>Hello</p>"
    latest = post.save_revision()
    if then == "published":
        latest.publish()

    give_up(event, how)

    assert not survives(cover)


@BOTH
def test_another_things_equal_id_in_a_draft_does_not_keep_a_cover(
    event, cover, post, how
):
    post.introduction = f'<p><a linktype="page" id="{cover.pk}">{cover.pk}</a></p>'
    post.content_blocks = [("heading", str(cover.pk))]
    post.reading_time = cover.pk
    post.save_revision()

    give_up(event, how)

    assert not survives(cover)


@BOTH
def test_a_draft_that_cannot_be_read_keeps_the_cover(
    event, cover, post, monkeypatch, caplog, how
):
    draft = post.save_revision()

    def broken(self):
        raise ValueError(f"cannot read {self.object_str}")

    monkeypatch.setattr(Revision, "as_object", broken)

    with caplog.at_level(logging.WARNING, logger="wagtail_events"):
        give_up(event, how)

    assert survives(cover)
    [line] = [r.getMessage() for r in caplog.records if r.name == "wagtail_events"]
    assert f"revision {draft.pk}" in line and f"image {cover.pk}" in line
    assert "ValueError" in line
    assert post.title not in line and event.title not in line


@pytest.mark.parametrize("where", ["draft", "content type"])
def test_a_database_error_is_not_a_draft_that_cannot_be_read(
    event, cover, post, monkeypatch, caplog, where
):
    """It has broken the release's transaction: that event waits for the next
    run, and the error is not taken for an answer."""

    def broken(*args):
        with connection.cursor() as cursor:
            cursor.execute("SELECT 1 / 0")

    post.save_revision()
    EventReport.objects.create(event=event, reason=EventReport.UNSAFE)
    erase_user_events(event.host, hold_until=timezone.now())
    if where == "draft":
        monkeypatch.setattr(Revision, "as_object", broken)
    else:
        # Only once the reference index, which asks the same, has answered.
        monkeypatch.setattr(covers, "_draft_uses", asked_with(broken, monkeypatch))

    with caplog.at_level(logging.DEBUG, logger="wagtail_events"):
        assert release_held_events(timezone.now()) == 0

    [line] = [r for r in caplog.records if r.name == "wagtail_events"]
    assert line.levelno == logging.ERROR
    assert line.getMessage() == (
        f"[ERASURE] held event {event.pk} could not be erased: DataError"
    )
    assert Event.objects.filter(pk=event.pk).exists() and survives(cover)


def asked_with(content_type, monkeypatch):
    """``_draft_uses`` with the content type lookup replaced."""
    real = covers._draft_uses

    def ask(*args):
        monkeypatch.setattr(ReferenceIndex, "_get_base_content_type", content_type)
        return real(*args)

    return ask


def test_a_cover_whose_content_type_cannot_be_told_stays(
    event, cover, post, monkeypatch, caplog
):
    def broken(*args):
        raise ValueError

    post.save_revision()
    monkeypatch.setattr(covers, "_draft_uses", asked_with(broken, monkeypatch))
    with caplog.at_level(logging.DEBUG, logger="wagtail_events"):
        give_up(event, "removed")
    assert survives(cover)
    assert "could not be read: ValueError" in caplog.text


def test_a_workers_time_limit_is_not_a_draft_that_cannot_be_read(
    event, cover, post, monkeypatch
):
    class SoftTimeLimitExceeded(Exception):
        """Billiard's, by name: the package does not import Celery."""

    def stopped(self):
        raise SoftTimeLimitExceeded

    post.save_revision()
    monkeypatch.setattr(Revision, "as_object", stopped)

    with pytest.raises(SoftTimeLimitExceeded):
        give_up(event, "removed")


def test_only_drafts_and_scheduled_revisions_are_read(event, cover, post, monkeypatch):
    index = BlogIndexPage(title="Blog")
    Site.objects.get(is_default_site=True).root_page.add_child(instance=index)
    index.save_revision().publish()  # Nothing unpublished on this one.
    post.save_revision()
    latest = post.save_revision()
    read = []
    real = Revision.as_object
    monkeypatch.setattr(
        Revision, "as_object", lambda self: read.append(self.pk) or real(self)
    )

    give_up(event, "removed")

    assert read == [latest.pk]
