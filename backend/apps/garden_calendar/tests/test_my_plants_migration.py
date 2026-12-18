"""The one-time migration into My Plants (migrate_my_plants).

Only the Firestore client is faked; the database is real.
"""

import uuid
from io import StringIO
from unittest.mock import MagicMock, patch

import pytest
from apps.garden_calendar.constants import IDENTIFIED_PLANTS_COLLECTION
from apps.garden_calendar.models import CareTask, GardenBed, Plant
from apps.garden_calendar.services.my_plants_migration import (
    apply_plan,
    dedup_key,
    plan_user,
)
from apps.plant_identification.models import PlantSpecies, UserPlant
from apps.plant_identification.scan_models import ScanJob
from apps.users.models import UserPlantCollection
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.core.management import call_command
from django.utils import timezone
from google.api_core.exceptions import ServiceUnavailable

pytestmark = pytest.mark.django_db

MODULE = "apps.garden_calendar.services.my_plants_migration"
CLIENT_PATH = f"{MODULE}.get_firestore_client"
REBUILD_PATH = f"{MODULE}.schedule_mirror_rebuild"
SIGNAL_REBUILD_PATH = "apps.garden_calendar.mirror_signals.schedule_mirror_rebuild"


@pytest.fixture(autouse=True)
def _clear_cache():
    cache.clear()
    yield
    cache.clear()


def _user(name="migrate-owner", uid="uid-migrate-1"):
    return get_user_model().objects.create_user(
        username=name,
        email=f"{name}@example.com",
        password="x" * 16,
        firebase_uid=uid,
    )


@pytest.fixture
def user():
    return _user()


def _doc(doc_id, data):
    doc = MagicMock()
    doc.id = doc_id
    doc.to_dict.return_value = data
    return doc


def _client(docs):
    client = MagicMock()
    users = client.collection.return_value
    plants = users.document.return_value.collection.return_value
    plants.stream.return_value = docs
    return client


def _kept_job(user, name="Monty", scientific="Monstera deliciosa"):
    return ScanJob.objects.create(
        user=user,
        mode="identify",
        status="done",
        decision="kept",
        result={"plant_name": name, "scientific_name": scientific, "diagnosis": None},
        local_date=timezone.now().date(),
    )


def _garden_plant(user, name, scientific="", bed=None):
    return Plant.objects.create(
        owner=user,
        common_name=name,
        scientific_name=scientific,
        garden_bed=bed,
        planted_date=timezone.now().date(),
    )


def _user_plant(user, nickname="", species=None, **extra):
    collection, _ = UserPlantCollection.objects.get_or_create(user=user, name="Mine")
    return UserPlant.objects.create(
        user=user, collection=collection, nickname=nickname, species=species, **extra
    )


def _plan(user, docs):
    with patch(CLIENT_PATH, return_value=_client(docs)):
        return plan_user(user)


def _run(user, docs, *args):
    out = StringIO()
    with patch(CLIENT_PATH, return_value=_client(docs)):
        call_command("migrate_my_plants", "--user", str(user.pk), *args, stdout=out)
    return out.getvalue()


def test_dedup_key_ignores_case_space_and_cultivar_quotes():
    assert dedup_key("  Golden  Pothos ", "Epipremnum aureum ‘Marble Queen’") == (
        dedup_key("golden pothos", "EPIPREMNUM   aureum 'Marble Queen'")
    )
    assert dedup_key("Pothos", "Epipremnum aureum 'Marble Queen'") == (
        "pothos",
        "epipremnum aureum",
    )
    assert dedup_key("Pothos", "Epipremnum aureum") != dedup_key(
        "Pothos", "Monstera deliciosa"
    )


def test_firestore_reads_the_users_identified_plants(user):
    client = _client([])
    with patch(CLIENT_PATH, return_value=client):
        plan_user(user)
    client.collection.assert_called_with("users")
    client.collection.return_value.document.assert_called_with(user.firebase_uid)
    client.collection.return_value.document.return_value.collection.assert_called_with(
        IDENTIFIED_PLANTS_COLLECTION
    )


def test_firestore_plant_with_kept_scan_links_scan(user):
    job = _kept_job(user)
    doc = _doc(
        str(job.uuid),
        {"name": "Monty", "scientificName": "Monstera deliciosa", "description": "x"},
    )
    plan = _plan(user, [doc])
    assert [c.scan_id for c in plan.link_scan] == [str(job.uuid)]
    assert plan.create == []

    with patch(REBUILD_PATH) as rebuild:
        counts = apply_plan(user, plan)
    rebuild.assert_called_once_with(user.id)
    job.refresh_from_db()
    assert job.plant_id is not None
    assert counts["linked"] == 1
    assert counts["created"] == 0


