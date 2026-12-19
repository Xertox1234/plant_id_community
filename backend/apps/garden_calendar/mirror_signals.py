"""Schedule a coalesced My Plants mirror rebuild when a user's plants change.

Every receiver funnels into ``schedule_mirror_rebuild``, which only enqueues
(after the transaction commits) and never talks to Firestore itself, so a
write path is never slowed or failed by the mirror.
"""

import logging
from typing import Any, Iterable, Optional
from uuid import UUID

from apps.plant_identification.scan_models import ScanJob
from celery.exceptions import CeleryError
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.db import OperationalError, transaction
from django.db.models.signals import post_delete, post_save
from django.dispatch import receiver
from kombu.exceptions import KombuError

from .constants import (
    MIRROR_DEBOUNCE_SECONDS,
    MIRROR_PENDING_KEY,
    MIRROR_PENDING_TTL_SECONDS,
)
from .models import CareLog, CareTask, GardenBed, Plant
from .tasks import rebuild_my_plants_mirror

logger = logging.getLogger(__name__)

_ENQUEUE_ERRORS = (OperationalError, CeleryError, KombuError, OSError)


def schedule_mirror_rebuild(user_id: int) -> None:
    """Enqueue one rebuild for the user once the current transaction commits.

    The first caller in a burst claims the pending key and enqueues; the rest
    find it taken. A cache or broker failure is logged and swallowed.
    """

    def _enqueue() -> None:
        key = MIRROR_PENDING_KEY.format(user_id=user_id)
        claimed = False
        try:
            if not cache.add(key, 1, MIRROR_PENDING_TTL_SECONDS):
                return
            claimed = True
            rebuild_my_plants_mirror.apply_async(
                args=[user_id], countdown=MIRROR_DEBOUNCE_SECONDS
            )
        except _ENQUEUE_ERRORS as exc:
            logger.error(
                "[CELERY] Could not enqueue My Plants mirror rebuild (user=%s): %s",
                user_id,
                exc,
            )
            if claimed:
                # Nothing was queued: free the key so the next change enqueues
                # instead of being dropped until the TTL runs out.
                try:
                    cache.delete(key)
                except _ENQUEUE_ERRORS as delete_exc:
                    logger.error(
                        "[CELERY] Could not free the My Plants mirror pending key "
                        "(user=%s): %s",
                        user_id,
                        delete_exc,
                    )

    transaction.on_commit(_enqueue)


def _has_mirror(user_id: int) -> bool:
    """True when the user has a Firebase uid, the only users with a mirror."""
    uid = (
        get_user_model()
        .objects.filter(pk=user_id)
        .values_list("firebase_uid", flat=True)
        .first()
    )
    return bool(uid)


def _schedule_for_plant_id(plant_id: Optional[UUID]) -> None:
    """Schedule for the owner of a houseplant (no bed); skip anything else.

    A plant already gone (cascade delete) is skipped: its own ``post_delete``
    schedules the rebuild.
    """
    if plant_id is None:
        return
    row = (
        Plant.objects.filter(pk=plant_id)
        .values_list("owner_id", "garden_bed_id")
        .first()
    )
    if row is None or row[1] is not None:
        return
    if _has_mirror(row[0]):
        schedule_mirror_rebuild(row[0])


def schedule_mirror_rebuild_for_scans(job_ids: Iterable[int]) -> None:
    """Schedule for the owners of these scans' houseplants.

    For scan changes made with a queryset ``.update()`` (finish, cancel, keep,
    erase), which send no ``post_save``. Call it after the UPDATE matched,
    inside the same transaction: the enqueue still waits for the commit.
    Scans linked to no plant schedule nothing.
    """
    plant_ids = set(
        ScanJob.objects.filter(pk__in=list(job_ids), plant__isnull=False).values_list(
            "plant_id", flat=True
        )
    )
    for plant_id in plant_ids:
        _schedule_for_plant_id(plant_id)


@receiver([post_save, post_delete], sender=Plant, dispatch_uid="mirror_plant")
def plant_changed(sender: Any, instance: Plant, **kwargs: Any) -> None:
    # No bed skip here: a plant moved into a bed must leave the mirror, and the
    # rebuild drops it (the queryset is bedless plants only).
    if _has_mirror(instance.owner_id):
        schedule_mirror_rebuild(instance.owner_id)


@receiver(post_delete, sender=GardenBed, dispatch_uid="mirror_garden_bed")
def garden_bed_deleted(sender: Any, instance: GardenBed, **kwargs: Any) -> None:
    """Deleting a bed SET_NULLs its plants by SQL UPDATE (no signal), turning
    them into bedless houseplants that now belong in the mirror."""
    if _has_mirror(instance.owner_id):
        schedule_mirror_rebuild(instance.owner_id)


@receiver([post_save, post_delete], sender=CareTask, dispatch_uid="mirror_care_task")
def care_task_changed(sender: Any, instance: CareTask, **kwargs: Any) -> None:
    _schedule_for_plant_id(instance.plant_id)


@receiver([post_save, post_delete], sender=CareLog, dispatch_uid="mirror_care_log")
def care_log_changed(sender: Any, instance: CareLog, **kwargs: Any) -> None:
    _schedule_for_plant_id(instance.plant_id)


@receiver(post_save, sender=ScanJob, dispatch_uid="mirror_scan_job")
def scan_job_changed(sender: Any, instance: ScanJob, **kwargs: Any) -> None:
    if instance.plant_id is None:
        return
    _schedule_for_plant_id(instance.plant_id)
