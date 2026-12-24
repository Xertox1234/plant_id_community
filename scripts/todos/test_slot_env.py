#!/usr/bin/env python3
"""Tests for scripts/todos/slot_env.py.

Run: python3 scripts/todos/test_slot_env.py (also run by harness-ci.yml).

Two concurrent backend test runs sharing one database produce fake failures
(memory: project_reuse_db_wagtail_root_truncation). These pin that each slot
gets its own database and Redis DB, and that nothing leaks into .env.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import types
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import slot_env as se  # noqa: E402

FAILURES = []


def NO_SOCKETS(path):  # the TCP checks must not depend on this machine's /tmp
    return False


def sockets(*present):
    return lambda path: path in present


def check(label, condition, detail=""):
    print(f"  {'PASS' if condition else 'FAIL'}  {label}{'' if condition else f'  -- {detail}'}")
    if not condition:
        FAILURES.append(label)


DOTENV = (
    "# comment\nSECRET_KEY=abc\nDATABASE_URL='postgresql://u:p@localhost:5432/plant_community?sslmode=disable'\n"
    "export REDIS_URL=redis://127.0.0.1:6379/1\n"
)


def mutant(old, new):
    """slot_env.py with one exact replacement, loaded as its own module, so a check can show the test fails
    once the fix it names is removed (as test_state_flow.mutant does for state.py)."""
    path = Path(__file__).with_name("slot_env.py")
    src = path.read_text()
    if src.count(old) != 1:
        raise AssertionError(f"mutation anchor not found once: {old!r}")
    mod = types.ModuleType("slot_env_mutant")
    mod.__file__ = str(path)
    exec(compile(src.replace(old, new), str(path), "exec"), mod.__dict__)
    return mod


def check_both(label, case, old, new):
    """case(slot_env) must be True and case(mutant) False."""
    check(label, case(se) is True)
    check(f"{label} -- and fails with the fix removed", case(mutant(old, new)) is False)


def main():
    parsed = se.parse_dotenv(DOTENV)
    check("parse_dotenv strips quotes and export", parsed["REDIS_URL"] == "redis://127.0.0.1:6379/1"
          and parsed["DATABASE_URL"].startswith("postgresql://"), parsed)
    # Todo 468 m5 residual: `KEY=value # note` masked `value # note`, and the bare value leaked.
    parsed = se.parse_dotenv("A=value-one # note\nB='quoted # kept'\nC=abc#def\nD=\"dq value\" # c\nE=x-y\t# tab\n")
    check("468: parse_dotenv strips an inline # comment from an unquoted value, and only there",
          parsed == {"A": "value-one", "B": "quoted # kept", "C": "abc#def", "D": "dq value", "E": "x-y"}, parsed)
    # PR #870 round 1: python-decouple (what the backend reads) keeps ` # note` as part of the value,
    # so an inherited .env value must reach the worker as the app would read it.
    env = se.slot_env({}, DOTENV + "LEGACY_PW=abc #defghijkl\n", 1, "/wt", inherit_dotenv=True, exists=NO_SOCKETS)
    check("PR #870: an inherited value keeps an inline # the way decouple reads it",
          env["LEGACY_PW"] == "abc #defghijkl", env.get("LEGACY_PW"))

    env = se.slot_env({"PATH": "/bin"}, DOTENV, 2, "/wt/g1", exists=NO_SOCKETS)
    check("slot 2 gets its own database",
          env["DATABASE_URL"] == "postgresql://u:p@localhost:5432/plant_community_w2?sslmode=disable", env)
    check("slot 2 gets Redis DB 11", env["REDIS_URL"] == "redis://127.0.0.1:6379/11")
    check("PYTHONPATH puts the worktree's packages first",
          env["PYTHONPATH"] == os.pathsep.join(
              ["/wt/g1/backend/packages/wagtail_forum", "/wt/g1/backend/packages/wagtail_events"]))
    check("other variables pass through", env["PATH"] == "/bin")
    check("SWEEP_SLOT is set", env["SWEEP_SLOT"] == "2")

    env = se.slot_env({"DATABASE_URL": "postgres://h/plant_community_w5", "PYTHONPATH": "/x"}, DOTENV, 3, "/wt", exists=NO_SOCKETS)
    check("an environment DATABASE_URL wins and is re-slotted", env["DATABASE_URL"] == "postgres://h/plant_community_w3")
    check("an existing PYTHONPATH is kept after ours", env["PYTHONPATH"] == os.pathsep.join(
        ["/wt/backend/packages/wagtail_forum", "/wt/backend/packages/wagtail_events", "/x"]))

    for bad in (0, 7):
        try:
            se.slot_env({}, DOTENV, bad, "/wt", exists=NO_SOCKETS)
            raised = False
        except ValueError:
            raised = True
        check(f"slot {bad} is refused", raised)
    try:
        se.slot_env({}, "SECRET_KEY=x\n", 1, "/wt", exists=NO_SOCKETS)
        raised = False
    except ValueError:
        raised = True
    check("no DATABASE_URL anywhere is refused, not defaulted", raised)
    check("Redis defaults to localhost when unset",
          se.slot_env({}, "DATABASE_URL=postgres://h/db\n", 1, "/wt", exists=NO_SOCKETS)["REDIS_URL"] == "redis://127.0.0.1:6379/10")

    # Pilot 2026-09-28: .worktreeinclude delivered no backend/.env to either harness worktree,
    # so python-decouple had nothing to read. The main checkout's values come in as process env.
    env = se.slot_env({"PATH": "/bin"}, DOTENV, 1, "/wt", exists=NO_SOCKETS)
    check("a worktree's own .env is not copied into the environment", "SECRET_KEY" not in env, env)
    env = se.slot_env({"PATH": "/bin", "DEBUG": "False"}, DOTENV + "DEBUG=True\nALLOWED_HOSTS=x\n", 1, "/wt",
                      inherit_dotenv=True, exists=NO_SOCKETS)
    check("an inherited .env reaches the environment", env.get("ALLOWED_HOSTS") == "x", env)
    check("an inherited .env never overrides the environment", env["DEBUG"] == "False", env)
    check("an inherited DATABASE_URL is still re-slotted",
          env["DATABASE_URL"] == "postgresql://u:p@localhost:5432/plant_community_w1?sslmode=disable", env)

    # The sandbox blocks loopback TCP but can allow a listed Unix socket (todo 469), so a local
    # service whose socket file exists is reached through it.
    both = sockets("/tmp/.s.PGSQL.5432", "/tmp/redis.sock")
    env = se.slot_env({}, DOTENV, 2, "/wt", exists=both)
    check("local Postgres with a socket uses it, keeping user and slot",
          env["DATABASE_URL"] == "postgresql://u:p@%2Ftmp:5432/plant_community_w2?sslmode=disable", env)
    check("local Redis with a socket uses it on the slot's DB", env["REDIS_URL"] == "unix:///tmp/redis.sock?db=11", env)
    check("Celery gets its own socket form", env["CELERY_BROKER_URL"] == "redis+socket:///tmp/redis.sock?virtual_host=11",
          env)
    env = se.slot_env({"DATABASE_URL": "postgres://localhost/x"}, "", 1, "/wt", exists=both)
    check("a URL with no user or port becomes a bare socket host",
          env["DATABASE_URL"] == "postgres://%2Ftmp/plant_community_w1", env)
    env = se.slot_env({"DATABASE_URL": "postgres://127.0.0.1:5433/x"}, "", 1, "/wt", exists=both)
    check("the socket file follows the URL's port", env["DATABASE_URL"] == "postgres://127.0.0.1:5433/plant_community_w1",
          env)
    env = se.slot_env({"DATABASE_URL": "postgres://db.example.com/x", "REDIS_URL": "redis://cache.example.com:6379/1"},
                      "", 1, "/wt", exists=both)
    check("a remote Postgres stays on TCP", env["DATABASE_URL"] == "postgres://db.example.com/plant_community_w1", env)
    check("a remote Redis stays on TCP and sets no broker",
          env["REDIS_URL"] == "redis://cache.example.com:6379/10" and "CELERY_BROKER_URL" not in env, env)
    env = se.slot_env({}, DOTENV, 1, "/wt", exists=sockets("/tmp/.s.PGSQL.5432"))
    check("no Redis socket file: Redis stays on TCP",
          env["REDIS_URL"] == "redis://127.0.0.1:6379/10" and "CELERY_BROKER_URL" not in env, env)
    env = se.slot_env({"REDIS_URL": "redis://:pw@localhost:6379/1"}, DOTENV, 1, "/wt", exists=both)
    check("a Redis URL with a password stays on TCP", env["REDIS_URL"] == "redis://:pw@localhost:6379/10", env)
    env = se.slot_env({"CELERY_BROKER_URL": "redis://elsewhere/2"}, DOTENV, 1, "/wt", exists=both)
    check("an explicit CELERY_BROKER_URL is kept", env["CELERY_BROKER_URL"] == "redis://elsewhere/2", env)

    with tempfile.TemporaryDirectory() as tmp:
        main_root, wt = Path(tmp) / "main", Path(tmp) / "wt"
        (main_root / "backend").mkdir(parents=True)
        (wt / "backend").mkdir(parents=True)
        (main_root / "backend" / ".env").write_text("DATABASE_URL=postgres://h/main\n")
        path, inherited = se.dotenv_path(wt, main_root)
        check("a worktree without backend/.env reads the main checkout's",
              path == main_root / "backend" / ".env" and inherited, (path, inherited))
        (wt / "backend" / ".env").write_text("DATABASE_URL=postgres://h/wt\n")
        path, inherited = se.dotenv_path(wt, main_root)
        check("a worktree's own backend/.env wins", path == wt / "backend" / ".env" and not inherited,
              (path, inherited))
        path, inherited = se.dotenv_path(wt, wt)
        check("the main checkout itself never inherits from itself", not inherited, (path, inherited))

    # End to end through a real `git worktree add` (review round 1 of PR #864): the flag must reach
    # slot_env, and main_checkout must name the main checkout from either side, whatever the cwd.
    with tempfile.TemporaryDirectory() as tmp:
        main_root, wt = Path(tmp) / "main", Path(tmp) / "wt"
        (main_root / "scripts" / "todos").mkdir(parents=True)
        shutil.copy(Path(__file__).with_name("slot_env.py"), main_root / "scripts" / "todos" / "slot_env.py")
        git = ["git", "-c", "user.name=x", "-c", "user.email=x@x", "-C", str(main_root)]
        subprocess.run(git + ["init", "-q"], check=True)
        subprocess.run(git + ["add", "."], check=True)
        subprocess.run(git + ["commit", "-q", "-m", "init"], check=True)
        subprocess.run(git + ["worktree", "add", "-q", str(wt)], check=True)
        (main_root / "backend").mkdir()
        (main_root / "backend" / ".env").write_text("DATABASE_URL=postgres://h/main\nFOO=bar\n")

        cwd = os.getcwd()
        os.chdir(tmp)
        try:
            check("main_checkout names the main checkout from a worktree",
                  se.main_checkout(wt).resolve() == main_root.resolve(), se.main_checkout(wt))
            check("main_checkout names the main checkout from itself, cwd elsewhere",
                  se.main_checkout(main_root).resolve() == main_root.resolve(), se.main_checkout(main_root))
        finally:
            os.chdir(cwd)

        out = subprocess.run(
            [sys.executable, str(wt / "scripts" / "todos" / "slot_env.py"), "1", "--", sys.executable, "-c",
             "import os; print(os.environ.get('FOO'), os.environ['DATABASE_URL'])"],
            capture_output=True, text=True, env={k: v for k, v in os.environ.items()
                                                 if k not in ("FOO", "DATABASE_URL")})
        check("a worktree without backend/.env runs with the main checkout's values",
              out.stdout.split() == ["bar", "postgres://h/plant_community_w1"], (out.stdout, out.stderr))

        # todo 469: a copy outside the worktree (this checkout's) is pointed at it explicitly.
        this_copy = [sys.executable, str(Path(__file__).with_name("slot_env.py"))]
        out = subprocess.run(
            this_copy + ["--worktree", str(wt), "2", "--", sys.executable, "-c",
                         "import os; print(os.environ.get('FOO'), *os.environ['PYTHONPATH'].split(os.pathsep)[:2])"],
            capture_output=True, text=True, env={k: v for k, v in os.environ.items()
                                                 if k not in ("FOO", "DATABASE_URL", "PYTHONPATH")})
        check("--worktree uses that worktree's packages and its main checkout's .env",
              out.stdout.split() == ["bar"] + [str(wt.resolve() / "backend" / "packages" / n)
                                               for n in ("wagtail_forum", "wagtail_events")],
              (out.stdout, out.stderr))
        out = subprocess.run(this_copy + ["--worktree", str(Path(tmp) / "missing"), "1", "--", "true"],
                             capture_output=True, text=True)
        check("--worktree naming no directory exits 2", out.returncode == 2 and "not a directory" in out.stderr,
              (out.returncode, out.stderr))
        # Todo 473: `--worktree .` from WT/backend named a directory inside the worktree, not its top.
        (wt / "backend").mkdir(exist_ok=True)
        out = subprocess.run(this_copy + ["--worktree", str(wt / "backend"), "1", "--", "true"],
                             capture_output=True, text=True)
        check("473 AC3: --worktree naming a directory inside a worktree exits 2, naming the top level",
              out.returncode == 2 and "not a worktree's top level" in out.stderr and str(wt.resolve()) in out.stderr,
              (out.returncode, out.stderr))
        plain = Path(tmp) / "plain"
        plain.mkdir()
        out = subprocess.run(this_copy + ["--worktree", str(plain), "1", "--", "true"], capture_output=True, text=True)
        check("473: --worktree naming a directory outside any checkout exits 2",
              out.returncode == 2 and "no checkout" in out.stderr, (out.returncode, out.stderr))

        # Todo 479: the harness copies .worktreeinclude files from its own main checkout, so a fresh worktree
        # may have no web/.env. slot_env passes the main checkout's values as environment, which Vite reads first.
        (main_root / "web").mkdir()
        (main_root / "web" / ".env").write_text("# web\nVITE_API_URL=http://main.example # note\n")
        probe = [sys.executable, "-c", "import os; print(os.environ.get('VITE_API_URL'))"]
        clean_env = {k: v for k, v in os.environ.items() if k not in ("FOO", "DATABASE_URL", "VITE_API_URL")}
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + probe, capture_output=True, text=True,
                             env=clean_env)
        check("479: a worktree without web/.env gets the main checkout's web values, comments stripped as Vite does",
              out.stdout.strip() == "http://main.example", (out.stdout, out.stderr))
        (wt / "web").mkdir()
        (wt / "web" / ".env").write_text("VITE_API_URL=http://own\n")
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + probe, capture_output=True, text=True,
                             env=clean_env)
        check("479: a worktree with its own web/.env gets nothing from the main checkout (Vite reads its own)",
              out.stdout.strip() == "None", (out.stdout, out.stderr))
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + probe, capture_output=True, text=True,
                             env=clean_env | {"VITE_API_URL": "http://caller"})
        check("479: a value already in the environment wins", out.stdout.strip() == "http://caller",
              (out.stdout, out.stderr))

        # Todo 497 F8: only VITE_* keys are inherited, and an unreadable web/.env warns instead of a traceback.
        (wt / "web" / ".env").unlink()
        (main_root / "web" / ".env").write_text("VITE_API_URL=http://main.example\nSECRET_KEY=from-web\n")
        keys = [sys.executable, "-c", "import os; print(os.environ.get('VITE_API_URL'), os.environ.get('SECRET_KEY'))"]
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + keys, capture_output=True, text=True,
                             env={k: v for k, v in clean_env.items() if k != "SECRET_KEY"})
        check("497 F8: a non-VITE web/.env key never reaches the command (it would override backend/.env)",
              out.stdout.split() == ["http://main.example", "None"], (out.stdout, out.stderr))

        def web_keys(mod):
            return sorted(mod.web_env(wt, main_root)) == ["VITE_API_URL"]
        check_both("497 F8: web_env keeps only VITE_* keys", web_keys,
                   'if k.startswith("VITE_")}', '}')
        (main_root / "web" / ".env").write_bytes(b"VITE_API_URL=\xff\xfe\n")

        def unreadable(mod):
            try:
                return mod.web_env(wt, main_root) == {}
            except UnicodeDecodeError:
                return False
        check_both("497 F8: an unreadable web/.env inherits nothing instead of raising", unreadable,
                   "except (OSError, UnicodeDecodeError) as exc:", "except ZeroDivisionError as exc:")
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + probe, capture_output=True, text=True,
                             env=clean_env)
        check("497 F8: ... and slot_env still runs the command, with a warning",
              out.returncode == 0 and out.stdout.strip() == "None" and "cannot read" in out.stderr
              and "Traceback" not in out.stderr, (out.returncode, out.stdout, out.stderr))
        (main_root / "web" / ".env").write_text("VITE_API_URL=http://main.example\n")

        # Todo 492 AC4: --main-root names the env root explicitly, instead of the git-common-dir discovery.
        other = Path(tmp) / "other-main"
        (other / "backend").mkdir(parents=True)
        (other / "backend" / ".env").write_text("DATABASE_URL=postgres://h/other\nFOO=explicit\n")
        foo = [sys.executable, "-c", "import os; print(os.environ.get('FOO'))"]
        out = subprocess.run(this_copy + ["--worktree", str(wt), "--main-root", str(other), "1", "--"] + foo,
                             capture_output=True, text=True, env=clean_env)
        check("492 AC4: --main-root names the checkout whose .env a worktree without its own inherits",
              out.stdout.strip() == "explicit", (out.stdout, out.stderr))
        out = subprocess.run(this_copy + ["--main-root", str(other), "--worktree", str(wt), "1", "--"] + foo,
                             capture_output=True, text=True, env=clean_env)
        check("492 AC4: ... in either flag order", out.stdout.strip() == "explicit", (out.stdout, out.stderr))
        out = subprocess.run(this_copy + ["--worktree", str(wt), "1", "--"] + foo, capture_output=True, text=True,
                             env=clean_env)
        check("492 AC4: without --main-root the discovered main checkout is used, as before",
              out.stdout.strip() == "bar", (out.stdout, out.stderr))
        out = subprocess.run(this_copy + ["--main-root", str(Path(tmp) / "nope"), "1", "--", "true"],
                             capture_output=True, text=True)
        check("492 AC4: a --main-root naming no directory exits 2",
              out.returncode == 2 and "--main-root" in out.stderr and "not a directory" in out.stderr,
              (out.returncode, out.stderr))

    print()
    if FAILURES:
        print(f"FAILED: {len(FAILURES)} check(s): {', '.join(FAILURES)}")
        return 1
    print("All checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
