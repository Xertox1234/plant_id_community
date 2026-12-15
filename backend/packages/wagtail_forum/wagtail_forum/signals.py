import logging
import threading

from django.contrib.contenttypes.models import ContentType
from django.db import transaction
from django.db.models import Count, OuterRef, Subquery, Value
from django.db.models.functions import Coalesce
from django.db.models.signals import post_delete, post_save, pre_delete, pre_save
from django.dispatch import Signal, receiver
from django.utils import timezone
from wagtail.images import get_image_model_string
from wagtail.models import ReferenceIndex
from wagtail.signals import published, unpublished

from .badges import award_after_commit, award_badges_for_user

logger = logging.getLogger("wagtail_forum")

# Public signals for hosts (e.g. push notifications). kwargs: post, topic.
# Fired only on FIRST publish — a moderator edit-republish must not re-notify.
# NOTE: fired synchronously inside the publish transaction; a receiver that
# hands off to async work should use transaction.on_commit itself.
topic_created = Signal()
reply_added = Signal()
# kwargs: obj, status ("published" | "pending" | "rejected"), and, only when a
# moderator decided held content on the admin's pending page, moderator (the
# deciding User) and topic_title. See the README's signal table.
moderation_decided = Signal()
# A topic's answer was accepted (audit H6). kwargs: topic, post. Fired from the
# API view, NOT from a model signal — accepting is an explicit user action, and
# only the view knows who acted (the `actor` kwarg), which a model-level
# post_save could not recover.
solution_marked = Signal()
# A topic's accepted answer was cleared. kwargs: topic_id. Sent when a solution
# actually cleared: the API unmark (after commit), and the clearing rule when
# the answer is unpublished or deleted (inside that write, like the receivers
# above). For state listeners such as live updates; push notifications do not
# listen: a "your answer was un-accepted" push is a product decision nobody
# made.
solution_unmarked = Signal()
# A badge was awarded (todo 348). kwargs: user_id, badge. Fired from
# wagtail_forum.badges.award_badges_for_user — which itself runs inside
# transaction.on_commit at every signal-site trigger — so a receiver may
# deliver a push/email directly without its own on_commit.
badge_awarded = Signal()
# A forum's topics were moved to another forum (todo 667,
# services.forum_structure.move_topics). kwargs: source, target (Forum rows),
# moves — a list of (topic_id, old_slug, new_slug); new_slug differs only
# when the target already used the old one. The move is a bulk UPDATE, so no
# Topic save signal fires: a host that tracks topic URLs (redirects) listens
# here. Sent inside the move's transaction; a receiver that raises rolls the
# whole move back, as a failing per-topic redirect receiver does for a save.
topics_moved = Signal()


def notify(signal, **kwargs):
    """Fire a host-facing signal robustly.

    Hosts (e.g. push-notification receivers) are third-party code; a receiver
    raising must not abort the publish or corrupt our denormalized counters, so
    we use send_robust and log any receiver exception instead of propagating it.
    """
    for _receiver, response in signal.send_robust(**kwargs):
        if isinstance(response, Exception):
            # Not inside an except block, so logger.exception() would log
            # "NoneType: None"; send_robust attaches __traceback__ to the
            # returned exception — hand it to exc_info explicitly.
            logger.error(
                "[ERROR] wagtail_forum signal receiver failed: %s",
                response,
                exc_info=response,
            )


def is_first_publish(instance):
    """Whether this ``published`` signal is the object's first publish.

    Wagtail stamps both timestamps with the same value on the first publish;
    any later re-publish moves only last_published_at. Public for hosts that
    must tell a new post from an edit (live updates).
    """
    return (
        instance.first_published_at is not None
        and instance.first_published_at == instance.last_published_at
    )


_is_first_publish = is_first_publish


def _refresh_topic_counters(topic_id):
    """Recount a topic's denormalized fields in ONE UPDATE statement.

    The subqueries evaluate inside the UPDATE, so concurrent publishes cannot
    persist a stale read (the lost-update race a read-modify-write save() has).
    Activity (`last_post_at`) derives from first_published_at so an
    edit-republish of an old post does not corrupt topic ordering. It is
    Coalesce'd to created_at — the cursor pagination invariant is that a live
    topic NEVER has a null last_post_at (NULLS FIRST would float a gutted
    topic to the top and a None cursor position 500s).
    """
    from .models import Post, Topic

    live_posts = Post.objects.filter(
        topic=OuterRef("pk"), live=True, first_published_at__isnull=False
    )
    latest = live_posts.order_by("-first_published_at")
    Topic.objects.filter(pk=topic_id).update(
        reply_count=Coalesce(
            Subquery(
                live_posts.filter(is_opening_post=False)
                .values("topic")
                .annotate(c=Count("pk"))
                .values("c")
            ),
            Value(0),
        ),
        last_post_at=Coalesce(
            Subquery(latest.values("first_published_at")[:1]), "created_at"
        ),
        last_post_author_id=Subquery(latest.values("author_id")[:1]),
        # .update() bypasses auto_now; /sync/ depends on updated_at moving.
        updated_at=timezone.now(),
    )


