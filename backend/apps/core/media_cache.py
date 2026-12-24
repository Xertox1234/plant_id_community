"""Clear Cloudflare's cached copy of a public media file."""

import requests
from django.conf import settings

from .constants import CLOUDFLARE_API_TIMEOUT_SECONDS, CLOUDFLARE_PURGE_URL


class PurgeError(Exception):
    """A purge Cloudflare did not accept. The text holds only an HTTP status or
    the class of a transport error: a ``requests`` exception can quote more."""


def enabled() -> bool:
    return bool(settings.CLOUDFLARE_ZONE_ID and settings.CLOUDFLARE_CACHE_PURGE_TOKEN)


def purge(url: str) -> None:
    """Raises ``PurgeError`` unless Cloudflare accepted the request. A copy
    cached under the address with a query string added is not cleared."""
    error = None
    try:
        response = requests.post(
            CLOUDFLARE_PURGE_URL.format(zone=settings.CLOUDFLARE_ZONE_ID),
            json={"files": [url]},
            headers={
                "Authorization": f"Bearer {settings.CLOUDFLARE_CACHE_PURGE_TOKEN}"
            },
            timeout=CLOUDFLARE_API_TIMEOUT_SECONDS,
        )
        if response.status_code != 200 or response.json().get("success") is not True:
            error = f"status={response.status_code}"
    except (requests.RequestException, ValueError) as exc:
        error = type(exc).__name__
    if error:
        # Outside the ``except``, so that no traceback carries the original.
        raise PurgeError(error)
