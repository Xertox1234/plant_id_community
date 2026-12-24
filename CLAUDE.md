# Plant ID Community

Multi-platform plant identification app. Backend (Django + Wagtail) at port 8000, React web at port 5174, Flutter mobile as primary platform.

## Quick Reference

- **Port 8000** — Django backend + Wagtail CMS (admin at `/cms/`, NOT `/admin/`)
- **Port 5174** — React web frontend (Vite)
- **Port 6379** — Redis (required — `brew services start redis`)
- **Active backend**: `/backend/` — `/existing_implementation/` is archived, do not edit it

## Project Structure

| Directory | Role |
|-----------|------|
| `backend/apps/plant_identification/` | Dual-provider plant ID API (Plant.id v3 + PlantNet) |
| `backend/apps/blog/` | Wagtail CMS blog with AI content generation |
| `backend/packages/wagtail_forum/` | Community forum — reusable Wagtail-native package (host app: `apps/forum_host/`) |
| `backend/apps/garden_calendar/` | Garden beds, plants, care tasks, harvests |
| `backend/apps/users/` | JWT auth + Firebase token exchange |
| `web/` | React 19 + TypeScript frontend (blog, forum, auth) |
| `plant_community_mobile/` | Flutter app (primary — plant ID, offline, garden tracking) |
| `docs/archive/` | Historical docs — read-only reference |
| `existing_implementation/` | Archived reference — do not edit |

See platform-specific `CLAUDE.md` files in `backend/`, `web/`, and `plant_community_mobile/` for commands and conventions.

## Code Intelligence (LSP)

pyright-lsp (Python) and typescript-language-server (TypeScript/JS) are active.
Use them for symbol-level intelligence instead of grep wherever possible.

**Three rules:**

1. **Reach for LSP before grep for symbol lookups.** `documentSymbol` to enumerate
   a file's API, `findReferences` to find call sites, `hover` for resolved types.
   Use grep for text patterns, strings, comments, and dynamic names.

2. **Compose, don't choose.** Standard pattern: `documentSymbol` → get position →
   targeted LSP call. LSP needs a position; grep finds it cheaply.

3. **Graceful fallback.** If LSP returns an error or empty/inconclusive result,
   fall back to grep. Don't stall on LSP availability.

See the `lsp-intelligence` skill for the full operation catalogue.

## Critical Gotchas

Non-obvious bugs and rules that have already caused real failures:

**1. ViewSet `get_permissions()` must call `super()` for `@action` endpoints**
→ Enforced write-time by `docs/rules/triggers.json`; full detail in `backend/docs/patterns/architecture/viewsets.md`.

**2. React Router: import from `react-router-dom`, not `react-router`**
`import { useNavigate } from 'react-router'` causes a silent runtime failure (`Cannot read properties of undefined`). Always use `react-router-dom`. Hit 15+ files during TypeScript migration.

**3. Raw SQL in migrations: never use f-strings for table/column names**
→ Enforced write-time by `docs/rules/triggers.json`; full detail in `backend/docs/patterns/security/input-validation.md`.

**4. `django-ratelimit` raises `PermissionDenied` (returns 403, not 429)**
`Ratelimited` inherits from `PermissionDenied`, so DRF returns 403 by default. A custom exception handler that checks `isinstance(exc, Ratelimited)` before DRF processing is required for RFC-compliant 429. See `backend/docs/patterns/architecture/rate-limiting.md`.

**5. Debounce timers in React: `useRef`, not `useState`**
`useState` for a timer ID triggers a re-render on every update, recreates the callback, and leaks the timer on unmount. Use `useRef` — it holds the ID without causing re-renders.

**6. Test DB stale after migration changes**
If the test DB predates a migration change, Django raises `FieldError`. Fix: pass `--noinput` to force a fresh rebuild: `python manage.py test apps.foo --noinput`.

**7. LSP requires file position, not symbol name**
You cannot call `findReferences("get_permissions")` — you need the file path and
the exact line/character where the symbol is defined. Always get position from
`documentSymbol` first, or from a prior `Read` (the line number column is `line`;
count characters from the start of the line for `character`, or pass `documentSymbol`
results through directly).

