import hashlib
import html
import logging
import re
from datetime import timedelta
from typing import Any

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.exceptions import ImproperlyConfigured
from django.db import IntegrityError, transaction
from django.db.models import (
    BooleanField,
    Case,
    CharField,
    Count,
    DateTimeField,
    Exists,
    ExpressionWrapper,
    F,
    Func,
    IntegerField,
    Max,
    OuterRef,
    Prefetch,
    Q,
    StringAgg,
    Subquery,
    Value,
    When,
)
from django.db.models.functions import Coalesce, Greatest
from django.http import Http404
from django.shortcuts import get_object_or_404
from django.urls import reverse
from django.utils import timezone
from django.utils.dateparse import parse_datetime
from django.utils.module_loading import import_string
from django.utils.translation import gettext_lazy as _
from rest_framework import generics
from rest_framework import status as http_status
from rest_framework.exceptions import (
    APIException,
    NotFound,
    PermissionDenied,
    ValidationError,
)
from rest_framework.parsers import FormParser, MultiPartParser
from rest_framework.permissions import (
    AllowAny,
    IsAuthenticated,
    IsAuthenticatedOrReadOnly,
)
from rest_framework.response import Response
from rest_framework.views import APIView
from wagtail.actions.unpublish import UnpublishAction
from wagtail.images import get_image_model
from wagtail.search.backends import get_search_backend

try:  # Schema annotations are optional — hosts without drf-spectacular still work.
    from drf_spectacular.types import OpenApiTypes
    from drf_spectacular.utils import (
        OpenApiExample,
        OpenApiParameter,
        extend_schema,
        extend_schema_view,
    )
except ImportError:  # pragma: no cover
    # The stand-ins below redefine the imported names; mypy sees drf-spectacular
    # installed and flags each one. The optional dependency is deliberate.
    def extend_schema(**kwargs):  # type: ignore[misc]
        def decorator(fn):
            return fn

        return decorator

    def extend_schema_view(**kwargs):  # type: ignore[misc]
        def decorator(cls):
            return cls

        return decorator

    def OpenApiExample(*args, **kwargs):  # type: ignore[no-redef]  # noqa: N802 - mirrors drf-spectacular API
        return None

    class OpenApiParameter:  # type: ignore[no-redef]  # noqa: N801 - mirrors drf-spectacular API
        QUERY = "query"

        def __init__(self, *args, **kwargs):
            pass

    class OpenApiTypes:  # type: ignore[no-redef]  # noqa: N801 - mirrors drf-spectacular API
        BOOL = "bool"


from ..blocks import ForumBodyBlock
from ..collections import get_forum_image_collection
from ..conf import get_setting
from ..embeds import stored_embed_urls
from ..link_previews import link_preview_envelope, link_preview_snapshots
from ..models import (
    Forum,
    ForumIdentificationAttachment,
    ForumIndex,
    ForumModerator,
    ForumProfile,
    ForumRead,
    ForumSubscription,
    Poll,
    PollOption,
    Post,
    Reaction,
    Report,
    Topic,
    TopicRead,
    UserBlock,
    UserMute,
)
from ..models.posts import BLOCK_FORBIDDEN
from ..models.subscriptions import COUNTED_LEVELS
from ..plain_text import safe_strip_tags
from ..quotes import stored_quotes
from ..services.forum_permissions import (
    ATTACH,
    POLL,
    POST,
    REPLY,
    bypasses_closed,
    capability_annotations,
    unlocked_forum_ids,
    user_can,
    visible_categories,
    visible_forums,
)
from ..workflow import submit_edit_for_moderation, submit_for_moderation
from .exceptions import (
    Conflict,
    ForumAttachDenied,
    ForumClosed,
    ForumLocked,
    ForumPollDenied,
    ForumPostDenied,
    ForumReplyDenied,
    UnprocessableEntity,
)
from .idempotency import fingerprint, idempotency_cache_key, remember, replay, reserve
from .pagination import PostCursorPagination, TopicCursorPagination
from .presence import effective_online_window_seconds
from .sanitize import image_block_pk, normalise_alt_text, serialize_forum_intro
from .serializers import (
    AUTHOR_SCHEMA,
    FORUM_BODY_SCHEMA,
    MODERATOR_NAME_SEPARATOR,
    BoardSerializer,
    ForumCategoryListSerializer,
    ForumCategorySerializer,
    MeProfileSerializer,
    PostEditSerializer,
    PostSerializer,
    ReactionSerializer,
    ReplyCreateSerializer,
    ReportSerializer,
    TopicCreateSerializer,
    TopicDetailSerializer,
    TopicListSerializer,
    build_forum_embed_map,
    build_forum_image_map,
    build_forum_quote_map,
    serialize_forum_author,
    serialize_forum_body,
    serialize_image_for_api,
)
from .upload_validation import normalize_image_upload, validate_image_upload
from .versioning import UnversionedForumAPIMixin

logger = logging.getLogger("wagtail_forum")

# Retries for the slug auto-dedup loop on topic create (see _create_topic).
MAX_SLUG_ATTEMPTS = 5


def _visible_boards(user=None, *, request=None):
    """The forums the API may expose to ``user`` (the guest view when None).

    Given ``request``, the reader is ``request.user`` and the password forums
    this session unlocked count as open (todo 680). The rule itself, grants,
    bypasses and the ForumIndex gate, is ``services.forum_permissions.
    visible_forums`` (todos 675-676): one lazy queryset, so a
    ``board__in=_visible_boards(...)`` caller adds no query of its own.
    """
    return _visible_rows(Forum.FORUM, user=user, request=request)


def _visible_rows(*forum_types, user=None, request=None, include_locked=False):
    """The visible rows of ``forum_types`` for ``user`` / ``request`` (the
    category index adds links, todo 670). Same rules for every type.

    Categories and links never hold topics, so they are never "boards" —
    `/forum/boards/` (the Flutter contract) lists only forums. Hidden rows
    are 404, never 403 (no existence leak).
    """
    unlocked: list[int] = []
    if request is not None:
        user = request.user
        unlocked = unlocked_forum_ids(request)
    return visible_forums(
        user, *forum_types, unlocked=unlocked, include_locked=include_locked
    )


def visible_topics(user=None, *, request=None):
    """Topics the API may expose: live, on a board visible to the reader
    (audit M6/M7; todo 676).

    The one definition of topic visibility. Public so a host can apply the
    same rule outside a REST view (the live-updates socket).
    """
    return Topic.objects.filter(
        live=True, board__in=_visible_boards(user, request=request)
    )


def _get_visible_post(post_id, request=None):
    """Fetch a live, visible post or 404 in a SINGLE query.

    Folds the no-existence-leak visibility guard (audit M6/M7) into the lookup:
    a hidden post, a post on a non-live topic, or a post on a board the
    reader may not read is 404, never 403. Shared by PostWriteView
    (edit/delete) and ReactionToggleView so the predicate has one shape.
    """
    return get_object_or_404(
        Post.objects.filter(
            live=True,
            topic__live=True,
            topic__board__in=_visible_boards(request=request),
        ).select_related("topic__board", "author__wagtail_forum_profile__avatar"),
        id=post_id,
    )


def _get_visible_topic(topic_id, request=None):
    """Fetch a live, visible topic or 404 in a SINGLE query.

    Same no-existence-leak visibility guard as _get_visible_post, scoped to
    Topic (audit M6/M7, todo 253 slice 3).
    """
    return get_object_or_404(visible_topics(request=request), id=topic_id)


def _get_board(slug, request=None):
    """Resolve a board the reader may read by slug, 404ing hidden or unknown
    ones. A password forum this session has not unlocked is 403
    ``forum_locked`` (todo 680): its row is listed with a lock, so its
    existence is no secret, and the web client shows the unlock form.

    Forum and link slugs are unique forum-wide (a partial DB constraint,
    todo 665).
    """
    board = (
        _visible_rows(Forum.FORUM, request=request, include_locked=True)
        .filter(slug=slug)
        .first()
    )
    if board is None:
        raise NotFound()
    if (
        board.password_hash
        and not _visible_boards(request=request).filter(pk=board.pk).exists()
    ):
        raise ForumLocked()
    return board


# The 403 each write flag answers with (todo 677).
_FLAG_DENIED: dict[str, type[APIException]] = {
    POST: ForumPostDenied,
    REPLY: ForumReplyDenied,
    POLL: ForumPollDenied,
    ATTACH: ForumAttachDenied,
}


def _enforce_forum_write(request, board, *flags):
    """Reject a write to ``board`` the caller may not make: 403
    ``forum_closed`` for a closed forum (todo 669; staff and the forum's
    moderators exempt), then 403 ``forum_<flag>_denied`` for the first
    missing flag (todo 677). Runs after the visibility lookup, so a forum the
    caller cannot see is still a 404."""
    user = request.user
    if board.is_closed and not bypasses_closed(user, board):
        raise ForumClosed()
    for flag in flags:
        if not user_can(user, board, flag):
            raise _FLAG_DENIED[flag]()


def _anonymous_viewer_key(request) -> str:
    """Who an anonymous reader is for the view-count dedup: the host's
    ``VIEW_COUNT_CLIENT_RESOLVER`` answer, else ``REMOTE_ADDR`` (todo 730, audit
    2026-11-21 L15). Behind a proxy ``REMOTE_ADDR`` is the proxy's address,
    so every anonymous reader would share one key and count as one view."""
    fallback = str(request.META.get("REMOTE_ADDR") or "anon")
    path = get_setting("VIEW_COUNT_CLIENT_RESOLVER")
    if not path:
        return fallback
    try:
        answer = str(import_string(path)(request) or fallback)
    except Exception:
        # Analytics only: a broken hook must never fail the topic read.
        logger.exception("[FORUM] VIEW_COUNT_CLIENT_RESOLVER failed")
        return fallback
    # Hashed: the resolver's answer is the reader's real address, and the
    # dedup key puts it next to a topic id in the cache.
    return hashlib.sha256(answer.encode("utf-8", "replace")).hexdigest()[:32]


def _image_block_ids(body):
    """The image ids a raw stream body references (``None`` for an image
    block with no usable id). A forum body is a flat stream (blocks.py)."""
    ids = []
    for block in body or []:
        if isinstance(block, dict) and block.get("type") == "image":
            ids.append(image_block_pk(block.get("value")))
    return ids


def _annotate_topic_unread(qs, user):
    """Annotate `is_unread` on a Topic queryset (todo 253 slice 5, H10).

    Always present — a constant for anonymous requests, the real chain for
    authenticated ones — so the serializer field needs no special-casing.

    A topic is unread when its `last_post_at` is newer than the LATEST of
    this user's read floors (todo 671): their explicit `TopicRead` for this
    exact topic, their `ForumRead` "mark forum read" for its forum, and their
    `ForumProfile.read_watermark_at` ("mark all read"; backfilled to launch
    time for existing profiles, stamped at profile-creation time for new
    ones), falling back to the fixed `UNREAD_LAUNCH_AT` launch constant for
    a user with no profile row at all. The latest, not the most specific
    (it was a Coalesce before 671): a topic read last week must still clear
    when its forum, or the whole board, is marked read today. Each floor is
    Coalesced to the base first, so a missing row never NULLs the GREATEST
    (NULL-propagating outside PostgreSQL).

    Both `Subquery` lookups below fold into the single SELECT as correlated
    scalar-subquery expressions — zero added Python-level queries, so this
    does not change the endpoint's pinned query count (see
    test_topics_list.py).

    `UNREAD_LAUNCH_AT` must parse to a real datetime — a misconfigured value
    would otherwise silently degrade `is_unread` to `False` for every
    profile-less user, so this fails loud instead.
    """
    if not user.is_authenticated:
        return qs.annotate(is_unread=Value(False, output_field=BooleanField()))
    read_at = TopicRead.objects.filter(user=user, topic=OuterRef("pk")).values(
        "last_read_at"
    )[:1]
    watermark = ForumProfile.objects.filter(user=user).values("read_watermark_at")[:1]
    launch_setting = get_setting("UNREAD_LAUNCH_AT")
    launch_at = parse_datetime(launch_setting)
    if launch_at is None:
        raise ImproperlyConfigured(
            f"WAGTAILFORUM_UNREAD_LAUNCH_AT={launch_setting!r} is not a valid "
            "ISO 8601 datetime (e.g. '2026-07-16T00:00:00Z')."
        )
    if timezone.is_naive(launch_at):
        launch_at = timezone.make_aware(launch_at)
    forum_read = ForumRead.objects.filter(user=user, forum=OuterRef("board_id")).values(
        "marked_at"
    )[:1]
    base = Coalesce(Subquery(watermark), Value(launch_at, output_field=DateTimeField()))
    return qs.alias(
        # The floor every topic shares. Never above `_read_baseline`, so a
        # caller that counts unread topics can pre-filter on it: unlike the
        # GREATEST, it is a constant per query, which an index on
        # (board, -last_post_at) can range-scan (audit 2026-11-24 F105).
        _read_floor=base,
        _read_baseline=Greatest(
            Coalesce(Subquery(read_at), base),
            Coalesce(Subquery(forum_read), base),
            base,
        ),
    ).annotate(is_unread=Q(last_post_at__gt=F("_read_baseline")))


def _annotate_forum_has_unread(qs, user):
    """Annotate `has_unread` on a Forum queryset (todo 671): any live topic
    the viewer would see as unread in that forum's topic list (same floors as
    `_annotate_topic_unread`, same hidden authors). One correlated `EXISTS`
    per row inside the caller's SELECT, so it adds no query. A constant
    `False` for anonymous viewers, who have no read state."""
    if not user.is_authenticated:
        return qs.annotate(has_unread=Value(False, output_field=BooleanField()))
    topics = _annotate_topic_unread(
        Topic.objects.filter(board=OuterRef("pk"), live=True), user
    ).filter(is_unread=True, last_post_at__gt=F("_read_floor"))
    topics = _exclude_blocked_authors(topics, user)
    return qs.annotate(has_unread=Exists(topics))


def _annotate_forum_watch(qs, user):
    """Annotate the viewer's ``watch_level`` (todo 672) and, for a forum they
    track or watch, ``unread_count``: how many of its topics read as unread
    (the topic list's own rule, ``_annotate_topic_unread``, and hidden
    authors left out). Both are correlated subqueries inside the caller's
    SELECT, so neither adds a query. Null for guests and untracked forums."""
    if not user.is_authenticated:
        return qs.annotate(
            watch_level=Value(None, output_field=CharField()),
            unread_count=Value(None, output_field=IntegerField()),
        )
    level = ForumSubscription.objects.filter(user=user, forum=OuterRef("pk")).values(
        "level"
    )[:1]
    topics = _annotate_topic_unread(
        Topic.objects.filter(board=OuterRef("pk"), live=True), user
    ).filter(is_unread=True, last_post_at__gt=F("_read_floor"))
    topics = _exclude_blocked_authors(topics, user)
    # COUNT with no GROUP BY: a Func, not an Aggregate, so Django adds none.
    counted = (
        topics.order_by().annotate(n=Func(F("pk"), function="COUNT")).values("n")[:1]
    )
    return qs.annotate(watch_level=Subquery(level, output_field=CharField())).annotate(
        unread_count=Case(
            When(
                watch_level__in=COUNTED_LEVELS,
                then=Coalesce(Subquery(counted, output_field=IntegerField()), 0),
            ),
            default=Value(None, output_field=IntegerField()),
            output_field=IntegerField(),
        )
    )


def _should_filter_blocks(user):
    """Whether block filtering applies to this viewer at all (todo 284/M9).

    A moderator's own blocks are made uniformly inert everywhere, not just
    for "duty" surfaces — the AC only requires that ANOTHER user's blocks
    never affect a moderator's view; making a moderator's own blocklist
    inert too is a deliberate simplification over a duty-vs-preference split.
    """
    return user is not None and user.is_authenticated and not _is_forum_moderator(user)


