"""Schema tests for the My Plants record (scan link, health, care profile)."""

from apps.garden_calendar.models import Plant
from apps.plant_identification.models import PlantSpecies, ScanJob, SpeciesCareProfile
from django.contrib.admin.sites import site
from django.contrib.auth import get_user_model
from django.db import IntegrityError, transaction
from django.test import RequestFactory, TestCase
from django.utils import timezone

User = get_user_model()


class MyPlantsModelTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.user = User.objects.create_user(username="mp", password="pw-test-1234")
        cls.species = PlantSpecies.objects.create(
            scientific_name="Monstera deliciosa", common_names="Monstera"
        )

    def test_plant_defaults_for_my_plants(self):
        plant = Plant.objects.create(
            owner=self.user, common_name="Monty", planted_date=timezone.now().date()
        )
        self.assertEqual(plant.health_status, "healthy")
        self.assertEqual(plant.health_source, "default")
        self.assertEqual(plant.health_summary, "")
        self.assertIsNone(plant.health_updated_at)
        self.assertIs(plant.reminders_enabled, True)
        self.assertIs(plant.schedule_edited_by_owner, False)

    def test_scanjob_plant_link_set_null_on_plant_delete(self):
        plant = Plant.objects.create(
            owner=self.user, common_name="Monty", planted_date=timezone.now().date()
        )
        scan = ScanJob.objects.create(
            user=self.user,
            mode="identify",
            local_date=timezone.now().date(),
            plant=plant,
        )
        self.assertEqual(list(plant.scans.all()), [scan])
        plant.delete()
        scan.refresh_from_db()
        self.assertIsNone(scan.plant)

    def test_care_profile_one_per_species(self):
        SpeciesCareProfile.objects.create(
            species=self.species, watering_days=7, light="Bright indirect"
        )
        with self.assertRaises(IntegrityError), transaction.atomic():
            SpeciesCareProfile.objects.create(
                species=self.species, watering_days=10, light="Low"
            )

    def test_care_profile_admin_save_marks_edited(self):
        profile = SpeciesCareProfile(species=self.species, watering_days=7)
        self.assertEqual(profile.source, "ai")
        request = RequestFactory().post("/")
        request.user = self.user
        site._registry[SpeciesCareProfile].save_model(request, profile, None, False)
        profile.refresh_from_db()
        self.assertEqual(profile.source, "edited")