def _refresh_board_counters(board_id):
    from .models import Forum, Post, Topic

    Forum.objects.filter(pk=board_id).update(
        post_count=Coalesce(
            Subquery(
                # topic__live too: posts of an unpublished (taken-down) topic
                # are API-invisible and must not count.
                Post.objects.filter(
                    topic__board=OuterRef("pk"), live=True, topic__live=True
                )
                .values("topic__board")
                .annotate(c=Count("pk"))
                .values("c")
            ),
            Value(0),
        ),
        topic_count=Coalesce(
            Subquery(
                Topic.objects.filter(board=OuterRef("pk"), live=True)
                .values("board")
                .annotate(c=Count("pk"))
                .values("c")
            ),
            Value(0),
        ),
    )


def _earned_level(post_count, thresholds):
    earned = 0
    # int() the keys: a host may configure this from JSON/env where dict keys are
    # strings, which would otherwise break the comparison against int levels.
    for level, min_posts in sorted((int(k), v) for k, v in thresholds.items()):
        if post_count >= min_posts:
            earned = max(earned, level)
    return earned


def _refresh_profile(author_id):
    """Recount the author's visible posts and re-derive trust — BOTH directions.

    Demotion matters: autopublish trust earned from posts later removed as spam
    must be revoked, or the moderation gate is permanently defeated. A level
    staff set (``trust_level_override``) never moves. Otherwise a level the old
    post_count could not have earned was granted manually (admin) — those
    are only ever promoted, never clawed back. (Stored post_count is maintained
    by these same handlers, so it reflects the pre-change state here.)
    """
    from .conf import get_setting
    from .models import ForumProfile, Post

    if author_id is None:
        return
    # Seed read_watermark_at the same way ForumProfile.for_user does — a trust
    # recount is not "this user read something" (todo 285). Passed as a
    # callable so the user lookup only runs on the create branch.
    profile, _ = ForumProfile.objects.get_or_create(
        user_id=author_id,
        # django-stubs 6.1 types defaults values as field values only; Django
        # calls a callable default on the create branch (QuerySet.get_or_create).
        defaults={  # type: ignore[misc]
            "read_watermark_at": lambda: (
                ForumProfile.initial_read_watermark_for_user_id(author_id)
            ),
            # Same seeding as ForumProfile.for_user — a first row created by a
            # recount must not silently skip the host's digest default.
            "digest_frequency": lambda: get_setting("DIGEST_DEFAULT_FREQUENCY"),
        },
    )
    thresholds = get_setting("TRUST_THRESHOLDS")
    with transaction.atomic():
        locked = ForumProfile.objects.select_for_update().get(pk=profile.pk)
        old_earned = _earned_level(locked.post_count, thresholds)
        # topic__live too: posts in a taken-down topic must not keep funding
        # the author's autopublish trust.
        new_count = Post.objects.filter(
            author_id=author_id, live=True, topic__live=True
        ).count()
        new_earned = _earned_level(new_count, thresholds)
        if locked.trust_level_override is not None:
            locked.trust_level = locked.trust_level_override
        elif locked.trust_level <= old_earned:
            locked.trust_level = new_earned
        else:
            locked.trust_level = max(locked.trust_level, new_earned)
        locked.post_count = new_count
        locked.save(update_fields=["post_count", "trust_level"])


