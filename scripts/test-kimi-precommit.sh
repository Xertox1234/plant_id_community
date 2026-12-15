#!/usr/bin/env bash
# Tests for scripts/kimi-precommit.sh and scripts/kimi-gate-lib.sh (todo 735).
# Hermetic: runs the gate in a throwaway git repo with a stub `kimi-review` on
# PATH and a private skip log. No API key, no network. Run from anywhere:
#   bash scripts/test-kimi-precommit.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

WORK=$(mktemp -d) && [ -n "$WORK" ] || { echo "FAIL: mktemp failed"; exit 1; }
trap 'rm -rf "$WORK"' EXIT

# ---------- timeout formula (kimi-gate-lib.sh) ----------
# shellcheck source=scripts/kimi-gate-lib.sh
. "$ROOT/scripts/kimi-gate-lib.sh"
t() { KIMI_GATE_TIMEOUT="${2:-}" kimi_gate_timeout "$1"; }
check "empty diff gets the 300 s floor"            '[ "$(t 0)" = 300 ]'
check "16 KiB still gets the floor"                '[ "$(t 16384)" = 300 ]'
check "one byte past 16 KiB adds one 30 s step"    '[ "$(t 16385)" = 330 ]'
check "32 KiB is one step"                         '[ "$(t 32768)" = 330 ]'
check "80 KiB is four steps (420 s)"               '[ "$(t 81920)" = 420 ]'
check "96 KiB reaches the 450 s ceiling"           '[ "$(t 98304)" = 450 ]'
check "10 MB stays at the ceiling"                 '[ "$(t 10485760)" = 450 ]'
check "a non-number size falls back to the floor"  '[ "$(t abc)" = 300 ]'
check "KIMI_GATE_TIMEOUT overrides the formula"    '[ "$(t 10485760 7)" = 7 ]'
check "a bad KIMI_GATE_TIMEOUT is ignored"         '[ "$(t 0 -5)" = 300 ]'

# ---------- the gate, end to end ----------
REPO="$WORK/repo"; STUB="$WORK/stub"; LOG="$WORK/skips.log"
mkdir -p "$REPO/scripts" "$STUB"
cp "$ROOT/scripts/kimi-precommit.sh" "$ROOT/scripts/kimi-gate-lib.sh" "$REPO/scripts/"
# No check-kimi-engine.sh in the throwaway repo: the gate skips the drift check.
git -C "$REPO" init -q
git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
echo base > "$REPO/a.txt"; git -C "$REPO" add a.txt; git -C "$REPO" commit -qm base
echo changed > "$REPO/a.txt"; git -C "$REPO" add a.txt

# KIMI_STUB: clean | critical | timeout (exit 124) | error (exit 3) | slow (5 s)
cat > "$STUB/kimi-review" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
case "${KIMI_STUB:-clean}" in
  clean)    echo "No findings in requested tiers: CRITICAL, WARNING"; exit 0;;
  critical) echo "[CRITICAL] a.txt:1 stub"; exit 2;;
  timeout)  exit 124;;
  error)    echo "boom"; exit 3;;
  slow)     sleep 5; exit 0;;
esac
EOF
chmod +x "$STUB/kimi-review"

gate() { # $1 stub mode; extra env via the caller; prints combined output, sets RC
  OUT=$(cd "$REPO" && KIMI_STUB="$1" KIMI_SKIP_LOG="${GATE_LOG:-$LOG}" PATH="$STUB:$PATH" \
        bash scripts/kimi-precommit.sh 2>&1); RC=$?
}
lines() { [ -f "$LOG" ] && wc -l < "$LOG" | tr -d ' ' || echo 0; }

: > "$LOG"; gate clean
check "clean review exits 0"                       '[ "$RC" = 0 ]'
check "clean review writes no skip line"           '[ "$(lines)" = 0 ]'
check "clean review prints no NOT REVIEWED block"  '! grep -q "NOT REVIEWED" <<< "$OUT"'

: > "$LOG"; gate critical
check "a verified CRITICAL still blocks (exit 1)"  '[ "$RC" = 1 ]'
check "a CRITICAL writes no skip line"             '[ "$(lines)" = 0 ]'

