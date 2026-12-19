"""My Plants: one record per plant, seeded from its species' care profile.

Lock order (binding): within one transaction, row locks are taken
Plant -> ScanJob -> CareTask. Every write path here and the scan keep path
obey it, so a keep, a removal and an edit of the same plant cannot deadlock.
"""

from __future__ import annotations

import logging
from datetime import datetime, timedelta
from typing import Literal

from apps.plant_identification.constants import (
    FERTILIZING_DAYS_RANGE,
    WATERING_DAYS_RANGE,
)
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.scan_jobs import erase_scan
from apps.plant_identification.scan_models import ScanJob
from apps.plant_identification.tasks import generate_species_care_profile
from django.db import IntegrityError, transaction
from django.utils import timezone

from ..constants import (
    DEFAULT_WATERING_DAYS,
    MY_PLANTS_HAND_HEALTH,
    MY_PLANTS_LOG_CLOCK_SLACK,
    MY_PLANTS_LOG_DEDUP_SECONDS,
)
from ..models import CareLog, CareTask, Plant, PlantImage

logger = logging.getLogger(__name__)


class PlantGone(Exception):
    """The plant was removed, so nothing can be linked to it any more."""


class InvalidWateringDays(ValueError):
    """``watering_days`` is outside ``WATERING_DAYS_RANGE``."""


class InvalidFertilizingDays(ValueError):
    """``fertilizing_days`` is neither 0 nor inside ``FERTILIZING_DAYS_RANGE``."""


def _lock_active(plant: Plant) -> Plant:
    """Lock the plant row (the first lock of the order) and re-check it.

    Raises ``PlantGone`` when it was removed since the caller read it.
    """
    locked = Plant.objects.select_for_update().get(pk=plant.pk)
    if not locked.is_active:
        raise PlantGone(plant.pk)
    return locked


def my_plants_queryset(user):
    """The user's own, still-active plants that sit in no garden bed."""
    return Plant.objects.filter(owner=user, is_active=True, garden_bed__isnull=True)


def _pending(plant: Plant, task_type: str):
    return CareTask.objects.filter(
        plant=plant, task_type=task_type, completed=False, skipped=False
    )


def apply_profile_to_plants(species: PlantSpecies) -> int:
    """Push the species care profile onto every active, un-edited plant.

    Sets the pending recurring watering task's interval, and the recurring
    fertilizing one's (creating it when the profile has a feeding interval and
    the plant has no pending feeding at all; a one-off pending feeding is left
    as it is). Only My Plants plants (in no garden bed) are touched, and a
    plant whose owner edited the schedule is left alone. Returns the number
    of plants updated.

    Lock order Plant -> ScanJob -> CareTask: each plant row is locked, and
    re-checked (still active, in no bed, not owner-edited), before its tasks
    are touched. A plant the owner edited or removed after the candidates
    were read is skipped, so a late profile never overwrites an owner's edit.
    """
    profile = getattr(species, "care_profile", None)
    if profile is None:
        return 0

    updated = 0
    with transaction.atomic():
        candidates = list(
            Plant.objects.filter(
                plant_species=species,
                is_active=True,
                garden_bed__isnull=True,
                schedule_edited_by_owner=False,
            )
            .order_by("pk")  # a fixed lock order across concurrent applies
            .values_list("pk", flat=True)
        )
        for pk in candidates:
            plant = (
                Plant.objects.select_for_update()
                .filter(
                    pk=pk,
                    is_active=True,
                    garden_bed__isnull=True,
                    schedule_edited_by_owner=False,
                )
                .first()
            )
            if plant is None:
                continue
            changed = (
                _pending(plant, "watering")
                .filter(is_recurring=True)
                .update(recurrence_interval_days=profile.watering_days)
            )
            if profile.fertilizing_days:
                feeding = _pending(plant, "fertilizing")
                fed = feeding.filter(is_recurring=True).update(
                    recurrence_interval_days=profile.fertilizing_days,
                )
                if not fed and not feeding.exists():
                    CareTask.objects.create(
                        plant=plant,
                        created_by=plant.owner,
                        task_type="fertilizing",
                        title=f"Fertilize {plant.common_name}",
                        scheduled_date=timezone.now()
                        + timedelta(days=profile.fertilizing_days),
                        is_recurring=True,
                        recurrence_interval_days=profile.fertilizing_days,
                    )
                    fed = 1
                changed = changed or fed
            if changed:
                updated += 1
        # The mirror shows the profile and its day counts, so every owner of
        # this species is refreshed, edited schedules included. Queryset
        # .update() above fires no signal. Local import: mirror_signals imports
        # tasks, which import this package.
        from ..mirror_signals import schedule_mirror_rebuild

        owner_ids = (
            Plant.objects.filter(
                plant_species=species,
                is_active=True,
                garden_bed__isnull=True,
                owner__firebase_uid__isnull=False,
            )
            .exclude(owner__firebase_uid="")
            .values_list("owner_id", flat=True)
            .distinct()
        )
        for owner_id in owner_ids:
            schedule_mirror_rebuild(owner_id)
    return updated


