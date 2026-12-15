"""A forum's top contributors: who has posted most in THIS forum.

The site-wide strip is `ExpertsView` (trust level, then lifetime post count).
This is the per-forum counterpart for the topic list: ranked by live posts in
the one forum, whatever the member's trust level.
"""

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.db.models import Count
from rest_framework.permissions import IsAuthenticatedOrReadOnly
from rest_framework.response import Response
from rest_framework.views import APIView

from ..conf import get_setting
from ..constants import (
    BOARD_CONTRIBUTORS_CACHE_HEADROOM,
    BOARD_CONTRIBUTORS_CACHE_VERSION,
)
from ..models import Post
from .versioning import UnversionedForumAPIMixin
from .views import (
    AUTHOR_SCHEMA,
    PublicForumReadCacheMixin,
    _exclude_blocked_authors,
    _get_board,
    _hidden_author_ids,
    extend_schema,
    serialize_forum_author,
)

CONTRIBUTORS_SCHEMA = {
    "type": "object",
    "properties": {
        "results": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    **AUTHOR_SCHEMA["properties"],
                    "post_count": {"type": "integer"},
                },
            },
        },
    },
}


class BoardContributorsView(
    UnversionedForumAPIMixin, PublicForumReadCacheMixin, APIView
):
    # GET-only: a public read, declared as the sibling TopicListView is.
    permission_classes = [IsAuthenticatedOrReadOnly]

    @extend_schema(
        responses={200: CONTRIBUTORS_SCHEMA, 403: dict, 404: dict},
        description=(
            "The members with the most live posts in this forum (opening "
            "posts and replies), most first, up to BOARD_CONTRIBUTORS_LIMIT. "
            "Each row is the unified author object plus `post_count`, that "
            "member's live posts in THIS forum. Deleted and deactivated "
            "accounts are left out, as are members the viewer has blocked. "
            "The ranking is cached per forum for "
            "BOARD_CONTRIBUTORS_CACHE_SECONDS, so counts can lag that long. "
            "404 for a hidden forum, 403 `forum_locked` for a password forum "
            "the viewer has not unlocked, exactly as the topic list."
        ),
    )
    def get(self, request, slug):
        # The forum's 404/403 gate runs on every request, before any cache.
        board = _get_board(slug, request)
        limit = get_setting("BOARD_CONTRIBUTORS_LIMIT")
        ttl = get_setting("BOARD_CONTRIBUTORS_CACHE_SECONDS")
        results = None
        if ttl and ttl > 0:
            results = self._from_cached_ranking(board, request, limit, ttl)
        if results is None:
            results = self._serialize(
                self._rank(board, request.user, limit), request, limit
            )
        return Response({"results": results})

    def _serialize(self, ranked, request, limit):
        """The first ``limit`` rows whose member is still active, each the
        unified author object plus ``post_count``."""
        users = self._active_users([author_id for author_id, _ in ranked])
        results = []
        for author_id, post_count in ranked:
            if author_id not in users:
                continue  # deactivated or deleted since the ranking ran
            author = serialize_forum_author(users[author_id], request)
            author["post_count"] = post_count
            results.append(author)
            if len(results) == limit:
                break
        return results

    @staticmethod
    def _rank(board, viewer, cap):
        """(author_id, post_count) pairs, most posts first: ONE GROUP BY over
        the forum's live posts. ``viewer=None`` ranks for nobody (the cached,
        shared ranking); a viewer's blocks and mutes are excluded in SQL."""
        counted = Post.objects.filter(
            live=True,
            topic__live=True,
            topic__board=board,
            author__is_active=True,
        )
        if viewer is not None:
            # HIDE (todo 284/M9): directly lists users. Before the slice below:
            # .exclude() after a slice raises AssertionError.
            counted = _exclude_blocked_authors(counted, viewer)
        # author_id breaks ties so the order is stable between requests.
        rows = (
            counted.values("author_id")
            .annotate(post_count=Count("id"))
            .order_by("-post_count", "author_id")[:cap]
        )
        return [(row["author_id"], row["post_count"]) for row in rows]

    def _from_cached_ranking(self, board, request, limit, ttl):
        """The viewer's rail from the forum's cached, viewer-independent
        ranking (F104: the GROUP BY runs once per forum per ``ttl``, not on
        every request), or None when only the exact per-viewer query can
        answer.

        The cache holds ``limit + BOARD_CONTRIBUTORS_CACHE_HEADROOM`` rows, so
        the viewer's blocks and mutes, and members deactivated since the
        ranking was cached, can drop that many rows and the rail is still
        full. When they drop more and the cached ranking was cut at its cap,
        members past the cap might belong on the rail: return None, and the
        caller ranks exactly for this viewer (the pre-cache query).
        """
        cap = limit + BOARD_CONTRIBUTORS_CACHE_HEADROOM
        # The cap is in the key: get_setting may answer differently per
        # request (host override providers), and a ranking cut at another cap
        # would be too short.
        key = (
            "wagtail_forum:board_contributors:"
            f"v{BOARD_CONTRIBUTORS_CACHE_VERSION}:{board.pk}:{cap}"
        )
        cached = cache.get(key)
        if cached is None:  # [] is a real (empty) ranking
            cached = self._rank(board, None, cap)
            cache.set(key, cached, ttl)
        hidden = _hidden_author_ids(request.user)
        results = self._serialize(
            [row for row in cached if row[0] not in hidden], request, limit
        )
        if len(results) < limit and len(cached) == cap:
            return None
        return results

    @staticmethod
    def _active_users(author_ids):
        """ONE query for the rows' users (profile + avatar joined), active
        accounts only: the cached ranking may predate a deactivation."""
        if not author_ids:
            return {}
        return {
            user.pk: user
            for user in get_user_model()
            .objects.filter(pk__in=author_ids, is_active=True)
            .select_related("wagtail_forum_profile__avatar")
        }
