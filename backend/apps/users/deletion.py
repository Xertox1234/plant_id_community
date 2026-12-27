"""Account deletion helpers (Plan B).

Task 1: blocked re-sign-up. Task 3: erasing a deleted account's events, forum,
email and Django data in resumable steps (``erase_django_data``).
"""

from __future__ import annotations

import functools
import logging
import time
import uuid
from collections.abc import Callable, Iterable
from datetime import timedelta
from typing import TYPE_CHECKING, Any

from apps.core.email_feedback import address_hash
from apps.core.firebase_config import get_firestore_client, initialize_firebase
from apps.garden_calendar.constants import (
    MIRROR_REBUILD_LOCK_KEY,
    MIRROR_REBUILD_LOCK_SECONDS,
)
from auditlog import get_logentry_model
from auditlog.context import disable_auditlog
from auditlog.registry import auditlog
from celery.exceptions import SoftTimeLimitExceeded
from django.contrib.auth import get_user_model
from django.contrib.contenttypes.models import ContentType
from django.core.cache import cache
from django.db import router, transaction
from django.db.models import Exists, OuterRef, Q, QuerySet
from django.db.models.deletion import Collector
from django.template.loader import render_to_string
from django.utils import timezone
from rest_framework import status
from rest_framework.response import Response

from .account_links import revoke_refresh_tokens
from .avatars import avatar_file_names, delete_avatar_files_on_commit
from .constants import (
    ACCOUNT_DELETED_EMAIL_SUBJECT,
    DELETED_ACCOUNT_REASON_UNDER_13,
    DELETED_ACCOUNT_STATUS_DONE,
    DELETED_ACCOUNT_STATUS_PENDING,
    DELETED_POLL_OPTION,
    DELETED_POLL_QUESTION,
    DELETED_QUOTE_TEXT,
    DELETED_TOPIC_SLUG_PREFIX,
    DELETED_TOPIC_TITLE,
    ERASE_FORUM_POST_CHUNK_SIZE,
    ERASE_LOGENTRY_CHUNK_SIZE,
    ERASE_MIRROR_LOCK_POLL_SECONDS,
    ERASE_MIRROR_LOCK_WAIT_SECONDS,
    ERASE_STEP_DJANGO,
    ERASE_STEP_EMAIL,
    ERASE_STEP_EVENTS,
    ERASE_STEP_FIREBASE_AUTH,
    ERASE_STEP_FIRESTORE,
    ERASE_STEP_FORUM,
    ERASE_STEP_NOTIFIED,
    FORUM_HELD_POST_DAYS,
    SIGNUP_BLOCKED_CODE,
    SIGNUP_BLOCKED_MESSAGE,
    SIGNUP_BLOCKING_REASONS,
)
from .log_erasure import blank_deleted_content, blank_owned_objects
from .models import DeletedAccount

if TYPE_CHECKING:
    from rest_framework.request import Request
    from wagtail_forum.models import Post, Topic

    from .models import User

logger = logging.getLogger(__name__)


class SignupBlocked(Exception):
    """Raised at an account-create point for an address deleted for abuse/under-13."""


def email_hash(address: str) -> str:
    """The hash ``EmailSuppression`` keys on (one normaliser, not a copy)."""
    return address_hash(address)


def is_deletion_pending_for_firebase_uid(uid: str) -> bool:
    """Whether a pending deletion still holds Firebase ``uid``.

    The token exchange refuses such a uid: between the ``django`` and
    ``firebase_auth`` steps the Firebase login still exists but no account
    does, and a sign-in would otherwise create a fresh account that the
    later steps then wipe.
    """
    if not uid:
        return False
    return DeletedAccount.objects.filter(
        firebase_uid=uid, status=DELETED_ACCOUNT_STATUS_PENDING
    ).exists()


def is_signup_blocked(address: str) -> bool:
    if not address:
        return False
    return DeletedAccount.objects.filter(
        email_hash=email_hash(address), reason__in=SIGNUP_BLOCKING_REASONS
    ).exists()


def signup_blocked_response() -> Response:
    return Response(
        {"error": SIGNUP_BLOCKED_MESSAGE, "code": SIGNUP_BLOCKED_CODE},
        status=status.HTTP_403_FORBIDDEN,
    )


def reject_blocked_signup(view: Callable[..., Any]) -> Callable[..., Any]:
    """Refuse 403 ``signup_blocked`` when the body's ``email`` is blocked.

    Stack it ABOVE ``@require_consent`` so a blocked address gets 403, never
    the 428 that asks it to accept the terms.
    """

    @functools.wraps(view)
    def wrapped(request: Request, *args: Any, **kwargs: Any) -> Any:
        body = request.data if isinstance(request.data, dict) else {}
        email = body.get("email")
        if isinstance(email, str) and is_signup_blocked(email):
            return signup_blocked_response()
        return view(request, *args, **kwargs)

    return wrapped