def _annotate_author_blocked(qs, user, *, author_field="author_id"):
    """Annotate `author_is_blocked` on `qs` — a zero-added-query, per-row flag
    for COLLAPSE/ANNOTATE surfaces (the row stays, the client decides what to
    render). ALWAYS annotates, even for anonymous viewers and moderators —
    those get a constant `False` rather than a skipped annotation. This
    matters for moderators specifically: `PostSerializer.get_is_blocked`
    falls back to a per-object `.exists()` query when the attribute is
    missing, which would (a) cost one extra query per row — an N+1 across a
    page of posts — and (b) return `True` for a moderator's OWN blocks,
    inverting the uniform-inert-for-moderators guarantee every other HIDE
    surface upholds (see test_block_filtering_moderator_bypass.py). A
    constant-`False` annotation keeps both the query count and the value
    correct in one no-op case.

    Uses a correlated EXISTS subquery — the simplest way to get a genuine
    boolean column (Subquery(...).values_list() would need an extra Case/
    When wrap for the same result). Safe to use here as an ANNOTATION; see
    _exclude_blocked_authors for why the EXCLUDE path can't use the same
    construct.
    """
    if not _should_filter_blocks(user):
        return qs.annotate(
            author_is_blocked=Value(False, output_field=BooleanField()),
            author_is_muted=Value(False, output_field=BooleanField()),
        )
    return qs.annotate(
        author_is_blocked=Exists(
            UserBlock.objects.filter(
                blocker_id=user.pk, blocked_id=OuterRef(author_field)
            )
        ),
        # Mute (todo 347): same COLLAPSE contract, its own flag — the client
        # renders a "muted" placeholder/action distinct from "blocked". One
        # direction only: the viewer's OWN mutes, never who muted them.
        author_is_muted=Exists(
            UserMute.objects.filter(muter_id=user.pk, muted_id=OuterRef(author_field))
        ),
    )


def _exclude_blocked_authors(qs, user, *, author_field="author_id"):
    """HIDE-style filter: excludes rows whose `author_field` FK is blocked by
    `user`.

    Uses Subquery(...).values_list()+__in, NOT .exclude(Exists(...)) —
    despite Exists() working fine for the ANNOTATE path above, it can't be
    used here: SearchView passes its querysets straight into Wagtail's
    modelsearch DB backend, whose query-compiler walks the WHERE clause
    introspecting each node for `.target.attname` (declared-field
    validation) and raises AttributeError on an Exists() node it doesn't
    recognize (confirmed via a live 500 in this file's SearchView.get before
    this fix). Subquery()+__in compiles to a plain `IN (subquery)` lookup,
    which the search backend already knows how to walk.

    NULL-safe despite Topic.author/Post.author being nullable (SET_NULL on
    account deletion): confirmed directly against this project's Django
    6.0.7 — `.exclude(nullable_field__in=...)` compiles to
    `NOT (field IN (...) AND field IS NOT NULL)`, so a NULL-author row is
    never matched by the IN and is correctly KEPT, not silently dropped by
    three-valued NULL-IN-list logic (the classic trap this construct would
    otherwise be vulnerable to — Django handles it automatically here,
    confirmed for both a concrete list and a Subquery).
    """
    if not _should_filter_blocks(user):
        return qs
    blocked_ids = UserBlock.objects.filter(blocker_id=user.pk).values("blocked_id")
    # Mute (todo 347) hides on the same HIDE surfaces (topic list, search,
    # experts rail, notifications) — the viewer's own mutes only; a mute
    # never changes what the MUTED member sees, unlike a block.
    muted_ids = UserMute.objects.filter(muter_id=user.pk).values("muted_id")
    return qs.exclude(**{f"{author_field}__in": Subquery(blocked_ids)}).exclude(
        **{f"{author_field}__in": Subquery(muted_ids)}
    )


def _hidden_author_ids(user):
    """The author ids ``_exclude_blocked_authors`` would hide for ``user``, as
    a set, for filtering rows already in memory (a cached ranking). Same rule:
    empty for a viewer whose blocks never apply (anonymous, moderators);
    otherwise the viewer's blocks and mutes, in ONE query."""
    if not _should_filter_blocks(user):
        return frozenset()
    blocked = UserBlock.objects.filter(blocker_id=user.pk).values_list(
        "blocked_id", flat=True
    )
    muted = UserMute.objects.filter(muter_id=user.pk).values_list("muted_id", flat=True)
    return frozenset(blocked.union(muted))


def _replay_or_none(cache_key, payload_fingerprint):
    """Return a replayed Response for a remembered idempotent request.

    Reusing a key with a different payload is a client bug — reject it (422)
    instead of silently returning the previous response (audit M4). A request
    whose twin is still in flight gets 409 (IETF idempotency-key draft) —
    views call reserve() just before their mutating operation, so a request
    failing validation never wedges the key.
    """
    cached = replay(cache_key)
    if cached is None:
        return None
    if cached.get("processing"):
        raise Conflict(_("A request with this Idempotency-Key is being processed."))
    if cached["fingerprint"] != payload_fingerprint:
        raise UnprocessableEntity(
            _("Idempotency-Key was already used with a different payload.")
        )
    # Replay the ORIGINAL status (e.g. 201), not a fresh 200 — clients key on
    # 201 to detect creation (IETF idempotency-key draft).
    response = Response(cached["data"], status=cached["status"])
    # Re-attach any remembered headers (e.g. a 201's Location) so the replay is
    # response-faithful, not just body-faithful (L19).
    for header, value in cached.get("headers", {}).items():
        response[header] = value
    return response


def _created_location(request, name, **kwargs):
    """Absolute URL for a just-created resource's route, namespace-agnostic (L19).

    The forum mounts under different namespaces per host (the package sets
    app_name 'wagtail_forum_api'; a host may include it namespaced, mount its own
    throttled wrappers, or use the urlconf as a bare root with NO namespace).
    Reverse the route within the CURRENT request's namespace so a Location header
    never 500s on a NoReverseMatch.
    """
    namespace = request.resolver_match.namespace
    route = f"{namespace}:{name}" if namespace else name
    return request.build_absolute_uri(reverse(route, kwargs=kwargs))


def _apply_forum_read_cache_headers(response, request, *, public):
    """Cache-Control + Vary for a forum read endpoint (audit M42).

    When ``public`` and the request is anonymous and the response is a success:
    the payload is identical across all anonymous users — every per-user field
    (`is_unread`, `is_subscribed`, `can_edit`/`can_delete`/`can_report`,
    `reacted`) sits at its constant anonymous baseline — so a shared cache
    (Cloudflare) may store it: `public, s-maxage`. `max-age=0` keeps a
    private/browser cache revalidating, so only the CDN holds the anon copy.
    Everything else — any authenticated request, any error (>=400), and every
    request to a ``public=False`` view — gets `private, no-store`: never stored
    by a shared cache, so per-user capabilities can never leak and there is no
    edge-cached copy to serve.

    `Vary` includes both `Cookie` AND `Authorization`: `CookieJWTAuthentication`
    falls back to the Authorization header (the mobile client authenticates that
    way, cookie-less), so a shared cache keyed only on Cookie could hand the
    anonymous entry to a header-authenticated request. Both dimensions keep an
    authenticated request from ever matching the anonymous cache key.
    """
    from django.utils.cache import patch_vary_headers

    user = getattr(request, "user", None)
    is_anonymous = user is None or not user.is_authenticated
    if public and is_anonymous and response.status_code < 400:
        seconds = get_setting("PUBLIC_READ_CACHE_SECONDS")
        response["Cache-Control"] = f"public, s-maxage={seconds}, max-age=0"
    else:
        response["Cache-Control"] = "private, no-store"
    patch_vary_headers(response, ("Cookie", "Authorization"))
    return response


class PublicForumReadCacheMixin:
    """Anonymous GET/HEAD reads are shared-cacheable; authed reads are private.

    Only for reads whose sole staleness is list-level and which have NO
    per-request side effect: board list, topic list, search. Applies to GET/HEAD
    only, so a view that also serves a mutating POST (topic/post create) leaves
    its write responses untouched (no cache header at all). Topic detail and post
    list deliberately use ``PrivateForumReadCacheMixin`` instead — see there.
    """

    _forum_read_public = True

    def finalize_response(self, request, response, *args, **kwargs):
        # A mixin: the APIView it is mixed into supplies finalize_response().
        response = super().finalize_response(request, response, *args, **kwargs)  # type: ignore[misc]
        if request.method in ("GET", "HEAD"):
            _apply_forum_read_cache_headers(
                response, request, public=self._forum_read_public
            )
        return response


class PrivateForumReadCacheMixin(PublicForumReadCacheMixin):
    """GET/HEAD reads are always `private, no-store` — never edge-cached.

    For public reads that must reach the origin every time: TopicDetailView
    (its `retrieve` increments `view_count`, a user-visible sortable metric that
    a CDN cache would undercount) and PostListView (a report-auto-hidden or
    unpublished post must stop being served immediately — there is no CDN purge
    wired, so a shared-cache TTL would keep moderated content live). Still
    explicit `no-store` rather than header-less, so a "cache everything" CDN
    rule can never heuristically store their per-user payloads.
    """

    _forum_read_public = False


def _visible_forum_index():
    """The ForumIndex whose welcome copy the board list carries (todo 278 L2).

    Wagtail lets a host mount more than one forum tree, so like `_get_board`'s
    slug-ambiguity guard this resolves deterministically instead of assuming
    uniqueness: the first live, non-restricted index in tree order. Returns
    None when the host has no forum index at all (the API is still usable —
    `intro` is simply empty).

    Note the asymmetry in the multi-tree case: `results` spans every visible
    tree (`_visible_boards()` is deliberately not scoped to one index), while
    `intro` comes from one. That is the honest shape for a single-forum host,
    which is every host today; a host that really runs two forums side by side
    wants two mount points, not one endpoint arbitrating between them.
    """
    return ForumIndex.objects.live().public().order_by("path").first()


@extend_schema(
    responses={
        200: {
            "type": "object",
            "properties": {
                "results": {"type": "array", "items": {"type": "object"}},
                "intro": {
                    "type": "string",
                    "description": (
                        "Sanitized HTML welcome copy from the ForumIndex page; "
                        "empty string when unset."
                    ),
                },
            },
        }
    },
    description=(
        "List every visible board, flat and unpaginated, plus the forum "
        "index's welcome copy. See the package README's `## List envelopes` "
        "section for why this shape is not the cursor envelope."
    ),
)
class BoardListView(
    UnversionedForumAPIMixin, PublicForumReadCacheMixin, generics.ListAPIView
):
    serializer_class = BoardSerializer
    pagination_class = None  # boards are few; return a flat results list
    # Opt out of host-configured filter backends (DEFAULT_FILTER_BACKENDS): a
    # global OrderingFilter lets any client ?ordering= replace the cursor
    # pagination's pinned-first ordering, and 500s on dotted serializer sources
    # like author__get_username (both verified) — list order is a package
    # contract, not client-selectable.
    filter_backends: list[type] = []

    def get_queryset(self):
        # `last_post_at` per board (todo 278 L2) as a correlated scalar
        # subquery — same idiom as _annotate_topic_unread, so it folds into the
        # single SELECT rather than adding a GROUP BY.
        # A password forum is left out until unlocked (todo 680; owner
        # decision 2026-10-30). This list's clients are the web forum and
        # installed app builds older than the categories index (current
        # builds read `categories/` and have an unlock screen); older builds
        # have no unlock screen, so a locked forum stays hidden here.
        return (
            _visible_boards(request=self.request)
            .annotate(last_post_at=_board_last_post_subquery())
            .order_by("parent__position", "parent_id", "position", "id")
        )

    def list(self, request, *args, **kwargs):
        data = self.get_serializer(self.get_queryset(), many=True).data
        index = _visible_forum_index()
        # `intro` rides along with the board list rather than getting its own
        # endpoint: it is the same page's payload, always fetched together, and
        # a second round-trip would double the forum home page's cold start.
        # Documented as part of the flat envelope in the package README.
        return Response(
            {
                "results": data,
                "intro": serialize_forum_intro(index.intro) if index else "",
            }
        )


def _forum_moderator_names_subquery():
    """The forum in `OuterRef("pk")`'s moderators, users then groups, each
    alphabetically, as one string (`MODERATOR_NAME_SEPARATOR`), or NULL."""
    name = Coalesce("user__username", "group__name")
    return Subquery(
        ForumModerator.objects.filter(forum=OuterRef("pk"))
        .order_by()
        .values("forum")
        .annotate(
            names=StringAgg(
                name,
                delimiter=Value(MODERATOR_NAME_SEPARATOR),
                # Users (no group) first, then groups; each by name. The
                # group id is not an order (round-2 review).
                order_by=(
                    ExpressionWrapper(
                        Q(group__isnull=False), output_field=BooleanField()
                    ),
                    name,
                ),
            )
        )
        .values("names")[:1],
        output_field=CharField(),
    )


def _board_last_post_subquery():
    """The newest live topic's `last_post_at` for the board in `OuterRef("pk")`.

    `last_post_at__isnull=False` is load-bearing: Postgres orders DESC as NULLS
    FIRST, so a live topic that never got a published post would otherwise win
    the sort and blank the column (todo 278 L2).
    """
    return Subquery(
        Topic.objects.filter(
            board=OuterRef("pk"), live=True, last_post_at__isnull=False
        )
        .order_by("-last_post_at")
        .values("last_post_at")[:1]
    )


@extend_schema(
    responses={
        200: ForumCategoryListSerializer,
    },
    description=(
        "List the forum's categories in `position` order, each with its "
        "visible forums nested under `forums` (same row shape as "
        "`/forum/boards/`). A category's `topic_count`, `post_count` and "
        "`last_post_at` are summed from its visible forums at read time. A "
        "password forum the reader has not unlocked (`is_locked`) reports "
        "`topic_count` and `post_count` 0 and adds nothing to its category's "
        "totals. A "
        "category with no visible forum or link is omitted. Each forum row and "
        "each category carries `has_unread` (always false when anonymous); "
        "link rows are under `links`, with `click_count` when tracked. Flat "
        "and unpaginated."
    ),
)
class CategoryListView(UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView):
    """`GET /forum/categories/` — the index grouped by category (todo 665).

    Additive: `/forum/boards/` keeps its flat forum list for Flutter. Two
    queries whatever the number of categories or forums: the categories, and
    one prefetch of their visible forums with the last-post subquery.
    """

    permission_classes = [AllowAny]

    def get(self, request):
        # Forums and links in ONE prefetch (split below), so the query count
        # stays two. A link with no URL (a row saved before todo 670 made the
        # URL required) has nowhere to send a reader and is left out.
        #
        # A password forum this session has not unlocked (todo 680) is listed
        # with `is_locked` and nothing that reveals its topics: no last-post
        # time, no unread mark, no topic template, and no rules, rules URL,
        # icon or image. Moderators (todo 674) are one more correlated
        # subquery, so the count stays two.
        open_rows = _visible_rows(Forum.FORUM, Forum.LINK, request=request)
        locked = ~Q(password_hash="") & ~Q(pk__in=open_rows.values("pk"))
        children = (
            _annotate_forum_has_unread(
                _visible_rows(
                    Forum.FORUM, Forum.LINK, request=request, include_locked=True
                )
                .exclude(forum_type=Forum.LINK, link_url="")
                .annotate(
                    is_locked=ExpressionWrapper(locked, output_field=BooleanField()),
                    last_post_at=_board_last_post_subquery(),
                ),
                request.user,
            )
            .annotate(moderator_names=_forum_moderator_names_subquery())
            # The viewer's capabilities (todo 677) and watch level and unread
            # count (todo 672), each folded into this SELECT.
            .annotate(**capability_annotations(request.user))
            .select_related("image")
            .order_by("position", "id")
        )
        children = _annotate_forum_watch(children, request.user)
        categories = (
            visible_categories(request.user)
            .order_by("position", "id")
            .prefetch_related(
                Prefetch("children", queryset=children, to_attr="visible_rows")
            )
        )
        rows = []
        for category in categories:
            # Any: each row carries the `last_post_at` and `has_unread`
            # annotations, which the Prefetch(to_attr=...) list type does not
            # know about.
            visible: list[Any] = [
                row for row in category.visible_rows if row.forum_type == Forum.FORUM
            ]
            for row in visible:
                if row.is_locked:
                    # Owner decision 2026-11-22 (todo 730, audit L19): a
                    # locked forum's topic and post counts are not public.
                    # They are zeroed here and left out of the category's
                    # totals below; unlocking shows the real numbers.
                    row.topic_count = 0
                    row.post_count = 0
                    row.last_post_at = None
                    row.has_unread = False
                    row.unread_count = None
                    # Written for those who know the password (round-2
                    # review); this response may be the cached guest one.
                    row.topic_template = ""
                    # Owner decision 2026-11-01: name and description only.
                    # The rules, rules URL, icon and image wait for the unlock.
                    row.rules = ""
                    row.rules_url = ""
                    row.icon = ""
                    row.image_id = None
            links: list[Any] = [
                row for row in category.visible_rows if row.forum_type == Forum.LINK
            ]
            if not visible and not links:
                continue  # phpBB skips a category with nothing to show
            stamps = [f.last_post_at for f in visible if f.last_post_at]
            rows.append(
                {
                    "id": category.pk,
                    "name": category.name,
                    "slug": category.slug,
                    "description": category.description,
                    "icon": category.icon,
                    "colour": category.colour,
                    "position": category.position,
                    # Locked rows were zeroed above, so the totals count
                    # only the forums this reader can open.
                    "topic_count": sum(f.topic_count for f in visible),
                    "post_count": sum(f.post_count for f in visible),
                    "last_post_at": max(stamps) if stamps else None,
                    "has_unread": any(f.has_unread for f in visible),
                    "visible_forums": visible,
                    "visible_links": links,
                }
            )
        data = ForumCategorySerializer(
            rows, many=True, context={"request": request}
        ).data
        return Response({"results": data})


