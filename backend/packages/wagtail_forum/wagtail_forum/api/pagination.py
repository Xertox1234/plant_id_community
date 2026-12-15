import binascii
import datetime
import json
from base64 import b64decode, b64encode
from collections.abc import Sequence
from typing import Any, NamedTuple

from django.core.exceptions import FieldDoesNotExist, ValidationError
from django.db.models import F, Q
from rest_framework.exceptions import NotFound
from rest_framework.pagination import CursorPagination
from rest_framework.utils.urls import remove_query_param, replace_query_param


class ForumCursorPagination(CursorPagination):
    page_size = 20
    max_page_size = 100
    page_size_query_param = "page_size"
    # DRF accepts a field name or a sequence of them; declared wide here so
    # the subclasses' tuple orderings check against it.
    ordering: str | Sequence[str] = "-id"  # stable, unique cursor ordering


class ForumImageCursorPagination(ForumCursorPagination):
    # "My forum images" reuse list (personal-library view onto the forum's
    # image collection) reads as a thumbnail grid, not a feed — a slightly
    # larger page than the ForumCursorPagination default (20) suits that.
    page_size = 24


class _KeysetCursor(NamedTuple):
    reverse: bool
    # One value per ordering field, in ordering order; None on the first
    # page of a direction (no position yet).
    position: tuple[Any, ...] | None


class _OrderField(NamedTuple):
    name: str
    descending: bool
    nullable: bool
    model_field: Any


