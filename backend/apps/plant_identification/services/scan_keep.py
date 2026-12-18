"""Keep a finished scan: the body of ``ScanViewSet.keep``, shared with the
My Plants action applier (``apps/garden_calendar/services/my_plants_actions.py``).

Lock order Plant -> ScanJob -> CareTask (``garden_calendar/services/my_plants.py``):
a re-scan's plant is locked before the decision UPDATE locks the job, the
order ``remove_plant`` takes them in, so the two cannot deadlock.
"""

from __future__ import annotations

import logging

from apps.garden_calendar.models import Plant
from apps.garden_calendar.services.my_plants import (
    apply_kept_diagnosis,
    plant_from_kept_scan,
)
from django.db import transaction
from django.utils import timezone

from ..scan_jobs import erase_scan
from ..scan_models import ScanJob

logger = logging.getLogger(__name__)


def keep_scan(job: ScanJob) -> bool | None:
    """Keep a finished scan. Keeping a kept scan again changes nothing.

    Returns True for a first keep, False when the scan was already kept, and
    None when it is not waiting for a decision (nothing is changed then).
    The caller has already checked that ``job`` belongs to the user.
    """
    # One transaction: a failure in the plant step rolls the keep back, so
    # the scan stays undecided and a retry starts clean.
    with transaction.atomic():
        if job.plant_id is not None:
            # A job's plant is set at create and never changes, so the
            # value already read is the one to lock.
            Plant.objects.select_for_update().filter(pk=job.plant_id).first()
        kept = ScanJob.objects.filter(
            pk=job.pk, decision="undecided", status__in=("done", "degraded")
        ).update(decision="kept", decided_at=timezone.now())
        if not kept:
            current = ScanJob.objects.get(pk=job.pk)
            already = current.decision == "kept" and current.status in (
                "done",
                "degraded",
            )
            if not already:
                return None
        else:
            logger.info("[SCAN] job=%s kept by user=%s", job.pk, job.user_id)
            # Local import: mirror_signals imports garden_calendar.tasks,
            # which (via the scan services) imports this module.
            from apps.garden_calendar.mirror_signals import (
                schedule_mirror_rebuild_for_scans,
            )

            # A queryset UPDATE sends no post_save: a kept re-scan moves from
            # the plant's pending re-scans to its health history.
            schedule_mirror_rebuild_for_scans([job.pk])
        apply_keep_to_plant(job, first_keep=bool(kept))
    return bool(kept)


def apply_keep_to_plant(job: ScanJob, first_keep: bool) -> None:
    """Create the My Plants record, or take the kept diagnosis as health.

    A repeat keep only repairs a missing plant, and re-applies the
    diagnosis only while the plant's health is no newer than this keep, so
    a replayed keep never overwrites a newer hand edit or re-scan.

    Lock order Plant -> ScanJob -> CareTask: ``keep_scan`` already holds the
    plant lock taken here (re-locking in the same transaction is a no-op),
    and a new plant's tasks are created after its job is locked.
    """
    job = ScanJob.objects.select_related("plant").get(pk=job.pk)
    if job.plant_id is None:
        plant_from_kept_scan(job)
        return
    # Lock the plant: a concurrent remove_plant cannot slip between the
    # read below and the write.
    plant = Plant.objects.select_for_update().get(pk=job.plant_id)
    if plant.is_active:
        if plant.owner_id != job.user_id:
            return
        stale = (
            plant.health_updated_at is None
            or job.decided_at is None
            or plant.health_updated_at < job.decided_at
        )
        if first_keep or stale:
            apply_kept_diagnosis(plant, job)
    else:
        # The plant was removed since this re-scan started: the keep
        # stands but changes nothing on the plant, and with no plant to
        # show it the scan's photos and result are erased.
        erase_scan(job.pk, "removed", from_decisions=("kept",))