def _create_task(
    plant: Plant, task_type: str, interval: int, *, start=None
) -> CareTask:
    label = "Water" if task_type == "watering" else "Fertilize"
    return CareTask.objects.create(
        plant=plant,
        created_by=plant.owner,
        task_type=task_type,
        title=f"{label} {plant.common_name}",
        scheduled_date=(start or timezone.now()) + timedelta(days=interval),
        is_recurring=True,
        recurrence_interval_days=interval,
    )


def seed_schedule(plant: Plant) -> None:
    """Give a new plant its recurring watering (and feeding) task.

    The species care profile sets the intervals; with none, watering is every
    7 days and there is no feeding task. Never duplicates a pending task.
    """
    with transaction.atomic():
        profile = None
        if plant.plant_species_id:
            profile = SpeciesCareProfile.objects.filter(
                species_id=plant.plant_species_id
            ).first()
        if not _pending(plant, "watering").exists():
            _create_task(
                plant,
                "watering",
                profile.watering_days if profile else DEFAULT_WATERING_DAYS,
            )
        if profile and profile.fertilizing_days:
            if not _pending(plant, "fertilizing").exists():
                _create_task(plant, "fertilizing", profile.fertilizing_days)


def apply_kept_diagnosis(plant: Plant, job: ScanJob) -> bool:
    """Take a kept, finished diagnosis as the plant's health.

    Only a ``diagnose`` scan that is ``done`` and ``kept`` with a healthy or
    found diagnosis counts; identify, degraded and unavailable ones never touch
    health. Called when the scan is kept, so a diagnosis kept after a hand
    change wins. Returns whether health changed.
    """
    if job.mode != "diagnose" or job.status != "done" or job.decision != "kept":
        return False
    diagnosis = (job.result or {}).get("diagnosis") or {}
    state = diagnosis.get("state")
    if state == "healthy":
        status, summary = "healthy", ""
    elif state == "found":
        status, summary = "fair", (diagnosis.get("name") or "")[:200]
    else:
        return False
    with transaction.atomic():
        plant.health_status = status
        plant.health_summary = summary
        plant.health_source = "scan"
        plant.health_updated_at = timezone.now()
        plant.save(
            update_fields=[
                "health_status",
                "health_summary",
                "health_source",
                "health_updated_at",
                "updated_at",
            ]
        )
    return True


def plant_from_kept_scan(job: ScanJob) -> Plant:
    """Create the My Plants record for a kept scan, once.

    Locks the job row, so a repeat call (a double tap, a retry) returns the
    plant the first one made instead of a second.
    """
    with transaction.atomic():
        job = ScanJob.objects.select_for_update().get(pk=job.pk)
        if job.plant_id:
            return Plant.objects.get(pk=job.plant_id)

        result = job.result or {}
        scientific = (result.get("scientific_name") or "").strip()
        common = (result.get("plant_name") or "").strip() or scientific or "My plant"
        species = None
        if scientific:
            species = PlantSpecies.objects.filter(
                scientific_name__iexact=scientific[:200]
            ).first()
            if species is None:
                try:
                    with transaction.atomic():
                        species = PlantSpecies.objects.create(
                            scientific_name=scientific[:200],
                            common_names=result.get("plant_name") or "",
                        )
                except IntegrityError:
                    # A concurrent keep created it between the lookup and here.
                    species = PlantSpecies.objects.filter(
                        scientific_name__iexact=scientific[:200]
                    ).first()
        plant = Plant.objects.create(
            owner=job.user,
            common_name=common[:200],
            scientific_name=scientific[:200],
            plant_species=species,
            # The owner's local day the scan was taken, not the UTC one.
            planted_date=job.local_date or job.created_at.date(),
        )
        job.plant = plant
        job.save(update_fields=["plant"])
        seed_schedule(plant)
        apply_kept_diagnosis(plant, job)
        if (
            species is not None
            and not SpeciesCareProfile.objects.filter(species=species).exists()
        ):
            species_id = species.id
            transaction.on_commit(lambda: _queue_care_profile(species_id))
        return plant