: > "$LOG"; gate timeout
check "timeout (124) fails open (exit 0)"          '[ "$RC" = 0 ]'
check "timeout prints the NOT REVIEWED block"      'grep -q "THIS COMMIT WAS NOT REVIEWED" <<< "$OUT"'
check "timeout keeps the phrase completing-todos keys on" 'grep -q "timed out after 300s; skipping gate" <<< "$OUT"'
check "timeout writes exactly one skip line"       '[ "$(lines)" = 1 ]'
TREE=$(git -C "$REPO" write-tree)
check "the line names gate, reason, timeout, tree" \
  'grep -qE "^[0-9TZ:-]+	pre-commit	timeout	exit=124	timeout=300s	bytes=[0-9]+	(master|main)	$TREE	files=1$" "$LOG"'
check "the block says where it was recorded"       'grep -q "Recorded in: $LOG" <<< "$OUT"'

: > "$LOG"; gate error
check "a tool error fails open (exit 0)"           '[ "$RC" = 0 ]'
check "a tool error is logged as an error"         'grep -q "	pre-commit	error	exit=3	" "$LOG"'
check "a tool error names its exit status"         'grep -q "failed to run (exit 3); skipping gate" <<< "$OUT"'

if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
  : > "$LOG"; START=$(date +%s)
  OUT=$(cd "$REPO" && KIMI_STUB=slow KIMI_GATE_TIMEOUT=1 KIMI_SKIP_LOG="$LOG" PATH="$STUB:$PATH" \
        bash scripts/kimi-precommit.sh 2>&1); RC=$?
  ELAPSED=$(( $(date +%s) - START ))
  check "the gate's timeout stops a slow review"   '[ "$ELAPSED" -lt 4 ] && [ "$RC" = 0 ]'
  check "a real timeout is logged as a timeout"    'grep -q "	timeout	exit=124	timeout=1s	" "$LOG"'
else
  echo "SKIP: neither timeout nor gtimeout installed — real-timeout case"
fi

# Stock macOS has no timeout/gtimeout: the perl fallback must behave the same.
: > "$LOG"; START=$(date +%s)
OUT=$(cd "$REPO" && KIMI_GATE_FORCE_PERL_TIMEOUT=1 KIMI_STUB=slow KIMI_GATE_TIMEOUT=1 KIMI_SKIP_LOG="$LOG" \
      PATH="$STUB:$PATH" bash scripts/kimi-precommit.sh 2>&1); RC=$?
ELAPSED=$(( $(date +%s) - START ))
check "the perl fallback stops a slow review"      '[ "$ELAPSED" -lt 4 ] && [ "$RC" = 0 ]'
check "the perl fallback reports exit 124"         'grep -q "	timeout	exit=124	timeout=1s	" "$LOG"'
: > "$LOG"
OUT=$(cd "$REPO" && KIMI_GATE_FORCE_PERL_TIMEOUT=1 KIMI_STUB=critical KIMI_SKIP_LOG="$LOG" \
      PATH="$STUB:$PATH" bash scripts/kimi-precommit.sh 2>&1); RC=$?
check "the perl fallback passes a CRITICAL through" '[ "$RC" = 1 ] && [ ! -s "$LOG" ]'

GATE_LOG=/nonexistent-dir/skips.log gate timeout
check "an unwritable skip log still exits 0"       '[ "$RC" = 0 ]'
check "an unwritable skip log still prints the block" 'grep -q "THIS COMMIT WAS NOT REVIEWED" <<< "$OUT"'
check "an unwritable skip log says so"             'grep -q "recorded nowhere else" <<< "$OUT"'

: > "$LOG"
OUT=$(cd "$REPO" && SKIP_KIMI_REVIEW=1 KIMI_STUB=timeout KIMI_SKIP_LOG="$LOG" PATH="$STUB:$PATH" \
      bash scripts/kimi-precommit.sh 2>&1); RC=$?
check "SKIP_KIMI_REVIEW=1 is a deliberate bypass, not logged" '[ "$RC" = 0 ] && [ "$(lines)" = 0 ]'

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
