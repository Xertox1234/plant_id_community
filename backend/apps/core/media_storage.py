"""The storage for public media on Cloudflare R2 (``settings.STORAGES``)."""

import logging

from celery.exceptions import SoftTimeLimitExceeded
from storages.backends.s3 import S3Storage

logger = logging.getLogger(__name__)


class PublicMediaStorage(S3Storage):
    """Public files are cached by Cloudflare for a year (``R2_CACHE_CONTROL``),
    and deleting one from the bucket leaves the cached copy reachable. So every
    deletion also purges the file's public address. Every erasure path deletes
    through the storage, which is why this is done here."""

    def delete(self, name: str) -> None:
        super().delete(name)
        if self.custom_domain:
            _enqueue_purge(self.url(name))


def _enqueue_purge(url: str) -> None:
    from .notification_ops import log_broker_failure
    from .tasks import purge_media_url

    try:
        purge_media_url.delay(url)
    except SoftTimeLimitExceeded:
        raise
    except Exception:
        # The file is gone already, so the deletion must not fail now.
        log_broker_failure(logger, "[MEDIA] failed to enqueue a cache purge")
