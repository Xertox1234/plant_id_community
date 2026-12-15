"""F101: the board topic list pages past DRF's default offset_cutoff (1000).

TopicCursorPagination orders on -is_pinned first, so DRF keys the cursor
position on is_pinned and pages the unpinned group by OFFSET. DRF caps that
offset at offset_cutoff; with the default 1000, every `next` link past ~1000
unpinned topics decoded to the same offset and the client looped on one page.
"""

import datetime

import pytest
from django.contrib.auth import get_user_model
from django.utils import timezone
from rest_framework.test import APIClient
from wagtail_forum.api.pagination import TopicCursorPagination
from wagtail_forum.constants import TOPIC_LIST_OFFSET_CUTOFF
from wagtail_forum.models import Topic
from wagtail_forum.tests.factories import make_forum

User = get_user_model()
pytestmark = pytest.mark.urls("wagtail_forum.tests.api.urls")

DRF_DEFAULT_OFFSET_CUTOFF = 1000
PAGE_SIZE = 100  # the paginator's max_page_size: fewest requests for the walk
# Past the old cutoff by more than a page, so the old code repeats a page.
UNPINNED = DRF_DEFAULT_OFFSET_CUTOFF + 2 * PAGE_SIZE


def test_topic_list_offset_cutoff_is_the_named_constant():
    assert TopicCursorPagination.offset_cutoff == TOPIC_LIST_OFFSET_CUTOFF
    assert TOPIC_LIST_OFFSET_CUTOFF > DRF_DEFAULT_OFFSET_CUTOFF


@pytest.mark.django_db
def test_topic_list_pages_past_the_old_offset_cutoff():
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
            for i in range(UNPINNED)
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
    expected = UNPINNED + 1

    client = APIClient()
    url: str | None = f"/forum/boards/{board.slug}/topics/?page_size={PAGE_SIZE}"
    seen: list[str] = []
    # Bounded: a repeating `next` would otherwise loop forever.
    max_pages = expected // PAGE_SIZE + 2
    for _ in range(max_pages):
        if url is None:
            break
        resp = client.get(url)
        assert resp.status_code == 200
        seen.extend(row["slug"] for row in resp.data["results"])
        url = resp.data["next"]
    assert url is None, "paging never ended: `next` kept returning a page"

    assert seen[0] == "pinned"  # pinned still sorts first
    assert len(seen) == len(set(seen)), "a page repeated"
    assert len(seen) == expected
    # Unpinned topics in activity order all the way down.
    assert seen[1:] == [f"t{i}" for i in range(UNPINNED)]