@extend_schema(
    responses={200: TopicListSerializer(many=True), 404: dict},
    description=(
        "List a board's live topics, most-recent activity first "
        "(cursor-paginated). Optional ?sort= reorders within the pinned-first "
        "contract — one of: -last_activity_at (default), -created_at, "
        "created_at, -view_count, -post_count; an unknown value is ignored. "
        "Optional ?tag= filters to topics carrying that tag — an exact, "
        "case-insensitive match on a whole tag name (not a substring search); "
        "an unknown tag returns an empty page. "
        "Returns 404 for a hidden/non-live board."
    ),
)
class TopicListView(
    UnversionedForumAPIMixin, PublicForumReadCacheMixin, generics.ListAPIView
):
    serializer_class = TopicListSerializer
    pagination_class = TopicCursorPagination
    filter_backends: list[type] = []  # host filter-backend opt-out — see BoardListView
    # GET (list) is public; only the merged POST (create) needs auth — exactly
    # IsAuthenticatedOrReadOnly (also the project default), declared explicitly.
    permission_classes = [IsAuthenticatedOrReadOnly]
    board: Forum | None = None

    def get_queryset(self):
        # Suppress drf-spectacular's "Failed to obtain model" warning: during
        # schema generation there is no `slug` kwarg to look the board up by.
        if getattr(self, "swagger_fake_view", False):
            return Topic.objects.none()
        board = _get_board(self.kwargs["slug"], self.request)
        # The paginator reads the forum's page size and default sort (todo 669).
        self.board = board
        # Join author + last_post_author down to their ForumProfile.avatar so the
        # unified author object (todo 257 H26) serializes with zero per-row
        # queries — select_related adds JOINs, not queries, so the list pin stays
        # flat (test_topics_list.py).
        qs = (
            Topic.objects.filter(board=board, live=True).select_related(  # type: ignore[misc]  # taggit `tags` is untyped to the plugin
                "author__wagtail_forum_profile__avatar",
                "last_post_author__wagtail_forum_profile__avatar",
            )
            # ONE extra query for the whole page, not one per row — TopicListSerializer
            # .get_tags reads obj.tags.all() (audit M5).
            .prefetch_related("tags")
        )
        # Optional secondary-taxonomy filter (audit M5): ?tag=monstera.
        #
        # EXACT (iexact), never icontains — a substring match would make
        # `?tag=rot` also return "root rot", and these are labels, not search.
        #
        # Case-INsensitive because the API is not the only writer: the Wagtail
        # admin panel writes tags through taggit's own widget, which bypasses
        # normalize_topic_tags, and taggit's Tag.name is case-sensitive. A
        # moderator-added "Monstera" would otherwise be permanently unreachable
        # from the "#Monstera" chip the UI renders from that very name.
        # `.distinct()` goes with it: a topic carrying BOTH "Monstera" and
        # "monstera" (two distinct Tag rows) would otherwise join twice and
        # appear duplicated in the page.
        tag = self.request.query_params.get("tag")
        if tag:
            qs = qs.filter(tags__name__iexact=" ".join(tag.split())).distinct()
        qs = _annotate_topic_unread(qs, self.request.user)
        # HIDE, not collapse — a topic is freestanding (no thread-structure
        # continuity cost from removing it), unlike a reply within a thread
        # (todo 284/M9).
        qs = _exclude_blocked_authors(qs, self.request.user)
        # Kept in sync with TopicCursorPagination.ordering — the paginator
        # re-applies its own ordering (keyset, NULLS LAST), so this is what
        # unpaginated callers see.
        return qs.order_by("-is_pinned", "-last_post_at", "-id")

    @extend_schema(
        request=TopicCreateSerializer,
        responses={
            201: dict,
            400: dict,
            401: dict,
            403: dict,
            404: dict,
            409: dict,
            422: dict,
        },
        examples=[
            OpenApiExample(
                "Create a topic",
                request_only=True,
                value={
                    "title": "How do I repot a monstera?",
                    "slug": "how-do-i-repot-a-monstera",
                    "body": [
                        {"type": "paragraph", "value": "<p>Roots are crowded.</p>"}
                    ],
                    "tags": ["monstera", "repotting"],
                },
            ),
            OpenApiExample(
                "Create a topic with an identification attached",
                request_only=True,
                value={
                    "title": "Is this a monstera or a philodendron?",
                    "slug": "is-this-a-monstera-or-a-philodendron",
                    "body": [{"type": "paragraph", "value": "<p>App wasn't sure.</p>"}],
                    "identification": {
                        "image_id": 42,
                        "provider": "plant_id",
                        "candidates": [
                            {
                                "name": "Swiss cheese plant",
                                "scientific_name": "Monstera deliciosa",
                                "confidence": 0.82,
                            },
                            {
                                "name": "Heartleaf philodendron",
                                "scientific_name": "Philodendron hederaceum",
                                "confidence": 0.11,
                            },
                        ],
                    },
                },
            ),
            OpenApiExample(
                "Idempotency-Key reused with a different body",
                response_only=True,
                status_codes=["422"],
                value={
                    "error": True,
                    "message": (
                        "Idempotency-Key was already used with a different payload."
                    ),
                    "code": "unprocessable",
                    "status_code": 422,
                },
            ),
        ],
        description=(
            "Create a topic (with its opening post) and route it through "
            "moderation. On success returns 201 with a Location header for the "
            "new topic. Supports an Idempotency-Key header: a retry with the "
            "same key replays the original response (original status code); "
            "reuse with a different payload returns 422. A taken slug is "
            "auto-suffixed (-2, -3, …) — read the final slug from the response. "
            "An optional `identification` object attaches a plant-ID snapshot to "
            "the topic; `image_id` must be an image the caller uploaded to the "
            "forum image collection. The snapshot is caller-supplied — it "
            "records what the app suggested to the author, not a verified "
            "determination — and is returned by the topic-detail endpoint only."
        ),
    )
    def post(self, request, slug):
        cache_key = idempotency_cache_key(request, "topic-create")
        payload_fp = (
            fingerprint({"slug": slug, "body": request.data}) if cache_key else None
        )
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        # The forum and the right to post in it come BEFORE the body is
        # validated (todo 730, audit 2026-11-21 L14): validating sanitises
        # the body, which fetches its link previews, and a member who may
        # not post here must not be able to make the server fetch. The
        # flags that depend on the body (poll, attach) are checked after.
        board = _get_board(slug, request)
        _enforce_forum_write(request, board, POST)
        serializer = TopicCreateSerializer(
            data=request.data, context={"request": request}
        )
        serializer.is_valid(raise_exception=True)
        validated = serializer.validated_data
        flags = [POST]
        if validated.get("poll"):
            flags.append(POLL)
        # An identification photo is an image on the thread too (its card and
        # the Recent thumbnail), so it needs `attach` like an image block.
        identification = validated.get("identification") or {}
        if _image_block_ids(validated["body"]) or identification.get("image_id"):
            flags.append(ATTACH)
        _enforce_forum_write(request, board, *flags)

        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        topic, opening = self._create_topic(request, board, validated)

        # Route through moderation OUTSIDE the creation transaction. A pluggable
        # spam backend can raise; the draft is already live=False, so never 500 —
        # leave it as a pending draft for a moderator.
        try:
            status = submit_for_moderation(opening, request.user)
        except Exception:
            logger.exception(
                "[ERROR] submit_for_moderation failed for post %s; left as draft",
                opening.pk,
            )
            status = "pending"

        result = {"id": topic.id, "slug": topic.slug, "status": status}
        # Cache the outcome — including a backend-crash "pending" — so a client
        # retry with the same key cleanly replays instead of re-creating.
        location = _created_location(request, "topic-detail", topic_id=topic.id)
        remember(
            cache_key,
            result,
            http_status.HTTP_201_CREATED,
            payload_fp,
            headers={"Location": location},
        )
        response = Response(result, status=http_status.HTTP_201_CREATED)
        response["Location"] = location
        return response

    @staticmethod
    def _create_topic(request, board, validated):
        """Create the draft topic + opening post atomically (born live=False).

        A taken slug is auto-suffixed instead of 409ing: the unique constraint
        also covers DRAFT topics, so a conflict response would leak a hidden
        draft's existence (audit L4). Each attempt runs in its own transaction
        so an IntegrityError can't poison an outer atomic block.

        CAVEAT (audit M6): the ``except IntegrityError`` now also covers the
        identification insert. If the referenced image row is deleted between
        ``validate_image_id``'s existence check and this insert, the FK
        violation is retried as if it were a slug clash and the caller
        eventually gets "could not allocate a unique slug" rather than a bad
        image reference. Accepted: the race window is tiny, each attempt rolls
        back cleanly so no orphan rows survive, and narrowing the catch costs
        more churn than the confusing-but-rare message is worth.
        """
        base_slug = validated["slug"]
        for attempt in range(MAX_SLUG_ATTEMPTS):
            if attempt == 0:
                slug_try = base_slug
            else:
                # Truncate so base+suffix fits SlugField(max_length=255) —
                # Postgres raises DataError (500) past it; SQLite won't.
                suffix = f"-{attempt + 1}"
                slug_try = f"{base_slug[: 255 - len(suffix)]}{suffix}"
            try:
                with transaction.atomic():
                    topic = Topic(
                        board=board,
                        title=validated["title"],
                        slug=slug_try,
                        author=request.user,
                        live=False,
                    )
                    topic.save()
                    # Tags are an M2M — they need the topic's PK, so they are set
                    # after save() but inside the same transaction as the topic +
                    # opening post (audit M5). Absent key = no tags.
                    if validated.get("tags"):
                        topic.tags.set(validated["tags"])
                    opening = Post(
                        topic=topic,
                        author=request.user,
                        is_opening_post=True,
                        body=ForumBodyBlock().to_python(validated["body"]),
                        live=False,
                    )
                    opening.save()
                    # The plant-ID snapshot (audit M6), inside the same
                    # transaction as the topic + opening post: a topic whose
                    # attachment failed to write would render as an ordinary
                    # question, silently losing the thing it was asked about.
                    identification = validated.get("identification")
                    if identification:
                        ForumIdentificationAttachment.objects.create(
                            topic=topic,
                            image_id=identification.get("image_id"),
                            provider=identification.get("provider", ""),
                            candidates=identification["candidates"],
                            identification_result_id=identification.get(
                                "identification_result_id", ""
                            ),
                        )
                    poll_data = validated.get("poll")
                    if poll_data:
                        poll = Poll.objects.create(
                            topic=topic,
                            question=poll_data["question"],
                            closes_at=poll_data.get("closes_at"),
                            max_choices=poll_data["max_choices"],
                        )
                        # bulk_create so a 10-option poll costs ONE insert, not
                        # ten, inside the topic-create transaction. `order` is
                        # the submitted position — the composer's list order is
                        # the author's intended display order.
                        PollOption.objects.bulk_create(
                            [
                                PollOption(poll=poll, text=text, order=index)
                                for index, text in enumerate(poll_data["options"])
                            ]
                        )
                return topic, opening
            except IntegrityError:
                continue
        raise Conflict(_("Could not allocate a unique slug for this topic."))


@extend_schema(
    responses={200: TopicDetailSerializer, 404: dict},
    parameters=[
        OpenApiParameter(
            "peek",
            OpenApiTypes.BOOL,
            OpenApiParameter.QUERY,
            required=False,
            description=(
                "Read without the side effects of a visit: no view_count "
                "increment, no topic-read record. For clients polling "
                "post_count for new replies."
            ),
        )
    ],
    description=(
        "Retrieve a topic's detail. Returns 404 for a non-live topic or a "
        "topic on a hidden/non-live board (no existence leak). `?peek=1` "
        "skips the view-count and read-marking side effects (polling)."
    ),
)
class TopicDetailView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, generics.RetrieveAPIView
):
    serializer_class = TopicDetailSerializer
    filter_backends: list[type] = []  # host filter-backend opt-out — see BoardListView
    lookup_url_kwarg = "topic_id"

    def get_queryset(self):
        if getattr(self, "swagger_fake_view", False):
            return Topic.objects.none()
        qs = (
            Topic.objects.filter(live=True, board__in=_visible_boards(request=self.request))  # type: ignore[misc]  # taggit `tags` is untyped to the plugin
            .select_related(
                "board",
                "author__wagtail_forum_profile__avatar",
                "last_post_author__wagtail_forum_profile__avatar",
                # Reverse OneToOne + its photo, so a topic WITH an identification
                # card costs no extra query for the row itself (audit M6). The
                # rendition lookup behind serialize_image_for_api is separate and
                # only happens when a photo is actually attached.
                "identification__image",
                # Reverse OneToOne, so a topic with NO poll costs no extra
                # query to discover that (audit M8). Its options are fetched
                # lazily inside get_poll only when a poll exists — a
                # prefetch_related here would run for every request, poll or
                # not, and move the pins below.
                "poll",
            )
            .prefetch_related("tags")  # TopicDetailSerializer.get_tags (audit M5)
        )
        # ANNOTATE only, not HIDE (todo 284/M9): ThreadDetailPage fetches the
        # topic and its posts together, so 404ing here would fail the whole
        # page for anyone revisiting a thread whose OP they blocked (via
        # bookmark, permalink, or their own reply). The client decides what
        # to render from is_blocked, same as the posts within the thread.
        return _annotate_author_blocked(qs, self.request.user)

    def retrieve(self, request, *args, **kwargs):
        response = super().retrieve(request, *args, **kwargs)
        # `?peek=1`: a poll for new replies (the web thread page re-reads
        # reply_count every 30 s while visible, todo 346) must not carry the
        # side effects of a real visit — no view_count increment and no
        # topic-read record, because the reader has NOT seen the new replies
        # until they choose to load them. Same payload, same cache headers.
        # The presence touch (TouchLastSeenMixin.initial) still applies: the
        # client only polls a VISIBLE tab, and that is presence.
        peek = request.query_params.get("peek", "").strip().lower()
        if peek in ("1", "true", "yes"):
            return response
        # Increment view_count after a successful 200, deduplicated per viewer.
        #
        # on_commit timing — accepted as-is, decided 2026-07-29 (todo 271 #2).
        # Read the `on_commit` calls in this method as ordering/fail-safe
        # constructs, NOT as "this write is deferred past the request." This
        # project runs ATOMIC_REQUESTS=False and nothing wraps retrieve() in an
        # explicit atomic(), so `connection.in_atomic_block` is False here and
        # Django's autocommit branch (db/backends/base/base.py::on_commit,
        # verified against Django 6.0.7) executes the callback IMMEDIATELY,
        # inline, inside this same request. Both callbacks below are therefore
        # a real, uncounted cost on every qualifying topic-detail GET in
        # production.
        #
        # Note the asymmetry that hides this: under @pytest.mark.django_db the
        # test body IS inside an atomic block, so on_commit takes the deferring
        # branch and the callback is rolled back without ever running. That is why
        # test_topic_detail.py's read-recording tests need the
        # django_capture_on_commit_callbacks fixture at all — and why its
        # test_view_count_does_not_add_queries_to_response can legitimately pin
        # 4 queries. That pin is honest about the test and says nothing about
        # production; do not read it as evidence these callbacks are free.
        #
        # Accepted rather than wrapped in atomic() or moved to Celery: an
        # atomic() wrap buys deferral-to-commit and isolation hygiene, not a
        # smaller production query count (the work still happens in-request);
        # and the writes are two cheap dedup-gated UPDATEs on a read path with
        # no user-facing symptom.
        # `robust=True` on _mark_read is still load-bearing on this path —
        # the autocommit branch honors it (same source), so a failure logs
        # instead of turning an already-successful 200 into a 500. Revisit
        # trigger: topic-detail p99 regressing, or a third callback landing
        # here. Do not re-litigate per-slice.
        #
        # The cache key is scoped per (topic, viewer) — authenticated users key on
        # their pk; anonymous requests key on the client IP so a single browser
        # session doesn't multi-count (the host's VIEW_COUNT_CLIENT_RESOLVER
        # resolver when set, else REMOTE_ADDR: todo 730, audit L15). The TTL is host-configurable via
        # WAGTAILFORUM_VIEW_COUNT_DEDUP_SECONDS (default 15 min).
        from ..conf import get_setting

        topic_id = self.kwargs[self.lookup_url_kwarg]
        viewer = (
            request.user.pk
            if request.user.is_authenticated
            else _anonymous_viewer_key(request)
        )
        dedup_key = f"forum:vc:{topic_id}:{viewer}"
        ttl = get_setting("VIEW_COUNT_DEDUP_SECONDS")
        if cache.add(dedup_key, True, ttl):

            def _increment():
                Topic.objects.filter(pk=topic_id).update(view_count=F("view_count") + 1)

            transaction.on_commit(_increment)

        # Record the read (todo 253 slice 5, H10). Deduplicated per (topic,
        # viewer, last_post_at) rather than a plain TTL like view_count above:
        # folding last_post_at into the key (free from the response already
        # built above, no extra query) means a new reply naturally rotates
        # the key instead of a same-TTL-window dedup silently swallowing it.
        # Its own setting (TOPIC_READ_DEDUP_SECONDS) — gates a distinct
        # concern from view_count's throttle above, even though the two
        # currently default to the same value.
        if request.user.is_authenticated:
            user = request.user
            read_dedup_key = (
                f"forum:tr:{topic_id}:{user.pk}:{response.data.get('last_post_at')}"
            )
            read_ttl = get_setting("TOPIC_READ_DEDUP_SECONDS")
            if cache.add(read_dedup_key, True, read_ttl):

                def _mark_read():
                    # Ensures the watermark-bearing profile row exists. Since
                    # todo 285 that row's read_watermark_at is seeded from the
                    # user's date_joined rather than "now", so this genuine
                    # read marks exactly THIS topic read (via TopicRead below)
                    # and leaves the rest of the user's backlog unread. Before
                    # 285 a first read collapsed the backlog forest-wide, which
                    # is the bug 285 fixed — see models/profiles.py. Pinned by
                    # test_first_read_leaves_a_sleepers_other_topics_unread.
                    ForumProfile.for_user(user)
                    TopicRead.mark_read(user, topic_id)

                # robust=True: an exception here must not turn an
                # already-successful 200 into a 500 (Angle E).
                transaction.on_commit(_mark_read, robust=True)
        return response


