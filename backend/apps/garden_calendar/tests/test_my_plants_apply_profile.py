"""apply_profile_to_plants: a species care profile reaches the owner's tasks."""

from datetime import timedelta

from apps.garden_calendar.models import CareTask, Plant
from apps.garden_calendar.services.my_plants import apply_profile_to_plants
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone

User = get_user_model()


class ApplyProfileTests(TestCase):
    def setUp(self):
        self.user = User.objects.create_user(username="ap", password="pw-test-1234")
        self.species = PlantSpecies.objects.create(
            scientific_name="Monstera deliciosa", common_names="Monstera"
        )
        SpeciesCareProfile.objects.create(
            species=self.species, watering_days=9, fertilizing_days=30
        )

    def _plant(self, **kwargs):
        plant = Plant.objects.create(
            owner=self.user,
            common_name="Monty",
            plant_species=self.species,
            planted_date=timezone.now().date(),
            **kwargs,
        )
        CareTask.objects.create(
            plant=plant,
            created_by=self.user,
            task_type="watering",
            title="Water",
            scheduled_date=timezone.now() + timedelta(days=3),
            is_recurring=True,
            recurrence_interval_days=7,
        )
        return plant

    def test_updates_non_edited_plant_watering_interval(self):
        plant = self._plant()
        self.assertEqual(apply_profile_to_plants(self.species), 1)
        water = CareTask.objects.get(plant=plant, task_type="watering")
        self.assertEqual(water.recurrence_interval_days, 9)
        feed = CareTask.objects.get(plant=plant, task_type="fertilizing")
        self.assertEqual(feed.recurrence_interval_days, 30)
        self.assertTrue(feed.is_recurring)

    def test_skips_owner_edited_plant(self):
        plant = self._plant(schedule_edited_by_owner=True)
        self.assertEqual(apply_profile_to_plants(self.species), 0)
        water = CareTask.objects.get(plant=plant, task_type="watering")
        self.assertEqual(water.recurrence_interval_days, 7)
        self.assertFalse(
            CareTask.objects.filter(plant=plant, task_type="fertilizing").exists()
        )

    def test_skips_inactive_plant(self):
        plant = self._plant(is_active=False)
        self.assertEqual(apply_profile_to_plants(self.species), 0)
        water = CareTask.objects.get(plant=plant, task_type="watering")
        self.assertEqual(water.recurrence_interval_days, 7)
