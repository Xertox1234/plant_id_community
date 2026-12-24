"""Deleting a public file also clears Cloudflare's cached copy of it."""

from unittest.mock import MagicMock, patch

import pytest
import requests
from apps.core import media_cache
from apps.core.media_storage import PublicMediaStorage
from apps.core.tasks import purge_media_url
from botocore.exceptions import ClientError
from celery.exceptions import Retry, SoftTimeLimitExceeded

URL = "https://media.example.com/original_images/a%20plant.jpg"


@pytest.fixture
def storage():
    storage = PublicMediaStorage(
        bucket_name="bucket", custom_domain="media.example.com", querystring_auth=False
    )
    storage._bucket = MagicMock()
    return storage


@pytest.fixture
def delay():
    with patch.object(purge_media_url, "delay") as delay:
        yield delay


@pytest.fixture
def configured(settings):
    settings.CLOUDFLARE_ZONE_ID = "zone"
    settings.CLOUDFLARE_CACHE_PURGE_TOKEN = "purge-token"  # pragma: allowlist secret


def answer(status=200, success=True):
    response = MagicMock(status_code=status)
    response.json.return_value = {"success": success}
    return response


# --- The storage --------------------------------------------------------------


def test_a_deleted_file_has_its_public_address_purged(storage, delay):
    delay.side_effect = lambda url: storage.bucket.Object().delete.assert_called_once()
    storage.delete("original_images/a plant.jpg")
    delay.assert_called_once_with(URL)


def test_a_file_that_could_not_be_deleted_is_not_purged(storage, delay):
    error = {"ResponseMetadata": {"HTTPStatusCode": 500}, "Error": {}}
    storage.bucket.Object().delete.side_effect = ClientError(error, "DeleteObject")
    with pytest.raises(ClientError):
        storage.delete("a.jpg")
    delay.assert_not_called()


def test_a_file_already_gone_is_still_purged(storage, delay):
    error = {"ResponseMetadata": {"HTTPStatusCode": 404}, "Error": {}}
    storage.bucket.Object().delete.side_effect = ClientError(error, "DeleteObject")
    storage.delete("a.jpg")
    delay.assert_called_once_with("https://media.example.com/a.jpg")


def test_a_storage_without_a_public_domain_purges_nothing(delay):
    storage = PublicMediaStorage(bucket_name="bucket")
    storage._bucket = MagicMock()
    storage.delete("a.jpg")
    delay.assert_not_called()


def test_a_broker_failure_does_not_break_the_deletion(storage, delay, caplog):
    delay.side_effect = ConnectionError("redis down")
    storage.delete("a.jpg")
    assert "failed to enqueue" in caplog.text


def test_a_time_limit_is_not_swallowed(storage, delay):
    delay.side_effect = SoftTimeLimitExceeded()
    with pytest.raises(SoftTimeLimitExceeded):
        storage.delete("a.jpg")


# --- The call to Cloudflare ---------------------------------------------------


def test_the_request_names_the_url_and_the_zone(configured):
    with patch.object(media_cache.requests, "post", return_value=answer()) as post:
        purge_media_url(URL)
    (endpoint,), kwargs = post.call_args
    assert endpoint == "https://api.cloudflare.com/client/v4/zones/zone/purge_cache"
    assert kwargs["json"] == {"files": [URL]}
    assert kwargs["headers"]["Authorization"] == "Bearer purge-token"
    assert kwargs["timeout"]


@pytest.mark.parametrize(
    "missing", ["CLOUDFLARE_ZONE_ID", "CLOUDFLARE_CACHE_PURGE_TOKEN"]
)
def test_without_settings_it_warns_and_calls_nothing(
    configured, settings, missing, caplog
):
    setattr(settings, missing, "")
    with patch.object(media_cache.requests, "post") as post:
        purge_media_url(URL)
    post.assert_not_called()
    assert "not configured" in caplog.text


@pytest.mark.parametrize(
    "result",
    [
        answer(status=429),
        answer(status=500),
        answer(status=403),
        answer(success=False),
        requests.ConnectionError("https://api.cloudflare.com/?token=x"),
    ],
)
def test_a_refusal_is_retried_and_never_quotes_the_response(configured, result):
    with (
        patch.object(media_cache.requests, "post", side_effect=[result]),
        patch.object(purge_media_url, "retry", side_effect=Retry()) as retry,
        pytest.raises(Retry),
    ):
        purge_media_url(URL)
    exc = retry.call_args.kwargs["exc"]
    assert isinstance(exc, media_cache.PurgeError)
    assert "token" not in str(exc)


def test_retries_go_on_for_hours_but_each_waits_under_the_redelivery_time():
    assert purge_media_url.max_retries == 10
    assert purge_media_url.retry_backoff == 60
    assert purge_media_url.retry_backoff_max == 1800