# --- Requesting a deletion (Plan B task 5) ---------------------------------


class DeletionRefused(Exception):
    """The account cannot be deleted by itself: a staff account, or the author
    of a blog post or blog author page (PROTECT foreign keys). Support has to
    handle it."""


def request_account_deletion(user: User, reason: str) -> DeletedAccount:
    """Deactivate ``user``, revoke its sessions and schedule the erase.

    Idempotent: a second request for an account already pending deletion
    returns the same record and queues nothing. ``delete_account_task`` is
    queued once, after the transaction commits, so the worker always finds
    the record. Raises ``DeletionRefused`` (changing nothing) for staff and
    blog authors, and ``ValueError`` (before any lock) for an unknown
    ``reason``.

    A pending request whose stored reason does not block re-sign-up is
    upgraded when staff now ask for ``abuse`` or ``under_13``; a blocking
    reason is never downgraded.
    """
    from apps.blog.models import BlogAuthorPage, BlogPostPage

    if reason not in dict(DeletedAccount.REASON_CHOICES):
        raise ValueError(f"Unknown account deletion reason: {reason!r}")

    with transaction.atomic():
        locked = get_user_model()._base_manager.select_for_update().get(pk=user.pk)
        pending = DeletedAccount.objects.filter(
            user_id=locked.pk, status=DELETED_ACCOUNT_STATUS_PENDING
        ).first()
        if pending is not None:
            if (
                reason in SIGNUP_BLOCKING_REASONS
                and pending.reason not in SIGNUP_BLOCKING_REASONS
            ):
                pending.reason = reason
                pending.save(update_fields=["reason"])
                logger.info(
                    "[ACCOUNT DELETE] deletion %s upgraded to %s",
                    pending.pk,
                    reason,
                )
            return pending
        if (
            locked.is_staff
            or BlogPostPage.objects.filter(author=locked).exists()
            or BlogAuthorPage.objects.filter(author=locked).exists()
        ):
            raise DeletionRefused()

        locked.is_active = False
        locked.save(update_fields=["is_active"])
        revoke_refresh_tokens(locked)
        record = DeletedAccount.objects.create(
            user_id=locked.pk,
            email=locked.email,
            email_hash=email_hash(locked.email),
            firebase_uid=locked.firebase_uid or "",
            reason=reason,
            policy_version=locked.policy_version_accepted or "",
        )
        record_id = record.pk
        # robust: a broker error at commit must not turn a deletion that did
        # start into a 500. The account is already inactive; the nightly
        # re-queue of stale pending records picks the job up.
        transaction.on_commit(lambda: _queue_deletion(record_id), robust=True)
    user.is_active = False
    logger.info(
        "[ACCOUNT DELETE] deletion %s requested for account %s (%s)",
        record.pk,
        record.user_id,
        reason,
    )
    return record


def _queue_deletion(record_id: int) -> None:
    from .tasks import delete_account_task

    try:
        delete_account_task.delay(record_id)
    except Exception as exc:
        logger.error(
            "[ACCOUNT DELETE] deletion %s could not be queued (%s); the nightly "
            "re-queue will pick it up",
            record_id,
            type(exc).__name__,
        )


def notify_account_deleted(record: DeletedAccount) -> None:
    """Step ``notified``: email the saved address that the deletion is done.

    The address comes from the record, because the ``User`` row is gone by
    now. A send that fails raises, so the step is not recorded and the task
    retries; an address with nothing to send to (none saved, or suppressed
    after a hard bounce) is recorded as skipped and never retried.
    """

    def work(locked: DeletedAccount) -> bool:
        if not locked.email:
            return False
        return _send_account_deleted_email(locked.email)

    _run_erase_step(record, ERASE_STEP_NOTIFIED, work, skipped_note="no address")


def _send_account_deleted_email(address: str) -> bool:
    """Send the "account deleted" email. True if sent, False if the address
    is suppressed; raises on any other failure so the caller retries."""
    from apps.core.services.email_service import EmailOutcome, EmailService

    service = EmailService()
    context = {"site_name": service.site_name}
    text = render_to_string("emails/account_deleted.txt", context)
    html = render_to_string("emails/account_deleted.html", context)
    sent = service.send_transactional_email(
        recipient=address,
        subject=ACCOUNT_DELETED_EMAIL_SUBJECT,
        message=text,
        html_message=html,
    )
    if sent:
        return True
    if service.last_outcome == EmailOutcome.SUPPRESSED:
        return False
    raise RuntimeError("The account-deleted email could not be sent")


