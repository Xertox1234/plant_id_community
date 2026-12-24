"""The categories the app starts with. Admins add and rename them afterwards,
so a category that is already there is left alone."""

from django.db import migrations

CATEGORIES = [
    ("farmers-market", "Farmers market"),
    ("market", "Market"),
    ("store-promo", "Store promo"),
    ("other", "Other"),
]


def seed_categories(apps, schema_editor):
    EventCategory = apps.get_model("wagtail_events", "EventCategory")
    for order, (slug, name) in enumerate(CATEGORIES):
        EventCategory.objects.get_or_create(
            slug=slug, defaults={"name": name, "order": order}
        )


class Migration(migrations.Migration):

    dependencies = [("wagtail_events", "0001_initial")]

    operations = [migrations.RunPython(seed_categories, migrations.RunPython.noop)]
