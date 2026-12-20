"""The My Plants API: list, detail, health, schedule, log, remove, edit."""

from datetime import datetime, timedelta
from unittest.mock import patch

import pytest
from apps.garden_calendar.api.my_plants_views import MyPlantViewSet
from apps.garden_calendar.models import CareLog, CareTask, GardenBed, Plant
from apps.garden_calendar.services import my_plants as service
from apps.garden_calendar.services.my_plants import plant_from_kept_scan, set_health
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.scan_models import ScanJob, ScanJobImage
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.utils import timezone
from freezegun import freeze_time
from rest_framework.test import APIClient

pytestmark = pytest.mark.django_db

BASE = "/api/v1/calendar/api/my-plants/"
SCI = "Monstera deliciosa"


@pytest.fixture
def user():
    return get_user_model().objects.create_user(
        username="api-owner", email="api-owner@example.com", password="x" * 16
    )


@pytest.fixture
def other():
    return get_user_model().objects.create_user(
        username="api-other", email="api-other@example.com", password="x" * 16
    )


@pytest.fixture
def client(user):
    c = APIClient()
    c.force_authenticate(user=user)
    return c


def _scan(user, *, mode="identify", status="done", decision="kept", **kw):
    result = {"plant_name": "Monty", "scientific_name": SCI, "diagnosis": None}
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


def _plant(user, **kw):
    return plant_from_kept_scan(_scan(user, **kw))


def _url(plant, action=""):
    return f"{BASE}{plant.uuid}/{action + '/' if action else ''}"


def test_list_excludes_bed_inactive_and_foreign(client, user, other):
    mine = _plant(user)
    in_bed = _plant(user)
    bed = GardenBed.objects.create(owner=user, name="Bed")
    Plant.objects.filter(pk=in_bed.pk).update(garden_bed=bed)
    gone = _plant(user)
    Plant.objects.filter(pk=gone.pk).update(is_active=False)
    _plant(other)

    response = client.get(BASE)

    assert response.status_code == 200
    assert [p["uuid"] for p in response.data["results"]] == [str(mine.uuid)]
    card = response.data["results"][0]
    assert card["common_name"] == "Monty"
    assert card["scientific_name"] == SCI
    assert card["photo_url"] is None
    assert card["health"]["status"] == "healthy"
    assert card["health"]["label"] == "Healthy"
    assert card["health"]["source"] == "default"
    assert card["next_tasks"][0]["task_type"] == "watering"
    assert card["added_at"]


def test_list_newest_first(client, user):
    first = _plant(user)
    second = _plant(user)
    response = client.get(BASE)
    assert [p["uuid"] for p in response.data["results"]] == [
        str(second.uuid),
        str(first.uuid),
    ]


@pytest.mark.parametrize(
    "now, task_at, due_utc, due_behind",
    [
        # 18:00 UTC: a UTC-14 client is at 04:00 the same date, so its day
        # ends 14:00 UTC tomorrow; 02:00 UTC tomorrow is still its today.
        ("2026-12-18 18:00:00+00:00", "2026-12-19 02:00:00+00:00", False, True),
        # 03:00 UTC: a UTC-14 client is still on the previous date (13:00), so
        # its day ends 14:00 UTC today; 20:00 UTC today is its tomorrow.
        ("2026-12-18 03:00:00+00:00", "2026-12-18 20:00:00+00:00", True, False),
    ],
)
def test_list_due_today_respects_offset(
    client, user, now, task_at, due_utc, due_behind
):
    with freeze_time(now):
        plant = _plant(user)
        task = CareTask.objects.get(plant=plant, task_type="watering")
        CareTask.objects.filter(pk=task.pk).update(
            scheduled_date=datetime.fromisoformat(task_at)
        )

        def due(offset):
            rows = client.get(BASE, {"utc_offset_minutes": offset}).data["due_today"]
            return [r["task_uuid"] for r in rows]

        assert due(0) == ([str(task.pk)] if due_utc else [])
        assert due(-840) == ([str(task.pk)] if due_behind else [])

        # An overdue task is due today; one days away is not.
        base = datetime.fromisoformat(now)
        CareTask.objects.filter(pk=task.pk).update(
            scheduled_date=base - timedelta(days=2)
        )
        rows = client.get(BASE).data["due_today"]
        assert [r["plant_uuid"] for r in rows] == [str(plant.uuid)]
        assert rows[0]["plant_name"] == "Monty"
        assert rows[0]["task_type"] == "watering"
        CareTask.objects.filter(pk=task.pk).update(
            scheduled_date=base + timedelta(days=3)
        )
        assert due(0) == []


