#!/usr/bin/env bash
# pre-commit hook body: run ONLY the test files staged in this commit, so a
# commit that touches no tests pays nothing. One hook per platform in
# .pre-commit-config.yaml names the platform; pre-commit appends the staged
# paths (repo-relative) that matched the hook's `files:` regex.
#
#   scripts/test-staged.sh backend <backend/.../test_x.py ...>   pytest
#   scripts/test-staged.sh web     <web/src/.../x.test.tsx ...>  vitest
#   scripts/test-staged.sh flutter <plant_community_mobile/test/.../x_test.dart ...>
#
# Needs bash >= 4 (mapfile): pre-commit resolves the shebang on PATH, where
# Homebrew bash lives; macOS /bin/bash is 3.2. Same precedent as bin/test-start.sh.
#
# Backend: the interpreter is this checkout's backend/venv, or, in a git
# worktree (no venv: it is gitignored), the main checkout's backend/venv
# (todo 687; scripts/mypy_staged.py resolves it the same way). Either way this
# checkout's backend/packages/wagtail_forum and wagtail_events go first on
# PYTHONPATH, because the main venv's editable installs point at the MAIN
# checkout's copies.
#
# Fail-closed: a missing toolchain fails the commit with a message rather than
# passing by emptiness. Bypass one commit with SKIP=<hook-id> (for example when
# another pytest run already holds the test database).
set -uo pipefail
platform="${1:-}"; shift || true
root="$(cd "$(dirname "$0")/.." && pwd)"
[ "$#" -gt 0 ] || exit 0

backend_python() { # prints the venv python to use; non-zero when there is none
  local own="$root/backend/venv/bin/python" common
  if [ -x "$own" ]; then printf '%s\n' "$own"; return 0; fi
  common="$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  [ -n "$common" ] || return 1
  local shared
  shared="$(dirname "$common")/backend/venv/bin/python"
  [ -x "$shared" ] || return 1
  printf '%s\n' "$shared"
}

strip_prefix() { # $1=prefix, rest=paths → prints each path without the prefix
  local prefix="$1"; shift
  for f in "$@"; do printf '%s\n' "${f#"$prefix"}"; done
}

case "$platform" in
  backend)
    cd "$root/backend" || exit 2
    if ! python="$(backend_python)"; then
      echo "test-staged: backend/venv/bin/python is missing here and in the main checkout; create the venv or commit with SKIP=pytest-staged" >&2
      exit 1
    fi
    packages="$root/backend/packages"
    export PYTHONPATH="$packages/wagtail_forum:$packages/wagtail_events${PYTHONPATH:+:$PYTHONPATH}"
    mapfile -t files < <(strip_prefix "backend/" "$@")
    "$python" -m pytest -q -p no:cacheprovider "${files[@]}"; rc=$?
    # 5 = nothing collected: a staged conftest.py, tests/__init__.py or one of
    # the two files pytest.ini --ignore's. Not a failure.
    [ "$rc" -eq 5 ] && rc=0
    exit "$rc"
    ;;
  web)
    cd "$root/web" || exit 2
    if [ ! -x node_modules/.bin/vitest ]; then
      echo "test-staged: web/node_modules/.bin/vitest is missing; run npm ci or commit with SKIP=vitest-staged" >&2
      exit 1
    fi
    mapfile -t files < <(strip_prefix "web/" "$@")
    exec node_modules/.bin/vitest run "${files[@]}"
    ;;
  flutter)
    cd "$root/plant_community_mobile" || exit 2
    if ! command -v flutter >/dev/null 2>&1; then
      echo "test-staged: flutter is not on PATH; install it or commit with SKIP=flutter-test-staged" >&2
      exit 1
    fi
    mapfile -t files < <(strip_prefix "plant_community_mobile/" "$@")
    # Flutter reads its own version with git in the SDK checkout. In a
    # worktree commit git exports GIT_DIR (and always GIT_INDEX_FILE) to
    # hooks, so that read lands on THIS repo: the SDK reports 0.0.0-unknown,
    # pub refuses to resolve, and the bogus version is written into the SDK's
    # bin/cache/flutter.version.json for every later run (2026-10-19).
    exec env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_PREFIX \
      flutter test "${files[@]}"
    ;;
  *)
    echo "test-staged: unknown platform '$platform' (backend|web|flutter)" >&2
    exit 2
    ;;
esac