def _clear_solution_for_post(post_id):
    """Drop a topic's accepted-answer state when that answer stops being visible.

    The clearing rule for audit H6: a Solved badge must never point at a post a
    reader cannot see. Implemented as an explicit state clear, NOT as a
    liveness check at serialize time, so `is_solved` stays a plain column read
    and the topic-list query pins stay flat (no join per row).

    The FK's `on_delete=SET_NULL` covers a hard delete's `solved_post` but
    leaves `solved_at` behind, so the delete receiver calls this too — one
    helper, one definition of "not solved".

    Bumps `updated_at` because `.update()` bypasses `auto_now` and /sync/
    clients page on that column — without it a mobile cache would keep showing
    Solved on a topic whose answer was just taken down.
    """
    from .models import Topic

    solved = Topic.objects.filter(solved_post_id=post_id)
    topic_ids = list(solved.values_list("pk", flat=True))
    if not topic_ids:
        return
    solved.update(solved_post=None, solved_at=None, updated_at=timezone.now())
    for topic_id in topic_ids:
        notify(solution_unmarked, sender=Topic, topic_id=topic_id)


def _refresh_for_post(post):
    _refresh_topic_counters(post.topic_id)
    _refresh_board_and_author(post)


def _refresh_board_and_author(post):
    """The board and profile half of ``_refresh_for_post``."""
    from .models import Topic

    board_id = (
        Topic.objects.filter(pk=post.topic_id)
        .values_list("board_id", flat=True)
        .first()
    )
    if board_id is not None:
        _refresh_board_counters(board_id)
    _refresh_profile(post.author_id)


def _refresh_topic_authors(topic_id, *, exclude_author_id=None):
    """Re-derive trust/post_count for every author with live posts in a topic.

    Used when the TOPIC's own liveness flips (publish/unpublish/delete): the
    posts keep live=True but their visibility — and therefore the trust they
    fund — changes. Bounded by topic size; topic-level moderation is rare.
    ``exclude_author_id`` skips an author whose profile was just recounted
    with the topic already live (the linked opening-post publish, todo 431).
    """
    from .models import Post

    # .order_by() clears Post.Meta.ordering: Django adds an ordering column to
    # a SELECT DISTINCT, which would make it one row per post, and so one
    # recount per post instead of per author (todo 557).
    author_ids = (
        Post.objects.filter(topic_id=topic_id, live=True, author_id__isnull=False)
        .values_list("author_id", flat=True)
        .order_by()
        .distinct()
    )
    if exclude_author_id is not None:
        author_ids = author_ids.exclude(author_id=exclude_author_id)
    for author_id in author_ids:
        _refresh_profile(author_id)


def _same_author(a_id, b_id):
    # Two account-deleted authors are both NULL (SET_NULL); NULL is nobody,
    # not "the same person", so it never matches (IDOR, audit M18).
    return a_id is not None and a_id == b_id


def _held_for_changes(post):
    """Whether ``post`` has an active workflow state the spam screen left in
    NEEDS_CHANGES."""
    state = post.current_workflow_state
    return state is not None and state.status == state.STATUS_NEEDS_CHANGES


def _publish_counterpart(obj, trigger_revision, *, prefer_latest_revision=False):
    """Publish the other half of a thread (topic <-> opening post, todo 422).

    Publishes a fresh revision of ``obj``'s row, except with
    ``prefer_latest_revision`` (the opening post, todo 432) when the latest
    revision is newer than the row: an edit to a never-published post can
    exist only as a revision, so publishing the row would put the ORIGINAL
    body live. The author's API edit creates exactly that divergence since
    todo 579: PATCH /forum/posts/<id>/ reaches the author's own pending
    opening post, and submit_edit_for_moderation screens the edit as a
    revision without writing the row. (The Post snippet's "Save draft" in
    /cms/ writes the row before its revision for an object that is not live,
    wagtail.actions.edit.EditAction, so the two agree.) The reverse also
    holds: a full-row save() after such an edit makes the row newer, and the
    row wins, dropping the edit (see "Pending opening posts" in
    backend/docs/patterns/domain/forum.md; the pending page's Approve differs,
    it always publishes the revision).
    The topic keeps the row: it carries freshly recounted counters that a
    stale revision would overwrite.

    Attributed to the admin's acting user when there is one (a moderator's
    publish, including the workflow Approve action, which republishes the
    AUTHOR's revision), else to whoever made the triggering revision (the
    author on the API path, where no LogContext is active).
    ``skip_permission_checks``: the trust/moderation logic that published the
    trigger is the authority here, as in workflow._route_revision_by_trust.

    Never raises. This runs inside the trigger's own ``published`` receiver,
    and a failure here must not abort the trigger's publish half-way (its
    activity, badges, audit log and workflow cancel all come after the
    signal). The savepoint keeps a failed publish from poisoning an
    enclosing admin transaction; the trigger still publishes, and publishing
    it again retries the link (the gates below look at whether the other
    half was ever published, not at the trigger's publish count).
    """
    from wagtail.log_actions import get_active_log_context

    user = get_active_log_context().user or getattr(trigger_revision, "user", None)
    try:
        with transaction.atomic():
            revision = obj.latest_revision if prefer_latest_revision else None
            if revision is None or revision.created_at <= obj.updated_at:
                revision = obj.save_revision(user=user)
            revision.publish(user=user, skip_permission_checks=True)
    except Exception:
        logger.exception(
            "[ERROR] wagtail_forum could not publish %s %s with its thread",
            type(obj).__name__,
            obj.pk,
        )
        return False
    return True