def test_list_query_count_bounded(client, user, django_assert_max_num_queries):
    for _ in range(20):
        plant = _plant(user, mode="diagnose")
        job = plant.scans.first()
        ScanJobImage.objects.create(job=job, role="whole", image="scans/x/y/whole.jpg")
    with django_assert_max_num_queries(6):
        response = client.get(BASE)
    assert response.status_code == 200
    assert len(response.data["results"]) == 20
    assert response.data["results"][0]["photo_url"].endswith("/whole/")


def test_detail_includes_conditions_from_profile(client, user):
    plant = _plant(user)
    SpeciesCareProfile.objects.create(
        species=plant.plant_species,
        watering_days=9,
        fertilizing_days=30,
        light="bright indirect",
        temp_min_c=15,
        temp_max_c=28,
        humidity_min=40,
        humidity_max=70,
    )
    response = client.get(_url(plant))
    assert response.status_code == 200
    assert response.data["conditions"] == {
        "light": "bright indirect",
        "temp_min_c": 15,
        "temp_max_c": 28,
        "humidity_min": 40,
        "humidity_max": 70,
    }
    assert response.data["care"]["suggested"] == {
        "watering_days": 9,
        "fertilizing_days": 30,
    }
    assert response.data["care"]["reminders_enabled"] is True
    assert response.data["care"]["edited_by_owner"] is False
    assert response.data["care"]["watering_days"] == 7


def test_detail_conditions_null_without_profile(client, user):
    plant = _plant(user)
    response = client.get(_url(plant))
    assert response.data["conditions"] is None
    assert response.data["care"]["suggested"] is None
    assert response.data["recent_care"] == []
    assert response.data["health_history"] == []
    assert response.data["pending_rescans"] == []


def test_detail_history_merges_scan_and_manual_and_lists_rescans(client, user):
    plant = _plant(
        user,
        mode="diagnose",
        result={"diagnosis": {"state": "found", "name": "Root rot"}},
    )
    scan = plant.scans.get()
    ScanJob.objects.filter(pk=scan.pk).update(finished_at=timezone.now())
    set_health(plant, user, "struggling")
    pending = _scan(user, mode="diagnose", status="done", decision="undecided")
    ScanJob.objects.filter(pk=pending.pk).update(plant=plant)

    response = client.get(_url(plant))

    history = response.data["health_history"]
    assert [h["source"] for h in history] == ["manual", "scan"]
    assert history[0]["status"] == "struggling"
    assert history[0]["label"] == "Struggling"
    assert history[1]["scan_uuid"] == str(scan.uuid)
    assert history[1]["status"] == "fair"
    assert history[1]["label"] == "Needs attention"
    assert history[1]["summary"] == "Root rot"
    assert [r["scan_uuid"] for r in response.data["pending_rescans"]] == [
        str(pending.uuid)
    ]
    assert response.data["recent_care"][0]["activity_type"] == "observation"


def test_health_post_sets_manual_and_history_entry(client, user):
    plant = _plant(user)
    response = client.post(_url(plant, "health"), {"status": "thriving"})
    assert response.status_code == 200
    assert response.data["health"]["status"] == "thriving"
    assert response.data["health"]["source"] == "manual"
    plant.refresh_from_db()
    assert plant.health_status == "thriving"
    detail = client.get(_url(plant))
    assert detail.data["health_history"][0]["source"] == "manual"
    assert detail.data["health_history"][0]["status"] == "thriving"


