"""The My Plants action applier: queued phone actions, applied once, in order."""

import threading
import time
from datetime import timedelta
from unittest.mock import patch

import pytest
from apps.garden_calendar.constants import MY_PLANTS_ACTION_TYPES
from apps.garden_calendar.models import CareLog, CareTask, MyPlantsAction, Plant
from apps.garden_calendar.services import my_plants, my_plants_actions
from apps.garden_calendar.services.my_plants import (
    plant_from_kept_scan,
    remove_plant,
    seed_schedule,
)
from apps.garden_calendar.services.my_plants_actions import (
    ActionResult,
    apply_action,
    apply_actions,
)
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.db import connection, transaction
from django.utils import timezone

pytestmark = pytest.mark.django_db

SCI = "Monstera deliciosa"


def _user(name="act-owner"):
    return get_user_model().objects.create_user(
        username=name, email=f"{name}@example.com", password="x" * 16
    )


@pytest.fixture
def user():
    return _user()


def _scan(user, *, status="done", decision="kept", **kw):
    return ScanJob.objects.create(
        user=user,
        mode="identify",
        status=status,
        decision=decision,
        result={"plant_name": "Monty", "scientific_name": SCI, "diagnosis": None},
        local_date=timezone.now().date(),
        **kw,
    )


def _plant(user):
    return plant_from_kept_scan(_scan(user))


def _ts(seconds=0):
    return timezone.now() + timedelta(seconds=seconds)


def _action(action_id, action_type, payload, ts):
    return {
        "action_id": action_id,
        "action_type": action_type,
        "payload": payload,
        "client_ts": ts,
    }


def test_every_action_type_has_a_payload_serializer():
    assert set(my_plants_actions._SERIALIZERS) == set(MY_PLANTS_ACTION_TYPES)


def test_log_care_action_applies_once(user):
    plant = _plant(user)
    payload = {"plant": str(plant.uuid), "activity": "watering"}
    with patch.object(
        my_plants_actions.service, "log_care", wraps=my_plants.log_care
    ) as spy:
        first = apply_action(user, "a-1", "log_care", payload, _ts())
        second = apply_action(user, "a-1", "log_care", payload, _ts())
    assert first == ActionResult("a-1", "applied")
    assert second == ActionResult("a-1", "applied")
    assert spy.call_count == 1
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    row = MyPlantsAction.objects.get(user=user, action_id="a-1")
    assert row.status == "applied" and row.reason == ""
    assert row.action_type == "log_care"


def test_stored_rejection_is_returned_unchanged(user):
    first = apply_action(user, "a-2", "teleport", {}, _ts())
    second = apply_action(user, "a-2", "teleport", {}, _ts())
    assert first == second == ActionResult("a-2", "rejected", "unknown_type")
    assert MyPlantsAction.objects.filter(user=user, action_id="a-2").count() == 1


def test_same_action_id_is_per_user(user):
    other = _user("act-other")
    mine, theirs = _plant(user), _plant(other)
    apply_action(user, "same", "set_health", _health(mine, "struggling"), _ts())
    result = apply_action(
        other, "same", "set_health", _health(theirs, "struggling"), _ts()
    )
    assert result.status == "applied"
    theirs.refresh_from_db()
    assert theirs.health_status == "struggling"


def _health(plant, status):
    return {"plant": str(plant.uuid), "status": status}


def test_action_on_removed_plant_is_rejected_plant_gone(user):
    plant = _plant(user)
    remove_plant(plant, user)
    result = apply_action(
        user,
        "a-3",
        "log_care",
        {"plant": str(plant.uuid), "activity": "watering"},
        _ts(),
    )
    assert result == ActionResult("a-3", "rejected", "plant_gone")
    assert not CareLog.objects.filter(plant=plant).exists()
    row = MyPlantsAction.objects.get(user=user, action_id="a-3")
    assert (row.status, row.reason) == ("rejected", "plant_gone")


def test_remove_of_already_removed_own_plant_is_applied(user):
    plant = _plant(user)
    remove_plant(plant, user)
    payload = {"plant": str(plant.uuid)}
    with patch.object(
        my_plants_actions.service, "remove_plant", wraps=my_plants.remove_plant
    ) as spy:
        first = apply_action(user, "r-1", "remove", payload, _ts())
        second = apply_action(user, "r-2", "remove", payload, _ts())
    assert first == ActionResult("r-1", "applied")
    assert second == ActionResult("r-2", "applied")
    assert spy.call_count == 0
    rows = MyPlantsAction.objects.filter(user=user, action_id__in=["r-1", "r-2"])
    assert {(r.status, r.reason) for r in rows} == {("applied", "")}


