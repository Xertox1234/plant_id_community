"""The My Plants service: plants from kept scans, health, schedule, logs, removal."""

import threading
import time
from datetime import timedelta
from unittest.mock import patch

import pytest
from apps.garden_calendar.constants import MY_PLANTS_LOG_DEDUP_SECONDS
from apps.garden_calendar.models import (
    CareLog,
    CareTask,
    GardenBed,
    Plant,
    PlantImage,
)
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
    seed_schedule,
    set_health,
    set_schedule,
)
from apps.garden_calendar.tasks import _due_tasks
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.db import connection, transaction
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


def test_a_backdated_log_does_not_complete_a_task_created_after_it(user):
    # A watering queued offline yesterday reaches the server after a
    # schedule edit created today's task: that task is not the one it did.
    plant = _plant(user)
    task = _tasks(plant, "watering").get()
    when = task.created_at - timedelta(hours=1)
    log = log_care(plant, user, "watering", logged_at=when)
    task.refresh_from_db()
    assert task.completed is False
    assert _tasks(plant, "watering").get().pk == task.pk
    assert log.log_date == when
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1


def test_a_backdated_log_completes_a_task_that_existed_then(user):
    plant = _plant(user)
    task = _tasks(plant, "watering").get()
    when = task.created_at + timedelta(minutes=5)
    log_care(plant, user, "watering", logged_at=when)
    task.refresh_from_db()
    assert task.completed is True
    assert task.completed_at == when


def test_a_tap_from_a_slightly_slow_phone_clock_still_completes_the_task(user):
    # Keep a scan, tap Watered 30 s later on a phone whose clock is 90 s
    # slow: the tap time reads a minute before the task was created.
    plant = _plant(user)
    task = _tasks(plant, "watering").get()
    when = task.created_at + timedelta(seconds=30) - timedelta(seconds=90)
    log_care(plant, user, "watering", logged_at=when)
    task.refresh_from_db()
    assert task.completed is True


def test_an_offline_log_older_than_the_interval_never_dates_the_next_before_now(
    user,
):
    # Every 3 days, watered offline a week ago, synced now: counted from the
    # watering the next one would be due 4 days ago, past the reminder
    # sweep's lookback, so it would never push. It is due now instead.
    plant = _plant(user)
    set_schedule(plant, watering_days=3)
    task = _tasks(plant, "watering").get()
    CareTask.objects.filter(pk=task.pk).update(
        created_at=timezone.now() - timedelta(days=10)
    )
    before = timezone.now()
    log_care(plant, user, "watering", logged_at=before - timedelta(days=7))
    task.refresh_from_db()
    assert task.completed is True
    nxt = _tasks(plant, "watering").get()
    assert before <= nxt.scheduled_date <= timezone.now()


def test_a_recent_log_still_counts_the_next_from_when_it_happened(user):
    # The 2026-12-19 rule is unchanged when the result is in the future:
    # watered an hour ago on a weekly schedule, due a week after that.
    plant = _plant(user)
    task = _tasks(plant, "watering").get()
    when = timezone.now() - timedelta(hours=1)
    CareTask.objects.filter(pk=task.pk).update(created_at=when - timedelta(days=1))
    log_care(plant, user, "watering", logged_at=when)
    assert _tasks(plant, "watering").get().scheduled_date == when + timedelta(days=7)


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


def test_log_care_sequential_double_tap_logs_once_and_keeps_the_cycle(user):
    """Two log calls a moment apart, the first fully committed before the
    second starts: the second must not complete the next occurrence."""
    plant = _plant(user)
    first = log_care(plant, user, "watering")
    second = log_care(plant, user, "watering")

    assert second.pk == first.pk
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    watering = CareTask.objects.filter(plant=plant, task_type="watering")
    done = watering.get(completed=True)
    pending = _tasks(plant, "watering").get()
    # Counted from the watering itself, not the old due date.
    assert pending.scheduled_date == done.completed_at + timedelta(days=7)


