"""Per-species care profile: the schedule and conditions My Plants starts from."""

from django.db import models


class SpeciesCareProfile(models.Model):
    SOURCE_CHOICES = [("ai", "AI"), ("edited", "Edited")]

    species = models.OneToOneField(
        "plant_identification.PlantSpecies",
        on_delete=models.CASCADE,
        related_name="care_profile",
    )
    watering_days = models.PositiveSmallIntegerField(help_text="Days between waterings")
    fertilizing_days = models.PositiveSmallIntegerField(
        null=True, blank=True, help_text="Days between feedings"
    )
    light = models.CharField(max_length=120, blank=True)
    temp_min_c = models.SmallIntegerField(null=True, blank=True)
    temp_max_c = models.SmallIntegerField(null=True, blank=True)
    humidity_min = models.PositiveSmallIntegerField(null=True, blank=True)
    humidity_max = models.PositiveSmallIntegerField(null=True, blank=True)
    source = models.CharField(max_length=10, choices=SOURCE_CHOICES, default="ai")
    generated_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name = "Species care profile"
        verbose_name_plural = "Species care profiles"

    def __str__(self):
        return f"Care profile: {self.species}"