def test_remove_of_other_users_removed_plant_is_plant_gone(user):
    other = _user("act-removed-other")
    theirs = _plant(other)
    remove_plant(theirs, other)
    result = apply_action(user, "r-3", "remove", {"plant": str(theirs.uuid)}, _ts())
    assert result == ActionResult("r-3", "rejected", "plant_gone")


def test_remove_of_unknown_plant_is_plant_gone(user):
    result = apply_action(
        user, "r-4", "remove", {"plant": "00000000-0000-4000-8000-000000000000"}, _ts()
    )
    assert result == ActionResult("r-4", "rejected", "plant_gone")


def test_action_on_other_users_plant_is_rejected_plant_gone(user):
    other = _user("act-victim")
    theirs = _plant(other)
    before = (theirs.common_name, theirs.health_status)
    for action_id, action_type, payload in [
        ("x-1", "edit", {"plant": str(theirs.uuid), "common_name": "Mine now"}),
        ("x-2", "set_health", _health(theirs, "struggling")),
        ("x-3", "log_care", {"plant": str(theirs.uuid), "activity": "watering"}),
        ("x-4", "remove", {"plant": str(theirs.uuid)}),
        ("x-5", "set_schedule", {"plant": str(theirs.uuid), "watering_days": 3}),
    ]:
        result = apply_action(user, action_id, action_type, payload, _ts())
        assert result == ActionResult(action_id, "rejected", "plant_gone")
    theirs.refresh_from_db()
    assert (theirs.common_name, theirs.health_status) == before
    assert theirs.is_active
    assert not theirs.schedule_edited_by_owner
    assert not CareLog.objects.filter(plant=theirs).exists()


def test_invalid_payload_rejected(user):
    plant = _plant(user)
    task = CareTask.objects.get(plant=plant, task_type="watering", completed=False)
    interval = task.recurrence_interval_days
    result = apply_action(
        user,
        "a-4",
        "set_schedule",
        {"plant": str(plant.uuid), "watering_days": 0},
        _ts(),
    )
    assert result == ActionResult("a-4", "rejected", "invalid_payload")
    task.refresh_from_db()
    assert task.recurrence_interval_days == interval
    plant.refresh_from_db()
    assert not plant.schedule_edited_by_owner


@pytest.mark.parametrize(
    "action_type,payload",
    [
        ("log_care", {"activity": "watering"}),  # no plant
        ("log_care", {"plant": "not-a-uuid", "activity": "watering"}),
        ("set_health", {"plant": "PLANT", "status": "diseased"}),  # not by hand
        ("edit", {"plant": "PLANT", "common_name": "x" * 201}),
        ("keep_scan", {"scan": "nope"}),
        ("remove", "not a dict"),
    ],
)
def test_bad_payloads_rejected_invalid_payload(user, action_type, payload):
    plant = _plant(user)
    if isinstance(payload, dict) and payload.get("plant") == "PLANT":
        payload = {**payload, "plant": str(plant.uuid)}
    result = apply_action(user, "bad", action_type, payload, _ts())
    assert result == ActionResult("bad", "rejected", "invalid_payload")


def test_rejection_after_partial_work_rolls_the_work_back(user):
    """A service that writes and then raises PlantGone leaves nothing behind,
    and the action is still recorded as rejected."""
    plant = _plant(user)

    def writes_then_gone(target, who, activity, logged_at=None):
        CareLog.objects.create(plant=target, user=who, activity_type=activity)
        raise my_plants.PlantGone(target.pk)

    with patch.object(
        my_plants_actions.service, "log_care", side_effect=writes_then_gone
    ):
        result = apply_action(
            user,
            "partial",
            "log_care",
            {"plant": str(plant.uuid), "activity": "watering"},
            _ts(),
        )
    assert result == ActionResult("partial", "rejected", "plant_gone")
    assert not CareLog.objects.filter(plant=plant).exists()
    row = MyPlantsAction.objects.get(user=user, action_id="partial")
    assert (row.status, row.reason) == ("rejected", "plant_gone")


def test_unknown_type_rejected(user):
    result = apply_action(user, "a-5", "water_everything", {}, _ts())
    assert result == ActionResult("a-5", "rejected", "unknown_type")
    row = MyPlantsAction.objects.get(user=user, action_id="a-5")
    assert (row.status, row.reason) == ("rejected", "unknown_type")


