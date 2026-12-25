import pytest
from django.contrib.auth import get_user_model
from django.db import transaction
from wagtail_forum.models import ForumProfile, Topic
from wagtail_forum.services import topics
from wagtail_forum.services.topics import create_topic, submit_topic
from wagtail_forum.tests.factories import make_forum
from wagtail_forum.workflow import ensure_default_workflow

User = get_user_model()
pytestmark = pytest.mark.django_db

BODY = [{"type": "paragraph", "value": "<p>hello there friend</p>"}]


def _create(author, board, slug="swap"):
    return create_topic(
        author=author, board=board, title="Plant swap", slug=slug, body=BODY
    )


def test_creates_a_draft_topic_with_its_opening_post():
    author = User.objects.create_user(username="host")
    board = make_forum()

    topic, opening = _create(author, board)

    topic.refresh_from_db()
    opening.refresh_from_db()
    assert topic.live is False
    assert opening.live is False
    assert (topic.board_id, topic.author_id, topic.slug) == (
        board.pk,
        author.pk,
        "swap",
    )
    assert (opening.topic_id, opening.is_opening_post) == (topic.pk, True)
    assert opening.body[0].block_type == "paragraph"


def test_a_taken_slug_gets_a_suffix():
    author = User.objects.create_user(username="host")
    board = make_forum()

    first, _ = _create(author, board)
    second, _ = _create(author, board)

    assert (first.slug, second.slug) == ("swap", "swap-2")


def test_runs_inside_a_callers_transaction():
    author = User.objects.create_user(username="host")
    board = make_forum()
    _create(author, board)

    with transaction.atomic():
        outer_write = make_forum(name="Outer", slug="outer")
        topic, _ = _create(author, board)
        assert topic.slug == "swap-2"
        assert Topic.objects.filter(board=board).count() == 2

    assert type(outer_write).objects.filter(pk=outer_write.pk).exists()


def test_exhausted_slugs_raise(monkeypatch):
    author = User.objects.create_user(username="host")
    board = make_forum()
    monkeypatch.setattr(topics, "MAX_SLUG_ATTEMPTS", 2)
    _create(author, board)
    _create(author, board)

    with pytest.raises(topics.SlugUnavailable):
        _create(author, board)

    assert Topic.objects.filter(board=board).count() == 2


def test_a_crashing_spam_backend_leaves_it_pending(settings):
    settings.WAGTAILFORUM_SPAM_BACKEND = (
        "wagtail_forum.tests.api.test_topic_create.RaisingSpamBackend"
    )
    ensure_default_workflow()
    author = User.objects.create_user(username="new")
    ForumProfile.for_user(author)
    topic, opening = _create(author, make_forum())

    assert submit_topic(opening, author) == "pending"

    topic.refresh_from_db()
    opening.refresh_from_db()
    assert (topic.live, opening.live) == (False, False)


def test_a_crashing_submission_leaves_it_pending(monkeypatch, caplog):
    def boom(obj, user):
        raise RuntimeError("workflow down")

    monkeypatch.setattr(topics, "submit_for_moderation", boom)
    author = User.objects.create_user(username="host")
    _, opening = _create(author, make_forum())

    assert submit_topic(opening, author) == "pending"
    assert f"submit_for_moderation failed for post {opening.pk}" in caplog.text
