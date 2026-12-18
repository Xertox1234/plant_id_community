"""My Plants: one record per plant, seeded from its species' care profile."""

from __future__ import annotations

from datetime import timedelta

from apps.plant_identification.models import PlantSpecies
from django.db import transaction
from django.utils import timezone

from ..models import CareTask, Plant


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