def test_each_plant_action_applies(user):
    plant = _plant(user)
    ref = str(plant.uuid)
    results = apply_actions(
        user,
        [
            _action("p-1", "set_health", _health(plant, "struggling"), _ts(1)),
            _action(
                "p-2",
                "set_schedule",
                {"plant": ref, "watering_days": 3, "reminders_enabled": False},
                _ts(2),
            ),
            _action("p-3", "edit", {"plant": ref, "notes": "by the window"}, _ts(3)),
            _action("p-4", "log_care", {"plant": ref, "activity": "watering"}, _ts(4)),
            _action("p-5", "remove", {"plant": ref}, _ts(5)),
        ],
    )
    assert [r.status for r in results] == ["applied"] * 5
    plant.refresh_from_db()
    assert plant.health_status == "struggling" and plant.health_source == "manual"
    assert plant.schedule_edited_by_owner and not plant.reminders_enabled
    assert plant.notes == "by the window"
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1
    assert not plant.is_active


def test_batch_applies_in_client_ts_order(user):
    plant = _plant(user)
    ref = str(plant.uuid)
    results = apply_actions(
        user,
        [
            _action("b-2", "edit", {"plant": ref, "common_name": "B"}, _ts(2)),
            _action("b-1", "edit", {"plant": ref, "common_name": "A"}, _ts(1)),
        ],
    )
    assert [r.action_id for r in results] == ["b-1", "b-2"]
    plant.refresh_from_db()
    assert plant.common_name == "B"


def test_batch_ties_break_on_action_id(user):
    plant = _plant(user)
    ref = str(plant.uuid)
    ts = _ts()
    apply_actions(
        user,
        [
            _action("t-b", "edit", {"plant": ref, "common_name": "B"}, ts),
            _action("t-a", "edit", {"plant": ref, "common_name": "A"}, ts),
        ],
    )
    plant.refresh_from_db()
    assert plant.common_name == "B"


def test_batch_continues_after_rejection(user):
    plant = _plant(user)
    results = apply_actions(
        user,
        [
            _action("c-1", "nonsense", {}, _ts(1)),
            _action("c-2", "set_health", _health(plant, "thriving"), _ts(2)),
        ],
    )
    assert results == [
        ActionResult("c-1", "rejected", "unknown_type"),
        ActionResult("c-2", "applied"),
    ]


def test_unexpected_error_propagates_and_records_nothing(user):
    plant = _plant(user)
    payload = {"plant": str(plant.uuid), "common_name": "Boom"}
    with patch.object(
        my_plants_actions.service, "edit_plant", side_effect=RuntimeError("boom")
    ):
        with pytest.raises(RuntimeError):
            apply_action(user, "e-1", "edit", payload, _ts())
    assert not MyPlantsAction.objects.filter(action_id="e-1").exists()
    plant.refresh_from_db()
    assert plant.common_name != "Boom"


def test_batch_turns_an_unexpected_error_into_rejected_error(user):
    plant = _plant(user)
    with patch.object(
        my_plants_actions.service, "edit_plant", side_effect=RuntimeError("boom")
    ):
        results = apply_actions(
            user,
            [
                _action(
                    "e-2", "edit", {"plant": str(plant.uuid), "notes": "n"}, _ts(1)
                ),
                _action("e-3", "set_health", _health(plant, "fair"), _ts(2)),
            ],
        )
    assert results == [
        ActionResult("e-2", "rejected", "error"),
        ActionResult("e-3", "applied"),
    ]
    # Nothing was recorded for the failed one, so a later flush retries it.
    assert not MyPlantsAction.objects.filter(action_id="e-2").exists()


def test_keep_scan_action_creates_plant(user):
    job = _scan(user, decision="undecided", finished_at=timezone.now())
    result = apply_action(user, "k-1", "keep_scan", {"scan": str(job.uuid)}, _ts())
    assert result == ActionResult("k-1", "applied")
    job.refresh_from_db()
    assert job.decision == "kept"
    plant = Plant.objects.get(owner=user)
    assert job.plant_id == plant.pk
    assert plant.common_name == "Monty"
    assert CareTask.objects.filter(plant=plant, task_type="watering").count() == 1


def test_keep_scan_action_on_dismissed_scan_rejected_not_undecided(user):
    job = _scan(user, decision="dismissed", finished_at=timezone.now())
    result = apply_action(user, "k-2", "keep_scan", {"scan": str(job.uuid)}, _ts())
    assert result == ActionResult("k-2", "rejected", "not_undecided")
    job.refresh_from_db()
    assert job.decision == "dismissed"
    assert not Plant.objects.filter(owner=user).exists()


def test_keep_scan_action_on_other_users_scan_rejected_scan_not_found(user):
    other = _user("act-scan-other")
    job = _scan(other, decision="undecided", finished_at=timezone.now())
    result = apply_action(user, "k-3", "keep_scan", {"scan": str(job.uuid)}, _ts())
    assert result == ActionResult("k-3", "rejected", "scan_not_found")
    job.refresh_from_db()
    assert job.decision == "undecided"
    assert not Plant.objects.exists()


