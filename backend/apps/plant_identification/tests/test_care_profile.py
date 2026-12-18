"""Care profile generation: parsing, once-per-species, budget-capped."""

from unittest import mock

from apps.blog.services.ai_rate_limiter import AIRateLimiter
from apps.plant_identification import constants
from apps.plant_identification.models import PlantSpecies, SpeciesCareProfile
from apps.plant_identification.services import care_profile_service
from apps.plant_identification.services.care_profile_service import (
    ensure_care_profile,
    parse_care_profile,
)
from apps.plant_identification.tasks import generate_species_care_profile
from django.core.cache import cache
from django.test import TestCase

GOOD = (
    '{"watering_days": 9, "fertilizing_days": 30, "light": "Bright indirect", '
    '"temp_min_c": 18, "temp_max_c": 27, "humidity_min": 60, "humidity_max": 80}'
)


class ParseCareProfileTests(TestCase):
    def test_parse_accepts_fenced_json(self):
        parsed = parse_care_profile(f"```json\n{GOOD}\n```")
        self.assertEqual(parsed["watering_days"], 9)
        self.assertEqual(parsed["fertilizing_days"], 30)
        self.assertEqual(parsed["light"], "Bright indirect")

    def test_parse_rejects_prose(self):
        self.assertIsNone(parse_care_profile("Water it weekly and keep it bright."))

    def test_parse_rejects_watering_zero_and_400(self):
        self.assertIsNone(parse_care_profile('{"watering_days": 0}'))
        self.assertIsNone(parse_care_profile('{"watering_days": 400}'))
        self.assertIsNone(parse_care_profile('{"light": "sun"}'))

    def test_parse_rejects_out_of_range_fertilizing(self):
        self.assertIsNone(
            parse_care_profile('{"watering_days": 7, "fertilizing_days": 3}')
        )

    def test_parse_allows_null_fertilizing_and_clamps_humidity(self):
        parsed = parse_care_profile(
            '{"watering_days": 7, "fertilizing_days": null, '
            '"humidity_min": -5, "humidity_max": 140}'
        )
        self.assertIsNone(parsed["fertilizing_days"])
        self.assertEqual(parsed["humidity_min"], 0)
        self.assertEqual(parsed["humidity_max"], 100)


class ParseRangeOrderTests(TestCase):
    def test_parse_nulls_inverted_ranges(self):
        parsed = parse_care_profile(
            '{"watering_days": 7, "temp_min_c": 30, "temp_max_c": 10, '
            '"humidity_min": 80, "humidity_max": 40}'
        )
        self.assertIsNone(parsed["temp_min_c"])
        self.assertIsNone(parsed["temp_max_c"])
        self.assertIsNone(parsed["humidity_min"])
        self.assertIsNone(parsed["humidity_max"])


class EnsureCareProfileTests(TestCase):
    def setUp(self):
        cache.clear()
        self.species = PlantSpecies.objects.create(
            scientific_name="Monstera deliciosa", common_names="Monstera, Swiss cheese"
        )

    def tearDown(self):
        cache.clear()

    def test_task_skips_when_profile_exists(self):
        SpeciesCareProfile.objects.create(species=self.species, watering_days=5)
        with mock.patch.object(care_profile_service, "generate_ai_text") as gen:
            ensure_care_profile(self.species.id)
        gen.assert_not_called()

    def test_task_skips_when_budget_exhausted(self):
        cache.set(
            constants.CARE_PROFILE_BUDGET_CACHE_KEY, constants.CARE_PROFILE_BUDGET_LIMIT
        )
        with mock.patch.object(care_profile_service, "generate_ai_text") as gen:
            ensure_care_profile(self.species.id)
        gen.assert_not_called()
        self.assertFalse(SpeciesCareProfile.objects.exists())

    def test_task_consumes_budget_after_success_and_saves_profile(self):
        with mock.patch.object(
            care_profile_service, "generate_ai_text", return_value=GOOD
        ) as gen:
            generate_species_care_profile.apply(args=[self.species.id])
        gen.assert_called_once()
        prompt = gen.call_args.args[0]
        self.assertIn("Monstera deliciosa", prompt)
        self.assertIn("Monstera", prompt)
        profile = SpeciesCareProfile.objects.get(species=self.species)
        self.assertEqual(profile.watering_days, 9)
        self.assertEqual(profile.source, "ai")
        self.assertEqual(cache.get(constants.CARE_PROFILE_BUDGET_CACHE_KEY), 1)

    def test_task_malformed_output_does_not_retry(self):
        with mock.patch.object(
            care_profile_service, "generate_ai_text", return_value="not json"
        ), mock.patch.object(generate_species_care_profile, "retry") as retry:
            generate_species_care_profile.apply(args=[self.species.id])
        retry.assert_not_called()
        self.assertFalse(SpeciesCareProfile.objects.exists())
        # The provider call returned, so it was billed.
        self.assertEqual(cache.get(constants.CARE_PROFILE_BUDGET_CACHE_KEY), 1)

    def test_provider_exception_retries_and_does_not_consume_budget(self):
        with mock.patch.object(
            care_profile_service, "generate_ai_text", side_effect=RuntimeError("down")
        ), mock.patch.object(
            generate_species_care_profile, "retry", side_effect=RuntimeError("retried")
        ) as retry:
            generate_species_care_profile.apply(args=[self.species.id])
        retry.assert_called_once()
        self.assertTrue(
            AIRateLimiter.peek_budget(
                constants.CARE_PROFILE_BUDGET_CACHE_KEY,
                constants.CARE_PROFILE_BUDGET_LIMIT,
            )
        )
        self.assertIsNone(cache.get(constants.CARE_PROFILE_BUDGET_CACHE_KEY))

    def test_non_provider_error_does_not_retry(self):
        with mock.patch.object(
            care_profile_service, "generate_ai_text", return_value=GOOD
        ), mock.patch(
            "apps.garden_calendar.services.my_plants.apply_profile_to_plants",
            side_effect=RuntimeError("db"),
        ), mock.patch.object(
            generate_species_care_profile, "retry"
        ) as retry:
            result = generate_species_care_profile.apply(args=[self.species.id])
        retry.assert_not_called()
        self.assertIsInstance(result.result, RuntimeError)
