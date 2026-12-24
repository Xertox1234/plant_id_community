#!/usr/bin/env python3
"""Run a command with one todo-sweep worker slot's test resources.

    python3 <worktree>/scripts/todos/slot_env.py <slot> -- <command> [args...]
    python3 slot_env.py --worktree <worktree> <slot> -- <command> [args...]
    python3 slot_env.py --main-root <main checkout> <slot> -- <command> [args...]

The worktree defaults to the one this file lives in. --worktree points a newer
copy at a worktree cut before a slot_env fix (todo 469), which would otherwise
keep running its own old copy. --main-root names the env root explicitly (todo
492): the checkout whose backend/.env and web/.env a worktree without its own
inherits, and whose backend/venv and web/node_modules the worker uses (the
brief's `main_root`). Without it, the main checkout is the worktree's git common
directory's parent, as before.

Slot N (1..6) gets its own Postgres database -- pytest then creates
test_plant_community_wN -- and Redis DB 9+N, so the six slots of two
overlapping waves never share test state (spec §7.3). Values are set in the
process environment only, never written to .env: python-decouple lets the
environment win over backend/.env, which the worktree has via
.worktreeinclude. PYTHONPATH puts this worktree's wagtail_forum and
wagtail_events ahead of the main checkout's editable installs, which otherwise
get collected twice.

A worktree with no backend/.env (the 2026-09-28 pilot: .worktreeinclude is read
from the main checkout, which may sit on a branch without it) reads the main
checkout's backend/.env instead, and its values become process environment too,
because python-decouple would otherwise find nothing. Still nothing is written.
The same goes for web/.env (todo 479): run `npm run ...` through slot_env and
Vite, which reads VITE_* from the environment first, gets the main checkout's.

The sandbox blocks loopback TCP, so a sandboxed worker cannot reach Postgres or
Redis on localhost (pilot P2/P5; todo 469). It can reach a Unix socket that
`sandbox.network.allowUnixSockets` lists. So when a URL points at this machine
and the service's socket file exists, the slot's URL uses the socket instead:
Postgres through `/tmp/.s.PGSQL.<port>`, Redis through `/tmp/redis.sock`
(`unixsocket` in redis.conf), with Celery's own `redis+socket://` form because
kombu does not read `unix://`. No socket file, or a remote host: TCP, as before.
"""

import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

MAX_SLOT = 6  # Redis DBs 10..15; dev uses 1 and 3
DEFAULT_REDIS = "redis://127.0.0.1:6379/1"
LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1"}
PG_SOCKET_DIR = "/tmp"  # Homebrew Postgres' unix_socket_directories
REDIS_SOCKET = "/tmp/redis.sock"


def parse_dotenv(text, strip_comments=True):
    """{key: value}. strip_comments=False reads a value the way python-decouple (the backend's
    reader) does: an inline ` # note` and inner quotes stay part of it. That form is what the app
    sees, so slot_env inherits it; land.py masks both forms (PR #870 round 1)."""
    values = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip()
        if key.startswith("export "):
            key = key[len("export "):].strip()
        values[key] = _dotenv_value(value.strip()) if strip_comments else value.strip().strip("'\"")
    return values


def _dotenv_value(value):
    """A quoted value runs to its closing quote; an unquoted one stops at a ` #` comment, so
    `KEY=value # note` is `value` -- land.py masks .env values, and `value # note` never matched
    the bare value a comment-stripping reader (Vite's dotenv) prints (todo 468)."""
    if value[:1] in ("'", '"'):
        end = value.find(value[0], 1)
        if end > 0:
            return value[1:end]
    return re.split(r"\s#", value, maxsplit=1)[0].strip().strip("'\"")


def dotenv_path(worktree, main_root, app="backend"):
    """(path, inherited): the worktree's <app>/.env, else the main checkout's."""
    own = Path(worktree) / app / ".env"
    if own.is_file() or Path(main_root).resolve() == Path(worktree).resolve():
        return own, False
    return Path(main_root) / app / ".env", True


def web_env(worktree, main_root):
    """The main checkout's VITE_* web/.env values, when the worktree has no web/.env of its own (todo 479: the
    harness copies .worktreeinclude files from ITS main checkout, which may sit on a branch without the
    file). Vite reads VITE_* from the process environment ahead of any .env file, so a worker's Vitest
    or `npm run build` sees them. Vite's dotenv strips an inline ` # note`, so this reading does too.

    Only VITE_* keys (todo 497 F8): these go into every slot_env command, backend pytest included, and
    python-decouple reads os.environ before backend/.env, so any other web key of the same name would
    override the backend's value. An unreadable file inherits nothing, with a warning, not a traceback."""
    path, inherited = dotenv_path(worktree, main_root, app="web")
    if not inherited or not path.is_file():
        return {}
    try:
        text = path.read_text()
    except (OSError, UnicodeDecodeError) as exc:
        print(f"slot_env: cannot read {path} ({type(exc).__name__}); no web values inherited", file=sys.stderr)
        return {}
    return {k: v for k, v in parse_dotenv(text).items() if k.startswith("VITE_")}


