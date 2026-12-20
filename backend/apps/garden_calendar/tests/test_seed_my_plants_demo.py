"""The local demo seed: DEBUG-only, four made-up plants with scan photos."""

from datetime import timedelta

import pytest
from apps.garden_calendar.models import CareLog, CareTask, Plant
from apps.garden_calendar.services.my_plants import my_plants_queryset
from apps.plant_identification.scan_models import ScanJob
from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.core.management.base import CommandError
from django.utils import timezone

pytestmark = pytest.mark.django_db


@pytest.fixture
def user():
    return get_user_model().objects.create_user(
        username="seed-owner", email="seed-owner@example.com", password="x" * 16
    )


@pytest.fixture(autouse=True)
def scan_root(settings, tmp_path):
    settings.SCAN_PHOTO_LOCAL_ROOT = tmp_path / "private_scans"
    settings.USE_R2 = False


def _seed(email="seed-owner@example.com", **kw):
    call_command("seed_my_plants_demo", email=email, **kw)


def test_seed_refuses_without_debug(settings, user):
    settings.DEBUG = False
    with pytest.raises(CommandError, match="DEBUG"):
        _seed()
    assert Plant.objects.count() == 0


def test_seed_unknown_user_is_an_error(settings):
    settings.DEBUG = True
    with pytest.raises(CommandError, match="No user"):
        _seed("nobody@example.com")


def test_seed_creates_the_four_plants_due_today_late_and_a_pending_rescan(
    settings, user
):
    settings.DEBUG = True
    _seed()
    now = timezone.now()
    plants = {p.common_name: p for p in my_plants_queryset(user)}
    assert set(plants) == {
        "Monstera",
        "Peace lily",
        "Epipremnum aureum ‘Marble Queen’",
        "Snake plant",
    }

    def watering(name):
        return CareTask.objects.get(
            plant=plants[name], task_type="watering", completed=False
        ).scheduled_date

    assert abs(watering("Monstera") - now) < timedelta(minutes=5)
    assert watering("Peace lily") < now - timedelta(hours=23)
    assert timedelta(days=2) < watering("Epipremnum aureum ‘Marble Queen’") - now
    assert timedelta(days=9) < watering("Snake plant") - now
    assert (
        CareTask.objects.get(
            plant=plants["Peace lily"], task_type="fertilizing"
        ).recurrence_interval_days
        == 30
    )
    repot = CareTask.objects.get(plant=plants["Snake plant"], task_type="repotting")
    assert timedelta(days=4) < repot.scheduled_date - now < timedelta(days=6)

    monstera = plants["Monstera"]
    assert (monstera.health_status, monstera.health_summary) == (
        "fair",
        "Leaf yellowing",
    )
    kept = ScanJob.objects.get(plant=monstera, decision="kept")
    undecided = ScanJob.objects.get(plant=monstera, decision="undecided")
    for job in (kept, undecided):
        photo = job.images.get(role="whole")
        assert photo.image.width == 640 and photo.image.height == 480

    log = CareLog.objects.get(plant=plants["Snake plant"])
    assert log.activity_type == "watering"
    assert timedelta(days=1) < now - log.log_date < timedelta(days=3)


def test_seed_reset_replaces_instead_of_duplicating(settings, user):
    settings.DEBUG = True
    _seed()
    _seed(reset=True)
    assert my_plants_queryset(user).count() == 4
