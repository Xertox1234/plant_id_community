"""Changes to a user's plants schedule one coalesced mirror rebuild."""

from unittest.mock import patch

import pytest
from apps.garden_calendar.mirror_signals import schedule_mirror_rebuild
from apps.garden_calendar.models import CareTask, GardenBed, Plant
from apps.garden_calendar.services.my_plants import (
    apply_profile_to_plants,
    log_care,
    plant_from_kept_scan,
)
from apps.garden_calendar.services.my_plants_mirror import MirrorUnavailable
from apps.garden_calendar.tasks import rebuild_my_plants_mirror
from apps.plant_identification.models import SpeciesCareProfile
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.management import call_command
from django.db import OperationalError
from django.utils import timezone
from google.api_core.exceptions import RetryError, ServiceUnavailable
from google.auth.exceptions import RefreshError

pytestmark = pytest.mark.django_db

APPLY = "apps.garden_calendar.tasks.rebuild_my_plants_mirror.apply_async"


@pytest.fixture(autouse=True)
def _clean_cache():
    cache.clear()
    yield
    cache.clear()


@pytest.fixture
def user():
    return get_user_model().objects.create_user(
        username="sync-owner",
        email="sync-owner@example.com",
        password="x" * 16,
        firebase_uid="uid-sync",
    )


def _plant(user):
    job = ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        decision="kept",
        result={
            "plant_name": "Monty",
            "scientific_name": "Monstera deliciosa",
            "diagnosis": None,
        },
        local_date=timezone.now().date(),
    )
    return plant_from_kept_scan(job)


def test_log_care_schedules_one_rebuild(user, django_capture_on_commit_callbacks):
    plant = _plant(user)
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            log = log_care(plant, user, "watering")
    assert log is not None
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_second_change_after_task_started_schedules_again(
    user, django_capture_on_commit_callbacks
):
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            schedule_mirror_rebuild(user.id)
            schedule_mirror_rebuild(user.id)
        assert apply_async.call_count == 1
        # The task clears the key first, then rebuilds.
        with patch("apps.garden_calendar.tasks.rebuild_user_mirror"):
            rebuild_my_plants_mirror.run(user.id)
        with django_capture_on_commit_callbacks(execute=True):
            schedule_mirror_rebuild(user.id)
    assert apply_async.call_count == 2


def test_no_rebuild_for_user_without_firebase_uid(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    get_user_model().objects.filter(pk=user.pk).update(firebase_uid=None)
    user.refresh_from_db()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            log_care(plant, user, "watering")
            plant.save()
    apply_async.assert_not_called()


def test_care_change_on_bed_plant_schedules_nothing(
    user, django_capture_on_commit_callbacks
):
    bed = GardenBed.objects.create(owner=user, name="Bed")
    plant = Plant.objects.create(
        owner=user,
        garden_bed=bed,
        common_name="Tom",
        planted_date=timezone.now().date(),
    )
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            CareTask.objects.create(
                plant=plant,
                created_by=user,
                task_type="watering",
                title="Water",
                scheduled_date=timezone.now(),
            )
    apply_async.assert_not_called()


def test_plant_moved_into_bed_schedules(user, django_capture_on_commit_callbacks):
    plant = _plant(user)
    bed = GardenBed.objects.create(owner=user, name="Bed")
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            plant.garden_bed = bed
            plant.save()
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_bed_delete_schedules(user, django_capture_on_commit_callbacks):
    bed = GardenBed.objects.create(owner=user, name="Bed")
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            bed.delete()
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_profile_arrival_schedules_each_owner_once(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    species = plant.plant_species
    plant.schedule_edited_by_owner = True
    plant.save()
    SpeciesCareProfile.objects.create(
        species=species, watering_days=9, fertilizing_days=30, light="Bright"
    )
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            apply_profile_to_plants(species)
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_plant_delete_schedules(user, django_capture_on_commit_callbacks):
    plant = _plant(user)
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            plant.delete()
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_broker_error_does_not_fail_the_write(user, django_capture_on_commit_callbacks):
    plant = _plant(user)
    cache.clear()
    with patch(APPLY, side_effect=OperationalError("broker down")):
        with django_capture_on_commit_callbacks(execute=True):
            log = log_care(plant, user, "watering")
    assert log.pk is not None


def test_task_retries_when_firebase_unavailable(user):
    with patch(
        "apps.garden_calendar.tasks.rebuild_user_mirror", side_effect=MirrorUnavailable
    ), patch.object(
        rebuild_my_plants_mirror, "retry", side_effect=RuntimeError("retried")
    ) as retry:
        with pytest.raises(RuntimeError, match="retried"):
            rebuild_my_plants_mirror.run(user.id)
    retry.assert_called_once()


@pytest.mark.parametrize(
    "exc",
    [
        RetryError("deadline exceeded", cause=ServiceUnavailable("down")),
        RefreshError("offline"),
    ],
    ids=["retry-error", "auth-refresh-error"],
)
def test_task_retries_when_firestore_call_gives_up(user, exc):
    with patch(
        "apps.garden_calendar.tasks.rebuild_user_mirror", side_effect=exc
    ), patch.object(
        rebuild_my_plants_mirror, "retry", side_effect=RuntimeError("retried")
    ) as retry:
        with pytest.raises(RuntimeError, match="retried"):
            rebuild_my_plants_mirror.run(user.id)
    retry.assert_called_once()


def test_task_for_missing_user_is_a_noop():
    with patch("apps.garden_calendar.tasks.rebuild_user_mirror") as rebuild:
        rebuild_my_plants_mirror.run(999999999)
    rebuild.assert_not_called()


def test_command_rebuilds_one_user(user):
    with patch(
        "apps.garden_calendar.management.commands.rebuild_my_plants_mirror."
        "rebuild_user_mirror",
        return_value=(2, 1),
    ) as rebuild:
        call_command("rebuild_my_plants_mirror", "--user", str(user.id))
    rebuild.assert_called_once()
    assert rebuild.call_args.args[0].pk == user.pk