def test_firestore_plant_without_scan_created_with_schedule(user):
    species = PlantSpecies.objects.create(scientific_name="Ficus lyrata")
    doc = _doc(
        str(uuid.uuid4()),
        {
            "name": "Fiddle",
            "scientificName": "ficus LYRATA",
            "description": "A long AI description that must not become notes.",
        },
    )
    plan = _plan(user, [doc])
    assert [c.common_name for c in plan.create] == ["Fiddle"]

    with patch(REBUILD_PATH):
        counts = apply_plan(user, plan)
    assert counts["created"] == 1
    plant = Plant.objects.get(owner=user, common_name="Fiddle")
    assert plant.plant_species == species
    assert plant.garden_bed is None
    assert plant.notes == ""
    assert plant.planted_date == timezone.localdate()
    assert CareTask.objects.filter(
        plant=plant, task_type="watering", completed=False, skipped=False
    ).exists()


def test_firestore_doc_id_that_is_not_a_uuid_is_created(user):
    doc = _doc("legacy-123", {"name": "Old one", "scientificName": "Aloe vera"})
    plan = _plan(user, [doc])
    assert [(c.common_name, c.scan_id) for c in plan.create] == [("Old one", None)]


def test_duplicate_of_garden_plant_is_merge_skip_and_garden_schedule_kept(user):
    garden = _garden_plant(user, "Golden Pothos", "Epipremnum aureum")
    task = CareTask.objects.create(
        plant=garden,
        created_by=user,
        task_type="watering",
        title="Water",
        scheduled_date=timezone.now(),
        is_recurring=True,
        recurrence_interval_days=11,
    )
    doc = _doc(
        str(uuid.uuid4()),
        {"name": "golden pothos", "scientificName": "Epipremnum aureum"},
    )
    plan = _plan(user, [doc])
    assert plan.create == []
    assert [(c.common_name, winner) for c, winner in plan.merge_skip] == [
        ("golden pothos", "existing Golden Pothos")
    ]

    with patch(REBUILD_PATH):
        apply_plan(user, plan)
    assert Plant.objects.filter(owner=user).count() == 1
    task.refresh_from_db()
    assert task.recurrence_interval_days == 11
    assert CareTask.objects.filter(plant=garden).count() == 1


def test_user_plant_duplicate_of_firestore_plant_skipped(user):
    species = PlantSpecies.objects.create(
        scientific_name="Monstera deliciosa", common_names="Monstera, Swiss cheese"
    )
    _user_plant(user, species=species, notes="by the window")
    doc = _doc(
        str(uuid.uuid4()),
        {"name": "Monstera", "scientificName": "Monstera deliciosa"},
    )
    plan = _plan(user, [doc])
    assert [c.source for c in plan.create] == ["firestore"]
    assert [(c.source, winner) for c, winner in plan.merge_skip] == [
        ("user_plant", "phone plant Monstera")
    ]


def test_user_plant_created_with_its_notes(user):
    species = PlantSpecies.objects.create(scientific_name="Hoya carnosa")
    _user_plant(user, nickname="Wax", species=species, notes="by the window")
    with patch(CLIENT_PATH, return_value=None), patch(REBUILD_PATH):
        apply_plan(user, plan_user(user))
    plant = Plant.objects.get(owner=user, common_name="Wax")
    assert plant.notes == "by the window"
    assert plant.plant_species == species


def test_not_alive_user_plant_skipped(user):
    _user_plant(user, nickname="Gone", is_alive=False)
    with patch(CLIENT_PATH, return_value=None):
        plan = plan_user(user)
    assert plan.create == []
    assert any("not alive" in note and "Gone" in note for note in plan.skipped)


def test_user_plant_without_name_skipped(user):
    _user_plant(user)
    with patch(CLIENT_PATH, return_value=None):
        plan = plan_user(user)
    assert plan.create == []
    assert any("no name" in note for note in plan.skipped)


def test_firestore_doc_missing_names_skipped_with_note(user):
    doc = _doc("abc", {"description": "nameless"})
    plan = _plan(user, [doc])
    assert plan.create == []
    assert any("abc" in note for note in plan.skipped)


