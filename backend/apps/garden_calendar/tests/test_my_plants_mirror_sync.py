"""Changes to a user's plants schedule one coalesced mirror rebuild."""

from datetime import timedelta
from io import StringIO
from unittest.mock import patch

import pytest
from apps.garden_calendar.constants import (
    MIRROR_PENDING_KEY,
    MIRROR_REBUILD_LOCK_KEY,
    MIRROR_REBUILD_LOCK_MAX_RETRIES,
    MIRROR_REBUILD_LOCK_RETRY_SECONDS,
    MIRROR_REBUILD_LOCK_SECONDS,
)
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
from apps.plant_identification.scan_jobs import erase_scan, expire_undecided_jobs
from apps.plant_identification.scan_models import ScanJob
from apps.plant_identification.services.scan_keep import keep_scan
from apps.plant_identification.tasks import _finalize
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.management import call_command
from django.core.management.base import CommandError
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


# ------------------------------------------- scan changes made with .update()


def _rescan(user, plant, **fields):
    values = {
        "user": user,
        "mode": "identify",
        "status": "done",
        "decision": "undecided",
        "result": {"plant_name": "Monty", "scientific_name": "Monstera deliciosa"},
        "local_date": timezone.now().date(),
        "plant": plant,
    }
    values.update(fields)
    return ScanJob.objects.create(**values)


def test_remove_kept_linked_scan_schedules_rebuild(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    job = _rescan(user, plant, decision="kept")
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            assert erase_scan(job.pk, "removed", from_decisions=("kept",))
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_unlinked_scan_erase_schedules_nothing(
    user, django_capture_on_commit_callbacks
):
    job = ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        decision="undecided",
        result={},
        local_date=timezone.now().date(),
    )
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            assert erase_scan(job.pk, "dismissed", from_decisions=("undecided",))
    apply_async.assert_not_called()