def finish_deletion(record: DeletedAccount) -> None:
    """Mark ``record`` done and clear the address and Firebase uid.

    Runs after the ``notified`` step, which needed the address. Only the
    email hash stays (the blocked re-sign-up check keys on it).
    """
    DeletedAccount.objects.filter(
        pk=record.pk, status=DELETED_ACCOUNT_STATUS_PENDING
    ).update(
        status=DELETED_ACCOUNT_STATUS_DONE,
        deleted_at=timezone.now(),
        email="",
        firebase_uid="",
    )


# --- Erasing a deleted account's data (Plan B task 3) ----------------------


def erase_django_data(record: DeletedAccount) -> None:
    """Run the ``events``, ``forum``, ``email`` and ``django`` erase steps for
    ``record``.

    Each step runs in its own transaction and is appended to
    ``record.steps_done`` inside it, so a crash resumes at the step that did
    not commit and a finished step is never repeated. If the ``User`` row is
    already gone, every remaining step is recorded as done.

    Everything runs with django-auditlog disabled: ``user.delete()`` and its
    cascades would otherwise write fresh LogEntry rows (carrying the email)
    after the ``email`` step deleted the old ones.

    An ``under_13`` deletion reaches further than the others (auth audit
    M11; COPPA, 16 CFR 312.10, has the operator delete what it collected
    from a child): no post or event is held for a moderator, the messages the
    child sent go from the other side's thread too, their words are removed
    from posts that quote them, and the detail of a report they filed is
    blanked.
    The reason is read from the locked row at each step, so a request
    upgraded to ``under_13`` while pending gets the wider erase.
    """
    steps: tuple[tuple[str, Callable[["User", bool], None]], ...] = (
        # Before any forum work, which deletes the photos the user uploaded: it
        # must find no cover of a held event among them.
        (ERASE_STEP_EVENTS, _erase_events),
        (ERASE_STEP_FORUM, _erase_forum),
        (ERASE_STEP_EMAIL, _erase_email),
        (ERASE_STEP_DJANGO, _erase_django),
    )
    user_model = get_user_model()
    with disable_auditlog():
        for name, step in steps:
            if name == ERASE_STEP_FORUM:
                _erase_forum_posts_in_chunks(record)

            def work(locked: DeletedAccount, step=step) -> bool:
                user = (
                    user_model._base_manager.select_for_update()
                    .filter(pk=locked.user_id)
                    .first()
                    if locked.user_id is not None
                    else None
                )
                if user is not None:
                    step(user, locked.reason == DELETED_ACCOUNT_REASON_UNDER_13)
                return user is not None

            _run_erase_step(record, name, work, skipped_note="no user row")


def _erase_forum_posts_in_chunks(record: DeletedAccount) -> None:
    """Erase the user's unheld forum posts ``ERASE_FORUM_POST_CHUNK_SIZE`` at
    a time, each chunk in its own committed transaction, before the ``forum``
    step runs.

    A prolific poster's posts cost a revisions delete, a re-index and image
    checks each, which can outlast the task's time limit in one transaction.
    Committed chunks survive a kill, and an erased post has no author, so it
    drops out of the next query: a retry carries on where it stopped. The
    ``forum`` step itself still runs every post that is left (held ones, or
    one written meanwhile), so it is recorded only once all are handled.

    An ``under_13`` deletion holds nothing: reported posts are erased here
    too, and each erased post's words are removed from posts quoting it.
    """
    from wagtail_forum.models import Post, Report

    while True:
        with transaction.atomic():
            locked = DeletedAccount.objects.select_for_update().get(pk=record.pk)
            if ERASE_STEP_FORUM in locked.steps_done or locked.user_id is None:
                return
            queued = Report.objects.filter(
                post=OuterRef("pk"), status__in=moderation_queue_statuses()
            )
            under_13 = locked.reason == DELETED_ACCOUNT_REASON_UNDER_13
            posts = Post.objects.filter(author_id=locked.user_id)
            if not under_13:
                posts = posts.filter(~Exists(queued))
            chunk = list(posts.order_by("pk")[:ERASE_FORUM_POST_CHUNK_SIZE])
            if not chunk:
                return
            for post in chunk:
                erase_post(post)
                if under_13:
                    _remove_quotes_of(post.pk)
        logger.info(
            "[ACCOUNT DELETE] account %s: erased %s forum posts",
            locked.user_id,
            len(chunk),
        )