def _post_page_context(objects, request, base_context):
    """``PostSerializer`` context for a page of posts: the batched maps that
    keep image, embed, quote and reaction serialization flat (no per-post
    query). Shared by the post list and the single-post read, so one post
    serializes exactly as it does in the list."""
    # Per-page batched map of the CURRENT user's reactions (M23) so the
    # serializer's `reacted` field costs zero per-post queries — one query
    # for the whole page, like build_forum_image_map. Authed-only: an
    # anonymous list issues no reaction query, so its pin stays 3.
    reacted_map: dict[int, list[str]] | None = None
    if request.user.is_authenticated:
        reacted_map = {}
        for post_id, rtype in Reaction.objects.filter(
            post__in=objects, user=request.user
        ).values_list("post_id", "reaction_type"):
            reacted_map.setdefault(post_id, []).append(rtype)
    return {
        **base_context,
        "forum_image_map": build_forum_image_map(objects),
        "forum_embed_map": build_forum_embed_map(objects),
        "forum_quote_map": build_forum_quote_map(
            objects, request.user, request=request
        ),
        "forum_reacted_map": reacted_map,
    }


@extend_schema(
    responses={200: PostSerializer(many=True), 404: dict},
    description=(
        "List a topic's live posts, oldest first (cursor-paginated). Returns "
        "404 if the topic is non-live or on a hidden/non-live board."
    ),
)
class PostListView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, generics.ListAPIView
):
    serializer_class = PostSerializer
    pagination_class = PostCursorPagination
    filter_backends: list[type] = []  # host filter-backend opt-out — see BoardListView
    # GET (list) is public; only the merged POST (reply) needs auth — exactly
    # IsAuthenticatedOrReadOnly (also the project default), declared explicitly.
    permission_classes = [IsAuthenticatedOrReadOnly]

    def get_queryset(self):
        if getattr(self, "swagger_fake_view", False):
            return Post.objects.none()
        topic = get_object_or_404(
            visible_topics(request=self.request), id=self.kwargs["topic_id"]
        )
        # select_related("topic") so PostSerializer.can_edit/can_delete
        # (Post.edit_block reads obj.topic) adds no per-post query — flat, no N+1
        # for authenticated listers (todo 252).
        qs = topic.posts.filter(live=True).select_related(
            "author__wagtail_forum_profile__avatar", "topic"
        )
        # COLLAPSE, not HIDE (todo 284/M9): removing a reply mid-thread would
        # break numbering/reply-count continuity. The row stays; the client
        # (PostCard) renders the "blocked — show anyway" affordance over the
        # real, un-redacted payload from is_blocked.
        return _annotate_author_blocked(qs, self.request.user)

    def list(self, request, *args, **kwargs):
        # Build the page's image map ONCE (one batched query) and feed it to the
        # serializer via context, so image-block rendition serialization never
        # fans out into a per-image lookup (the post-list query count is pinned).
        queryset = self.filter_queryset(self.get_queryset())
        page = self.paginate_queryset(queryset)
        objects = page if page is not None else queryset
        context = _post_page_context(objects, request, self.get_serializer_context())
        serializer = self.get_serializer(objects, many=True, context=context)
        if page is not None:
            return self.get_paginated_response(serializer.data)
        return Response(serializer.data)

    @extend_schema(
        request=ReplyCreateSerializer,
        responses={
            201: dict,
            400: dict,
            401: dict,
            403: dict,
            404: dict,
            409: dict,
            422: dict,
        },
        description=(
            "Reply to a topic; the reply routes through moderation. On success "
            "returns 201 with a Location header for the new post. Supports an "
            "Idempotency-Key header (a mobile retry must not create a duplicate "
            "reply); reuse with a different payload returns 422."
        ),
    )
    def post(self, request, topic_id):
        cache_key = idempotency_cache_key(request, "reply-create")
        payload_fp = (
            fingerprint({"topic": topic_id, "body": request.data})
            if cache_key
            else None
        )
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        # SECURITY: hide non-live topics and topics on hidden boards entirely
        # (404) BEFORE the closed/locked check — a 403/409 on a draft would
        # leak its existence, and a reply must never go live on a hidden
        # thread. Board liveness/privacy counts too (audit M6/M7).
        topic = get_object_or_404(
            Topic.objects.filter(
                live=True, board__in=_visible_boards(request=request)
            ).select_related("board"),
            id=topic_id,
        )
        if topic.is_closed or topic.locked:
            raise Conflict(_("Topic is closed to replies."))
        # Before the body is validated, as in topic create (todo 730, audit
        # L14): no link-preview fetch for a member who may not reply here.
        # `attach` depends on the body and is checked after.
        _enforce_forum_write(request, topic.board, REPLY)
        serializer = ReplyCreateSerializer(
            data=request.data, context={"request": request}
        )
        serializer.is_valid(raise_exception=True)
        flags = [REPLY]
        if _image_block_ids(serializer.validated_data["body"]):
            flags.append(ATTACH)
        _enforce_forum_write(request, topic.board, *flags)

        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        post = Post(
            topic=topic,
            author=request.user,
            is_opening_post=False,
            body=ForumBodyBlock().to_python(serializer.validated_data["body"]),
            live=False,  # born as a draft; published by moderation
        )
        post.save()

        # A pluggable spam backend can raise; the reply is already live=False, so
        # never 500 — leave it pending for a moderator.
        try:
            moderation_status = submit_for_moderation(post, request.user)
        except Exception:
            logger.exception(
                "[ERROR] submit_for_moderation failed for reply %s; left as draft",
                post.pk,
            )
            moderation_status = "pending"

        result = {"id": post.id, "status": moderation_status}
        location = _created_location(request, "post-detail", post_id=post.id)
        remember(
            cache_key,
            result,
            http_status.HTTP_201_CREATED,
            payload_fp,
            headers={"Location": location},
        )
        response = Response(result, status=http_status.HTTP_201_CREATED)
        response["Location"] = location
        return response


class PostWriteView(UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView):
    """Read (GET), edit (PATCH) or soft-delete (DELETE) a single post.

    GET is any signed-in reader; PATCH and DELETE are the author or a
    moderator."""

    permission_classes = [IsAuthenticated]

    @extend_schema(
        operation_id="forum_posts_retrieve",
        responses={200: PostSerializer, 401: dict, 404: dict},
        description=(
            "One post, exactly as it appears in its topic's post list, with "
            "the same visibility (404 for a post that is not live, or whose "
            "topic or board is hidden) and the same per-viewer fields. For "
            "live clients refetching a post after a socket event. Signed-in "
            "only; always `private, no-store`."
        ),
    )
    def get(self, request, post_id):
        queryset = _annotate_author_blocked(
            Post.objects.filter(
                live=True, topic__in=visible_topics(request=request)
            ).select_related("author__wagtail_forum_profile__avatar", "topic"),
            request.user,
        )
        post = get_object_or_404(queryset, id=post_id)
        context = _post_page_context([post], request, {"request": request})
        return Response(PostSerializer(post, context=context).data)

    def _get_editable(self, request, post_id):
        # Existence gate only (single-query _get_visible_post; no existence leak,
        # audit M6/M7). The write POLICY (owner-or-mod, per-post lock, frozen
        # topic, opening-post) lives in Post.edit_block/delete_block, single-
        # sourced with PostSerializer's can_edit/can_delete (todo 252);
        # patch()/delete() enforce it via _enforce_writable.
        return _get_visible_post(post_id, request)

    def _get_patchable(self, request, post_id):
        """``_get_editable``, plus the caller's own pending opening post (todo
        579, owner decision 2026-10-11): a never-published opening post under
        its never-published topic, on a visible board. Its edit is screened
        and never published (``workflow.screens_without_publishing``), so the
        author can fix what the spam check held while the moderator's
        approval of the topic stays the gate. Only its author reaches it:
        anyone else still gets the same 404 as for any hidden post, so the
        draft's existence never leaks. DELETE keeps ``_get_editable``.

        The visible lookup runs first, so an edit of a live post costs no
        extra query."""
        try:
            return self._get_editable(request, post_id)
        except Http404:
            pass
        pending = (
            Post.objects.filter(
                id=post_id,
                author_id=request.user.pk,
                is_opening_post=True,
                live=False,
                first_published_at__isnull=True,
                topic__live=False,
                topic__first_published_at__isnull=True,
                topic__board__in=_visible_boards(request=request),
            )
            .select_related("topic__board", "author__wagtail_forum_profile__avatar")
            .first()
        )
        if pending is None:
            raise Http404
        return pending

    @staticmethod
    def _enforce_writable(block):
        """Map a ``Post.edit_block``/``delete_block`` result to an HTTP rejection.

        ``None`` means allowed. ``(BLOCK_FORBIDDEN, None)`` → 403 (not owner/mod,
        no existence leak beyond the 404 gate); every other code carries a message
        and is a 409 state conflict (locked post / frozen topic / opening post).
        """
        if block is None:
            return
        code, message = block
        if code == BLOCK_FORBIDDEN:
            raise PermissionDenied()
        raise Conflict(message)

    @extend_schema(
        request=PostEditSerializer,
        responses={
            200: PostSerializer,
            400: dict,
            401: dict,
            403: dict,
            404: dict,
            409: dict,
            422: dict,
        },
        description=(
            "Edit a post (author or moderator). Re-screened by author trust: a "
            "trusted edit publishes immediately; an untrusted edit awaits "
            "moderation while the last-approved body keeps serving. Response is "
            "the post plus moderation_status (published|pending). When "
            "moderation_status is 'pending', the response body reflects the "
            "SUBMITTED revision (what you sent) — reads (GET) keep returning "
            "the last-approved live body until the edit clears moderation. "
            "The author may also edit their own topic's opening post while the "
            "topic awaits moderation: that edit is screened and always "
            "'pending', and a moderator's approval of the topic publishes it. "
            "409 if the topic is closed/locked. Supports an Idempotency-Key "
            "header: a retry with the same key replays the original response "
            "instead of writing a second revision / re-firing moderation and "
            "its push (409 if a same-key twin is mid-flight, 422 on payload "
            "reuse with a different body)."
        ),
    )
    def patch(self, request, post_id):
        # Idempotency (M35): a mobile retry of an edit must not re-run
        # submit_edit_for_moderation — that writes a second revision, re-emits
        # moderation_decided, and fires a DUPLICATE FCM push (no dedup downstream).
        cache_key = idempotency_cache_key(request, "post-edit")
        payload_fp = (
            fingerprint({"post": post_id, "body": request.data}) if cache_key else None
        )
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        post = self._get_patchable(request, post_id)
        self._enforce_writable(post.edit_block(request.user))
        kept = set(_image_block_ids(post.body.raw_data))
        serializer = PostEditSerializer(
            data=request.data,
            context={
                "request": request,
                "existing_author_id": post.author_id,
                # Quotes the stored body already carries stay editable even
                # if their target has since changed or gone away (django
                # review, 342; audit 2026-11-24 F3).
                "existing_quotes": stored_quotes(post.body.raw_data),
                # A link card the author keeps is reused as stored — no
                # refetch, and no change because the page changed (428).
                "existing_link_previews": link_preview_snapshots(post.body.raw_data),
                # Embeds and images the post already holds survive the host
                # switching embeds off and another member's upload (audit
                # F9, F209); new ones are checked in full.
                "existing_embed_urls": stored_embed_urls(post.body.raw_data),
                "existing_image_ids": kept,
            },
        )
        serializer.is_valid(raise_exception=True)
        # Todo 677: an edit may keep the images the post already shows, but a
        # new one needs `attach` on the forum, as on create.
        added = set(_image_block_ids(serializer.validated_data["body"])) - kept
        if added and not user_can(request.user, post.topic.board, ATTACH):
            raise ForumAttachDenied()
        post.body = ForumBodyBlock().to_python(serializer.validated_data["body"])
        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        # submit_edit_for_moderation owns the persistence contract: a pre-revision
        # failure propagates (never a fake 'pending'); a moderation-step failure is
        # caught there and reported truthfully as pending. Do NOT re-wrap it in a
        # blanket `except -> pending`, which would re-introduce the lie (finding #3).
        # acting_as_moderator only affects an account-deleted (author=None) post.
        # A hard delete (topic CASCADE from the admin) racing this edit makes the
        # helper's lock re-fetch raise DoesNotExist — map it to 404, not a 500.
        try:
            moderation_status = submit_edit_for_moderation(
                post,
                request.user,
                acting_as_moderator=request.user.has_perm("wagtail_forum.change_post"),
            )
        except Post.DoesNotExist as exc:
            raise NotFound() from exc
        # submit_edit_for_moderation already refresh_from_db()'d `post` (the same
        # instance), so it is current here — no extra round-trip needed.
        serialize_source = post
        if moderation_status == "pending":
            # The live row keeps serving the last-approved body while the edit
            # awaits moderation — but echoing that stale body back to the editor
            # renders their edit "reverting" with nothing in the response shape
            # signalling it (audit 2026-07-11 H23, execution-proven). Serialize
            # the SUBMITTED revision instead: the response reflects what the
            # client sent, moderation_status carries the pending state, and GET
            # keeps returning the live body.
            serialize_source = post.latest_revision.as_object()
        if not _should_filter_blocks(request.user):
            # Same constant-False contract as _annotate_author_blocked, which
            # GET and the post list go through: without it the serializer's
            # per-object fallback reads a moderator's OWN blocks and mutes, and
            # the edit echo collapses a post every read shows (audit F1).
            # Anyone else can only edit their own post, never self-blocked.
            serialize_source.author_is_blocked = False
            serialize_source.author_is_muted = False
        data = PostSerializer(
            serialize_source,
            context={
                "request": request,
                "forum_image_map": build_forum_image_map([serialize_source]),
                "forum_embed_map": build_forum_embed_map([serialize_source]),
                "forum_quote_map": build_forum_quote_map(
                    [serialize_source], request.user, request=request
                ),
            },
        ).data
        data["moderation_status"] = moderation_status
        # Cache the outcome so a mobile retry with the same key replays this 200
        # instead of re-running the edit — which would write a second revision,
        # re-fire moderation_decided, and send a duplicate push (M35).
        remember(cache_key, data, http_status.HTTP_200_OK, payload_fp)
        return Response(data)

    @extend_schema(
        responses={204: None, 403: dict, 404: dict, 409: dict},
        description=(
            "Soft-delete a post (author or moderator) by unpublishing it; the "
            "topic's reply_count recounts via the unpublish signal. 409 if the "
            "topic is closed/locked. Opening posts cannot be deleted via the "
            "API (409)."
        ),
    )
    def delete(self, request, post_id):
        post = self._get_editable(request, post_id)
        # Policy is single-sourced in Post.delete_block: frozen-topic 409 (no
        # moderator bypass — DELIBERATELY mirrors PATCH's frozen guard, so a topic
        # must be reopened before editing OR deleting in it; finding #5) plus the
        # opening-post 409 (no topic-delete endpoint exists, finding #7).
        # (The count stays correct either way — unpublish()'s recount signal is
        # topic-state-independent — so this guard is a consistency choice, not a
        # data-integrity one.) PostSerializer.can_delete reads the same predicate.
        self._enforce_writable(post.delete_block(request.user))
        # Serialize against a racing PATCH: lock the row and re-read liveness under
        # the lock so a concurrent trusted edit's publish() cannot resurrect this
        # post after we take it down (finding #13, mirrors submit_edit_for_moderation).
        with transaction.atomic():
            try:
                locked = Post.objects.select_for_update().get(pk=post.pk)
            except Post.DoesNotExist as exc:
                raise NotFound() from exc  # hard-deleted (topic CASCADE) between fetch and lock
            if not locked.live:
                raise NotFound()  # already taken down by a concurrent delete
            # UnpublishAction fires Wagtail's `unpublished` signal -> the forum's
            # counter receivers recount reply_count/last_post_at/board/profile. Do
            # NOT recount by hand (that double-processes). The acting user is
            # passed for audit-log attribution (snippet History) with
            # skip_permission_checks=True — the view's own guards are the
            # authority, and the DraftStateMixin.unpublish() convenience cannot
            # skip the editor permission check (audit 2026-07-11 M15). It SAVES
            # the row, so act on `locked` (the fresh under-lock instance), never
            # the pre-lock `post` read whose fields may be stale.
            UnpublishAction(locked, user=request.user).execute(
                skip_permission_checks=True
            )
        return Response(status=http_status.HTTP_204_NO_CONTENT)


