"""F101: the board topic list pages through every topic, at any depth.

TopicCursorPagination's orderings start with -is_pinned. DRF's own
CursorPagination keys its position on the FIRST ordering field, so it paged the
unpinned group by OFFSET from "is_pinned=False", capped by offset_cutoff: past
the cap every `next` link decoded to the same offset and the client looped on
one page. The paginator now carries the whole ordering in the cursor (keyset).

Most tests here shrink ``offset_cutoff`` to a few rows, so the old offset paging
would repeat a page on a board of a few dozen topics; the keyset paginator
never reads it.
"""

import datetime
import json
from base64 import b64encode

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from rest_framework.test import APIClient
from wagtail_forum.api.pagination import TopicCursorPagination
from wagtail_forum.models import Topic
from wagtail_forum.tests.factories import make_forum

User = get_user_model()
pytestmark = pytest.mark.urls("wagtail_forum.tests.api.urls")

DRF_DEFAULT_OFFSET_CUTOFF = 1000
BIG_PAGE_SIZE = 100  # the paginator's max_page_size: fewest requests for the walk
# Past the old cutoff by more than a page, so the old code repeats a page.
BIG_UNPINNED = DRF_DEFAULT_OFFSET_CUTOFF + 2 * BIG_PAGE_SIZE

PAGE_SIZE = 4
TINY_OFFSET_CUTOFF = 3  # far below the unpinned count, so offsets would cap
PINNED = 5  # a pinned group larger than a page
UNPINNED = 27
SORTS = sorted(TopicCursorPagination.SORT_ORDERINGS)


@pytest.fixture
def tiny_offset_cutoff(monkeypatch):
    # The pre-F101 paginator paged by offset and capped it here; the keyset
    # paginator must not care.
    monkeypatch.setattr(
        TopicCursorPagination, "offset_cutoff", TINY_OFFSET_CUTOFF, raising=False
    )