def create_plant(user, common_name: str, scientific_name: str = "") -> Plant:
    """Create a My Plants record by hand (the web "Add a plant" form).

    The species is looked up by ``scientific_name`` (case-insensitive) and
    linked when found. Unlike ``plant_from_kept_scan`` this never creates a
    ``PlantSpecies`` and never queues a care profile: a typed name is not a
    verified species. The name stays on the plant as its label either way.
    The schedule is seeded from the species profile when one exists, else
    watering every ``DEFAULT_WATERING_DAYS``.
    """
    scientific = (scientific_name or "").strip()[:200]
    species = None
    if scientific:
        species = PlantSpecies.objects.filter(
            scientific_name__iexact=scientific
        ).first()
    with transaction.atomic():
        plant = Plant.objects.create(
            owner=user,
            common_name=common_name.strip()[:200],
            scientific_name=scientific,
            plant_species=species,
            planted_date=timezone.localdate(),
        )
        seed_schedule(plant)
    return plant


def _queue_care_profile(species_id: int) -> None:
    """Queue the species' care profile. Best effort: a broker failure is
    logged and swallowed, never failing the keep that already committed."""
    try:
        generate_species_care_profile.delay(species_id)
    except Exception:
        logger.exception(
            "[CELERY] could not queue the care profile for species %s", species_id
        )


def set_health(plant: Plant, user, status: str) -> None:
    """The owner sets health by hand; the change is logged as an observation.

    Lock order Plant -> ScanJob -> CareTask: takes the plant row lock first
    (and only it). Raises ``PlantGone`` when the plant was removed meanwhile.
    """
    if status not in MY_PLANTS_HAND_HEALTH:
        raise ValueError(f"health status must be one of {MY_PLANTS_HAND_HEALTH}")
    with transaction.atomic():
        locked = _lock_active(plant)
        before = locked.health_status
        locked.health_status = status
        locked.health_source = "manual"
        locked.health_summary = ""
        locked.health_updated_at = timezone.now()
        fields = [
            "health_status",
            "health_source",
            "health_summary",
            "health_updated_at",
        ]
        locked.save(update_fields=[*fields, "updated_at"])
        for name in fields:
            setattr(plant, name, getattr(locked, name))
        CareLog.objects.create(
            plant=locked,
            user=user,
            activity_type="observation",
            notes=f"health:{status}",
            plant_health_before=before,
            plant_health_after=status,
        )


def _last_completion(plant: Plant, task_type: str):
    return (
        CareTask.objects.filter(plant=plant, task_type=task_type, completed=True)
        .exclude(completed_at__isnull=True)
        .order_by("-completed_at")
        .values_list("completed_at", flat=True)
        .first()
    )


def _set_interval(plant: Plant, task_type: str, days: int) -> None:
    """Point the pending task at a new interval and re-date it.

    Due the later of (last completion or now) plus the interval and now, so a
    re-date never lands in the past, where the reminder sweep's lookback would
    skip it. A new time is a new reminder, so ``notification_sent`` resets.

    Only one pending task of the type is reused: the soonest recurring one,
    else the soonest pending one (made recurring). Any other pending task is
    left as it is, so one edit never leaves two recurring chains (a one-off
    due before the recurring one is not turned into a second chain). One is
    created only when none is pending.
    """
    now = timezone.now()
    due = max((_last_completion(plant, task_type) or now) + timedelta(days=days), now)
    soonest = (
        _pending(plant, task_type)
        .order_by("-is_recurring", "scheduled_date", "pk")
        .values_list("pk", flat=True)
        .first()
    )
    if soonest is None:
        _create_task(plant, task_type, days, start=due - timedelta(days=days))
        return
    CareTask.objects.filter(pk=soonest).update(
        is_recurring=True,
        recurrence_interval_days=days,
        scheduled_date=due,
        notification_sent=False,
        updated_at=now,
    )


