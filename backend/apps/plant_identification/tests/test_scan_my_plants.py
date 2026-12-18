"""Scan API x My Plants: a re-scan names a plant; keep creates or updates it."""

import uuid
from unittest.mock import patch

import pytest
from apps.garden_calendar.models import Plant
from apps.garden_calendar.services.my_plants import PlantGone, set_health
from apps.plant_identification.scan_models import ScanJob
from apps.plant_identification.tests.test_scan_api import (  # noqa: F401  (autouse fixture)
    BASE,
    _client,
    _create,
    _file,
    _user,
    no_real_checks,
    roots,
)
from django.utils import timezone

pytestmark = pytest.mark.django_db

SCI = "Monstera deliciosa"


def _plant(user, **kw):
    kw.setdefault("common_name", "Monty")
    kw.setdefault("planted_date", timezone.now().date())
    return Plant.objects.create(owner=user, **kw)


def _scan(user, *, plant=None, mode="diagnose", diagnosis=None, **kw):
    fields = {
        "user": user,
        "mode": mode,
        "status": "done",
        "charged_as": mode,
        "decision": "undecided",
        "plant": plant,
        "local_date": timezone.now().date(),
        "result": {
            "plant_name": "Monty",
            "scientific_name": SCI,
            "diagnosis": diagnosis,
        },
    }
    fields.update(kw)
    return ScanJob.objects.create(**fields)


def _keep(client, job):
    return client.post(f"{BASE}{job.uuid}/keep/")


def _create_for(client, plant_value):
    data = {"mode": "identify", "leaf": _file("leaf"), "plant": plant_value}
    return client.post(BASE, data, format="multipart")


def test_create_with_foreign_plant_404():
    owner, other = _user("owner"), _user("other")
    plant = _plant(owner)
    response = _create_for(_client(other), str(plant.uuid))
    assert response.status_code == 404
    assert response.data["code"] == "plant_not_found"
    assert not ScanJob.objects.exists()


def test_create_with_removed_plant_404():
    user = _user()
    plant = _plant(user, is_active=False)
    response = _create_for(_client(user), str(plant.uuid))
    assert response.status_code == 404
    assert response.data["code"] == "plant_not_found"
    assert not ScanJob.objects.exists()


@pytest.mark.parametrize("value", ["not-a-uuid", str(uuid.uuid4())])
def test_create_with_malformed_or_unknown_plant_404(value):
    response = _create_for(_client(_user()), value)
    assert response.status_code == 404
    assert response.data["code"] == "plant_not_found"


def test_create_links_plant():
    user = _user()
    plant = _plant(user)
    response = _create_for(_client(user), str(plant.uuid))
    assert response.status_code == 201
    assert response.data["plant"] == {"uuid": str(plant.uuid), "is_active": True}
    assert ScanJob.objects.get(uuid=response.data["id"]).plant_id == plant.pk


def test_create_without_plant_has_null_plant():
    response = _create(_client(_user()), "identify")
    assert response.status_code == 201
    assert response.data["plant"] is None


def test_keep_unlinked_creates_plant_and_returns_uuid():
    user = _user()
    job = _scan(user)
    response = _keep(_client(user), job)
    assert response.status_code == 200
    plant = Plant.objects.get(owner=user)
    assert response.data["plant"] == {"uuid": str(plant.uuid), "is_active": True}
    job.refresh_from_db()
    assert job.plant_id == plant.pk


def test_double_keep_returns_same_plant():
    user = _user()
    job = _scan(user)
    client = _client(user)
    first = _keep(client, job)
    second = _keep(client, job)
    assert first.status_code == second.status_code == 200
    assert first.data["plant"] == second.data["plant"]
    assert Plant.objects.filter(owner=user).count() == 1


def test_keep_linked_rescan_updates_health():
    user = _user()
    plant = _plant(user)
    job = _scan(user, plant=plant, diagnosis={"state": "found", "name": "Root rot"})
    response = _keep(_client(user), job)
    assert response.status_code == 200
    plant.refresh_from_db()
    assert plant.health_status == "fair"
    assert plant.health_summary == "Root rot"
    assert Plant.objects.filter(owner=user).count() == 1


def test_keep_rescan_of_removed_plant_does_not_resurrect():
    user = _user()
    plant = _plant(user)
    job = _scan(user, plant=plant, diagnosis={"state": "found", "name": "Root rot"})
    Plant.objects.filter(pk=plant.pk).update(is_active=False)
    response = _keep(_client(user), job)
    assert response.status_code == 200
    plant.refresh_from_db()
    assert plant.is_active is False
    assert plant.health_status != "fair"
    assert response.data["plant"] == {"uuid": str(plant.uuid), "is_active": False}
    assert response.data["decision"] == "removed"
    assert response.data["result"] is None
    job.refresh_from_db()
    assert job.decision == "removed"
    assert job.result is None


def test_dismiss_rescan_leaves_plant_health():
    user = _user()
    plant = _plant(user)
    before = plant.health_status
    job = _scan(user, plant=plant, diagnosis={"state": "found", "name": "Root rot"})
    response = _client(user).post(f"{BASE}{job.uuid}/dismiss/")
    assert response.status_code == 204
    plant.refresh_from_db()
    assert plant.health_status == before
    assert plant.is_active is True


def test_remove_linked_scan_keeps_plant():
    user = _user()
    plant = _plant(user)
    job = _scan(user, plant=plant, decision="kept")
    response = _client(user).post(f"{BASE}{job.uuid}/remove/")
    assert response.status_code == 204
    plant.refresh_from_db()
    assert plant.is_active is True


def test_repeat_keep_does_not_overwrite_newer_hand_health():
    user = _user()
    plant = _plant(user)
    job = _scan(user, plant=plant, diagnosis={"state": "found", "name": "Root rot"})
    client = _client(user)
    assert _keep(client, job).status_code == 200
    plant.refresh_from_db()
    assert plant.health_status == "fair"
    set_health(plant, user, "healthy")
    plant.refresh_from_db()
    stamp = plant.health_updated_at
    assert _keep(client, job).status_code == 200
    plant.refresh_from_db()
    assert plant.health_status == "healthy"
    assert plant.health_source == "manual"
    assert plant.health_updated_at == stamp


def test_create_foreign_plant_404_even_when_allowance_exhausted():
    owner, other = _user("owner"), _user("other")
    plant = _plant(owner)
    client = _client(other)
    first = _create(client, "identify")
    assert first.status_code == 201
    ScanJob.objects.filter(uuid=first.data["id"]).update(
        status="done", charged_as="identify"
    )
    for _ in range(5):
        _scan(other, mode="identify", decision="kept")
    assert _create(client, "identify").status_code == 429
    response = _create_for(client, str(plant.uuid))
    assert response.status_code == 404
    assert response.data["code"] == "plant_not_found"


def test_create_plant_removed_mid_create_404_and_no_job():
    user = _user()
    plant = _plant(user)
    with patch(
        "apps.plant_identification.api.scan_views.link_rescan",
        side_effect=PlantGone(plant.pk),
    ):
        response = _create_for(_client(user), str(plant.uuid))
    assert response.status_code == 404
    assert response.data["code"] == "plant_not_found"
    assert not ScanJob.objects.exists()