def _board_with_ties(slug="tied"):
    """PINNED pinned + UNPINNED unpinned topics whose sort keys tie in groups
    that straddle page boundaries, so only the id tiebreak orders them."""
    board = make_forum(name="Tied", slug=slug)
    author = User.objects.create_user(username=f"{slug}-author")
    base = timezone.now() - datetime.timedelta(days=30)
    topics = Topic.objects.bulk_create(
        [
            Topic(
                board=board,
                title=f"t{i}",
                slug=f"{slug}-t{i}",
                author=author,
                live=True,
                is_pinned=i < PINNED,
                # Groups of 3 tie on activity, 5 on views, 6 on replies.
                last_post_at=base + datetime.timedelta(hours=i // 3),
                view_count=(i // 5) % 4,
                reply_count=i // 6,
            )
            for i in range(PINNED + UNPINNED)
        ]
    )
    # auto_now_add ignores a given value; ties of 7 on creation time.
    for topic in topics:
        index = int(topic.title[1:])
        Topic.objects.filter(pk=topic.pk).update(
            created_at=base + datetime.timedelta(minutes=index // 7)
        )
    return board


def _expected(board, sort):
    """The sort's order, computed in Python (an oracle independent of the
    paginator's SQL): pinned first, then the sort key, then the id."""
    ordering = TopicCursorPagination.SORT_ORDERINGS[sort]
    rows = list(Topic.objects.filter(board=board, live=True))

    def key(topic):
        parts = []
        for entry in ordering:
            value = getattr(topic, entry.lstrip("-"))
            if isinstance(value, datetime.datetime):
                value = value.timestamp()
            value = int(value) if isinstance(value, bool) else value
            parts.append(-value if entry.startswith("-") else value)
        return parts

    return [t.slug for t in sorted(rows, key=key)]


def _first_url(board, sort):
    return f"/forum/boards/{board.slug}/topics/?sort={sort}&page_size={PAGE_SIZE}"


def _walk(client, url, link, *, max_pages):
    """Follow `link` ("next" or "previous") from `url`; the pages in walk
    order. Bounded: a repeating link would otherwise loop forever."""
    pages = []
    for _ in range(max_pages):
        if url is None:
            return pages
        resp = client.get(url)
        assert resp.status_code == 200, resp.data
        pages.append(
            {
                "slugs": [row["slug"] for row in resp.data["results"]],
                "next": resp.data["next"],
                "previous": resp.data["previous"],
            }
        )
        url = resp.data[link]
    raise AssertionError(f"paging never ended: `{link}` kept returning a page")


@pytest.mark.django_db
@pytest.mark.parametrize("sort", SORTS)
def test_every_sort_pages_forward_and_back_exactly_once(sort, tiny_offset_cutoff):
    board = _board_with_ties()
    expected = _expected(board, sort)
    client = APIClient()
    max_pages = len(expected) // PAGE_SIZE + 3

    forward = _walk(client, _first_url(board, sort), "next", max_pages=max_pages)
    seen = [slug for page in forward for slug in page["slugs"]]
    assert len(seen) == len(set(seen)), "a page repeated"
    assert seen == expected
    assert set(seen[:PINNED]) == {f"tied-t{i}" for i in range(PINNED)}  # pinned first
    assert forward[0]["previous"] is None
    assert all(len(page["slugs"]) == PAGE_SIZE for page in forward[:-1])

    # Back from the last page to the first: the same pages, in reverse.
    backward = _walk(client, forward[-1]["previous"], "previous", max_pages=max_pages)
    assert [page["slugs"] for page in reversed(backward)] == [
        page["slugs"] for page in forward[:-1]
    ]


@pytest.mark.django_db
def test_turning_around_mid_walk_returns_the_same_pages(tiny_offset_cutoff):
    board = _board_with_ties()
    client = APIClient()
    first = client.get(_first_url(board, "-view_count")).data
    second = client.get(first["next"]).data
    third = client.get(second["next"]).data

    back = client.get(third["previous"]).data
    assert [r["slug"] for r in back["results"]] == [
        r["slug"] for r in second["results"]
    ]
    again = client.get(back["next"]).data
    assert [r["slug"] for r in again["results"]] == [
        r["slug"] for r in third["results"]
    ]
    to_start = client.get(back["previous"]).data
    assert [r["slug"] for r in to_start["results"]] == [
        r["slug"] for r in first["results"]
    ]
    assert to_start["previous"] is None


@pytest.mark.django_db
def test_a_deep_page_costs_the_same_queries_as_the_first(tiny_offset_cutoff):
    board = _board_with_ties()
    client = APIClient()
    url = _first_url(board, "-last_activity_at")

    def queries(target):
        with CaptureQueriesContext(connection) as ctx:
            resp = client.get(target)
        assert resp.status_code == 200
        return len(ctx), resp.data["next"]

    first_count, url = queries(url)
    for _ in range(5):
        _, url = queries(url)
    deep_count, _ = queries(url)
    assert deep_count == first_count


@pytest.mark.django_db
def test_a_null_activity_time_neither_500s_nor_drops_a_topic(tiny_offset_cutoff):
    # Live topics never have a NULL last_post_at (the counter Coalesces it),
    # but a stray one must still page: it sorts last, in both directions.
    board = _board_with_ties(slug="nulls")
    Topic.objects.filter(slug__in=["nulls-t9", "nulls-t20"]).update(last_post_at=None)
    client = APIClient()
    total = PINNED + UNPINNED

    forward = _walk(
        client,
        _first_url(board, "-last_activity_at"),
        "next",
        max_pages=total // PAGE_SIZE + 3,
    )
    seen = [slug for page in forward for slug in page["slugs"]]
    assert len(seen) == total == len(set(seen))
    assert seen[-2:] == ["nulls-t20", "nulls-t9"]  # NULLs last, id tiebreak

    backward = _walk(
        client, forward[-1]["previous"], "previous", max_pages=total // PAGE_SIZE + 3
    )
    assert [page["slugs"] for page in reversed(backward)] == [
        page["slugs"] for page in forward[:-1]
    ]


def _cursor(payload):
    return b64encode(payload.encode("ascii")).decode("ascii")


@pytest.mark.django_db
@pytest.mark.parametrize(
    "cursor",
    [
        "not base64!",
        _cursor("o=5&p=False"),  # the pre-F101 DRF offset cursor
        _cursor("[]"),
        _cursor(json.dumps({"s": ["-is_pinned", "-last_post_at", "-id"], "p": [1]})),
        _cursor(
            json.dumps(
                {"s": ["-is_pinned", "-last_post_at", "-id"], "p": [True, "x", 1]}
            )
        ),
        _cursor(
            json.dumps(
                {"s": ["-is_pinned", "-last_post_at", "-id"], "p": [True, None, None]}
            )
        ),
        _cursor(json.dumps({"s": ["-is_pinned", "-last_post_at", "-id"], "r": 7})),
        # Values json accepts that no column holds.
        _cursor(
            '{"s":["-is_pinned","-last_post_at","-id"],'
            '"p":[true,"2026-01-01T00:00:00+00:00",Infinity]}'
        ),
        _cursor(
            '{"s":["-is_pinned","-last_post_at","-id"],'
            f'"p":[true,"2026-01-01T00:00:00+00:00",{10**30}]}}'
        ),
        _cursor("[" * 100_000),
        # UTC offsets Python accepts and Postgres does not, shifted out of range.
        _cursor(
            '{"s":["-is_pinned","-last_post_at","-id"],'
            '"p":[true,"0001-01-01T00:00:00+23:59",1]}'
        ),
        _cursor(
            '{"s":["-is_pinned","-last_post_at","-id"],'
            '"p":[true,"9999-12-31T23:59:59.999999-23:59",1]}'
        ),
    ],
    ids=lambda cursor: cursor[:24],
)
def test_a_bad_cursor_is_404_never_500(cursor):
    board = make_forum(name="Bad", slug="bad-cursor")
    resp = APIClient().get(f"/forum/boards/{board.slug}/topics/", {"cursor": cursor})
    assert resp.status_code == 404


@pytest.mark.django_db
def test_a_position_with_an_offset_postgres_refuses_is_not_a_500():
    # +20:00 parses in Python but is past Postgres's +-15:59 limit; the
    # cursor reads it in UTC, so the request is served, not a DataError.
    board = make_forum(name="Offset", slug="offset-cursor")
    cursor = _cursor(
        '{"s":["-is_pinned","-last_post_at","-id"],'
        '"p":[true,"2026-06-01T00:00:00+20:00",1]}'
    )
    resp = APIClient().get(f"/forum/boards/{board.slug}/topics/", {"cursor": cursor})
    assert resp.status_code == 200


@pytest.mark.django_db
def test_a_position_past_every_row_is_an_empty_page():
    # Well-formed, just beyond any real topic: no 500, nothing to show.
    board = make_forum(name="Far", slug="far-cursor")
    cursor = _cursor(
        '{"s":["-is_pinned","-last_post_at","-id"],'
        '"p":[false,"0001-01-01T00:00:00+00:00",1]}'
    )
    resp = APIClient().get(f"/forum/boards/{board.slug}/topics/", {"cursor": cursor})
    assert resp.status_code == 200
    assert resp.data["results"] == []


@pytest.mark.django_db
def test_a_cursor_from_another_sort_is_404(tiny_offset_cutoff):
    board = _board_with_ties()
    client = APIClient()
    next_url = client.get(_first_url(board, "-view_count")).data["next"]
    assert next_url is not None
    resp = client.get(next_url.replace("sort=-view_count", "sort=created_at"))
    assert resp.status_code == 404


@pytest.mark.django_db
def test_a_tag_filtered_list_pages_too(tiny_offset_cutoff):
    board = _board_with_ties()
    for topic in Topic.objects.filter(board=board):
        topic.tags.add("fern", "Fern")  # two Tag rows: the filter's DISTINCT path
    client = APIClient()
    expected = _expected(board, "-created_at")

    forward = _walk(
        client,
        f"/forum/boards/{board.slug}/topics/?tag=fern&sort=-created_at"
        f"&page_size={PAGE_SIZE}",
        "next",
        max_pages=len(expected) // PAGE_SIZE + 3,
    )
    assert [slug for page in forward for slug in page["slugs"]] == expected


@pytest.mark.django_db
def test_topic_list_pages_past_the_old_offset_cutoff():
    """The real DRF default cutoff, unpatched, on a board that size."""
    board = make_forum(name="Big", slug="big")
    author = User.objects.create_user(username="ada")
    now = timezone.now()
    Topic.objects.bulk_create(
        [
            Topic(
                board=board,
                title=f"t{i}",
                slug=f"t{i}",
                author=author,
                live=True,
                last_post_at=now - datetime.timedelta(seconds=i),
            )
            for i in range(BIG_UNPINNED)
        ]
        + [
            Topic(
                board=board,
                title="pinned",
                slug="pinned",
                author=author,
                live=True,
                is_pinned=True,
                last_post_at=now - datetime.timedelta(days=365),
            )
        ]
    )
    expected = BIG_UNPINNED + 1

    pages = _walk(
        APIClient(),
        f"/forum/boards/{board.slug}/topics/?page_size={BIG_PAGE_SIZE}",
        "next",
        max_pages=expected // BIG_PAGE_SIZE + 2,
    )
    seen = [slug for page in pages for slug in page["slugs"]]
    assert seen[0] == "pinned"  # pinned still sorts first
    assert len(seen) == len(set(seen)), "a page repeated"
    assert len(seen) == expected
    # Unpinned topics in activity order all the way down.
    assert seen[1:] == [f"t{i}" for i in range(BIG_UNPINNED)]


@pytest.mark.django_db
def test_a_page_emptied_by_deletes_links_back_to_real_pages(tiny_offset_cutoff):
    board = _board_with_ties()
    client = APIClient()
    first = client.get(_first_url(board, "-last_activity_at")).data
    second = client.get(first["next"]).data
    first_slugs = [r["slug"] for r in first["results"]]
    second_slugs = [r["slug"] for r in second["results"]]

    # Everything before page 2 is gone: walking back finds nothing, and its
    # `next` is the list's first page, which now starts at page 2.
    Topic.objects.filter(slug__in=first_slugs).delete()
    empty = client.get(second["previous"]).data
    assert empty["results"] == []
    assert empty["previous"] is None
    restart = client.get(empty["next"]).data
    assert [r["slug"] for r in restart["results"]] == second_slugs

    # Everything after page 2 is gone: walking on finds nothing, and its
    # `previous` is the list's last page, which now ends at page 2.
    Topic.objects.filter(board=board).exclude(slug__in=second_slugs).delete()
    empty = client.get(second["next"]).data
    assert empty["results"] == []
    assert empty["next"] is None
    last = client.get(empty["previous"]).data
    assert [r["slug"] for r in last["results"]] == second_slugs