def set_schedule(
    plant: Plant,
    *,
    watering_days: int | None = None,
    fertilizing_days: int | None = None,
    reminders_enabled: bool | None = None,
) -> None:
    """The owner edits intervals and/or the reminder switch.

    ``fertilizing_days=0`` ends feeding. Any interval change marks the
    schedule owner-edited so a later species profile leaves it alone; the
    reminders switch alone does not.

    Lock order Plant -> ScanJob -> CareTask: the plant row is locked before
    any of its care tasks are touched. Raises ``PlantGone`` when the plant
    was removed meanwhile, before any task is created.
    """
    low, high = WATERING_DAYS_RANGE
    if watering_days is not None and not low <= watering_days <= high:
        raise InvalidWateringDays(f"watering_days must be between {low} and {high}")
    f_low, f_high = FERTILIZING_DAYS_RANGE
    if fertilizing_days is not None and not (
        fertilizing_days == 0 or f_low <= fertilizing_days <= f_high
    ):
        raise InvalidFertilizingDays(
            f"fertilizing_days must be 0 or between {f_low} and {f_high}"
        )

    with transaction.atomic():
        locked = _lock_active(plant)
        fields = []
        if watering_days is not None:
            _set_interval(locked, "watering", watering_days)
        if fertilizing_days is not None:
            if fertilizing_days == 0:
                _pending(locked, "fertilizing").delete()
            else:
                _set_interval(locked, "fertilizing", fertilizing_days)
        if watering_days is not None or fertilizing_days is not None:
            locked.schedule_edited_by_owner = True
            fields.append("schedule_edited_by_owner")
        if reminders_enabled is not None:
            locked.reminders_enabled = reminders_enabled
            fields.append("reminders_enabled")
        locked.save(update_fields=[*fields, "updated_at"])
        for name in fields:
            setattr(plant, name, getattr(locked, name))


def log_care(
    plant: Plant,
    user,
    activity: Literal["watering", "fertilizing"],
    logged_at: datetime | None = None,
) -> CareLog:
    """Record a watering or feeding and complete its pending task.

    The next occurrence follows ``CareTask``'s own rule: it counts from when
    the care happened, early or late (owner decision 2026-12-19), so watering
    two days early on a weekly schedule makes the next one due a week after
    it; but it is never dated before now, so an old offline log cannot leave
    it overdue past the reminder sweep's lookback. With no pending task there
    is just the log.

    Lock order Plant -> ScanJob -> CareTask: the plant row is locked before
    its task is completed. Raises ``PlantGone`` when the plant was removed
    meanwhile.

    A double tap logs once. Under the plant lock, a log of the same activity
    written in the last ``MY_PLANTS_LOG_DEDUP_SECONDS`` is returned and
    nothing else happens, whether the first tap's request finished long ago
    (a sequential double tap) or a moment ago while this one waited on the
    lock (an overlapping one). Without it the second tap would complete the
    next occurrence the first one created, skipping a whole cycle.

    A task resolved (``AlreadyResolved``) or deleted (``DoesNotExist``)
    elsewhere between the read and the completion is not a double tap: the
    watering still happened, so it is still logged.

    ``logged_at`` (default now) is when the care happened: the log's date,
    the completion time the next occurrence is counted from, and the centre
    of the double-tap window. The outbox passes the phone's tap time, so a
    watering queued offline keeps its time (clamped by the caller). A
    pending task created more than ``MY_PLANTS_LOG_CLOCK_SLACK`` after
    ``logged_at`` (a schedule edit or another log in the meantime) is not
    the one that care was for: it is left pending and only the log is
    written. The slack is for a phone clock running a little slow.
    """
    when = logged_at or timezone.now()
    window = timedelta(seconds=MY_PLANTS_LOG_DEDUP_SECONDS)
    with transaction.atomic():
        plant = _lock_active(plant)
        since = when - window
        recent = (
            CareLog.objects.filter(
                plant=plant,
                activity_type=activity,
                log_date__gte=since,
                log_date__lte=when + window,
            )
            .order_by("-log_date")
            .first()
        )
        if recent is not None:
            return recent
        # The calendar's Done completes a task without writing a log. A log
        # right after it is the same watering: record it, but do not
        # complete the next occurrence that Done just created.
        just_done = CareTask.objects.filter(
            plant=plant,
            task_type=activity,
            completed=True,
            completed_at__gte=since,
            completed_at__lte=when + window,
        ).exists()
        task = (
            None
            if just_done
            else _pending(plant, activity).order_by("scheduled_date").first()
        )
        if task is not None and task.created_at > when + MY_PLANTS_LOG_CLOCK_SLACK:
            task = None
        if task is not None:
            try:
                task.mark_complete(user, completed_at=when)
            except (CareTask.AlreadyResolved, CareTask.DoesNotExist):
                # Completed, skipped or deleted elsewhere (the calendar's
                # Done, a schedule edit): there is nothing left to complete.
                pass
        log = CareLog.objects.create(plant=plant, user=user, activity_type=activity)
        if logged_at is not None:
            # log_date is auto_now_add, which ignores a value given to create.
            CareLog.objects.filter(pk=log.pk).update(log_date=when)
            log.log_date = when
        return log