def _run_erase_step(
    record: DeletedAccount,
    name: str,
    work: Callable[[DeletedAccount], bool],
    *,
    skipped_note: str,
) -> None:
    """Run one resumable erase step and record it in ``steps_done``.

    ``work`` receives the locked ``DeletedAccount`` and returns whether it did
    anything (False is logged as skipped; the step is recorded either way). It
    runs inside the same transaction as the record, so if it or the save
    raises, the step is not recorded and a retry runs it again.
    """
    with transaction.atomic():
        # Decide from the LOCKED row, never the caller's copy: a concurrent
        # run waits here, then sees this step recorded and skips it instead of
        # redoing it and overwriting the list.
        locked = DeletedAccount.objects.select_for_update().get(pk=record.pk)
        if name in locked.steps_done:
            record.steps_done = list(locked.steps_done)
            return
        performed = work(locked)
        done = [*locked.steps_done, name]
        locked.steps_done = done
        locked.save(update_fields=["steps_done"])
    # Only once the step has committed: a failed step or save leaves the
    # caller's record without it.
    record.steps_done = done
    logger.info(
        "[ACCOUNT DELETE] account %s: %s step %s",
        record.user_id,
        name,
        "done" if performed else f"skipped ({skipped_note})",
    )


def erase_firebase_data(record: DeletedAccount) -> None:
    """Run the ``firestore`` and ``firebase_auth`` erase steps for ``record``.

    Recorded exactly like ``erase_django_data``. With no ``firebase_uid`` (a
    web-only account) both steps are recorded without any call. A configured
    Firebase is required otherwise: when it is missing this raises
    ``RuntimeError`` so the task retries and alerts instead of passing
    silently. Both Firebase calls are idempotent, so a retry after a failure
    between the call and the save is safe.
    """
    steps: tuple[tuple[str, Callable[[DeletedAccount], None]], ...] = (
        (ERASE_STEP_FIRESTORE, _erase_firestore),
        (ERASE_STEP_FIREBASE_AUTH, _erase_firebase_auth),
    )
    for name, step in steps:

        def work(locked: DeletedAccount, step=step) -> bool:
            if not locked.firebase_uid:
                return False
            step(locked)
            return True

        _run_erase_step(record, name, work, skipped_note="no firebase uid")


def _erase_firestore(record: DeletedAccount) -> None:
    """Step ``firestore``: ``users/<uid>`` and everything beneath it.

    Holds the account's My Plants mirror rebuild lock while it deletes, so a
    rebuild cannot re-create documents behind it (``_take_mirror_lock``).
    """
    client = get_firestore_client()
    if client is None:
        raise RuntimeError("Firebase is not configured: cannot erase Firestore data")
    lock_key = (
        MIRROR_REBUILD_LOCK_KEY.format(user_id=record.user_id)
        if record.user_id is not None
        else None
    )
    token = uuid.uuid4().hex
    owned = lock_key is not None and _take_mirror_lock(lock_key, token, record)
    try:
        client.recursive_delete(
            client.collection("users").document(record.firebase_uid)
        )
    finally:
        # Release only our own lock: if it expired mid-delete and a rebuild
        # took the key, that lock is the rebuild's. Compare-then-delete is not
        # atomic; a takeover between the two lines is possible but needs the
        # lock to expire at exactly that moment, and the rebuild's
        # active-account check stops it anyway.
        if owned and lock_key is not None and cache.get(lock_key) == token:
            cache.delete(lock_key)


def _take_mirror_lock(lock_key: str, token: str, record: DeletedAccount) -> bool:
    """Take the mirror rebuild lock, waiting up to
    ``ERASE_MIRROR_LOCK_WAIT_SECONDS`` for a running rebuild to finish.

    Returns whether it was taken. The erase is never skipped: when the lock
    stays busy (or the cache cannot be reached) it goes ahead without it and
    logs; the rebuild re-reads the account before each commit and stops,
    because the account is inactive or already gone.
    """
    polls = int(ERASE_MIRROR_LOCK_WAIT_SECONDS / ERASE_MIRROR_LOCK_POLL_SECONDS)
    for attempt in range(polls + 1):
        try:
            if cache.add(lock_key, token, MIRROR_REBUILD_LOCK_SECONDS):
                return True
        except SoftTimeLimitExceeded:
            raise
        except Exception as exc:
            logger.warning(
                "[ACCOUNT DELETE] account %s: mirror lock unavailable (%s); "
                "erasing Firestore without it",
                record.user_id,
                type(exc).__name__,
            )
            return False
        if attempt < polls:
            time.sleep(ERASE_MIRROR_LOCK_POLL_SECONDS)
    logger.warning(
        "[ACCOUNT DELETE] account %s: a My Plants mirror rebuild still holds its "
        "lock after %ss; erasing Firestore anyway",
        record.user_id,
        ERASE_MIRROR_LOCK_WAIT_SECONDS,
    )
    return False


