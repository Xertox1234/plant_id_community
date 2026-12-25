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
    "name",
    [
        "DateCard",
        "EventDetail",
        "EventPageDate",
        "EventSummary",
        "EventCancelScope",
        "EventOptions",
    ],
)
def test_every_returned_field_is_always_present(components, name):
    properties = components[name]["properties"]
    # Sent only for one event's dates.
    optional = {"can_restore"} if name == "DateCard" else set()

    assert optional <= set(properties)
    assert set(components[name]["required"]) == set(properties) - optional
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


def test_every_read_is_documented_with_its_refusals():
    from drf_spectacular.generators import SchemaGenerator

    patterns = [path("api/v1/", include("wagtail_events.api.urls"))]
    paths = SchemaGenerator(patterns=patterns).get_schema(request=None, public=True)[
        "paths"
    ]
    reads = {
        operation["get"]["operationId"]: operation["get"]
        for operation in paths.values()
        if "get" in operation
    }

    assert {name: set(read["responses"]) for name, read in reads.items()} == {
        "events_list": {"200", "400", "401", "404"},
        "events_options": {"200"},
        "events_retrieve": {"200", "404"},
        "events_calendar": {"200", "404"},
        "events_date_attendees": {"200", "401", "404"},
    }
    for name, code in [
        ("events_list", "400"),
        ("events_retrieve", "404"),
        ("events_date_attendees", "401"),
    ]:
        content = reads[name]["responses"][code]["content"]["application/json"]
        assert content["schema"] == {"$ref": "#/components/schemas/EventError"}
    pages = {
        name: reads[name]["responses"]["200"]["content"]["application/json"]["schema"]
        for name in ("events_list", "events_date_attendees")
    }
    assert pages["events_list"] == {
        "$ref": "#/components/schemas/PaginatedDateCardList"
    }
    assert set(pages["events_date_attendees"]["properties"]) == {
        "next",
        "previous",
        "results",
    }
    assert "event" in [p["name"] for p in reads["events_list"]["parameters"]]
    asked = [p for p in reads["events_retrieve"]["parameters"] if p["in"] == "query"]
    assert [(p["name"], p["schema"]["format"]) for p in asked] == [("date", "uuid")]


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
        "events_restore",
        "events_date_partial_update",
        "events_date_cancel",
        "events_date_restore",
        "events_date_attendance_set",
        "events_date_attendance_clear",
        "events_report",
        "events_cover_set",
        "events_cover_delete",
    }
    for name, codes in writes.items():
        assert {"401", "409"} <= codes, name