**8. Every public sign-up path that creates a `User` must require `accepted_terms`** — a new user without it gets 428 `consent_required` (see `apps/users/consent.py`). **Every path that issues tokens to an existing account must call `confirm_current_policy`**: an account not on `LEGAL_POLICY_VERSION` gets 428 `policy_update_required` until the request carries `accepted_terms: true` (todo 701). Session sign-ins (API session auth, `/cms/`, `/admin/`, allauth pages) refuse such an account instead (`backend/docs/patterns/security/authentication.md`). The two codes must stay different: app builds 20/21 delete the Firebase login when the sheet they show for `consent_required` is cancelled. allauth social sign-up is closed for this reason (`CustomSocialAccountAdapter.is_open_for_signup`).

## Working Conventions

Short discipline rules the harness doesn't already enforce mechanically.

**Review loop budget.** Interactive review→fix→review cycles (bundled
`/code-review`, the orchestrators) get two rounds, not open-ended: round 1 is a
full review with fixes for BLOCKING findings only; round 2 verifies those
specific fixes. Anything non-blocking that surfaces in either round is recorded
in the todo's Work Log, fixed by hand with a test or declined with a reason,
instead of a third round. File a follow-up todo only for a P0–P2 finding: filing
every PR's lows as new P4s made sweeps create almost as many todos as they
closed (owner decision 2026-10-12; `docs/LEARNINGS.md` 2026-10-13). Review Doc Tracking (below)
is a different, narrower convention for `docs/reviews/*.md` findings
specifically, not for interactive review rounds. The todo engine has one
owner-only exception: a round 3 the owner approves for a PR that round 2
blocked (`state.py hand-round`, todo 542). There is never a round 4.

**Merge gate and CodeQL.** CodeQL is part of the merge gate on `main`, through
the `code_scanning` rule of branch ruleset 9138781 at the **critical** security
threshold (owner decision 2026-11-20, todo 718): it is configured to block a PR
that adds a critical CodeQL alert, auto-merge included (todo 723 proves it with
real PRs). A new high or lower alert does not block, so read the CodeQL check of
an armed PR that reports new alerts.
CodeQL is not a required status check: requiring its `Analyze` contexts
deadlocked every Dependabot PR (`docs/LEARNINGS.md` 2026-09-05).

**No destructive commands.** Never run `rm -rf`, `git reset --hard`,
`git clean -fd`, or a force-push without asking first and stating exactly what
will be lost. Prefer `git revert`, moving files aside, or (per the shared-stash
caveat in this environment) `git stash push -u -m "<tag>"` over a bare stash.

**Long-running local processes.** Start dev servers detached —
`nohup <cmd> > /tmp/<name>.log 2>&1 & disown` — so Django (:8000), Vite
(:5174), or anything else doesn't die with the shell or a tool timeout.
Verification scripts should use absolute paths rather than relying on a `cd`
persisting across Bash calls.

**Account deletion.** Never `user.delete()` directly — call `request_account_deletion` (`apps/users/deletion.py`).
One exemption: `expire_unverified_accounts` deletes never-verified, data-less password accounts directly.

**Evidence before claims.** Before stating a fix is applied repo-wide, grep
for all occurrences and report the count found vs. the count actually changed.
Label an inferred-but-unreproduced root cause explicitly as "hypothesis, not
verified." See the `verification-before-completion` skill for the full
discipline.

## Pattern Library

The pattern library is the primary reference for implementation decisions. Read the relevant pattern doc before writing new code in that area.

### Backend (`backend/docs/patterns/`)

| File | Covers |
|------|--------|
| [`README.md`](backend/docs/patterns/README.md) | Index — start here |
| `security/authentication.md` | JWT tokens, account lockout, OAuth |
| `security/csrf-protection.md` | Django + React CSRF integration |
| `security/file-upload.md` | 4-layer validation (extension, MIME, size, PIL) |
| `security/input-validation.md` | SQL wildcard escaping, XSS prevention |
| `security/secret-management.md` | API keys, SECRET_KEY validation, rotation |
| `architecture/caching.md` | Redis strategies, cache invalidation |
| `architecture/rate-limiting.md` | django-ratelimit, 429 vs 403, Retry-After |
| `architecture/services.md` | Service layer, circuit breakers, distributed locks |
| `architecture/viewsets.md` | DRF ViewSet patterns, get_permissions() |
| `performance/query-optimization.md` | N+1 elimination, GIN indexes, strict test assertions |
| `domain/plant-identification.md` | Plant.id v3 + PlantNet integration |
| `domain/diagnosis.md` | UUID lookups in DRF |
| `domain/forum.md` | Trust levels, spam detection, moderation |
| `domain/blog.md` | Wagtail AI integration, caching |
| `domain/wagtail.md` | Wagtail page models, StreamField, signals |
| `domain/celery.md` | Celery tasks, retry config |

