"""Erasing a deleted account's Django, forum and email data (Plan B, task 3).

``erase_django_data`` runs the ``forum``, ``email`` and ``django`` steps of a
``DeletedAccount`` in order, each recorded in ``steps_done`` once it commits,
so a crashed run resumes where it stopped.
"""

import io
from datetime import date, timedelta
from pathlib import Path
from unittest.mock import patch

import pytest
from apps.users import deletion
from apps.users.constants import (
    DELETED_ACCOUNT_REASON_SELF,
    DELETED_ACCOUNT_REASON_UNDER_13,
    DELETED_QUOTE_TEXT,
    DELETED_TOPIC_TITLE,
    FORUM_HELD_POST_DAYS,
)
from apps.users.deletion import email_hash, erase_django_data, erase_post
from apps.users.models import DeletedAccount
from django.apps import apps
from django.contrib.auth import get_user_model
from django.contrib.contenttypes.models import ContentType
from django.core.files.base import ContentFile
from django.db.models import CharField, F, TextField
from django.db.models.functions import Cast
from django.test import override_settings
from django.utils import timezone
from PIL import Image as PILImage
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail_forum.models import (
    Conversation,
    Message,
    Notification,
    Post,
    Reaction,
    Report,
    Topic,
)
from wagtail_forum.tests.factories import make_forum

User = get_user_model()

pytestmark = pytest.mark.django_db

# Distinctive, so an ``icontains`` search cannot false-positive on a short word.
USERNAME = "erasetarget7f3a"
EMAIL = "Gone.Q9x2@Example.test"


# --- the "no identifying rows" walk ----------------------------------------


def _rows_naming(needle):
    """Every ``(model label, field, pk)`` whose text holds ``needle``.

    Walks every installed model's CharField and TextField (EmailField,
    SlugField and URLField are CharFields) and every JSON column
    (JSONField, StreamField) cast to text. Base managers, so no custom
    manager hides a row.
    """
    hits = []
    for model in apps.get_models():
        opts = model._meta
        if opts.proxy or not opts.managed:
            continue
        for field in opts.concrete_fields:
            if isinstance(field, (CharField, TextField)):
                rows = model._base_manager.filter(
                    **{f"{field.attname}__icontains": needle}
                )
            elif field.get_internal_type() == "JSONField":
                rows = model._base_manager.annotate(
                    _as_text=Cast(F(field.attname), TextField())
                ).filter(_as_text__icontains=needle)
            else:
                continue
            for pk in rows.values_list("pk", flat=True):
                hits.append((opts.label, field.name, pk))
    return hits


def _is_post_search_entry(pk, post_pks):
    """Whether IndexEntry ``pk`` is the search-index copy of one of
    ``post_pks``: the same text as that post's body, not a separate copy."""
    from wagtail.search.models import IndexEntry

    entry = IndexEntry.objects.get(pk=pk)
    return entry.content_type.model_class() is Post and int(entry.object_id) in post_pks


def _unexpected(hits, *, kept_post_pks=()):
    """Hits outside the brief's allowed exceptions: the pending
    ``DeletedAccount.email``, ``EmailSuppression`` (a hash only, so it can
    never hold the needle) and OTHER users' post bodies (quotes), including
    the search index's copy of those bodies."""
    unexpected = []
    for label, field, pk in hits:
        if (label, field) == ("users.DeletedAccount", "email"):
            continue
        if (label, field) == ("wagtail_forum.Post", "body") and pk in kept_post_pks:
            continue
        if label == "wagtailsearch.IndexEntry" and _is_post_search_entry(
            pk, kept_post_pks
        ):
            continue
        unexpected.append((label, field, pk))
    return unexpected


# --- fixtures ---------------------------------------------------------------


@pytest.fixture
def roots(tmp_path):
    media = tmp_path / "media"
    private = tmp_path / "private"
    media.mkdir()
    private.mkdir()
    with override_settings(MEDIA_ROOT=str(media), SCAN_PHOTO_LOCAL_ROOT=str(private)):
        yield media, private


def _png_bytes():
    buf = io.BytesIO()
    PILImage.new("RGB", (64, 64), (20, 140, 40)).save(buf, "PNG")
    return buf.getvalue()


def _jpeg_bytes():
    buf = io.BytesIO()
    PILImage.new("RGB", (64, 64), (40, 120, 40)).save(buf, "JPEG")
    return buf.getvalue()


def _image(uploader, title="leaf"):
    return get_image_model().objects.create(
        title=title, file=get_test_image_file(), uploaded_by_user=uploader
    )


def _record(user):
    return DeletedAccount.objects.create(
        user_id=user.pk,
        email=user.email,
        email_hash=email_hash(user.email),
        reason=DELETED_ACCOUNT_REASON_SELF,
    )


@pytest.fixture
def target(db):
    return User.objects.create_user(username=USERNAME, email=EMAIL, password="x" * 16)


@pytest.fixture
def other(db):
    return User.objects.create_user(
        username="bystander", email="bystander@example.org", password="x" * 16
    )


@pytest.fixture
def board(db):
    return make_forum(name="General", slug="general")


def _topic(board, author, title="Fern trouble", slug="fern-trouble"):
    return Topic.objects.create(board=board, title=title, slug=slug, author=author)


def _post(topic, author, body, *, opening=False):
    return Post.objects.create(
        topic=topic, author=author, is_opening_post=opening, live=True, body=body
    )


def _blog_post(author):
    from apps.blog.models import BlogIndexPage, BlogPostPage
    from wagtail.models import Locale, Page, Site

    locale, _ = Locale.objects.get_or_create(language_code="en")
    site = Site.objects.filter(is_default_site=True).first()
    if site is not None:
        root = site.root_page
    else:
        root = Page.objects.filter(depth=1).first() or Page.add_root(
            title="Root", locale=locale
        )
        Site.objects.create(hostname="localhost", root_page=root, is_default_site=True)
    index = BlogIndexPage(title="Blog", slug="erasure-blog")
    root.add_child(instance=index)
    page = BlogPostPage(
        title="Repotting",
        slug="repotting",
        author=author,
        publish_date=timezone.now().date(),
        introduction="intro",
    )
    index.add_child(instance=page)
    return page


# --- tests ------------------------------------------------------------------