def test_health_post_rejects_diseased_400(client, user):
    plant = _plant(user)
    response = client.post(_url(plant, "health"), {"status": "diseased"})
    assert response.status_code == 400
    assert response.data["error"] is True
    assert not CareLog.objects.filter(plant=plant).exists()


def test_schedule_patch_sets_intervals_and_reminders(client, user):
    plant = _plant(user)
    response = client.patch(
        _url(plant, "schedule"),
        {"watering_days": 10, "fertilizing_days": 30, "reminders_enabled": False},
        format="json",
    )
    assert response.status_code == 200
    assert response.data["care"]["watering_days"] == 10
    assert response.data["care"]["fertilizing_days"] == 30
    assert response.data["care"]["reminders_enabled"] is False
    assert response.data["care"]["edited_by_owner"] is True


def test_schedule_patch_out_of_range_400(client, user):
    plant = _plant(user)
    for body in ({"watering_days": 0}, {"watering_days": 61}, {"fertilizing_days": 3}):
        response = client.patch(_url(plant, "schedule"), body, format="json")
        assert response.status_code == 400, body
        assert response.data["error"] is True


def test_log_watering_201_returns_next_date(client, user):
    plant = _plant(user)
    response = client.post(_url(plant, "log"), {"activity": "watering"})
    assert response.status_code == 201
    log = CareLog.objects.get(plant=plant, activity_type="watering")
    assert response.data["log_uuid"] == str(log.pk)
    pending = CareTask.objects.get(plant=plant, task_type="watering", completed=False)
    assert response.data[
        "next_scheduled_date"
    ] == pending.scheduled_date.isoformat().replace("+00:00", "Z")


def test_log_rejects_unknown_activity_400(client, user):
    plant = _plant(user)
    response = client.post(_url(plant, "log"), {"activity": "pruning"})
    assert response.status_code == 400


def test_log_next_date_null_without_pending_task(client, user):
    plant = _plant(user)
    CareTask.objects.filter(plant=plant, task_type="fertilizing").delete()
    response = client.post(_url(plant, "log"), {"activity": "fertilizing"})
    assert response.status_code == 201
    assert response.data["next_scheduled_date"] is None


def test_remove_204_and_idempotent(client, user):
    plant = _plant(user)
    assert client.post(_url(plant, "remove")).status_code == 204
    plant.refresh_from_db()
    assert plant.is_active is False
    removed = plant.removed_date
    assert client.post(_url(plant, "remove")).status_code == 204
    plant.refresh_from_db()
    assert plant.removed_date == removed
    assert client.get(BASE).data["results"] == []
    # The inactive plant is not reachable by any other action.
    assert client.get(_url(plant)).status_code == 404


def test_remove_idempotent_for_foreign_plant_404(client, other):
    plant = _plant(other)
    assert client.post(_url(plant, "remove")).status_code == 404
    plant.refresh_from_db()
    assert plant.is_active is True


def test_patch_edits_name_and_notes(client, user):
    plant = _plant(user)
    response = client.patch(
        _url(plant), {"common_name": "Big Monty", "notes": "by the window"}
    )
    assert response.status_code == 200
    assert response.data["common_name"] == "Big Monty"
    plant.refresh_from_db()
    assert plant.common_name == "Big Monty"
    assert plant.notes == "by the window"


def test_patch_ignores_other_fields(client, user):
    plant = _plant(user)
    client.patch(_url(plant), {"health_status": "dying", "scientific_name": "X"})
    plant.refresh_from_db()
    assert plant.health_status == "healthy"
    assert plant.scientific_name == SCI


