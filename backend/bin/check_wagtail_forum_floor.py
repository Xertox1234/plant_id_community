"""Prove wagtail_forum imports on the Wagtail its pyproject.toml declares (todo 737).

The package declared ``Wagtail>=7.0`` for months while importing names that
only exist from 8.0, and nothing noticed: this project always ran a newer
Wagtail than the floor. CI therefore installs exactly the declared minimum and
runs this script, which fails when

- the installed Wagtail is not the declared minimum (the step did not swap it);
- Django setup, any non-test module of the package, or ``manage.py check``
  fails to import or errors on that version;
- the package triggers a ``RemovedInWagtail90Warning`` (an API that is gone in
  the next major, such as ``wagtail.images.permissions``).

Run from backend/:
    python bin/check_wagtail_forum_floor.py --print-floor   # prints e.g. 8.1.1
    python bin/check_wagtail_forum_floor.py                 # the check itself
"""

from __future__ import annotations

import argparse
import importlib
import os
import pkgutil
import re
import sys
import tomllib
import warnings
from pathlib import Path

BACKEND = Path(__file__).resolve().parent.parent
PYPROJECT = BACKEND / "packages" / "wagtail_forum" / "pyproject.toml"
FLOOR_RE = re.compile(r"^wagtail\s*>=\s*(\d+\.\d+\.\d+)$", re.IGNORECASE)


def declared_floor() -> str:
    """The X.Y.Z in the package's ``Wagtail>=X.Y.Z`` dependency."""
    deps = tomllib.loads(PYPROJECT.read_text())["project"]["dependencies"]
    specs = [d for d in deps if d.lower().replace(" ", "").startswith("wagtail")]
    if len(specs) != 1:
        sys.exit(f"expected one Wagtail dependency in {PYPROJECT}, found {specs!r}")
    match = FLOOR_RE.match(specs[0].replace(" ", ""))
    if not match:
        sys.exit(
            f"Wagtail dependency {specs[0]!r} is not a plain `Wagtail>=X.Y.Z`; "
            "this check cannot tell which version to install"
        )
    return match.group(1)


def check(floor: str) -> int:
    sys.path.insert(0, str(BACKEND))
    os.environ.setdefault("DJANGO_SETTINGS_MODULE", "plant_community_backend.settings")

    import wagtail
    from packaging.version import Version

    # Compared as versions: Wagtail's __version__ drops a trailing ".0".
    if Version(wagtail.__version__) != Version(floor):
        print(
            f"FAIL: installed Wagtail is {wagtail.__version__}, declared floor is "
            f"{floor}; install wagtail=={floor} first"
        )
        return 1

    import django
    from django.core.management import call_command
    from wagtail.utils.deprecation import RemovedInWagtail90Warning

    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter("always", RemovedInWagtail90Warning)
        django.setup()
        import wagtail_forum

        modules = []
        for info in pkgutil.walk_packages(
            wagtail_forum.__path__, prefix="wagtail_forum."
        ):
            if ".tests" in info.name or info.name.endswith(".conftest"):
                continue
            importlib.import_module(info.name)
            modules.append(info.name)
        call_command("check")

    removed = [w for w in caught if issubclass(w.category, RemovedInWagtail90Warning)]
    for w in removed:
        print(f"FAIL: {w.filename}:{w.lineno}: {w.message}")
    if removed:
        return 1
    print(
        f"OK: Django setup, {len(modules)} wagtail_forum modules and `check` "
        f"on Wagtail {floor}, no RemovedInWagtail90Warning"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Prove wagtail_forum imports on its declared minimum Wagtail."
    )
    parser.add_argument(
        "--print-floor", action="store_true", help="print the declared floor and exit"
    )
    args = parser.parse_args()
    floor = declared_floor()
    if args.print_floor:
        print(floor)
        return 0
    return check(floor)


if __name__ == "__main__":
    sys.exit(main())