@receiver(published)
def update_counters_on_publish(sender, instance, **kwargs):
    from .models import ForumActivityDate, Post, Topic

    if isinstance(instance, Topic):
        opening = instance.posts.filter(is_opening_post=True).first()
        linked_author_id = None
        if (
            opening is not None
            and not opening.live
            and opening.first_published_at is None
            and _same_author(opening.author_id, instance.author_id)
        ):
            # A moderator approving the topic approves the thread: publish its
            # never-published opening post too, or the thread goes live empty
            # (todo 422). Never-published, not merely `not live`: an opening
            # post a moderator took down stays down.
            # An author edit the spam screen held (todo 579) exists only as
            # the latest revision, in an active NEEDS_CHANGES state: publish
            # the row, the body the moderator approved, never that edit
            # (PR #1035 review). A thread held at creation has one body, in
            # the row and its revision alike, so it still goes live (todo 422).
            if _publish_counterpart(
                opening,
                kwargs.get("revision"),
                prefer_latest_revision=not _held_for_changes(opening),
            ):
                # revision.publish() saves a copy built from the revision, so
                # this instance still reads live=False; hosts get the live row.
                opening.refresh_from_db()
                # Only a post that really went live sent `published`, whose
                # receiver recounted the board and author. Since Wagtail 8.1.1
                # an opening post scheduled for later (go_live_at) is saved
                # live=False with no signal, so the topic must recount here.
                if opening.live:
                    linked_author_id = opening.author_id
        # The API flow publishes the topic AFTER its opening post, so the post's
        # recount ran while the topic was still a draft — recount here too or
        # board.topic_count permanently undercounts (audit H2). Author trust is
        # also visibility-dependent (topic__live), so re-derive it. After the
        # linked opening-post publish above, whose own receiver already
        # recounted the board and its author with this topic live: skip those
        # here, so an approved thread recounts each once (todo 431).
        if linked_author_id is None:
            _refresh_board_counters(instance.board_id)
        _refresh_topic_authors(instance.pk, exclude_author_id=linked_author_id)
        if _is_first_publish(instance):
            # Fired from the TOPIC publish (not the opening post's) so the topic
            # is already live when a host deep-links to it. `post` is None for
            # admin-created topics that have no opening post yet.
            notify(topic_created, sender=Topic, post=opening, topic=instance)
            # Badges (todo 348): a topic going live is what makes its
            # identification attachment count (`identifications_shared`).
            award_after_commit(instance.author_id)
        return
    if not isinstance(instance, Post):
        return
    post = instance
    if _is_first_publish(post) and not post.is_opening_post:
        notify(reply_added, sender=Post, post=post, topic=post.topic)
    _refresh_topic_counters(post.topic_id)
    # The topic this opening post publishes with it (todo 422), if any. Read
    # AFTER the topic recount: its publish saves a revision from this row, so
    # the topic's revision must snapshot fresh counters.
    linked_topic = None
    if post.is_opening_post:
        # The opening post going live publishes its author's never-published
        # topic, on every path: the API's moderation routing and a moderator's
        # admin publish alike. Never-published, not "first publish of this
        # post": a topic a moderator took down stays down, yet republishing the
        # post still repairs a thread whose topic never went live. Same-author
        # only (IDOR, audit M18).
        topic = Topic.objects.get(pk=post.topic_id)
        if (
            not topic.live
            and topic.first_published_at is None
            and _same_author(topic.author_id, post.author_id)
        ):
            linked_topic = topic
    if linked_topic is None:
        _refresh_board_and_author(post)
    # Day-streak activity (todo 300) — HERE only, not in _refresh_for_post
    # (which unpublish/delete also call): a takedown must never count as a
    # day of activity, or a moderated-away post would fabricate a streak
    # entry. Gated on _is_first_publish (code review, same helper as the
    # reply_added notify() above) — NOT unconditional: an unconditional
    # call would also fire on a later-day EDIT of already-live content
    # (submit_edit_for_moderation -> revision.publish()), fabricating a
    # streak day for a post that already existed. First-publish still
    # covers a moderation-delayed publish landing on a different day than
    # the post was drafted — that's still publish #1 for this object, just
    # a late one.
    if _is_first_publish(post) and post.author_id is not None:
        ForumActivityDate.record(post.author_id)
        # Badges (todo 348), after the activity row above so a streak badge
        # sees today's day; on_commit so a rolled-back publish awards nothing.
        award_after_commit(post.author_id)
    if linked_topic is not None:
        # Last, so this post's own publish bookkeeping is done before the
        # nested one. The nested topic publish recounts the board and every
        # author in the topic with the topic live, so the board and profile
        # recount was skipped above (todo 431); a failed link still owes it.
        if not _publish_counterpart(linked_topic, kwargs.get("revision")):
            _refresh_board_and_author(post)


