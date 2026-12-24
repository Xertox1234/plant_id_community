"""The categories the app starts with."""

import importlib

import pytest
from django.apps import apps
from wagtail_events.models import EventCategory

pytestmark = pytest.mark.django_db

migration = importlib.import_module("apps.events_host.migrations.0001_seed_categories")

SEEDED = [
    ("farmers-market", "Farmers market"),
    ("market", "Market"),
    ("store-promo", "Store promo"),
    ("other", "Other"),
]


def categories():
    return list(EventCategory.objects.values_list("slug", "name"))


def test_four_categories_seeded_in_order():
    assert categories() == SEEDED


def test_seed_keeps_an_existing_category():
    EventCategory.objects.filter(slug="market").update(name="Plant market", order=9)
    EventCategory.objects.filter(slug="other").delete()

    migration.seed_categories(apps, None)

    kept = EventCategory.objects.get(slug="market")
    assert (kept.name, kept.order) == ("Plant market", 9)
    assert EventCategory.objects.filter(slug="other").exists()
    assert EventCategory.objects.count() == 4


def test_the_seed_needs_the_package_tables_and_reverses_to_nothing():
    (operation,) = migration.Migration.operations

    assert ("wagtail_events", "0001_initial") in migration.Migration.dependencies
    assert operation.reversible
    operation.reverse_code(apps, None)
    assert categories() == SEEDED
