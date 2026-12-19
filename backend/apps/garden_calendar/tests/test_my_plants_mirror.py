"""The My Plants Firestore mirror: document shape and per-user rebuild."""

import json
from datetime import timedelta
from unittest.mock import MagicMock, patch

import pytest
from apps.garden_calendar.constants import (
    MIRROR_APPLIED_ACTIONS_LIMIT,
    MIRROR_APPLIED_ACTIONS_WINDOW,
)
from apps.garden_calendar.models import GardenBed, MyPlantsAction, Plant
from apps.garden_calendar.services.my_plants import plant_from_kept_scan, remove_plant
from apps.garden_calendar.services.my_plants_mirror import (
    MirrorUnavailable,
    mirror_document,
    rebuild_user_mirror,
)
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.db import connection
from django.test.utils import CaptureQueriesContext
from django.utils import timezone

pytestmark = pytest.mark.django_db

CLIENT_PATH = "apps.garden_calendar.services.my_plants_mirror.get_firestore_client"


@pytest.fixture
def user():
    return get_user_model().objects.create_user(
        username="mirror-owner",
        email="mirror-owner@example.com",
        password="x" * 16,
        firebase_uid="uid-1",
    )


def _plant(user, name="Monty", sci="Monstera deliciosa"):
    job = ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        decision="kept",
        result={"plant_name": name, "scientific_name": sci, "diagnosis": None},
        local_date=timezone.now().date(),
    )
    return plant_from_kept_scan(job)


def _client(existing_ids=()):
    client = MagicMock()
    collection = client.collection.return_value.document.return_value.collection
    collection = collection.return_value
    collection.document.side_effect = lambda doc_id: MagicMock(id=doc_id)
    collection.list_documents.return_value = [MagicMock(id=i) for i in existing_ids]
    return client


def test_document_has_detail_fields_and_schema(user):
    plant = _plant(user)
    doc = mirror_document(plant)
    for key in (
        "uuid",
        "common_name",
        "health",
        "care",
        "recent_care",
        "health_history",
    ):
        assert key in doc
    assert doc["schema"] == 1
    assert doc["uuid"] == str(plant.uuid)
    assert doc["mirrored_at"]
    json.dumps(doc)


def test_rebuild_writes_active_plants_and_deletes_stale(user):
    a, b = _plant(user, "A"), _plant(user, "B")
    gone = _plant(user, "C")
    remove_plant(gone, user)
    client = _client(existing_ids=["stale-uuid", str(gone.uuid), str(a.uuid)])
    with patch(CLIENT_PATH, return_value=client):
        result = rebuild_user_mirror(user)
    batch = client.batch.return_value
    assert result == (2, 2)
    assert {c.args[0].id for c in batch.set.call_args_list} == {
        str(a.uuid),
        str(b.uuid),
    }
    assert {c.args[0].id for c in batch.delete.call_args_list} == {
        "stale-uuid",
        str(gone.uuid),
    }
    client.collection.assert_called_once_with("users")
    client.collection.return_value.document.assert_called_once_with("uid-1")
    batch.commit.assert_called_once()


def test_rebuild_skips_user_without_firebase_uid(user):
    user.firebase_uid = ""
    user.save(update_fields=["firebase_uid"])
    _plant(user)
    with patch(CLIENT_PATH) as get_client:
        assert rebuild_user_mirror(user) == (0, 0)
    get_client.assert_not_called()


def test_rebuild_raises_when_firebase_unavailable(user):
    with patch(CLIENT_PATH, return_value=None):
        with pytest.raises(MirrorUnavailable):
            rebuild_user_mirror(user)


def test_bed_plant_not_mirrored(user):
    plant = _plant(user)
    bed = GardenBed.objects.create(owner=user, name="Bed")
    Plant.objects.filter(pk=plant.pk).update(garden_bed=bed)
    client = _client()
    with patch(CLIENT_PATH, return_value=client):
        assert rebuild_user_mirror(user) == (0, 0)
    client.batch.return_value.set.assert_not_called()