def test_bed_plant_listed_hidden_not_touched(user):
    bed = GardenBed.objects.create(owner=user, name="Bed")
    tomato = _garden_plant(user, "Tomato", bed=bed)
    before = Plant.objects.filter(pk=tomato.pk).values().get()
    plan = _plan(user, [])
    assert plan.hidden_bed == [tomato]

    with patch(REBUILD_PATH):
        apply_plan(user, plan)
    assert Plant.objects.filter(pk=tomato.pk).values().get() == before
    assert not CareTask.objects.filter(plant=tomato).exists()


def test_dry_run_writes_nothing(user):
    bed = GardenBed.objects.create(owner=user, name="Bed")
    _garden_plant(user, "Tomato", bed=bed)
    _garden_plant(user, "Golden Pothos", "Epipremnum aureum")
    job = _kept_job(user)
    _user_plant(user, nickname="Wax")
    docs = [
        _doc(
            str(job.uuid),
            {
                "name": "Monty",
                "scientificName": "Monstera deliciosa",
                "imageUrl": "https://example.com/a.jpg",
            },
        ),
        _doc(str(uuid.uuid4()), {"name": "Fiddle", "scientificName": "Ficus"}),
        _doc(
            str(uuid.uuid4()),
            {"name": "Golden pothos", "scientificName": "Epipremnum aureum"},
        ),
    ]
    plants, tasks = Plant.objects.count(), CareTask.objects.count()
    with patch(REBUILD_PATH) as rebuild, patch(SIGNAL_REBUILD_PATH) as signal_rebuild:
        out = _run(user, docs, "--dry-run")
    assert Plant.objects.count() == plants
    assert CareTask.objects.count() == tasks
    job.refresh_from_db()
    assert job.plant_id is None
    rebuild.assert_not_called()
    signal_rebuild.assert_not_called()

    assert "DRY RUN" in out
    assert "link scan" in out and "Monty" in out
    assert "create" in out and "Fiddle" in out and "Wax" in out
    assert "Golden pothos → existing Golden Pothos" in out
    assert "hidden" in out and "Tomato" in out
    assert "photo not copied" in out


def test_second_real_run_creates_nothing(user):
    # The doc's name differs from the scan's result, so the linked plant is
    # named from the scan: the second run must still see the doc as done.
    job = _kept_job(user, name="Swiss cheese plant")
    _user_plant(user, nickname="Wax")
    docs = [
        _doc(str(job.uuid), {"name": "Monty", "scientificName": "Monstera"}),
        _doc(str(uuid.uuid4()), {"name": "Fiddle", "scientificName": "Ficus"}),
    ]
    with patch(REBUILD_PATH):
        _run(user, docs)
    plants, tasks = Plant.objects.count(), CareTask.objects.count()
    assert plants == 3

    with patch(REBUILD_PATH):
        out = _run(user, docs)
    assert Plant.objects.count() == plants
    assert CareTask.objects.count() == tasks
    assert "0 created, 0 linked" in out


def test_user_without_firebase_uid_uses_user_plants_only():
    user = _user(name="no-uid", uid="")
    _user_plant(user, nickname="Wax")
    client = _client([])
    with patch(CLIENT_PATH, return_value=client):
        plan = plan_user(user)
    client.collection.assert_not_called()
    assert [c.source for c in plan.create] == ["user_plant"]


def test_firestore_unavailable_dry_run_still_reports_user_plants(user):
    _user_plant(user, nickname="Wax")
    out = StringIO()
    with patch(CLIENT_PATH, return_value=None):
        call_command(
            "migrate_my_plants", "--user", str(user.pk), "--dry-run", stdout=out
        )
    assert "Firestore plants were NOT read" in out.getvalue()
    assert "create: Wax" in out.getvalue()


@pytest.mark.parametrize("broken", ["no_client", "error"])
def test_real_run_skips_user_whose_firestore_could_not_be_read(user, broken):
    _user_plant(user, nickname="Wax")
    other = _user(name="web-only", uid="")
    _user_plant(other, nickname="Fern")
    if broken == "no_client":
        client = None
    else:
        client = _client([])
        plants = client.collection.return_value.document.return_value.collection
        plants.return_value.stream.side_effect = ServiceUnavailable("down")
    out = StringIO()
    with patch(CLIENT_PATH, return_value=client), patch(REBUILD_PATH) as rebuild:
        call_command("migrate_my_plants", stdout=out)
    assert not Plant.objects.filter(owner=user).exists()
    assert Plant.objects.filter(owner=other, common_name="Fern").exists()
    rebuild.assert_called_once_with(other.id)
    assert (
        f"user {user.pk}: SKIPPED — Firestore plants could not be read; "
        "rerun when Firestore is reachable"
    ) in out.getvalue()