def test_foreign_plant_404_on_every_action(client, other):
    plant = _plant(other)
    calls = [
        ("get", _url(plant), None),
        ("patch", _url(plant), {"common_name": "x"}),
        ("post", _url(plant, "health"), {"status": "thriving"}),
        ("patch", _url(plant, "schedule"), {"watering_days": 5}),
        ("post", _url(plant, "log"), {"activity": "watering"}),
        ("post", _url(plant, "remove"), None),
    ]
    for method, url, body in calls:
        response = getattr(client, method)(url, body, format="json")
        assert response.status_code == 404, (method, url)
    plant.refresh_from_db()
    assert plant.common_name == "Monty"
    assert plant.is_active is True


def test_unauthenticated_401(user):
    plant = _plant(user)
    anon = APIClient()
    assert anon.get(BASE).status_code == 401
    assert anon.get(_url(plant)).status_code == 401
    assert anon.post(_url(plant, "remove")).status_code == 401


def test_history_skips_scans_without_a_health_state(client, user):
    plant = _plant(
        user, mode="diagnose", result={"diagnosis": {"state": "unavailable"}}
    )
    ScanJob.objects.filter(plant=plant).update(finished_at=timezone.now())
    response = client.get(_url(plant))
    assert response.data["health_history"] == []


def test_pending_rescans_only_finished_scans(client, user):
    plant = _plant(user)
    done = _scan(user, mode="diagnose", status="done", decision="undecided")
    failed = _scan(user, mode="diagnose", status="failed", decision="undecided")
    ScanJob.objects.filter(pk__in=[done.pk, failed.pk]).update(plant=plant)
    response = client.get(_url(plant))
    assert [r["scan_uuid"] for r in response.data["pending_rescans"]] == [
        str(done.uuid)
    ]


def test_remove_404_for_owners_bed_plant(client, user):
    plant = _plant(user)
    bed = GardenBed.objects.create(owner=user, name="Bed")
    Plant.objects.filter(pk=plant.pk).update(garden_bed=bed)
    assert client.post(_url(plant, "remove")).status_code == 404
    plant.refresh_from_db()
    assert plant.is_active is True


# ------------------------------------------- final fix wave (items 2, 14, 16)


@pytest.mark.parametrize(
    "action,method,body",
    [
        ("health", "post", {"status": "healthy"}),
        ("schedule", "patch", {"watering_days": 10}),
        ("log", "post", {"activity": "watering"}),
    ],
)
def test_write_on_plant_removed_mid_request_is_404(client, user, action, method, body):
    plant = _plant(user)
    before = CareTask.objects.filter(plant=plant).count()
    # get_object() found it active; the service's locked re-read finds it gone.
    with patch.object(service, "_lock_active", side_effect=service.PlantGone(plant.pk)):
        response = getattr(client, method)(_url(plant, action), body, format="json")
    assert response.status_code == 404
    assert response.data["error"] is True
    assert CareTask.objects.filter(plant=plant).count() == before


@pytest.mark.parametrize(
    "exc_name,field",
    [
        ("InvalidWateringDays", "watering_days"),
        ("InvalidFertilizingDays", "fertilizing_days"),
    ],
)
def test_schedule_service_range_error_is_a_fixed_field_message(
    client, user, exc_name, field
):
    """Item 16: the service's own message never reaches the response."""
    plant = _plant(user)
    exc = getattr(service, exc_name)("internal detail")
    with patch.object(service, "set_schedule", side_effect=exc):
        response = client.patch(
            _url(plant, "schedule"), {"watering_days": 10}, format="json"
        )
    assert response.status_code == 400
    assert field in response.data["errors"]
    assert "internal detail" not in str(response.data)


def test_health_service_error_is_a_fixed_message(client, user):
    plant = _plant(user)
    with patch.object(service, "set_health", side_effect=ValueError("internal")):
        response = client.post(_url(plant, "health"), {"status": "healthy"})
    assert response.status_code == 400
    assert "status" in response.data["errors"]
    assert "internal" not in str(response.data)