def test_log_care_after_the_dedup_window_logs_again(user):
    plant = _plant(user)
    first = log_care(plant, user, "watering")
    past = timezone.now() - timedelta(seconds=MY_PLANTS_LOG_DEDUP_SECONDS + 1)
    # Age the first watering whole: its log and the task it completed.
    CareLog.objects.filter(pk=first.pk).update(log_date=past)
    CareTask.objects.filter(plant=plant, completed=True).update(completed_at=past)

    second = log_care(plant, user, "watering")

    assert second.pk != first.pk
    watering = CareTask.objects.filter(plant=plant, task_type="watering")
    assert watering.filter(completed=True).count() == 2


def test_log_care_dedup_is_per_activity(user):
    plant = _plant(user)
    log_care(plant, user, "watering")
    log_care(plant, user, "fertilizing")
    assert CareLog.objects.filter(plant=plant).count() == 2


def _old_watering_log(plant, user):
    log = CareLog.objects.create(plant=plant, user=user, activity_type="watering")
    CareLog.objects.filter(pk=log.pk).update(
        log_date=timezone.now() - timedelta(days=2)
    )
    return log


def test_log_care_after_the_task_was_completed_elsewhere_still_logs(user):
    plant = _plant(user)
    old = _old_watering_log(plant, user)
    _tasks(plant, "watering").get().mark_complete(user)  # the calendar's Done

    log = log_care(plant, user, "watering")

    assert log.pk != old.pk
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 2


def test_log_care_when_done_elsewhere_lands_first_still_logs(user):
    """The calendar's Done resolves the task between log_care's read and its
    completion: AlreadyResolved, but the watering is real and is logged."""
    plant = _plant(user)
    old = _old_watering_log(plant, user)
    original = CareTask.mark_complete

    def done_elsewhere_first(task, by, completed_at=None):
        original(CareTask.objects.get(pk=task.pk), by)
        return original(task, by, completed_at=completed_at)

    with patch.object(
        CareTask, "mark_complete", autospec=True, side_effect=done_elsewhere_first
    ):
        log = log_care(plant, user, "watering")

    assert log.pk != old.pk
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 2


def test_log_care_when_the_task_is_deleted_meanwhile_still_logs(user):
    """A schedule edit deletes the task between the read and the completion:
    no 500, the watering is logged."""
    plant = _plant(user)
    original = CareTask.mark_complete

    def deleted_first(task, by, completed_at=None):
        CareTask.objects.filter(pk=task.pk).delete()
        return original(task, by, completed_at=completed_at)

    with patch.object(
        CareTask, "mark_complete", autospec=True, side_effect=deleted_first
    ):
        log = log_care(plant, user, "watering")

    assert CareLog.objects.filter(pk=log.pk, activity_type="watering").exists()


def test_set_schedule_makes_only_the_soonest_pending_task_recurring(user):
    plant = _plant(user)
    soonest = _tasks(plant, "watering").get()
    later_due = timezone.now() + timedelta(days=30)
    other = CareTask.objects.create(
        plant=plant,
        created_by=user,
        task_type="watering",
        title="Extra watering",
        scheduled_date=later_due,
        is_recurring=False,
    )

    set_schedule(plant, watering_days=5)

    assert _tasks(plant, "watering").filter(is_recurring=True).count() == 1
    soonest.refresh_from_db()
    assert soonest.is_recurring is True
    assert soonest.recurrence_interval_days == 5
    other.refresh_from_db()
    assert other.is_recurring is False
    assert other.recurrence_interval_days is None
    assert other.scheduled_date == later_due


def test_set_schedule_never_turns_an_earlier_one_off_into_a_second_chain(user):
    plant = _plant(user)
    chain = _tasks(plant, "watering").get()
    tomorrow = timezone.now() + timedelta(days=1)
    one_off = CareTask.objects.create(
        plant=plant,
        created_by=user,
        task_type="watering",
        title="Extra watering",
        scheduled_date=tomorrow,
        is_recurring=False,
    )

    set_schedule(plant, watering_days=5)

    assert _tasks(plant, "watering").filter(is_recurring=True).count() == 1
    chain.refresh_from_db()
    assert chain.recurrence_interval_days == 5
    one_off.refresh_from_db()
    assert one_off.is_recurring is False
    assert one_off.scheduled_date == tomorrow