def _is_forum_moderator(user):
    """The single moderator predicate for the revision endpoints.

    Mirrors the check the edit/redact path already uses
    (``PostWriteView.patch``'s ``acting_as_moderator``) rather than inventing a
    second notion of "moderator" that could drift from it.
    """
    return user.has_perm("wagtail_forum.change_post")


def _revision_privacy_block(post, user):
    """``None`` if *user* may read *post*'s revision history, else a reason.

    **The privacy decision (todo 282).** A revision is a verbatim snapshot of a
    body that may since have been redacted — a moderator editing out doxxing,
    a phone number, or abuse leaves that content sitting in the previous
    revision. Serving history unconditionally would hand every redacted string
    straight back through a new endpoint and silently undo the moderation.

    So: **moderators always; the author only while no one else has edited the
    post.** A revision written by someone other than the author IS the signal
    that something needed removing, and the thing removed is in the revisions
    before it — so the whole list goes moderator-only from that point. An
    ordinary self-edited post (the overwhelming majority) is unaffected, which
    is the case this feature exists for.

    Conservative on both edges: a revision with a NULL user counts as
    third-party (unattributable), and on an account-deleted post
    (``author_id is None``) *any* revision does — only a moderator can have
    written one.
    """
    if _is_forum_moderator(user):
        return None
    # The `author_id is None` arm is belt-and-braces — an authenticated user's
    # pk is never None, so the second comparison already covers it — but the
    # account-deleted case is the one where "author" has no meaning at all, and
    # a security gate is the wrong place to rely on that inference.
    if post.author_id is None or user.pk != post.author_id:
        return BLOCK_FORBIDDEN
    # `exclude(user_id=X)` keeps NULL-user rows (Django compiles the NULL-safe
    # form), which is what we want — an unattributable revision is third-party.
    if post.revisions.exclude(user_id=post.author_id).exists():
        return BLOCK_FORBIDDEN
    return None


def _readable_post_revisions(request, post_id):
    """Fetch the post + its revisions queryset, or raise 403/404.

    Shared by the list and detail views so the visibility gate, the privacy
    gate and the ``select_related`` chain cannot drift between them.
    """
    post = _get_visible_post(post_id, request)
    if _revision_privacy_block(post, request.user) is not None:
        raise PermissionDenied()
    revisions = post.revisions.select_related(
        # Same chain as the post list's author join (H7): the avatar is the raw
        # file URL, not a rendition, so this stays one query for the whole page.
        "user__wagtail_forum_profile__avatar"
    ).order_by("-created_at", "-id")
    return post, revisions


REVISION_SCHEMA: dict[str, Any] = {
    "type": "object",
    "properties": {
        "id": {"type": "integer"},
        "created_at": {"type": "string", "format": "date-time"},
        "user": AUTHOR_SCHEMA,
    },
}
REVISION_DETAIL_SCHEMA = {
    "type": "object",
    "properties": {
        **REVISION_SCHEMA["properties"],
        "body": FORUM_BODY_SCHEMA,
    },
}


@extend_schema(
    responses={
        200: {"type": "array", "items": REVISION_SCHEMA},
        401: dict,
        403: dict,
        404: dict,
    },
    description=(
        "List a post's edit history (newest first). Author or moderator only. "
        "A post edited by anyone other than its author becomes moderator-only, "
        "because earlier revisions still hold whatever the edit removed."
    ),
)
class PostRevisionListView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView
):
    """``GET /posts/{id}/revisions/`` — the list behind the "Edited" stamp.

    Read-only. Every edit already writes a `wagtailcore.Revision`
    (``RevisionMixin`` on ``Post``); this exposes what was already being stored.

    **Unpaginated, deliberately** — unlike ``TopicListView``/``PostListView``.
    A revision list is bounded by how many times one post has been edited,
    which is small in practice and not attacker-controlled beyond the author's
    own edit rate (already throttled on the write side). Paginating would add
    a second cursor shape to the API for no measured problem. Revisit if a
    real post ever accumulates enough revisions to matter.
    """

    permission_classes = [IsAuthenticated]

    # The detail view shares this path prefix; without its own id the list
    # gets a numbered one (todo 581).
    @extend_schema(operation_id="forum_posts_revisions_list")
    def get(self, request, post_id):
        _post, revisions = _readable_post_revisions(request, post_id)
        return Response(
            [
                {
                    "id": revision.id,
                    "created_at": revision.created_at,
                    "user": serialize_forum_author(revision.user, request),
                }
                for revision in revisions
            ]
        )


@extend_schema(
    responses={200: REVISION_DETAIL_SCHEMA, 401: dict, 403: dict, 404: dict},
    description=(
        "One revision's body, in the same shape as the live post body so a "
        "client can diff the two directly."
    ),
)
class PostRevisionDetailView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView
):
    """``GET /posts/{id}/revisions/{revision_id}/`` — one revision's body.

    The body goes through ``serialize_forum_body`` with a real image map, so it
    is byte-identical in shape to ``PostSerializer``'s ``body`` and the client
    can diff the two without a second renderer. Diffing is client-side by
    design — a server-side diff library is not worth it for a p3.
    """

    permission_classes = [IsAuthenticated]

    def get(self, request, post_id, revision_id):
        _post, revisions = _readable_post_revisions(request, post_id)
        revision = get_object_or_404(revisions, id=revision_id)
        # as_object() deserializes the stored JSON into a Post instance — never
        # hand-parse the revision JSON, or the body shape drifts from the live
        # one the moment a block type changes.
        snapshot = revision.as_object()
        return Response(
            {
                "id": revision.id,
                "created_at": revision.created_at,
                "user": serialize_forum_author(revision.user, request),
                "body": serialize_forum_body(
                    snapshot.body,
                    image_map=build_forum_image_map([snapshot]),
                    request=request,
                    embed_map=build_forum_embed_map([snapshot]),
                    quote_map=build_forum_quote_map(
                        [snapshot], request.user, request=request
                    ),
                ),
            }
        )


def _alt_text(request) -> str:
    """Author-supplied alt text off a multipart upload (M7), bounded and safe.

    Deliberately `isinstance(str)` rather than a bare `.get("alt")`:
    ``request.data`` MERGES POST and FILES under MultiPartParser, so a client
    sending `alt` as a file part yields an ``UploadedFile`` and `.strip()` on it
    raises ``AttributeError`` — a 500 on a malformed request. Anything that is
    not a plain string is treated as no alt at all.
    """
    value = request.data.get("alt")
    if not isinstance(value, str):
        return ""
    # The body's normalisation (todo 554): a NUL here reached the
    # Image.description text column, which Postgres refuses (a 500).
    return normalise_alt_text(value)


class PostImageUploadView(UnversionedForumAPIMixin, APIView):
    """Upload an inline post image (4-layer validated) into the forum collection.

    Topic-independent (Spec 2 PR-3): a new-thread composer has no topic id yet,
    and an image is scoped by collection, not topic. The body references the
    returned id via an `image` block (membership-checked in api/sanitize.py).
    """

    permission_classes = [IsAuthenticated]
    parser_classes = [MultiPartParser, FormParser]

    @extend_schema(
        request={
            "multipart/form-data": {
                "type": "object",
                "properties": {
                    "image": {"type": "string", "format": "binary"},
                    "forum_id": {
                        "type": "integer",
                        "description": (
                            "Optional (todo 677): the forum the image is for. "
                            "When sent, the caller needs `attach` there (403 "
                            "forum_attach_denied; 404 for a forum they cannot "
                            "see). When absent the upload is accepted, and an "
                            "image block in a post body is still checked "
                            "against the forum it is posted to."
                        ),
                    },
                    "alt": {
                        "type": "string",
                        "maxLength": 255,
                        "description": (
                            "Author-supplied alt text (M7). Optional — omit or "
                            "send empty for a decorative image. Truncated to "
                            "255 chars. Plain text by contract; never markup."
                        ),
                    },
                },
            }
        },
        responses={
            201: dict,
            400: dict,
            401: dict,
            403: dict,
            404: dict,
            409: dict,
            422: dict,
        },
        description=(
            "Upload an inline post image (4-layer validated: extension, MIME, "
            "size, PIL decode) into the forum image collection. Returns "
            "{id, url, alt, decorative, width, height} with a Location header; "
            "reference the "
            "returned id from an `image` body block. Requires authentication. "
            "An optional `alt` part carries author-supplied alt text (M7); it is "
            "stored on the image and echoed back as `alt`. "
            "Supports an Idempotency-Key header: a retry with the same key "
            "replays the original response instead of storing a duplicate image "
            "row + file (409 if a same-key twin is mid-flight, 422 on key reuse "
            "with a different image)."
        ),
    )
    def post(self, request):
        image_file = request.FILES.get("image")
        if image_file is None:
            raise ValidationError(_("No image file provided."))
        self._enforce_forum_attach(request)
        validate_image_upload(image_file)
        # Idempotency (M36): the multipart upload is the most retry-prone shape
        # (mobile composer on a flaky network). request.data holds the
        # UploadedFile, not JSON, so fingerprint on a CONTENT hash — name+size
        # alone could collide. seek(0) before hashing (validate may have consumed
        # the stream) AND after (so .create() still stores the full file).
        #
        # `alt` is deliberately NOT in the fingerprint (M7). Including it would
        # 422 a legitimate same-key retry that happens to carry corrected alt
        # text, since key reuse with a mismatched fingerprint is a 422. The
        # consequence, accepted: remember() caches the SERIALIZED RESPONSE, so a
        # replay returns the original alt and a new one sent on the retry is
        # silently dropped. Re-authoring alt means a fresh upload (no key), which
        # is also the only way to change it — there is no alt PATCH endpoint.
        cache_key = idempotency_cache_key(request, "image-upload")
        payload_fp = None
        if cache_key:
            image_file.seek(0)
            content_hash = hashlib.sha256(image_file.read()).hexdigest()
            image_file.seek(0)
            payload_fp = fingerprint({"name": image_file.name, "sha256": content_hash})
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        # After the fingerprint, which is of the bytes the client sent.
        image_file = normalize_image_upload(image_file)
        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        image = get_image_model().objects.create(
            title=(image_file.name or "forum-image")[:255],
            # Author-supplied alt (M7), stored on Wagtail's own alt-text field.
            # Truncated rather than 400'd, matching the title idiom above: a
            # too-long alt is a UI slip, not a malformed request, and the
            # column is CharField(max_length=255) so an unbounded value would
            # raise DataError. Empty is legitimate — a decorative image should
            # carry alt="", which beats a filename for a screen reader.
            description=_alt_text(request),
            file=image_file,
            collection=get_forum_image_collection(),
            uploaded_by_user=request.user,
        )
        data = serialize_image_for_api(image, request)
        remember(
            cache_key,
            data,
            http_status.HTTP_201_CREATED,
            payload_fp,
            headers={"Location": data["url"]},
        )
        response = Response(data, status=http_status.HTTP_201_CREATED)
        response["Location"] = data["url"]  # created image's absolute URL (L19)
        return response

    @staticmethod
    def _enforce_forum_attach(request):
        """The optional ``forum_id`` part (todo 677, owner decision
        2026-11-01): checked against ``attach`` when sent. Absent, the upload
        is accepted as before (the Identify upload and shipped app builds send
        none); the body's image-block check still holds at post time."""
        raw = request.data.get("forum_id")
        if raw is None or raw == "":
            return
        if not isinstance(raw, (str, int)) or isinstance(raw, bool):
            raise ValidationError({"forum_id": [_("A forum id is a whole number.")]})
        try:
            forum_id = int(raw)
        except ValueError:
            raise ValidationError(
                {"forum_id": [_("A forum id is a whole number.")]}
            ) from None
        board = _visible_boards(request=request).filter(pk=forum_id).first()
        if board is None:
            raise NotFound()
        # `attach` only, not the closed rule: an upload posts nothing, and an
        # edit in a closed forum may still add an image (the PATCH check).
        if not user_can(request.user, board, ATTACH):
            raise _FLAG_DENIED[ATTACH]()


class ReactionToggleView(UnversionedForumAPIMixin, APIView):
    permission_classes = [IsAuthenticated]

    @extend_schema(
        request=ReactionSerializer,
        responses={200: dict, 400: dict, 401: dict, 404: dict, 409: dict, 422: dict},
        description=(
            "Toggle a reaction. The response's `reacted` is a BOOLEAN — the "
            "resulting state of THIS reaction type for this user (distinct from "
            "a post payload's `reacted`, which is the string[] of all the user's "
            "active types on that post). With an Idempotency-Key header a retry "
            "replays the original result instead of toggling back."
        ),
    )
    def post(self, request, post_id):
        cache_key = idempotency_cache_key(request, "reaction-toggle")
        payload_fp = (
            fingerprint({"post": post_id, "body": request.data}) if cache_key else None
        )
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        post = _get_visible_post(
            post_id, request
        )  # 404s hidden posts/topics/boards (M6/M7)
        serializer = ReactionSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        rtype = serializer.validated_data["type"]
        existing = Reaction.objects.filter(
            post=post, user=request.user, reaction_type=rtype
        ).first()
        if existing:
            existing.delete()
            reacted = False
        else:
            # A concurrent double-tap can race two INSERTs past the SELECT; the
            # unique constraint (post, user, reaction_type) protects integrity —
            # treat the loser as "already reacted" instead of surfacing a 500.
            try:
                with transaction.atomic():
                    Reaction.objects.create(
                        post=post, user=request.user, reaction_type=rtype
                    )
            except IntegrityError:
                pass
            reacted = True
        counts = Reaction.recount(post)
        result = {"reaction_counts": counts, "reacted": reacted}
        remember(cache_key, result, http_status.HTTP_200_OK, payload_fp)
        return Response(result, status=http_status.HTTP_200_OK)


class PostReportView(UnversionedForumAPIMixin, APIView):
    permission_classes = [IsAuthenticated]

    @extend_schema(
        request=ReportSerializer,
        responses={200: dict, 400: dict, 401: dict, 404: dict, 409: dict, 422: dict},
        description=(
            "Report a post for moderator review. Idempotent per (post, "
            "reporter): reporting the same post again is a no-op, not an "
            "error. Never echoes a flag/report count — that would signal "
            "proximity to the auto-hide threshold (audit L12)."
        ),
    )
    def post(self, request, post_id):
        cache_key = idempotency_cache_key(request, "post-report")
        payload_fp = (
            fingerprint({"post": post_id, "body": request.data}) if cache_key else None
        )
        replayed = _replay_or_none(cache_key, payload_fp)
        if replayed is not None:
            return replayed

        post = _get_visible_post(
            post_id, request
        )  # 404s hidden posts/topics/boards (M6/M7)
        # Single-sourced on the model (can_be_reported_by) so this guard and the
        # serializer's can_report affordance cannot diverge — same discipline as
        # PostWriteView's edit_block/delete_block (todo 252).
        if not post.can_be_reported_by(request.user):
            raise ValidationError({"detail": _("You cannot report your own post.")})
        serializer = ReportSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        reserve(cache_key)  # 409 if a same-key twin is mid-flight (atomic add)
        try:
            # A hard delete (topic CASCADE from the admin) racing this report
            # makes Report.file's lock re-fetch raise DoesNotExist — map it to
            # 404, not a 500 (mirrors PostWriteView.patch's identical guard).
            Report.file(post, request.user, **serializer.validated_data)
        except Post.DoesNotExist as exc:
            raise NotFound() from exc
        result = {"reported": True}
        remember(cache_key, result, http_status.HTTP_200_OK, payload_fp)
        return Response(result, status=http_status.HTTP_200_OK)


