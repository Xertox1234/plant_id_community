"""The My Plants service: plants from kept scans, health, schedule, logs, removal."""

from datetime import timedelta
from unittest.mock import patch

import pytest
from apps.garden_calendar.models import CareLog, CareTask, Plant
from apps.garden_calendar.services import my_plants
from apps.garden_calendar.services.my_plants import (
    PlantGone,
    apply_kept_diagnosis,
    apply_profile_to_plants,
    link_rescan,
    log_care,
    my_plants_queryset,
    plant_from_kept_scan,
    remove_plant,
    set_health,
    set_schedule,
)
from apps.garden_calendar.tasks import _due_tasks
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.utils import timezone

pytestmark = pytest.mark.django_db

SCI = "Monstera deliciosa"


@pytest.fixture
def user():
    return get_user_model().objects.create_user(
        username="mp-owner", email="mp-owner@example.com", password="x" * 16
    )


def _scan(
    user, *, mode="identify", status="done", decision="kept", diagnosis=None, **kw
):
    result = {"plant_name": "Monty", "scientific_name": SCI, "diagnosis": diagnosis}
    result.update(kw.pop("result", {}))
    return ScanJob.objects.create(
        user=user,
        mode=mode,
        status=status,
        decision=decision,
        result=result,
        local_date=timezone.now().date(),
        **kw,
    )


def _tasks(plant, task_type):
    return CareTask.objects.filter(
        plant=plant, task_type=task_type, completed=False, skipped=False
    )


def _plant(user, **kw):
    return plant_from_kept_scan(_scan(user, **kw))


def test_plant_from_kept_scan_creates_plant_and_7_day_watering_when_no_profile(user):
    job = _scan(user)
    plant = plant_from_kept_scan(job)
    job.refresh_from_db()
    assert job.plant_id == plant.pk
    assert plant.owner == user
    assert plant.common_name == "Monty"
    assert plant.scientific_name == SCI
    assert plant.plant_species.scientific_name == SCI
    assert plant.planted_date == job.created_at.date()
    water = _tasks(plant, "watering").get()
    assert water.is_recurring and water.recurrence_interval_days == 7
    assert water.scheduled_date > timezone.now() + timedelta(days=6)
    assert not _tasks(plant, "fertilizing").exists()


def test_plant_from_kept_scan_is_idempotent(user):
    job = _scan(user)
    first = plant_from_kept_scan(job)
    second = plant_from_kept_scan(ScanJob.objects.get(pk=job.pk))
    assert first.pk == second.pk
    assert Plant.objects.count() == 1
    assert _tasks(first, "watering").count() == 1


def test_plant_from_kept_scan_uses_profile_intervals(user):
    species = PlantSpecies.objects.create(scientific_name=SCI)
    SpeciesCareProfile.objects.create(
        species=species, watering_days=9, fertilizing_days=30
    )
    plant = plant_from_kept_scan(_scan(user))
    assert _tasks(plant, "watering").get().recurrence_interval_days == 9
    assert _tasks(plant, "fertilizing").get().recurrence_interval_days == 30


def test_blank_scientific_name_makes_plant_without_species(
    user, django_capture_on_commit_callbacks
):
    job = _scan(user, result={"scientific_name": ""})
    with patch.object(my_plants.generate_species_care_profile, "delay") as delay:
        with django_capture_on_commit_callbacks(execute=True):
            plant = plant_from_kept_scan(job)
    assert plant.plant_species is None
    delay.assert_not_called()


def test_profile_queues_generation_on_commit_when_missing(
    user, django_capture_on_commit_callbacks
):
    job = _scan(user)
    with patch.object(my_plants.generate_species_care_profile, "delay") as delay:
        with django_capture_on_commit_callbacks(execute=True) as callbacks:
            plant = plant_from_kept_scan(job)
    assert len(callbacks) >= 1
    delay.assert_called_once_with(plant.plant_species_id)


def test_no_generation_queued_when_profile_exists(
    user, django_capture_on_commit_callbacks
):
    species = PlantSpecies.objects.create(scientific_name=SCI)
    SpeciesCareProfile.objects.create(species=species, watering_days=9)
    with patch.object(my_plants.generate_species_care_profile, "delay") as delay:
        with django_capture_on_commit_callbacks(execute=True):
            plant_from_kept_scan(_scan(user))
    delay.assert_not_called()


def test_apply_profile_skips_owner_edited_plant(user):
    plant = _plant(user)
    set_schedule(plant, watering_days=14)
    SpeciesCareProfile.objects.create(
        species=plant.plant_species, watering_days=5, fertilizing_days=40
    )
    assert apply_profile_to_plants(plant.plant_species) == 0
    assert _tasks(plant, "watering").get().recurrence_interval_days == 14


def test_kept_unhealthy_diagnosis_sets_fair_with_summary(user):
    plant = _plant(
        user,
        mode="diagnose",
        diagnosis={"state": "found", "name": "Root rot"},
    )
    assert plant.health_status == "fair"
    assert plant.health_summary == "Root rot"
    assert plant.health_source == "scan"
    assert plant.health_updated_at is not None