def test_expired_linked_rescan_schedules_rebuild(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    job = _rescan(user, plant)
    ScanJob.objects.filter(pk=job.pk).update(
        finished_at=timezone.now() - timedelta(days=3)
    )
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            assert expire_undecided_jobs() == 1
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


@pytest.mark.parametrize("outcome", ["done", "failed"])
def test_rescan_finishing_schedules_rebuild(
    user, outcome, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    job = _rescan(user, plant, status="processing", result=None)
    cache.clear()
    with patch(APPLY) as apply_async, patch(
        "apps.plant_identification.tasks._enqueue_notify"
    ):
        with django_capture_on_commit_callbacks(execute=True):
            assert _finalize(
                job.pk,
                outcome,
                charged_as="identify" if outcome == "done" else "",
                result={"plant_name": "Monty"} if outcome == "done" else None,
            )
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_cancelled_linked_rescan_schedules_rebuild(
    user, django_capture_on_commit_callbacks
):
    from rest_framework.test import APIClient

    plant = _plant(user)
    job = _rescan(user, plant, status="processing", result=None)
    client = APIClient()
    client.force_authenticate(user)
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            response = client.post(
                f"/api/v1/plant-identification/scans/{job.uuid}/cancel/"
            )
    assert response.status_code == 200, response.content
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


def test_keeping_linked_rescan_schedules_rebuild(
    user, django_capture_on_commit_callbacks
):
    plant = _plant(user)
    job = _rescan(user, plant)
    cache.clear()
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            assert keep_scan(job) is True
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


# ------------------------------------------- enqueue failure frees the key


def test_enqueue_failure_frees_the_pending_key(
    user, django_capture_on_commit_callbacks
):
    key = MIRROR_PENDING_KEY.format(user_id=user.id)
    with patch(APPLY, side_effect=OperationalError("broker down")):
        with django_capture_on_commit_callbacks(execute=True):
            schedule_mirror_rebuild(user.id)
    assert cache.get(key) is None
    with patch(APPLY) as apply_async:
        with django_capture_on_commit_callbacks(execute=True):
            schedule_mirror_rebuild(user.id)
    apply_async.assert_called_once_with(args=[user.id], countdown=3)


# ------------------------------------------- accounts pending deletion


def _deactivate(user):
    get_user_model().objects.filter(pk=user.pk).update(is_active=False)
    user.refresh_from_db()


def test_task_skips_inactive_user(user):
    _deactivate(user)
    with patch("apps.garden_calendar.tasks.rebuild_user_mirror") as rebuild:
        rebuild_my_plants_mirror.run(user.id)
    rebuild.assert_not_called()


def test_command_all_skips_inactive_users(user):
    _deactivate(user)
    active = get_user_model().objects.create_user(
        username="sync-active",
        email="sync-active@example.com",
        password="x" * 16,
        firebase_uid="uid-sync-active",
    )
    with patch(
        "apps.garden_calendar.management.commands.rebuild_my_plants_mirror."
        "rebuild_user_mirror",
        return_value=(0, 0),
    ) as rebuild:
        call_command("rebuild_my_plants_mirror", "--all", stdout=StringIO())
    assert [c.args[0].pk for c in rebuild.call_args_list] == [active.pk]


def test_command_refuses_inactive_user(user):
    _deactivate(user)
    with patch(
        "apps.garden_calendar.management.commands.rebuild_my_plants_mirror."
        "rebuild_user_mirror"
    ) as rebuild:
        with pytest.raises(CommandError, match="inactive"):
            call_command("rebuild_my_plants_mirror", "--user", str(user.id))
    rebuild.assert_not_called()


# ------------------------------------------- one rebuild per user at a time


def test_task_waits_when_another_rebuild_holds_the_lock(user):
    lock_key = MIRROR_REBUILD_LOCK_KEY.format(user_id=user.id)
    cache.add(lock_key, 1, MIRROR_REBUILD_LOCK_SECONDS)
    with patch("apps.garden_calendar.tasks.rebuild_user_mirror") as rebuild, patch(
        APPLY
    ) as apply_async, patch.object(rebuild_my_plants_mirror, "retry") as retry:
        rebuild_my_plants_mirror.run(user.id, lock_waits=2)
    rebuild.assert_not_called()
    # A lock wait is a fresh message, not a retry: it leaves the Firestore
    # retry count alone.
    retry.assert_not_called()
    apply_async.assert_called_once()
    assert apply_async.call_args.kwargs["kwargs"] == {
        "user_id": user.id,
        "lock_waits": 3,
    }
    assert (
        apply_async.call_args.kwargs["countdown"] == MIRROR_REBUILD_LOCK_RETRY_SECONDS
    )
    assert cache.get(lock_key) == 1


def test_lock_wait_carries_the_firestore_retry_count_over(user):
    cache.add(MIRROR_REBUILD_LOCK_KEY.format(user_id=user.id), 1, 60)
    rebuild_my_plants_mirror.push_request(retries=2)
    try:
        with patch("apps.garden_calendar.tasks.rebuild_user_mirror"), patch(
            APPLY
        ) as apply_async:
            rebuild_my_plants_mirror.run(user.id)
    finally:
        rebuild_my_plants_mirror.pop_request()
    assert apply_async.call_args.kwargs["retries"] == 2


def test_task_stops_waiting_after_the_lock_wait_cap(user):
    lock_key = MIRROR_REBUILD_LOCK_KEY.format(user_id=user.id)
    cache.add(lock_key, 1, MIRROR_REBUILD_LOCK_SECONDS)
    with patch("apps.garden_calendar.tasks.rebuild_user_mirror") as rebuild, patch(
        APPLY
    ) as apply_async:
        rebuild_my_plants_mirror.run(
            user.id, lock_waits=MIRROR_REBUILD_LOCK_MAX_RETRIES
        )
    rebuild.assert_not_called()
    apply_async.assert_not_called()


def test_firestore_error_still_retries_after_lock_waits(user):
    """Lock waits used to share ``request.retries`` with Firestore errors:
    after them, a Firestore error got no retry at all."""
    real_add = cache.add
    busy = iter([False] * 5)

    def add(key, *args, **kwargs):
        if key == MIRROR_REBUILD_LOCK_KEY.format(user_id=user.id):
            return next(busy, True) and real_add(key, *args, **kwargs)
        return real_add(key, *args, **kwargs)

    def requeue(*args, **kwargs):
        return rebuild_my_plants_mirror.apply(
            kwargs=kwargs["kwargs"], retries=kwargs.get("retries", 0)
        )

    with patch("apps.garden_calendar.tasks.cache.add", side_effect=add), patch(
        APPLY, side_effect=requeue
    ), patch(
        "apps.garden_calendar.tasks.rebuild_user_mirror",
        side_effect=ServiceUnavailable("down"),
    ) as rebuild:
        rebuild_my_plants_mirror.apply(args=(user.id,))
    # The first try plus max_retries (3) Firestore retries.
    assert rebuild.call_count == 1 + rebuild_my_plants_mirror.max_retries


def test_task_releases_the_lock(user):
    lock_key = MIRROR_REBUILD_LOCK_KEY.format(user_id=user.id)
    with patch("apps.garden_calendar.tasks.rebuild_user_mirror"):
        rebuild_my_plants_mirror.run(user.id)
    assert cache.get(lock_key) is None
    with patch(
        "apps.garden_calendar.tasks.rebuild_user_mirror", side_effect=MirrorUnavailable
    ), patch.object(
        rebuild_my_plants_mirror, "retry", side_effect=RuntimeError("retried")
    ):
        with pytest.raises(RuntimeError):
            rebuild_my_plants_mirror.run(user.id)
    assert cache.get(lock_key) is None


def test_lock_wait_outlasts_a_dead_holder():
    assert (
        MIRROR_REBUILD_LOCK_RETRY_SECONDS * MIRROR_REBUILD_LOCK_MAX_RETRIES
        > MIRROR_REBUILD_LOCK_SECONDS
    )
