from collections.abc import Callable
from typing import Any

import pytest
from django.contrib.auth import get_user_model
from django.urls import reverse
from django.utils import timezone
from rest_framework.test import APIClient
from wagtail.images import get_image_model
from wagtail.images.tests.utils import get_test_image_file
from wagtail_events.models import Event


@pytest.fixture(autouse=True)
def api_urls(settings, tmp_path):
    settings.ROOT_URLCONF = "wagtail_events.tests.urls"
    # Cover files and their renditions stay out of the checkout.
    settings.MEDIA_ROOT = str(tmp_path)
    # Wagtail caches renditions by image id, in a cache that outlives the test
    # database: another run's entry would hide a rendition that is not there.
    settings.CACHES = {
        **settings.CACHES,
        "renditions": {"BACKEND": "django.core.cache.backends.dummy.DummyCache"},
    }


@pytest.fixture
def client_for() -> Callable[..., APIClient]:
    def build(user=None):
        client = APIClient()
        if user is not None:
            client.force_authenticate(user)
        return client

    return build


@pytest.fixture
def member(db):
    return get_user_model().objects.create_user(username="member")


def url(name: str, *args: Any) -> str:
    return reverse(f"wagtail_events_api:{name}", args=args)


def first_date(event: Event):
    return event.dates.order_by("starts_at").first()


def cancel(event_date) -> None:
    event_date.cancelled_at = timezone.now()
    event_date.save(update_fields=["cancelled_at"])


def with_cover(event: Event, *, rendered: bool = True):
    image = get_image_model().objects.create(
        title=event.title, file=get_test_image_file(size=(1000, 600))
    )
    if rendered:
        image.get_rendition("fill-800x450")
    event.cover = image
    event.save(update_fields=["cover"])
    return image