def test_kept_healthy_diagnosis_sets_healthy(user):
    plant = _plant(user, mode="diagnose", diagnosis={"state": "healthy", "name": None})
    assert plant.health_status == "healthy"
    assert plant.health_summary == ""
    assert plant.health_source == "scan"


@pytest.mark.parametrize(
    "kwargs",
    [
        {"mode": "identify", "diagnosis": {"state": "found", "name": "Rot"}},
        {"mode": "diagnose", "status": "degraded", "diagnosis": None},
        {"mode": "diagnose", "diagnosis": {"state": "unavailable", "name": None}},
        {
            "mode": "diagnose",
            "decision": "undecided",
            "diagnosis": {"state": "found", "name": "Rot"},
        },
    ],
)
def test_identify_or_degraded_scan_never_changes_health(user, kwargs):
    plant = _plant(user, **kwargs)
    assert plant.health_source == "default"
    assert plant.health_summary == ""
    assert plant.health_updated_at is None
    job = ScanJob.objects.get(plant=plant)
    assert apply_kept_diagnosis(plant, job) is False


def test_diagnosis_kept_after_manual_wins(user):
    plant = _plant(user)
    set_health(plant, user, "thriving")
    job = _scan(
        user,
        mode="diagnose",
        diagnosis={"state": "found", "name": "Mealybugs"},
    )
    assert apply_kept_diagnosis(plant, job) is True
    plant.refresh_from_db()
    assert plant.health_status == "fair"
    assert plant.health_source == "scan"
    assert plant.health_summary == "Mealybugs"


def test_set_health_rejects_diseased(user):
    plant = _plant(user)
    with pytest.raises(ValueError):
        set_health(plant, user, "diseased")


def test_set_health_writes_observation_log(user):
    plant = _plant(user)
    set_health(plant, user, "struggling")
    plant.refresh_from_db()
    assert plant.health_status == "struggling"
    assert plant.health_source == "manual"
    assert plant.health_summary == ""
    assert plant.health_updated_at is not None
    log = CareLog.objects.get(plant=plant)
    assert log.activity_type == "observation"
    assert log.notes == "health:struggling"


def test_set_schedule_marks_owner_edited_and_redates(user):
    plant = _plant(user)
    before = timezone.now()
    set_schedule(plant, watering_days=3)
    plant.refresh_from_db()
    assert plant.schedule_edited_by_owner is True
    water = _tasks(plant, "watering").get()
    assert water.recurrence_interval_days == 3
    assert (
        before + timedelta(days=3)
        <= water.scheduled_date
        <= timezone.now() + timedelta(days=3)
    )


def test_set_schedule_redates_from_last_completion(user):
    plant = _plant(user)
    log_care(plant, user, "watering")
    done = CareTask.objects.get(plant=plant, task_type="watering", completed=True)
    set_schedule(plant, watering_days=4)
    water = _tasks(plant, "watering").get()
    assert water.scheduled_date == done.completed_at + timedelta(days=4)


def test_set_schedule_reminders_only_is_not_an_interval_edit(user):
    plant = _plant(user)
    set_schedule(plant, reminders_enabled=False)
    plant.refresh_from_db()
    assert plant.reminders_enabled is False
    assert plant.schedule_edited_by_owner is False
    assert _tasks(plant, "watering").get().recurrence_interval_days == 7


def test_set_schedule_fertilizing_zero_ends_fertilizing(user):
    species = PlantSpecies.objects.create(scientific_name=SCI)
    SpeciesCareProfile.objects.create(
        species=species, watering_days=9, fertilizing_days=30
    )
    plant = plant_from_kept_scan(_scan(user))
    set_schedule(plant, fertilizing_days=0)
    plant.refresh_from_db()
    assert not _tasks(plant, "fertilizing").exists()
    assert plant.schedule_edited_by_owner is True


def test_set_schedule_creates_fertilizing_when_missing(user):
    plant = _plant(user)
    set_schedule(plant, fertilizing_days=21)
    assert _tasks(plant, "fertilizing").get().recurrence_interval_days == 21


@pytest.mark.parametrize(
    "kwargs",
    [
        {"watering_days": 0},
        {"watering_days": 61},
        {"fertilizing_days": 3},
        {"fertilizing_days": 181},
    ],
)
def test_set_schedule_rejects_out_of_range(user, kwargs):
    plant = _plant(user)
    with pytest.raises(ValueError):
        set_schedule(plant, **kwargs)
    plant.refresh_from_db()
    assert plant.schedule_edited_by_owner is False


def test_log_watering_completes_task_and_writes_log(user):
    plant = _plant(user)
    first = _tasks(plant, "watering").get()
    log = log_care(plant, user, "watering")
    first.refresh_from_db()
    assert first.completed is True
    assert log.activity_type == "watering"
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    nxt = _tasks(plant, "watering").get()
    assert nxt.pk != first.pk and nxt.is_recurring


def test_log_care_without_pending_task_only_logs(user):
    plant = _plant(user)
    log = log_care(plant, user, "fertilizing")
    assert log.activity_type == "fertilizing"
    assert not _tasks(plant, "fertilizing").exists()