def test_log_is_rate_limited_with_the_error_envelope(client, user):
    """RATE_LIMIT_MY_PLANTS_WRITE is 60/h per user; the 61st write is a 429."""
    plant = _plant(user)
    cache.clear()  # the per-user rate limit lives in the cache
    # Frozen: the ratelimit window can roll over mid-loop and reset the count.
    with freeze_time():
        statuses = [
            client.post(_url(plant, "log"), {"activity": "watering"}).status_code
            for _ in range(60)
        ]
        limited = client.post(_url(plant, "log"), {"activity": "watering"})
    cache.clear()
    assert statuses == [201] * 60
    assert limited.status_code == 429
    assert limited.data["error"] is True
    assert limited.data["code"] == "rate_limit_exceeded"
    assert limited.data["status_code"] == 429
    assert "Retry-After" in limited


def test_patch_on_plant_removed_mid_request_is_404(client, user):
    """get_object() found the plant; a removal commits before the edit."""
    plant = _plant(user)
    original = MyPlantViewSet.get_object

    def found_then_removed(view):
        found = original(view)
        service.remove_plant(Plant.objects.get(pk=found.pk), user)
        return found

    with patch.object(
        MyPlantViewSet, "get_object", autospec=True, side_effect=found_then_removed
    ):
        response = client.patch(_url(plant), {"common_name": "Late"}, format="json")

    assert response.status_code == 404
    plant.refresh_from_db()
    assert plant.common_name == "Monty"


def test_plant_removed_after_the_write_is_404_not_500(client, user):
    """The write commits, then a removal lands before the re-read."""
    plant = _plant(user)
    original = service.set_schedule

    def then_removed(target, **kwargs):
        original(target, **kwargs)
        service.remove_plant(Plant.objects.get(pk=target.pk), user)

    with patch.object(service, "set_schedule", side_effect=then_removed):
        response = client.patch(
            _url(plant, "schedule"), {"watering_days": 10}, format="json"
        )

    assert response.status_code == 404


# ---------------------------------------------------------------- create (web)


def test_create_plant_seeds_watering_and_starts_healthy(client, user):
    r = client.post(
        BASE,
        {"common_name": "Peace lily", "scientific_name": "Spathiphyllum wallisii"},
        format="json",
    )
    assert r.status_code == 201
    assert r.data["common_name"] == "Peace lily"
    assert r.data["health"]["status"] == "healthy"
    assert r.data["care"]["watering_days"] == 7  # default until a profile lands
    assert [t["task_type"] for t in r.data["next_tasks"]] == ["watering"]
    assert Plant.objects.get(uuid=r.data["uuid"]).owner == user


def test_create_reuses_species_case_insensitively(client, user):
    species = PlantSpecies.objects.create(scientific_name="spathiphyllum WALLISII")
    r = client.post(
        BASE,
        {"common_name": "Peace lily", "scientific_name": "Spathiphyllum wallisii"},
        format="json",
    )
    assert r.status_code == 201
    assert Plant.objects.get(uuid=r.data["uuid"]).plant_species == species
    assert PlantSpecies.objects.count() == 1


def test_create_unknown_species_creates_no_species_and_queues_no_profile(client, user):
    with patch("apps.garden_calendar.services.my_plants._queue_care_profile") as queue:
        r = client.post(
            BASE,
            {"common_name": "Mystery fern", "scientific_name": "Fakeus inventus"},
            format="json",
        )
    assert r.status_code == 201
    assert not PlantSpecies.objects.filter(
        scientific_name__iexact="Fakeus inventus"
    ).exists()
    queue.assert_not_called()
    assert r.data["scientific_name"] == "Fakeus inventus"


def test_create_without_scientific_name_has_no_species(client, user):
    r = client.post(BASE, {"common_name": "Cactus"}, format="json")
    assert r.status_code == 201
    plant = Plant.objects.get(uuid=r.data["uuid"])
    assert plant.plant_species is None
    assert [t["task_type"] for t in r.data["next_tasks"]] == ["watering"]