def test_link_named_and_deduped_by_the_scan_result(user):
    garden = _garden_plant(user, "Swiss cheese plant", "Monstera deliciosa")
    job = _kept_job(user, name="Swiss cheese plant")
    doc = _doc(str(job.uuid), {"name": "Monty", "scientificName": "Monstera"})
    plan = _plan(user, [doc])
    assert plan.link_scan == []
    assert [(c.doc_name, w) for c, w in plan.merge_skip] == [
        ("Monty", f"existing {garden.common_name}")
    ]
    with patch(REBUILD_PATH):
        apply_plan(user, plan)
    job.refresh_from_db()
    assert job.plant_id is None
    assert Plant.objects.filter(owner=user).count() == 1


def test_link_prints_the_name_the_plant_will_get(user):
    PlantSpecies.objects.create(scientific_name="Monstera deliciosa")
    job = _kept_job(user, name="Swiss cheese plant")
    doc = _doc(str(job.uuid), {"name": "Monty", "scientificName": "Monstera"})
    out = _run(user, [doc], "--dry-run")
    assert (
        f"link scan {job.uuid}: Swiss cheese plant (Monstera deliciosa) "
        '[phone doc "Monty"]'
    ) in out
    assert "— new species" not in out
    assert "new species (AI care profile will be generated): 0 in total" in out
    with patch(REBUILD_PATH):
        _run(user, [doc])
    assert Plant.objects.get(owner=user).common_name == "Swiss cheese plant"


def test_dry_run_flags_link_that_creates_a_species(user):
    job = _kept_job(user, name="Bird of paradise", scientific="Strelitzia nicolai")
    doc = _doc(str(job.uuid), {"name": "Bird", "scientificName": "Strelitzia"})
    out = _run(user, [doc], "--dry-run")
    assert "— new species, AI care profile will be generated" in out
    assert "new species (AI care profile will be generated): 1 in total" in out
    assert not PlantSpecies.objects.filter(
        scientific_name="Strelitzia nicolai"
    ).exists()


def test_firestore_error_treated_as_unavailable(user):
    _user_plant(user, nickname="Wax")
    client = _client([])
    plants = client.collection.return_value.document.return_value.collection
    plants.return_value.stream.side_effect = ServiceUnavailable("down")
    with patch(CLIENT_PATH, return_value=client):
        plan = plan_user(user)
    assert plan.firestore_read is False
    assert [c.common_name for c in plan.create] == ["Wax"]


def test_degraded_kept_scan_is_linked(user):
    job = _kept_job(user)
    ScanJob.objects.filter(pk=job.pk).update(status="degraded")
    doc = _doc(str(job.uuid), {"name": "Monty", "scientificName": "Monstera"})
    plan = _plan(user, [doc])
    assert [c.scan_id for c in plan.link_scan] == [str(job.uuid)]
    assert plan.create == []
    with patch(REBUILD_PATH):
        counts = apply_plan(user, plan)
    job.refresh_from_db()
    assert job.plant_id is not None
    assert counts["linked"] == 1
    assert Plant.objects.filter(owner=user).count() == 1


def test_inactive_user_is_not_migrated(user):
    _user_plant(user, nickname="Wax")
    get_user_model().objects.filter(pk=user.pk).update(is_active=False)
    active = _user(name="still-here", uid="")
    _user_plant(active, nickname="Fern")
    out = StringIO()
    with patch(CLIENT_PATH, return_value=_client([])), patch(REBUILD_PATH):
        call_command("migrate_my_plants", stdout=out)
    assert not Plant.objects.filter(owner=user).exists()
    assert Plant.objects.filter(owner=active, common_name="Fern").exists()


def test_inactive_user_named_with_user_is_skipped(user):
    _user_plant(user, nickname="Wax")
    get_user_model().objects.filter(pk=user.pk).update(is_active=False)
    with patch(REBUILD_PATH):
        out = _run(user, [])
    assert not Plant.objects.filter(owner=user).exists()
    assert f"user {user.pk}: SKIPPED — account inactive" in out
