import importlib
import pathlib
import pkgutil
import re

import pytest
import wagtail_events
from django.conf import settings
from wagtail.images import get_image_model_string
from wagtail_events import migrations

# wagtail_forum's HOST_IMPORT pattern (see its test_reusability for what it
# does and does not match), extended to the forum package: events must run in a
# Wagtail site that has no forum. Defined here because importing it from the
# forum would itself be the thing this test forbids.
FORBIDDEN_IMPORT = re.compile(
    r"^\s*(from|import)\s+(apps|wagtail_forum)(\.|\s|$)"
    r"|['\"](apps|wagtail_forum)\.",
    re.MULTILINE,
)


def test_package_never_imports_host_or_forum():
    root = pathlib.Path(wagtail_events.__file__).resolve().parent
    offenders = []
    scanned = 0
    for py in root.rglob("*.py"):
        rel = py.relative_to(root)
        if "tests" in rel.parts or "migrations" in rel.parts:
            continue
        scanned += 1
        if FORBIDDEN_IMPORT.search(py.read_text(encoding="utf-8")):
            offenders.append(str(rel))
    assert scanned, "no files found, so nothing was checked"
    assert offenders == [], f"package imports the host or the forum: {offenders}"


@pytest.mark.parametrize(
    "source",
    [
        "from apps.events_host import hooks",
        "import wagtail_forum",
        "import uuid\n\n    from wagtail_forum.models import UserBlock\n",
        'import_string("apps.events_host.hooks.can_create")',
        "import_string('wagtail_forum.conf.get_setting')",
    ],
)
def test_the_guard_catches_a_forbidden_import(source):
    assert FORBIDDEN_IMPORT.search(source)


@pytest.mark.parametrize(
    "source",
    [
        "from django.apps import apps",
        "from wagtail_forums import x",
        "from wagtail_events.models import Event",
        'label = "myapps.thing"',
        'name = "wagtail_forum"',
    ],
)
def test_the_guard_leaves_its_near_neighbours_alone(source):
    assert not FORBIDDEN_IMPORT.search(source)


# What a migration here may depend on: itself and what Django and Wagtail ship.
# An allowlist, so a host app fails whatever it is called.
MIGRATION_APPS = {
    "auth",
    "contenttypes",
    "wagtail_events",
    "wagtailcore",
    "wagtailimages",
}


def test_migrations_depend_on_no_host_or_forum_app():
    names = [m.name for m in pkgutil.iter_modules(migrations.__path__)]
    assert names, "no migrations found, so nothing was checked"
    # swappable_dependency() names whatever app the host swapped in; its tuple
    # carries the model label it was built from.
    swapped = {settings.AUTH_USER_MODEL, get_image_model_string()}
    offenders = []
    for name in names:
        module = importlib.import_module(f"{migrations.__name__}.{name}")
        for dependency in module.Migration.dependencies:
            if getattr(dependency, "setting", None) in swapped:
                continue
            if dependency[0] not in MIGRATION_APPS:
                offenders.append(f"{name}: depends on {dependency[0]}")
        source = pathlib.Path(module.__file__).read_text(encoding="utf-8")
        if FORBIDDEN_IMPORT.search(source):
            offenders.append(f"{name}: imports the host or the forum")
    assert offenders == []