@extend_schema_view(
    get=extend_schema(
        responses={200: MeProfileSerializer, 401: dict},
        description=(
            "Retrieve the authenticated user's forum profile (bio, avatar, "
            "trust level, capabilities, and the write-only fcm_token field)."
        ),
    ),
    patch=extend_schema(
        request=MeProfileSerializer,
        responses={200: MeProfileSerializer, 400: dict, 401: dict},
        description=(
            "Update the authenticated user's forum profile (partial). Returns "
            "400 if bio exceeds 2000 chars, fcm_token exceeds 255 chars, or "
            "notification_preferences names an unknown event/channel, a channel "
            "that event does not deliver on, or a non-boolean value (todo 343: "
            "a PARTIAL {event: {push, email?}} matrix merged into the stored "
            "overrides; the response carries the fully resolved matrix, whose "
            "keys are exactly the cells that exist)."
        ),
    ),
)
class MeProfileView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, generics.RetrieveUpdateAPIView
):
    serializer_class = MeProfileSerializer
    permission_classes = [IsAuthenticated]
    filter_backends: list[type] = []  # host filter-backend opt-out — see BoardListView
    http_method_names = ["get", "patch", "head", "options"]

    def get_object(self):
        from ..models import ForumProfile

        return ForumProfile.for_user(self.request.user)


BADGE_SCHEMA = {
    "type": "object",
    "properties": {
        "slug": {"type": "string"},
        "name": {"type": "string"},
        "description": {"type": "string"},
        "awarded_at": {"type": "string", "format": "date-time"},
    },
}

ME_STATS_SCHEMA = {
    "type": "object",
    "properties": {
        "posts": {"type": "integer"},
        "solutions_accepted": {"type": "integer"},
        "identifications_shared": {"type": "integer"},
        "streak_days": {"type": "integer"},
        "badge_name": {"type": "string"},
        "badge_progress": {"type": "integer"},
        "badge_target": {"type": "integer"},
        # Earned badges from the engine (todo 348), display order.
        "badges": {"type": "array", "items": BADGE_SCHEMA},
    },
}


def _earned_badges(user_id):
    """`[{slug, name, description, awarded_at}, …]` in display order — one
    query joining the award to its badge; inactive badges are held but not
    shown (todo 348)."""
    from ..models import UserBadge

    return [
        {
            "slug": award.badge.slug,
            "name": award.badge.name,
            "description": award.badge.description,
            "awarded_at": award.awarded_at,
        }
        for award in UserBadge.objects.filter(user_id=user_id, badge__is_active=True)
        .select_related("badge")
        .order_by("badge__order", "badge__id")
    ]


class MeStatsView(UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView):
    """All-time forum stats for the requesting user ("Your season" cards).

    All-time by design (spec §9): no season windowing, and the client's card
    sublabels must not claim one. Cheap reads throughout — the denormalized
    profile.post_count, two indexed COUNTs, and (todo 300) one bounded
    ORDER BY ... LIMIT for the streak — no server-side caching, but
    `PrivateForumReadCacheMixin` still marks the response `no-store, private`
    (round-2 review) so a per-user payload can never be heuristically stored
    by an intermediary CDN/proxy that caches everything by default — same
    reasoning as TopicDetailView, not a claim that this view itself caches.
    """

    permission_classes = [IsAuthenticated]

    @extend_schema(
        responses={200: ME_STATS_SCHEMA},
        description="All-time forum stats for the requesting user.",
    )
    def get(self, request):
        from ..conf import get_setting
        from ..models import (
            ForumActivityDate,
            ForumIdentificationAttachment,
            ForumProfile,
        )

        profile = ForumProfile.for_user(request.user)
        identifications_shared = ForumIdentificationAttachment.objects.filter(
            topic__author=request.user, topic__live=True
        ).count()
        # Lazy catch-up (todo 348): a member who qualified before a badge was
        # seeded — the pre-engine Botanist holders above all — is awarded the
        # first time they look at their own stats. Idempotent, and a no-op
        # (one short query) once nothing is left to award.
        from ..badges import award_badges_for_user, botanist_badge_rule

        award_badges_for_user(request.user.id)
        # Single source of truth (review): once the Botanist badge exists as
        # a row, ITS rule is what awards it, so the progress bar reads that
        # rule; the BADGE_BOTANIST_* settings seed the row and are only the
        # fallback for a host that has not seeded.
        botanist = botanist_badge_rule()
        badge_name = (
            botanist.badge.name if botanist else get_setting("BADGE_BOTANIST_NAME")
        )
        badge_target = (
            botanist.threshold if botanist else get_setting("BADGE_BOTANIST_THRESHOLD")
        )
        return Response(
            {
                "posts": profile.post_count,
                "solutions_accepted": Topic.objects.filter(
                    solved_post__author=request.user, live=True
                ).count(),
                # Topic-level attachments (OneToOne on Topic — spec corrected
                # at plan time): attachments the user shared on their topics.
                "identifications_shared": identifications_shared,
                "streak_days": ForumActivityDate.streak_for_user(request.user.id),
                # Single badge for now (todo 300) — its metric is the same
                # `identifications_shared` count above, capped at the
                # target so a user past threshold reads as "complete", not
                # an overflowing bar.
                "badge_name": badge_name,
                "badge_progress": min(identifications_shared, badge_target),
                "badge_target": badge_target,
                "badges": _earned_badges(request.user.id),
            }
        )


PUBLIC_PROFILE_SCHEMA = {
    "type": "object",
    "properties": {
        "username": {"type": "string"},
        "display_name": {"type": "string"},
        "avatar": {"type": "string", "nullable": True},
        "trust_level": {"type": "integer", "nullable": True},
        "title": {"type": "string"},
        "bio": {"type": "string"},
        "signature": {"type": "string"},
        "post_count": {"type": "integer"},
        "joined_at": {"type": "string", "format": "date-time", "nullable": True},
        "recent_topics": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "integer"},
                    "slug": {"type": "string"},
                    "title": {"type": "string"},
                    "board_id": {"type": "integer"},
                    "board_slug": {"type": "string"},
                    "reply_count": {"type": "integer"},
                    "created_at": {"type": "string", "format": "date-time"},
                },
            },
        },
        "recent_posts": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "integer"},
                    "topic_id": {"type": "integer"},
                    "topic_slug": {"type": "string"},
                    "topic_title": {"type": "string"},
                    "board_id": {"type": "integer"},
                    "board_slug": {"type": "string"},
                    "created_at": {"type": "string", "format": "date-time"},
                },
            },
        },
        "is_blocked": {"type": "boolean"},
        "is_muted": {"type": "boolean"},
        "can_mute": {"type": "boolean"},
        "can_block": {"type": "boolean"},
        "badges": {"type": "array", "items": BADGE_SCHEMA},
    },
}


class PublicProfileView(UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView):
    """Public forum profile: identity + trust + recent activity, read-only.

    Deliberately does NOT expose fcm_token (a credential) or flags_received (a
    moderation-proximity signal, audit L12), and NEVER creates a ForumProfile
    for an arbitrary username — a real-but-profileless user serializes to
    defaults (like serialize_forum_author); only a missing/inactive user 404s.
    Recent activity is built as lightweight dicts, NOT PostSerializer/
    TopicListSerializer: those would recompute `reacted` for the profile user
    (meaningless here) and re-trigger the body/author N+1s (todo 257 slice B).
    """

    permission_classes = [AllowAny]
    RECENT_LIMIT = 10

    @extend_schema(
        responses={200: PUBLIC_PROFILE_SCHEMA, 404: dict},
        description=(
            "Public forum profile for a username: display_name, avatar, "
            "trust_level, bio, signature, lifetime post_count, and the user's "
            "most recent live topics + replies (each bounded to 10, "
            "visibility-filtered). 404 for a missing or inactive user. Never "
            "exposes fcm_token or flags_received."
        ),
    )
    def get(self, request, username):
        User = get_user_model()
        user = get_object_or_404(
            User.objects.select_related("wagtail_forum_profile__avatar"),
            username=username,
            is_active=True,
        )
        profile = getattr(user, "wagtail_forum_profile", None)
        boards = _visible_boards(request=request)
        # todo 284/M9: a single .exists() check, not list-pinned (this is a
        # one-off profile-page load, not a paginated endpoint) — never
        # exposes whether the TARGET has blocked the viewer, only the
        # viewer's own block of the target.
        is_blocked = (
            request.user.is_authenticated
            and UserBlock.objects.filter(blocker=request.user, blocked=user).exists()
        )
        can_block = UserBlock.can_block(request.user, user)
        # Mute (todo 347) collapses this profile's activity the same way —
        # the viewer asked not to see this member's content anywhere.
        is_muted = (
            request.user.is_authenticated
            and UserMute.objects.filter(muter=request.user, muted=user).exists()
        )
        can_mute = UserMute.can_mute(request.user, user)
        if is_blocked or is_muted:
            # Skip both activity queries entirely when blocked — the
            # viewer's own preference collapsing their view of this
            # profile's activity, consistent with every other surface.
            recent_topics = []
            recent_posts = []
        else:
            recent_topics = [
                {
                    "id": t.id,
                    "slug": t.slug,
                    "title": t.title,
                    "board_id": t.board_id,
                    "board_slug": t.board.slug,
                    "reply_count": t.reply_count,
                    "created_at": t.created_at,
                }
                for t in (
                    Topic.objects.filter(author=user, live=True, board__in=boards)
                    .select_related("board")
                    .order_by("-created_at")[: self.RECENT_LIMIT]
                )
            ]
            recent_posts = [
                {
                    "id": p.id,
                    "topic_id": p.topic_id,
                    "topic_slug": p.topic.slug,
                    "topic_title": p.topic.title,
                    "board_id": p.topic.board_id,
                    "board_slug": p.topic.board.slug,
                    "created_at": p.created_at,
                }
                for p in (
                    Post.objects.filter(
                        author=user,
                        live=True,
                        is_opening_post=False,
                        topic__live=True,
                        topic__board__in=boards,
                    )
                    .select_related("topic", "topic__board")
                    .order_by("-created_at")[: self.RECENT_LIMIT]
                )
            ]
        return Response(
            {
                # Single-sourced identity — same absolute-URL avatar as posts.
                **serialize_forum_author(user, request),
                "bio": profile.bio if profile else "",
                "signature": profile.signature if profile else "",
                "post_count": profile.post_count if profile else 0,
                "joined_at": profile.joined_at if profile else None,
                "recent_topics": recent_topics,
                "recent_posts": recent_posts,
                "is_blocked": is_blocked,
                "is_muted": is_muted,
                "can_mute": can_mute,
                # Earned badges are public identity (todo 348) — shown even
                # to a viewer who blocked/muted this member: the block hides
                # their CONTENT, not who they are.
                "badges": _earned_badges(user.pk),
                "can_block": can_block,
            }
        )


# Block and line tags in rich-text HTML. `strip_tags` puts nothing in a tag's
# place, so without this "<p>one</p><p>two</p>" reads "onetwo".
_RICH_TEXT_BREAK_RE = re.compile(
    r"</?(?:p|div|li|ul|ol|h[1-6]|blockquote|pre|br|hr)\b[^>]*>", re.IGNORECASE
)


def _rich_text_to_plain(raw: str) -> str:
    """Rich-text HTML as one line of plain text: a space per block or line
    break, tags stripped, THEN entities decoded (in that order, so escaped
    markup the author typed stays as text). Not a sanitizer: consumers escape
    it like any other plain text."""
    spaced = _RICH_TEXT_BREAK_RE.sub(" ", raw)
    return " ".join(html.unescape(safe_strip_tags(spaced)).split())


def plain_text_excerpt(stream_value, limit: int) -> str:
    """Plain-text excerpt from a post body via ``raw_data``.

    Iterating the resolved StreamValue bulk-fetches image blocks PER POST —
    the exact N+1 the ``serialize_forum_body`` raw_data path exists to avoid —
    and slicing rendered HTML can cut a tag mid-attribute. Text-bearing block
    values are strings (paragraph HTML, heading, quote) or a dict carrying a
    ``code`` string or a ``post_quote``'s ``text`` (todo 342). Image blocks are
    skipped: since 0037 their value is an ImageBlock dict, which carries neither
    ``code`` nor ``text`` and so falls through — the alt text is deliberately
    NOT excerpted, because an excerpt is a preview of what the author wrote in
    prose, not a transcript of the accessibility metadata.

    Only a paragraph is HTML. Heading, quote and code text is plain by
    contract, so an entity in one is what the author typed and stays as it is.
    """
    parts: list[str] = []
    total = 0
    for raw in stream_value.raw_data:
        value = raw.get("value")
        if isinstance(value, str) and raw.get("type") == "paragraph":
            text = _rich_text_to_plain(value)
        elif isinstance(value, str):
            text = safe_strip_tags(value).strip()
        elif isinstance(value, dict) and isinstance(value.get("code"), str):
            text = value["code"].strip()
        elif isinstance(value, dict) and isinstance(value.get("text"), str):
            text = value["text"].strip()
        else:
            continue
        if not text:
            continue
        parts.append(text)
        total += len(text)
        if total >= limit:
            break
    return " ".join(parts)[:limit]


RECENT_TOPICS_SCHEMA = {
    "type": "object",
    "properties": {
        "results": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "integer"},
                    "slug": {"type": "string"},
                    "title": {"type": "string"},
                    "board": {
                        "type": "object",
                        "properties": {
                            "id": {"type": "integer"},
                            "name": {"type": "string"},
                            "slug": {"type": "string"},
                        },
                    },
                    "reply_count": {"type": "integer"},
                    "last_post_at": {
                        "type": "string",
                        "format": "date-time",
                        "nullable": True,
                    },
                    "is_pinned": {"type": "boolean"},
                    "thumbnail_url": {"type": "string", "nullable": True},
                    "image_url": {"type": "string", "nullable": True},
                    "thumbnail_urls": {"type": "array", "items": {"type": "string"}},
                    "repliers": {"type": "array", "items": AUTHOR_SCHEMA},
                    "is_solved": {"type": "boolean"},
                    "is_unread": {"type": "boolean"},
                },
            },
        }
    },
}