@receiver(solution_marked)
def award_badges_on_solution(sender, topic, post, **kwargs):
    """`solutions_accepted` moved for the answer's author (todo 348). The
    view fires solution_marked inside on_commit already, so evaluate now."""
    if post is not None:
        award_badges_for_user(post.author_id)


@receiver(unpublished)
def update_counters_on_unpublish(sender, instance, **kwargs):
    from .models import Post, Topic

    if isinstance(instance, Topic):
        _refresh_board_counters(instance.board_id)
        _refresh_topic_authors(instance.pk)
    elif isinstance(instance, Post):
        # Taking the accepted answer down (moderation, or the author editing it
        # back into the review queue) clears the topic's Solved state — audit
        # H6's clearing rule. Unpublish leaves live=False on an existing row, so
        # the FK's SET_NULL never fires here; this is the only thing that
        # clears it.
        _clear_solution_for_post(instance.pk)
        _refresh_for_post(instance)


# Topic pks currently being deleted, with the author ids to reconcile after the
# cascade. Lets the per-Post delete receiver skip redundant topic/board/profile
# recounts while the parent topic's cascade is in flight (a 200-reply topic
# would otherwise recount the board 200 times). Thread-local: deletes on other
# threads must not see this thread's markers.
_deleting_topics = threading.local()


def _deleting_map():
    if not hasattr(_deleting_topics, "map"):
        _deleting_topics.map = {}
    return _deleting_topics.map


def is_topic_deleting(topic_id):
    """Whether this topic's delete cascade is running on this thread.

    A host receiver on a Post's ``post_delete`` uses it to stay quiet while the
    whole topic goes (the topic's own delete stands for its posts).
    """
    return topic_id in _deleting_map()


@receiver(pre_delete, sender="wagtail_forum.Topic")
def mark_topic_deleting(sender, instance, **kwargs):
    from .models import Post

    author_ids = set(
        Post.objects.filter(
            topic_id=instance.pk, live=True, author_id__isnull=False
        ).values_list("author_id", flat=True)
    )
    _deleting_map()[instance.pk] = author_ids


@receiver(post_delete, sender="wagtail_forum.Topic")
def update_counters_on_topic_delete(sender, instance, **kwargs):
    author_ids = _deleting_map().pop(instance.pk, set())
    _refresh_board_counters(instance.board_id)
    for author_id in author_ids:
        _refresh_profile(author_id)
    # Record a tombstone so delta-sync clients can evict the deleted topic
    # from their local cache without requiring a full resync (Issue 6).
    from .models.tombstones import TopicDeletedLog

    TopicDeletedLog.objects.create(topic_id=instance.pk, board_id=instance.board_id)


@receiver(pre_delete, sender="wagtail_forum.Post")
def clear_solution_on_post_delete(sender, instance, **kwargs):
    """Clear the topic's Solved state BEFORE the FK's SET_NULL fires.

    `on_delete=SET_NULL` would null `solved_post` but leave `solved_at`
    populated — a topic reading "solved at 14:03" with no answer. Doing it in
    `pre_delete` (while the FK still resolves) lets the one
    `_clear_solution_for_post` helper own both fields; SET_NULL stays as the
    DB-level backstop for any delete path that bypasses signals.

    Skipped while the parent topic is itself mid-cascade — the topic row is
    about to disappear, so a per-post UPDATE against it is pure waste on a
    200-reply thread (same reasoning as the counter receiver below).
    """
    if instance.topic_id in _deleting_map():
        return
    _clear_solution_for_post(instance.pk)


