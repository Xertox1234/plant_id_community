---
status: completed
priority: p2
issue_id: "738"
tags: [harness, code-review, ci, kimi]
dependencies: []
---

# Drop Kimi from code review

## Problem

Code review runs through Kimi (`kimi-review`) at three points: a Claude Code
hook before each `git commit`, a pre-commit hook, and a CI workflow on every
PR. The CI workflow has never run a review, because the repository has no
`OPENROUTER_API_KEY` secret, yet it shows green and leaves a warning
annotation on every PR. The owner decided to stop using Kimi for code review
and use Claude instead (owner decision, 2026-12-18): "Create a todo to drop
Kimi from doing code reviews. Claude will locally built code reviewer for
diffs and built in code review for PRs".

## Findings

Found 2026-12-18 while investigating the `kimi-review` warning on PR #1494
(`git grep -i kimi-review origin/main`; historical plans, specs, audits and
archived todos left out).

- **CI:** `.github/workflows/kimi-review.yml` self-skips with
  `::warning::OPENROUTER_API_KEY secret is not set — kimi-review gate skipped.`
  (around line 53). It is not a required status check (workflow header).
- **Pre-commit:** `.pre-commit-config.yaml` hook `id: kimi-review` (around
  line 331) runs `bash scripts/kimi-precommit.sh` on every commit.
- **Claude Code commit hook:** `.claude/settings.json` (around line 43) runs
  `.claude/hooks/kimi-review.sh` before a `git commit` Bash call (300 s timeout).
- **Engine and support scripts:** `scripts/kimi-review` (vendored engine),
  `scripts/kimi-gate-lib.sh`, `scripts/kimi-precommit.sh`,
  `scripts/kimi-profiles.json`, `scripts/check-kimi-engine.sh`,
  `scripts/sync-kimi-engine.sh`.
- **Tests:** `.claude/hooks/test-kimi-review.sh` and
  `scripts/test-kimi-precommit.sh`, both run by
  `.github/workflows/harness-ci.yml` (lines 20–21, 62–64, 115–116) and listed in
  `docs/HARNESS_TESTS.md` (lines 14, 29).
- **Trigger:** `docs/rules/triggers.json` entry `kimi-review-engine-drift-locked`
  (around line 112) guards the vendored engine.
