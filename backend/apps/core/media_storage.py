"""The storage for public media on Cloudflare R2 (``settings.STORAGES``)."""

from storages.backends.s3 import S3Storage


class PublicMediaStorage(S3Storage):
    """Public files are cached by Cloudflare for a year (``R2_CACHE_CONTROL``),
    and deleting one from the bucket leaves the cached copy reachable. So every
    deletion also records the file's public address for the purge sweep
    (``media_cache``). Every erasure path deletes through the storage, which is
    why this is done here.

    The address is recorded first: if that fails, this raises and the file is
    not deleted. Some callers only log that (Wagtail's image deletion does),
    and the file then stays, as it does when the bucket cannot be reached."""

    def delete(self, name: str) -> None:
        if self.custom_domain:
            from .models import MediaCachePurge

            address = self.url(name).removeprefix(f"{self.url_protocol}//")
            MediaCachePurge.objects.create(address=address)
        super().delete(name)
