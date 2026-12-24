import pathlib
import re

import pytest
import wagtail_forum

# What this matches (todo 560):
# - an ``import``/``from`` statement for the host's ``apps`` namespace that
#   starts its line (after indentation), on any line of the file;
# - a quoted dotted ``apps.`` path anywhere, which is how ``pytest_plugins``
#   and ``importlib.import_module("apps.x")`` load a host module with no
#   import statement. A quoted host path counts as a host import.
# What it does not match: an import that does not start its line
# (``import os; import apps.x``, ``if X: from apps.y import z``), a comma
# import (``import x, apps.y``), and a load whose string is not a dotted
# ``apps.`` path (``__import__("apps", fromlist=[...])``,
# ``import_module(".forum_host", "apps")``). Under backend/, pre-commit
# rewrites the three import forms onto lines of their own, where the pattern
# sees them: Black splits ``import os; import apps.x`` and
# ``if X: from apps.y import z``, and isort splits ``import x, apps.y``
# (todo 591). flake8 rewrites nothing; it only reports E701/E702.
# Known false positive: quoted prose that opens with ``apps.`` (a comment
# ``# see 'apps.py'``) matches; reword it. The regex stays this narrow on
# purpose (owner decision 2026-10-11, todo 560).
# test_conftest_isolation runs the same pattern over ``tests/conftest.py``.
HOST_IMPORT = re.compile(r"^\s*(from|import)\s+apps(\.|\s|$)|['\"]apps\.", re.MULTILINE)


def host_import_lines(source):
    """1-based line numbers of the lines with a HOST_IMPORT hit in
    ``source``, each named once however many hits it has (todo 591)."""
    lines = []
    for match in HOST_IMPORT.finditer(source):
        # ``^\s*`` can start on a blank line above the statement; count
        # from the keyword, not from the match start.
        start = match.start(1) if match.group(1) else match.start()
        line = source.count("\n", 0, start) + 1
        if line not in lines:
            lines.append(line)
    return lines


def test_package_never_imports_host_apps_namespace():
    root = pathlib.Path(wagtail_forum.__file__).resolve().parent
    offenders = []
    scanned = 0
    for py in root.rglob("*.py"):
        if "tests" in py.parts or "migrations" in py.parts:
            continue
        scanned += 1
        rel = py.relative_to(root)
        for line in host_import_lines(py.read_text(encoding="utf-8")):
            offenders.append(f"{rel}:{line}")
    assert scanned, "no files found, so nothing was checked"
    assert offenders == [], (
        "package imports host 'apps.*' (an import statement, or a quoted "
        f"'apps.' dotted path, which counts too): {offenders}"
    )


# The events package is a sibling, not a dependency: the forum must run without
# it. Same shape as HOST_IMPORT above, with the same limits.
EVENTS_IMPORT = re.compile(
    r"^\s*(from|import)\s+wagtail_events(\.|\s|$)|['\"]wagtail_events\.", re.MULTILINE
)


def test_package_never_imports_wagtail_events():
    root = pathlib.Path(wagtail_forum.__file__).resolve().parent
    scanned = [
        py for py in root.rglob("*.py") if "tests" not in py.relative_to(root).parts
    ]
    assert scanned, "no files found, so nothing was checked"
    offenders = [
        str(py.relative_to(root))
        for py in scanned
        if EVENTS_IMPORT.search(py.read_text(encoding="utf-8"))
    ]
    assert offenders == [], f"forum imports wagtail_events: {offenders}"


@pytest.mark.parametrize(
    "source",
    [
        "from wagtail_events.models import Event",
        "import wagtail_events",
        "import pytest\n\nfrom wagtail_events import services\n",
        'import_string("wagtail_events.services.create_event")',
    ],
)
def test_events_import_flags_imports_and_quoted_paths(source):
    assert EVENTS_IMPORT.search(source)


@pytest.mark.parametrize(
    "source",
    [
        "from wagtail_events_calendar import x",
        "from wagtail_forum.models import Topic",
        'label = "my_wagtail_events.thing"',
        'name = "wagtail_events"',
    ],
)
def test_events_import_ignores_its_near_neighbours(source):
    assert not EVENTS_IMPORT.search(source)


@pytest.mark.parametrize(
    "source",
    [
        "from apps.forum_host import forum_settings",
        "import apps.forum_host",
        "    import apps",
        'pytest_plugins = ["apps.forum_host.fixtures"]',
        "importlib.import_module('apps.forum_host.forum_settings')",
        # A module header: the host import is not on the first line, so
        # this pins re.MULTILINE (todo 560).
        "import pytest\n\nfrom apps.forum_host import x\n",
    ],
)
def test_host_import_flags_imports_and_quoted_host_paths(source):
    assert HOST_IMPORT.search(source)


@pytest.mark.parametrize(
    "source",
    [
        "from django.apps import apps",
        "import django.apps",
        "apps.get_app_config('wagtail_forum')",
        'label = "myapps.thing"',
        "the host's provider (``apps.forum_host.forum_settings.provide``)",
        # Pins the statement branch's boundary group (todo 560).
        "from appstore import x",
        # Pins the quoted branch's dot (todo 560).
        'x = "apps"',
    ],
)
def test_host_import_ignores_text_that_loads_no_host_module(source):
    assert not HOST_IMPORT.search(source)


@pytest.mark.parametrize(
    "source",
    [
        "__import__('apps', fromlist=['forum_host'])",
        "importlib.import_module('.forum_host', 'apps')",
        "import os; import apps.x",
        "if X: from apps.y import z",
    ],
)
def test_host_import_known_misses(source):
    # Documented edges, not wanted behaviour: the comment above HOST_IMPORT
    # names each one. If the pattern grows to catch one, update that comment.
    assert not HOST_IMPORT.search(source)


def test_host_import_known_false_positive_quoted_prose():
    # Quoted prose that opens with ``apps.`` matches. Kept on purpose: the
    # owner decided not to widen or rework the regex (todo 560).
    assert HOST_IMPORT.search("# see 'apps.py'")


def test_host_import_lines_names_the_line_of_each_hit():
    source = "import pytest\n\nfrom apps.forum_host import x\nX = 'apps.y'\n"

    assert host_import_lines(source) == [3, 4]


def test_host_import_lines_names_a_line_with_two_hits_once():
    # An import and a quoted host path on one line are two regex hits but
    # one offending line (todo 591).
    source = "import pytest\nfrom apps.x import y  # 'apps.z'\n"

    assert host_import_lines(source) == [2]