- **Docs, skills and agents that tell agents to run or account for it:**
  `CLAUDE.md` (10 mentions: Working Conventions, Harness Automation → Hooks,
  Cheap-Worker Delegation → kimi-review), `.claude/skills/audit/SKILL.md` (9),
  `.claude/skills/codify/SKILL.md` (8, "Step 2 — Run kimi-review on the branch
  diff"), `.claude/skills/completing-todos/SKILL.md` (4),
  `.claude/agents/todo-worker.md` (2, including `SKIP=kimi-review`),
  `.claude/agents/django-drf-reviewer.md` (1).
- **Passing references only:** comments in `.claude/hooks/inject-patterns.sh`,
  `check-test-env.sh` and `guard-main-branch-edit.sh`, and a few backend test
  comments that cite past kimi findings. Reword them or leave them as history.
- Kimi also powers `ask-kimi`, `kimi-write` and `kimi-challenge`. Those are not
  code review and are out of scope here.

## Recommended Action

1. **Local diffs:** make a Claude reviewer the review for local changes. In the
   owner's words, a "locally built code reviewer for diffs": the repo's own
   `code-review-orchestrator` agent (checklist) together with bundled
   `/code-review` (correctness), which CLAUDE.md already pairs. Settle whether
   anything still runs automatically at commit time (see Notes), then wire that,
   or nothing, in place of the kimi hook.
2. **PRs:** turn on Claude's built-in code review for PRs on this repository.
   *Superseded 2026-12-18:* the owner named the bundled `/code-review` at a
   level, run on demand (see Owner decision), not a GitHub-side review.
3. Remove the Kimi review surfaces: the CI workflow, the pre-commit hook, the
   Claude Code commit hook entry in `.claude/settings.json`, the engine and
   support scripts, their tests and harness-ci entries, and the
   `kimi-review-engine-drift-locked` trigger.
4. Update `CLAUDE.md`, `docs/HARNESS_TESTS.md`, the `audit`, `codify` and
   `completing-todos` skills and the two agents so none of them tells an agent
   to run, skip or account for `kimi-review`.
5. Run the hook self-tests and harness CI locally, then open the PR.

## Technical Details

- `.claude/` changes reach only new worktrees (CLAUDE.md, Harness Automation),
  so check the result from a fresh worktree.
- Edits to `.claude/settings.json` and `.claude/hooks/` may hit the harness
  self-modification block; the owner approves those edits.
- With the kimi hook gone, a commit runs only the remaining pre-commit hooks
  (secrets, lint, type check, staged tests).
- The todo engine records `kimi: skipped` or passed per group
  (`completing-todos`, around line 216). That field goes away or becomes the
  Claude reviewer's result.

## Acceptance Criteria

- [x] `git grep -i -e kimi-review -e kimi_review` returns nothing outside
      `docs/` history (plans, specs, audits, reviews), `docs/LEARNINGS.md` and
      `todos/archive/`, except comments kept on purpose as history and named in
      the Work Log.
- [x] `.github/workflows/kimi-review.yml` is gone, and a new PR shows no
      `kimi-review` check and no OPENROUTER warning annotation.
- [x] `.pre-commit-config.yaml` has no `kimi-review` hook and
      `.claude/settings.json` has no `kimi-review.sh` command; a commit runs
      without either.
- [x] Harness CI passes with the kimi tests removed.
- [x] CLAUDE.md names the Claude reviewer for local diffs and the built-in
      review for PRs, and the `audit`, `codify` and `completing-todos` skills
      describe that path.
- [x] Built-in Claude code review has run on a PR in this repository. Record
      the date and the PR here before archiving. (2026-12-18: bundled
      `/code-review medium` on PR #1497, the policy's level for a P2.)
- [x] `ask-kimi`, `kimi-write` and `kimi-challenge` are unchanged.

## Owner decision

2026-12-18: "For diffs we use the subagent review setup. For PRs we use the
built in code-review low for low and medium and code-review medium for high
and critical." Then: "on-demand review is enough", so nothing replaces the
commit-time gate. Recorded in CLAUDE.md as P4/P3 → `/code-review low` and
P2/P1 → `/code-review medium`; reading the levels as todo priorities is the
implementer's interpretation, flagged on PR #1497.

## Work Log

### 2026-12-18 - Filed

- Filed after the `kimi-review` warning on PR #1494 turned out to be the inert
  CI workflow (no `OPENROUTER_API_KEY` secret). The owner chose to drop Kimi
  from code review rather than add the secret.

### 2026-12-18 - Implemented (PR #1497)

- Removed the CI workflow, pre-commit hook, Claude Code commit hook, engine,
  support scripts, tests, harness-ci entries and the
  `kimi-review-engine-drift-locked` trigger. Removed the todo engine's kimi
  bookkeeping (`state.py` `kimi_recovery` / `kimi-skipped`) and its checks;
  added a check that no PreToolUse hook runs a kimi review.
- CLAUDE.md, completing-todos, audit, codify, todo-worker and the hook
  comments updated. audit and codify review a diff with
  `code-review-orchestrator`, dispatching the reviewers it lists.
- All 31 harness-ci local commands pass.
- Diff reviewed with the orchestrator setup: no critical/high; both mediums
  (the orchestrator as a subagent returns only routing and reads only the
  working diff) fixed in a043eac6; lows fixed or a false alarm.
- Kept on purpose as history (they credit past findings, not instructions):
  `backend/apps/forum_host/tests/test_signals.py`,
  `backend/docs/patterns/architecture/services.md`,
  `backend/packages/wagtail_forum/wagtail_forum/models/reports.py`, the
  wagtail_forum tests `test_embeds_api.py`, `test_polls_api.py`,
  `test_reports.py`, `test_admin.py`, and `docs/rules/database.md`,
  `docs/rules/forum.md`.
- Cost note superseded: `/code-review` runs in the session, not as a billed
  GitHub check.
- PR review, `/code-review medium` on #1497 (2026-12-18): 2 important, 4 nits,
  all fixed in one pass. Important: the commit `timeout: 600000` instruction
  had gone with the kimi text (restored in completing-todos Stage D step 6 and
  DIRTY step 6, since pre-commit runs the staged test suites); an audit fix to
  a script, workflow or doc routes to no reviewer (audit step 5 now falls back
  to `/code-review`). Nits: security-class audit fixes also get
  `/security-review`; CLAUDE.md's "both passes" line matched to the policy;
  the orchestrator routes a file list it is given instead of only `git diff
  HEAD`; `django-drf-reviewer.md:56` reworded.
- #1497 shows no `kimi-review` check; harness CI ("Hook self-tests and Python
  inject tests") passes there.

## Notes

- **Open question: the commit-time gate.** The kimi hook reviews every commit
  automatically. CLAUDE.md's "Which review tool when" treats the orchestrator
  and `/code-review` as on-demand, so removing the hook leaves no automatic
  review between commit and PR unless one is added. Settle this with the owner
  before removing the hook: an on-demand step in the skills (likely enough once
  PRs get a built-in review), or a hook that runs a Claude reviewer.
- **Cost.** Built-in PR review may consume credits. The old Claude
  security-review CI check was removed after a credit block (PR #515), so
  confirm how this one is billed before relying on it as the PR review.
- **Public repo.** Once configured, the CI workflow would have sent every PR
  diff to OpenRouter. Removing it closes that path.
- Priority p2: the green check that reviews nothing misleads on every PR, and
  the commit hook adds up to 300 s per commit for a review the owner is
  replacing.