def edit_plant(plant: Plant, **fields) -> Plant:
    """The owner renames a plant or edits its notes.

    Lock order Plant -> ScanJob -> CareTask: takes the plant row lock (and
    only it), so an edit and a removal serialise. Raises ``PlantGone`` when
    the plant was removed meanwhile. Returns the locked, saved row.
    """
    with transaction.atomic():
        locked = _lock_active(plant)
        for name, value in fields.items():
            setattr(locked, name, value)
        if fields:
            locked.save(update_fields=[*fields, "updated_at"])
        return locked


def remove_plant(plant: Plant, user) -> None:
    """Retire a plant: erase its scans' photos and results, delete its own
    photos, drop its pending tasks, and mark it removed.

    Lock order Plant -> ScanJob -> CareTask: locks the plant row first (the
    scan keep path locks it first too, so a keep and a removal serialise),
    then its scans (``erase_scan``), then its tasks. Removing a plant that is
    already removed changes nothing.
    """
    with transaction.atomic():
        locked = Plant.objects.select_for_update().get(pk=plant.pk)
        if not locked.is_active:
            plant.is_active = False
            return
        for job_id in list(locked.scans.values_list("id", flat=True)):
            erase_scan(job_id, "removed", from_decisions=("kept", "undecided"))
        _delete_plant_images(locked)
        CareTask.objects.filter(plant=locked, completed=False, skipped=False).delete()
        locked.is_active = False
        locked.removed_date = timezone.localdate()
        locked.removal_reason = "removed_by_owner"
        locked.save(
            update_fields=["is_active", "removed_date", "removal_reason", "updated_at"]
        )
        plant.is_active = locked.is_active
        plant.removed_date = locked.removed_date
        plant.removal_reason = locked.removal_reason


def _delete_plant_images(plant: Plant) -> None:
    """Delete the plant's photos: the rows one by one now, the files once the
    removal commits (a rollback keeps both). Nothing else deletes a
    ``PlantImage`` file, so the rows are never dropped with a queryset
    ``.delete()``. A storage failure is logged and leaves an orphan behind,
    never failing a removal that already committed.
    """
    files = []
    for image in PlantImage.objects.filter(plant=plant):
        if image.image.name:
            files.append((image.image.storage, image.image.name))
        image.delete()
    if not files:
        return

    def delete_files() -> None:
        for storage, name in files:
            try:
                storage.delete(name)
            except Exception:
                logger.exception("[ERROR] could not delete a removed plant's photo")

    transaction.on_commit(delete_files)


def link_rescan(job: ScanJob, plant: Plant) -> None:
    """Attach a new scan to an existing plant; refuses a removed one."""
    with transaction.atomic():
        locked = Plant.objects.select_for_update().get(pk=plant.pk)
        if not locked.is_active:
            raise PlantGone(plant.pk)
        job.plant = locked
        job.save(update_fields=["plant"])