@receiver(post_delete, sender="wagtail_forum.Post")
def update_counters_on_post_delete(sender, instance, **kwargs):
    # Draft deletions never contributed to any counter. When the parent topic
    # is mid-cascade, its own delete receiver reconciles board + profiles once.
    if not instance.live or instance.topic_id in _deleting_map():
        return
    _refresh_for_post(instance)


# A move made in the /cms/ editor (a Topic's board, a Post's topic) saves the
# row through revision.publish(), whose receiver recounts only the
# destination. Remember the row's old parent before the save and recount it
# after, or the side it left keeps the moved counts (audit 2026-11-21 M2).
# services.forum_structure.move_topics recounts both sides itself.
_MOVE_FIELDS = {"wagtail_forum.Topic": "board_id", "wagtail_forum.Post": "topic_id"}


def _remember_old_parent(sender, instance, update_fields=None, **kwargs):
    field = _MOVE_FIELDS[sender._meta.label]
    if instance.pk is None or (
        update_fields is not None
        and not {field, field.removesuffix("_id")} & set(update_fields)
    ):
        return
    instance._wf_old_parent_id = (
        sender._base_manager.filter(pk=instance.pk)
        .values_list(field, flat=True)
        .first()
    )


def _recount_the_parent_it_left(sender, instance, **kwargs):
    old_id = instance.__dict__.pop("_wf_old_parent_id", None)
    if old_id is None or old_id == getattr(instance, _MOVE_FIELDS[sender._meta.label]):
        return
    if sender._meta.label == "wagtail_forum.Topic":
        _refresh_board_counters(old_id)
        return
    from .models import Topic

    _refresh_topic_counters(old_id)
    old_board_id = (
        Topic.objects.filter(pk=old_id).values_list("board_id", flat=True).first()
    )
    if old_board_id is not None:
        _refresh_board_counters(old_board_id)


for _label in _MOVE_FIELDS:
    pre_save.connect(
        _remember_old_parent, sender=_label, dispatch_uid=f"wf_move_pre_{_label}"
    )
    post_save.connect(
        _recount_the_parent_it_left,
        sender=_label,
        dispatch_uid=f"wf_move_post_{_label}",
    )


@receiver(
    pre_delete,
    sender=get_image_model_string(),
    dispatch_uid="wagtail_forum.warn_image_shown_by_live_posts",
)
def warn_when_deleting_an_image_live_posts_show(sender, instance, **kwargs):
    """Read-side guard for forum images (Wagtail quick wins, item 3).

    Post is a registered snippet, so Wagtail's ReferenceIndex already tracks
    the images a body's ImageChooserBlock references — the image usage view
    and the delete confirmation list the posts natively. This adds the one
    thing they don't: a log line an operator can alert on when an image a
    LIVE post still shows is deleted anyway (the post keeps a dangling image
    block; the API serializer renders nothing for it). Deliberately never
    blocks the delete — a moderator removing an abusive image must win.
    Drafts/unpublished posts are ignored: nothing public breaks."""
    post_model = sender._meta.apps.get_model("wagtail_forum", "Post")
    post_ids = (
        ReferenceIndex.get_references_to(instance)
        .filter(base_content_type=ContentType.objects.get_for_model(post_model))
        .values_list("object_id", flat=True)
        .distinct()
    )
    live = list(
        post_model.objects.filter(pk__in=[int(pk) for pk in post_ids], live=True)
        .values_list("pk", "topic_id")
        .order_by("pk")
    )
    if not live:
        return
    logger.warning(
        "[IMAGE] Image %s (%r) deleted while shown by %d live forum post(s): %s",
        instance.pk,
        instance.title,
        len(live),
        ", ".join(f"post {pk} in topic {topic_id}" for pk, topic_id in live),
    )


@receiver(post_save, sender="wagtail_forum.Forum")
def copy_category_grants_to_new_forum(sender, instance, created, raw=False, **kwargs):
    """A new forum or link starts with its category's grants (todo 675), so
    a forum created in a restricted category is never more open than it,
    and no new forum is ever invisible (phpBB's footgun). A category with no
    grants leaves the new row on the defaults. Fixtures (``raw``) are left
    as loaded."""
    if not created or raw or instance.parent_id is None:
        return
    from .models import ForumGrant
    from .services.forum_permissions import copy_permissions

    if ForumGrant.objects.filter(forum_id=instance.parent_id).exists():
        copy_permissions(instance.parent, instance)
