"""A forum's top contributors (`boards/<slug>/contributors/`)."""

import pytest
from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
from django.core.cache import cache
from django.db import connection
from django.test.utils import CaptureQueriesContext
from rest_framework.test import APIClient
from wagtail_forum.api import contributors
from wagtail_forum.models import Post, Topic, UserBlock, UserMute
from wagtail_forum.tests.factories import hide_forum, make_forum

User = get_user_model()
pytestmark = pytest.mark.urls("wagtail_forum.tests.api.urls")
# An obviously fake test value.
PASSWORD = "fake-test-password-f104"  # pragma: allowlist secret


@pytest.fixture(autouse=True)
def _clear_cache():
    # The ranking is cached per forum (F104), and test forums reuse pks.
    cache.clear()
    yield
    cache.clear()


def _user(name, **kwargs):
    return User.objects.create_user(username=name, **kwargs)


def _topic(board, author, slug, *, live=True):
    topic = Topic.objects.create(
        board=board, title="T", slug=slug, author=author, live=live
    )
    Post.objects.create(topic=topic, author=author, is_opening_post=True, live=live)
    return topic


def _reply(topic, author, n=1, *, live=True):
    for _ in range(n):
        Post.objects.create(topic=topic, author=author, live=live)


def _names(resp):
    return [(row["username"], row["post_count"]) for row in resp.data["results"]]


@pytest.mark.django_db
def test_ranks_members_by_live_posts_in_this_forum_only():
    board = make_forum(name="General", slug="contrib")
    other = make_forum(name="Other", slug="contrib-other")
    ana, ben, cy = _user("ana"), _user("ben"), _user("cy")
    topic = _topic(board, ana, "c-1")  # ana: 1
    _reply(topic, ben, 3)  # ben: 3
    _reply(topic, ana, 1)  # ana: 2
    # None of these count: another forum, a non-live reply, a non-live topic.
    _reply(_topic(other, cy, "c-other"), cy, 5)
    _reply(topic, cy, 2, live=False)
    _reply(_topic(board, cy, "c-hidden", live=False), cy, 4, live=False)

    resp = APIClient().get("/forum/boards/contrib/contributors/")

    assert resp.status_code == 200
    assert _names(resp) == [("ben", 3), ("ana", 2)]
    # The unified author object, plus the count.
    assert {"username", "display_name", "avatar", "post_count"} <= set(
        resp.data["results"][0]
    )


@pytest.mark.django_db
def test_caps_at_the_limit_and_breaks_ties_stably(settings):
    settings.WAGTAILFORUM_BOARD_CONTRIBUTORS_LIMIT = 2
    board = make_forum(name="General", slug="contrib-cap")
    first, second, third = _user("tie-a"), _user("tie-b"), _user("tie-c")
    topic = _topic(board, first, "cap-1")
    _reply(topic, second, 1)
    _reply(topic, third, 1)

    resp = APIClient().get("/forum/boards/contrib-cap/contributors/")

    # All three have one post: the two lowest user ids, in id order.
    assert _names(resp) == [("tie-a", 1), ("tie-b", 1)]


@pytest.mark.django_db
def test_leaves_out_deactivated_and_deleted_authors():
    board = make_forum(name="General", slug="contrib-gone")
    kept, inactive, gone = _user("kept"), _user("inactive"), _user("gone")
    topic = _topic(board, kept, "gone-1")
    _reply(topic, inactive, 3)
    _reply(topic, gone, 3)
    User.objects.filter(pk=inactive.pk).update(is_active=False)
    Post.objects.filter(author=gone).update(author=None)

    resp = APIClient().get("/forum/boards/contrib-gone/contributors/")

    assert _names(resp) == [("kept", 1)]


@pytest.mark.django_db
def test_an_empty_forum_has_no_contributors():
    make_forum(name="General", slug="contrib-empty")

    resp = APIClient().get("/forum/boards/contrib-empty/contributors/")

    assert resp.status_code == 200
    assert resp.data == {"results": []}


