"""Erasing the events of a member whose account is being deleted.

An event goes for good, with its dates, replies, reports, cover and log
entries. One with an open report may be held first: taken down, but kept for
whoever decides the report, until ``erase_after``.
"""

import logging
from datetime import datetime

from django.contrib.auth.base_user import AbstractBaseUser
from django.db import transaction
from django.db.models import Exists, OuterRef, Q, QuerySet
from wagtail.images.models import AbstractImage
from wagtail.models import ModelLogEntry

from .covers import delete_unused_cover
from .models import Attendance, Event, EventReport
from .services import cancel_locked_event

logger = logging.getLogger("wagtail_events")


@transaction.atomic
def erase_user_events(user: AbstractBaseUser, *, hold_until: datetime | None) -> None:
    """Erase every event ``user`` hosts, and their replies to other events. Call
    it while the account still exists.

    A live event with a date still to come is cancelled first, which sends its
    one ``event_changed``. With ``hold_until``, an event with an open report is
    held until then instead of erased; ``release_held_events`` ends the hold.
    Calling it again sends nothing twice and extends no hold."""
    events = Event.objects.select_for_update().filter(host=user)  # type: ignore[misc]
    for event in events.order_by("pk"):
        if event.status == Event.LIVE:
            cancel_locked_event(event, actor=None)
        if hold_until is not None and _open_reports(event).exists():
            _hold(event, hold_until)
        else:
            _erase(event)
    Attendance.objects.filter(user=user).delete()  # type: ignore[misc]


def release_held_events(now: datetime, *, dry_run: bool = False) -> int:
    """Erase each held event whose time is up or whose reports are all decided,
    and return how many. Each goes in its own transaction: one that fails is
    logged and stays held, and the rest still go. A dry run only counts."""
    if dry_run:
        return _due(now).count()
    erased = 0
    # An error tracker reads the variables of every frame it is shown, and an
    # event prints as its title. So this frame holds ids only, never an event
    # or an error, and an error leaves without the frames it came from.
    for pk in list(_due(now).order_by("pk").values_list("pk", flat=True)):
        failure = ""
        try:
            erased += _release(pk, now)
        except Exception as error:
            failure = type(error).__name__
            # A worker's time limit ends the whole run, not this event. Matched
            # by name: the package does not import Celery.
            if failure == "SoftTimeLimitExceeded":
                raise error.with_traceback(None) from None
        if failure:
            logger.error("[ERASURE] held event %s could not be erased: %s", pk, failure)
    if erased:
        logger.info("[ERASURE] erased %s held events", erased)
    return erased


@transaction.atomic
def _release(pk: int, now: datetime) -> bool:
    """Erase one held event, unless it is no longer due."""
    event = Event.objects.select_for_update().filter(pk=pk).first()
    # Asked again now that nothing can change the answer.
    if event is None or not _due(now).filter(pk=pk).exists():
        return False
    _erase(event)
    return True


def _open_reports(event: Event | OuterRef) -> QuerySet[EventReport]:
    return EventReport.objects.filter(event=event, status=EventReport.OPEN)


def _due(now: datetime) -> QuerySet[Event]:
    return Event.objects.filter(erase_after__isnull=False).filter(
        Q(erase_after__lte=now) | ~Exists(_open_reports(OuterRef("pk")))
    )


def _hold(event: Event, until: datetime) -> None:
    # Who was coming is no part of a report.
    Attendance.objects.filter(event_date__event=event).delete()
    event.status = Event.REMOVED
    event.erase_after = event.erase_after or until
    event.save(update_fields=["status", "erase_after", "updated_at"])
    if event.cover is not None:
        # It goes with the event.
        _forget_uploader(event.cover)


def _erase(event: Event) -> None:
    cover = event.cover
    # Their label is the event's title.
    ModelLogEntry.objects.for_instance(event).delete()
    event.delete()
    if cover is not None and delete_unused_cover(
        cover, any_collection=event.erase_after is not None
    ):
        # Not when a draft could not be read: the host site then decides.
        _forget_uploader(cover)


def _forget_uploader(cover: AbstractImage) -> None:
    """The host site may delete a leaving member's uploads. This one is still
    needed, if only by a draft, which the site need not know about."""
    if cover.uploaded_by_user_id is not None:
        cover.uploaded_by_user = None
        cover.save(update_fields=["uploaded_by_user"])
