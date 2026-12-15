"""The public profile's OpenAPI entry declares every key the view returns
(forum audit F76). No ``urls`` mark: like test_schema.py, the schema is
generated from the project URLconf."""

import pytest


@pytest.mark.django_db
def test_public_profile_schema_declares_mute_fields():
    from drf_spectacular.generators import SchemaGenerator

    paths = SchemaGenerator().get_schema(request=None, public=True)["paths"]
    props = paths["/forum/users/{username}/"]["get"]["responses"]["200"]["content"][
        "application/json"
    ]["schema"]["properties"]
    assert props["is_muted"] == {"type": "boolean"}
    assert props["can_mute"] == {"type": "boolean"}