def test_remove_plant_erases_all_linked_scans(user):
    plant = _plant(user)
    other = _scan(user, plant=plant)
    first = ScanJob.objects.get(plant=plant, pk__lt=other.pk)
    with patch(
        "apps.plant_identification.scan_jobs.delete_scan_photos"
    ) as delete_photos:
        remove_plant(plant, user)
    for job in (first, other):
        job.refresh_from_db()
        assert job.decision == "removed"
        assert job.result is None
    deleted_ids = {i for c in delete_photos.call_args_list for i in c.args[0]}
    assert deleted_ids == {first.pk, other.pk}
    plant.refresh_from_db()
    assert plant.is_active is False
    assert plant.removal_reason == "removed_by_owner"
    assert plant.removed_date == timezone.now().date()
    assert not CareTask.objects.filter(plant=plant, completed=False).exists()


def test_removed_plant_excluded_and_reminders_stop(user):
    plant = _plant(user)
    CareTask.objects.filter(plant=plant).update(
        scheduled_date=timezone.now() - timedelta(hours=1)
    )
    now = timezone.now()
    assert _due_tasks(now).filter(plant=plant).exists()
    assert list(my_plants_queryset(user)) == [plant]
    remove_plant(plant, user)
    assert not my_plants_queryset(user).exists()
    assert not _due_tasks(now).filter(plant=plant).exists()


def test_reminders_disabled_excluded_from_due_tasks(user):
    plant = _plant(user)
    CareTask.objects.filter(plant=plant).update(
        scheduled_date=timezone.now() - timedelta(hours=1)
    )
    now = timezone.now()
    assert _due_tasks(now).filter(plant=plant).exists()
    set_schedule(plant, reminders_enabled=False)
    assert not _due_tasks(now).filter(plant=plant).exists()


def test_bed_plant_excluded_from_my_plants_queryset(user):
    from apps.garden_calendar.models import GardenBed

    bed = GardenBed.objects.create(owner=user, name="Bed")
    Plant.objects.create(
        owner=user,
        common_name="Tomato",
        garden_bed=bed,
        planted_date=timezone.now().date(),
    )
    assert not my_plants_queryset(user).exists()


def test_link_rescan_links_job_to_plant(user):
    plant = _plant(user)
    job = _scan(user)
    link_rescan(job, plant)
    job.refresh_from_db()
    assert job.plant_id == plant.pk


def test_link_rescan_to_removed_plant_raises(user):
    plant = _plant(user)
    remove_plant(plant, user)
    with pytest.raises(PlantGone):
        link_rescan(_scan(user), plant)


def test_set_schedule_resets_notification_sent(user):
    plant = _plant(user)
    _tasks(plant, "watering").update(notification_sent=True)
    set_schedule(plant, watering_days=5)
    assert _tasks(plant, "watering").get().notification_sent is False


def test_set_schedule_redate_never_lands_in_the_past(user):
    plant = _plant(user)
    log_care(plant, user, "watering")
    CareTask.objects.filter(plant=plant, completed=True).update(
        completed_at=timezone.now() - timedelta(days=10)
    )
    before = timezone.now()
    set_schedule(plant, watering_days=3)
    assert _tasks(plant, "watering").get().scheduled_date >= before


def test_set_schedule_reuses_non_recurring_pending_task(user):
    plant = _plant(user)
    _tasks(plant, "watering").update(is_recurring=False)
    set_schedule(plant, watering_days=5)
    task = _tasks(plant, "watering").get()
    assert task.is_recurring and task.recurrence_interval_days == 5


def test_log_care_double_tap_writes_one_log(user):
    plant = _plant(user)
    first = log_care(plant, user, "watering")
    stale = _tasks(plant, "watering").get()
    # Resolve the pending task out from under the second request.
    stale.mark_complete(user)
    with patch.object(
        my_plants, "_pending", return_value=CareTask.objects.filter(pk=stale.pk)
    ):
        second = log_care(plant, user, "watering")
    assert second.pk == first.pk
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1


def test_species_lookup_ignores_case(user):
    first = _plant(user)
    other = plant_from_kept_scan(_scan(user, result={"scientific_name": SCI.upper()}))
    assert other.plant_species_id == first.plant_species_id
    assert PlantSpecies.objects.count() == 1


def test_remove_plant_twice_is_a_no_op(user):
    plant = _plant(user)
    remove_plant(plant, user)
    plant.refresh_from_db()
    past = timezone.localdate() - timedelta(days=9)
    Plant.objects.filter(pk=plant.pk).update(removed_date=past, removal_reason="kept")

    remove_plant(plant, user)

    plant.refresh_from_db()
    assert plant.is_active is False
    assert plant.removed_date == past
    assert plant.removal_reason == "kept"


def test_remove_plant_locks_the_plant_row(user):
    plant = _plant(user)
    with CaptureQueriesContext(connection) as queries:
        remove_plant(plant, user)
    assert any(
        "FOR UPDATE" in q["sql"] and "garden_calendar_plant" in q["sql"]
        for q in queries.captured_queries
    )
