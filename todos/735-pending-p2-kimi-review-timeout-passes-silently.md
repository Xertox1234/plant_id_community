---
status: pending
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

- [ ] Owner decision recorded in this file with its date.
- [ ] A simulated timeout no longer produces output that reads as a pass with
      no other trace.
- [ ] A test covers the timeout path.
- [ ] PRs #1466 and #1472 are confirmed reviewed by another route, or the gap is
      recorded here with the date.

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session after the batch 3a commits.
