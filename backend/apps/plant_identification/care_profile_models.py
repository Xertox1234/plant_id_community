"""Per-species care profile: the schedule and conditions My Plants starts from."""

from django.core.exceptions import ValidationError
from django.core.validators import MaxValueValidator, MinValueValidator
from django.db import models

from .constants import FERTILIZING_DAYS_RANGE, WATERING_DAYS_RANGE

_HUMIDITY = [MinValueValidator(0), MaxValueValidator(100)]


class SpeciesCareProfile(models.Model):
    SOURCE_CHOICES = [("ai", "AI"), ("edited", "Edited")]

    species = models.OneToOneField(
        "plant_identification.PlantSpecies",
        on_delete=models.CASCADE,
        related_name="care_profile",
    )
    watering_days = models.PositiveSmallIntegerField(
        help_text="Days between waterings",
        validators=[
            MinValueValidator(WATERING_DAYS_RANGE[0]),
            MaxValueValidator(WATERING_DAYS_RANGE[1]),
        ],
    )
    fertilizing_days = models.PositiveSmallIntegerField(
        null=True,
        blank=True,
        help_text="Days between feedings",
        validators=[
            MinValueValidator(FERTILIZING_DAYS_RANGE[0]),
            MaxValueValidator(FERTILIZING_DAYS_RANGE[1]),
        ],
    )
    light = models.CharField(max_length=120, blank=True)
    temp_min_c = models.SmallIntegerField(null=True, blank=True)
    temp_max_c = models.SmallIntegerField(null=True, blank=True)
    humidity_min = models.PositiveSmallIntegerField(
        null=True, blank=True, validators=_HUMIDITY
    )
    humidity_max = models.PositiveSmallIntegerField(
        null=True, blank=True, validators=_HUMIDITY
    )
    source = models.CharField(max_length=10, choices=SOURCE_CHOICES, default="ai")
    generated_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Species care profile"
        verbose_name_plural = "Species care profiles"

    def __str__(self):
        return f"Care profile: {self.species}"

    def clean(self):
        super().clean()
        errors = {}
        if (
            self.temp_min_c is not None
            and self.temp_max_c is not None
            and self.temp_min_c > self.temp_max_c
        ):
            errors["temp_min_c"] = "Must not be above the maximum temperature."
        if (
            self.humidity_min is not None
            and self.humidity_max is not None
            and self.humidity_min > self.humidity_max
        ):
            errors["humidity_min"] = "Must not be above the maximum humidity."
        if errors:
            raise ValidationError(errors)