def _erase_firebase_auth(record: DeletedAccount) -> None:
    """Step ``firebase_auth``: the Firebase login. Already gone counts as done."""
    from firebase_admin import auth as firebase_auth

    if not initialize_firebase():
        raise RuntimeError("Firebase is not configured: cannot delete the login")
    try:
        firebase_auth.delete_user(record.firebase_uid)
    except firebase_auth.UserNotFoundError:
        pass


def erase_post(post: Post) -> None:
    """Erase one forum post's content, keeping the row in its thread.

    Deletes the Wagtail images its body references that nothing else
    references any more, empties the body, clears the author and the
    ``erase_after`` hold, and deletes the post's revisions. The post is saved
    with a plain ``save()``, which creates no revision.

    An opening post takes the rest of its own topic with it (``erase_topic``),
    unless the topic is somebody else's. That is also how a held opening
    post's topic is erased, when the hold is released.
    """
    from apps.forum_host.topic_copies import forget_post_copies
    from wagtail.images import get_image_model
    from wagtail.models import ModelLogEntry
    from wagtail_forum.models import Topic

    image_ids = _body_image_ids(post)
    author_id = post.author_id
    with transaction.atomic():
        if post.is_opening_post:
            # Before the revisions go: they say what else was ever indexed.
            forget_post_copies(Topic.objects.get(pk=post.topic_id), post)
        post.revisions.all().delete()
        post.latest_revision = None
        post.live_revision = None
        post.body = []
        post.author = None
        post.erase_after = None
        # The spam check's reason can quote the post.
        ModelLogEntry.objects.for_instance(post).update(data={})
        # Saving refreshes the post's ReferenceIndex rows, so the check below
        # no longer sees this post's own (now removed) image references.
        post.save()
        _delete_unreferenced_images(
            get_image_model().objects.filter(pk__in=image_ids), clear_uploader=False
        )
        if post.is_opening_post:
            topic = Topic.objects.get(pk=post.topic_id)
            # NULL once the account is gone: a hold released later.
            if topic.author_id is None or topic.author_id == author_id:
                erase_topic(topic)


def erase_topic(topic: Topic) -> None:
    """Erase what an author wrote into a topic besides its posts: the title,
    revisions, slug, poll text, tags and attached identification, plus every
    redirect that spells out one of the topic's slugs. An event whose thread it
    was no longer has one.

    Poll votes and option rows stay, so the counts other members made still
    add up. The identification's photo is unlinked and deleted unless
    something else references it: on a hold's release the author is gone,
    so ``_erase_forum``'s sweep of their uploads cannot reach it. Idempotent.
    """
    from apps.events_host.models import EventThread
    from apps.forum_host.redirects import delete_topic_redirects
    from wagtail.images import get_image_model
    from wagtail_forum.models import (
        ForumIdentificationAttachment,
        Poll,
        PollOption,
        Topic,
    )

    with transaction.atomic():
        # An UPDATE, before the save below: a save that changed the slug would
        # write a redirect from the old one.
        topic.slug = _neutral_slug(topic)
        Topic.objects.filter(pk=topic.pk).update(slug=topic.slug)
        delete_topic_redirects(topic.pk)
        _retitle_topic(topic)
        EventThread.objects.filter(topic=topic).delete()

        topic.tags.clear()
        attachments = ForumIdentificationAttachment.objects.filter(topic=topic)
        photo_ids = list(
            attachments.filter(image__isnull=False).values_list("image_id", flat=True)
        )
        attachments.update(
            provider="", candidates=[], identification_result_id="", image=None
        )
        _delete_unreferenced_images(
            get_image_model().objects.filter(pk__in=photo_ids), clear_uploader=True
        )
        Poll.objects.filter(topic=topic).update(question=DELETED_POLL_QUESTION)
        options = list(
            PollOption.objects.filter(poll__topic=topic).order_by("order", "pk")
        )
        for number, option in enumerate(options, start=1):
            option.text = DELETED_POLL_OPTION.format(n=number)
        PollOption.objects.bulk_update(options, ["text"])


def _retitle_topic(topic: Topic) -> None:
    """Replace ``topic``'s title and delete its revisions (each holds it),
    with the copies the AI features stored of it and its opening post, and the
    titles in Wagtail's log."""
    from apps.forum_host.topic_copies import forget_post_copies, redact_topic_sources
    from wagtail.models import ModelLogEntry
    from wagtail_forum.models import Notification

    forget_post_copies(topic, topic.posts.filter(is_opening_post=True).first())
    topic.revisions.all().delete()
    topic.latest_revision = None
    topic.live_revision = None
    topic.title = DELETED_TOPIC_TITLE
    topic.save()
    # A rename keeps the old and the new title in the row's data. Who did what,
    # and when, stays.
    ModelLogEntry.objects.for_instance(topic).update(label=DELETED_TOPIC_TITLE, data={})
    # Bell rows read a live topic's title, but a snapshot on one would
    # outlive the erasure (2026-12-15 review): none may name this topic.
    Notification.objects.filter(topic=topic).exclude(subject_title__isnull=True).update(
        subject_title=None
    )
    redact_topic_sources(
        topic.pk,
        title=DELETED_TOPIC_TITLE,
        slug=f"{DELETED_TOPIC_SLUG_PREFIX}-{topic.pk}",
    )