class TopicCursorPagination(ForumCursorPagination):
    """Keyset pagination over the FULL ordering (F101).

    DRF's CursorPagination keys its position on the FIRST ordering field only.
    Every topic ordering starts with -is_pinned, so DRF paged the unpinned group
    by OFFSET from "is_pinned=False", capped by ``offset_cutoff``: past the cap
    ``next`` repeated the same page forever, and the deepest pages paid an
    OFFSET scan that long. Here the cursor carries the last row's value for
    EVERY ordering field (is_pinned, the sort key, the unique id tiebreak), and
    the next page is the rows strictly after it in that order — a WHERE, never
    an OFFSET, at any depth, in both directions.

    The response is DRF's (``next``/``previous``/``results``, the same
    ``cursor`` query parameter); only the opaque cursor value changed. A cursor
    from the old format, from another ``?sort=``, or tampered with is a 404
    "Invalid cursor", as DRF answers a bad cursor.

    NULLs: the orderings list a nullable field (last_post_at) and a live topic
    never has a NULL one (signals._refresh_topic_counters Coalesces it), but a
    NULL must still neither 500 nor drop rows. They sort LAST in every
    direction a client walks forward in (NULLS LAST, mirrored when walking
    back), and the keyset filter treats NULL as the greatest value, on every
    database.
    """

    # Board-list sort options exposed to the web ThreadListPage <select>. Keys
    # are the exact values the select sends as ?sort=; each ordering keeps
    # -is_pinned first (pinned topics stay on top) and ends in a unique id
    # tiebreak, which keeps the keyset position unique. "-post_count" is the UI
    # label for the model's reply_count field.
    # Scale note: only (board, -last_post_at) is indexed (Topic.Meta); the
    # created_at/view_count/reply_count sorts fall back to a sequential sort as a
    # board grows — an accepted tradeoff at current board sizes. Add composite
    # indexes when a board grows large, not speculatively now.
    ordering = ("-is_pinned", "-last_post_at", "-id")
    SORT_ORDERINGS = {
        "-last_activity_at": ("-is_pinned", "-last_post_at", "-id"),
        "-created_at": ("-is_pinned", "-created_at", "-id"),
        "created_at": ("-is_pinned", "created_at", "id"),
        "-view_count": ("-is_pinned", "-view_count", "-id"),
        "-post_count": ("-is_pinned", "-reply_count", "-id"),
    }

    def paginate_queryset(self, queryset, request, view=None):
        # The board the view resolved (TopicListView.get_queryset), so its
        # topics-per-page and default sort (todo 669) apply.
        self._board = getattr(view, "board", None)
        self.request = request
        self.page_size = self.get_page_size(request)
        if not self.page_size:
            return None

        self.base_url = request.build_absolute_uri()
        self.ordering = self.get_ordering(request, queryset, view)
        fields = self._order_fields(queryset.model)
        self.cursor = self.decode_cursor(request, fields)
        reverse = self.cursor is not None and self.cursor.reverse
        position = self.cursor.position if self.cursor is not None else None

        queryset = queryset.order_by(*self._order_by(fields, reverse))
        if position is not None:
            queryset = queryset.filter(self._after(fields, position, reverse))
        # One extra row tells whether another page follows in this direction.
        rows = list(queryset[: self.page_size + 1])
        has_more = len(rows) > self.page_size
        self.page = rows[: self.page_size]
        if reverse:
            # Fetched walking backwards: hand the page back in forward order.
            self.page.reverse()
            self.has_previous = has_more
            self.has_next = position is not None
        else:
            self.has_next = has_more
            self.has_previous = position is not None
        self._fields = fields
        if (self.has_previous or self.has_next) and self.template is not None:
            self.display_page_controls = True
        return self.page

    def get_page_size(self, request):
        # A forum's `topics_per_page` (todo 669) replaces the site default;
        # an explicit ?page_size= still wins. 0 = the site default.
        board = getattr(self, "_board", None)
        per_page = getattr(board, "topics_per_page", 0) or 0
        if per_page and self.page_size_query_param not in request.query_params:
            return min(per_page, self.max_page_size)
        return super().get_page_size(request)

    def get_ordering(self, request, queryset, view):
        # An unknown or blank ?sort= falls back to the forum's default sort
        # (todo 669), then the default ordering — a bad value is ignored,
        # never a 500. Every page of the list resolves the same way, so
        # `next`/`previous` links keep the order.
        sort = request.query_params.get("sort", "")
        if sort not in self.SORT_ORDERINGS:
            sort = getattr(getattr(view, "board", None), "default_sort", "") or ""
        return self.SORT_ORDERINGS.get(sort, self.ordering)

    def get_next_link(self):
        if not self.has_next:
            return None
        if not self.page:
            # A backward walk found nothing before its position: everything
            # from that position on is the first page.
            return remove_query_param(self.base_url, self.cursor_query_param)
        return self._link(reverse=False, row=self.page[-1])

    def get_previous_link(self):
        if not self.has_previous:
            return None
        if not self.page:
            # A forward walk found nothing after its position: everything up
            # to it is the last page (a backward cursor with no position).
            return self._link(reverse=True, row=None)
        return self._link(reverse=True, row=self.page[0])

    # -- the keyset ---------------------------------------------------------

    def _order_fields(self, model) -> list[_OrderField]:
        fields = []
        for entry in self.ordering:
            name = entry.lstrip("-")
            model_field = model._meta.get_field(name)
            fields.append(
                _OrderField(
                    name=model_field.attname,
                    descending=entry.startswith("-"),
                    nullable=model_field.null,
                    model_field=model_field,
                )
            )
        return fields

    @staticmethod
    def _order_by(fields, reverse):
        # NULLS LAST walking forward; walking back is the exact mirror.
        nulls = {"nulls_first": True} if reverse else {"nulls_last": True}
        return [
            (
                F(field.name).desc(**nulls)
                if field.descending != reverse
                else F(field.name).asc(**nulls)
            )
            for field in fields
        ]

    @staticmethod
    def _after(fields, position, reverse):
        """Rows strictly after ``position`` in the walk's order: the usual
        OR-chain (a > x) | (a = x & b > y) | ..., per-field direction, NULL as
        the greatest value."""
        condition = Q()
        equal_so_far = Q()
        for field, value in zip(fields, position):
            descending = field.descending != reverse
            lookup = "lt" if descending else "gt"
            # Forward walks put NULL last, backward walks put it first.
            if value is None:
                # Nothing is past NULL going forward; going back every
                # non-NULL value is.
                past = Q(**{f"{field.name}__isnull": False}) if reverse else None
                same = Q(**{f"{field.name}__isnull": True})
            else:
                past = Q(**{f"{field.name}__{lookup}": value})
                if field.nullable and not reverse:
                    past |= Q(**{f"{field.name}__isnull": True})
                same = Q(**{field.name: value})
            if past is not None:
                condition |= equal_so_far & past
            equal_so_far &= same
        return condition

    # -- the opaque cursor ----------------------------------------------------

    def _link(self, *, reverse, row):
        tokens: dict[str, Any] = {"s": list(self.ordering)}
        if reverse:
            tokens["r"] = 1
        if row is not None:
            tokens["p"] = [
                self._dump(getattr(row, field.name)) for field in self._fields
            ]
        encoded = b64encode(
            json.dumps(tokens, separators=(",", ":")).encode("ascii")
        ).decode("ascii")
        return replace_query_param(self.base_url, self.cursor_query_param, encoded)

    @staticmethod
    def _dump(value):
        if isinstance(value, datetime.datetime):
            # Microsecond precision, with its offset: round-trips exactly.
            return value.isoformat()
        return value

    def decode_cursor(self, request, fields=None):
        encoded = request.query_params.get(self.cursor_query_param)
        if encoded is None:
            return None
        try:
            tokens = json.loads(b64decode(encoded.encode("ascii"), validate=True))
            if not isinstance(tokens, dict) or tokens.get("s") != list(self.ordering):
                # Another sort's cursor (or a since-changed forum default
                # sort) would page by the wrong key.
                raise ValueError("cursor ordering mismatch")
            reverse = tokens.get("r", 0)
            if reverse not in (0, 1):
                raise ValueError("bad direction")
            raw = tokens.get("p")
            position = None
            if raw is not None:
                if not isinstance(raw, list) or len(raw) != len(fields or ()):
                    raise ValueError("bad position")
                position = tuple(
                    self._load(field, value) for field, value in zip(fields, raw)
                )
        except (
            TypeError,
            ValueError,
            OverflowError,  # json's Infinity, a date pushed past year 9999
            RecursionError,  # deeply nested JSON
            UnicodeError,
            binascii.Error,
            ValidationError,
            FieldDoesNotExist,
        ) as exc:
            raise NotFound(self.invalid_cursor_message) from exc
        return _KeysetCursor(reverse=bool(reverse), position=position)

    @staticmethod
    def _load(field, value):
        if value is None:
            if not field.nullable:
                raise ValueError("NULL position for a non-null field")
            return None
        if isinstance(value, (dict, list)):
            raise ValueError("bad position value")
        parsed = field.model_field.to_python(value)
        if parsed is None:
            raise ValueError("unparseable position value")
        if isinstance(parsed, datetime.datetime) and parsed.tzinfo is not None:
            # Python accepts UTC offsets up to +-23:59, Postgres only +-15:59:
            # sent as is, such a value is a DataError at query time (a 500).
            # In UTC it is plain; one shifted past year 1 or 9999 raises
            # OverflowError here, inside decode_cursor's 404.
            parsed = parsed.astimezone(datetime.timezone.utc)
        # The column's range (an id past the database integer, say) would
        # otherwise reach the database as a DataError: a 500.
        field.model_field.run_validators(parsed)
        return parsed