class RecentTopicsView(UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView):
    """Cross-board latest topics for the landing rail ("Active now").

    Owns its shape as lightweight dicts (same pattern as PublicProfileView) —
    deliberately NOT TopicListSerializer, so this never becomes a fourth hit
    builder (todo 273). Thumbnails resolve batched from the opening posts'
    first image block (StreamField raw_data — never iterate the StreamValue,
    which fires per-object image fetches; docs/LEARNINGS.md 2026-06-25), with
    the topic's identification-attachment image as fallback. Each row carries
    the small `thumbnail_url` (fill-80x80, the web rail) and a wide `image_url`
    (fill-720x400, the mobile home card; with no image it falls back to the
    first link card's cached preview image), plus `is_solved` (accepted answer
    set) and `is_unread` (per-viewer; always False for anonymous — safe
    because authenticated responses are served private/no-store).

    For the collapsed mobile card each row also carries `thumbnail_urls` (up
    to RECENT_TOPICS_THUMBNAILS pictures of the opening post in body order:
    a fill-160x160 crop for an uploaded image, the cached preview image for a
    link card; with no image block the identification attachment leads) and
    `repliers` (up to RECENT_TOPICS_REPLIERS authors of live
    replies, most recent first). Repliers follow the feed's own HIDE rule: a
    member the viewer blocked or muted is left out, and so is a deleted
    account. Both are batched: one query for every topic's reply authors and
    one for the users, whatever the page size.
    """

    permission_classes = [AllowAny]

    @extend_schema(
        responses={200: RECENT_TOPICS_SCHEMA},
        description=(
            "Latest live topics across all visible boards, most recent "
            "activity first. ?limit= defaults to RECENT_TOPICS_DEFAULT_LIMIT, "
            "capped at RECENT_TOPICS_MAX_LIMIT."
        ),
    )
    def get(self, request):
        from ..models import ForumIdentificationAttachment, Post

        try:
            limit = int(request.query_params.get("limit", ""))
        except ValueError:
            limit = get_setting("RECENT_TOPICS_DEFAULT_LIMIT")
        limit = max(1, min(limit, get_setting("RECENT_TOPICS_MAX_LIMIT")))

        recent = Topic.objects.filter(
            board__in=_visible_boards(request=request),
            live=True,
            last_post_at__isnull=False,
        ).select_related("board")
        # A forum the member muted is left out of Recent (todo 672).
        if request.user.is_authenticated:
            recent = recent.exclude(
                board__in=ForumSubscription.muted_forum_ids(request.user)
            )
        # HIDE (todo 347 review): the home "Active now" feed had never been
        # block-aware — a member's own blocks and mutes shape it now like the
        # board topic list. No-op for anonymous and moderators
        # (_should_filter_blocks), and PublicForumReadCacheMixin already
        # serves authenticated responses private/no-store, so the anonymous
        # shared cache never holds a personalised page. Chained BEFORE the
        # slice — .exclude() after [:limit] raises.
        recent = _exclude_blocked_authors(recent, request.user)
        recent = _annotate_topic_unread(recent, request.user)
        topics = list(recent.order_by("-last_post_at", "-id")[:limit])
        topic_ids = [t.pk for t in topics]

        # First image block id per topic, from opening posts' raw stream data.
        # The first link card's cached image is kept too: image_url falls back
        # to it when the topic has no uploaded image (owner decision
        # 2026-11-03). link_preview_envelope only ever yields our own storage's
        # URL for a name our image cache wrote, never a third-party address.
        max_thumbs = get_setting("RECENT_TOPICS_THUMBNAILS")
        image_id_by_topic: dict[int, int] = {}
        # Every picture of the opening post, in body order (capped): the
        # collapsed card's thumbnail stack. An int is an image block's pk, a
        # str is a link card's cached image URL: a card's picture is a
        # picture too, so two cards stack like two uploads (owner report
        # 2026-11-17).
        stack_by_topic: dict[int, list[int | str]] = {}
        preview_url_by_topic: dict[int, str] = {}
        for post in Post.objects.filter(
            topic_id__in=topic_ids, is_opening_post=True, live=True
        ).only("topic_id", "body"):
            for block in post.body.raw_data:
                if block.get("type") == "link_preview":
                    # None for a stored URL that fails is_card_url (a CMS
                    # edit or an import): skip the card, never 500 the list.
                    # A card is decoration, so even an unexpected error costs
                    # only its thumbnail (owner decision, audit 2026-11-21 M1).
                    try:
                        envelope = link_preview_envelope(block.get("value"), request)
                    except Exception:
                        logger.exception(
                            "[FORUM] link card thumbnail failed for topic=%s",
                            post.topic_id,
                        )
                        envelope = None
                    preview_url = envelope["image_url"] if envelope else None
                    if preview_url:
                        preview_url_by_topic.setdefault(post.topic_id, preview_url)
                        stack = stack_by_topic.setdefault(post.topic_id, [])
                        if preview_url not in stack and len(stack) < max_thumbs:
                            stack.append(preview_url)
                if block.get("type") != "image":
                    continue
                # image_block_pk, not the raw value: since 0037 the value is an
                # ImageBlock dict, which is truthy — so a bare truthiness check
                # put a DICT in this map and `set(...values())` below raised
                # TypeError: unhashable type: 'dict', 500ing the whole rail. The
                # attachment fallback right after seeds real ints into the same
                # map, so this has to yield an int, not merely be hashable.
                pk = image_block_pk(block.get("value"))
                if pk is None:
                    continue
                image_id_by_topic.setdefault(post.topic_id, pk)
                stack = stack_by_topic.setdefault(post.topic_id, [])
                if pk not in stack and len(stack) < max_thumbs:
                    stack.append(pk)
        for att in ForumIdentificationAttachment.objects.filter(
            topic_id__in=topic_ids, image_id__isnull=False
        ).only("topic_id", "image_id"):
            if att.image_id is None:  # the filter's guarantee, spelled for mypy
                continue
            # The attachment stands in only for a post with no image block,
            # and then it leads the stack, ahead of any link card's picture.
            if att.topic_id not in image_id_by_topic:
                image_id_by_topic[att.topic_id] = att.image_id
                stack = stack_by_topic.setdefault(att.topic_id, [])
                stack.insert(0, att.image_id)
                del stack[max_thumbs:]

        # Who replied, newest first: ONE query for the whole page, a UNION
        # of each topic's newest RECENT_TOPICS_REPLIER_WINDOW replies read
        # off the (topic, created_at) index, deduplicated and cut to the cap
        # per topic in Python. Not a GROUP BY over every reply the page's
        # topics ever had (audit 2026-11-24 F104). Same visibility as the
        # latest-replies peek: live replies only, no deleted accounts, and
        # nobody the viewer hid (filtered inside each window, before its
        # slice).
        max_repliers = get_setting("RECENT_TOPICS_REPLIERS")
        window = get_setting("RECENT_TOPICS_REPLIER_WINDOW")
        replier_ids_by_topic: dict[int, list[int]] = {}
        visible_replies = _exclude_blocked_authors(
            Post.objects.filter(
                live=True, is_opening_post=False, author_id__isnull=False
            ),
            request.user,
        )
        windows = [
            visible_replies.filter(topic_id=topic_id)
            # The index's own order, so the LIMIT stops the backward scan
            # (a "-id" tiebreak would add a sort over the topic's replies).
            .order_by("-created_at").values_list("topic_id", "author_id", "created_at")[
                :window
            ]
            for topic_id in topic_ids
        ]
        reply_rows = windows[0].union(*windows[1:], all=True) if windows else []
        # Newest first, a higher author id first on a tie (the old
        # Max(created_at), -author_id order): an author's first row is
        # their newest reply.
        for topic_id, author_id, _created in sorted(
            reply_rows, key=lambda row: (row[2], row[1]), reverse=True
        ):
            ids = replier_ids_by_topic.setdefault(topic_id, [])
            if len(ids) < max_repliers and author_id not in ids:
                ids.append(author_id)
        replier_ids = {pk for ids in replier_ids_by_topic.values() for pk in ids}
        repliers_by_id = (
            get_user_model()
            .objects.select_related("wagtail_forum_profile__avatar")
            .in_bulk(replier_ids)
            if replier_ids
            else {}
        )

        from wagtail.images import get_image_model

        # prefetch_renditions() populates AbstractImage._get_prefetched_renditions(),
        # which find_existing_renditions() consults BEFORE the per-image cache
        # backend / DB lookup (wagtail/images/models.py) — so thumb()'s
        # get_rendition() below is satisfied from this one batched query even
        # when the "renditions" cache is cold, instead of issuing one SELECT
        # per image-bearing topic (N+1 whenever Redis is cold/evicted).
        # in_bulk() chains cleanly: it internally does self.filter(id__in=...)
        # then iterates the queryset, which preserves prefetch_related.
        images = (
            get_image_model()
            .objects.prefetch_renditions("fill-80x80", "fill-720x400", "fill-160x160")
            .in_bulk(
                set(image_id_by_topic.values())
                | {
                    entry
                    for stack in stack_by_topic.values()
                    for entry in stack
                    if isinstance(entry, int)
                }
            )
        )

        def rendition_url(topic, spec, image_id=None):
            image = images.get(
                image_id if image_id is not None else image_id_by_topic.get(topic.pk)
            )
            if image is None:
                return None
            try:
                url = image.get_rendition(spec).url
            except OSError:
                # Source file missing from disk (media wiped, Image row
                # survives — wagtail raises SourceImageIOError, an OSError
                # subclass). Don't 500 the whole endpoint over one bad
                # rendition; log once and omit it for this topic.
                logger.exception(
                    "[ERROR] %s rendition failed for image %s (topic %s); "
                    "omitting it",
                    spec,
                    image.pk,
                    topic.pk,
                )
                return None
            return request.build_absolute_uri(url)

        def thumb(topic):
            return rendition_url(topic, "fill-80x80")

        def wide(topic):
            return rendition_url(topic, "fill-720x400") or preview_url_by_topic.get(
                topic.pk
            )

        def thumbs(topic):
            return [
                url
                for entry in stack_by_topic.get(topic.pk, ())
                if (
                    url := (
                        entry
                        if isinstance(entry, str)
                        else rendition_url(topic, "fill-160x160", entry)
                    )
                )
            ]

        def repliers(topic):
            return [
                serialize_forum_author(repliers_by_id[pk], request)
                for pk in replier_ids_by_topic.get(topic.pk, ())
                if pk in repliers_by_id
            ]

        return Response(
            {
                "results": [
                    {
                        "id": t.pk,
                        "slug": t.slug,
                        "title": t.title,
                        "board": {
                            "id": t.board_id,
                            "name": t.board.title,
                            "slug": t.board.slug,
                        },
                        "reply_count": t.reply_count,
                        "last_post_at": t.last_post_at,
                        "is_pinned": t.is_pinned,
                        "thumbnail_url": thumb(t),
                        "image_url": wide(t),
                        "thumbnail_urls": thumbs(t),
                        "repliers": repliers(t),
                        "is_solved": t.solved_post_id is not None,
                        "is_unread": t.is_unread,
                    }
                    for t in topics
                ]
            }
        )


LATEST_REPLY_SCHEMA = {
    "type": "object",
    "properties": {
        "id": {"type": "integer"},
        "author": AUTHOR_SCHEMA,
        "created_at": {"type": "string", "format": "date-time"},
        "excerpt": {"type": "string"},
    },
}
TOPIC_LATEST_REPLIES_SCHEMA = {
    "type": "object",
    "properties": {
        "replies": {"type": "array", "items": LATEST_REPLY_SCHEMA},
        "solution": {**LATEST_REPLY_SCHEMA, "nullable": True},
        "more_count": {"type": "integer"},
        "participant_count": {"type": "integer"},
        "participants": {"type": "array", "items": AUTHOR_SCHEMA},
        "started_by": {**AUTHOR_SCHEMA, "nullable": True},
    },
}


class TopicLatestRepliesView(
    UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView
):
    """A peek at a topic for the expanded home activity card (spec
    2026-11-02 §6.4): the accepted answer, the newest replies, who took part
    and who started it.

    HIDE, not COLLAPSE: unlike the post list, a summary drops members the
    viewer blocked or muted entirely (``_exclude_blocked_authors``), from the
    replies, the solution, the participants, ``started_by`` and every count,
    so a hidden reply is never even counted. A peek has no side effect: no
    view count, no topic-read record. Always ``private, no-store``, even for
    guests (``PrivateForumReadCacheMixin``, docs/rules/caching.md): it serves
    reply text, and a reply hidden by moderation must stop being served at
    once, with no CDN purge wired, for the same reason as ``PostListView``.

    The query count is flat (pinned in test_topic_latest_replies.py): every
    author comes from a ``select_related`` join, and the excerpt reads
    ``raw_data`` (``plain_text_excerpt``), never the resolved StreamValue.
    """

    permission_classes = [AllowAny]

    @extend_schema(
        responses={200: TOPIC_LATEST_REPLIES_SCHEMA, 404: dict},
        description=(
            "Up to LATEST_REPLIES_LIMIT items: the accepted answer (`solution`, "
            "counted toward the limit) and the newest live replies, newest "
            "first, each with a plain-text excerpt. Members the viewer blocked "
            "or muted are left out of every field and count. `more_count` is "
            "the visible replies not shown. 404 when the viewer cannot see the "
            "topic. Does not mark the topic read."
        ),
    )
    def get(self, request, topic_id):
        topic = get_object_or_404(
            visible_topics(request=request).only("id", "solved_post_id"),
            id=topic_id,
        )
        author_join = "author__wagtail_forum_profile__avatar"
        live_posts = _exclude_blocked_authors(
            Post.objects.filter(topic_id=topic.pk, live=True), request.user
        )
        visible_replies = live_posts.filter(is_opening_post=False)
        limit = get_setting("LATEST_REPLIES_LIMIT")
        excerpt_chars = get_setting("LATEST_REPLIES_EXCERPT_CHARS")

        solution = None
        if topic.solved_post_id is not None:
            # Only when it survives the same filter: a hidden author's answer
            # is left out, and the card shows just the newest visible replies.
            solution = (
                visible_replies.filter(pk=topic.solved_post_id)
                .select_related(author_join)
                .first()
            )
        newest = visible_replies.select_related(author_join).order_by(
            "-created_at", "-id"
        )
        if solution is not None:
            newest = newest.exclude(pk=solution.pk)
        replies = list(newest[: max(0, limit - (1 if solution is not None else 0))])
        shown = len(replies) + (1 if solution is not None else 0)
        # A real count, not the stored Topic.reply_count, even for a viewer
        # who hides nobody (F104, 2026-12-15): reply_count counts only live
        # replies that were PUBLISHED (first_published_at set), while this
        # counts every live reply, and a Post saved live without publish()
        # (DraftStateMixin's default, a host import or fixture) is in one and
        # not the other. The participant aggregate below reads the whole
        # thread anyway.
        more_count = max(0, visible_replies.count() - shown)

        # Participants include the opening post's author. Deleted accounts
        # (NULL author, kept by _exclude_blocked_authors) are not people to
        # show an avatar for, so they are left out here.
        authored = live_posts.filter(author_id__isnull=False)
        participant_count = authored.aggregate(n=Count("author_id", distinct=True))["n"]
        participant_ids = list(
            authored.values("author_id")
            .annotate(last_post=Max("created_at"))
            .order_by("-last_post", "-author_id")
            .values_list("author_id", flat=True)[
                : get_setting("LATEST_REPLIES_PARTICIPANTS")
            ]
        )
        users = (
            get_user_model()
            .objects.select_related("wagtail_forum_profile__avatar")
            .in_bulk(participant_ids)
            if participant_ids
            else {}
        )

        opening = live_posts.filter(is_opening_post=True).select_related(author_join)
        opening_post = opening.first()

        def reply_row(post):
            return {
                "id": post.pk,
                "author": serialize_forum_author(post.author, request),
                "created_at": post.created_at,
                "excerpt": plain_text_excerpt(post.body, excerpt_chars),
            }

        return Response(
            {
                "replies": [reply_row(p) for p in replies],
                "solution": reply_row(solution) if solution is not None else None,
                "more_count": more_count,
                "participant_count": participant_count,
                "participants": [
                    serialize_forum_author(users[pk], request)
                    for pk in participant_ids
                    if pk in users
                ],
                "started_by": (
                    serialize_forum_author(opening_post.author, request)
                    if opening_post is not None
                    else None
                ),
            }
        )


# Extends AUTHOR_SCHEMA rather than adding `online` to it directly — `online`
# is an ExpertsView-only row field (todo 301), not part of the shared
# serialize_forum_author() shape every topic/post payload uses. Same
# dict-merge composition REVISION_DETAIL_SCHEMA uses above.
EXPERT_AUTHOR_SCHEMA = {
    "type": "object",
    "properties": {
        **AUTHOR_SCHEMA["properties"],
        "online": {"type": "boolean"},
    },
}
EXPERTS_SCHEMA = {
    "type": "object",
    "properties": {
        "results": {"type": "array", "items": EXPERT_AUTHOR_SCHEMA},
    },
}


class ExpertsView(UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView):
    """Highest-trust active members for the landing rail.

    `online` (todo 301) is computed here, not in serialize_forum_author() —
    keeping it off the shared author shape means it never ripples into every
    topic/post payload's fields or query-count pin, only this view's own.
    """

    permission_classes = [AllowAny]

    @extend_schema(
        responses={200: EXPERTS_SCHEMA},
        description=(
            "Up to EXPERTS_LIMIT members at or above EXPERTS_MIN_TRUST_LEVEL, "
            "highest trust then post count first. Each row's `online` is true "
            "when last_seen is within PRESENCE_ONLINE_WINDOW_SECONDS (clamped "
            "up to at least PRESENCE_TOUCH_THROTTLE_SECONDS — see "
            "effective_online_window_seconds)."
        ),
    )
    def get(self, request):
        from ..models import ForumProfile

        profiles = ForumProfile.objects.filter(
            trust_level__gte=get_setting("EXPERTS_MIN_TRUST_LEVEL"),
            user__is_active=True,
        ).select_related("user", "avatar")
        # HIDE (todo 284/M9): directly lists users. Must be chained BEFORE
        # the [:LIMIT] slice below — .exclude() after a slice raises
        # AssertionError.
        profiles = _exclude_blocked_authors(
            profiles, request.user, author_field="user_id"
        )
        profiles = profiles.order_by("-trust_level", "-post_count", "-id")[
            : get_setting("EXPERTS_LIMIT")
        ]
        # last_seen is already loaded on `profiles` (ForumProfile is the
        # queryset itself) — no extra query per row, so this stays the same
        # single profile_queries hit test_experts.py pins.
        online_window = effective_online_window_seconds()
        now = timezone.now()
        results = []
        for profile in profiles:
            row = serialize_forum_author(profile.user, request)
            row["online"] = bool(
                profile.last_seen
                and (now - profile.last_seen).total_seconds() <= online_window
            )
            results.append(row)
        return Response({"results": results})


# One shared value for every viewer (spec 2026-11-02 §6.3); bump the version
# when the counts dict's shape changes (docs/rules/caching.md).
COMMUNITY_STATS_CACHE_KEY = "wagtail_forum:community_stats:v1"