def _neutral_slug(topic: Topic) -> str:
    """A slug that says nothing, unique in the topic's forum."""
    slug = f"{DELETED_TOPIC_SLUG_PREFIX}-{topic.pk}"
    siblings = type(topic).objects.filter(board_id=topic.board_id)
    if siblings.filter(slug=slug).exclude(pk=topic.pk).exists():
        slug = f"{slug}-{uuid.uuid4().hex[:8]}"
    return slug


def _delete_unreferenced_images(images: QuerySet[Any], *, clear_uploader: bool) -> None:
    """Delete each of ``images`` that nothing references any more; keep the
    rest, with ``uploaded_by_user`` cleared when ``clear_uploader`` is set.

    Relies on Wagtail refreshing the ReferenceIndex inside ``save()``. That
    holds under django-tasks' synchronous ImmediateBackend, the project
    default (no ``TASKS`` setting). A queued tasks backend would let the
    index lag behind a save, and this check could then delete an image that
    a just-saved object references.

    An identification attachment's photo counts as a reference too: the
    ReferenceIndex does not track that FK, and a held topic may share the
    photo with a topic or post erased first (audit 2026-11-24 F311).
    """
    from wagtail.models import ReferenceIndex
    from wagtail_forum.models import ForumIdentificationAttachment

    for image in images:
        if not (
            ReferenceIndex.get_references_to(image).exists()
            or ForumIdentificationAttachment.objects.filter(image=image).exists()
        ):
            image.delete()
        elif clear_uploader and image.uploaded_by_user_id is not None:
            image.uploaded_by_user = None
            image.save(update_fields=["uploaded_by_user"])


def _remove_quotes_of(post_pk: int) -> None:
    """Replace the quoted text of every ``post_quote`` block that quotes post
    ``post_pk`` with ``DELETED_QUOTE_TEXT``, in every other post.

    The quoting post keeps its author and the rest of its body, and loses
    its revisions: each one holds a copy of the quoted words. Only
    structured quotes are found; words retyped or pasted into a plain
    ``quote`` block carry no link to the post they came from.
    """
    from wagtail_forum.models import Post

    quoting = Post.objects.filter(
        body__contains=[{"type": "post_quote", "value": {"post": post_pk}}]
    )
    for other in quoting.order_by("pk"):
        raw = []
        for block in other.body.raw_data:
            value = block.get("value")
            if (
                block.get("type") == "post_quote"
                and isinstance(value, dict)
                and value.get("post") == post_pk
            ):
                block = {**block, "value": {**value, "text": DELETED_QUOTE_TEXT}}
            raw.append(block)
        with transaction.atomic():
            other.revisions.all().delete()
            other.latest_revision = None
            other.live_revision = None
            other.body = raw
            other.save()


def _body_image_ids(post: Post) -> set[int]:
    """The image pks ``post``'s body references (both image block shapes)."""
    from wagtail_forum.api.sanitize import image_block_pk

    ids = set()
    for raw in post.body.raw_data:
        if raw.get("type") != "image":
            continue
        pk = image_block_pk(raw.get("value"))
        if pk is not None:
            ids.add(pk)
    return ids


def moderation_queue_statuses() -> tuple[str, str]:
    """The report statuses still in the moderation queue (ruling R9): open
    and auto-hidden. A post with such a report is held, not erased; the
    nightly release (``retention.release_held_posts``) reads the same pair."""
    from wagtail_forum.models import Report

    return (Report.OPEN, Report.AUTO_HIDDEN)


def _erase_events(user: User, under_13: bool = False) -> None:
    """Step ``events``: the events they host, with the covers, and their
    replies to other events.

    Whoever planned to attend is told: the notices' outbox rows are written in
    this step's transaction. An event with an open report is taken down and
    held for ``FORUM_HELD_POST_DAYS``, as a forum post is, and its cover loses
    its uploader so that the ``forum`` step keeps it. So does the cover of an
    erased event that something else still uses, a draft included.

    With ``under_13`` nothing is held, and the detail they typed into a report
    on an event is blanked.
    """
    from wagtail_events.erasure import erase_user_events
    from wagtail_events.models import EventReport

    held_until = timezone.now() + timedelta(days=FORUM_HELD_POST_DAYS)
    erase_user_events(user, hold_until=None if under_13 else held_until)
    if under_13:
        EventReport.objects.filter(reporter=user).exclude(detail="").update(detail="")


