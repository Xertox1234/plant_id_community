"""Prove the local packages import on the Wagtail they declare (todo 737).

The packages are ``wagtail_forum`` and ``wagtail_events``. They share one floor,
because CI installs one Wagtail version to prove both.

The forum package declared ``Wagtail>=7.0`` for months while importing names that
only exist from 8.0, and nothing noticed: this project always ran a newer
Wagtail than the floor. CI therefore installs exactly the declared minimum and
runs this script, which fails when

- the two packages declare different minimums;
- the installed Wagtail is not the declared minimum (the step did not swap it);
- Django setup, any non-test module of either package, or ``manage.py check``
  fails to import or errors on that version;
- a package triggers a ``RemovedInWagtail90Warning`` (an API that is gone in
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
PACKAGES = ("wagtail_forum", "wagtail_events")
FLOOR_RE = re.compile(r"^wagtail\s*>=\s*(\d+\.\d+\.\d+)$", re.IGNORECASE)


def package_floor(package: str) -> str:
    """The X.Y.Z in one package's ``Wagtail>=X.Y.Z`` dependency."""
    pyproject = BACKEND / "packages" / package / "pyproject.toml"
    deps = tomllib.loads(pyproject.read_text())["project"]["dependencies"]
    specs = [d for d in deps if d.lower().replace(" ", "").startswith("wagtail")]
    if len(specs) != 1:
        sys.exit(f"expected one Wagtail dependency in {pyproject}, found {specs!r}")
    match = FLOOR_RE.match(specs[0].replace(" ", ""))
    if not match:
        sys.exit(
            f"Wagtail dependency {specs[0]!r} is not a plain `Wagtail>=X.Y.Z`; "
            "this check cannot tell which version to install"
        )
    return match.group(1)


def declared_floor() -> str:
    """The floor every package declares; exits non-zero when they differ."""
    floors = {package: package_floor(package) for package in PACKAGES}
    if len(set(floors.values())) != 1:
        sys.exit(f"the packages declare different Wagtail floors: {floors}")
    return floors[PACKAGES[0]]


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
        modules = []
        for package in PACKAGES:
            path = importlib.import_module(package).__path__
            for info in pkgutil.walk_packages(path, prefix=f"{package}."):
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
        f"OK: Django setup, {len(modules)} modules of {', '.join(PACKAGES)} and `check` "
        f"on Wagtail {floor}, no RemovedInWagtail90Warning"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Prove the local packages import on their declared minimum Wagtail."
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
