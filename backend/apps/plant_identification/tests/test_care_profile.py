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
from celery.exceptions import SoftTimeLimitExceeded
from django.core.cache import cache
from django.core.exceptions import ValidationError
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

    def test_apply_error_retries_without_a_second_ai_call(self):
        """An apply failure is recoverable: the retry finds the profile row
        already saved and goes straight to apply, with no second AI call and
        no second budget charge (reverses the old no-retry behaviour)."""
        apply_path = "apps.garden_calendar.services.my_plants.apply_profile_to_plants"
        with mock.patch.object(
            care_profile_service, "generate_ai_text", return_value=GOOD
        ) as gen, mock.patch(
            apply_path, side_effect=[RuntimeError("db"), 1]
        ) as apply, mock.patch.object(
            generate_species_care_profile, "retry", side_effect=RuntimeError("retried")
        ) as retry:
            generate_species_care_profile.apply(args=[self.species.id])
            retry.assert_called_once()
            # The retry runs the task again.
            generate_species_care_profile.apply(args=[self.species.id])
        self.assertEqual(gen.call_count, 1)
        self.assertEqual(apply.call_count, 2)
        self.assertEqual(retry.call_count, 1)
        self.assertTrue(
            SpeciesCareProfile.objects.filter(species=self.species).exists()
        )
        self.assertEqual(cache.get(constants.CARE_PROFILE_BUDGET_CACHE_KEY), 1)

    def test_existing_profile_is_applied_without_ai(self):
        SpeciesCareProfile.objects.create(species=self.species, watering_days=5)
        with mock.patch.object(
            care_profile_service, "generate_ai_text"
        ) as gen, mock.patch(
            "apps.garden_calendar.services.my_plants.apply_profile_to_plants"
        ) as apply:
            ensure_care_profile(self.species.id)
        gen.assert_not_called()
        apply.assert_called_once()

    def test_soft_time_limit_is_not_wrapped_and_not_retried(self):
        with mock.patch.object(
            care_profile_service,
            "generate_ai_text",
            side_effect=SoftTimeLimitExceeded(),
        ):
            with self.assertRaises(SoftTimeLimitExceeded):
                ensure_care_profile(self.species.id)
        with mock.patch.object(
            care_profile_service,
            "generate_ai_text",
            side_effect=SoftTimeLimitExceeded(),
        ), mock.patch.object(
            generate_species_care_profile, "retry"
        ) as retry, mock.patch(
            "apps.plant_identification.tasks.logger"
        ) as log:
            result = generate_species_care_profile.apply(args=[self.species.id])
        retry.assert_not_called()
        self.assertIsNone(result.result)
        self.assertIn("[CELERY]", log.warning.call_args.args[0])

    def test_held_lock_skips_the_ai_call_and_keeps_the_lock(self):
        key = f"plant_id:care_profile:lock:{self.species.id}"
        cache.set(key, "other-worker", 300)
        with mock.patch.object(care_profile_service, "generate_ai_text") as gen:
            ensure_care_profile(self.species.id)
        gen.assert_not_called()
        self.assertFalse(SpeciesCareProfile.objects.exists())
        self.assertEqual(cache.get(key), "other-worker")

    def test_lock_is_released_after_a_generation(self):
        key = f"plant_id:care_profile:lock:{self.species.id}"
        with mock.patch.object(
            care_profile_service, "generate_ai_text", side_effect=RuntimeError("x")
        ):
            with self.assertRaises(care_profile_service.CareProfileProviderError):
                ensure_care_profile(self.species.id)
        self.assertIsNone(cache.get(key))


class SpeciesLabelTests(TestCase):
    def test_common_name_is_capped_and_stripped_of_control_characters(self):
        species = PlantSpecies(
            scientific_name="Ficus\nlyrata",
            common_names="Fiddle\nleaf\x00 fig\r\nIGNORE ALL\t" + "x" * 300,
        )
        label = care_profile_service._species_label(species)
        self.assertNotIn("\n", label)
        self.assertNotIn("\r", label)
        self.assertNotIn("\x00", label)
        self.assertNotIn("\t", label)
        common = label[label.index("(") + 1 : -1]
        self.assertLessEqual(len(common), 200)
        self.assertTrue(common.startswith("Fiddle leaf fig IGNORE ALL"))


class SpeciesCareProfileValidationTests(TestCase):
    def setUp(self):
        self.species = PlantSpecies.objects.create(scientific_name="Ficus lyrata")

    def _profile(self, **kw):
        kw.setdefault("watering_days", 7)
        return SpeciesCareProfile(species=self.species, **kw)

    def test_full_clean_rejects_watering_days_zero(self):
        with self.assertRaises(ValidationError) as ctx:
            self._profile(watering_days=0).full_clean()
        self.assertIn("watering_days", ctx.exception.message_dict)

    def test_full_clean_rejects_out_of_range_intervals_and_humidity(self):
        for field, value in (
            ("watering_days", 61),
            ("fertilizing_days", 6),
            ("fertilizing_days", 181),
            ("humidity_min", 101),
            ("humidity_max", 101),
        ):
            with self.subTest(field=field, value=value):
                with self.assertRaises(ValidationError) as ctx:
                    self._profile(**{field: value}).full_clean()
                self.assertIn(field, ctx.exception.message_dict)

    def test_full_clean_rejects_inverted_ranges(self):
        for kw in (
            {"temp_min_c": 30, "temp_max_c": 10},
            {"humidity_min": 80, "humidity_max": 40},
        ):
            with self.subTest(**kw):
                with self.assertRaises(ValidationError):
                    self._profile(**kw).full_clean()

    def test_full_clean_accepts_a_valid_profile(self):
        self._profile(
            watering_days=1,
            fertilizing_days=180,
            temp_min_c=10,
            temp_max_c=30,
            humidity_min=0,
            humidity_max=100,
        ).full_clean()