def _erase_forum(user: User, under_13: bool = False) -> None:
    """Step ``forum``, while the user row still exists.

    A post with a report still in the moderation queue (open or
    auto-hidden) is held for ``FORUM_HELD_POST_DAYS`` with its body and
    images intact; every other post is erased now. Topics are erased too
    (``erase_topic``), except that one whose opening post is held only loses
    its title and revisions for now: its poll, tags, identification and slug
    are evidence until the hold ends. The user's uploaded images go (except
    those a held post shows), and notifications the user caused are deleted.

    With ``under_13`` no post is held, quotes of their posts lose the quoted
    words, and the detail they typed into a report is blanked (the report
    itself stays for the moderators).
    """
    from wagtail.images import get_image_model
    from wagtail_forum.models import ForumProfile, Notification, Post, Report, Topic

    queued = Report.objects.filter(
        post=OuterRef("pk"), status__in=moderation_queue_statuses()
    )
    held_until = timezone.now() + timedelta(days=FORUM_HELD_POST_DAYS)
    held_image_ids: set[int] = set()
    posts = Post.objects.filter(author=user).annotate(held=Exists(queued))
    for post in posts.order_by("pk"):
        if post.held and not under_13:
            Post.objects.filter(pk=post.pk).update(erase_after=held_until)
            held_image_ids |= _body_image_ids(post)
        else:
            erase_post(post)
            if under_13:
                _remove_quotes_of(post.pk)

    # The forum avatar must be the user's own upload, and the profile still
    # references it here (the profile goes only with user.delete()), so the
    # sweep below would keep it. Unlink it first, with save() so the
    # ReferenceIndex drops the reference, and the sweep deletes the photo.
    profile = ForumProfile.objects.filter(user=user, avatar__isnull=False).first()
    if profile is not None:
        profile.avatar = None
        profile.save()

    for topic in Topic.objects.filter(author=user).order_by("pk"):
        if topic.posts.filter(is_opening_post=True, erase_after__isnull=False).exists():
            # Its identification photo stays: the attachment still references
            # it (see _delete_unreferenced_images); erase_topic deletes it on
            # release.
            _retitle_topic(topic)
        else:
            erase_topic(topic)

    # The user's own erased posts no longer reference anything (their bodies
    # are empty and re-indexed above), so an upload still referenced now is
    # used by someone else's post or a page: it stays, without an uploader.
    _delete_unreferenced_images(
        get_image_model()
        .objects.filter(uploaded_by_user=user)
        .exclude(pk__in=held_image_ids),
        clear_uploader=True,
    )

    Notification.objects.filter(actor=user).delete()

    if under_13:
        Report.objects.filter(reporter=user).exclude(detail="").update(detail="")


def _erase_email(user: User, under_13: bool = False) -> None:
    """Step ``email``: mail records, blog views, the audit trail, tokens."""
    from apps.blog.models import BlogNewsletter, BlogPostView
    from apps.core.models import EmailNotification
    from rest_framework_simplejwt.token_blacklist.models import OutstandingToken

    EmailNotification.objects.filter(user=user).delete()
    if user.email:
        EmailNotification.objects.filter(recipient_email__iexact=user.email).delete()
        BlogNewsletter.objects.filter(email__iexact=user.email).delete()
    BlogPostView.objects.filter(user=user).delete()

    entries = get_logentry_model().objects
    user_type = ContentType.objects.get_for_model(get_user_model())
    # The user row's own history (its object_repr and changes name them).
    _delete_in_chunks(entries.filter(content_type=user_type, object_pk=str(user.pk)))
    # Every row the user is the actor of, on any object: each one stores
    # ``actor_email``.
    _delete_in_chunks(entries.filter(actor=user))

    # SET_NULL would leave the tokens behind with no user
    # (expire_unverified_accounts does the same).
    OutstandingToken.objects.filter(user=user).delete()