class PostCursorPagination(ForumCursorPagination):
    # Posts read oldest-first (Post.Meta.ordering = ["created_at"]); id is the
    # unique tiebreak that keeps the cursor deterministic when created_at ties.
    ordering = ("created_at", "id")


class MessageCursorPagination(ForumCursorPagination):
    # Messages within a conversation read NEWEST-first (todo 339): a chat
    # thread opens on its latest page and pages OLDER, so the first cursor
    # page is what an inbox shows and what marks the thread read. Clients
    # render each page reversed. (Message.Meta.ordering stays oldest-first for
    # in-process iteration; the cursor applies its own ordering.)
    ordering = ("-created_at", "-id")


class ConversationCursorPagination(ForumCursorPagination):
    # Inbox order: most recent activity first (Conversation.last_message_at,
    # bumped on every send — todo 339), id as the unique tiebreak. Matches
    # Conversation.Meta.ordering. CursorPagination always re-applies its OWN
    # `ordering` via queryset.order_by(*ordering), so this must be spelled
    # out here rather than inherited (review finding on the original
    # -created_at version).
    ordering = ("-last_message_at", "-id")


class BookmarkCursorPagination(ForumCursorPagination):
    # Most-recently-bookmarked-first (todo 283 / M2) — "come back to this",
    # not the topic's own activity, so this deliberately does NOT reuse
    # TopicCursorPagination's ordering. `bookmarked_at` is a per-request
    # annotation (api/bookmarks.py's TopicBookmarkListView.get_queryset), not
    # a model column — DRF's CursorPagination re-applies `ordering` via
    # `queryset.order_by(*ordering)` itself, so this name must match the
    # annotation exactly. `-id` (Topic.id, unique) is the tiebreak.
    ordering = ("-bookmarked_at", "-id")
