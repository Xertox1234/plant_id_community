---
status: completed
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

- [x] The failure is reproduced, or the todo records why it could not be.
      Evidence: reproduced 2 of 2 runs before the fix, in a fresh worktree with
      `pre-commit run flutter-test-staged --verbose --files <11 forum test files>`
      (pre-commit 4.6.0, Flutter 3.47.9, 10 CPUs). Run 1, no `build/` yet: exit 1,
      two "Waiting for another flutter command to release the startup lock",
      two batches "All tests passed!" (+61, +38) and the third died with
      `Failed to change install names in LocalFile: '.../build/native_assets/macos/objective_c.dylib'`
      / `install_name_tool: can't open file: ...objective_c.dylib`. Run 2, warm
      `build/`: exit 1, one batch passed (+23), two died the same way.
- [x] `flutter-test-staged` sets `require_serial: true`.
      Evidence: `.pre-commit-config.yaml`, with a comment naming the dylib race and
      this todo, next to the `pytest-staged` precedent.
- [x] A commit that stages at least 11 Flutter test files passes the hook.
      Evidence: after the fix the same 11-file `pre-commit run` passed 3 of 3, one
      flutter process each time ("+122: All tests passed!", the sum of the three
      batches above, no startup-lock waits): twice with a warm `build/` and once
      with `build/` moved aside (cold). Then a real `git commit` on a throwaway
      local branch that appended one comment line to 11 forum test files passed
      every hook, `Run staged Flutter tests (flutter test)....Passed`; the branch
      was deleted, never pushed.
- [x] `vitest-staged` is either changed the same way or the todo records why not.
      Evidence: not changed. Vitest writes no shared build artifact into `web/`,
      and parallel batches passed 5 of 5: 15 files (4 processes) 3 runs, 40 files
      (10 processes) 2 runs, every `Test Files` summary "passed". Keeping it
      parallel keeps big web commits fast.

## Work Log

### 2026-12-14 - Filed

- Filed from a Claude Project session after the batch 3a commits.

### 2026-12-15 - Completed

- Cause confirmed, no longer a hypothesis: pre-commit's `xargs.partition` caps a
  batch at `max(4, ceil(files / CPUs))` files and runs the batches at once, so a
  commit staging 5 or more Flutter test files starts several `flutter test`
  processes in one package. Each builds the macOS native assets into the same
  `build/native_assets/macos/`, and one process's `install_name_tool` (or
  codesign, the variant in the original report) finds `objective_c.dylib` replaced
  under it. A commit with 4 or fewer staged test files runs one process, which is
  why some commits got through.
- Changed `.pre-commit-config.yaml` only: `require_serial: true` on
  `flutter-test-staged`. `scripts/test-staged.sh` already runs one
  `flutter test` per invocation, so no script change was needed.
- Seen in passing, not acted on: `flutter pub get` with the local Flutter 3.47.9
  rewrote `pubspec.lock`'s `test_api` from 0.7.14 to 0.7.12. The change was
  restored, not committed.
