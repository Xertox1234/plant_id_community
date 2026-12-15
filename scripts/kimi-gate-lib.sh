#!/usr/bin/env bash
# Shared by the two kimi-review commit gates (todo 735):
#   scripts/kimi-precommit.sh      the pre-commit hook
#   .claude/hooks/kimi-review.sh   the Claude Code PreToolUse hook
# Source it; it defines functions only and changes no shell options.
#
# Both gates fail open: a review that times out or cannot run never blocks a
# commit (owner decision 2026-12-15, todo 735). What they must not do is look
# like a pass. kimi_gate_record_skip writes a durable line to a log shared by
# every worktree, and kimi_gate_skip_banner prints a block that says plainly the
# commit was NOT reviewed. Read the log with:
#   cat "$(git rev-parse --path-format=absolute --git-common-dir)/kimi-review-skips.log"
# Its tree column is `git write-tree` of the staged index, so a line maps to the
# commit whose tree it is: git log --all --format='%h %T %s' | grep <tree>

# Timeout for one review, from the staged diff's size in bytes.
#
# 300 s up to 16 KiB, then +30 s per further 16 KiB (or part), capped at 450 s.
# Why 450: the engine makes at most 3 draft attempts of 90 s each and starts
# none after its 330 s KIMI_REVIEW_BUDGET_SECONDS, so a review cannot usefully
# run past ~420 s; more time buys nothing. 450 s also leaves 150 s of a 600 s
# Bash call for the other commit hooks. The floor stays 300 because the 273 s
# retry envelope does not shrink with a small diff.
# KIMI_GATE_TIMEOUT, when set to a positive integer, replaces the computed value
# (tests, or a one-off longer wait).
KIMI_GATE_TIMEOUT_FLOOR=300
KIMI_GATE_TIMEOUT_CEILING=450
KIMI_GATE_STEP_BYTES=16384
KIMI_GATE_STEP_SECONDS=30

kimi_gate_timeout() {
  local bytes="${1:-0}" t extra
  if [[ "${KIMI_GATE_TIMEOUT:-}" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' "$KIMI_GATE_TIMEOUT"; return 0
  fi
  [[ "$bytes" =~ ^[0-9]+$ ]] || bytes=0
  t=$KIMI_GATE_TIMEOUT_FLOOR
  if [ "$bytes" -gt "$KIMI_GATE_STEP_BYTES" ]; then
    extra=$(( (bytes - KIMI_GATE_STEP_BYTES + KIMI_GATE_STEP_BYTES - 1) / KIMI_GATE_STEP_BYTES ))
    t=$(( t + extra * KIMI_GATE_STEP_SECONDS ))
  fi
  [ "$t" -gt "$KIMI_GATE_TIMEOUT_CEILING" ] && t=$KIMI_GATE_TIMEOUT_CEILING
  printf '%s\n' "$t"
}

# Prints the command prefix that enforces a timeout of $1 seconds, or nothing
# when neither timeout nor gtimeout is installed.
kimi_gate_timeout_cmd() {
  if [ -z "${KIMI_GATE_FORCE_PERL_TIMEOUT:-}" ] && command -v timeout >/dev/null 2>&1; then
    printf 'timeout %s\n' "$1"
  elif [ -z "${KIMI_GATE_FORCE_PERL_TIMEOUT:-}" ] && command -v gtimeout >/dev/null 2>&1; then
    printf 'gtimeout %s\n' "$1"
  elif command -v perl >/dev/null 2>&1; then
    # Stock macOS has neither timeout nor gtimeout (they come with coreutils).
    # Without a limit the Claude hook would be killed at its settings cap before
    # it could report the skip, so fall back to perl, which macOS always has.
    printf 'kimi_gate_perl_timeout %s\n' "$1"
  fi
}

# kimi_gate_perl_timeout SECS CMD...: runs CMD; after SECS sends it TERM and
# returns 124, like coreutils timeout. Like it, CMD gets its own process group
# and the whole group is signalled, so a grandchild cannot hold the pipe open. Otherwise returns CMD's own status.
kimi_gate_perl_timeout() {
  perl -e '
    my $t = shift;
    my $pid = fork;
    die "fork: $!\n" unless defined $pid;
    if (!$pid) { setpgrp(0, 0); exec @ARGV; exit 127 }
    $SIG{ALRM} = sub { kill "TERM", -$pid; waitpid($pid, 0); exit 124 };
    alarm $t;
    waitpid($pid, 0);
    exit(($? & 127) ? 128 + ($? & 127) : $? >> 8);
  ' "$@"
}

kimi_gate_skip_log() {
  if [ -n "${KIMI_SKIP_LOG:-}" ]; then printf '%s\n' "$KIMI_SKIP_LOG"; return 0; fi
  local common
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [ -n "$common" ] || return 1
  printf '%s/kimi-review-skips.log\n' "$common"
}

# $1 gate name, $2 reason ("timeout" or "error"), $3 exit status, $4 timeout s,
# $5 diff bytes. Appends one tab-separated line:
#   utc-time  gate  reason  exit=N  timeout=Ns  bytes=N  branch  tree  files=N
# Never fails the caller: a log it cannot write is reported on stderr.
kimi_gate_record_skip() {
  local gate="$1" reason="$2" status="$3" secs="$4" bytes="$5" log branch tree files
  branch=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')
  tree=$(git write-tree 2>/dev/null || echo '?')
  files=$(git diff --cached --name-only 2>/dev/null | wc -l | tr -d ' ')
  if log=$(kimi_gate_skip_log) && printf '%s\t%s\t%s\texit=%s\ttimeout=%ss\tbytes=%s\t%s\t%s\tfiles=%s\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$gate" "$reason" "$status" "$secs" "$bytes" \
      "$branch" "$tree" "$files" >> "$log" 2>/dev/null; then
    KIMI_GATE_LOGGED="$log"
  else
    KIMI_GATE_LOGGED=""
    echo "kimi-review: could not write the skip log${log:+ ($log)}; this skip is recorded nowhere else." >&2
  fi
}

# $1 reason, $2 exit status, $3 timeout s. Prints the block to stdout. It keeps
# the phrase "timed out; skipping gate", which completing-todos keys on.
kimi_gate_skip_banner() {
  local reason="$1" status="$2" secs="$3" what
  if [ "$reason" = "timeout" ]; then
    what="kimi-review timed out after ${secs}s; skipping gate."
  else
    what="kimi-review failed to run (exit $status); skipping gate."
  fi
  cat <<EOF
================================================================
KIMI-REVIEW SKIPPED: THIS COMMIT WAS NOT REVIEWED
$what
The commit goes ahead (the gate fails open), but nothing reviewed it.
Say so in the PR body, or review it by hand before merge:
  kimi-review --base main --profile plant_id --tiers CRITICAL,WARNING
Recorded in: ${KIMI_GATE_LOGGED:-nowhere (the log could not be written)}
================================================================
EOF
}
