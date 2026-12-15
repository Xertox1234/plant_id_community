"""The forum index's unread marks read only the topics newer than the
viewer's read floor, not every live topic of the forum (audit 2026-11-24
F105).

`has_unread` (every forum) and `unread_count` (tracked and watched forums)
are correlated subqueries inside the index's one SELECT, so a query-count pin
cannot see what they cost. These tests seed a forum whose topics are all
older than the member's "mark all read" watermark, run EXPLAIN ANALYZE on
the annotated forum queryset, and bound how many topic rows Postgres read.
"""

from datetime import timedelta

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.utils import timezone
from wagtail_forum.api.views import _annotate_forum_has_unread, _annotate_forum_watch
from wagtail_forum.models import (
    Forum,
    ForumProfile,
    ForumSubscription,
    ForumWatchLevel,
    Topic,
)
from wagtail_forum.tests.factories import make_forum
from wagtail_forum.tests.test_index_plans import _rows_read

User = get_user_model()

SEEDED = 4000
# An index range scan reads the few topics past the watermark; a scan of the
# forum's history reads SEEDED.
MAX_ROWS_READ = 200


def _seed_read_forum():
    """A forum with SEEDED topics, all older than the member's watermark,
    plus 3 newer ones, and the member, who watches it."""
    board = make_forum()
    member = User.objects.create_user(username="member")
    now = timezone.now()
    ForumProfile.objects.update_or_create(
        user=member, defaults={"read_watermark_at": now - timedelta(hours=1)}
    )
    old = now - timedelta(days=30)
    Topic.objects.bulk_create(
        [
            Topic(
                board=board,
                title=f"t{i}",
                slug=f"t{i}",
                last_post_at=old - timedelta(minutes=i),
            )
            for i in range(SEEDED)
        ]
        + [
            Topic(board=board, title=f"n{i}", slug=f"n{i}", last_post_at=now)
            for i in range(3)
        ]
    )
    ForumSubscription.objects.create(
        user=member, forum=board, level=ForumWatchLevel.WATCHING
    )
    with connection.cursor() as cursor:
        cursor.execute(f'ANALYZE "{Topic._meta.db_table}"')  # test-only table
    return board, member


@pytest.mark.django_db
def test_forum_has_unread_reads_only_topics_past_the_watermark():
    board, member = _seed_read_forum()
    qs = _annotate_forum_has_unread(Forum.objects.filter(pk=board.pk), member)

    assert qs.get().has_unread is True
    assert _rows_read(qs, Topic._meta.db_table) <= MAX_ROWS_READ


@pytest.mark.django_db
def test_forum_unread_count_reads_only_topics_past_the_watermark():
    board, member = _seed_read_forum()
    qs = _annotate_forum_watch(Forum.objects.filter(pk=board.pk), member)

    assert qs.get().unread_count == 3
    assert _rows_read(qs, Topic._meta.db_table) <= MAX_ROWS_READ
