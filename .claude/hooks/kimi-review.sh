#!/usr/bin/env bash
# PreToolUse hook for Bash — when the about-to-run command is a real `git commit`,
# run kimi-review over the staged diff. CRITICAL findings block the commit;
# WARNING findings are surfaced as additionalContext but do not block.
#
# Skip semantics (all early exit 0, silently):
#   - $SKIP_KIMI_REVIEW=1                  → user opt-out (CI, rebases, known-good)
#   - `kimi-review` not on PATH            → dev without the tool installed
#   - `jq` not on PATH                     → cannot parse hook event or build JSON safely
# A review that times out (270 s) or fails to run also lets the commit through,
# but NOT silently: see step 8b (todo 735).
# Tests: .claude/hooks/test-kimi-review.sh

set -uo pipefail

# 1) Explicit opt-out
[ -n "${SKIP_KIMI_REVIEW:-}" ] && exit 0

# 2) Required tooling — auto-skip if missing
command -v jq >/dev/null 2>&1 || exit 0
command -v kimi-review >/dev/null 2>&1 || exit 0

# 3) Read the hook event JSON and extract the pending Bash command
INPUT=$(cat)
COMMAND=$(printf '%s' "$INPUT" | jq -re '.tool_input.command' 2>/dev/null) || exit 0

# 4) Match only real `git commit` invocations. Anchored at ^ so substrings like
#    `echo git commit ...` are rejected; trailing ([[:space:]]|$) so `commit-graph`
#    and other `commit*` subcommands are rejected. Allows leading VAR=val env
#    prefixes and `git -c key=val commit ...` chains.
GIT_COMMIT_RE='^([[:space:]]*[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]+[[:space:]]+)*git([[:space:]]+-c[[:space:]]+[^[:space:]]+)*[[:space:]]+commit([[:space:]]|$)'
[[ "$COMMAND" =~ $GIT_COMMIT_RE ]] || exit 0

# 5) No staged changes → nothing to review
FILES=$(git diff --cached --name-only 2>/dev/null)
[ -n "$FILES" ] || exit 0

# 6) Map staged files to docs/rules/ domains via the shared matcher. Single source
#    of truth: docs/rules/routing.json (also consumed by inject-patterns.sh and the
#    codify skill). The matcher is additive (this normalizes the old first-match-wins
#    case to the additive model inject-patterns.sh already used — strictly more
#    thorough for the gate). Fail-open: missing python3 or unreadable routing →
#    empty PATTERNS, so the review below still runs, just unscoped.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PATTERNS=''
if command -v python3 >/dev/null 2>&1; then
  PATTERNS=$(printf '%s' "$FILES" \
    | python3 "$PROJECT_ROOT/scripts/inject/route_domains.py" 2>/dev/null) \
    || PATTERNS=''
fi

# 7) Run review on the staged diff with Tier A deterministic verification. Only
#    CRITICAL + WARNING (project convention). docs/rules/ holds the compact
#    binding-rule checklists; missing files are silently skipped by kimi-review,
#    so passing names freely is safe.
#    kimi-review's own --pattern-max-chars defaults to 12000 PER FILE, which cut
#    8 of the 13 rule files -- testing.md (46 KB), security.md (26 KB),
#    react.md (20 KB) and the rest -- so a rule appended to any of them was
#    documentation at this gate too, never enforcement (todo 369). This cap is
#    independent of the PreToolUse hook-output limit, so raising it is free.
#    60000 covers every rule file today with headroom and still bounds growth:
#    the widest route is 5 domains (48 tracked files route to 5, measured -- an
#    earlier comment here said 4), and 5 x 60000 chars is ~75k tokens against
#    kimi-review's 131072 --max-tokens, leaving room for the diff itself.
RULES_MAX_CHARS=60000

