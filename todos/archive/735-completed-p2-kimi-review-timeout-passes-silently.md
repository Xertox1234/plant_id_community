---
status: completed
priority: p2
issue_id: "735"
tags: [harness, pre-commit, kimi-review, owner]
dependencies: []
---

# A kimi-review timeout lets the commit through looking reviewed

## Problem

When `kimi-review` hits its 300 s limit, the pre-commit gate prints one line and
exits 0. pre-commit then shows the hook as `Passed`, so a commit that had no
review looks the same as one that passed review. Large diffs are the ones most
likely to time out and the ones that most need the review.

## Findings

Source: a Claude session committing forum-lows batch 3a on 2026-12-14.

- `scripts/kimi-precommit.sh` line 42: `GATE_TIMEOUT=300`. Lines 70-73: exit
  status 124 prints `kimi-review timed out; skipping gate.` and exits 0. Lines
  75-78 do the same for any other non-zero status ("failed to run").
- Two of the eight batch 3a commits timed out: `fix/lows3-m-dm` (PR #1466,
  12 files, +567/-136) and `fix/lows3-b-admin-b` (PR #1472, 18 files,
  +511/-81). Both hook lines read `Passed`, duration 300.1 s.
- The other six commits of similar size were reviewed inside the limit, so size
  alone does not decide it. The Mac was under load at the time (load average
  about 15, other test runs in progress), which may have contributed. Not
  measured.
- The comment above `GATE_TIMEOUT` records an earlier case: 7 of 10 Land
  commits in todo-sweep run 2026-10-01-0121 printed "timed out" (todo 512).
- Failing open is deliberate: an outage at the model provider should not stop
  all commits. The gap is that nothing records the skip where a reviewer will
  see it.

## Proposed Solutions

### Option 1: Keep failing open, but leave a durable mark

- **Implementation:** on timeout or failure-to-run, write a line to a tracked
  or well-known log and print a block that is hard to miss. Have the
  `kimi-review` GitHub workflow (`.github/workflows/kimi-review.yml`) review the
  PR diff, so a commit skipped locally is still reviewed before merge.
- **Pros:** commits never block on a provider outage; the skip is visible.
- **Cons:** relies on someone reading the PR check.
- **Effort:** 1 to 2 hours.
- **Risk:** low.

### Option 2: Fail closed on timeout, with an explicit bypass

- **Implementation:** exit 1 on status 124; the existing `SKIP_KIMI_REVIEW=1`
  is the bypass.
- **Pros:** an unreviewed commit is always a deliberate choice.
- **Cons:** a slow provider blocks every commit, including unattended sweeps.
- **Effort:** 15 minutes.
- **Risk:** medium, for the sweep engine.

### Option 3: Scale the timeout with diff size

- **Implementation:** compute the limit from the staged diff's size, with a
  ceiling.
- **Pros:** fewer timeouts on large diffs.
- **Cons:** does not fix the silent pass; longer commits.
- **Effort:** 30 minutes.
- **Risk:** low.

## Recommended Action

1. Owner decides between the options (1 and 3 combine well).
2. Confirm whether `.github/workflows/kimi-review.yml` already reviews the full
   PR diff. If it does, the local skip is less serious and the fix is mostly
   about making the skip visible.
3. Implement, and add a case to the hook's test (`.claude/hooks/test-kimi-review.sh`
   or the script's own test) that simulates status 124.

## Technical Details

- `scripts/kimi-precommit.sh`: timeout at line 42, exit handling at lines 63-78.
- `.pre-commit-config.yaml` line 324: the `kimi-review` hook, `verbose: true`.
- `.claude/hooks/kimi-review.sh`: the Claude Code commit hook, which may share
  the behaviour. Check it.

## Acceptance Criteria

- [x] Owner decision recorded in this file with its date.
      Evidence: 2026-12-15, owner: "Option 1 plus Option 3. Keep failing open, but
      make a skipped review leave a durable, visible record, and scale the timeout
      with the size of the staged diff, with a ceiling. Do not fail closed."
- [x] A simulated timeout no longer produces output that reads as a pass with
      no other trace.
      Evidence: both gates now share `scripts/kimi-gate-lib.sh`. On exit 124 or any
      other non-zero status (except 2, which still blocks) they print a block headed
      `KIMI-REVIEW SKIPPED: THIS COMMIT WAS NOT REVIEWED` and append one line to
      `<git-common-dir>/kimi-review-skips.log` (time, gate, reason, exit, timeout,
      diff bytes, branch, `git write-tree` hash, file count). The Claude Code hook also
      sends the block to the user as `systemMessage`, and no longer labels a tool error
      "kimi-review findings". The pre-commit line still reads `Passed`
      (pre-commit has no other status for exit 0), but the block is printed under it
      (`verbose: true`) and the log keeps it.
