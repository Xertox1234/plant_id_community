"""The "Active now" rail reads a window of each topic's newest replies for
its repliers, not every reply the page's topics ever had (audit 2026-11-24
F104).

The repliers are one query whatever the page size, so a query-count pin
cannot see that the query aggregated every reply. This test seeds busy
topics, captures the SQL the real endpoint runs, EXPLAIN ANALYZEs each post
query and bounds the post rows Postgres read.
"""

import json

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from rest_framework.test import APIClient
from wagtail_forum.conf import get_setting
from wagtail_forum.models import Post, Topic, UserBlock
from wagtail_forum.tests.factories import make_forum
from wagtail_forum.tests.test_index_plans import _rows_read

User = get_user_model()
pytestmark = pytest.mark.urls("wagtail_forum.tests.api.urls")

TOPICS = 20
# Busy enough that the planner reads the (topic, created_at) index backward.
# On a small table it prefers the topic FK index plus a top-N sort, which
# reads every reply: measured at 200 replies a topic (guest) and 1000 (a
# member with a block), so shrinking this makes the bound fail.
REPLIES_PER_TOPIC = 3000
POST_TABLE = Post._meta.db_table


def _explain_rows_read(sql, params, table):
    """`_rows_read` for raw SQL the endpoint ran."""

    class _Raw:
        def explain(self, **_):
            with connection.cursor() as cursor:
                cursor.execute(f"EXPLAIN (ANALYZE, FORMAT JSON) {sql}", params)
                plan = cursor.fetchone()[0]
            return plan if isinstance(plan, str) else json.dumps(plan)

    return _rows_read(_Raw(), table)


@pytest.mark.django_db
def test_recent_rail_repliers_read_a_window_of_replies():
    board = make_forum(name="General", slug="busy")
    authors = [User.objects.create_user(username=f"r{i}") for i in range(5)]
    now = timezone.now()
    topics = Topic.objects.bulk_create(
        [
            Topic(board=board, title=f"t{i}", slug=f"t{i}", last_post_at=now)
            for i in range(TOPICS)
        ]
    )
    Post.objects.bulk_create(
        [Post(topic=t, author=authors[0], is_opening_post=True) for t in topics]
        + [
            Post(topic=t, author=authors[n % len(authors)])
            for t in topics
            for n in range(REPLIES_PER_TOPIC)
        ]
    )
    with connection.cursor() as cursor:
        # Distinct times, newest = highest id, as a real thread has.
        cursor.execute(
            f"UPDATE \"{POST_TABLE}\" SET created_at = %s + id * interval '1 second'",
            [now],
        )
        cursor.execute(f'ANALYZE "{POST_TABLE}"')  # test-only, fixed model table

    # A signed-in member, who is served per request (guests share a cached
    # page) and whose block runs inside every topic's window.
    viewer = User.objects.create_user(username="viewer")
    UserBlock.objects.create(blocker=viewer, blocked=authors[4])
    client = APIClient()
    client.force_authenticate(viewer)

    with CaptureQueriesContext(connection) as ctx:
        resp = client.get(f"/forum/topics/recent/?limit={TOPICS}")
    assert resp.status_code == 200
    # Every topic still lists its capped repliers, newest first, without the
    # blocked r4.
    cap = get_setting("RECENT_TOPICS_REPLIERS")
    for row in resp.data["results"]:
        assert [r["username"] for r in row["repliers"]] == ["r3", "r2", "r1"][:cap]

    replier_queries = [
        q
        for q in ctx.captured_queries
        if f'FROM "{POST_TABLE}"' in q["sql"] and '"body"' not in q["sql"]
    ]
    assert replier_queries
    # Re-run each with the same params: captured SQL is already interpolated.
    read = sum(_explain_rows_read(q["sql"], None, POST_TABLE) for q in replier_queries)
    # A window of each topic's newest replies, not TOPICS * REPLIES_PER_TOPIC.
    # Twice the window: the blocked member's replies are read and filtered
    # on the way to it (a fifth of them here).
    assert read <= 2 * TOPICS * get_setting("RECENT_TOPICS_REPLIER_WINDOW")
