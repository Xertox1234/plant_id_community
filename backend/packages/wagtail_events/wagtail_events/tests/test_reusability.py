import pathlib
import re

import wagtail_events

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
    for py in root.rglob("*.py"):
        rel = py.relative_to(root)
        if "tests" in rel.parts or "migrations" in rel.parts:
            continue
        if FORBIDDEN_IMPORT.search(py.read_text(encoding="utf-8")):
            offenders.append(str(rel))
    assert offenders == [], f"package imports the host or the forum: {offenders}"