### Web (`web/docs/patterns/`)

| File | Covers |
|------|--------|
| `react-typescript.md` | Component patterns, type safety |
| `tailwind.md` | Tailwind CSS 4 conventions |
| `testing.md` | Vitest + Playwright patterns |

### Mobile (`plant_community_mobile/docs/patterns/`)

| File | Covers |
|------|--------|
| `flutter-patterns.md` | Material 3, dark mode, null safety |
| `firebase-auth.md` | Firebase → Django JWT exchange, GDPR email redaction |
| `riverpod.md` | Riverpod 3.x state management |
| `flutter-ui-design.md` | Canopy on mobile: device audit, layout/motion/a11y rules, the FAB decision |

### Firebase (`firebase/docs/patterns/`)

| File | Covers |
|------|--------|
| `cloud-functions.md` | Functions architecture, idempotency, cold starts |
| `firestore-rules.md` | Security rules |
| `iam.md` | IAM configuration |

### Incidents (`docs/LEARNINGS.md`)

Append-only log of bugs, incidents, and hard-won patterns. Read before starting a new feature area.

## Review Doc Tracking

When a finding from a review doc is converted to an individual todo file, link them so completion is visible.

### Convention

**1. Add `source_review` fields to the todo frontmatter:**

```yaml
source_review: "docs/reviews/2026-05-07-1641-full-review.md"
source_finding: "42"
```

**2. Add/update a `## Finding Status` section in the review doc** (create if absent, append if present):

```markdown
## Finding Status
- [ ] #42 short-description → todo 064
- [ ] #43 another-description → todo 065
```

One line per converted finding, in finding-number order.

**3. The `completing-todos` skill handles the rest automatically** on archive:

- Checks off `- [ ] #42` → `- [x] #42 (completed YYYY-MM-DD)`
- When **all** `## Finding Status` lines are `- [x]`, renames the review doc to `…-COMPLETED.md` via `git mv`

**4. A finding that MOVED is re-pointed, never checked off.** `- [x]` means
shipped. When a finding is promoted or split into a different todo, keep it
`- [ ]` and rewrite the target instead:

```markdown
- [ ] #M2 bookmarks → todo 283 (re-pointed 2026-07-26; promoted out of 263 with M8)
```