def top_level(path):
    """The worktree top level holding path, or None when path is in no git checkout."""
    proc = subprocess.run(["git", "-C", str(path), "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    return Path(proc.stdout.strip()).resolve() if proc.returncode == 0 else None


def main_checkout(worktree):
    common = subprocess.run(["git", "-C", str(worktree), "rev-parse", "--path-format=absolute",
                             "--git-common-dir"], capture_output=True, text=True, check=True)
    return Path(common.stdout.strip()).parent


def pg_socket_url(db_url, exists):
    """db_url with its host swapped for the local Postgres socket directory, when there is one."""
    parts = urlsplit(db_url)
    if parts.hostname not in LOCAL_HOSTS or not exists(f"{PG_SOCKET_DIR}/.s.PGSQL.{parts.port or 5432}"):
        return db_url
    userinfo, at, _ = parts.netloc.rpartition("@")
    host = PG_SOCKET_DIR.replace("/", "%2F") + (f":{parts.port}" if parts.port else "")
    return urlunsplit(parts._replace(netloc=f"{userinfo}{at}{host}"))


def redis_socket_env(redis_url, db, exists):
    """REDIS_URL and CELERY_BROKER_URL on the local Redis socket, or {} to stay on TCP."""
    parts = urlsplit(redis_url)
    if parts.hostname not in LOCAL_HOSTS or parts.password or not exists(REDIS_SOCKET):
        return {}
    return {"REDIS_URL": f"unix://{REDIS_SOCKET}?db={db}",
            "CELERY_BROKER_URL": f"redis+socket://{REDIS_SOCKET}?virtual_host={db}"}


def slot_env(environ, dotenv_text, slot, worktree, inherit_dotenv=False, exists=os.path.exists):
    if not 1 <= slot <= MAX_SLOT:
        raise ValueError(f"slot must be 1..{MAX_SLOT}, got {slot}")
    dotenv = parse_dotenv(dotenv_text, strip_comments=False)
    db_url = environ.get("DATABASE_URL") or dotenv.get("DATABASE_URL")
    if not db_url:
        raise ValueError("no DATABASE_URL in the environment or backend/.env")
    redis_url = environ.get("REDIS_URL") or dotenv.get("REDIS_URL") or DEFAULT_REDIS
    env = dict(environ)
    if inherit_dotenv:
        for key, value in dotenv.items():
            env.setdefault(key, value)
    env["DATABASE_URL"] = urlunsplit(urlsplit(pg_socket_url(db_url, exists))._replace(path=f"/plant_community_w{slot}"))
    env["REDIS_URL"] = urlunsplit(urlsplit(redis_url)._replace(path=f"/{9 + slot}"))
    socket_env = redis_socket_env(redis_url, 9 + slot, exists)
    if env.get("CELERY_BROKER_URL"):  # an explicit broker is the caller's choice
        socket_env.pop("CELERY_BROKER_URL", None)
    env.update(socket_env)
    packages = os.pathsep.join(
        str(Path(worktree) / "backend" / "packages" / n) for n in ("wagtail_forum", "wagtail_events"))
    env["PYTHONPATH"] = packages + (os.pathsep + environ["PYTHONPATH"] if environ.get("PYTHONPATH") else "")
    env["SWEEP_SLOT"] = str(slot)
    return env


def main(argv):
    args, worktree, explicit_main = argv[1:], Path(__file__).resolve().parents[2], None
    while args[:1] in (["--worktree"], ["--main-root"]) and len(args) > 1:
        flag, value, args = args[0], Path(args[1]).resolve(), args[2:]
        if not value.is_dir():
            print(f"slot_env: {flag} {value} is not a directory", file=sys.stderr)
            return 2
        if flag == "--main-root":
            explicit_main = value
            continue
        worktree = value
        # Todo 473: `--worktree .` from WT/backend would give WT/backend/backend/packages/... on PYTHONPATH
        # and fall back to the main checkout's .env without a word.
        top = top_level(worktree)
        if top != worktree:
            print(f"slot_env: --worktree {worktree} is not a worktree's top level (git says {top or 'no checkout'})",
                  file=sys.stderr)
            return 2
    if len(args) < 3 or args[1] != "--" or not args[0].isdigit():
        print(__doc__, file=sys.stderr)
        return 2
    try:
        main_root = explicit_main or main_checkout(worktree)
        dotenv, inherited = dotenv_path(worktree, main_root)
        web = web_env(worktree, main_root)
    except subprocess.CalledProcessError:
        dotenv, inherited, web = worktree / "backend" / ".env", False, {}
    try:
        env = slot_env(dict(os.environ), dotenv.read_text() if dotenv.is_file() else "", int(args[0]), worktree,
                       inherit_dotenv=inherited)
    except ValueError as exc:
        print(f"slot_env: {exc}", file=sys.stderr)
        return 2
    for key, value in web.items():
        env.setdefault(key, value)
    os.execvpe(args[2], args[2:], env)
    return 127  # not reached


if __name__ == "__main__":
    sys.exit(main(sys.argv))
