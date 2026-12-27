"""Staff logs after an account deletion: rows whose object was already gone, and
rows about the member or something of theirs."""

import pytest
from apps.users.constants import DELETED_LOG_LABEL
from apps.users.deletion import erase_django_data
from apps.users.models import UserPlantCollection
from django.contrib.admin.models import CHANGE, LogEntry
from django.contrib.auth import get_user_model
from django.test import override_settings
from django.urls import reverse
from wagtail.actions.delete import DeleteAction
from wagtail.log_actions import log
from wagtail.models import ModelLogEntry
from wagtail_forum.models import ForumProfile, Post, Report, Topic
from wagtail_forum.services.forum_structure import delete_topics
from wagtail_forum.services.topics import create_topic, submit_topic
from wagtail_forum.tests.factories import make_forum
from wagtail_forum.workflow import ensure_default_workflow

from .test_account_erasure import _record, _rows_naming

pytestmark = pytest.mark.django_db

NEEDLE = "wisteria9lane"


@pytest.fixture
def target(db):
    return get_user_model().objects.create_user(
        username=NEEDLE, email="gone@example.test", password="x" * 16
    )


@pytest.fixture
def other(db):
    return get_user_model().objects.create_user(
        username="bystander", email="bystander@example.org", password="x" * 16
    )


@pytest.fixture
def staff(db):
    return get_user_model().objects.create_superuser(
        username="moderator", email="mod@example.org", password="x" * 16
    )


@pytest.fixture
def board(db):
    ensure_default_workflow()
    return make_forum(name="General", slug="general")


def _renamed_topic(author, board, title):
    """Made as the API makes one, then renamed, so the log holds both titles."""
    topic, opening = create_topic(
        author=author,
        board=board,
        title=title,
        slug=title.lower().replace(" ", "-"),
        body=[{"type": "paragraph", "value": "<p>words</p>"}],
    )
    submit_topic(opening, author)
    topic.refresh_from_db()
    topic.title = f"{title} again"
    topic.save_revision(user=author).publish(skip_permission_checks=True)
    return topic


def _logged(needle):
    return [hit for hit in _rows_naming(needle) if hit[0].endswith("LogEntry")]


def test_a_topic_staff_deleted_first_leaves_no_title(target, other, staff, board):
    topic = _renamed_topic(target, board, "Fern at 12 Birch")
    kept = _renamed_topic(other, board, "Cacti at 40 Oak")
    pk, kept_pk = topic.pk, kept.pk
    for doomed in (topic, kept):
        DeleteAction(doomed, user=staff).execute(skip_permission_checks=True)
    # While the author has an account, staff can still read what was deleted.
    assert {field for _, field, _ in _logged("12 Birch")} == {"label", "data"}
    before = list(
        ModelLogEntry.objects.filter(object_id=str(pk)).values_list(
            "action", "user", "timestamp"
        )
    )

    erase_django_data(_record(target))

    assert _rows_naming("12 Birch") == []
    rows = ModelLogEntry.objects.filter(object_id=str(pk))
    assert list(rows.values_list("action", "user", "timestamp")) == before
    assert {row.label for row in rows if "Post #" not in row.label} == {
        DELETED_LOG_LABEL
    }
    assert all(row.message for row in rows)
    others = ModelLogEntry.objects.filter(
        object_id=str(kept_pk), action="wagtail.delete"
    )
    assert [row.label for row in others] == ["Cacti at 40 Oak again"]


def test_a_topic_deleted_with_its_forum_leaves_no_title(target, board):
    _renamed_topic(target, board, "Fern at 12 Birch")
    delete_topics(board)
    assert not Topic.objects.exists()
    assert _logged("12 Birch")

    erase_django_data(_record(target))

    assert _rows_naming("12 Birch") == []


@override_settings(WAGTAILFORUM_SPAM_BANNED_WORDS=["12 birch"])
@pytest.mark.parametrize("held", [False, True])
def test_a_deleted_posts_spam_reason_leaves_the_log(target, other, staff, board, held):
    """The reason can quote the post. A held post has lost its author by the time
    it is deleted."""
    topic = _renamed_topic(other, board, "Cacti")
    reply = Post.objects.create(
        topic=topic,
        author=target,
        live=False,
        body=[{"type": "paragraph", "value": "<p>I live at 12 birch</p>"}],
    )
    submit_topic(reply, target)
    assert {field for _, field, _ in _logged("12 birch")} == {"data"}
    if held:
        Report.objects.create(post=reply, reporter=other, reason=Report.ABUSE)
        erase_django_data(_record(target))
        reply.refresh_from_db()
        assert reply.erase_after is not None
    DeleteAction(reply, user=staff).execute(skip_permission_checks=True)
    if not held:
        assert _logged("12 birch")
        erase_django_data(_record(target))

    assert _rows_naming("12 birch") == []


def test_staff_edits_of_the_member_lose_the_name_but_stay(target, other, staff):
    profile = ForumProfile.for_user(target)
    profile.display_name = f"Pat {NEEDLE}"
    profile.save()
    for edited in (target, profile, other):
        log(instance=edited, action="wagtail.edit", user=staff)
    assert len(_logged(NEEDLE)) >= 2

    erase_django_data(_record(target))

    assert _rows_naming(NEEDLE) == []
    rows = ModelLogEntry.objects.filter(action="wagtail.edit", user=staff)
    assert sorted(row.label for row in rows) == [
        DELETED_LOG_LABEL,
        DELETED_LOG_LABEL,
        "bystander",
    ]


def test_django_admin_edits_lose_the_name_but_stay(target, other, staff, client):
    collection = UserPlantCollection.objects.create(user=target, name="Favourites")
    client.force_login(staff)
    url = reverse("admin:users_userplantcollection_change", args=[collection.pk])
    response = client.post(url, {"user": target.pk, "name": "Ferns"})
    assert response.status_code == 302, response.context["adminform"].form.errors
    for edited in (target, other):
        LogEntry.objects.log_actions(
            staff.pk, [edited], CHANGE, change_message=f"Was {edited.username}"
        )
    assert len(_logged(NEEDLE)) >= 2

    erase_django_data(_record(target))

    assert _rows_naming(NEEDLE) == []
    assert LogEntry.objects.filter(user=staff).count() == 3
    kept = LogEntry.objects.get(object_id=str(other.pk), object_repr="bystander")
    assert kept.change_message == "Was bystander"
