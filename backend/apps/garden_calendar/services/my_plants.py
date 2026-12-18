"""My Plants: one record per plant, seeded from its species' care profile."""

from __future__ import annotations

from datetime import timedelta
from typing import Literal

from apps.plant_identification.constants import (
    FERTILIZING_DAYS_RANGE,
    WATERING_DAYS_RANGE,
)
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.scan_jobs import erase_scan
from apps.plant_identification.scan_models import ScanJob
from apps.plant_identification.tasks import generate_species_care_profile
from django.db import transaction
from django.utils import timezone

from ..constants import MY_PLANTS_HAND_HEALTH
from ..models import CareLog, CareTask, Plant

DEFAULT_WATERING_DAYS = 7


class PlantGone(Exception):
    """The plant was removed, so nothing can be linked to it any more."""


def my_plants_queryset(user):
    """The user's own, still-active plants that sit in no garden bed."""
    return Plant.objects.filter(owner=user, is_active=True, garden_bed__isnull=True)


def _pending(plant: Plant, task_type: str):
    return CareTask.objects.filter(
        plant=plant, task_type=task_type, completed=False, skipped=False
    )


def apply_profile_to_plants(species: PlantSpecies) -> int:
    """Push the species care profile onto every active, un-edited plant.

    Sets the pending recurring watering task's interval, and the fertilizing
    one's (creating it when the profile has a feeding interval and the plant
    has none). A plant whose owner edited the schedule is left alone.
    Returns the number of plants updated.
    """
    profile = getattr(species, "care_profile", None)
    if profile is None:
        return 0

    updated = 0
    with transaction.atomic():
        plants = Plant.objects.filter(
            plant_species=species, is_active=True, schedule_edited_by_owner=False
        )
        for plant in plants:
            changed = (
                _pending(plant, "watering")
                .filter(is_recurring=True)
                .update(recurrence_interval_days=profile.watering_days)
            )
            if profile.fertilizing_days:
                feeding = _pending(plant, "fertilizing")
                fed = feeding.update(
                    is_recurring=True,
                    recurrence_interval_days=profile.fertilizing_days,
                )
                if not fed:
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
                species = PlantSpecies.objects.create(
                    scientific_name=scientific[:200],
                    common_names=result.get("plant_name") or "",
                )
        plant = Plant.objects.create(
            owner=job.user,
            common_name=common[:200],
            scientific_name=scientific[:200],
            plant_species=species,
            planted_date=job.created_at.date(),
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
            transaction.on_commit(
                lambda: generate_species_care_profile.delay(species_id)
            )
        return plant


def set_health(plant: Plant, user, status: str) -> None:
    """The owner sets health by hand; the change is logged as an observation."""
    if status not in MY_PLANTS_HAND_HEALTH:
        raise ValueError(f"health status must be one of {MY_PLANTS_HAND_HEALTH}")
    with transaction.atomic():
        before = plant.health_status
        plant.health_status = status
        plant.health_source = "manual"
        plant.health_summary = ""
        plant.health_updated_at = timezone.now()
        plant.save(
            update_fields=[
                "health_status",
                "health_source",
                "health_summary",
                "health_updated_at",
                "updated_at",
            ]
        )
        CareLog.objects.create(
            plant=plant,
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
    skip it. A new time is a new reminder, so ``notification_sent`` resets. Any
    pending task of the type is reused (made recurring); one is created only
    when none is pending.
    """
    now = timezone.now()
    due = max((_last_completion(plant, task_type) or now) + timedelta(days=days), now)
    updated = _pending(plant, task_type).update(
        is_recurring=True,
        recurrence_interval_days=days,
        scheduled_date=due,
        notification_sent=False,
        updated_at=now,
    )
    if not updated:
        _create_task(plant, task_type, days, start=due - timedelta(days=days))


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
    """
    low, high = WATERING_DAYS_RANGE
    if watering_days is not None and not low <= watering_days <= high:
        raise ValueError(f"watering_days must be between {low} and {high}")
    f_low, f_high = FERTILIZING_DAYS_RANGE
    if fertilizing_days is not None and not (
        fertilizing_days == 0 or f_low <= fertilizing_days <= f_high
    ):
        raise ValueError(f"fertilizing_days must be 0 or between {f_low} and {f_high}")

    with transaction.atomic():
        fields = ["updated_at"]
        if watering_days is not None:
            _set_interval(plant, "watering", watering_days)
        if fertilizing_days is not None:
            if fertilizing_days == 0:
                _pending(plant, "fertilizing").delete()
            else:
                _set_interval(plant, "fertilizing", fertilizing_days)
        if watering_days is not None or fertilizing_days is not None:
            plant.schedule_edited_by_owner = True
            fields.append("schedule_edited_by_owner")
        if reminders_enabled is not None:
            plant.reminders_enabled = reminders_enabled
            fields.append("reminders_enabled")
        plant.save(update_fields=fields)


def log_care(
    plant: Plant, user, activity: Literal["watering", "fertilizing"]
) -> CareLog:
    """Record a watering or feeding and complete its pending task.

    The next occurrence follows ``CareTask``'s own rule (the later of the due
    date and the completion, owner decision 2026-10-10, kept 2026-12-18), so an
    early watering does not pull the next one earlier. With no pending task
    there is just the log.
    """
    with transaction.atomic():
        task = _pending(plant, activity).order_by("scheduled_date").first()
        if task is not None:
            try:
                task.mark_complete(user)
            except CareTask.AlreadyResolved:
                # A double tap: the other request already logged it.
                existing = (
                    CareLog.objects.filter(plant=plant, activity_type=activity)
                    .order_by("-log_date")
                    .first()
                )
                if existing is not None:
                    return existing
        return CareLog.objects.create(plant=plant, user=user, activity_type=activity)


def remove_plant(plant: Plant, user) -> None:
    """Retire a plant: erase its scans' photos and results, drop its pending
    tasks, and mark it removed.

    Locks the plant row first, the same lock the scan keep path takes, so a
    keep and a removal serialise; removing a plant that is already removed
    changes nothing.
    """
    with transaction.atomic():
        locked = Plant.objects.select_for_update().get(pk=plant.pk)
        if not locked.is_active:
            plant.is_active = False
            return
        for job_id in list(locked.scans.values_list("id", flat=True)):
            erase_scan(job_id, "removed", from_decisions=("kept", "undecided"))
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


def link_rescan(job: ScanJob, plant: Plant) -> None:
    """Attach a new scan to an existing plant; refuses a removed one."""
    with transaction.atomic():
        locked = Plant.objects.select_for_update().get(pk=plant.pk)
        if not locked.is_active:
            raise PlantGone(plant.pk)
        job.plant = locked
        job.save(update_fields=["plant"])