def test_rebuild_chunks_batches(user):
    for i in range(3):
        _plant(user, f"P{i}")
    client = _client()
    with (
        patch(CLIENT_PATH, return_value=client),
        patch("apps.garden_calendar.services.my_plants_mirror.MIRROR_BATCH_SIZE", 2),
    ):
        rebuild_user_mirror(user)
    assert client.batch.call_count == 2


def _deactivate(user):
    get_user_model().objects.filter(pk=user.pk).update(is_active=False)


def test_rebuild_stops_before_the_next_commit_once_the_account_is_inactive(user):
    for i in range(3):
        _plant(user, f"P{i}")
    client = _client()
    # An account deletion is requested after the first batch lands.
    client.batch.return_value.commit.side_effect = lambda: _deactivate(user)
    with (
        patch(CLIENT_PATH, return_value=client),
        patch("apps.garden_calendar.services.my_plants_mirror.MIRROR_BATCH_SIZE", 2),
    ):
        assert rebuild_user_mirror(user) == (0, 0)
    assert client.batch.return_value.commit.call_count == 1


def test_rebuild_commits_nothing_for_an_account_deactivated_after_it_was_read(user):
    _plant(user)
    _deactivate(user)  # the in-memory user still reads is_active=True
    client = _client()
    with patch(CLIENT_PATH, return_value=client):
        assert rebuild_user_mirror(user) == (0, 0)
    client.batch.return_value.commit.assert_not_called()


def test_rebuild_commits_nothing_once_the_user_row_is_gone(user):
    _plant(user)
    client = _client(existing_ids=["stale-doc"])
    get_user_model().objects.filter(pk=user.pk).delete()
    with patch(CLIENT_PATH, return_value=client):
        assert rebuild_user_mirror(user) == (0, 0)
    client.batch.return_value.commit.assert_not_called()


def _rebuild_query_count(user):
    with patch(CLIENT_PATH, return_value=_client()):
        with CaptureQueriesContext(connection) as ctx:
            rebuild_user_mirror(user)
    return len(ctx)


def test_rebuild_query_count_does_not_grow_with_plants(user):
    _plant(user, "One")
    one = _rebuild_query_count(user)
    for i in range(4):
        _plant(user, f"More{i}")
    five = _rebuild_query_count(user)
    assert five == one


def test_prefetched_document_equals_query_path_document(user):
    """The mirror's prefetched detail data matches the per-plant query path."""
    from apps.garden_calendar.api.my_plants_serializers import MyPlantDetailSerializer
    from apps.garden_calendar.services.my_plants import (
        apply_kept_diagnosis,
        log_care,
        set_health,
    )

    plant = _plant(user)
    job = ScanJob.objects.create(
        user=user,
        plant=plant,
        mode="diagnose",
        status="done",
        decision="kept",
        decided_at=timezone.now(),
        finished_at=timezone.now(),
        result={"diagnosis": {"state": "found", "name": "Root rot"}},
        local_date=timezone.now().date(),
    )
    apply_kept_diagnosis(plant, job)
    set_health(plant, user, "struggling")
    log_care(plant, user, "watering")
    ScanJob.objects.create(
        user=user,
        plant=plant,
        mode="diagnose",
        status="done",
        decision="undecided",
        result={},
        local_date=timezone.now().date(),
    )
    from apps.garden_calendar.services.my_plants_mirror import _mirror_queryset

    prefetched = _mirror_queryset(user).get(pk=plant.pk)
    plain = Plant.objects.get(pk=plant.pk)
    # the plain path has no mp_* prefetches, so the serializer queries
    want = json.loads(
        json.dumps(MyPlantDetailSerializer(plain, context={"request": None}).data)
    )
    got = mirror_document(prefetched)
    assert want["health_history"] and want["pending_rescans"] and want["recent_care"]
    for key in ("health_history", "pending_rescans", "recent_care"):
        assert got[key] == want[key], key