Checking off a merely-relocated finding falsifies the tracking doc, and nobody
re-audits a checked box. Consequence: open `- [ ]` lines remain, so the
`…-COMPLETED.md` rename above must **not** fire — skip it deliberately. This
matters most when closing a *parking epic* (a todo whose AC is "promote or
re-defer each finding"): re-deferring keeps it open forever, so promote-all is
the only terminal state. See `docs/LEARNINGS.md` 2026-07-26 (todo 263).

### Why

Previously, findings were converted to todos and completed without any trace in the source review doc, making it impossible to tell at a glance which findings were still open. This broke down in the May 6 review — 7 items looked open but were already done as todos 057–063.

## Code Review Agents

### Which review tool when

**Review policy** (owner decision 2026-12-18, todo 738): "For diffs we use the
subagent review setup. For PRs we use the built in code-review low for low and
medium and code-review medium for high and critical." So:

- **A diff** gets the `code-review-orchestrator` (the subagent reviewers below).
- **A PR** gets bundled `/code-review low` when its todo is P4 (Low) or P3
  (Medium), and `/code-review medium` when it is P2 (High), P1 (Critical) or
  P0 (Emergency; owner decision 2026-12-18, the P1 level).
- **Review is on demand.** Nothing reviews a commit automatically; Kimi no
  longer reviews code at all.

| Tool | Use for | Doesn't do |
|------|---------|------------|
| Bundled `/code-review` | Correctness bugs + cleanup on the working diff — the deep pass (multi-angle finders + adversarial verify; scales with effort) | Checklist compliance: coverage prescriptions, OpenAPI completeness, project conventions |
| Bundled `/security-review` | Security-focused pass over pending branch changes | Project-specific rules (upload constants, CORS ports) |
| `code-review-orchestrator` | Project-checklist review of a diff: routes changed files to the domain reviewers below, dedups, repairs, captures triggers | Deep correctness hunting — the todo-244 trial showed 0/9 real bugs found vs bundled |
| `full-review-orchestrator` | Whole-repository sweep in waves with a persistent report under `docs/reviews/` | Incremental diffs (use the orchestrator above) |
| `/audit [scope]` | Structured 8-phase audit with manifest tracking and doc-research validation | Quick reviews |

The two passes are complementary (trial evidence, todo 244): the orchestrator covers checklist compliance on a diff, and the PR's bundled `/code-review` covers correctness bugs.

Trigger a checklist review: ask Claude to invoke `.claude/agents/code-review-orchestrator.md`. It reads `git diff`, dispatches only the agents relevant to changed files in parallel, deduplicates findings, and returns results by severity.

| Agent | Covers |
|-------|--------|
| `django-drf-reviewer.md` | Django, DRF viewsets, permissions, migrations |
| `wagtail-reviewer.md` | Wagtail page models, StreamField, API v2 |
| `react-typescript-reviewer.md` | React 19, TypeScript, Tailwind, Vitest, Playwright |
| `flutter-dart-reviewer.md` | Flutter, Riverpod, go_router, Material 3 |
| `flutter-firebase-reviewer.md` | Firebase Auth, JWT exchange, secure storage, GDPR |
| `cross-cutting-reviewer.md` | Consolidated checklist auditor: tests, performance, API design, security. Reads `docs/rules/*.md` at runtime + residue checks. Replaced the retired test-quality/performance/api-design/security reviewers (todo 244) |
| `celery-async-reviewer.md` | Celery tasks, retry config, beat schedules |
| `firebase-cloudfunction-reviewer.md` | Cloud Functions architecture, idempotency, cold starts |
| `pattern-codifier.md` | Extracts new patterns after each review |

Non-review agents (invoke directly for implementation tasks):

- `wagtail-cms-orchestrator.md` — CMS content, API integration, data flow tracing
- `frontend-developer.md` — React UI/UX implementation
- `flutter-ui-designer.md` — Flutter UI/UX: Canopy screens, text fit, motion, accessibility (UI layer only)
- `docs-researcher.md` — validates findings against current library docs via
  Context7 (committed `.mcp.json`; see Harness Automation → Documentation backend),
  used by `/audit` Phase 2.5

## Harness Automation

The `.claude/` harness automates rule injection, guard hooks, and
knowledge capture. It is committed to the repo — `.claude/` changes on `main`
reach only **new** worktrees; existing worktrees keep their setup until rebased.

### Hooks (`.claude/settings.json` → `.claude/hooks/`)

- **`inject-patterns.sh`** — before every Edit/Write, injects the discipline
  preamble plus the matching `docs/rules/<domain>.md` checklists. Matched
  recurring-mistake triggers are logged to `~/.claude/inject-fires.log` (override
  with `INJECT_FIRES_LOG`). Run `python3 scripts/inject/report_fires.py` to see
  per-trigger fire counts.

  **What "injected" actually guarantees** (todo 369). The hook output is capped
  at ~8.8 KB, and the rule files total ~190 KB, so a large file cannot arrive
  whole. The budget is counted in **bytes**, and each elision marker is charged
  against its own file's share, so the assembled payload never exceeds it. `scripts/inject/budget_rules.py` splits the remaining budget across the
  routed domains and takes each over-budget file's **opening and its ending**,
  cutting on rule boundaries and naming the elided middle. So:

  - every routed domain contributes something — a three-domain path no longer
    gets the first domain and zero bytes of the other two;
  - the **end of the file** always arrives. These files are append-only, so the
    rule written because the mistake just happened used to be the first cut.
    When a share is too small to carry both ends, the excerpt keeps the
    **tail**, never the head — a head-only excerpt is the very bias this
    replaced. What this does *not* guarantee is that the newest rule arrives
    **whole**: when the share cannot hold the last bullet, the tail opens
    part-way through it and you get the rule's closing lines without the line
    that states what it is. Measured against the real routes: headless for
    4 of 12 files at a 5-domain share (751 B) and 1 of 12 at 4 domains
    (945 B) — but 8 of 12 at 554 B, the share a `.py` edit gets once a
    trigger message is also charged. **If an injected fragment opens
    mid-sentence, open the file** — that is the signal, and it is expected;
  - a rule in the **middle** of a large file may not. If a rule must bind at the
    exact line, give it a `docs/rules/triggers.json` entry — the trigger tier is
    content-matched and is not subject to this budget.
- **`guard-worktree-isolation.sh`** — blocks a worktree session from editing
  files in the main checkout.
- **`guard-todo-worker-edit.sh`** — for a `todo-worker` subagent only, blocks an
  Edit/Write whose path is in the main checkout rather than a
  `.claude/worktrees/<name>/` worktree (its cwd is the main checkout since todo
  528, where the isolation guard above does not act).
- **`guard-main-branch-edit.sh`** — blocks Edit/Write/MultiEdit while checked
  out on `main`, forcing a feature branch first (see Working Conventions
  above and the `using-git-worktrees` skill). Bypass with
  `SKIP_MAIN_BRANCH_GUARD=1`.
- Each hook has a `test-*.sh` next to it — run them after editing a hook.

### `docs/rules/` — binding rules

Short, auto-injected "always/never" checklists, one file per domain (`security`,
`database`, `api`, `caching`, `celery`, `wagtail`, `testing`, `react`,
`typescript`, `flutter`, `firebase`). Long-form detail stays in the
`*/docs/patterns/` libraries.

### Skills

- **`/codify`** — at the end of a session, extracts patterns/learnings/review
  rules from the branch diff and routes them to `docs/rules/`, the
  `*/docs/patterns/` libraries, `docs/LEARNINGS.md`, or the review agents.
- **`/audit [scope]`** — structured 8-phase audit: specialist-agent discovery,
  doc-research validation, per-fix verification, manifest tracking in
  `docs/audits/`, code review, and codification.

### Documentation backend — Context7 (`.mcp.json`)

A committed project-root `.mcp.json` registers **Context7**
(`@upstash/context7-mcp`) as the sanctioned, version-accurate documentation source.
It is the #1 backend for the `docs-researcher` agent and `/audit` Phase 2.5 (ahead
of WebFetch/WebSearch), so doc research and audit-finding validation no longer
depend on a per-developer plugin install. Tools: `mcp__context7__resolve-library-id`
and `mcp__context7__query-docs`. Claude Code asks once to trust the server on first
use; no API key needed (set optional `CONTEXT7_API_KEY` for higher rate limits —
never commit it).

