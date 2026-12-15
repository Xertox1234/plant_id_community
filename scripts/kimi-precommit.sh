#!/usr/bin/env bash
# Pre-commit kimi-review gate over the staged diff.
# A verified CRITICAL finding (engine exit code 2) blocks the commit; WARNING
# findings print but do not block.
#
# Bypass:    SKIP_KIMI_REVIEW=1 git commit ...
# Auto-skips when kimi-review is not on PATH (devs without the tool aren't blocked),
# on timeout, or when the kimi-review run itself fails — the gate fails open so a
# tooling problem never blocks an otherwise-valid commit. The engine owns the
# blocking decision via its exit code (2 = a CRITICAL survived verification).
# A timeout or failure is never silent (todo 735): it prints a NOT REVIEWED block
# and appends a line to the shared skip log (scripts/kimi-gate-lib.sh).

set -uo pipefail

[ "${SKIP_KIMI_REVIEW:-}" = "1" ] && exit 0

# Engine drift check: vendored scripts/kimi-review must match the canonical engine
# on this machine. Skips silently when the canonical is absent (see check script).
if [ -f scripts/check-kimi-engine.sh ]; then
  bash scripts/check-kimi-engine.sh || exit 1
fi

command -v kimi-review >/dev/null 2>&1 || exit 0

REVIEW_DIFF=$(git diff --cached)
[ -n "$REVIEW_DIFF" ] || exit 0

# shellcheck source=scripts/kimi-gate-lib.sh
. "$(dirname "$0")/kimi-gate-lib.sh"
DIFF_BYTES=$(printf '%s' "$REVIEW_DIFF" | wc -c | tr -d ' ')

# The backstop must outlast the engine's own retry envelope, or it cuts off the retry
# the engine budgets for. With --verify deterministic the engine makes one draft call:
# up to 3 attempts (call_with_retry retries=2) of up to 90 s each (the OpenAI client
# timeout) plus 1 s + 2 s backoff = 273 s, all under its 330 s KIMI_REVIEW_BUDGET_SECONDS.
# That 273 s covers the API attempts only: the engine's own setup (gathering context,
# building the prompt) and the deterministic verify come on top, so a run whose setup
# takes more than ~27 s can still hit this backstop on a third attempt and print
# "timed out" -- the gate then fails open. Lowering KIMI_REVIEW_BUDGET_SECONDS would not
# prevent that: the engine checks its deadline only before an attempt starts, so an
# in-flight 90 s call overruns any budget (todo 513).
# GATE_TIMEOUT is the floor. kimi_gate_timeout raises it with the staged diff's size,
# 30 s per 16 KiB past the first 16 KiB, to a 450 s ceiling: past ~420 s the engine
# (3 attempts of 90 s, none started after its 330 s budget) has nothing left to try
# (todo 735). The PreToolUse hook (.claude/hooks/kimi-review.sh) is capped at 300 s in
# .claude/settings.json and stops its own review at 270 s so it can still report it.
# The old 150 s cut off any review whose first attempt hit the 90 s client timeout
# before its retry could finish -- the likely (not measured) cause of 7 of 10 Land
# commits in todo-sweep run 2026-10-01-0121 printing "timed out" (todo 512).
GATE_TIMEOUT=300
[ "$GATE_TIMEOUT" -eq "$KIMI_GATE_TIMEOUT_FLOOR" ] || { echo "kimi gate: GATE_TIMEOUT and KIMI_GATE_TIMEOUT_FLOOR disagree" >&2; exit 1; }
REVIEW_TIMEOUT=$(kimi_gate_timeout "$DIFF_BYTES")
TIMEOUT_CMD=$(kimi_gate_timeout_cmd "$REVIEW_TIMEOUT")

REVIEW_RAW=$(printf '%s' "$REVIEW_DIFF" | NO_COLOR=1 $TIMEOUT_CMD kimi-review \
  --scope "pre-commit staged diff" \
  --tiers CRITICAL,WARNING \
  --profile plant_id \
  --verify deterministic 2>&1)
REVIEW_STATUS=$?
# Strip ANSI escape codes for clean display.
REVIEW_OUTPUT=$(printf '%s' "$REVIEW_RAW" | sed $'s/\x1b\\[[0-9;]*m//g')

printf '%s\n' "$REVIEW_OUTPUT"

# Engine exit 2 = a CRITICAL survived verification → block.
if [ "$REVIEW_STATUS" -eq 2 ]; then
  echo "" >&2
  echo "Commit blocked: kimi-review reported a verified CRITICAL finding above." >&2
  echo "Fix the issue or set SKIP_KIMI_REVIEW=1 to bypass." >&2
  exit 1
fi

# Any other non-zero exit fails open, but visibly and on the record (todo 735).
if [ "$REVIEW_STATUS" -ne 0 ]; then
  REASON=error
  [ "$REVIEW_STATUS" -eq 124 ] && REASON=timeout
  kimi_gate_record_skip pre-commit "$REASON" "$REVIEW_STATUS" "$REVIEW_TIMEOUT" "$DIFF_BYTES"
  kimi_gate_skip_banner "$REASON" "$REVIEW_STATUS" "$REVIEW_TIMEOUT"
  exit 0
fi