@pytest.mark.parametrize("api_url", ["https://api.example.test", ""])
def test_scan_photo_url_without_request(user, settings, api_url):
    from apps.garden_calendar.api.my_plants_serializers import scan_photo_url

    settings.API_PUBLIC_URL = api_url
    job = ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        result={},
        local_date=timezone.now().date(),
    )
    url = scan_photo_url(None, job, "whole")
    assert url.startswith(api_url) and f"/{job.uuid}/" in url and url.endswith("whole/")


# ------------------------------------------------------------ applied_actions


def _action_row(user, action_id, *, status="applied", age=timedelta(0)):
    row = MyPlantsAction.objects.create(
        user=user,
        action_id=action_id,
        action_type="log_care",
        client_ts=timezone.now(),
        status=status,
        reason="" if status == "applied" else "plant_gone",
    )
    if age:
        MyPlantsAction.objects.filter(pk=row.pk).update(applied_at=timezone.now() - age)
    return row


def _written_docs(client):
    return [c.args[1] for c in client.batch.return_value.set.call_args_list]


def test_mirror_document_defaults_applied_actions_to_empty(user):
    assert mirror_document(_plant(user))["applied_actions"] == []


def test_rebuild_writes_recent_applied_action_ids_on_every_doc(user):
    _plant(user, "A")
    _plant(user, "B")
    _action_row(user, "old", age=timedelta(minutes=2))
    _action_row(user, "new")
    _action_row(user, "refused", status="rejected")
    _action_row(user, "stale", age=MIRROR_APPLIED_ACTIONS_WINDOW + timedelta(seconds=5))
    other = get_user_model().objects.create_user(
        username="someone-else", email="else@example.com", password="x" * 16
    )
    _action_row(other, "not-mine")
    client = _client()
    with patch(CLIENT_PATH, return_value=client):
        rebuild_user_mirror(user)
    docs = _written_docs(client)
    assert len(docs) == 2
    for doc in docs:
        assert doc["applied_actions"] == ["new", "old"]


def test_applied_action_ids_capped_to_the_newest(user):
    _plant(user)
    for i in range(MIRROR_APPLIED_ACTIONS_LIMIT + 5):
        _action_row(user, f"a-{i:03d}", age=timedelta(seconds=300 - i))
    client = _client()
    with patch(CLIENT_PATH, return_value=client):
        rebuild_user_mirror(user)
    ids = _written_docs(client)[0]["applied_actions"]
    assert len(ids) == MIRROR_APPLIED_ACTIONS_LIMIT
    assert ids[0] == f"a-{MIRROR_APPLIED_ACTIONS_LIMIT + 4:03d}"
    assert "a-000" not in ids


def test_rebuild_query_count_constant_with_applied_actions(user):
    _action_row(user, "x-1")
    _action_row(user, "x-2")
    _plant(user, "One")
    one = _rebuild_query_count(user)
    for i in range(4):
        _plant(user, f"More{i}")
    assert _rebuild_query_count(user) == one


def test_mirror_next_tasks_carry_the_task_uuid(user):
    """The phone claims a reminder by the task's uuid (My Plants slice 3)."""
    from apps.garden_calendar.models import CareTask
    from apps.garden_calendar.services.my_plants_mirror import _mirror_queryset

    plant = _plant(user)
    task = CareTask.objects.filter(
        plant=plant, task_type="watering", completed=False, skipped=False
    ).earliest("scheduled_date")

    doc = mirror_document(_mirror_queryset(user).get(pk=plant.pk))

    watering = [t for t in doc["next_tasks"] if t["task_type"] == "watering"]
    assert watering == [
        {
            "uuid": str(task.uuid),
            "task_type": "watering",
            "scheduled_date": watering[0]["scheduled_date"],
        }
    ]
    assert watering[0]["scheduled_date"]