COMMUNITY_STATS_SCHEMA = {
    "type": "object",
    "properties": {
        "members_online": {"type": "integer"},
        "online_sample": {"type": "array", "items": AUTHOR_SCHEMA},
        "registered_members": {"type": "integer"},
        "topic_count": {"type": "integer"},
        "post_count": {"type": "integer"},
        "newest_member": {**AUTHOR_SCHEMA, "nullable": True},
    },
}


def _fully_public_boards():
    """Forums whose activity the community totals may count: visible to a
    guest, exactly what ``_visible_boards()`` returns with no user and no
    request. No session unlock and no member grant can widen it, and it
    applies the guests' read grant and the category's list gate, so the
    totals are identical for every viewer and never count a forum a guest
    cannot read."""
    # Defence in depth: the guest view already omits password forums, so
    # this filter is deliberately not tested on its own.
    return _visible_boards().filter(password_hash="")


def _community_counts():
    """The site-wide counts in three queries (the caller caches them)."""
    cutoff = timezone.now() - timedelta(seconds=effective_online_window_seconds())
    members = ForumProfile.objects.filter(user__is_active=True).aggregate(
        registered=Count("pk"),
        online=Count("pk", filter=Q(last_seen__gte=cutoff)),
    )
    boards = _fully_public_boards()
    return {
        "members_online": members["online"],
        "registered_members": members["registered"],
        "topic_count": Topic.objects.filter(live=True, board__in=boards).count(),
        "post_count": Post.objects.filter(
            live=True, topic__live=True, topic__board__in=boards
        ).count(),
    }


class CommunityStatsView(UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView):
    """The "Who's online" panel (forum home redesign; spec 2026-11-02 §6.3).

    The counts are site-wide and identical for every viewer, so they are
    cached server-side as one shared value. ``online_sample`` and
    ``newest_member`` pass through the viewer's block/mute filter and are
    built per request, never cached; the response is ``private, no-store``
    so no shared cache can hold a filtered copy either.
    """

    permission_classes = [AllowAny]

    @extend_schema(
        responses={200: COMMUNITY_STATS_SCHEMA},
        description=(
            "Site-wide community totals plus a few members to show. "
            "`members_online`: active accounts with a forum profile whose "
            "last_seen is within PRESENCE_ONLINE_WINDOW_SECONDS (clamped up to "
            "at least PRESENCE_TOUCH_THROTTLE_SECONDS, the rule the experts "
            "rail uses). `registered_members`: active accounts with a forum "
            "profile. `topic_count` / `post_count`: live topics, and live posts "
            "in live topics, in the fully public forums only (visible to a "
            "guest with no session, never a password forum), the same numbers for "
            "every viewer. The counts are cached for "
            "COMMUNITY_STATS_CACHE_SECONDS; `members_online` is never lower "
            "than the number of `online_sample` rows. `online_sample` (up to "
            "COMMUNITY_ONLINE_SAMPLE, most recently seen first) and "
            "`newest_member` (null when there is none) leave out inactive "
            "accounts and members the viewer blocked or muted."
        ),
    )
    def get(self, request):
        # get_or_set already computes and stores the counts on a miss; the
        # `or` only narrows its Optional return type for mypy.
        counts = (
            cache.get_or_set(
                COMMUNITY_STATS_CACHE_KEY,
                _community_counts,
                get_setting("COMMUNITY_STATS_CACHE_SECONDS"),
            )
            or _community_counts()
        )
        profiles = _exclude_blocked_authors(
            ForumProfile.objects.filter(user__is_active=True).select_related(
                "user", "avatar"
            ),
            request.user,
            author_field="user_id",
        )
        cutoff = timezone.now() - timedelta(seconds=effective_online_window_seconds())
        # The block/mute exclude must come before the slice (a sliced
        # queryset cannot be filtered).
        sample = profiles.filter(last_seen__gte=cutoff).order_by("-last_seen", "-pk")[
            : get_setting("COMMUNITY_ONLINE_SAMPLE")
        ]
        newest = profiles.order_by("-user__date_joined", "-user_id").first()
        online_sample = [
            serialize_forum_author(profile.user, request) for profile in sample
        ]
        return Response(
            {
                **counts,
                # The cached count can lag the fresh sample by up to the TTL;
                # never show fewer online than the avatars beside it.
                "members_online": max(counts["members_online"], len(online_sample)),
                "online_sample": online_sample,
                "newest_member": (
                    serialize_forum_author(newest.user, request) if newest else None
                ),
            }
        )


EVENT_HERO_SCHEMA = {
    "type": "object",
    "properties": {
        "topic": {
            "type": "object",
            "nullable": True,
            "properties": {
                "id": {"type": "integer"},
                "slug": {"type": "string"},
                "title": {"type": "string"},
                "board": {
                    "type": "object",
                    "properties": {
                        "id": {"type": "integer"},
                        "name": {"type": "string"},
                        "slug": {"type": "string"},
                    },
                },
                "eyebrow": {"type": "string"},
                "description": {"type": "string"},
            },
        },
    },
}


class EventHeroView(UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView):
    """Landing-page "Community event" hero signal (todo 304).

    Backend-owned replacement for the old client-side inference
    (`recentTopics.find(t => t.is_pinned && t.slug.startsWith('bloom-watch'))`
    over a 20-row recency window, with hardcoded seasonal copy) — that scheme
    silently evicted a still-live event once 20 newer topics posted, and the
    copy never changed with the season. Sourced from `ForumIndex.featured_*`,
    which a moderator sets/clears from the CMS: no recency-window coupling,
    no deploy to change the copy or retire the event.

    Re-validates the featured topic's visibility on every read rather than
    trusting the FK alone — a topic can be moderated away or its board
    restricted after being featured. This bounds the leak to the origin: like
    every other `PublicForumReadCacheMixin` view here, an anon response is
    shared-cacheable for `PUBLIC_READ_CACHE_SECONDS`, so a CDN can keep
    serving a just-unpublished topic for up to that TTL — the same accepted
    tradeoff the README documents for the board/topic lists.
    """

    permission_classes = [AllowAny]

    @extend_schema(
        responses={200: EVENT_HERO_SCHEMA},
        description=(
            "The currently-featured topic for the landing-page hero, or "
            "{'topic': null} when none is featured (or the featured topic "
            "is no longer live/visible). Sourced from "
            "ForumIndex.featured_topic/-eyebrow/-description."
        ),
    )
    def get(self, request):
        index = _visible_forum_index()
        topic = None
        if index and index.featured_topic_id:
            topic = (
                Topic.objects.filter(
                    pk=index.featured_topic_id,
                    live=True,
                    board__in=_visible_boards(request=request),
                )
                .select_related("board")
                .first()
            )
        if topic is None:
            return Response({"topic": None})
        return Response(
            {
                "topic": {
                    "id": topic.pk,
                    "slug": topic.slug,
                    "title": topic.title,
                    "board": {
                        "id": topic.board_id,
                        "name": topic.board.title,
                        "slug": topic.board.slug,
                    },
                    "eyebrow": index.featured_eyebrow,
                    "description": index.featured_description,
                }
            }
        )


class SearchView(UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView):
    PAGE_SIZE = 20  # results per section per page; *_has_more drives client paging
    MAX_PAGE = 50  # ceiling on ?page= — bounds the SQL OFFSET (like CursorPagination.offset_cutoff)
    MAX_EXCERPT_CHARS = 200

    @extend_schema(
        responses={200: dict},
        description=(
            "Search live topic titles and post bodies. Query params: q "
            "(required, truncated to SEARCH_MAX_QUERY_CHARS chars and "
            "SEARCH_MAX_TERMS whitespace-separated terms), board (optional "
            "board slug filter), page (optional, 1-based, capped at "
            "MAX_PAGE). Each section returns up to PAGE_SIZE results plus a "
            "*_has_more flag — no silent cap on RESULTS; page through with "
            "?page=. Offset-paged over relevance-ranked results, so a "
            "concurrent topic/post write can shift the window; clients "
            "should dedup by id when appending pages."
        ),
    )
    def get(self, request):
        query = request.query_params.get("q", "").strip()
        # Bound the query before it reaches the search backend (todo 290): a
        # many-term query recurses Wagtail's search-query AND-tree
        # construction (one nesting level per term) into a RecursionError.
        # Truncate rather than 400 — matches the semantic path's existing
        # behaviour and keeps a pasted-paragraph query usable.
        query = query[: get_setting("SEARCH_MAX_QUERY_CHARS")]
        terms = query.split()
        max_terms = get_setting("SEARCH_MAX_TERMS")
        if len(terms) > max_terms:
            query = " ".join(terms[:max_terms])
        board_slug = request.query_params.get("board", "").strip()
        if "\x00" in query or "\x00" in board_slug:
            # PostgreSQL refuses a NUL in any text parameter, so it would 500
            # (forum audit F210). Nothing can match one: answer as a blank q.
            query = ""
        try:
            page = max(1, int(request.query_params.get("page", 1)))
        except (TypeError, ValueError):
            page = 1
        page = min(page, self.MAX_PAGE)  # bound the SQL OFFSET on a huge ?page=
        offset = (page - 1) * self.PAGE_SIZE
        topics, posts = [], []
        topics_has_more = posts_has_more = False
        if query:
            backend = get_search_backend()
            boards = _visible_boards(request=request)
            topic_qs = Topic.objects.filter(live=True, board__in=boards)
            post_qs = Post.objects.filter(
                live=True, topic__live=True, topic__board__in=boards
            )
            # HIDE (todo 284/M9): a discovery surface, no thread-structure
            # continuity cost. Applied before board_slug/backend.search()
            # so the search backend never sees a blocked author's rows.
            topic_qs = _exclude_blocked_authors(topic_qs, request.user)
            post_qs = _exclude_blocked_authors(post_qs, request.user)
            if board_slug:
                # Filter on board_id (declared in search_fields), not
                # board__slug — the modelsearch DB backend raises
                # FilterFieldError on an undeclared related-field lookup.
                board_ids = list(
                    boards.filter(slug=board_slug).values_list("id", flat=True)
                )
                topic_qs = topic_qs.filter(board_id__in=board_ids)
                post_qs = post_qs.filter(topic__board_id__in=board_ids)
            # Window each hit list to [offset, offset+PAGE_SIZE], pulling one
            # extra row to detect a further page without a COUNT query.
            topic_hits = backend.search(query, topic_qs.select_related("board"))
            topic_window = list(topic_hits[offset : offset + self.PAGE_SIZE + 1])
            topics_has_more = len(topic_window) > self.PAGE_SIZE
            for t in topic_window[: self.PAGE_SIZE]:
                topics.append(
                    {
                        "id": t.id,
                        "slug": t.slug,
                        "title": t.title,
                        "reply_count": t.reply_count,
                        "view_count": t.view_count,
                        # Last of the four fields M40 found dropped vs the topic
                        # list. A pinned topic is pinned wherever it surfaces —
                        # the web SearchPage renders the same ThreadCard as the
                        # board list, whose 📌 badge could never fire without it.
                        # Free: t is already loaded, no extra query.
                        "is_pinned": t.is_pinned,
                        # Same reasoning as is_pinned directly above, for the
                        # Solved badge (audit H6): SearchPage renders the same
                        # ThreadCard as the board list, so omitting this would
                        # silently show every search hit as unsolved rather
                        # than fail. Free — t is already loaded, no extra query
                        # and no join (the state is a plain column).
                        "is_solved": t.solved_post_id is not None,
                        "last_post_at": (
                            t.last_post_at.isoformat() if t.last_post_at else None
                        ),
                        "board_id": t.board_id,
                        "board_slug": t.board.slug,
                    }
                )
            post_hits = backend.search(
                query, post_qs.select_related("topic", "topic__board")
            )
            post_window = list(post_hits[offset : offset + self.PAGE_SIZE + 1])
            posts_has_more = len(post_window) > self.PAGE_SIZE
            for p in post_window[: self.PAGE_SIZE]:
                posts.append(
                    {
                        "id": p.id,
                        "topic_id": p.topic_id,
                        "topic_title": p.topic.title,
                        "topic_slug": p.topic.slug,
                        "board_id": p.topic.board_id,
                        "board_slug": p.topic.board.slug,
                        "excerpt": (
                            plain_text_excerpt(p.body, self.MAX_EXCERPT_CHARS)
                            if p.body
                            else ""
                        ),
                    }
                )
        if query:
            self.record_search(request, query=query, page=page)
        return Response(
            {
                "topics": topics,
                "posts": posts,
                "topics_has_more": topics_has_more,
                "posts_has_more": posts_has_more,
                "page": page,
            }
        )

    def record_search(self, request, *, query, page):
        """Host hook (Wagtail quick wins, item 5): called once per search with
        the query AFTER the bounding in ``get`` and the resolved page, never
        for an empty query. A no-op here — the package doesn't assume
        ``wagtail.contrib.search_promotions`` is installed. A host that wants
        Wagtail's search-terms report overrides this (see the host's
        ``apps/forum_host/api.py``) and must swallow its own failures: it runs
        inside the request, after the results are built."""
        return None


class SyncView(UnversionedForumAPIMixin, PrivateForumReadCacheMixin, APIView):
    MAX_TOPICS = 200  # page size for the delta poll; has_more signals truncation

    @extend_schema(
        responses={200: dict, 400: dict},
        description=(
            "Mobile delta-sync. Query params: since (ISO-8601, tz-aware), "
            "since_id (int, the last id seen at `since`), board (slug). Returns "
            "topics after the compound (updated_at, id) cursor plus `has_more`, "
            "`next_since` and `next_since_id` for continuation."
        ),
    )
    def get(self, request):
        raw_since = request.query_params.get("since", "")
        since = None
        if raw_since:
            since = parse_datetime(raw_since)
            if since is None or timezone.is_naive(since):
                # A silently-ignored bad value degrades to a full resync; a
                # naive datetime is interpreted in the server TZ (audit M11).
                raise ValidationError(
                    {"since": _("Provide an ISO-8601 datetime with a timezone offset.")}
                )
        try:
            since_id = int(request.query_params.get("since_id", 0) or 0)
        except (TypeError, ValueError) as exc:
            raise ValidationError(
                {"since_id": _("Provide an integer topic id.")}
            ) from exc

        qs = Topic.objects.filter(live=True, board__in=_visible_boards(request=request))
        board_slug = request.query_params.get("board")
        if board_slug:
            qs = qs.filter(board__slug=board_slug)
        if since:
            # Strict compound-key cursor: advance past every (updated_at, id)
            # already seen without re-sending the boundary row and without
            # livelocking when a full page shares one updated_at (bulk import).
            # since_id defaults to 0, so a `since` with no `since_id` behaves
            # like the old >= boundary (first sync loses nothing).
            # The OR form is the ORM idiom for keyset pagination (Django has no
            # row-value tuple lookup); it still rides the partial (updated_at, id)
            # index on Topic (models/topics.py: wf_topic_sync_idx).
            qs = qs.filter(
                Q(updated_at__gt=since) | Q(updated_at=since, id__gt=since_id)
            )
        batch = list(qs.order_by("updated_at", "id")[: self.MAX_TOPICS + 1])
        has_more = len(batch) > self.MAX_TOPICS
        batch = batch[: self.MAX_TOPICS]
        topics = [
            {"id": t.id, "slug": t.slug, "title": t.title, "updated_at": t.updated_at}
            for t in batch
        ]
        # Tombstones: topic ids deleted since the client's last poll. Only
        # meaningful for a delta sync (since provided); a full resync
        # (no since) rebuilds from scratch so there are no stale ids to evict.
        deleted = []
        if since:
            from ..models.tombstones import TopicDeletedLog

            tombstones = TopicDeletedLog.objects.filter(deleted_at__gt=since)
            # Never the ids of a forum this reader cannot see; a forum that
            # no longer exists still evicts (board_id has no FK), and
            # ``?board=`` scopes them like the topics (audit 2026-11-21 L13).
            tombstones = tombstones.exclude(
                board_id__in=Forum.objects.exclude(
                    pk__in=_visible_boards(request=request).values("pk")
                ).values("pk")
            )
            if board_slug:
                # A deleted forum's slug resolves to nothing, so its tombstones
                # are kept whatever ``?board=`` says, or they never evict.
                tombstones = tombstones.filter(
                    Q(board_id__in=Forum.objects.filter(slug=board_slug).values("pk"))
                    | ~Q(board_id__in=Forum.objects.values("pk"))
                )
            deleted = list(tombstones.values("topic_id", "board_id"))
        return Response(
            {
                "topics": topics,
                "deleted": deleted,
                "has_more": has_more,
                "next_since": batch[-1].updated_at if batch else raw_since or None,
                "next_since_id": batch[-1].id if batch else (since_id or None),
            }
        )