def test_create_schedules_mirror(client, user, django_capture_on_commit_callbacks):
    # A Plant save already schedules the rebuild for a user with a mirror, so
    # create_plant adds no call of its own; the phone sees a web-added plant.
    get_user_model().objects.filter(pk=user.pk).update(firebase_uid="uid-web")
    with patch(
        "apps.garden_calendar.tasks.rebuild_my_plants_mirror.apply_async"
    ) as run:
        with django_capture_on_commit_callbacks(execute=True):
            cache.clear()
            assert (
                client.post(BASE, {"common_name": "Fern"}, format="json").status_code
                == 201
            )
    assert run.called


def test_create_requires_common_name(client, user):
    assert client.post(BASE, {"common_name": "  "}, format="json").status_code == 400
    assert client.post(BASE, {}, format="json").status_code == 400
    assert Plant.objects.count() == 0


def test_create_anonymous_is_401():
    r = APIClient().post(BASE, {"common_name": "Fern"}, format="json")
    assert r.status_code == 401


def test_create_is_rate_limited_like_other_writes(client, user):
    cache.clear()
    with freeze_time():
        statuses = [
            client.post(BASE, {"common_name": "Fern"}, format="json").status_code
            for _ in range(60)
        ]
        limited = client.post(BASE, {"common_name": "Fern"}, format="json")
    cache.clear()
    assert statuses == [201] * 60
    assert limited.status_code == 429


def _care_log(plant, user, activity, days_ago):
    log = CareLog.objects.create(plant=plant, user=user, activity_type=activity)
    CareLog.objects.filter(pk=log.pk).update(
        log_date=timezone.now() - timedelta(days=days_ago)
    )
    return log


def test_list_done_recent_is_last_7_days_own_plants_only(client, user, other):
    mine = _plant(user)
    theirs = _plant(other)
    removed = _plant(user)
    Plant.objects.filter(pk=removed.pk).update(is_active=False)
    water = _care_log(mine, user, "watering", 2)
    feed = _care_log(mine, user, "fertilizing", 6)
    _care_log(mine, user, "watering", 8)
    _care_log(mine, user, "pruning", 1)
    _care_log(theirs, other, "watering", 1)
    _care_log(removed, user, "watering", 1)

    r = client.get(BASE)

    assert [d["activity_type"] for d in r.data["done_recent"]] == [
        "watering",
        "fertilizing",
    ]
    first = r.data["done_recent"][0]
    assert first["log_uuid"] == str(water.uuid)
    assert first["plant_uuid"] == str(mine.uuid)
    assert first["plant_name"] == "Monty"
    assert r.data["done_recent"][1]["log_uuid"] == str(feed.uuid)


def test_list_done_recent_is_capped_at_50(client, user):
    plant = _plant(user)
    CareLog.objects.bulk_create(
        [CareLog(plant=plant, user=user, activity_type="watering") for _ in range(55)]
    )
    assert len(client.get(BASE).data["done_recent"]) == 50


def test_list_includes_other_task_types_in_due_today(client, user):
    plant = _plant(user)
    CareTask.objects.create(
        plant=plant,
        created_by=user,
        task_type="repotting",
        title="Repot",
        scheduled_date=timezone.now() - timedelta(hours=1),
    )
    types = {row["task_type"] for row in client.get(BASE).data["due_today"]}
    assert "repotting" in types


def test_list_query_count_unchanged_by_done_recent(client, user):
    from django.db import connection
    from django.test.utils import CaptureQueriesContext

    def count():
        with CaptureQueriesContext(connection) as ctx:
            assert client.get(BASE).status_code == 200
        return len(ctx)

    for _ in range(3):
        p = _plant(user)
        _care_log(p, user, "watering", 1)
    three = count()
    for _ in range(3):
        p = _plant(user)
        _care_log(p, user, "watering", 1)
    assert count() == three