## Environment Variables

| Variable | File | Controls |
|----------|------|----------|
| `SECRET_KEY` | `backend/.env` | Django secret (min 50 chars, no `django-insecure`) |
| `DEBUG` | `backend/.env` | `True` = anonymous plant ID allowed; `False` = auth required |
| `DATABASE_URL` | `backend/.env` | PostgreSQL connection string |
| `REDIS_URL` | `backend/.env` | Redis (required for caching + distributed locks) |
| `PLANT_ID_API_KEY` | `backend/.env` | Plant.id API v3 |
| `PLANTNET_API_KEY` | `backend/.env` | PlantNet fallback API |
| `CORS_ALLOWED_ORIGINS` | `backend/.env` | Set to `http://localhost:5174` in dev |
| `GOOGLE_APPLICATION_CREDENTIALS` | `backend/.env` | Path to Firebase service account JSON (ADC — users-app token exchange) |
| `FIREBASE_CREDENTIALS_PATH` | `backend/.env` | Same JSON, read by `apps/core/firebase_config.py` — gates FCM push; unset = push disabled |
| `FIREBASE_CREDENTIALS_B64` | Railway | base64 of the service-account JSON. `bin/start.sh` decodes it to `/tmp/firebase-service-account.json` (0600) at boot and exports `FIREBASE_CREDENTIALS_PATH` for both children, because the Admin SDK takes a **path** and the repo is public so the JSON cannot be committed. An explicitly-set `FIREBASE_CREDENTIALS_PATH` wins (the volume route). Both unset = **FCM push silently disabled on iOS and Android** — every send returns early at `logger.debug` (todo 286) |
| `WAGTAILFORUM_SPAM_BACKEND` | `backend/.env` | Dotted path to the forum spam backend; unset = heuristic. Set to `apps.forum_host.spam.LLMSpamBackend` to enable the LLM screen (needs `OPENAI_API_KEY`) |
| `FORUM_VECTOR_SEARCH_ENABLED` | `backend/.env` | `True` enables the forum semantic "similar topics" endpoint (H15) **and** the premium `?semantic=1` section on `/forum/search/` (M12); default `False` (endpoint 503s, search reports `semantic_status: "unavailable"`, no embedding spend). Needs `OPENAI_API_KEY` + a built index (`manage.py rebuild_indexes SimilarTopics`). The pgvector apps + `CREATE EXTENSION vector` migration are always active. Query embeddings are capped by their own budget (`EMBED_BUDGET_LIMIT`), separate from every completion counter |
| `FORUM_COMPOSE_ASSIST_ENABLED` | `backend/.env` | `True` enables the premium AI composer assist (`POST /forum/compose/assist/`, M14); default `False` (endpoint 503s). The most expensive AI feature per call — interactive and uncacheable — so it is bounded four ways: this flag, `IsPremiumUser`, the per-user `compose_assist` throttle (20/h), and the forum-wide `COMPOSE_BUDGET_LIMIT` |
| `FORUM_RAG_ENABLED` | `backend/.env` | `True` enables the premium RAG plant-care answers (`POST /forum/care/ask/`, M13 / todo 289); default `False` (endpoint 503s `code: disabled`). A **two-flag gate**: also needs `FORUM_VECTOR_SEARCH_ENABLED` + built `SimilarTopics` **and** `BlogChunks` indexes (`manage.py rebuild_indexes SimilarTopics BlogChunks`). Ships dark by design — enable only per todo 330's procedure (corpus, review-queue owner, floor tuning). Bounded by `IsPremiumUser`, the per-user `care_ask` throttle (10/h) and `RAG_BUDGET_LIMIT`; the wrong-answer report endpoint is deliberately not flag-gated |
| `FORUM_EMBEDS_ENABLED` | `backend/.env` | `True` (default) enables the forum `embed` body block (YouTube/Vimeo links unfurl into sandboxed players, todo 344); `False` refuses the block on write and serves legacy embeds as plain links. The provider allowlist is `WAGTAILEMBEDS_FINDERS` in settings (youtube + vimeo only) |
| `FORUM_LINK_PREVIEWS_ENABLED` | `backend/.env` | `True` (default) turns a link posted on its own into a stored **link card** (todo 428): the host fetcher (`apps.forum_host.link_preview.link_preview_snapshot`, SSRF-pinned) snapshots the page's title, description and site once at write time and caches OUR re-encoded WebP of its image under `forum/link-previews/`; reads never fetch. `manage.py prune_link_preview_images` (`--dry-run`) deletes cached images no `Post.body` or post revision refers to, never one younger than 24 h; it runs from the nightly `forum-prune-cron`. `False` is the kill switch: links stay auto-linked paragraphs, stored cards still render and survive edits. Always off under test runs (`_IS_TEST_RUN`); a test that wants cards overrides `WAGTAILFORUM_LINK_PREVIEW_FETCHER` |
| `FORUM_LIVE_UPDATES_ENABLED` | `backend/.env` | `True` enables live forum replies over WebSockets (spec `docs/superpowers/specs/2026-10-18-forum-live-replies-design.md`); default `False`: no `post.*`/`topic.*` event is broadcast and `ws/forum/topics/<id>/` accepts then closes **4503**, which clients treat like their own "Live updates" setting being off. Per-IP connect rate 60/min before auth; open sockets re-check visibility every ~5 min. Turned on only after the slice 5 owner device check. Declared `preserve()` in `.railway/railway.ts`, so its value is set on Railway, not in code |
| `USE_R2` | `backend/.env` | `True` routes media (uploads + Wagtail renditions) through Cloudflare R2 instead of local `MEDIA_ROOT` (todo 305); default `False` = dev/local-disk behavior unchanged. Needs `R2_BUCKET_NAME`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ENDPOINT_URL`, `R2_CUSTOM_DOMAIN` — `validate_environment()` fails fast if any is missing while the flag is on in production. Must be set identically on the `forum-prune-cron` Railway service, which imports the same settings |
| `R2_SCANS_BUCKET_NAME` | `backend/.env` | The **private** R2 bucket for Scan 2.0 photos (no public domain; the app streams them through `scans/{uuid}/photos/{role}/`, never a storage URL). Required while `USE_R2=True` (in `R2_REQUIRED_VARS`, so boot fails fast without it) and must not equal `R2_BUCKET_NAME`, which is public. Must be set on **both** Railway services, `plant_id_community` and `forum-prune-cron` (the cron imports the same settings); declared `preserve()` on both in `.railway/railway.ts`. Unset with `USE_R2=False` = photos on local disk under `SCAN_PHOTO_LOCAL_ROOT` |
| `CLOUDFLARE_ZONE_ID` / `CLOUDFLARE_CACHE_PURGE_TOKEN` | `backend/.env` | Clear a deleted public file from Cloudflare's cache, which otherwise serves it for up to a year. `PublicMediaStorage.delete()` (`apps/core/media_storage.py`) records a `MediaCachePurge` row for every public file deleted through the storage, and the `media-cache-purge` beat task (every minute) purges the addresses and deletes the rows once Cloudflare accepts; the private scan bucket is not involved. The token needs only the zone's **Cache Purge** permission. Read by the Celery worker, so set only on `plant_id_community`, then declared `preserve()` in `.railway/railway.ts`. Either one empty (default) = the addresses wait, with a `[MEDIA]` error at most hourly once one has waited an hour. Always empty under test runs |
| `SCAN_DIAGNOSE_DAILY_FREE` / `SCAN_DIAGNOSE_DAILY_PREMIUM` | `backend/.env` | Scan 2.0 diagnoses per user per **rolling 24 hours** (a scan counts for 24 h after it was created; the client's `utc_offset_minutes` is recorded but never moves the window, scan-2 audit M1): default **1** free, **3** premium (`has_premium_access()`). A scan counts when it ends `done` as a diagnosis; an active job reserves its slot; failed and cancelled scans cost nothing (owner decision 2026-11-06, todo 698: no change); a dismissed or expired scan still counts; Try again on a half-result hands its identification back. Exhausted = `POST scans/` 429 `allowance_exhausted` with that kind's `resets_at` (when the next slot comes back) |
| `SCAN_IDENTIFY_DAILY_FREE` / `SCAN_IDENTIFY_DAILY_PREMIUM` | `backend/.env` | Identify-only scans per user per rolling 24 hours: default **5** free, **20** premium. A `degraded` diagnosis (plant named, health check did not run) is charged here, not as a diagnosis |
| `PLANT_ID_DAILY_QUOTA` / `PLANT_ID_MONTHLY_QUOTA` | `backend/.env` | App-wide Plant.id call caps, default **3**/day and **100**/month (UTC day/month). Each call is **reserved before it is made** (INCRBY, rolled back over the cap) and refunded when it never reached Plant.id (connect timeout, refused, DNS, a cache hit, an open circuit); counters repair their expiry on every change (scan-2 audit M3/M4). A diagnosis needs 2; with no room, diagnose creates answer 503 `plant_id_busy` and the allowance reports `plant_id_available: false` (identify still works via PlantNet) |
| `PLANT_ID_DIAGNOSIS_RESERVE` | `backend/.env` | Daily Plant.id calls an identify-only scan's Plant.id fallback leaves untouched for diagnoses; default **2** |
| `SCAN_PLANTNET_CONFIDENCE_FLOOR` | `backend/.env` | PlantNet top score (0..1) at or above which an identify-only scan answers from PlantNet alone and never calls Plant.id; default **0.5** |
| `SCAN_JOB_STALE_MINUTES` / `SCAN_SLOW_AFTER_SECONDS` | `backend/.env` | A scan still active after **10** min is failed as `stale` (free of charge) and gets the failed push, by the `scan-stale-sweep` beat task every 2 min as well as on the owner's next request (scan-2 audit M2); the `scan-decision-sweep` beat task (every 15 min) expires scans left undecided for 24 h and erases their photos. Only a `POST scans/` sent with `X-Scan-Decisions: 1` starts a scan `undecided`; without it (TestFlight builds 17/18, which auto-save) it starts `kept` and is never swept, and the header check can go once no build older than the keep-or-dismiss build is in use. Failed and cancelled scans' photos are deleted when they end; kept photos stay until Remove or account deletion. The app offers Wait / Cancel after **45** s (`slow_after_seconds` in the allowance). **All the `SCAN_*` and `PLANT_ID_*` caps in these rows are NOT declared in `.railway/railway.ts`**: prod uses the code defaults unless one is set on Railway by hand, and only then may it be declared `preserve()` there |
| `API_PUBLIC_URL` | `backend/.env` | This API's public origin (`https://api.houseplant-md.com` in prod). Set, reply and digest emails carry an RFC 8058 one-click `List-Unsubscribe` URL on it plus `List-Unsubscribe-Post`; unset (default), the header points at the web `/unsubscribe` page and one-click is off (todo 416). Not the web origin: that is `SITE_URL` |
| `RESEND_WEBHOOK_SECRET` | `backend/.env` | Signing secret (`whsec_…`) of the Resend webhook at `/api/v1/email/webhooks/resend/` (todo 625): bounces, complaints and deliveries are recorded and bounced/complaining addresses suppressed. Unset = the webhook answers 503 and nothing is recorded. Policy: `docs/operations/notification-baseline.md` |
| `RESEND_API_KEY` | `backend/.env` | A Resend API key with sending access (todo 740). Set, tracked email (`EmailService.send_email`) goes through Resend's HTTP API (`apps/core/resend_api.py`), so its webhook events link to their `EmailNotification` by the returned id or a uuid tag; empty (default), it goes over the SMTP mailer, where Resend reports SES's Message-ID and nothing links (todo 733). Always empty under test runs. Set on the `plant_id_community` Railway service (2026-12-18) and declared `preserve()` in `.railway/railway.ts` |
| `EMAIL_SENDER_NAME` / `EMAIL_SENDER_ADDRESS` | `backend/.env` | The operator's name and postal address, printed in every email's footer (todo 703: CASL and CAN-SPAM want both on commercial email). Blank (default) prints no sender line. Set on Railway at launch (todo 724) and only then declared `preserve()` in `.railway/railway.ts`. `apps/core/tests/test_email_template_sender_footer.py` fails when an email template lacks them |
| `EMAIL_CLICK_TRACKING_ENABLED` | `backend/.env` | `True` (default) sends forum email content links through a first-party signed click redirect on `API_PUBLIC_URL` (todo 625; 7-day attribution window, 90-day retention). Off when `API_PUBLIC_URL` is unset. Opens are never tracked |
| `ORPHAN_FIREBASE_PRUNE_ENABLED` | `backend/.env` | `True` lets the nightly `privacy-retention-prune` beat task (Plan B task 8, `apps/users/retention.py`, 03:50) delete Firebase logins older than 7 days that no account owns: no `User.firebase_uid`, no pending `DeletedAccount.firebase_uid`, and no `User.email` matching case-insensitively. Default `False` = log-only: the count and the uids (never emails) are logged and nothing is deleted. More than 50 orphans in one run aborts with a `[SECURITY]` log and a Sentry message whatever the flag says. Set by hand on the `plant_id_community` service (which runs the embedded Celery beat; `False` since 2026-11-09) and declared `preserve()` in `.railway/railway.ts`, so its value lives on Railway, not in code |
| `VITE_API_URL` | `web/.env` | Backend URL for React app |

