"""Deleting a public file also clears Cloudflare's cached copies of it."""

from datetime import timedelta
from unittest.mock import MagicMock, patch

import pytest
import requests
from apps.core import media_cache
from apps.core.media_storage import PublicMediaStorage
from apps.core.models import MediaCachePurge
from apps.core.tasks import purge_deleted_media
from botocore.exceptions import ClientError
from django.conf import settings as django_settings
from django.core.cache import cache
from django.db import DatabaseError
from django.utils import timezone
from plant_community_backend.sentry_config import PRIVATE_MODULES

pytestmark = pytest.mark.django_db


@pytest.fixture
def storage():
    storage = PublicMediaStorage(
        bucket_name="bucket", custom_domain="media.example.com", querystring_auth=False
    )
    storage._bucket = MagicMock()
    return storage


@pytest.fixture
def configured(settings):
    settings.CLOUDFLARE_ZONE_ID = "zone"
    settings.CLOUDFLARE_CACHE_PURGE_TOKEN = "purge-token"  # pragma: allowlist secret


@pytest.fixture
def post():
    cache.clear()
    with patch.object(media_cache.requests, "post", return_value=answer()) as post:
        yield post


def answer(status=200, success=True):
    response = MagicMock(status_code=status)
    response.json.return_value = {"success": success}
    return response


def waiting(count=1, minutes=15):
    created = timezone.now() - timedelta(minutes=minutes)
    MediaCachePurge.objects.bulk_create(
        MediaCachePurge(address=f"media.example.com/{n}.jpg", created_at=created)
        for n in range(count)
    )


# --- The storage --------------------------------------------------------------


def test_a_deleted_file_waits_to_be_purged_at_its_encoded_address(storage):
    storage.delete("original_images/a plant.jpg")
    storage.bucket.Object().delete.assert_called_once()
    assert MediaCachePurge.objects.get().address == (
        "media.example.com/original_images/a%20plant.jpg"
    )


def test_the_address_is_recorded_before_the_file_goes(storage):
    """If it cannot be recorded, the file stays and the caller sees an error."""
    with (
        patch.object(MediaCachePurge.objects, "create", side_effect=DatabaseError),
        pytest.raises(DatabaseError),
    ):
        storage.delete("a.jpg")
    storage.bucket.Object().delete.assert_not_called()


def test_a_file_already_gone_is_still_purged(storage):
    error = {"ResponseMetadata": {"HTTPStatusCode": 404}, "Error": {}}
    storage.bucket.Object().delete.side_effect = ClientError(error, "DeleteObject")
    storage.delete("a.jpg")
    assert MediaCachePurge.objects.count() == 1


def test_a_storage_without_a_public_domain_purges_nothing():
    storage = PublicMediaStorage(bucket_name="bucket")
    storage._bucket = MagicMock()
    storage.delete("a.jpg")
    assert not MediaCachePurge.objects.exists()


# --- The sweep ----------------------------------------------------------------


def test_the_sweep_purges_by_prefix_and_forgets_the_addresses(configured, post):
    waiting(2)
    purge_deleted_media()
    (endpoint,), kwargs = post.call_args
    assert endpoint == "https://api.cloudflare.com/client/v4/zones/zone/purge_cache"
    assert kwargs["json"] == {
        "prefixes": ["media.example.com/0.jpg", "media.example.com/1.jpg"]
    }
    assert kwargs["headers"]["Authorization"] == "Bearer purge-token"
    assert kwargs["timeout"]
    assert not MediaCachePurge.objects.exists()


def test_a_file_that_may_still_be_being_deleted_waits(configured, post):
    waiting(minutes=9)
    purge_deleted_media()
    post.assert_not_called()
    assert MediaCachePurge.objects.count() == 1


def test_a_run_stays_within_the_free_plans_limits(configured, post):
    waiting(501)
    purge_deleted_media()
    assert [len(c.kwargs["json"]["prefixes"]) for c in post.call_args_list] == [100] * 5
    assert MediaCachePurge.objects.count() == 1


def test_nothing_waiting_calls_nothing(configured, post):
    purge_deleted_media()
    post.assert_not_called()


@pytest.mark.parametrize(
    "result",
    [
        answer(status=429),
        answer(status=403),
        answer(success=False),
        requests.ConnectionError("https://api.cloudflare.com/?token=x"),
    ],
)
def test_a_refusal_keeps_the_addresses_and_stops_the_run(
    configured, post, result, caplog
):
    waiting(150)
    post.side_effect = [result]
    purge_deleted_media()
    assert MediaCachePurge.objects.count() == 150
    assert "token" not in caplog.text
    assert "media.example.com" not in caplog.text


@pytest.mark.parametrize(
    "missing", ["CLOUDFLARE_ZONE_ID", "CLOUDFLARE_CACHE_PURGE_TOKEN"]
)
def test_without_settings_the_addresses_wait(configured, settings, post, missing):
    setattr(settings, missing, "")
    waiting()
    purge_deleted_media()
    post.assert_not_called()
    assert MediaCachePurge.objects.count() == 1


def test_an_address_waiting_over_an_hour_raises_one_alert_an_hour(post, caplog):
    waiting(minutes=61)
    purge_deleted_media()
    purge_deleted_media()
    errors = [r for r in caplog.records if r.levelname == "ERROR"]
    assert len(errors) == 1
    assert "not configured" in errors[0].getMessage()


def test_a_short_wait_raises_no_alert(post, caplog):
    waiting(minutes=30)
    purge_deleted_media()
    assert not [r for r in caplog.records if r.levelname == "ERROR"]


def test_the_sweep_is_scheduled_every_minute():
    entry = django_settings.CELERY_BEAT_SCHEDULE["media-cache-purge"]
    assert entry["task"] == purge_deleted_media.name
    assert len(entry["schedule"].minute) == 60


def test_sentry_never_gets_the_addresses():
    assert {"apps.core.media_cache", "apps.core.media_storage"} <= set(PRIVATE_MODULES)
