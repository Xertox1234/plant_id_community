"""Seed a local user with made-up My Plants for trying the web app.

Local development only: refuses to run unless ``settings.DEBUG`` is true. The
plants and scans are invented; the photos are generated gradients written to
the local scan-photo storage, so scan-backed photos render without R2.
"""

from __future__ import annotations

import io
from datetime import timedelta

from apps.garden_calendar.models import CareLog, CareTask, Plant
from apps.garden_calendar.services import my_plants as service
from apps.plant_identification.scan_models import ScanJob, ScanJobImage
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.files.base import ContentFile
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction
from django.utils import timezone
from PIL import Image, ImageDraw

PHOTO_SIZE = (640, 480)


def _jpeg(shade: tuple[int, int, int]) -> ContentFile:
    """A 640x480 vertical-gradient JPEG in the given base colour."""
    image = Image.new("RGB", PHOTO_SIZE, shade)
    draw = ImageDraw.Draw(image)
    for y in range(PHOTO_SIZE[1]):
        factor = 0.55 + 0.45 * (y / PHOTO_SIZE[1])
        row = (int(shade[0] * factor), int(shade[1] * factor), int(shade[2] * factor))
        draw.line([(0, y), (PHOTO_SIZE[0], y)], fill=row)
    buffer = io.BytesIO()
    image.save(buffer, "JPEG", quality=85)
    return ContentFile(buffer.getvalue())


class Command(BaseCommand):
    help = "Seed four made-up My Plants for a local user (DEBUG only)."

    def add_arguments(self, parser):
        parser.add_argument("--email", required=True, help="the user to seed")
        parser.add_argument(
            "--reset",
            action="store_true",
            help="first remove that user's My Plants",
        )

    def handle(self, *args, **options):
        if not settings.DEBUG:
            raise CommandError("seed_my_plants_demo only runs with DEBUG=True.")
        user = (
            get_user_model()
            .objects.filter(email__iexact=options["email"])
            .order_by("pk")
            .first()
        )
        if user is None:
            raise CommandError(f"No user with email {options['email']}.")

        with transaction.atomic():
            if options["reset"]:
                for plant in service.my_plants_queryset(user):
                    service.remove_plant(plant, user)
            self._seed(user)
        self.stdout.write(self.style.SUCCESS(f"Seeded 4 plants for {user.email}."))

    def _seed(self, user) -> None:
        now = timezone.now()

        monstera = self._plant(user, "Monstera", "Monstera deliciosa", watering=now)
        lily = self._plant(
            user,
            "Peace lily",
            "Spathiphyllum wallisii",
            watering=now - timedelta(days=1),
        )
        CareTask.objects.create(
            plant=lily,
            created_by=user,
            task_type="fertilizing",
            title=f"Fertilize {lily.common_name}",
            scheduled_date=now + timedelta(days=12),
            is_recurring=True,
            recurrence_interval_days=30,
        )
        self._plant(
            user,
            "Epipremnum aureum ‘Marble Queen’",
            "Epipremnum aureum",
            watering=now + timedelta(days=3),
        )
        snake = self._plant(
            user,
            "Snake plant",
            "Dracaena trifasciata",
            watering=now + timedelta(days=10),
        )
        CareTask.objects.create(
            plant=snake,
            created_by=user,
            task_type="repotting",
            title=f"Repot {snake.common_name}",
            scheduled_date=now + timedelta(days=5),
        )
        log = CareLog.objects.create(plant=snake, user=user, activity_type="watering")
        CareLog.objects.filter(pk=log.pk).update(log_date=now - timedelta(days=2))

        diagnosis = self._scan(
            user,
            monstera,
            decision="kept",
            result={
                "plant_name": "Monstera",
                "scientific_name": "Monstera deliciosa",
                "diagnosis": {"state": "found", "name": "Leaf yellowing"},
            },
            shade=(70, 120, 70),
        )
        service.apply_kept_diagnosis(monstera, diagnosis)
        self._scan(
            user,
            monstera,
            decision="undecided",
            result={
                "plant_name": "Monstera",
                "scientific_name": "Monstera deliciosa",
                "diagnosis": {"state": "healthy"},
            },
            shade=(90, 140, 80),
        )

    def _plant(self, user, name: str, scientific: str, *, watering) -> Plant:
        plant = service.create_plant(user, name, scientific)
        CareTask.objects.filter(
            plant=plant, task_type="watering", completed=False, skipped=False
        ).update(scheduled_date=watering)
        return plant

    def _scan(self, user, plant, *, decision, result, shade) -> ScanJob:
        now = timezone.now()
        job = ScanJob.objects.create(
            user=user,
            plant=plant,
            mode="diagnose",
            status="done",
            decision=decision,
            result=result,
            local_date=timezone.localdate(),
            finished_at=now,
            decided_at=now if decision != "undecided" else None,
        )
        photo = ScanJobImage(job=job, role="whole")
        photo.image.save("whole.jpg", _jpeg(shade), save=True)
        return job
