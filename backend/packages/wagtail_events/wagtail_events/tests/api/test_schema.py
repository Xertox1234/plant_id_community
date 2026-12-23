import pytest
from django.urls import include, path

pytest.importorskip("drf_spectacular")


@pytest.fixture(scope="module")
def components():
    from drf_spectacular.generators import SchemaGenerator

    # Under /api/, where a host that filters its schema by prefix keeps them.
    patterns = [path("api/v1/", include("wagtail_events.api.urls"))]
    schema = SchemaGenerator(patterns=patterns).get_schema(request=None, public=True)
    return schema["components"]["schemas"]


@pytest.mark.parametrize(
    "name", ["DateCard", "EventDate", "EventDetail", "EventSummary"]
)
def test_every_returned_field_is_always_present(components, name):
    properties = components[name]["properties"]

    assert set(components[name]["required"]) == set(properties)
    assert [key for key, value in properties.items() if "oneOf" in value] == []
