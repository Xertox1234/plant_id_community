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


def test_no_write_is_documented_as_open_to_anonymous_callers():
    from drf_spectacular.generators import SchemaGenerator

    patterns = [path("api/v1/", include("wagtail_events.api.urls"))]
    paths = SchemaGenerator(patterns=patterns).get_schema(request=None, public=True)[
        "paths"
    ]
    open_writes = [
        operation["operationId"]
        for methods in paths.values()
        for method, operation in methods.items()
        if method in ("post", "put", "patch", "delete")
        and {} in operation.get("security", [{}])
    ]

    assert open_writes == []


def test_every_write_is_documented_with_its_refusals():
    from drf_spectacular.generators import SchemaGenerator

    patterns = [path("api/v1/", include("wagtail_events.api.urls"))]
    paths = SchemaGenerator(patterns=patterns).get_schema(request=None, public=True)[
        "paths"
    ]
    writes = {
        operation["operationId"]: set(operation["responses"])
        for methods in paths.values()
        for method, operation in methods.items()
        if method in ("post", "put", "patch", "delete")
    }

    assert set(writes) == {
        "events_create",
        "events_partial_update",
        "events_cancel",
        "events_date_partial_update",
        "events_date_cancel",
        "events_date_attendance_set",
        "events_date_attendance_clear",
        "events_report",
        "events_cover_set",
        "events_cover_delete",
    }
    for name, codes in writes.items():
        assert {"401", "409"} <= codes, name