def test_erasure_leaves_no_identifying_rows(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    from apps.blog.models import BlogNewsletter, BlogPostView
    from apps.core.models import EmailNotification, PushDevice
    from apps.garden_calendar.models import GardenBed, Plant
    from apps.plant_identification.scan_models import ScanJob, ScanJobImage
    from apps.users.models import (
        OnboardingAnalytics,
        OnboardingProgress,
        PushSubscription,
        UserPlantCollection,
    )
    from auditlog import get_logentry_model
    from rest_framework_simplejwt.token_blacklist.models import OutstandingToken
    from rest_framework_simplejwt.tokens import RefreshToken
    from wagtail_forum.models import ForumProfile

    media, private = roots
    LogEntry = get_logentry_model()

    # Avatar.
    target.avatar.save("a.png", ContentFile(_png_bytes()), save=True)
    avatar_path = media / target.avatar.name

    # Garden bed and plant (both audited; the bed's object_repr names the user).
    bed = GardenBed.objects.create(owner=target, name="Back bed", bed_type="raised")
    Plant.objects.create(
        owner=target,
        garden_bed=bed,
        common_name="Tomato",
        health_status="healthy",
        growth_stage="seedling",
        planted_date=date(2026, 5, 1),
    )

    # An audited collection outside the garden app: its LogEntry
    # object_repr is "<username>'s Favourites".
    UserPlantCollection.objects.create(user=target, name="Favourites")

    # Scan job with a photo.
    job = ScanJob.objects.create(
        user=target, mode="diagnose", local_date=date(2026, 11, 2)
    )
    photo = ScanJobImage.objects.create(
        job=job, role="leaf", image=ContentFile(_jpeg_bytes(), name="x.jpg")
    )
    photo_path = private / photo.image.name

    # Forum: a topic and a post with an image, a reply by someone else that
    # quotes the user by name, a DM, a report the user filed, a reaction and
    # a notification the user caused.
    topic = _topic(board, target)
    image = _image(target)
    image_path = media / image.file.name
    own_post = _post(
        topic, target, [("image", {"image": image, "alt_text": "a fern"})], opening=True
    )
    reply = _post(topic, other, [("quote", f"{USERNAME} said ferns like shade")])
    other_topic = _topic(board, other, title="Cacti", slug="cacti")
    other_post = _post(other_topic, other, [("quote", "spines")], opening=True)
    Reaction.objects.create(post=other_post, user=target, reaction_type=Reaction.LIKE)
    Reaction.recount(other_post)
    assert other_post.reaction_counts == {"like": 1}
    Report.objects.create(post=other_post, reporter=target, reason=Report.SPAM)
    conversation = Conversation.between(target, other)
    Message.objects.create(conversation=conversation, sender=target, body="hi there")
    Notification.objects.create(
        recipient=other, actor=target, verb="reply", topic=topic, post=own_post
    )
    profile, _ = ForumProfile.objects.get_or_create(user=target)
    profile.fcm_token = "fcm-token-abc"
    profile.save()

    # Email and logs.
    BlogNewsletter.objects.create(email=EMAIL.upper())
    EmailNotification.objects.create(
        email_type="welcome", recipient_email=EMAIL, user=target, subject="Welcome"
    )
    EmailNotification.objects.create(
        email_type="digest", recipient_email=EMAIL.lower(), user=None, subject="Digest"
    )
    BlogPostView.objects.create(
        post=_blog_post(other), user=target, ip_address="203.0.113.7", user_agent="UA"
    )
    RefreshToken.for_user(target)

    # Devices and analytics.
    PushDevice.objects.create(user=target, token="device-token-1", platform="ios")
    PushSubscription.objects.create(
        user=target,
        endpoint="https://fcm.googleapis.com/fcm/send/erasure",
        p256dh_key="BPk-key",
        auth_key="auth-value",  # pragma: allowlist secret
    )
    progress = OnboardingProgress.objects.create(user=target)
    OnboardingAnalytics.objects.create(
        user=target,
        onboarding_progress=progress,
        action_type="step_started",
        step_name="welcome",
        ip_address="198.51.100.4",
    )

    # An audit row the user is the ACTOR of, on someone else's object.
    LogEntry.objects.create(
        content_type=ContentType.objects.get_for_model(User),
        object_pk=str(other.pk),
        object_id=other.pk,
        object_repr="bystander",
        action=LogEntry.Action.UPDATE,
        changes={"bio": ["", "edited"]},
        actor=target,
        actor_email=EMAIL,
    )
    # Sanity: the fixture really does name the user in the audit log.
    assert LogEntry.objects.filter(object_pk=str(target.pk)).exists()
    assert _rows_naming(USERNAME) and _rows_naming(EMAIL)

    record = _record(target)
    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(record)

    assert not User.objects.filter(pk=record.user_id).exists()
    assert not avatar_path.exists()
    assert not photo_path.exists()
    assert not image_path.exists()
    assert not get_image_model().objects.filter(pk=image.pk).exists()
    other_post.refresh_from_db()
    assert other_post.reaction_counts == {}
    assert Message.objects.filter(conversation=conversation).count() == 1

    # Rows that carry no username or email text, so the walk below cannot
    # see them: they must be gone by count.
    uid = record.user_id
    assert PushDevice.objects.filter(user_id=uid).count() == 0
    assert PushDevice.objects.filter(token="device-token-1").count() == 0
    assert PushSubscription.objects.filter(user_id=uid).count() == 0
    assert ScanJob.objects.filter(user_id=uid).count() == 0
    assert ScanJobImage.objects.filter(job_id=job.pk).count() == 0
    assert GardenBed.objects.filter(pk=bed.pk).count() == 0
    assert Plant.objects.filter(owner_id=uid).count() == 0
    assert OutstandingToken.objects.filter(user_id=uid).count() == 0
    assert BlogPostView.objects.filter(user_id=uid).count() == 0
    assert BlogPostView.objects.filter(ip_address="203.0.113.7").count() == 0
    assert OnboardingAnalytics.objects.filter(ip_address="198.51.100.4").count() == 0
    assert ForumProfile.objects.filter(user_id=uid).count() == 0

    kept = {reply.pk}
    assert _unexpected(_rows_naming(USERNAME), kept_post_pks=kept) == []
    assert _unexpected(_rows_naming(EMAIL), kept_post_pks=kept) == []
    assert _unexpected(_rows_naming(EMAIL.lower()), kept_post_pks=kept) == []


def test_post_with_open_report_is_held(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    topic = _topic(board, other)
    _post(topic, other, [("quote", "opening")], opening=True)
    image = _image(target)
    image_path = Path(image.file.path)
    body = [("image", {"image": image, "alt_text": "x"}), ("quote", "rude words")]
    held = _post(topic, target, body)
    Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)
    before = timezone.now()

    record = _record(target)
    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(record)

    held.refresh_from_db()
    assert held.author_id is None
    assert held.erase_after is not None
    assert (
        before + timedelta(days=FORUM_HELD_POST_DAYS)
        <= held.erase_after
        <= timezone.now() + timedelta(days=FORUM_HELD_POST_DAYS)
    )
    assert [block.block_type for block in held.body] == ["image", "quote"]
    assert get_image_model().objects.filter(pk=image.pk).exists()
    assert image_path.exists()
    assert not User.objects.filter(pk=record.user_id).exists()


def test_an_auto_hidden_report_also_holds_the_post(target, other, board):
    topic = _topic(board, other)
    held = _post(topic, target, [("quote", "rude words")])
    Report.objects.create(
        post=held, reporter=other, reason=Report.ABUSE, status=Report.AUTO_HIDDEN
    )

    erase_django_data(_record(target))

    held.refresh_from_db()
    assert held.erase_after is not None
    assert len(held.body) == 1


def test_a_resolved_report_does_not_hold_the_post(target, other, board):
    topic = _topic(board, other)
    post = _post(topic, target, [("quote", "fine words")])
    Report.objects.create(
        post=post, reporter=other, reason=Report.SPAM, status=Report.DISMISSED
    )

    erase_django_data(_record(target))

    post.refresh_from_db()
    assert post.erase_after is None
    assert len(post.body) == 0


def test_erase_post_deletes_its_images(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    topic = _topic(board, other)
    own = _image(target, "own")
    shared = _image(target, "shared")
    own_path = Path(own.file.path)
    released = _post(
        topic,
        None,
        [
            ("image", {"image": own, "alt_text": ""}),
            ("image", {"image": shared, "alt_text": ""}),
        ],
    )
    _post(topic, other, [("image", {"image": shared, "alt_text": ""})])

    with django_capture_on_commit_callbacks(execute=True):
        erase_post(released)

    assert not get_image_model().objects.filter(pk=own.pk).exists()
    assert not own_path.exists()
    assert get_image_model().objects.filter(pk=shared.pk).exists()


def test_erase_post_removes_body_and_revisions(target, other, board):
    topic = _topic(board, other)
    post = _post(topic, target, [("quote", "first")])
    post.save_revision(user=target)
    post.body = [("quote", "second")]
    post.save_revision(user=target)
    assert post.revisions.count() == 2
    post.erase_after = timezone.now()
    post.save()

    erase_post(post)

    post.refresh_from_db()
    assert len(post.body) == 0
    assert post.author_id is None
    assert post.erase_after is None
    assert post.revisions.count() == 0
    assert post.latest_revision_id is None


def test_topic_title_becomes_deleted_and_replies_remain(target, other, board):
    topic = _topic(board, target)
    topic.save_revision(user=target)
    _post(topic, target, [("quote", "my question")], opening=True)
    reply = _post(topic, other, [("quote", "an answer")])

    erase_django_data(_record(target))

    topic.refresh_from_db()
    assert topic.title == DELETED_TOPIC_TITLE
    assert topic.author_id is None
    assert topic.revisions.count() == 0
    reply.refresh_from_db()
    assert [block.value for block in reply.body] == ["an answer"]
    assert reply.author_id == other.pk


# --- topic extras: poll, tags, identification, slug (audit 2026-11-24 F82) ---

# Distinctive, so the all-tables walk cannot hit it by accident.
NEEDLE = "zqelmstreet12"


def _loaded_topic(board, author):
    """A topic whose every author-written part spells ``NEEDLE``."""
    from wagtail.contrib.redirects.models import Redirect
    from wagtail_forum.models import ForumIdentificationAttachment, Poll, PollOption

    topic = _topic(board, author, title=f"Fern at {NEEDLE}", slug=f"older-{NEEDLE}")
    topic.slug = f"fern-{NEEDLE}"
    topic.save()  # leaves an automatic redirect from the older slug
    Redirect.add_redirect("/vanity", topic.get_absolute_url())
    topic.tags.add(f"tag-{NEEDLE}")
    ForumIdentificationAttachment.objects.create(
        topic=topic,
        provider=f"p-{NEEDLE}",
        candidates=[{"name": NEEDLE, "scientific_name": "", "confidence": 0.5}],
        identification_result_id=f"r-{NEEDLE}",
    )
    poll = Poll.objects.create(topic=topic, question=f"Who lives at {NEEDLE}?")
    for order in (0, 1):
        PollOption.objects.create(poll=poll, text=f"{NEEDLE} {order}", order=order)
    return topic


def _assert_topic_neutral(topic):
    from wagtail.contrib.redirects.models import Redirect

    topic = Topic.objects.get(pk=topic.pk)
    assert topic.title == DELETED_TOPIC_TITLE
    assert NEEDLE not in topic.slug
    assert topic.tags.count() == 0
    assert topic.identification.candidates == []
    assert topic.identification.provider == ""
    assert topic.identification.identification_result_id == ""
    assert NEEDLE not in topic.poll.question
    assert all(NEEDLE not in option.text for option in topic.poll.options.all())
    assert not Redirect.objects.filter(old_path__contains=NEEDLE).exists()
    assert not Redirect.objects.filter(redirect_link__contains=NEEDLE).exists()
    assert not Redirect.objects.filter(redirect_link=topic.get_absolute_url()).exists()


def _titles_kept_by_taggit(hits):
    """Minus the shared tag vocabulary: a tag is not the topic's own row."""
    return [hit for hit in hits if hit[0] != "taggit.Tag"]


def test_topic_extras_are_neutralised_and_votes_are_kept(target, other, board):
    from wagtail_forum.models import PollVote

    topic = _loaded_topic(board, target)
    _post(topic, target, [("quote", "my question")], opening=True)
    first = topic.poll.options.first()
    PollVote.objects.create(poll=topic.poll, option=first, user=other)
    another = _topic(board, other, title="Cacti", slug="cacti")
    another.tags.add("succulent")

    erase_django_data(_record(target))

    _assert_topic_neutral(topic)
    results = Topic.objects.get(pk=topic.pk).poll.results()
    assert results["total_votes"] == 1
    assert [o["vote_count"] for o in results["options"]] == [1, 0]
    assert _titles_kept_by_taggit(_rows_naming(NEEDLE)) == []
    another.refresh_from_db()
    assert another.slug == "cacti"
    assert [t.name for t in another.tags.all()] == ["succulent"]


def test_erased_topic_loses_its_event(target, other, board):
    from apps.events_host.models import EventThread
    from apps.users.deletion import erase_topic
    from wagtail_events.tests.factories import make_event

    topic = _topic(board, target)
    kept = _topic(board, other, title="Cacti", slug="cacti")
    event, another = make_event(target), make_event(other)
    EventThread.objects.create(event=event, topic=topic)
    kept_link = EventThread.objects.create(event=another, topic=kept)

    erase_topic(topic)

    assert Topic.objects.filter(pk=topic.pk).exists()
    assert type(event).objects.filter(pk=event.pk).exists()
    assert list(EventThread.objects.all()) == [kept_link]


# --- Wagtail's log keeps words of its own -------------------------------------


def _logged(needle):
    return [hit for hit in _rows_naming(needle) if hit[0].endswith("LogEntry")]


def _published_topic(author, board):
    """A topic as the API makes one, so that Wagtail logs it, then renamed."""
    from wagtail_forum.services.topics import create_topic, submit_topic
    from wagtail_forum.workflow import ensure_default_workflow

    ensure_default_workflow()
    topic, opening = create_topic(
        author=author,
        board=board,
        title="Fern at firstname7q",
        slug="fern",
        body=[{"type": "paragraph", "value": f"<p>I live at {NEEDLE}</p>"}],
    )
    submit_topic(opening, author)
    topic.refresh_from_db()
    topic.title = f"Fern at {NEEDLE}"
    topic.save_revision(user=author).publish(skip_permission_checks=True)
    assert {field for _, field, _ in _logged("firstname7q")} == {"label", "data"}
    assert {field for _, field, _ in _logged(NEEDLE)} == {"label", "data"}
    return topic, opening


def test_an_erased_topics_titles_leave_the_log(target, other, board):
    from wagtail.models import ModelLogEntry

    topic, _ = _published_topic(target, board)
    kept = _topic(board, other, title="Cacti", slug="cacti")
    kept.save_revision(user=other).publish(skip_permission_checks=True)
    before = ModelLogEntry.objects.for_instance(topic).count()

    _erase(target)

    assert _rows_naming(NEEDLE) == _rows_naming("firstname7q") == []
    log = ModelLogEntry.objects.for_instance(topic)
    assert log.count() == before
    assert {entry.label for entry in log} == {DELETED_TOPIC_TITLE}
    assert all(entry.message for entry in log)
    assert {e.label for e in ModelLogEntry.objects.for_instance(kept)} == {"Cacti"}


def test_a_held_topics_titles_leave_the_log_at_once(target, other, board):
    _, opening = _published_topic(target, board)
    Report.objects.create(post=opening, reporter=other, reason=Report.ABUSE)

    _erase(target)

    opening.refresh_from_db()
    assert opening.erase_after is not None
    assert _logged(NEEDLE) == _logged("firstname7q") == []


@override_settings(WAGTAILFORUM_SPAM_BANNED_WORDS=[NEEDLE])
def test_the_spam_checks_reason_leaves_the_log_of_an_erased_post(target, board):
    """The reason can quote the post."""
    from wagtail_forum.services.topics import create_topic, submit_topic
    from wagtail_forum.workflow import ensure_default_workflow

    ensure_default_workflow()
    _, opening = create_topic(
        author=target,
        board=board,
        title="Fern",
        slug="fern",
        body=[{"type": "paragraph", "value": f"<p>{NEEDLE}</p>"}],
    )
    submit_topic(opening, target)
    assert {field for _, field, _ in _logged(NEEDLE)} == {"data"}

    _erase(target)

    assert _rows_naming(NEEDLE) == []


def test_an_erased_hosts_event_thread_leaves_no_words(target, board, market):
    from apps.events_host.models import EventThread
    from apps.events_host.threads import start_thread
    from rest_framework.request import Request
    from rest_framework.test import APIRequestFactory
    from wagtail_forum.models import ForumProfile, TrustLevel
    from wagtail_forum.workflow import ensure_default_workflow

    ensure_default_workflow()
    profile = ForumProfile.for_user(target)
    profile.trust_level = TrustLevel.MEMBER
    profile.save()
    event = market(target, title=f"Swap at {NEEDLE}")
    event.description = f"Ring the bell at {NEEDLE}"
    event.save()
    request = Request(APIRequestFactory().post("/"))
    request.user = target
    topic = start_thread(event, board, request).topic
    assert topic.live is True
    assert _logged(NEEDLE)

    _erase(target)

    assert _rows_naming(NEEDLE) == []
    assert Topic.objects.get(pk=topic.pk).title == DELETED_TOPIC_TITLE
    assert not EventThread.objects.exists()


def test_the_neutral_slug_never_collides(target, other, board):
    topic = _topic(board, target)
    taken = _topic(board, other, title="x", slug=f"deleted-topic-{topic.pk}")

    erase_django_data(_record(target))

    topic.refresh_from_db()
    assert topic.slug not in ("fern-trouble", taken.slug)


def test_a_held_opening_post_keeps_the_topic_extras_until_it_is_erased(
    target, other, board
):
    from apps.users.retention import release_held_posts

    topic = _loaded_topic(board, target)
    held = _post(topic, target, [("quote", "rude words")], opening=True)
    report = Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)

    erase_django_data(_record(target))

    topic = Topic.objects.get(pk=topic.pk)
    assert topic.slug == f"fern-{NEEDLE}"
    assert topic.tags.count() == 1
    assert NEEDLE in topic.poll.question
    assert topic.identification.candidates != []

    report.status = Report.DISMISSED
    report.save()
    assert release_held_posts() == 1

    _assert_topic_neutral(topic)
    assert _titles_kept_by_taggit(_rows_naming(NEEDLE)) == []


def _identification_photo(topic, uploader):
    """Attach a photo to ``topic``'s identification. The ReferenceIndex does
    not track this FK, so only the erasure code itself can protect it."""
    from wagtail_forum.models import ForumIdentificationAttachment

    image = _image(uploader, "identification")
    ForumIdentificationAttachment.objects.update_or_create(
        topic=topic, defaults={"image": image}
    )
    return image, Path(image.file.path)


def test_a_held_opening_post_keeps_the_identification_photo_until_released(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    """Audit 2026-11-24 F311: the photo is evidence while the report is
    queued, and goes with the rest of the topic when the hold ends."""
    from apps.users.retention import release_held_posts

    topic = _loaded_topic(board, target)
    image, path = _identification_photo(topic, target)
    held = _post(topic, target, [("quote", "rude words")], opening=True)
    report = Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)

    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(_record(target))

    assert get_image_model().objects.filter(pk=image.pk).exists()
    assert path.exists()
    assert Topic.objects.get(pk=topic.pk).identification.image_id == image.pk

    report.status = Report.DISMISSED
    report.save()
    with django_capture_on_commit_callbacks(execute=True):
        assert release_held_posts() == 1

    assert not get_image_model().objects.filter(pk=image.pk).exists()
    assert not path.exists()
    assert Topic.objects.get(pk=topic.pk).identification.image_id is None


def test_a_photo_shared_with_a_held_topic_outlives_the_unheld_one(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    """The same upload on two of the member's topics: erasing the unheld
    topic must not take the held topic's evidence photo with it."""
    from apps.users.retention import release_held_posts

    held_topic = _loaded_topic(board, target)
    image, path = _identification_photo(held_topic, target)
    held = _post(held_topic, target, [("quote", "rude words")], opening=True)
    report = Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)
    plain = _topic(board, target, title="Second", slug="second")
    _identification_photo_of(plain, image)
    _post(plain, target, [("quote", "fine")], opening=True)

    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(_record(target))

    assert path.exists()
    assert Topic.objects.get(pk=plain.pk).identification.image_id is None

    report.status = Report.DISMISSED
    report.save()
    with django_capture_on_commit_callbacks(execute=True):
        release_held_posts()

    assert not get_image_model().objects.filter(pk=image.pk).exists()
    assert not path.exists()


def _identification_photo_of(topic, image):
    from wagtail_forum.models import ForumIdentificationAttachment

    ForumIdentificationAttachment.objects.update_or_create(
        topic=topic, defaults={"image": image}
    )


def test_an_unheld_topic_loses_its_identification_photo(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    topic = _loaded_topic(board, target)
    image, path = _identification_photo(topic, target)
    _post(topic, target, [("quote", "my question")], opening=True)

    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(_record(target))

    assert not get_image_model().objects.filter(pk=image.pk).exists()
    assert not path.exists()


def test_under_13_holds_no_topic_extras(target, other, board):
    topic = _loaded_topic(board, target)
    held = _post(topic, target, [("quote", "rude words")], opening=True)
    Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)

    _erase_child(target)

    _assert_topic_neutral(topic)


def test_erasing_an_opening_post_leaves_another_members_topic_alone(
    target, other, board
):
    topic = _loaded_topic(board, other)
    _post(topic, target, [("quote", "odd data")], opening=True)

    erase_django_data(_record(target))

    topic.refresh_from_db()
    assert topic.slug == f"fern-{NEEDLE}"
    assert NEEDLE in topic.poll.question


def test_steps_are_idempotent(target, board):
    topic = _topic(board, target)
    _post(topic, target, [("quote", "hello")], opening=True)
    record = _record(target)

    erase_django_data(record)
    erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["events", "forum", "email", "django"]


def test_a_gone_user_marks_the_remaining_steps_done(target):
    record = _record(target)
    record.steps_done = ["forum"]
    record.save()
    target.delete()

    erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["forum", "events", "email", "django"]


def test_erasure_writes_no_new_audit_rows(target, django_capture_on_commit_callbacks):
    from apps.garden_calendar.models import GardenBed
    from auditlog import get_logentry_model

    GardenBed.objects.create(owner=target, name="Bed", bed_type="raised")
    record = _record(target)
    log = get_logentry_model()
    # Count against a baseline: an earlier transactional test can leave its
    # own DELETE rows behind, which are not this erasure's.
    deletes_before = log.objects.filter(action=log.Action.DELETE).count()
    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(record)

    assert log.objects.filter(object_pk=str(record.user_id)).count() == 0
    assert log.objects.filter(action=log.Action.DELETE).count() == deletes_before


def test_an_upload_used_elsewhere_survives_without_its_uploader(
    roots, target, other, board, django_capture_on_commit_callbacks
):
    topic = _topic(board, other)
    shared = _image(target, "shared upload")
    shared_path = Path(shared.file.path)
    _post(topic, target, [("image", {"image": shared, "alt_text": ""})])
    _post(topic, other, [("image", {"image": shared, "alt_text": ""})])
    # Uploaded but referenced by nothing at all: still goes.
    orphan = _image(target, "orphan upload")

    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(_record(target))

    shared.refresh_from_db()
    assert shared.uploaded_by_user_id is None
    assert shared_path.exists()
    assert not get_image_model().objects.filter(pk=orphan.pk).exists()


def test_an_upload_a_blog_page_uses_survives(roots, target, other, board):
    from wagtail.models import ReferenceIndex

    image = _image(target, "blog hero")
    page = _blog_post(other)
    page.featured_image = image
    page.save()
    assert ReferenceIndex.get_references_to(image).exists()

    erase_django_data(_record(target))

    image.refresh_from_db()
    assert image.uploaded_by_user_id is None


def test_a_failed_step_resumes_without_redoing_earlier_steps(target, other, board):
    topic = _topic(board, other)
    held = _post(topic, target, [("quote", "rude words")])
    Report.objects.create(post=held, reporter=other, reason=Report.ABUSE)
    record = _record(target)
    real_email = deletion._erase_email
    calls = {"email": 0}

    def flaky_email(user, under_13):
        calls["email"] += 1
        if calls["email"] == 1:
            raise RuntimeError("mail store down")
        real_email(user, under_13)

    with (
        patch.object(deletion, "_erase_email", side_effect=flaky_email),
        patch.object(deletion, "_erase_forum", wraps=deletion._erase_forum) as forum,
    ):
        with pytest.raises(RuntimeError):
            erase_django_data(record)
        record.refresh_from_db()
        assert record.steps_done == ["events", "forum"]
        assert User.objects.filter(pk=target.pk).exists()
        held.refresh_from_db()
        first_hold = held.erase_after
        assert first_hold is not None

        erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["events", "forum", "email", "django"]
    assert forum.call_count == 1
    assert calls["email"] == 2
    held.refresh_from_db()
    assert held.erase_after == first_hold
    assert not User.objects.filter(pk=target.pk).exists()


def test_a_stale_record_copy_does_not_redo_or_overwrite_steps(target, board):
    topic = _topic(board, target)
    _post(topic, target, [("quote", "hello")], opening=True)
    first = _record(target)
    stale = DeletedAccount.objects.get(pk=first.pk)  # read before any step ran

    erase_django_data(first)
    with patch.object(deletion, "_erase_forum") as forum:
        erase_django_data(stale)

    forum.assert_not_called()
    first.refresh_from_db()
    assert first.steps_done == ["events", "forum", "email", "django"]
    assert stale.steps_done == ["events", "forum", "email", "django"]


def test_forum_posts_erase_in_chunks_and_resume_after_a_kill(target, other, board):
    """A kill mid-way keeps the chunks already committed; the retry erases
    only what is left and then records the forum step."""
    topic = _topic(board, other)
    _post(topic, other, [("quote", "opening")], opening=True)
    posts = [_post(topic, target, [("quote", f"reply {i}")]) for i in range(5)]
    record = _record(target)
    real_erase = deletion.erase_post
    erased = []

    def killed_on_third(post):
        if len(erased) == 2:
            raise RuntimeError("SoftTimeLimitExceeded stand-in")
        real_erase(post)
        erased.append(post.pk)

    with (
        patch.object(deletion, "ERASE_FORUM_POST_CHUNK_SIZE", 2),
        patch.object(deletion, "erase_post", side_effect=killed_on_third),
    ):
        with pytest.raises(RuntimeError):
            erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["events"]
    # The first chunk committed; the second rolled back whole.
    first_two = {p.pk for p in posts[:2]}
    assert set(Post.objects.filter(author=None).values_list("pk", flat=True)) == (
        first_two
    )

    resumed = []

    def tracking(post):
        resumed.append(post.pk)
        real_erase(post)

    with (
        patch.object(deletion, "ERASE_FORUM_POST_CHUNK_SIZE", 2),
        patch.object(deletion, "erase_post", side_effect=tracking),
    ):
        erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["events", "forum", "email", "django"]
    # Nothing already erased is erased again.
    assert sorted(resumed) == sorted(p.pk for p in posts[2:])
    for post in posts:
        post.refresh_from_db()
        assert post.author_id is None
        assert len(post.body) == 0


def test_forum_avatar_upload_is_deleted(
    roots, target, board, django_capture_on_commit_callbacks
):
    from wagtail_forum.models import ForumProfile

    avatar = _image(target, "my face")
    avatar_path = Path(avatar.file.path)
    profile, _ = ForumProfile.objects.get_or_create(user=target)
    profile.avatar = avatar
    profile.save()

    with django_capture_on_commit_callbacks(execute=True):
        erase_django_data(_record(target))

    assert not get_image_model().objects.filter(pk=avatar.pk).exists()
    assert not avatar_path.exists()


# --- conversations nobody can reach any more --------------------------------


def _erase(user):
    erase_django_data(_record(user))


def test_direct_thread_survives_one_side_and_goes_with_the_last(target, other):
    from wagtail_forum.models import ConversationParticipant

    thread = Conversation.between(target, other)
    Message.objects.create(conversation=thread, sender=target, body="first")
    Message.objects.create(conversation=thread, sender=other, body="reply")

    _erase(target)

    assert Conversation.objects.filter(pk=thread.pk).exists()
    assert Message.objects.filter(conversation=thread).count() == 2

    _erase(other)

    assert not Conversation.objects.filter(pk=thread.pk).exists()
    assert not Message.objects.filter(conversation_id=thread.pk).exists()
    assert not ConversationParticipant.objects.filter(
        conversation_id=thread.pk
    ).exists()


def test_group_whose_last_member_is_deleted_is_gone(target, other):
    group = Conversation.create_group(target, "ferns", [other])
    Message.objects.create(conversation=group, sender=other, body="hello group")
    _erase(other)
    assert Conversation.objects.filter(pk=group.pk).exists()

    _erase(target)

    assert not Conversation.objects.filter(pk=group.pk).exists()
    assert not Message.objects.filter(conversation_id=group.pk).exists()


def test_group_with_members_left_stays(target, other):
    third = User.objects.create_user(
        username="third7", email="third7@example.org", password="x" * 16
    )
    group = Conversation.create_group(target, "ferns", [other, third])
    Message.objects.create(conversation=group, sender=target, body="from target")

    _erase(target)

    assert Conversation.objects.filter(pk=group.pk).exists()
    assert group.participant_ids() == {other.pk, third.pk}
    assert Message.objects.filter(conversation=group).count() == 1


def test_only_the_users_own_orphans_go_in_the_django_step(target, other):
    """The step is limited to the deleted user's conversations: an older
    orphan elsewhere is left for the nightly prune."""
    third = User.objects.create_user(
        username="third7", email="third7@example.org", password="x" * 16
    )
    elsewhere = Conversation.between(other, third)
    other.delete()
    third.delete()

    _erase(target)

    assert Conversation.objects.filter(pk=elsewhere.pk).exists()


def test_orphan_with_a_queued_message_report_is_held(target, other):
    thread = Conversation.between(target, other)
    message = Message.objects.create(conversation=thread, sender=target, body="x")
    Report.objects.create(message=message, reason=Report.SPAM, status=Report.OPEN)
    other.delete()

    _erase(target)

    assert Conversation.objects.filter(pk=thread.pk).exists()


# --- under-13 deletion (auth audit M11) --------------------------------------
#
# COPPA (16 CFR 312.10) has the operator delete what it collected from a
# child, so this reason reaches what the standard job leaves for other
# people: a reported post, the other side's copy of a message, the words
# another post quotes, and the text of a report the child filed.


def _erase_child(user):
    record = _record(user)
    record.reason = DELETED_ACCOUNT_REASON_UNDER_13
    record.save(update_fields=["reason"])
    erase_django_data(record)


def test_under_13_erases_a_reported_post_at_once(target, other, board):
    topic = _topic(board, other)
    _post(topic, other, [("quote", "opening")], opening=True)
    reported = _post(topic, target, [("quote", "a child wrote this")])
    Report.objects.create(post=reported, reporter=other, reason=Report.ABUSE)

    _erase_child(target)

    reported.refresh_from_db()
    assert reported.author_id is None
    assert reported.erase_after is None
    assert len(reported.body) == 0


def test_under_13_deletes_the_messages_they_sent(target, other):
    thread = Conversation.between(target, other)
    sent = Message.objects.create(conversation=thread, sender=target, body="from child")
    reply = Message.objects.create(conversation=thread, sender=other, body="reply")
    Report.objects.create(message=sent, reporter=other, reason=Report.ABUSE)

    _erase_child(target)

    assert not Message.objects.filter(pk=sent.pk).exists()
    assert Message.objects.filter(pk=reply.pk).exists()
    assert Conversation.objects.filter(pk=thread.pk).exists()


def test_a_standard_deletion_keeps_the_other_sides_copy(target, other):
    thread = Conversation.between(target, other)
    sent = Message.objects.create(conversation=thread, sender=target, body="hello")

    _erase(target)

    assert Message.objects.filter(pk=sent.pk).exists()


def test_under_13_removes_their_words_from_posts_that_quote_them(target, other, board):
    topic = _topic(board, other)
    _post(topic, other, [("quote", "opening")], opening=True)
    theirs = _post(topic, target, [("quote", "the secret childwords")])
    unrelated = _post(topic, other, [("quote", "someone else")])
    quoting = _post(
        topic,
        other,
        [
            ("post_quote", {"post": theirs.pk, "text": "the secret childwords"}),
            ("post_quote", {"post": unrelated.pk, "text": "someone else"}),
            ("quote", "my own reply"),
        ],
    )
    quoting.save_revision()

    _erase_child(target)

    quoting.refresh_from_db()
    values = [block.value for block in quoting.body]
    assert values[0]["post"] == theirs.pk
    assert values[0]["text"] == DELETED_QUOTE_TEXT
    assert values[1]["text"] == "someone else"
    assert values[2] == "my own reply"
    assert quoting.author_id == other.pk
    assert not quoting.revisions.exists()
    assert _unexpected(_rows_naming("childwords")) == []


def test_a_standard_deletion_leaves_quotes_alone(target, other, board):
    topic = _topic(board, other)
    _post(topic, other, [("quote", "opening")], opening=True)
    theirs = _post(topic, target, [("quote", "quotable words")])
    quoting = _post(
        topic, other, [("post_quote", {"post": theirs.pk, "text": "quotable words"})]
    )

    _erase(target)

    quoting.refresh_from_db()
    assert quoting.body[0].value["text"] == "quotable words"


def test_under_13_blanks_the_detail_of_reports_they_filed(target, other, board):
    topic = _topic(board, other)
    post = _post(topic, other, [("quote", "opening")], opening=True)
    report = Report.objects.create(
        post=post, reporter=target, reason=Report.OTHER, detail="child typed this"
    )

    _erase_child(target)

    report.refresh_from_db()
    assert report.detail == ""
    assert report.reporter_id is None
    assert report.status == Report.OPEN


def test_a_request_upgraded_to_under_13_gets_the_wider_erase(target, other):
    thread = Conversation.between(target, other)
    sent = Message.objects.create(conversation=thread, sender=target, body="hello")
    record = _record(target)
    stale_copy = DeletedAccount.objects.get(pk=record.pk)
    DeletedAccount.objects.filter(pk=record.pk).update(
        reason=DELETED_ACCOUNT_REASON_UNDER_13
    )

    erase_django_data(stale_copy)

    assert not Message.objects.filter(pk=sent.pk).exists()


def test_text_strip_tags_refuses_does_not_stop_the_erasure(target, other, board):
    """Django's strip_tags raises on this; a member can type it in a quote."""
    topic = _topic(board, target)
    post = _post(
        topic,
        target,
        [{"type": "quote", "value": "<a" * 60 + "x" * 1000}],
        opening=True,
    )
    post.save_revision()

    erase_django_data(_record(target))

    post.refresh_from_db()
    topic.refresh_from_db()
    assert not post.body.raw_data and topic.title == DELETED_TOPIC_TITLE
    assert not get_user_model().objects.filter(pk=target.pk).exists()


# --- events ------------------------------------------------------------------
#
# With the real receiver (``apps.events_host``): what counts is the outbox.


@pytest.fixture
def event_tasks():
    """The notices' tasks, never queued: nothing here may reach a broker."""
    from apps.events_host import tasks

    with (
        patch.object(tasks.send_event_push_batch, "delay") as push,
        patch.object(tasks.send_event_web_push_batch, "delay") as web_push,
        patch.object(tasks.send_event_email_batch, "delay") as email,
    ):
        yield (push, web_push, email)


@pytest.fixture
def market(roots, event_tasks):
    """Builds an event of ``host`` 30 days from now, with a cover."""
    from wagtail_events.images import replace_cover
    from wagtail_events.tests import image_files
    from wagtail_events.tests.factories import make_attendance, make_event

    def build(host, *attendees, title="Fern swap", days=30, uploader=None):
        start = timezone.now() + timedelta(days=days)
        event = make_event(host, title=title, start=start.strftime("%Y-%m-%dT%H:%M"))
        if days > 0:
            replace_cover(event, image_files.jpeg(), uploader or host)
        for user in attendees:
            make_attendance(event.dates.get(), user)
        event.refresh_from_db()
        return event

    return build


def _event_report(event, reporter, **fields):
    from wagtail_events.models import EventReport

    return EventReport.objects.create(
        event=event, reporter=reporter, reason=EventReport.UNSAFE, **fields
    )


def _notices():
    from apps.core.models import DeliveryIntent

    rows = DeliveryIntent.objects.filter(event="event_notice")
    return sorted(rows.values_list("kind", "recipient_id"))


def _one_each(*users):
    kinds = ("event_email", "event_push", "event_web_push")
    return sorted((kind, user.pk) for kind in kinds for user in users)


def _event_exists(event):
    return type(event).objects.filter(pk=event.pk).exists()


def test_attendees_are_told_then_the_event_is_gone(
    target, other, market, event_tasks, django_capture_on_commit_callbacks
):
    from apps.core.models import DeliveryIntent

    second = User.objects.create_user(username="second")
    event = market(target, other, second, target, title=f"Swap {NEEDLE}")
    cover = event.cover
    path = Path(cover.file.path)
    assert path.exists()

    with django_capture_on_commit_callbacks(execute=True):
        _erase(target)

    assert not _event_exists(event)
    assert not get_image_model().objects.filter(pk=cover.pk).exists()
    assert not path.exists()
    assert not User.objects.filter(pk=target.pk).exists()
    assert _notices() == _one_each(other, second)
    for row in DeliveryIntent.objects.filter(event="event_notice"):
        assert row.payload["kind"] == "cancelled"
        assert NEEDLE in row.payload["title"]
    for delay in event_tasks:
        delay.assert_called_once()


def test_a_past_event_goes_without_a_notice(target, other, market):
    event = market(target, other, days=-3)

    _erase(target)

    assert not _event_exists(event)
    assert _notices() == []


def test_crash_after_the_events_step_does_not_notify_twice(target, other, market):
    market(target, other)
    record = _record(target)

    with patch.object(deletion, "_erase_forum", side_effect=RuntimeError("killed")):
        with pytest.raises(RuntimeError):
            erase_django_data(record)
    record.refresh_from_db()
    assert record.steps_done == ["events"]
    assert _notices() == _one_each(other)

    erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["events", "forum", "email", "django"]
    assert _notices() == _one_each(other)


def test_a_crash_inside_the_events_step_leaves_no_notice(target, other, market):
    from wagtail_events.models import Attendance

    event = market(target, other)
    record = _record(target)

    # After the event and its notices, before the step is recorded.
    with patch.object(DeletedAccount, "save", side_effect=RuntimeError("killed")):
        with pytest.raises(RuntimeError):
            erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == []
    event.refresh_from_db()
    assert (event.status, event.cover_id is None) == ("live", False)
    assert Attendance.objects.count() == 1
    assert _notices() == []

    erase_django_data(record)

    assert not _event_exists(event)
    assert _notices() == _one_each(other)


def test_steps_done_lists_events_first(target):
    record = _record(target)

    erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done[0] == "events"


def test_a_deletion_under_way_when_events_shipped_still_erases_them(
    target, other, market
):
    event = market(target, other)
    record = _record(target)
    record.steps_done = ["forum"]
    record.save()

    erase_django_data(record)

    record.refresh_from_db()
    assert record.steps_done == ["forum", "events", "email", "django"]
    assert not _event_exists(event)
    assert _notices() == _one_each(other)


def test_a_reported_event_is_held_with_its_cover_through_the_forum_step(
    target, other, market
):
    event = market(target, other)
    report = _event_report(event, other)
    before = timezone.now()

    _erase(target)

    event.refresh_from_db()
    assert event.status == "removed"
    assert event.host_id is None
    hold = timedelta(days=FORUM_HELD_POST_DAYS)
    assert before + hold <= event.erase_after <= timezone.now() + hold
    assert event.cover is not None
    assert event.cover.uploaded_by_user_id is None
    assert Path(event.cover.file.path).exists()
    report.refresh_from_db()
    assert report.status == "open"
    assert _notices() == _one_each(other)


@pytest.mark.parametrize("erase", [_erase, _erase_child])
def test_a_cover_only_a_blog_draft_uses_outlives_the_account(
    target, other, market, django_capture_on_commit_callbacks, erase
):
    """Without its uploader, or the forum step would delete it. Their other
    uploads are treated as before, whether or not a draft uses them."""
    drafted, unused = market(target).cover, market(target).cover
    photo = _image(target, "never a cover")
    page = _blog_post(other)
    page.featured_image = drafted
    embed = f'<embed embedtype="image" id="{photo.pk}" format="left" alt="A"/>'
    page.introduction = f"<p>{embed}</p>"
    page.save_revision()

    with django_capture_on_commit_callbacks(execute=True):
        erase(target)

    left = get_image_model().objects.filter(pk__in=[drafted.pk, unused.pk, photo.pk])
    assert list(left.values_list("pk", "uploaded_by_user")) == [(drafted.pk, None)]
    assert Path(drafted.file.path).exists()
    assert not Path(unused.file.path).exists()


def _unreadable_draft(author):
    """A blog page whose draft names an author who is gone."""
    page = _blog_post(author)
    page.author = User.objects.create_user(username="gone")
    page.save_revision()
    User.objects.filter(username="gone").delete()
    return page


def test_a_draft_that_cannot_be_read_keeps_no_leaving_members_cover(
    target, other, market, django_capture_on_commit_callbacks, caplog
):
    _unreadable_draft(other)
    cover = market(target).cover

    with django_capture_on_commit_callbacks(execute=True):
        _erase(target)

    assert "could not be read" in caplog.text
    assert not get_image_model().objects.filter(pk=cover.pk).exists()
    assert not Path(cover.file.path).exists()


def test_a_cover_in_use_is_found_past_a_draft_that_cannot_be_read(
    target, other, market, django_capture_on_commit_callbacks, caplog
):
    page = _unreadable_draft(other)
    cover = market(target).cover
    user_of_it = type(page)(
        title="Ferns",
        slug="ferns",
        author=other,
        publish_date=page.publish_date,
        introduction="intro",
    )
    page.get_parent().add_child(instance=user_of_it)
    user_of_it.featured_image = cover
    user_of_it.save_revision()

    with django_capture_on_commit_callbacks(execute=True):
        _erase(target)

    assert "could not be read" in caplog.text
    cover.refresh_from_db()
    assert cover.uploaded_by_user_id is None
    assert Path(cover.file.path).exists()


def test_under_13_events_are_never_held(target, other, market):
    event = market(target, other)
    cover_id = event.cover_id
    _event_report(event, other)

    _erase_child(target)

    assert not _event_exists(event)
    assert not get_image_model().objects.filter(pk=cover_id).exists()
    assert _notices() == _one_each(other)


def test_under_13_report_details_are_blanked(target, other, market):
    report = _event_report(market(other), target, detail="child typed this")

    _erase_child(target)

    report.refresh_from_db()
    assert (report.detail, report.reporter_id) == ("", None)
    assert report.status == "open"


def test_filed_reports_survive_without_a_name(target, other, market):
    report = _event_report(market(other), target, detail="Wrong address.")

    _erase(target)

    report.refresh_from_db()
    assert (report.detail, report.reporter_id) == ("Wrong address.", None)
    assert report.status == "open"


def test_a_cover_they_uploaded_to_anothers_event_goes_with_them(target, other, market):
    """Staff can put a cover on a member's event."""
    event = market(other, uploader=target)
    cover_id = event.cover_id

    _erase(target)

    event.refresh_from_db()
    assert (event.status, event.cover_id) == ("live", None)
    assert not get_image_model().objects.filter(pk=cover_id).exists()
    assert _notices() == []


def test_an_event_published_after_the_events_step_goes_too(target, other, market):
    """A request the member had under way when they asked, or a retry that
    comes hours later."""
    late = []

    def publish(user, under_13):
        late.append(market(target, other))

    with patch.object(deletion, "_erase_email", side_effect=publish):
        _erase(target)

    assert not _event_exists(late[0])
    assert _notices() == _one_each(other)


def test_an_upgrade_to_under_13_ends_a_hold_already_begun(target, other, market):
    event = market(target, other)
    _event_report(event, other)
    record = _record(target)
    real_forum = deletion._erase_forum

    def upgraded(user, under_13):
        real_forum(user, under_13)
        assert _event_exists(event)
        DeletedAccount.objects.filter(pk=record.pk).update(
            reason=DELETED_ACCOUNT_REASON_UNDER_13
        )

    with patch.object(deletion, "_erase_forum", side_effect=upgraded):
        erase_django_data(record)

    assert not _event_exists(event)
    assert _notices() == _one_each(other)