def test_planted_date_is_the_scans_local_date(user):
    job = _scan(user)
    local = job.created_at.date() - timedelta(days=1)
    ScanJob.objects.filter(pk=job.pk).update(local_date=local)
    job.refresh_from_db()

    plant = plant_from_kept_scan(job)

    assert plant.planted_date == local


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


# --------------------------------------------------- final fix wave (items 2-11)


def _gone(plant):
    """Remove the plant behind the caller's back: the instance stays stale."""
    Plant.objects.filter(pk=plant.pk).update(is_active=False)


def test_set_schedule_on_removed_plant_raises_and_creates_no_task(user):
    plant = _plant(user)
    before = CareTask.objects.filter(plant=plant).count()
    _gone(plant)
    with pytest.raises(PlantGone):
        set_schedule(plant, watering_days=10, fertilizing_days=30)
    assert CareTask.objects.filter(plant=plant).count() == before
    assert not _tasks(plant, "fertilizing").exists()


def test_set_health_and_log_care_on_removed_plant_raise(user):
    plant = _plant(user)
    _gone(plant)
    with pytest.raises(PlantGone):
        set_health(plant, user, "healthy")
    with pytest.raises(PlantGone):
        log_care(plant, user, "watering")
    assert not CareLog.objects.filter(plant=plant).exists()


def test_set_health_reads_before_from_the_locked_row(user):
    plant = _plant(user)
    Plant.objects.filter(pk=plant.pk).update(health_status="struggling")
    # The caller's instance is stale ("unknown"); the log must not say so.
    set_health(plant, user, "healthy")
    log = CareLog.objects.get(plant=plant, activity_type="observation")
    assert log.plant_health_before == "struggling"
    assert plant.health_status == "healthy"


def test_write_services_lock_the_plant_row(user):
    plant = _plant(user)
    for call in (
        lambda: set_health(plant, user, "healthy"),
        lambda: set_schedule(plant, watering_days=10),
        lambda: log_care(plant, user, "watering"),
    ):
        with CaptureQueriesContext(connection) as queries:
            call()
        assert any(
            "FOR UPDATE" in q["sql"] and "garden_calendar_plant" in q["sql"]
            for q in queries.captured_queries
        )


def test_remove_plant_deletes_its_images_and_their_files(
    user, django_capture_on_commit_callbacks, settings, tmp_path
):
    settings.MEDIA_ROOT = str(tmp_path)
    plant = _plant(user)
    other = _plant(user)
    image = PlantImage.objects.create(
        plant=plant, image=SimpleUploadedFile("a.jpg", b"x", "image/jpeg")
    )
    kept = PlantImage.objects.create(
        plant=other, image=SimpleUploadedFile("b.jpg", b"y", "image/jpeg")
    )
    storage = image.image.storage
    name = image.image.name
    assert storage.exists(name)
    with django_capture_on_commit_callbacks(execute=True):
        remove_plant(plant, user)
    assert not PlantImage.objects.filter(plant=plant).exists()
    assert not storage.exists(name)
    assert PlantImage.objects.filter(pk=kept.pk).exists()
    assert storage.exists(kept.image.name)


