"""Clear Cloudflare's cached copies of deleted public files.

``PublicMediaStorage`` records each deleted file's address as a
``MediaCachePurge`` row. ``sweep`` (beat, every minute) sends the addresses to
Cloudflare and deletes the rows only once it accepts them, so an outage or a
missing setting delays a purge but never loses it.
"""

import logging
from datetime import timedelta

import requests
from django.conf import settings
from django.core.cache import cache
from django.utils import timezone

from . import constants
from .models import MediaCachePurge

logger = logging.getLogger(__name__)


class PurgeError(Exception):
    """A purge Cloudflare did not accept. The text holds only an HTTP status or
    the class of a transport error: a ``requests`` exception can quote more."""


def enabled() -> bool:
    return bool(settings.CLOUDFLARE_ZONE_ID and settings.CLOUDFLARE_CACHE_PURGE_TOKEN)


def purge(addresses: list[str]) -> None:
    """Raises ``PurgeError`` unless Cloudflare accepted the request.

    By prefix, not by URL: that also clears copies cached for a request with an
    ``Origin`` header or a query string, which a purge by URL can leave."""
    error = None
    try:
        response = requests.post(
            constants.CLOUDFLARE_PURGE_URL.format(zone=settings.CLOUDFLARE_ZONE_ID),
            json={"prefixes": addresses},
            headers={
                "Authorization": f"Bearer {settings.CLOUDFLARE_CACHE_PURGE_TOKEN}"
            },
            timeout=constants.CLOUDFLARE_API_TIMEOUT_SECONDS,
        )
        if response.status_code != 200 or response.json().get("success") is not True:
            error = f"status={response.status_code}"
    except (requests.RequestException, ValueError) as exc:
        error = type(exc).__name__
    if error:
        # Outside the ``except``, so that no traceback carries the original.
        raise PurgeError(error)


def sweep() -> int:
    """Purge the waiting addresses, up to the free plan's rate limit. Returns
    how many were purged. Overlap-safe: purging twice does no harm."""
    problem = "" if enabled() else "not configured"
    purged = 0
    # A newer row's file may not be gone yet, and could be cached again.
    ready = MediaCachePurge.objects.filter(
        created_at__lte=timezone.now()
        - timedelta(seconds=constants.MEDIA_PURGE_DELAY_SECONDS)
    ).order_by("pk")
    for _ in range(constants.CLOUDFLARE_PURGE_REQUESTS_PER_RUN):
        rows = (
            []
            if problem
            else list(
                ready.values_list("pk", "address")[
                    : constants.CLOUDFLARE_PURGE_MAX_ADDRESSES
                ]
            )
        )
        if not rows:
            break
        try:
            purge([address for _, address in rows])
        except PurgeError as exc:
            problem = str(exc)
            logger.warning("[MEDIA] Cloudflare refused a cache purge: %s", problem)
            break
        MediaCachePurge.objects.filter(pk__in=[pk for pk, _ in rows]).delete()
        purged += len(rows)
    _alert_if_overdue(problem)
    return purged


def _alert_if_overdue(problem: str) -> None:
    """ERROR, at most hourly, when an address has waited over an hour."""
    overdue = MediaCachePurge.objects.filter(
        created_at__lte=timezone.now()
        - timedelta(seconds=constants.MEDIA_PURGE_ALERT_SECONDS)
    ).count()
    if overdue and cache.add(
        "media_cache:purge_overdue", 1, constants.MEDIA_PURGE_ALERT_SECONDS
    ):
        logger.error(
            "[MEDIA] %s deleted public file(s) may still be reachable in "
            "Cloudflare's cache (%s)",
            overdue,
            problem or "backlog",
        )