# 7b) Stop the review at 270 s ourselves (todo 735). .claude/settings.json caps
#     this hook at 300 s, and Claude Code kills a hook at its cap before it can
#     print anything, so a review cut off there left no trace and the commit went
#     ahead. 270 s leaves 30 s to record and report the skip. The pre-commit gate
#     scales its own timeout with the diff (scripts/kimi-gate-lib.sh); this one
#     cannot rise above the settings cap, so it is fixed. KIMI_HOOK_TIMEOUT
#     overrides it for the tests only (a positive integer below 270).
HOOK_TIMEOUT=270
[[ "${KIMI_HOOK_TIMEOUT:-}" =~ ^[1-9][0-9]*$ ]] && [ "$KIMI_HOOK_TIMEOUT" -lt 270 ] && HOOK_TIMEOUT=$KIMI_HOOK_TIMEOUT
DIFF_BYTES=$(git diff --cached | wc -c | tr -d ' ')
if ! . "$PROJECT_ROOT/scripts/kimi-gate-lib.sh" 2>/dev/null; then
  jq -n '{"systemMessage":"kimi-review NOT run: scripts/kimi-gate-lib.sh is missing, so this commit was not reviewed.","hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"kimi-review NOT run: scripts/kimi-gate-lib.sh is missing, so this commit was not reviewed. Say so in the PR body."}}' 2>/dev/null || true
  exit 0
fi
TIMEOUT_CMD=$(kimi_gate_timeout_cmd "$HOOK_TIMEOUT")

if [ -n "$PATTERNS" ]; then
  REVIEW=$(git diff --cached | $TIMEOUT_CMD kimi-review \
    --scope "staged for commit" \
    --profile plant_id \
    --rules "$PATTERNS" \
    --pattern-max-chars "$RULES_MAX_CHARS" \
    --verify deterministic \
    --tiers CRITICAL,WARNING 2>&1)
else
  REVIEW=$(git diff --cached | $TIMEOUT_CMD kimi-review \
    --scope "staged for commit" \
    --profile plant_id \
    --verify deterministic \
    --tiers CRITICAL,WARNING 2>&1)
fi
REVIEW_STATUS=$?

# 8) Block only on the engine's blocking exit code (2 = a CRITICAL survived
#    verification). The engine emits structured findings and owns the blocking
#    decision, so the hook no longer parses prose. Any other non-zero exit is a
#    tool error (timeout, missing key): it fails open in step 8b, never blocks.
if [ "$REVIEW_STATUS" -eq 2 ]; then
  REASON=$(printf 'kimi-review blocked the commit — verified CRITICAL finding present.\n\n%s\n\n%s' \
    "${PATTERNS:+rules: $PATTERNS}" \
    "$REVIEW")
  jq -n --arg reason "$REASON" \
    '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":$reason}}'
  exit 0
fi

# 8b) Timeout (124) or any other tool error: the commit goes ahead unreviewed.
#     Record it in the shared skip log and say so to Claude (additionalContext)
#     and to the user (systemMessage), instead of passing the error text along
#     labelled as findings (todo 735).
if [ "$REVIEW_STATUS" -ne 0 ]; then
  REASON=error
  [ "$REVIEW_STATUS" -eq 124 ] && REASON=timeout
  kimi_gate_record_skip claude-hook "$REASON" "$REVIEW_STATUS" "$HOOK_TIMEOUT" "$DIFF_BYTES" 2>/dev/null
  BANNER=$(kimi_gate_skip_banner "$REASON" "$REVIEW_STATUS" "$HOOK_TIMEOUT")
  jq -n --arg b "$BANNER" --arg r "$REVIEW" \
    '{"systemMessage":($b | split("\n") | map(select(test("^=+$") | not)) | .[0:2] | join(" ")),"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":($b + "\nkimi-review output:\n" + $r)}}' \
    2>/dev/null || true
  exit 0
fi

# 9) No CRITICAL — surface review (including any WARNING) as additionalContext.
jq -n --arg r "$REVIEW" --arg p "$PATTERNS" \
  '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":((if ($p | length) > 0 then "kimi-review rules: " + $p + "\n" else "" end) + "kimi-review findings (WARNING is non-blocking; CRITICAL would have blocked):\n" + $r)}}' \
  2>/dev/null || true
exit 0