@pytest.mark.django_db
def test_an_unknown_forum_is_404():
    assert APIClient().get("/forum/boards/no-such/contributors/").status_code == 404


@pytest.mark.django_db
def test_hides_members_the_viewer_has_blocked():
    board = make_forum(name="General", slug="contrib-block")
    viewer, loud, quiet = _user("viewer"), _user("loud"), _user("quiet")
    topic = _topic(board, quiet, "block-1")
    _reply(topic, loud, 4)
    UserBlock.objects.create(blocker=viewer, blocked=loud)
    client = APIClient()
    client.force_authenticate(viewer)

    assert _names(client.get("/forum/boards/contrib-block/contributors/")) == [
        ("quiet", 1)
    ]
    # Another viewer still sees them.
    assert _names(APIClient().get("/forum/boards/contrib-block/contributors/"))[0] == (
        "loud",
        4,
    )


@pytest.mark.django_db
def test_query_count_does_not_grow_with_contributors():
    board = make_forum(name="General", slug="contrib-q")
    topic = _topic(board, _user("q-0"), "q-1")

    def count():
        cache.clear()  # both calls rank (a cache miss), not one from the cache
        with CaptureQueriesContext(connection) as ctx:
            resp = APIClient().get("/forum/boards/contrib-q/contributors/")
        assert resp.status_code == 200
        return len(ctx)

    one = count()
    for i in range(1, 4):
        _reply(topic, _user(f"q-{i}"), 1)
    assert count() == one


# --- F104: the per-forum cached ranking ------------------------------------


def _ranked_board(slug, sizes):
    """A forum whose members `name` have `n` live posts each (one topic)."""
    board = make_forum(name="General", slug=slug)
    members = {name: _user(f"{slug}-{name}") for name in sizes}
    first = next(iter(sizes))
    topic = _topic(board, members[first], f"{slug}-1")
    for name, n in sizes.items():
        _reply(topic, members[name], n - (1 if name == first else 0))
    return board, topic, members


def _get(client, board):
    with CaptureQueriesContext(connection) as ctx:
        resp = client.get(f"/forum/boards/{board.slug}/contributors/")
    ranking_queries = [
        q["sql"] for q in ctx.captured_queries if "GROUP BY" in q["sql"].upper()
    ]
    return resp, len(ctx), ranking_queries


def _viewer(name, *, blocks=(), mutes=()):
    viewer = _user(name)
    for member in blocks:
        UserBlock.objects.create(blocker=viewer, blocked=member)
    for member in mutes:
        UserMute.objects.create(muter=viewer, muted=member)
    client = APIClient()
    client.force_authenticate(viewer)
    return client


@pytest.mark.django_db
def test_a_cache_hit_skips_the_ranking_query():
    board, topic, members = _ranked_board("hit", {"a": 3, "b": 2})

    miss, miss_count, miss_ranking = _get(APIClient(), board)
    hit, hit_count, hit_ranking = _get(APIClient(), board)

    assert len(miss_ranking) == 1
    assert hit_ranking == []
    assert hit_count == miss_count - 1
    assert hit.data == miss.data
    # It is the cached ranking: a new post shows only after the TTL.
    _reply(topic, members["b"], 5)
    assert _names(APIClient().get("/forum/boards/hit/contributors/")) == [
        ("hit-a", 3),
        ("hit-b", 2),
    ]


@pytest.mark.django_db
def test_cache_seconds_zero_ranks_on_every_request(settings):
    settings.WAGTAILFORUM_BOARD_CONTRIBUTORS_CACHE_SECONDS = 0
    board, topic, members = _ranked_board("nocache", {"a": 3, "b": 2})

    _, _, first = _get(APIClient(), board)
    _reply(topic, members["b"], 5)
    resp, _, second = _get(APIClient(), board)

    assert len(first) == len(second) == 1
    assert _names(resp) == [("nocache-b", 7), ("nocache-a", 3)]