def test_remove_plant_image_file_failure_never_raises(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    PlantImage.objects.create(plant=plant, image="garden_plants/missing.jpg")
    with patch(
        "django.core.files.storage.FileSystemStorage.delete",
        side_effect=OSError("disk"),
    ):
        with django_capture_on_commit_callbacks(execute=True):
            remove_plant(plant, user)
    assert not PlantImage.objects.filter(plant=plant).exists()


def test_apply_profile_leaves_bed_plants_alone(user):
    mine = _plant(user)
    in_bed = _plant(user)
    bed = GardenBed.objects.create(owner=user, name="Bed")
    Plant.objects.filter(pk=in_bed.pk).update(garden_bed=bed)
    SpeciesCareProfile.objects.create(
        species=mine.plant_species, watering_days=12, fertilizing_days=30
    )
    assert apply_profile_to_plants(mine.plant_species) == 1
    assert _tasks(in_bed, "watering").get().recurrence_interval_days == 7
    assert not _tasks(in_bed, "fertilizing").exists()
    assert _tasks(mine, "watering").get().recurrence_interval_days == 12


def test_apply_profile_never_makes_a_one_off_feeding_recurring(user):
    plant = _plant(user)
    one_off = CareTask.objects.create(
        plant=plant,
        created_by=user,
        task_type="fertilizing",
        title="Feed once",
        scheduled_date=timezone.now() + timedelta(days=2),
        is_recurring=False,
    )
    SpeciesCareProfile.objects.create(
        species=plant.plant_species, watering_days=12, fertilizing_days=30
    )
    apply_profile_to_plants(plant.plant_species)
    one_off.refresh_from_db()
    assert one_off.is_recurring is False
    assert one_off.recurrence_interval_days is None
    assert list(_tasks(plant, "fertilizing")) == [one_off]


def test_profile_delay_failure_does_not_fail_plant_creation(
    user, django_capture_on_commit_callbacks
):
    job = _scan(user)
    with (
        patch.object(
            my_plants.generate_species_care_profile,
            "delay",
            side_effect=ConnectionError("broker down"),
        ) as delay,
        patch.object(my_plants, "logger") as log,
    ):
        with django_capture_on_commit_callbacks(execute=True):
            plant = plant_from_kept_scan(job)
    delay.assert_called_once()
    assert Plant.objects.filter(pk=plant.pk).exists()
    assert "[CELERY]" in log.exception.call_args.args[0]


def test_species_create_race_refetches_the_winner(user):
    """Another request created the species between our lookup and create."""
    winner = PlantSpecies.objects.create(scientific_name=SCI)
    real_filter = PlantSpecies.objects.filter
    calls = {"n": 0}

    def first_lookup_misses(*args, **kwargs):
        qs = real_filter(*args, **kwargs)
        if "scientific_name__iexact" in kwargs:
            calls["n"] += 1
            if calls["n"] == 1:
                return qs.none()
        return qs

    with patch.object(PlantSpecies.objects, "filter", side_effect=first_lookup_misses):
        plant = plant_from_kept_scan(_scan(user))
    assert plant.plant_species_id == winner.pk
    assert PlantSpecies.objects.count() == 1


@pytest.mark.django_db(transaction=True)
def test_concurrent_double_tap_logs_once_and_keeps_the_cycle():
    """Two overlapping log requests: the second waits on the plant lock while
    the first is still open, and must not complete the next occurrence."""
    owner = get_user_model().objects.create_user(
        username="doubletap", email="doubletap@example.com"
    )
    plant = Plant.objects.create(
        owner=owner, common_name="P", planted_date=timezone.now().date()
    )
    seed_schedule(plant)
    first_logged = threading.Event()
    errors: list[Exception] = []

    def first() -> None:
        try:
            with transaction.atomic():
                log_care(Plant.objects.get(pk=plant.pk), owner, "watering")
                first_logged.set()
                time.sleep(1.0)  # hold the plant lock while the second arrives
        except Exception as exc:  # pragma: no cover - surfaced by the assert
            errors.append(exc)
            first_logged.set()
        finally:
            connection.close()

    def second() -> None:
        try:
            first_logged.wait()
            log_care(Plant.objects.get(pk=plant.pk), owner, "watering")
        except Exception as exc:  # pragma: no cover - surfaced by the assert
            errors.append(exc)
        finally:
            connection.close()

    threads = [threading.Thread(target=first), threading.Thread(target=second)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    assert not errors, errors
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    watering = CareTask.objects.filter(plant=plant, task_type="watering")
    assert watering.filter(completed=True).count() == 1
    assert watering.filter(completed=False).count() == 1


def test_log_right_after_calendar_done_keeps_the_cycle(user):
    """Done in the calendar (no care log), then Log in My Plants seconds
    later: one watering is recorded and the next one stays one interval out."""
    plant = _plant(user)
    today_task = _tasks(plant, "watering").get()
    today_task.mark_complete(user)  # the calendar's Done
    next_task = _tasks(plant, "watering").filter(completed=False).get()
    due = next_task.scheduled_date

    log = log_care(plant, user, "watering")

    assert log.activity_type == "watering"
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    next_task.refresh_from_db()
    assert next_task.completed is False
    assert next_task.scheduled_date == due