@pytest.mark.django_db(transaction=True)
def test_concurrent_apply_of_one_id_runs_the_service_once():
    """Two callers (the flush endpoint and the beat sweep) apply the same id at
    once: the second blocks on the first's uncommitted action row, then gets
    the winner's stored result without running the service again."""
    owner = _user("act-concurrent")
    plant = Plant.objects.create(
        owner=owner, common_name="P", planted_date=timezone.now().date()
    )
    seed_schedule(plant)
    payload = _health(plant, "struggling")
    first_applied = threading.Event()
    results: list[ActionResult] = []
    errors: list[Exception] = []

    def first() -> None:
        try:
            with transaction.atomic():
                results.append(
                    apply_action(owner, "race", "set_health", payload, _ts())
                )
                first_applied.set()
                time.sleep(1.0)  # hold the uncommitted row while the second arrives
        except Exception as exc:  # pragma: no cover - surfaced by the assert
            errors.append(exc)
            first_applied.set()
        finally:
            connection.close()

    def second() -> None:
        try:
            first_applied.wait()
            results.append(apply_action(owner, "race", "set_health", payload, _ts()))
        except Exception as exc:  # pragma: no cover - surfaced by the assert
            errors.append(exc)
        finally:
            connection.close()

    with patch.object(
        my_plants_actions.service, "set_health", wraps=my_plants.set_health
    ) as spy:
        threads = [threading.Thread(target=first), threading.Thread(target=second)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()

    assert not errors, errors
    assert results == [ActionResult("race", "applied")] * 2
    assert spy.call_count == 1
    assert MyPlantsAction.objects.filter(action_id="race").count() == 1
    assert CareLog.objects.filter(plant=plant, activity_type="observation").count() == 1


# ------------------------------------------------- log_care keeps its tap time


def _water_at(user, plant, action_id, client_ts):
    payload = {"plant": str(plant.uuid), "activity": "watering"}
    return apply_action(user, action_id, "log_care", payload, client_ts)


def _pending_watering(plant):
    return CareTask.objects.get(
        plant=plant, task_type="watering", completed=False, skipped=False
    )


def test_log_care_action_logs_at_client_ts_and_schedules_from_it(user):
    plant = _plant(user)
    due = _pending_watering(plant)
    # Late: due a day ago, watered (offline) 3 hours ago, applied now. The
    # task existed before the tap (log_care never completes a later one).
    CareTask.objects.filter(pk=due.pk).update(
        scheduled_date=timezone.now() - timedelta(days=1),
        created_at=timezone.now() - timedelta(days=8),
    )
    tapped = timezone.now() - timedelta(hours=3)
    assert _water_at(user, plant, "t-1", tapped).status == "applied"
    log = CareLog.objects.get(plant=plant, activity_type="watering")
    assert abs(log.log_date - tapped) < timedelta(seconds=1)
    done = CareTask.objects.get(pk=due.pk)
    assert abs(done.completed_at - tapped) < timedelta(seconds=1)
    interval = done.recurrence_interval_days
    nxt = _pending_watering(plant)
    assert abs(nxt.scheduled_date - (tapped + timedelta(days=interval))) < timedelta(
        seconds=1
    )


def test_log_care_action_older_than_seven_days_is_clamped(user):
    plant = _plant(user)
    before = timezone.now()
    _water_at(user, plant, "t-2", before - timedelta(days=30))
    log = CareLog.objects.get(plant=plant, activity_type="watering")
    assert abs(log.log_date - (before - timedelta(days=7))) < timedelta(seconds=5)


def test_log_care_action_from_the_future_is_clamped_to_now(user):
    plant = _plant(user)
    _water_at(user, plant, "t-3", timezone.now() + timedelta(days=2))
    log = CareLog.objects.get(plant=plant, activity_type="watering")
    assert abs(log.log_date - timezone.now()) < timedelta(seconds=5)


def test_backdated_double_tap_logs_once(user):
    plant = _plant(user)
    tapped = timezone.now() - timedelta(hours=3)
    _water_at(user, plant, "t-4", tapped)
    _water_at(user, plant, "t-5", tapped + timedelta(seconds=5))
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 1


def test_backdated_log_is_not_a_double_tap_of_a_log_now(user):
    plant = _plant(user)
    _water_at(user, plant, "t-6", timezone.now())
    _water_at(user, plant, "t-7", timezone.now() - timedelta(hours=5))
    assert CareLog.objects.filter(plant=plant, activity_type="watering").count() == 2