## Cheap-Worker Delegation (Kimi K2.6)

Four CLI tools delegate bulk I/O and design pressure-tests to a cheap worker
model (Kimi K2.6 via OpenRouter). Claude handles reasoning, architecture and
code review (see "Which review tool when"); the worker handles token-heavy
reading and writing.

### ask-kimi — bulk file reading

Use when reading 3+ files for context, or any single file >400 lines when the goal is
understanding (not editing):

```bash
ask-kimi --paths <file1> <file2>... --question "<specific question>"
```

Returns structured bullets. Read the summary instead of the raw files.
Only use Read directly when you need exact line numbers for editing.

### kimi-write — boilerplate generation

Use for pytest tests, DRF viewsets/serializers, Flutter widgets, Riverpod providers —
anything that follows an existing pattern:

```bash
kimi-write --spec "<what to write>" --context <existing-similar-file> --target <output-path>
```

Then review the output and edit only what needs fixing.

### extract-chat — session transcript extraction

Converts Claude Code JSONL session logs to readable text (no API call, stdlib only):

```bash
extract-chat <session.jsonl> -o /tmp/chat.txt
```

Use before post-session doc updates: extract → ask-kimi to suggest changes → apply with Edit.

### kimi-challenge — adversarial design review

Before committing to an architectural decision or choosing between two
approaches, pressure-test it:

```bash
kimi-challenge --decision "<the approach>" --paths <relevant-files>
```

Claude still makes the final call — kimi-challenge surfaces the weaknesses.

### When to delegate

The delegation philosophy (AUTO-delegate / NEVER-delegate / Ask-first tiers) is
cross-project and lives in `~/.claude/CLAUDE.md` — not repeated here, to avoid
loading the same guidance twice. The per-tool reference above is the
project-specific layer (commands).