@pytest.mark.django_db
def test_an_empty_ranking_is_cached_too():
    board = make_forum(name="General", slug="empty-cached")
    _get(APIClient(), board)
    resp, _, ranking = _get(APIClient(), board)
    assert ranking == []
    assert resp.data == {"results": []}


@pytest.mark.django_db
@pytest.mark.parametrize("viewer_kind", ["anonymous", "no_blocks", "blocks"])
def test_the_cached_response_matches_the_uncached_one(settings, viewer_kind):
    board, _, members = _ranked_board(
        f"same-{viewer_kind}", {"a": 6, "b": 5, "c": 4, "d": 3, "e": 2, "f": 1}
    )

    if viewer_kind == "anonymous":
        client = APIClient()
    elif viewer_kind == "no_blocks":
        client = _viewer(f"v-{viewer_kind}")
    else:
        client = _viewer(
            f"v-{viewer_kind}", blocks=[members["a"]], mutes=[members["c"]]
        )

    settings.WAGTAILFORUM_BOARD_CONTRIBUTORS_CACHE_SECONDS = 0
    uncached = client.get(f"/forum/boards/{board.slug}/contributors/").data
    settings.WAGTAILFORUM_BOARD_CONTRIBUTORS_CACHE_SECONDS = 300
    _get(APIClient(), board)  # warmed by somebody else
    cached, _, ranking = _get(client, board)

    assert ranking == []
    assert cached.data == uncached
    # Six members, LIMIT 5; the blocking viewer hides two of them.
    assert len(uncached["results"]) == (4 if viewer_kind == "blocks" else 5)


@pytest.mark.django_db
def test_blocks_and_mutes_still_apply_on_a_cache_hit():
    board, _, members = _ranked_board("hit-block", {"a": 3, "b": 2, "c": 1})
    _get(APIClient(), board)  # anonymous warms the cache with everyone

    resp, _, ranking = _get(
        _viewer("hider", blocks=[members["a"]], mutes=[members["c"]]), board
    )

    assert ranking == []
    assert _names(resp) == [("hit-block-b", 2)]


@pytest.mark.django_db
def test_a_member_deactivated_after_caching_is_dropped():
    board, _, members = _ranked_board("hit-gone", {"a": 3, "b": 2})
    _get(APIClient(), board)
    User.objects.filter(pk=members["a"].pk).update(is_active=False)

    resp, _, ranking = _get(APIClient(), board)

    assert ranking == []
    assert _names(resp) == [("hit-gone-b", 2)]


@pytest.mark.django_db
def test_hiding_more_than_the_headroom_falls_back_to_the_exact_ranking(
    settings, monkeypatch
):
    settings.WAGTAILFORUM_BOARD_CONTRIBUTORS_LIMIT = 2
    monkeypatch.setattr(contributors, "BOARD_CONTRIBUTORS_CACHE_HEADROOM", 1)
    board, _, members = _ranked_board("fallback", {"a": 4, "b": 3, "c": 2, "d": 1})
    _get(APIClient(), board)  # caches a, b, c (limit 2 + headroom 1)

    resp, _, ranking = _get(
        _viewer("picky", blocks=[members["a"], members["b"]]), board
    )

    # d ranks past the cached cap, so only the exact query finds it.
    assert len(ranking) == 1
    assert _names(resp) == [("fallback-c", 2), ("fallback-d", 1)]


@pytest.mark.django_db
def test_a_hidden_forum_is_still_404_with_a_warm_cache():
    board, _, _ = _ranked_board("warm-hidden", {"a": 2})
    assert _get(APIClient(), board)[0].status_code == 200

    hide_forum(board)

    assert _get(APIClient(), board)[0].status_code == 404


@pytest.mark.django_db
def test_a_locked_forum_is_still_403_with_a_warm_cache():
    board, _, _ = _ranked_board("warm-locked", {"a": 2})
    assert _get(APIClient(), board)[0].status_code == 200

    board.password_hash = make_password(PASSWORD)
    board.save(update_fields=["password_hash"])

    resp = _get(APIClient(), board)[0]
    assert resp.status_code == 403
    assert resp.json()["code"] == "forum_locked"