- [x] A test covers the timeout path.
      Evidence: new `scripts/test-kimi-precommit.sh`, 33 passed (stub exit 124, stub
      exit 3, a real 1 s timeout on a 5 s stub, an unwritable log, a clean run, a
      CRITICAL, `SKIP_KIMI_REVIEW=1`, and the timeout formula from 0 B to 10 MB).
      `.claude/hooks/test-kimi-review.sh`: 38 passed, 18 of them new. Mutation checks:
      putting the old silent `exit 0` back fails 10 gate tests, and dropping the hook's
      own timeout fails its 2 real-timeout tests; both files restored and compared
      byte for byte. Both run in harness-ci. `scripts/todos/test_state_flow.py`:
      all checks passed, with a new 735 check that the hook's own timeout stays at
      least 15 s under its settings cap.
- [x] PRs #1466 and #1472 are confirmed reviewed by another route, or the gap is
      recorded here with the date.
      Evidence (checked 2026-12-15): both were reviewed by hand before merge. The
      session that landed batch 3a ran
      `kimi-review --base main --profile plant_id --tiers CRITICAL,WARNING`
      in each PR's worktree at 14:03 UTC on 2026-12-15, at the owner's request:
      #1466 (`--rules flutter`) "No findings in requested tiers: CRITICAL, WARNING",
      exit 0, 51,981 tokens in; #1472 (`--rules wagtail`) the same, exit 0, 23,464 in.
      #1466 merged 14:05, #1472 14:33. Two caveats: #1472 was rebased and force-pushed
      after that review (14:10) and not reviewed again; and #1472 changes
      `admin/forum_permissions.py` and three permissions templates, which the owner's
      rule keeps away from the cheap-worker model. The CI `kimi-review` check on both
      PRs is NOT a review: it passed in 12 s and 14 s with the annotation
      "OPENROUTER_API_KEY secret is not set — kimi-review gate skipped."

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session after the batch 3a commits.

### 2026-12-15 - Completed

- Owner decision (2026-12-15): Option 1 plus Option 3; keep failing open; do not
  fail closed.
- `.github/workflows/kimi-review.yml` does NOT review the PR diff today. It is
  written to (`base.sha...HEAD`, agentic verify), but the repository has no
  `OPENROUTER_API_KEY` secret (only `ANTHROPIC_API_KEY` and `RAILWAY_TOKEN`), so
  every run skips at its guard and the check shows a green pass, a third silent
  pass. It also skips any PR that touches security-sensitive paths, as #1472 does.
  Not changed here: adding the key (cost, and the cheap-worker rule) or making the
  skip show as skipped instead of passed is the owner's call.
- `.claude/hooks/kimi-review.sh` had the same gap. It had no timeout of its own, so
  at the 300 s cap in `.claude/settings.json` Claude Code killed it before it printed
  anything, and the commit went ahead. It now stops the review itself at 270 s,
  leaving 30 s to log and report the skip. A tool error is reported as NOT REVIEWED
  instead of being passed on as "findings".
- Timeout scaling (pre-commit gate only): 300 s up to 16 KiB of staged diff, then
  +30 s per 16 KiB, capped at 450 s. Why 450: the engine (`scripts/kimi-review`,
  not edited, it is drift-checked) makes at most 3 draft attempts of 90 s and starts
  none after its 330 s budget, so no review can use more than ~420 s; 450 s also
  leaves 150 s of a 600 s Bash call for the other hooks. The Claude hook cannot scale
  past its 300 s settings cap without editing `.claude/settings.json`, so it stays
  fixed at 270 s.
- Size may not be the cause. #1466's 52k-token diff was reviewed by hand in under
  25 s on an idle machine, against two 300 s timeouts while the Mac was at load ~15.
  The scaling helps only when the engine's setup is slow; a provider hang still
  times out, now visibly.
- `completing-todos/SKILL.md` updated: the gate may take up to 450 s; the
  `timed out; skipping gate` phrase it keys on is kept inside the new block.
- Found in passing and fixed: when `mktemp -d` failed (as it does in the Bash
  sandbox), `test-kimi-review.sh` ran `rm -rf "$(dirname "")"`, i.e. `rm -rf /`;
  macOS refused it. The shim and stub helpers now stop on a failed `mktemp`.
- Not changed, reported to the owner: the two local gates send the whole staged
  diff to the cheap-worker model, including permissions and auth code; only the CI
  workflow filters sensitive paths.
- kimi-review on this commit (2 WARNINGs, no CRITICAL). Fixed: with neither
  `timeout` nor `gtimeout` (stock macOS has neither) the hook ran with no limit
  of its own, so the old silent kill came back. `kimi_gate_timeout_cmd` now
  falls back to a perl `alarm` wrapper that, like coreutils, runs the command in
  its own process group, signals the group and returns 124; three tests force
  that path (`KIMI_GATE_FORCE_PERL_TIMEOUT=1`), and returning 0 from it fails
  one. Declined: "a missing `jq` makes the hook silent". The hook already exits
  at its first line when `jq` is absent, as its header documents; without `jq`
  it cannot read the hook event to know a commit is happening at all.