def _erase_django(user: User, under_13: bool = False) -> None:
    """Step ``django``: avatar files, push token, then ``user.delete()``.

    With ``under_13`` the messages they sent are deleted first, so no other
    member of a thread keeps a copy (a report on such a message goes with it).
    """
    from wagtail_forum.models import ForumProfile, Message, Post, Reaction

    reacted_post_ids = list(
        Reaction.objects.filter(user=user).values_list("post_id", flat=True).distinct()
    )
    conversation_ids = _conversation_ids_of(user)
    delete_avatar_files_on_commit(user, avatar_file_names(user))
    ForumProfile.objects.filter(user=user).update(fcm_token="")
    _delete_owned_audit_rows(user)
    blank_deleted_content(user)
    if under_13:
        Message.objects.filter(sender=user).delete()
    # Again: an event published since the ``events`` step, by a request already
    # under way, would stay up with no host. None can follow: publishing locks
    # the user row, which this step holds.
    _erase_events(user, under_13)
    # The cascades remove the rest. Scan photos go through their on-commit
    # post_delete receiver; the garden app's User receivers purge its rows.
    user.delete()
    # A thread the user was the last member of is now unreachable: delete it
    # with its messages instead of keeping their bodies forever.
    delete_unreachable_conversations(pk__in=conversation_ids)
    # Reaction rows cascade without recounting the posts' denormalized counts.
    for post in Post.objects.filter(pk__in=reacted_post_ids).order_by("pk"):
        Reaction.recount(post)


def _conversation_ids_of(user: User) -> list[int]:
    """Every conversation ``user`` is in: a membership row (any kind) or a
    side of a direct pair."""
    from wagtail_forum.models import Conversation, ConversationParticipant

    member_of = ConversationParticipant.objects.filter(user=user).values(
        "conversation_id"
    )
    return list(
        Conversation.objects.filter(
            Q(pk__in=member_of) | Q(participant_a=user) | Q(participant_b=user)
        ).values_list("pk", flat=True)
    )


def unreachable_conversations(**filters: Any) -> QuerySet[Any]:
    """Conversations nobody can open any more, narrowed by ``filters``.

    A direct thread with both sides gone (``participant_a`` and
    ``participant_b`` NULL), or a group with no membership row. Direct
    threads keep membership rows too, so either test alone would do for
    them; both are kept to match each kind's own shape.

    A thread with a message whose report is still in the moderation queue
    (open or auto-hidden) is left alone, like a held forum post (ruling R9):
    deleting it would cascade the report away. The nightly prune deletes it
    once the report leaves the queue.
    """
    from wagtail_forum.models import (
        Conversation,
        ConversationKind,
        ConversationParticipant,
        Report,
    )

    members = ConversationParticipant.objects.filter(conversation=OuterRef("pk"))
    queued = Report.objects.filter(
        message__conversation=OuterRef("pk"), status__in=moderation_queue_statuses()
    )
    unreachable: QuerySet[Any] = (
        Conversation.objects.filter(**filters)
        .filter(
            Q(
                kind=ConversationKind.DIRECT,
                participant_a__isnull=True,
                participant_b__isnull=True,
            )
            | (Q(kind=ConversationKind.GROUP) & ~Exists(members))
        )
        .filter(~Exists(queued))
    )
    return unreachable


def delete_unreachable_conversations(**filters: Any) -> int:
    """Delete ``unreachable_conversations(**filters)`` with their messages
    (and memberships) by cascade; return how many conversations went."""
    from wagtail_forum.models import Conversation

    _, per_model = unreachable_conversations(**filters).delete()
    return per_model.get(Conversation._meta.label, 0)


def _delete_owned_audit_rows(user: User) -> None:
    """Delete the LogEntry rows of every audited object ``user.delete()``
    will cascade to (garden beds and plants, saved plants, collections...).

    Uses Django's own deletion ``Collector`` so the set is exactly what the
    cascade deletes, however many hops away. An audited model always lands
    in ``collector.data``, never in ``fast_deletes``: auditlog's
    ``post_delete`` receiver rules out fast deletion.

    The staff logs' rows about the same objects stay, without their text.
    """
    collector = Collector(using=router.db_for_write(type(user)))
    collector.collect([user])
    blank_owned_objects(collector)
    entries = get_logentry_model().objects
    for model, instances in collector.data.items():
        if model is type(user) or not auditlog.contains(model):
            continue
        content_type = ContentType.objects.get_for_model(model)
        pks = [str(obj.pk) for obj in instances]
        for chunk in _chunks(pks):
            _delete_in_chunks(
                entries.filter(content_type=content_type, object_pk__in=chunk)
            )


def _chunks(items: list[str]) -> Iterable[list[str]]:
    for start in range(0, len(items), ERASE_LOGENTRY_CHUNK_SIZE):
        yield items[start : start + ERASE_LOGENTRY_CHUNK_SIZE]


def _delete_in_chunks(queryset: QuerySet[Any]) -> None:
    """Delete ``queryset``'s rows, ``ERASE_LOGENTRY_CHUNK_SIZE`` at a time."""
    model = queryset.model
    queryset = queryset.order_by()
    while True:
        pks = list(queryset.values_list("pk", flat=True)[:ERASE_LOGENTRY_CHUNK_SIZE])
        if not pks:
            return
        model.objects.filter(pk__in=pks).delete()
