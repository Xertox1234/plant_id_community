---
status: pending
priority: p3
issue_id: "734"
tags: [harness, pre-commit, mobile, flutter]
dependencies: []
---

# flutter-test-staged can fail when its flutter runs overlap

## Problem

The `flutter-test-staged` pre-commit hook failed a commit whose tests pass when
run directly. The hook has no `require_serial`, so pre-commit may split the
staged test files into batches and start several `flutter test` processes at
once in the same package.

## Findings

Source: a Claude session committing forum-lows batch 3a on 2026-12-14.

- Committing `fix/lows3-m-compose` (11 staged test files) failed in
  `flutter-test-staged` with `Failed to code sign binary: exit code: 1 ...
  plant_community_mobile/build/native_assets/macos/objective_c.dylib: No such
  file or directory`. The same log shows `Waiting for another flutter command
  to release the startup lock...` and the pub "Resolving dependencies" banner
  more than once, so more than one flutter process was running.
- The same files passed minutes earlier as one direct run:
  `flutter test test/features/forum <changed files>`, 1243 passed.
- `.pre-commit-config.yaml` lines 278-282: the `flutter-test-staged` hook has no
  `require_serial`. The `pytest-staged` hook (line 193) sets
  `require_serial: true`, and its comment gives the same reason: parallel
  batches race on a shared resource.
- `fix/lows3-m-dm` committed through the hook without the failure, so it does
  not happen on every commit.
- The other four mobile commits were made with `SKIP=flutter-test-staged`;
  their PRs (#1467 to #1470) say so.
- The cause is a hypothesis, not verified: nobody reproduced the failure with
  two deliberate parallel runs.

## Recommended Action

1. Reproduce: in one worktree, stage enough test files for pre-commit to batch
   them (or start two `flutter test` runs at once) and confirm the native-assets
   error.
2. Add `require_serial: true` to the `flutter-test-staged` hook, with a comment
   like the one on `pytest-staged`.
3. Check whether `vitest-staged` (line 235) has the same exposure and decide
   whether it needs the flag too.
4. Re-run the reproduction and confirm it passes.

## Technical Details

- `.pre-commit-config.yaml`: `flutter-test-staged` at line 278, `pytest-staged`
  at line 193, `vitest-staged` at line 235.
- `scripts/test-staged.sh`, `flutter)` branch: one `flutter test "${files[@]}"`
  per hook invocation, so each pre-commit batch is its own flutter process.

## Acceptance Criteria

- [ ] The failure is reproduced, or the todo records why it could not be.
- [ ] `flutter-test-staged` sets `require_serial: true`.
- [ ] A commit that stages at least 11 Flutter test files passes the hook.
- [ ] `vitest-staged` is either changed the same way or the todo records why not.

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session after the batch 3a commits.
