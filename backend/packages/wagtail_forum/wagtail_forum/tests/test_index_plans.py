"""The hot forum list queries read a page of rows, not the whole table (audit
2026-11-24 F103, F108).

A missing index costs no extra query, so a query-count pin cannot see it. These
tests seed a table where the rows the query wants are a small minority, run
EXPLAIN ANALYZE on the view's real queryset, and bound how many rows Postgres
had to read from that table: a sequential scan reads all of them, an index
scan reads about a page.
"""

import json
from datetime import timedelta

import pytest
from django.contrib.auth import get_user_model
from django.db import connection
from django.utils import timezone
from wagtail_forum.api.notifications import _visible_notifications
from wagtail_forum.api.views import _exclude_blocked_authors
from wagtail_forum.conf import get_setting
from wagtail_forum.models import ForumProfile, Notification

User = get_user_model()

SEEDED = 4000
# Generous: an index scan reads a page plus a few rows; a sequential scan
# reads SEEDED.
MAX_ROWS_READ = 200


def _rows_read(queryset, table):
    """Rows Postgres pulled from ``table`` while running ``queryset``."""
    plan = json.loads(queryset.explain(analyze=True, format="json"))
    total = 0

    def walk(node):
        nonlocal total
        if node.get("Relation Name") == table:
            loops = node.get("Actual Loops", 1)
            total += (
                node.get("Actual Rows", 0) + node.get("Rows Removed by Filter", 0)
            ) * loops
        for child in node.get("Plans", []):
            walk(child)

    walk(plan[0]["Plan"] if isinstance(plan, list) else plan["Plan"])
    return total


def _analyze(table):
    with connection.cursor() as cursor:
        cursor.execute(f'ANALYZE "{table}"')  # test-only, fixed model table


def _seed_profiles(**target_fields):
    """SEEDED plain members plus 10 whose fields match ``target_fields``."""
    users = User.objects.bulk_create(
        [User(username=f"seed{i}") for i in range(SEEDED + 10)]
    )
    profiles = [ForumProfile(user=u) for u in users[:SEEDED]] + [
        ForumProfile(user=u, **target_fields) for u in users[SEEDED:]
    ]
    ForumProfile.objects.bulk_create(profiles)
    _analyze(ForumProfile._meta.db_table)
    # The profile queries join the user table (user__is_active). Left alone,
    # its stats are whatever earlier committed tests left behind, which can
    # tip the planner into a sequential scan of profiles in a full-suite run.
    _analyze(User._meta.db_table)


@pytest.mark.django_db
def test_experts_rail_reads_a_page_of_profiles():
    _seed_profiles(trust_level=4, post_count=50)
    viewer = User.objects.create_user(username="viewer")
    qs = _exclude_blocked_authors(
        ForumProfile.objects.filter(
            trust_level__gte=get_setting("EXPERTS_MIN_TRUST_LEVEL"),
            user__is_active=True,
        ).select_related("user", "avatar"),
        viewer,
        author_field="user_id",
    ).order_by("-trust_level", "-post_count", "-id")[: get_setting("EXPERTS_LIMIT")]

    assert _rows_read(qs, ForumProfile._meta.db_table) <= MAX_ROWS_READ


@pytest.mark.django_db
def test_online_sample_reads_a_page_of_profiles():
    _seed_profiles(last_seen=timezone.now())
    viewer = User.objects.create_user(username="viewer")
    cutoff = timezone.now() - timedelta(minutes=5)
    qs = (
        _exclude_blocked_authors(
            ForumProfile.objects.filter(user__is_active=True).select_related(
                "user", "avatar"
            ),
            viewer,
            author_field="user_id",
        )
        .filter(last_seen__gte=cutoff)
        .order_by("-last_seen", "-pk")[: get_setting("COMMUNITY_ONLINE_SAMPLE")]
    )

    assert _rows_read(qs, ForumProfile._meta.db_table) <= MAX_ROWS_READ


@pytest.mark.django_db
def test_fcm_token_lookup_reads_one_profile():
    _seed_profiles(fcm_token="")
    target = ForumProfile.objects.order_by("pk").last()
    ForumProfile.objects.filter(pk=target.pk).update(fcm_token="tok-target")
    _analyze(ForumProfile._meta.db_table)
    # MeProfileSerializer.update: a token moves off any other profile.
    qs = ForumProfile.objects.filter(fcm_token="tok-target").exclude(pk=0)

    assert _rows_read(qs, ForumProfile._meta.db_table) <= MAX_ROWS_READ


@pytest.mark.django_db
def test_notification_list_reads_a_page_of_notifications():
    me = User.objects.create_user(username="me")
    other = User.objects.create_user(username="other")
    # A long-standing member: the first page is 21 of their SEEDED rows. With
    # no index in -id order, Postgres reads all of them and sorts.
    Notification.objects.bulk_create(
        [Notification(recipient=me, verb="reply") for _ in range(SEEDED)]
        + [Notification(recipient=other, verb="reply") for _ in range(SEEDED)]
    )
    _analyze(Notification._meta.db_table)
    # NotificationListView's queryset, ordered and sliced as the cursor
    # paginator does for its first page (page_size 20, plus one).
    qs = _visible_notifications(me).order_by("-id")[:21]

    assert _rows_read(qs, Notification._meta.db_table) <= MAX_ROWS_READ
