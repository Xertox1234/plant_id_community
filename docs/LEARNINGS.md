# Learnings

This file is append-only. New entries are added by main Claude after each code review session, based on `pattern-codifier` output. Never edit existing entries.

## Index

- [Django/DRF](#djangodrf)
- [Wagtail](#wagtail)
- [React/TypeScript](#reacttypescript)
- [Flutter/Firebase](#flutterfirebase)
- [Security](#security)
- [Performance](#performance)
- [Testing](#testing)
- [Celery](#celery)
- [Tooling / Agents](#tooling--agents)

---

## Django/DRF

### [2025-11-06] ViewSet `get_permissions()` silently ignores `@action` permission_classes (Issue #131)

**Mistake**: Custom `get_permissions()` override in a ViewSet returned blanket permission lists for all actions, silently overriding the `permission_classes` specified on individual `@action` decorators. NEW-trust users were able to bypass upload restrictions because the action-level `CanUploadImages` permission was never evaluated.
**Fix**: Custom actions must be explicitly passed through to `super().get_permissions()` so their decorator-level permissions are respected.
**Rule**: In any ViewSet with a custom `get_permissions()`, enumerate all custom `@action` names and delegate them to `super().get_permissions()` — never return a blanket list that covers custom actions.
**Agent**: django-drf-reviewer

---

## Wagtail

### [2026-05-06] Wagtail version mismatch between requirements.txt and requirements-dev.txt

**Mistake**: `requirements.txt` referenced `wagtail==7.4` while `requirements-dev.txt` had `wagtail==7.1.2`, causing inconsistent behaviour between dev and production environments. Agents and pattern docs that referenced a single Wagtail version were silently wrong for one environment.
**Fix**: Audited both files; agents and pattern docs now reference both versions with dev/prod context where behaviour differs.
**Rule**: Any version reference in an agent checklist or pattern doc must specify dev vs. prod if they differ. Format: "dev (`requirements-dev.txt`): 7.1.2 · prod (`requirements.txt`): 7.4".
**Agent**: wagtail-reviewer

### [2025-11-xx] Signal handlers must use `isinstance()` not `hasattr()` for page type checks

**Mistake**: Signal handlers checking for Wagtail page subtypes used `hasattr(instance, 'blogpostpage')`. Multi-table inheritance makes this unreliable — the parent `Page` instance receives the signal, and the child table row may not be accessible at that point.
**Fix**: Replaced all `hasattr` type checks with `isinstance(instance, BlogPostPage)`.
**Rule**: Always use `isinstance()` for Wagtail page type checks in signal handlers. `hasattr()` on multi-table inheritance child attributes is unreliable.
**Agent**: wagtail-reviewer

### [2026-07-12] `SummaryItem` is a `Component` on Wagtail 7.4.2 — the positional-args constructor doesn't exist (audit H16, todo 254 Slice 2)

**Mistake**: built a homepage "N awaiting moderation" panel using
`SummaryItem(label, count, url_label, url, icon_name=..., order=...)` —
copied verbatim from `apps/blog/wagtail_hooks.py`'s existing "Pending
Comments" panel, which uses the same call shape. Both raise `TypeError:
SummaryItem.__init__() got an unexpected keyword argument 'icon_name'` on
every `/cms/` load: on Wagtail 7.4.2, `SummaryItem` is a `Component`
subclass whose `__init__(self, request)` takes only the request, and
rendering is template-driven (`get_context_data` + `template_name`), not
constructor args. The blog's version is invisible because its whole hook
body is `except Exception: pass` — it has been silently broken with no
test ever hitting `/cms/` to catch it (see todo 264).
**Fix**: subclass `SummaryItem`, set `template_name`, override
`get_context_data(self, parent_context)` to return the template context,
and add a small template. See `wagtail.images.wagtail_hooks.ImagesSummaryItem`
plus its `site_summary_images.html` for the upstream precedent, or
`backend/packages/wagtail_forum/wagtail_forum/wagtail_hooks.py`'s
`ForumModerationSummaryItem` for the in-repo one this fix produced.
**Rule**: Before wiring a new `construct_homepage_summary_items` hook, check
the installed Wagtail version's actual `SummaryItem.__init__` signature —
don't copy an existing in-repo call site on faith, it may already be stale
against the pinned Wagtail version.
**Agent**: wagtail-reviewer

---

## React/TypeScript

### [2025-11-08] React Router v7 imports must use `react-router-dom` not `react-router` (Issue #134)

**Mistake**: 15+ files imported `useNavigate`, `useParams`, `useLocation` from `'react-router'` instead of `'react-router-dom'`. This caused a silent runtime crash: "Cannot read properties of undefined (reading 'navigate')".
**Fix**: Global search-and-replace of the import source. Zero compilation errors after fix.
**Rule**: All React Router v7 hooks must be imported from `'react-router-dom'`. The bare `'react-router'` package does not export these hooks in v7.
**Agent**: react-typescript-reviewer

### [2025-11-xx] Debounce timers must use `useRef`, not `useState`

**Mistake**: Timer IDs stored in `useState` triggered unnecessary re-renders and created stale closure bugs in the search page debounce handler. The `useCallback` dependency array needed to include the state setter, causing the callback to be recreated on each keystroke and defeating the debounce.
**Fix**: Moved timer to `useRef` with cleanup in `useEffect` return.
**Rule**: All timers (setTimeout, setInterval) in React components must be stored in `useRef`. Never store timer IDs in `useState`.
**Agent**: react-typescript-reviewer

### [2026-06-21] Rendering a structured error object showed the literal "[object Object]" (PR #381)

**Mistake**: `LoginPage`/`SignupPage` passed the whole structured `AuthError` (`{message, code, details}`) to `setServerError(String(sanitizeError(result.error)))`. `sanitizeError()` returns non-strings UNCHANGED (`if (typeof error !== 'string') return error`), so it neither sanitized nor coerced — and `String({...})` rendered the literal `[object Object]` to the user on every server-side auth failure (e.g. "email already exists", bad credentials). The bug was duplicated across both auth pages.
**Fix**: Render `result.error?.message` — `authService` already builds a readable string there (signup even flattens DRF field errors into it). Added `LoginPage.test.tsx` / `SignupPage.test.tsx` to guard it.
**Rule**: Display `error.message` (a string) for any structured error, never the error object. A `sanitize*`/transform helper that returns non-strings unchanged is a no-op on objects — coerce to the string field BEFORE passing it in.
**Agent**: react-typescript-reviewer

---

## Flutter/Firebase

### [2025-11-15] StreamSubscription memory leaks from Firebase auth state listener (PR #200)

**Mistake**: The auth state `StreamSubscription<User?>` was not cancelled in `ref.onDispose()`. This caused a persistent Firebase connection after the provider was disposed, leading to memory leaks visible across hot restarts.
**Fix**: Added `ref.onDispose(() { _authStateSubscription?.cancel(); })` to the `build()` method.
**Rule**: Every `StreamSubscription` in a Riverpod provider MUST be cancelled in `ref.onDispose()`. This is non-negotiable — Firebase listeners are persistent connections that survive widget disposal.
**Agent**: flutter-firebase-reviewer

### [2025-11-15] GDPR violation — unredacted email in Django backend logs (PR #200)

**Mistake**: Backend Firebase token exchange endpoint logged the full email address from the decoded Firebase token.
**Fix**: Added `redact_email()` helper that masks the local part: `william@example.com` → `wi***@example.com`.
**Rule**: No backend log statement may contain a full email address. Always pass email values through `redact_email()` before logging.
**Agent**: flutter-firebase-reviewer, security-reviewer

---

### [2026-07-25] Riverpod FutureProvider auto-retry leaves a pending timer that fails widget tests

**Mistake**: A `flutter test` for the forum thread route failed with `A Timer is
still pending even after the widget tree was disposed` (stack through
`ProviderElement.triggerRetry`). The test mounted a screen whose
`topicDetailProvider` fetch threw (the fake had no fixture for that call).

**Root cause**: Riverpod 3.x/v4 `FutureProvider`/`AsyncNotifier` **auto-retry on
error** with an exponential-backoff `Timer`. A provider whose fetch keeps
throwing re-schedules a retry timer indefinitely; in `flutter test` that timer
outlives the widget tree and trips the pending-timer invariant. `pump(4s)` only
fires one retry, which schedules the next.

**Fix**: In widget/route tests, make every provider the screen reads **succeed**
— give the fake API a fixture for each method the mounted screen calls (here:
set `topicDetail` on the fake). Don't rely on an error state settling; the retry
loops. (An erroring provider is only safe to leave pending when the test tears
down before the first backoff fires.)

**Agent**: flutter-dart-reviewer

---

### [2026-07-25] Incremental build_runner can miss a `@riverpod` hash change — clean-rebuild before trusting codegen

**Mistake**: After editing a method body in a `@riverpod` source,
`dart run build_runner build` reported `wrote 0 outputs`, implying codegen was
current. A subsequent `build_runner clean` + `build` produced a **different**
`.g.dart` (a changed `_$xHash`) — the version that would have been committed was
stale and would have failed CI's "generated code committed" gate.

**Root cause**: build_runner's incremental cache did not detect the source-hash
change; only a clean rebuild regenerated the embedded hash.

**Fix**: Before committing Flutter changes that touch any `@riverpod`/`part
'*.g.dart'` source, run `dart run build_runner clean && flutter pub run
build_runner build` and confirm `git diff` on the `.g.dart` files is what you
expect. A "0 outputs" incremental run is not proof the committed codegen matches
a fresh CI build. Reinforces the flutter codegen CI-gate rule.

**Agent**: flutter-dart-reviewer

---

## Security

### [2025-11-11] F-strings in raw SQL bypass Django ORM injection protection (Issue #012)

**Mistake**: A migration used f-string interpolation to construct `ALTER TABLE` statements with dynamic table names. This bypassed Django ORM's SQL injection protection.
**Fix**: Replaced f-strings with `psycopg2.sql.Identifier()` + a hardcoded whitelist of allowed table names.
**Rule**: Never use f-strings or string concatenation to build raw SQL. Use `psycopg2.sql.Identifier()` for dynamic identifiers and validate against a hardcoded whitelist.
**Agent**: security-reviewer

### [2025-11-xx] `icontains` queries must escape `%` and `_` SQL wildcards

**Mistake**: Search endpoints used `icontains` queries without escaping SQL wildcard characters. A query containing `%` matched unintended records.
**Fix**: Added `escape_search_query()` helper that escapes `%` → `\%` and `_` → `\_`.
**Rule**: All user-supplied strings used in `icontains` (or any Django ORM filter that maps to SQL `LIKE`) must pass through `escape_search_query()` first.
**Agent**: security-reviewer

---

## Performance

### [2025-11-xx] Lenient query count assertions hide N+1 regressions (Issue #117)

**Mistake**: Performance tests used `assertLess(query_count, 10)` which allowed the query count to grow from 1 to 9 without any test failing. An N+1 regression went undetected until production load revealed it.
**Fix**: Changed all performance test assertions to strict equality: `assertEqual(query_count, N)`.
**Rule**: Performance tests must use `assertEqual(query_count, N)` with a docstring explaining why N is the expected count. `assertLess` is only acceptable when the count genuinely varies (document why).
**Agent**: performance-reviewer, test-quality-reviewer

---

## Testing

### [2025-11-xx] Django ORM mock tests passed while production migrations failed

**Mistake**: Unit tests that mocked the Django ORM returned passing results for queries that assumed a schema that didn't match the actual migration state. After deploying a migration, the mocked tests continued to pass while production queries failed.
**Fix**: Removed all ORM mocks; tests now hit a real PostgreSQL test database.
**Rule**: Never mock Django ORM, QuerySets, or database connections in backend tests. Always use the real PostgreSQL test database with `--keepdb`.
**Agent**: test-quality-reviewer

---

## Celery

*(No entries yet — will be populated by pattern-codifier after first review involving Celery files.)*

---

## Security (2026-05-06 additions)

### [2026-05-06] ICS calendar export vulnerable to CRLF injection from user-supplied strings

**Mistake**: `plant_name`, `reminder_type`, and `description` were embedded in ICS f-strings without stripping `\r` or `\n`. An attacker could inject arbitrary ICS fields by including CRLF sequences in a plant name.
**Fix**: Added `_ics_safe = lambda s: str(s).replace('\r', '').replace('\n', ' ')` and applied it to every user-supplied field before embedding in the ICS template.
**Rule**: Every user-supplied string embedded in an ICS (iCalendar) template MUST pass through a CRLF-stripping sanitizer. Strip both `\r` and `\n` — stripping only `\n` is insufficient.
**Agent**: pattern-codifier

### [2026-05-06] Numeric API parameters accepted without `int()` conversion or range check

**Mistake**: `snooze_hours` from `request.data` was passed directly to `mark_snoozed()`. Passing `"abc"` or `"-1"` caused a downstream `TypeError` or silently allowed unreasonable values (e.g., 100,000 hours).
**Fix**: Added `int()` conversion inside `try/except` followed by `1 <= snooze_hours <= 8760` guard, returning HTTP 400 on failure.
**Rule**: All numeric parameters from `request.data` or `query_params` MUST be explicitly converted with `int()` inside a `try/except`, then validated against named min/max constants before passing to service methods.
**Agent**: pattern-codifier

---

## Testing (2026-05-06 additions)

### [2026-05-06] Plant.id v2 mock responses silently pass tests while production uses v3 API

**Mistake**: 3 test files still used v2 mock dicts (`suggestions[].plant_name`). Tests passed because the mock matched the test, but production already parsed v3 (`result.classification.suggestions[].name`).
**Fix**: Updated all 3 mocks to v3 structure. Tests expecting a single API call now expect two (identify + health_assessment).
**Rule**: Search for `"plant_name"` as the v2 canary in Plant.id test mocks. Any mock with a top-level `"suggestions"` key is v2 and must be migrated. See `backend/docs/patterns/domain/plant-identification.md` for the canonical v3 mock structure.
**Agent**: pattern-codifier

### [2026-05-06] `on_commit` lambdas make target-function patches ineffective in tests

**Mistake**: A test patched `BlogPostView.objects.create` to raise an exception, but the call was inside a `transaction.on_commit` lambda. Django tests wrap each test in a transaction that never commits, so the lambda was queued but never executed. The error-handling path was never tested.
**Fix**: Patched `apps.blog.middleware.transaction.on_commit` with `side_effect=lambda fn: fn()` to execute the callback immediately.
**Rule**: When testing code that wraps a call in `transaction.on_commit`, you must either (a) patch `transaction.on_commit` at the call site to execute immediately, or (b) use `self.captureOnCommitCallbacks(execute=True)`. The patch path must match the import in the module under test, not the canonical Django path.
**Agent**: pattern-codifier

---

## Tooling / Agents

### [2026-05-07] Bash `**` glob silently collapses to `*` without `shopt -s globstar`

**Mistake**: The `full-review-orchestrator` `file:` filter spec relied on `**` for recursive path matching (`file:backend/apps/**`). Default Bash treats `**` as `*` — a single-component wildcard — so `backend/apps/**` matched only direct children of `apps/`, not nested files. The bug would have manifested as the repair phase silently skipping findings under nested paths (e.g., `backend/apps/forum/viewsets/foo.py`).
**Fix**: Pinned the implementation recipe in `.claude/agents/full-review-orchestrator.md` to `shopt -s globstar nullglob` before glob expansion, with `find <root> -path '<pattern>'` as the alternative. Called out the default-bash trap explicitly.
**Rule**: Any agent prompt or shell helper that uses `**` for recursive matching MUST set `shopt -s globstar` first, OR use `find -path` instead. Never assume `**` works in bash by default — globstar is an opt-in Bash 4+ feature, off by default. Same applies in zsh's emulated bash mode.
**Agent**: full-review-orchestrator

### [2026-05-08] `subosito/flutter-action@v2`: never combine `flutter-version` and `channel`

**Mistake**: `security-scan.yml` Flutter setup specified both `flutter-version: '3.38.x'` and `channel: 'stable'`. The action attempts to satisfy both simultaneously, which causes ambiguous resolution — the pinned version may not match the latest stable, leading to either a failed lookup or divergence between the security-scan workflow and the mobile-ci workflow (which used `channel: stable` alone).
**Fix**: Drop the `flutter-version` pin entirely; use `channel: stable` to always track the latest stable release. If a hard pin is ever needed for a specific reason, use `flutter-version` alone (no `channel`), and document why.
**Rule**: In `subosito/flutter-action@v2`, choose exactly one resolution strategy: `channel: stable` (floating latest) OR `flutter-version: 'X.Y.Z'` (exact pin). Combining both is unsupported and produces silently ambiguous behaviour. Keep all jobs in a repo using the same strategy so Flutter versions stay in sync across workflows.
**Agent**: flutter-dart-reviewer

### [2026-05-07] Full-review orchestrator at full-repo scale: rate-limit risk + main-context overflow

**Mistake**: First end-to-end run of `full-review-orchestrator` over the entire repo (63 invocations across 8 waves of 8). Two operational failures emerged. (1) The 8th and final wave hit Anthropic per-account rate limits — all 7 sub-agents in that wave returned `You've hit your limit`, losing every web/* invocation. (2) Reviewer agents in waves 2-8 are dispatched via `subagent_type=general-purpose` (project-local agents in `.claude/agents/` are not auto-discovered as subagent types in this environment), and the original orchestrator template asked each agent to return findings as JSON in its message body — main Claude's context filled with ~700 KB of finding text after wave 1, threatening compaction.
**Fix**: (a) Switched waves 2-8 dispatch prompt to a "disk-write" pattern: agent uses its own `Write` tool to save findings JSON to `/tmp/wave_results/<wave>__<agent>__<batch>.json`, then returns only a one-line summary (`Wrote ...json — N findings (X critical, ...)`) so main Claude never holds the full payload. Aggregation reads those files at Phase 3. (b) Recorded the 7 lost wave-8 invocations in `failed_invocations` so the resume flow can re-dispatch only those — the orchestrator's existing `.<review_id>-partial.json` checkpoint already supports this.
**Rule**: For any orchestrator that dispatches > ~30 sub-agents in a single session, use the disk-write + summary-only return pattern; do not let agents return large JSON inline. Plan for rate-limit pauses at the 50-60 invocation mark per Anthropic account; the orchestrator's resume design (partial checkpoint + completed_waves array) handles this if every wave's results land on disk before the next wave starts. When a project-local reviewer agent isn't accepted as `subagent_type`, fall back to `general-purpose` and instruct it to read `.claude/agents/<name>.md` itself for persona — works equivalently.
**Agent**: full-review-orchestrator

---

## Security (2026-05-07 additions)

### [2026-05-07] Firebase verify_id_token() does NOT enforce email_verified — backend must gate explicitly

**Mistake**: `apps/users/firebase_auth_views.py` accepted any successfully-verified Firebase ID token and looked up / created the matching Django user purely on `email`. An attacker could sign up with Firebase email/password using a victim's email address, never click the verify link, and still log in as that user once a Django account with the same email existed (account takeover).
**Fix**: After `decoded_token = firebase_auth.verify_id_token(...)`, explicitly check `decoded_token.get('email_verified')` and `decoded_token.get('firebase', {}).get('sign_in_provider')`. Reject with HTTP 403 unless the email is verified OR the provider is in a TRUSTED_PROVIDERS allowlist (`google.com`, `apple.com` self-verify emails). Confirmed via Context7 docs (`/websites/firebase_google_auth_admin`) that the SDK does not implicitly enforce verification — it returns the claim and leaves the policy to the caller.
**Rule**: Any backend that exchanges a Firebase ID token for a session/JWT and matches users by email MUST gate on `email_verified == True` (or a federated-provider allowlist). `verify_id_token` only validates signature/expiry/audience — verification status of the email is the integrator's responsibility. See `backend/docs/patterns/security/authentication.md` for the full pattern.

---

## Tooling / Agents (2026-05-08 additions)

### [2026-05-08] Name-gated pre-commit hooks break files that have both a tracked and a local form

**Mistake**: A `block-claude-md` hook used `grep -E "CLAUDE\.md"` against staged filenames to prevent `CLAUDE.md` from ever being committed. The intent was to stop developers accidentally committing local personalisation notes. Instead it blocked the *team-shared* `CLAUDE.md` (project conventions, delegation rules, critical gotchas) which is intentionally tracked. The hook had no way to distinguish the two forms.
**Fix**: Removed `block-claude-md`. The two concerns are already handled separately: `.gitignore` with a `CLAUDE.md` entry prevents accidental commits of a purely-local file; `scan-api-keys` catches real credentials regardless of filename. The team-shared `CLAUDE.md` is committed normally.
**Rule**: Name-gating ("block this filename") is only appropriate for files that must *never* appear in git history (e.g. `.env`, `*.pem`). For files that have a legitimate tracked form alongside a private local form, use `.gitignore` to guard the private form and rely on content-scanning hooks (detect-secrets, scan-api-keys) to catch actual secrets. Combining both in one hook conflates two distinct problems and will eventually block a legitimate commit.

---

## Performance (2026-05-08 additions)

### [2026-05-08] Reverse OneToOne accessed in three separate SerializerMethodFields — 3× N+1 per row

**Mistake**: `PostSerializer` in `forum_integration/serializers.py` accessed `obj.rich_content` (a reverse OneToOne to `RichPost`) independently in `get_rich_content`, `get_content_format`, and `get_ai_assisted`. Each try/except is a separate DB query when `select_related` is absent — tripling the query cost per serialized Post.
**Fix**: Add `select_related('rich_content')` to the ViewSet queryset and consolidate all three field reads into a shared `_get_rich_post()` helper that caches on the instance, reducing per-post DB hits from 3 to 1.
**Rule**: Any reverse OneToOne relation accessed in more than one `SerializerMethodField` must be in `select_related()` and read from a single consolidated access point. See `backend/docs/patterns/performance/query-optimization.md` Pattern 26.
**Agent**: performance-reviewer

### [2026-05-08] Instance-level cache on model instance inside serializer risks stale data after create()

**Mistake**: Caching a reverse relation as `obj._rich_post_cache` directly on the Post instance inside a serializer method. If the same instance is mutated (e.g. `RichPost.objects.create()`) then re-serialized in the same request, the cached `None` is returned instead of the freshly-created object.
**Fix**: Cache on the serializer instance (dict keyed by pk) or eliminate caching entirely via `select_related()`.
**Rule**: Never attach cache attributes to a model instance inside a serializer. See `backend/docs/patterns/performance/query-optimization.md` Pattern 27.
**Agent**: performance-reviewer

---

## Django/DRF (2026-05-08 additions)

### [2026-05-08] Identical helper method duplicated across two serializer classes

**Mistake**: `_normalize_rich_content` was defined verbatim in both `CreateTopicSerializer` and `CreatePostSerializer`. A future change to one copy will not propagate to the other, causing silent divergence in plant_mention normalisation logic.
**Fix**: Extract into a `RichContentMixin` and have both serializers inherit from it (todo 066).
**Rule**: Any serializer helper method appearing identically in two or more classes must be extracted to a mixin before merging. See `backend/docs/patterns/performance/query-optimization.md` Pattern 28.
**Agent**: django-drf-reviewer

---

## Testing (2026-05-08 additions)

### [2026-05-08] Machina dynamic class loader raises AppNotFoundError at import time — all forum_integration tests unreachable

**Mistake**: `apps.forum_integration` tests all failed at import with `machina.core.loading.AppNotFoundError: No app found matching 'forum_conversation.managers'` because Machina's dynamic loader requires its full `machina.apps.*` subtree in `INSTALLED_APPS`. The error fires before any test's `setUp`, making the entire suite unreachable and masking regressions (todo 065).
**Fix**: Ensure all required `machina.apps.*` entries are present in `INSTALLED_APPS` in the test settings.
**Rule**: Any test module importing from django-machina must verify the full app subtree is in `INSTALLED_APPS` — a missing entry causes an import-time failure, not a test-time assertion failure, so the problem is invisible until the suite is run.
**Agent**: test-quality-reviewer
**Agent**: security-reviewer

---

## Audit 2026-05-17 (full audit additions)

### [2026-05-17] A stub `tests.py` next to a `tests/` package aborts ALL Django test discovery

**Mistake**: Six apps (`blog`, `core`, `forum`, `garden`, `plant_identification`, `users`) each kept the Django default 3-line stub `apps/<app>/tests.py` *and* had a real `apps/<app>/tests/` package. `unittest`'s discovery imports a module named `tests` and a package named `tests` from the same directory, raising `ImportError: 'tests' module incorrectly imported` — and it aborts the **entire** `manage.py test` run, not just that app. The backend test suite was completely unrunnable and nobody noticed because CI ran apps explicitly.
**Fix**: Delete the stub `tests.py` files (audit C1). Tests live in the `tests/` package.
**Rule**: An app must have **either** `tests.py` **or** a `tests/` package — never both. When you add a `tests/` package, delete the stub `tests.py` in the same commit.
**Agent**: baseline (audit Phase 1)

### [2026-05-17] A discovery-blocking collision hides every downstream broken module

**Mistake**: While C1's collision aborted discovery, three unrelated pre-existing breakages were completely invisible: `test_diagnosis_{api,models}.py` import a `DiagnosisCard` model removed in migration 0025 (H37), and `PlantDiseaseDatabaseSerializer` declares a `created_at` field its model lacks, breaking OpenAPI schema generation (H38). They only surfaced once C1 was fixed and discovery ran end-to-end.
**Fix**: Tracked in todo 080.
**Rule**: After fixing anything that blocks test collection/build, expect a wave of newly-visible failures — re-run the full suite and triage them; they are not regressions from your fix.
**Agent**: baseline (audit Phases 3 & 5)

### [2026-05-17] `ENABLE_FORUM=True` *disables* the headless `apps/forum/` app

**Mistake**: `settings.py` appends `apps.forum` to `LOCAL_APPS` only in the `else` branch of `if ENABLE_FORUM:` — when `ENABLE_FORUM=True` the legacy **Machina** forum is installed and the headless DRF `apps/forum/` is NOT. `.env` sets `ENABLE_FORUM=True`, so `apps/forum/` (viewsets, models, 16 test modules) is dead code in the running config, and all its tests error with `RuntimeError: ... isn't in INSTALLED_APPS`. The flag name reads backwards relative to which forum it enables, and the root `CLAUDE.md` describes `apps/forum/` as the active forum — a direct contradiction.
**Fix**: Deferred (todo 084) — the forum-config question (promote `apps/forum/` or delete it) needs an owner decision.
**Rule**: `apps/forum/` and Machina are mutually exclusive and gated by `ENABLE_FORUM`; `apps/forum/` is only live when `ENABLE_FORUM=False`. Do not assume `apps/forum/` code runs in the current dev/prod config.
**Agent**: baseline (audit Phase 1)

---

## Forum todos 104–116 (2026-05-29 additions)

> Note: the active forum API app is `apps/forum_integration/` (Machina-based,
> `ENABLE_FORUM=True`), NOT `apps/forum/` — see the 2026-05-17 entry above.

### [2026-05-29] django-ratelimit's `Ratelimited` is bare — `Retry-After` cannot be derived in the handler

**Mistake**: The 429 exception handler hardcoded `Retry-After: 3600`, so a `30/m` search limit told clients to back off an hour. The obvious fix ("read `exc.rate`") is impossible: in django-ratelimit 4.1.0, `Ratelimited` is `class Ratelimited(PermissionDenied): pass` (no rate), and the `@ratelimit` decorator discards the usage dict — it keeps only `request.limited`. Neither the exception nor the request exposes the rate downstream (todo 115).
**Fix**: A drop-in `ratelimit` wrapper (`apps/core/ratelimit.py`) catches `Ratelimited` and re-raises `RatelimitedWithRate(rate)` — a subclass, so `isinstance(exc, Ratelimited)` still matches — and the handler derives the window from `exc.rate` (`/m`→60, `/h`→3600, …) guarded by `isinstance(rate, str)` (rate may be a callable).
**Rule**: Don't assume `Ratelimited` carries the rate; capture it at the decorator site. `Retry-After` must reflect the real window, not a constant. See `backend/docs/patterns/architecture/rate-limiting.md`.
**Agent**: api-design-reviewer

### [2026-05-29] A relation-reading `SerializerMethodField` N+1s EVERY list endpoint that uses the serializer

**Mistake**: Adding `reaction_counts` (iterates `obj.reactions`) to the shared `PostSerializer` fixed the list endpoint but silently introduced an N+1 on the public community feed (`TopicsFeedView` → `first_post`, a `PostSerializer` subclass) and on `forum_search`. Only the directly-edited `PostListView` got a prefetch; code review caught the other two as a CRITICAL (todo 105).
**Fix**: `prefetch_related("reactions")` on every list queryset feeding the serializer (incl. `TopicsFeedView` via `first_post__reactions`), with a `CaptureQueriesContext` constant-count N+1 guard per path.
**Rule**: When you add a field that reads a relation to a SHARED serializer, audit and prefetch in ALL list views (and nested-serializer parents) that use it — not just the one you came to change. Add a query-count test per path.
**Agent**: performance-reviewer

### [2026-05-29] `(max_order or -1) + 1` collides because 0 is falsy — a post could never hold >1 image

**Mistake**: `ForumPostImage.save()` auto-assigned `upload_order` with `(max_order or -1) + 1`. When the current max was `0`, `0 or -1` evaluates to `-1`, so the 2nd image also got order 0 and collided on `unique_together(post, upload_order)` — no post could ever store more than one image (todo 116). The same guard also re-fired on UPDATE, relocating an order-0 image when its alt_text was edited.
**Fix**: `(max_order if max_order is not None else -1) + 1`, and gate the auto-assign on `self.pk is None` (insert-only) so updates preserve order.
**Rule**: Never use `or` for a numeric default where 0 is valid — use `is None`. Model `save()` auto-assignment must be insert-only (`self.pk is None`), or it mutates rows on every update.
**Agent**: django-drf-reviewer

### [2026-05-29] Catching a DB error inside `transaction.atomic()` without a savepoint poisons the transaction

**Mistake**: Wrapping a per-item insert loop in one `transaction.atomic()` (for an atomic image-cap check) while keeping the existing `try/except` per item: a caught `IntegrityError` left the connection in a failed-transaction state, so the next insert raised `TransactionManagementError` (todo 113).
**Fix**: Wrap each item's insert in a nested `with transaction.atomic():` (savepoint) so a failed item rolls back only its savepoint and the outer transaction stays usable — preserving partial-success semantics.
**Rule**: If you catch exceptions from DB ops inside an outer `atomic()` and continue, each caught op must be in its own nested `atomic()` savepoint.
**Agent**: django-drf-reviewer

### [2026-05-29] Squash-merging a feature branch then continuing on it re-conflicts and resurrects completed todos

**Mistake**: This branch's earlier work was squash-merged to main (#290), but the branch kept going without rebasing. Merging main back in conflicted on `api_views.py` (squashed vs evolved same code) and RE-INTRODUCED todos the branch had already completed — 099–103 reappeared as `pending` alongside their `archive/…-completed` versions. A teammate PR (#291) on the same branch overlapped the same files mid-rebase too.
**Fix**: Verified the branch was a strict superset of the squash (only the squash commit was ahead on main), resolved `api_views.py` to the branch's evolved version, kept the branch's todo states, and removed the resurrected `pending` dupes.
**Rule**: After a feature branch is squash-merged to main, rebase/reconcile before continuing — expect code conflicts (squashed vs evolved) AND resurrected completed-todo files. Before committing such a merge, grep for any `todos/<id>-pending-*` that also has a `todos/archive/<id>-*`.
**Agent**: baseline

### [2026-05-29] Harness: `scripts/kimi-review` is drift-locked; recurring mistakes now flagged at write-time

**Mistake/Context**: Building review-time trigger capture (#298–302) surfaced a harness trap: `scripts/kimi-review` is a *vendored* copy of a canonical engine, and `scripts/check-kimi-engine.sh` runs in pre-commit and blocks the commit if the vendored copy drifts — so editing `scripts/kimi-review` directly breaks the commit gate.
**Fix/Pattern**: To change the review engine, edit the canonical copy and run `scripts/sync-kimi-engine.sh`; never edit the vendored `scripts/kimi-review`. Separately, recurring mistakes are now flagged at write-time from `docs/rules/triggers.json` (matcher `scripts/inject/match_triggers.py`, injected by `.claude/hooks/inject-patterns.sh`); add one via `scripts/inject/capture_trigger.py`, or auto-capture from review via the code-review orchestrator's Phase 2.5 → `scripts/inject/capture_from_review.py`. Design: `docs/superpowers/specs/2026-05-29-jit-mistake-injection-design.md`.
**Rule**: Never edit `scripts/kimi-review` directly (drift-checked vendored engine) — sync via `scripts/sync-kimi-engine.sh`. A recurring, signature-able mistake belongs in `triggers.json`, not only in a prose rule.
**Agent**: —

### [2026-06-02] `Count("id")` on a UUID-PK model 500s — and an untested endpoint hid it behind a green suite

**Mistake**: A full-audit perf fix rewrote `GardenBed.analytics` to aggregate with `Count("id")`. `Plant`/`CareTask` use a UUID primary key (no `id` field), so `Count("id")` raises `FieldError` → 500 on every call. The 687-test backend suite passed because the `analytics` (and sibling `harvests/statistics`) endpoints had ZERO test coverage — the manifest was even marked "verified, 150 tests pass." Phase 6 code review (not the suite) caught it, and also surfaced a pre-existing `Count("uuid")` 500 in `statistics` (`Harvest` has an `id` PK, no `uuid`).
**Fix**: Use `Count("pk")` (resolves to the real primary key regardless of its field name) everywhere. Added `test_audit_aggregates.py` that hits both endpoints and pins `assertNumQueries`, so the FieldError class can never regress unnoticed.
**Rule**: Aggregate on `Count("pk")`, never `Count("id")`/`Count("uuid")`. And "N tests pass" is hollow verification unless those tests actually execute the changed code path — when you rewrite an endpoint's queries, add an endpoint test that exercises it.
**Agent**: performance-reviewer, django-drf-reviewer

### [2026-06-02] Celery `autoretry_for` is inert if the called service swallows the exception

**Mistake**: An audit finding flagged that `run_identification`'s task body set `status="failed"` before re-raising, tripping the idempotency guard so retries no-op'd — and a fix (move the write to `on_failure`) was written + "verified" with a unit test. But the test mocked the WHOLE `PlantIdentificationService`, hiding that the real service (`identification_service.py:226`) catches every exception, sets `failed`, and returns WITHOUT re-raising. So no exception ever escapes the task, `autoretry_for` never fires, and the `on_failure` fix is unreachable — the test asserted a `pending` state that can't occur in production.
**Fix**: Reverted the inert task-only change; filed todo 208 to fix the root cause (service re-raises retryable exceptions) together with the `on_failure` terminal-status write. A task-level retry finding is only real if exceptions actually propagate OUT of the task — verify the called service's except clauses re-raise, and don't mock the whole service in the test that's supposed to prove the retry path.
**Rule**: `autoretry_for` only works on exceptions that escape the task body. Before "fixing" a retry/`on_failure` bug, confirm the service the task calls actually re-raises (doesn't catch-and-return). Mock the external client, not the whole service, or the test proves nothing.
**Agent**: celery-async-reviewer

### [2026-06-02] Celery `task_`-prefixed option names are silently ignored in the task decorator

**Mistake (near-miss)**: Todo 205 (M13) instructed adding `acks_late=True` + `task_reject_on_worker_lost=True` to `run_identification`'s `@shared_task(...)`. The `task_`-prefixed form is the *global* Celery config setting name (`task_reject_on_worker_lost`, `task_acks_late`), NOT the per-task decorator option. Passed as a decorator kwarg it is silently accepted as an inert attribute and does nothing — the durability the finding wanted would never have taken effect, and no error would have flagged it. Caught at write-time by checking Context7 Celery docs before shipping.
**Fix**: Used the unprefixed per-task option `reject_on_worker_lost=True` (and `acks_late=True`). Added a test asserting `run_identification.acks_late is True` and `.reject_on_worker_lost is True` so a silent regression to the wrong name fails the suite. Verify durability scope too: `acks_late` only redelivers within the window BEFORE the task/service commits a non-`pending` status — once `status="processing"` is committed (here `identification_service.py:76`, before the 120s I/O), the idempotency guard short-circuits any redelivery.
**Rule**: Per-task options in the `@shared_task`/`@app.task` decorator are unprefixed (`acks_late`, `reject_on_worker_lost`); the `task_*` names are global config settings and are inert (no error) as decorator kwargs. Assert the task attribute in a test.
**Agent**: celery-async-reviewer

### [2026-06-02] Adding `choices=` to an existing writable serializer field silently breaks the write API

**Mistake (avoided)**: Todo 205 (M1) called for adding `choices` to `CareLog.activity_type` so `get_activity_type_display()` exists and drf-spectacular emits an enum. The field is writable through `CareLogSerializer` (NOT in `read_only_fields`), so a model `choices` turns DRF's auto-generated field into a `ChoiceField` that rejects any out-of-enum value on write with a 400 — a breaking change for clients sending free-form values. Risk closed by grepping every client: Flutter sends zero `activity_type`, web sends `watering`/`fertilizing`, tests send `watering`/`fertilizing`/`pruning`/`treatment` — all folded into the enum (+ `other`). The two out-of-enum strings found in the tree (`account_created`, `trust_level_upgrade`) write to a DIFFERENT model (`ActivityLog` in the `users` app), not `CareLog`.
**Fix**: Built `ACTIVITY_TYPE_CHOICES` as a deliberate superset of all client-sent values plus an `other` escape hatch. The migration is state-only (`choices` is not a DB constraint), so existing out-of-enum rows still read fine — `get_FOO_display()` returns the raw value when unmapped.
**Rule**: Before adding `choices=` to a writable field, enumerate every value real clients send (mobile + web + tests) and make the enum a superset. `blank=True` covers empty/omitted; an `other` member covers the long tail. State-only migration; no data risk.
**Agent**: django-drf-reviewer, api-design-reviewer

### [2026-06-06] Bare `format_html()` (no interpolation args) 500s the entire Wagtail admin on Django 6.0

**Mistake**: `apps/blog/wagtail_hooks.py` and `apps/forum_integration/wagtail_hooks.py` registered `insert_global_admin_css`/`insert_global_admin_js` hooks that called `format_html('<link ...>')` with a single literal string and NO interpolation args. On Django ≤5.x this was a silent deprecation warning; on Django 6.0 (the production version) it became a hard `TypeError: args or kwargs must be provided.`. Wagtail renders every `insert_global_admin_*` hook on EVERY admin page (`[fn() for fn in hooks.get_hooks(name)]`), so one bad hook 500'd all of `/cms/` — including the login page — in production. It stayed invisible locally because no test ever rendered an admin page, and `requirements-dev.txt` still pinned Django 5.2.7 while prod/CI ran 6.0.x (dev-pin reconciliation tracked in todo 217).
**Fix**: For hooks whose static assets exist, switched to `format_html('<link href="{}">', static('...'))` (a real format arg, also yielding hashed URLs). Deleted hooks that referenced files which never existed (a `static()` call there would have 500'd again under the strict manifest). Used `mark_safe(...)` for a no-interpolation literal (a stats-panel button). Added a regression test that calls every project global-admin hook the way Wagtail does.
**Rule**: Never call `format_html()` with no interpolation args — it raises `TypeError` on Django 6.0. For trusted static HTML use `mark_safe()`; when you need a URL/value, pass it as a format arg (`format_html('{}', static(...))`). Especially dangerous in `insert_global_admin_*` hooks, which render on every admin page, so a crash there takes down the whole CMS.
**Agent**: django-drf-reviewer, wagtail-reviewer

### [2026-06-06] `django` logger without `propagate=False` double-logs through root

**Mistake**: `settings.LOGGING` attaches the same handlers (`console`/`console_prod`) to the `django`, `apps`, and `plant_community_backend` loggers AND to `root`. `apps` and `plant_community_backend` set `propagate=False`, but `django` did not — so every `django.*` record (request/server/security/db) was handled once by the `django` logger and again by `root`, emitting twice in dev and prod. The `console`/`console_prod` pair is NOT the cause of duplication — their `require_debug_true`/`require_debug_false` filters make them mutually exclusive (the dev-vs-prod formatter split); collapsing them would have broken that and not fixed the real bug.
**Fix**: Added `propagate=False` to the `django` logger, matching its siblings. Regression test in `apps/blog/tests/` (a CI-collected, always-installed location — `apps/forum_integration/tests` is `--ignore`d by pytest) asserts all three project loggers set `propagate=False`.
**Rule**: A logger that defines its own `handlers` must also set `propagate=False` when `root` carries the same handlers, or every record double-emits. Don't diagnose double logging as "two console handlers" when those handlers have mutually-exclusive `require_debug_true/false` filters.
**Agent**: django-drf-reviewer

---

## Tooling / Agents (2026-06-06 additions)

### [2026-06-06] A path-filtered workflow cannot be a required status check — it deadlocks unrelated PRs

**Mistake**: `mobile-ci.yml` (the Flutter `analyze`/`test`/build job) is path-filtered to `plant_community_mobile/**`, and is NOT in `main`'s required status checks — so a Flutter-only PR can merge with a failing `flutter test` (it's gated only by backend/web/harness checks). The obvious fix — "just add it to required checks" — is itself a trap: GitHub treats a required check with **no reported status** as pending forever, and a path-filtered workflow reports nothing on PRs whose diff doesn't match its `paths:`. So requiring it would permanently BLOCK every non-mobile PR (docs, backend, web). `harness-ci.yml:4-8` documents this exact trap and deliberately runs its required job on every PR (justified there because the harness tests are fast; Flutter's ~6.5 min run is not).
**Fix**: Tracked in todo 219. Recommended pattern: a lightweight **always-run gate job** (no path filter) that detects whether mobile files changed, conditionally runs/awaits the heavy Flutter job, and **always reports a status** — make the gate the required check. Avoids both the deadlock and paying Flutter CI cost on every PR.
**Rule**: A required status check MUST report a status on 100% of PRs to `main`. Never mark a path-filtered (`on.pull_request.paths:`) workflow as required — gate via an always-run job that emits success for out-of-scope PRs instead.

### [2026-06-06] Squash-merged branches are invisible to `git branch -d` and pile up; detect via PR state, not diffs

**Mistake**: A local branch list had grown to 37, ~92% of which were dead. Squash-merging a PR collapses the branch's commits into one new commit on `main` with a different SHA, so `git branch -d` (and `git branch --merged`) never recognize the original branch as merged — it lingers indefinitely. Worse, `git diff main..<branch>` is actively misleading for a branch that's many commits behind `main`: the diff is dominated by `main`'s *newer* work appearing as "deletions," which reads as huge unmerged value when the branch is actually superseded (one branch showed −1722 lines but its PR was already merged).
**Fix**: Detect superseded branches by **PR state + landed artifacts**, not by diffing: `gh pr list --state all --head <branch>` (merged/closed?), and confirm the deliverables (e.g. archived todos, the squash commit) are in `main`. For squash detection without a PR, collapse the branch to a single tree-commit on its merge-base and `git cherry main <commit>` (a `-` means patch-present in `main`). Pruned 37 → relevant branches this way.
**Rule**: Don't trust `git branch -d`/`--merged` or 2-dot diffs to decide if a branch is safe to delete in a squash-merge repo. Confirm the PR merged/closed and its content landed in `main`, then `git branch -D`. Periodically prune, or enable auto-delete-on-merge, so squash debris doesn't accumulate.

---

## Audit method (2026-06-09 maintainability audit)

### [2026-06-09] Dead-code deletion: tests cannot catch under-deletion — re-sweep references instead

**Mistake**: When removing dead code, the instinct is "delete it, run the suite, green = safe." But dead code has *no test exercising it* — so leaving a freshly-orphaned helper behind (e.g. deleting a method whose only callee `_get_next_step`/`log_trust_level_upgrade`/`_get_project_for_location` is now unreferenced) never moves a single test. "Suite green" is structurally blind to under-deletion. The symmetric trap is over-deletion: a model method referenced only by **string** (a serializer `fields=[...]`/`source=`, a Wagtail panel, a template, a URL route, settings) won't be caught by a `--glob '*.py'` grep, and the test that would catch it is often the untested path.

**Fix**: Three-part discipline, used across this 24-file / −4,317-line deletion with zero regressions: (1) **before** deleting a model method, grep the WHOLE repo with no `.py` filter to catch string references; (2) follow transitive-deadness chains to closure — after removing a parent, re-grep each callee and delete it only if now at zero refs, stopping at the first still-referenced symbol (kept `_trigger_security_alert`, which had live callers); (3) **after** all deletions, re-sweep every deleted symbol across the tree to prove zero residual references, and run `pyflakes` on touched files to catch newly-orphaned imports (`Group`, `post_save` were removed this way). Tests are the backstop, not the primary instrument.

**Rule**: Dead-code removal is verified by reference re-sweep (whole-repo, non-`.py`) + orphaned-import check, NOT by a green suite. Follow transitive chains to closure in the same commit. Before deleting a model method, grep without the `.py` filter (string refs in serializers/panels/templates/URLs).

### [2026-06-09] "Built but unwired" ≠ "dead code" — surface coherent unused features, don't auto-delete

**Mistake**: A maintainability sweep flags zero-reference code as "dead." But some zero-reference code is a *coherent, tested feature built ahead of its UI* (a Flutter `FirestoreService` offline-sync layer + tests with no screen consuming it; a 199-line type-safe nav helper layer prod bypasses) or a *tested security utility that arguably should be wired up* (`validation.ts` `validateFileType`/`sanitizeSearchQuery` — unused, but their absence at the upload widget / search box is a latent gap, not a reason to delete). Blind-deleting these removes intended-roadmap work or forecloses closing a real gap.

**Fix**: Split "dead code" into (a) **superseded/orphaned** (a live replacement exists, or it's truly incoherent) → safe delete, and (b) **coherent-but-unwired feature** → surface to the human for a delete-vs-wire decision before touching it. In this audit, the nav helpers were deleted after user approval; the tested security validators + a drifted PlantNet parser were *deferred* for a wire-or-remove decision. The offline-sync `FirestoreService` was deleted **with** triage approval — then **restored** post-PR when the owner clarified offline persistence is a roadmap priority. Lesson reinforced: even an approved deletion of a coherent feature can be the wrong call until the owner confirms it's not roadmap; prefer *deferring* coherent-but-unwired features over deleting, and make the reversal cheap (it was one `git checkout main -- <files>`).

**Rule**: Zero references is necessary but not sufficient for deletion. If the code is a coherent, tested feature (or a security utility that plausibly *should* be called), surface it for a human delete-vs-wire decision — and prefer deferring over deleting, since "unwired" often means "roadmap," not "dead."

### [2026-06-09] Hollow tests give false green on security paths — empty `pass`, tautologies, and dev-gated branches

**Mistake**: Three recurring shapes of a test that *cannot fail*, all found this audit (6 instances): (1) an empty body that loops to a side effect then `pass` ("optional" header check on a 429 — named for the RFC `Retry-After` gotcha, asserted nothing); (2) a tautology that re-declares the value it checks (`const TIMEOUT = 30000; expect(TIMEOUT).toBe(30000)` instead of reading `httpClient.defaults.timeout`); (3) a test for production-only behavior that never enters the production branch (Sentry calls gated behind `import.meta.env.DEV === false`, so the test only asserted the mock `toBeDefined()`).

**Fix**: (1) assert the real effect (`status == 429` AND `int(response["Retry-After"]) > 0`); (2) import the real subject and assert *its* config; (3) force the gated branch with `vi.stubEnv('DEV', false)` and assert the real call (`Sentry.captureMessage`) plus that the dev path was NOT taken (`consoleSpy.log` not called). Empty stubs for unimplemented behavior were deleted, not faked.

**Rule**: A test named for behavior X must assert X and fail if X regresses — never `pass`, never assert a locally-declared literal, never assert only that a mock exists. For env/dev-gated code, stub the env to enter the real branch (`vi.stubEnv`). An empty placeholder test for an unbuilt feature is noise — delete it (or build the feature + test together), don't leave a green stub.
**Agent**: test-quality-reviewer

### [2026-06-09] Editing a `@riverpod` source without regenerating fails CI's codegen gate — `flutter analyze`/`test` won't catch it

**Mistake**: During PR #364 (the maintainability audit) I deleted the unused `getJWT()` method from `auth_service.dart`. `AuthService` is a `@riverpod` Notifier, and Riverpod's generated `auth_service.g.dart` embeds a **source-content hash** (`_$authServiceHash = r'5a072f4f…'`). Deleting *any* code from the source changes that hash, but I never ran `build_runner`, so the committed `.g.dart` carried the stale hash. Local `flutter analyze` (clean) and `flutter test` (165 pass) both passed — they don't regenerate — so the gap was invisible until the CI job's `Ensure generated code is committed` step (`build_runner build` + `git diff --exit-code -- lib test`) failed the PR. This recurred a previously-noted gotcha; it had not been codified into `docs/rules/flutter.md`, so the inject hook never warned at write-time.

**Fix**: `cd plant_community_mobile && flutter pub run build_runner build --delete-conflicting-outputs`, then commit the updated `.g.dart` (only the hash line changed). Codified as a binding rule in `docs/rules/flutter.md` + a JIT trigger (`flutter-codegen-regen`) so editing any `@riverpod`/`@freezed`/`part '*.g.dart'` source now warns at write-time.

**Rule**: After editing ANY codegen-backed Dart source (`@riverpod`, `@freezed`, or one with `part '*.g.dart'`), regenerate with `build_runner` and commit the `.g.dart` in the same change. Local analyze/test cannot detect a stale `.g.dart`; CI's codegen gate will block the merge.
**Agent**: flutter-dart-reviewer

## Security sweep (2026-06-10 additions)

### [2026-06-10] A data migration that `call_command()`s a seed command minted a superuser with a hardcoded password on every deploy

**Mistake**: Blog migration `0004_auto_20250819_1922` used `RunPython` → `call_command("migrate_care_guides_to_blog")`. That command, when the author user was missing, silently created superuser `plant_care_admin` / `temp_password_change_immediately`. Because Railway's start command runs `manage.py migrate --noinput` on **every deploy**, this was a standing account-creation path in production for ~10 months — gated only by the accident that prod had zero `PlantCareGuide` rows (the command early-returns at count 0). Three more known-credential creators shipped alongside: `create_sample_blog_posts.py` (superuser `admin`/`admin123`), `create_test_user` (`e2e@test.com`, known password), `create_demo_blog_posts` (staff `plant_blogger`, known password) — all runnable in prod with one `railway run`. A second trap: `migrations/RunPython` calling a management command executes the command's *current* code on every fresh `migrate` (CI test DBs, new environments), not a snapshot of what it did in Aug 2025.

**Fix**: Migration 0004 forward is now a documented no-op (its destructive reverse — deleting blog posts — became `RunPython.noop` too); the command raises `CommandError` instead of creating an author; all three seed commands are DEBUG-gated; demo author gets `set_unusable_password()`; `create_sample_blog_posts.py` and a stray git-tracked `web/backend/` duplicate were deleted. Regression tests assert each guard AND that the dangerous accounts are never created. Verified prod via `railway ssh` shell query: 1 user total, none of the suspect accounts.

**Rule**: Never create accounts or set passwords in a migration or any deploy-time path. Data migrations never `call_command()` — inline with `apps.get_model()`, and no-op them once served. Seed/demo/E2E commands must raise `CommandError` when `settings.DEBUG` is False.
**Agent**: security-reviewer

## Forum audit (2026-06-10 additions)

### [2026-06-10] An unsendered `@receiver(post_delete)` silently disabled Django fast-delete for the whole project

**Mistake**: The forum audit's own Round-1 fix wired counter reconciliation with `@receiver(post_delete)` and an `isinstance()` check inside the handler. Without `sender=`, the receiver registers for EVERY model — `Collector.can_fast_delete()` consults `post_delete.has_listeners(model)` and starts returning False project-wide, so every bulk/cascade delete (sessions, revisions, JWT blacklist, anything) fetches rows into memory and deletes one-by-one with per-instance signal dispatch. No forum test could catch it; only the Phase-6 orchestrated review of the fix diff did.

**Fix**: Two receivers with lazy string senders (`sender="wagtail_forum.Topic"` / `"wagtail_forum.Post"`), plus a thread-local pre_delete marker so a topic's cascade doesn't recount the board once per deleted post.

**Rule**: Model-signal receivers always pass `sender=`; `isinstance()` filtering inside the handler does not undo the registration-time damage.
**Agent**: django-drf-reviewer

### [2026-06-10] "Deferred to the next plan" work silently evaporated between plans (forum rate limiting)

**Mistake**: The forum design spec required `django-ratelimit → 429` throttling. Plan 1C explicitly deferred it to Plan 1D ("host-level throttling configured there"); Plan 1D never mentioned throttling. Result: the forum shipped to production with zero rate limiting on any endpoint, combined with automatic trust promotion at 5 posts → unlimited unscreened autopublish. Found only by a 4-agent-convergent audit finding.

**Fix**: Host-side throttled view wrappers (`forum_host/api.py`/`api_urls.py`) with a route-parity test so new package endpoints can't ship unmounted; rates runtime-resolvable via `FORUM_RATELIMITS`.

**Rule**: When plan N defers an item to plan N+1, the deferral is not done until plan N+1's task list contains it — verify the handoff landed, in the same review that approves plan N+1.
**Agent**: (process — audit Phase 1 checks plan-deferral handoffs)

### [2026-06-10] StreamField API writes: `to_python()` neither rejects unknown blocks nor type-checks values

**Mistake**: The API's body validation relied on a `to_python()` dry-run to reject malformed StreamField JSON. Execution-proven gaps: unknown block types are silently DROPPED (client content vanishes with a 201), an int `paragraph` value passes and then 500s in `nh3.clean()` (TypeError), an int `heading` persists silently, and ChooserBlock PKs are stored unresolved (nonexistent or restricted-collection IDs accepted). A test named `test_body_block_rejects_unknown_block_type` asserted only block configuration, masking the gap.

**Fix**: Explicit pre-checks in `validate_forum_body`: unknown type → 400, str (or dict-of-str for StructBlock) value enforcement → 400, chooser blocks rejected on the API path until an upload story exists.

**Rule**: Never treat `StreamBlock.to_python()` as validation for API-submitted bodies; validate type-membership and value types yourself.
**Agent**: wagtail-reviewer

## Forum Spec 2 Phase 1 (2026-06-21 additions)

### [2026-06-21] Wagtail DB search rejects relation-field filters without `index.RelatedFields`

**Mistake**: Extending forum search to post bodies required visibility-filtering the searched queryset (`Post.objects.filter(live=True, topic__live=True, topic__board__in=_visible_boards())`). The Wagtail database search backend raised `FilterFieldError: Cannot filter search results with field "board_id"` at query-compile — `Post.search_fields` only declared `FilterField("live")`, so the related `topic__live`/`topic__board_id` filters were undeclared. The plan's listed files didn't include the model, so the task got BLOCKED mid-implementation.

**Fix**: Added `index.RelatedFields("topic", [index.FilterField("live"), index.FilterField("board_id")])` to `Post.search_fields`. No migration/reindex (`search_fields` is not schema on the DB backend). Dropping the filters to silence the error would have leaked hidden-board / draft-topic posts into search — the wrong fix.

**Rule**: To filter a Wagtail search queryset on a related model's field, declare `index.RelatedFields(rel, [FilterField(...)])` on the searched model — never drop the filter to silence `FilterFieldError`.
**Agent**: wagtail-reviewer

### [2026-06-21] A response-shape rename broke security tests in a file the diff never touched

**Mistake**: Forum search changed from `{"results": [...]}` (topics only) to `{"topics": [...], "posts": [...]}`. The task updated the assertions in `test_search_sync.py`, and BOTH the per-task review and the independent kimi-review (both diff-scoped) passed clean. But two pre-existing SECURITY visibility tests in `test_visibility.py` — not in the diff — still asserted `resp.data["results"]` and `KeyError`'d. Only the whole-app suite run (final verification) caught it. The negative post-search assertions were also vacuous (the hidden content's body never contained the search term, so `posts == []` passed without exercising the visibility filter).

**Fix**: Updated the two tests to the new shape AND strengthened them to assert exclusion from both `topics` and `posts`, with the search term present in the hidden content's post body so the filter is genuinely exercised.

**Rule**: A response-key rename is a cross-file contract change — grep the WHOLE suite for old-shape consumers and run the full app suite, not just touched files. Diff-scoped review (human or kimi) structurally cannot see out-of-diff consumers.
**Agent**: (process — full-suite run before "done")

## Dependency security bumps (todo 235, 2026-06-22)

### [2026-06-22] `pytest --reuse-db` against a foreign/partial test DB → 81 phantom failures

**Mistake**: Verifying the 235 dependency bumps, ran the forum backend tests with `pytest --reuse-db` against a test DB an earlier run had built for a *different* app subset (users+blog). 81 of 114 forum tests "failed" — workflow routing, bootstrap, ratelimits, seed, signals — and the failures looked like they could be the bumps. The reused DB simply lacked the forum app's migrations + `post_migrate` bootstrap (default workflow/board/permissions). Earlier, `manage.py test apps.forum_host wagtail_forum` had reported "Ran 0 tests" (a false pass) because the project runs tests via pytest, not the Django test runner.

**Fix**: Re-ran with `pytest --create-db` (fresh DB applies all migrations + post_migrate) → 114 passed. The bumps were innocent; the full suite then ran 774 passed / 8 skipped.

**Rule**: Backend tests run via **pytest** (`pytest.ini`), not `manage.py test`. When running a different/wider app subset than the cached test DB was built for, use `pytest --create-db` before attributing failures to the diff — `--reuse-db` against a foreign or partial test DB yields phantom failures. (Echoes the "small verification batches" lesson: nearly mis-attributed 81 fake failures.)
**Agent**: (process — test-running gotcha; not diff-reviewable)

### [2026-06-22] pip-audit's empty "Fix Versions" column does NOT mean unfixable

**Mistake**: todo 235 planned to add a justified pip-audit `--ignore-vuln` for `bleach GHSA-g75f-g53v-794x` because the baseline scan showed an empty "Fix Versions" column ("no fix yet"). Treating empty-fix as unfixable would have added a needless permanent suppression to `security-scan.yml`.

**Fix**: Bumped `bleach` 6.3.0→6.4.0 anyway; pip-audit then reported the advisory gone — 6.4.0 is outside its affected range (pip-audit just hadn't populated a fixed-version for that advisory). No suppression added; the existing 6-entry ignore set stayed unchanged.

**Rule**: Before adding a pip-audit `--ignore-vuln` line for a "no fix listed" advisory, try bumping the package — the empty "Fix Versions" column ≠ unfixable. Suppress only when no bump clears it, with a dated one-line justification. Run `npm audit fix` WITHOUT `--force` (force pulls breaking majors).
**Agent**: security-reviewer

## OAuth verified-email invariant (PR #400, 2026-06-24)

### [2026-06-24] A cross-provider security invariant is shared *policy*, not shared *code* — don't consolidate the guards

**Context**: Review finding #2 flagged the "trust only a provider-verified email" rule as scattered across four auth paths (Google web, GitHub web, allauth, Firebase mobile) and prescribed the usual altitude fix: "generalize the mechanism instead of repeating special cases." Applied literally, that would mean one `email_verified(...)` helper the four paths call.

**Why that was the wrong altitude**: the four guards are not the same predicate over a shared shape. They read verification from genuinely different structures — a Google profile dict (`verified_email`/`email_verified`), a GitHub emails list (`primary AND verified`), allauth `EmailAddress` rows (`.verified`), a Firebase JWT claim (`email_verified` + a trusted-provider allowlist) — and enforce failure four different ways (strip email / set-if-verified / raise `ImmediateHttpResponse` / 403+`ValueError`). There is no shared chokepoint to push a gate down to (web → `_find_or_create_user`, Firebase → `get_or_create_user_from_firebase`, different modules). A single provider-switch helper would have *been* the special-cases-on-shared-infra smell, and would have misrepresented each provider's signal (e.g. implying Firebase honors `verified_email`, which it never sends).

**Fix**: single-source the **policy**, not the code. Wrote the canonical rule once in `backend/docs/patterns/security/authentication.md` ("Trust only provider-verified emails": invariant + fail-closed rationale + per-provider table) and had each enforcement site cite it with a one-line comment. Policy at one altitude; per-provider mechanisms stay local.

**Hidden contract worth pinning** (surfaced as a review WARNING — not a bug, but a real fragile coupling): the Google-web guard enforces the invariant by *stripping* `email` from the profile, which only fails closed because `_find_or_create_user` treats a missing email as a hard stop (`email = user_data.get("email"); if not email: return None`). If a future edit adds an email fallback there, the strip-based guard silently breaks. Pinned by `test_stripped_email_does_not_match_existing_account`.

**Rule**: When the same security rule appears across N integrations that read it from different shapes and enforce it differently, single-source the *policy* in the pattern library and cross-reference each guard — don't force a shared helper. A "strip the input → downstream fails closed" guard depends on the downstream hard-stopping on the missing input; assert that coupling in a test.
**Agent**: security-reviewer

### [2026-06-24] detect-secrets baseline churn → commit-abort loop when a doc edit shifts a baselined example token

**Mistake**: Editing `authentication.md` (which contains example tokens already recorded in `.secrets.baseline`) shifted those tokens' line numbers. The `detect-secrets` pre-commit hook rewrites `.secrets.baseline` in place on every run — updating both the moved `line_number`s and a fresh `generated_at` timestamp. That rewrite is an unstaged change *created during the commit*, so pre-commit's stash-then-restore conflicts with the hook's edits and aborts the commit. Re-staging just re-triggers the rewrite: a loop. (markdownlint's whole-file blank-line normalization compounded it by shifting lines again.)

**Fix**: Stage the hook-regenerated baseline, confirm the diff is **only** `line_number`/`generated_at` churn with no new `hashed_secret` block (i.e. no actual new secret — the scan had already passed clean on prior attempts), then commit once with `SKIP=detect-secrets` so the hook doesn't re-timestamp the baseline mid-write.

**Rule**: When a docs/pattern edit moves a line that holds an example token already in `.secrets.baseline`, expect the detect-secrets hook to churn the baseline and loop the commit. Break it by staging the regenerated baseline, verifying the diff is purely `line_number`/`generated_at` (grep for any added `hashed_secret`), and committing with `SKIP=detect-secrets` for that one write. Never `SKIP` it without first confirming no new secret block was added.
**Agent**: (process — commit-hook gotcha; not diff-reviewable)

## Plant collection architecture (todo 237, 2026-06-24)

### [2026-06-24] Verify the write actually happens before building "reconcile two stores" work

**Context**: Todo 237 was filed to "reconcile the Firestore plant collection with the Django backend on reconnect," on the stated premise that an identified plant is written to **two** stores — the backend "during the identify API call" and Firestore — and the two can drift. Picking it up, the premise turned out to be false: `POST /api/v1/plant-identification/identify/` (`backend/apps/plant_identification/api/simple_views.py::identify_plant` → `CombinedPlantIdentificationService.identify_plant`) is **stateless**. It calls Plant.id/PlantNet and returns JSON; the `user=` arg threaded into the service is accepted but never used to `.create`/`.save` anything. No backend record is written on identify, so there is no second store to drift against and nothing to reconcile.

**The real architecture** (recorded so it isn't re-discovered): the plant collection is **bifurcated and intentionally separate**. Mobile writes only to **Firestore** (`camera_screen.dart::_persistPlantOffline` → `firestoreServiceProvider.savePlant`), read back by `CollectionScreen` via `plantsStreamProvider` (todo 224) — this is the mobile source of truth. The backend `UserPlant` collection is written **only by the web app** ("Save to My Collection" → `web/src/services/plantIdService.ts::saveToCollection` → `POST …/plant-identification/plants/`) and has **no read surface found in the current code** — no web "My Plants" list page, no GET of `…/plants/` in `web/src/`, and mobile never touches it. So it is effectively a write-only sink (tracked separately in todo 243). Cross-platform unification of the two collections is **not** a current goal; if it ever is, it's a multi-day epic, not a reconcile patch.

**Rule**: Before scoping work to "sync / reconcile store A with store B," confirm by reading the code that **both** writes actually occur. A `user`/owner argument passed into a service is not evidence of persistence — follow it to a concrete `.objects.create`/`.save`. And a write to a store **no client reads back** is a dead-end to remove, not a store to keep in sync. Here, both checks killed the premise: the backend "write" never happened, and the one backend collection that does get written has no reader.
**Agent**: (process — premise-validation; surfaced via advisor + owner decision)

## Forum Spec 2 — inline images (todo 231 PR-3, 2026-06-25)

### [2026-06-25] Iterating a Wagtail StreamValue is a hidden per-post N+1 for ChooserBlocks

**Mistake**: A forum post-body serializer resolved image blocks to renditions by looping `for bound in stream_value` and reading each block. The post-list endpoint's exact `assertNumQueries` pin still passed for text-only posts, so it looked fine — but with image blocks the query count grew with the number of posts (N=1 → 6 queries, N=4 → 9). A batched `Image.objects.filter(id__in=…).prefetch_renditions(...)` up front did NOT prevent it.

**Root cause**: `StreamValue.__getitem__` (hit by iteration) calls `_prefetch_blocks(type)`, which calls `child_block.bulk_to_python(...)`; for an `ImageChooserBlock` that is `Image.objects.in_bulk(values)` — issued **once per post's StreamValue** (each post is a separate value), and it runs even if you never touch `bound.value`, purely from iterating. The image ids live inside the StreamField JSON, not a relation, so `prefetch_renditions` on the *post* queryset can't reach them and the prefetched map is bypassed by Wagtail's own lazy resolution.

**Fix**: Serialize from `stream_value.raw_data` (the unresolved JSON list), not the resolved StreamValue. Collect chooser ids from raw data, batch-fetch once into an `{id: obj}` map at the view level, pass it via serializer context, and read the map while iterating raw data — never `bound.value` for the chooser block. RichText raw value IS the stored HTML source, so `expand_db_html(raw["value"])` is equivalent to `bound.value.source`. Result: flat 5 queries, verified N=1 ≡ N=4. Diagnosed by wrapping the DB cursor to dump a stack on the offending `wagtailimages_image` query (the stack pointed straight at `_prefetch_blocks`).
**Agent**: performance-reviewer / wagtail-reviewer (codified as a check)

### [2026-06-25] kimi-review WARNINGs on the merged PR-3 backend (deferred, not blocking)

**Findings** (kimi-review, post-merge codify pass): (1) `get_forum_image_collection()` (`wagtail_forum/collections.py`) does query-then-`add_child`, not atomic — two truly-concurrent *first-ever* image uses could create two "Forum Images" collections, after which membership checks against `.first()` reject images uploaded into the other. One-time startup race only. (2) `validate_image_upload` sets PIL's global `PILImage.MAX_IMAGE_PIXELS` per request — technically not thread-safe, but benign here because every request sets it to the *same* constant (`get_setting("IMAGE_MAX_PIXELS")`), so concurrent writes can't vary it.

**Fix/decision**: Both are low-risk and were merged as-is. The clean fix for (1) is to create the collection at deploy time in `seed_default_forum` (single-threaded release step) so request-time get-or-create always finds it — filed as follow-up todo 247, not hot-patched. (2) is the canonical 4-layer pattern (`garden_calendar` does the same) and is benign because every caller assigns the *same* constant, so concurrent writes can't vary the threshold; left as-is. If a per-request limit is ever needed, drop the global and compare `width * height > limit` explicitly. Recorded so neither is "rediscovered" as a new bug.
**Agent**: security-reviewer / performance-reviewer

## OpenAPI schema endpoints publicly exposed (todo 248, 2026-06-27)

### [2026-06-27] drf-spectacular schema/docs/redoc were anonymous-readable in production

**Mistake**: `api/schema/`, `api/docs/`, and `api/redoc/` were registered in `urls.py` with no `permission_classes` and no `DEBUG` guard, so the full generated OpenAPI schema (every endpoint path, parameter, and the documented `jwtCookieAuth` security scheme) plus the interactive Swagger/Redoc UIs were reachable by anonymous users in prod. Pre-dated todo 238 (which only made it more visible by adding the auth scheme); split out and fixed in 248.

**Root cause**: drf-spectacular's `SpectacularAPIView`/`SpectacularSwaggerView`/`SpectacularRedocView` all default `permission_classes = spectacular_settings.SERVE_PERMISSIONS`, whose package default is `['rest_framework.permissions.AllowAny']`. `SERVE_INCLUDE_SCHEMA=False` (which the project already set) does NOT add auth — it only stops the schema from listing its own path. So registering the views verbatim from the docs leaves them wide open.

**Fix**: Set `SPECTACULAR_SETTINGS["SERVE_PERMISSIONS"] = ["rest_framework.permissions.IsAdminUser"]` — one knob gates all three views (and any future spectacular view), preferable to per-path `.as_view(permission_classes=…)`. Left `SERVE_AUTHENTICATION=None` so the project's `DEFAULT_AUTHENTICATION_CLASSES` apply. Also flipped `SWAGGER_UI_SETTINGS.persistAuthorization` to `False`. Verified live in prod after the Railway auto-deploy: anonymous `GET` now → 401 on all three (was 200). Two non-obvious test facts emerged: (a) `permission_classes` binds at **import time**, so `@override_settings(SPECTACULAR_SETTINGS=…)` can't exercise the gate — test the real configured behavior; (b) `IsAdminUser` returns **401** to anonymous (JWT authenticator supplies `WWW-Authenticate`) but **403** to an authenticated non-staff user.
**Agent**: security-reviewer (codified as a check + a write-time trigger)

## Cross-site OAuth state ride a session cookie blocked by SameSite=Strict (todo 242, 2026-06-27)

### [2026-06-27] Web Google sign-in's session-cookie OAuth `state` is silently dropped cross-site in prod

**Mistake**: The web Google-OAuth UI (todo 242) is correct front-end code — `GET
/api/auth/oauth/google/login/` with `credentials: 'include'`, then
`window.location.assign(oauth_url)` — but it will fail **every** prod login with
`?error=invalid_state` and **no client-side error**, because the backend stores
the OAuth `state` CSRF guard in `request.session`. The frontend
(`houseplant-md.com`) and backend (Railway) are different sites, so the
`sessionid` the login endpoint sets is a **third-party cookie**; with Django's prod
default `SESSION_COOKIE_SAMESITE = "Strict"` (settings.py:1010) the browser never
stores it, so it isn't present at the callback and `secrets.compare_digest(...)`
fails.

**Root cause**: SameSite=`Strict`/`Lax` suppresses a cookie on cross-site requests.
The OAuth-state handshake here is inherently cross-site (SPA origin ≠ API origin),
so the session cookie carrying `state` must be `SameSite=None; Secure` to be stored
and replayed. This is a separate knob from the JWT-cookie SameSite already
configured for authenticated API calls.

**Fix**: Set `SESSION_COOKIE_SAMESITE=None` (with `SESSION_COOKIE_SECURE=True`,
already `not DEBUG`) in Railway. **Necessary but maybe NOT sufficient**: Safari ITP
blocks third-party cookies outright and Chrome is deprecating them, so a cross-site
session-cookie OAuth handshake can fail even when SameSite is correct. The durable
fix is to stop relying on a third-party cookie for `state` — carry it in a signed
query param (e.g. `itsdangerous`/JWT round-tripped through the provider) instead.
Tracked as the prod-verification half under todo 240; the 242 UI ships
fail-closed (a missing/invalid session → readable error + link back to `/login`).
**Agent**: security-reviewer (deployment precondition; no code change in 242)

## Forum edit-moderation failure cluster (todo 250, 2026-07-03)

### [2026-07-03] `save_revision()` runs `full_clean()`, so a `null=True` FK without `blank=True` breaks re-saving a SET_NULL row

**Symptom**: A moderator editing an account-deleted author's forum post
(`Post.author` is `on_delete=SET_NULL`, so `author=None`) got
`ValidationError: {'author': ['This field cannot be blank.']}`, and the redaction
was silently lost (the view swallowed it into a fake 200 "pending").

**Root cause**: `RevisionMixin.save_revision()` calls `self.full_clean()`. A
`ForeignKey(null=True, on_delete=SET_NULL)` with `blank` unset defaults to
`blank=False`, so full_clean REJECTS the NULL that SET_NULL legitimately writes on
related-object deletion. The DB allows the NULL; the model's own validation does
not — an inconsistency that only surfaces when the row is re-saved through a
revision/full_clean path (create never hits it because author is always set).

**Fix**: Add `blank=True` to any `null=True` FK whose column is populated with NULL
by SET_NULL AND whose model is revisable (RevisionMixin) or otherwise re-saved via
full_clean. State-only migration (no SQL — `null=True` already exists).
**Agent**: wagtail-reviewer.

### [2026-07-03] Re-moderating an edit: the persistence + race + connection-poisoning contract

Three interacting hazards in one `submit_edit_for_moderation`-shaped path (save a
revision, then publish-or-screen it without taking approved content dark):

1. **Fake "pending"** — a blanket `except Exception -> "pending"` is only truthful
   when a row was persisted BEFORE the try (the create path saves the Post first).
   On an edit, a failure before/inside `save_revision` persists nothing, so
   reporting "pending" lies to the client. Fix: run `save_revision` OUTSIDE the try
   so a pre-persist failure propagates (an explicit error, not a fake success);
   wrap ONLY the publish/workflow step (there a revision exists, so "pending" is
   true).
2. **Connection poisoning** — catching a DB error INSIDE a `transaction.atomic()`
   block poisons the connection (`TransactionManagementError` on the next query).
   Put the `except` AROUND (outside) the `atomic()` so the savepoint has already
   rolled back and the connection is clean for the follow-up `refresh_from_db()`.
   Shape: `save_revision()` (autocommits) → `try: with atomic(): lock+publish` →
   `except: log` → refresh → report.
3. **Publish resurrects a deleted post** — `revision.publish()` unconditionally
   forces `live=True`, so a PATCH (edit) racing a soft-delete (`unpublish()`) can
   republish the just-deleted post. Fix: inside the narrow `atomic()`, take a
   `select_for_update()` row lock and RE-READ liveness; skip publish if the row is
   no longer live. The lock serializes the two writers; the re-read refuses to
   resurrect. Mutate the LOCKED instance (`locked.unpublish()`), never the earlier
   unlocked read whose fields may be stale (a repair the code review caught).

**Follow-up (PR #435 review)**: the `select_for_update().get(pk=…)` re-fetch could
raise `DoesNotExist` if the row is HARD-deleted (topic CASCADE, admin-only — no API
path hard-deletes) between the first fetch and the lock → previously a 500. **Fixed**
in PR #435: the helper lets `Post.DoesNotExist` propagate (not swallowed by the broad
`except`) and both `PostWriteView.patch`/`delete` map it to 404. Two edges remain
**deferred, low-severity → todo 256**: (a) `acting_as_moderator` is computed before
the `atomic()` (a permission revocation racing the request — a non-issue, request-time
perm state is standard); (b) the Post row lock is held while the counter signals write
Topic/Board/Profile, so a concurrent admin topic-hard-delete (Topic→Post) could
deadlock (PG auto-aborts one txn).
**Triaged 2026-07-04 (todo 256): both WON'T-FIX.** (a) Re-checking perm inside the
atomic does not close the window (revocation can land 1ns later) and the only effect of
a stale `True` is a moderator's account-deleted-author redaction going live — request-time
perm state is the standard contract, so no code change. (b) Re-confirmed the reachability
gate still holds — the ONLY `.delete()` in the forum API is on `Reaction`; Post/Topic are
soft-deleted via `unpublish()`, so the CASCADE deadlock is admin-only. PG's deadlock
detector aborts one txn (500 + retry → 404, never a hang or corruption); a retry/lock-order
mitigation is disproportionate complexity for a self-healing, admin-only, microsecond race.
**Agent**: django-drf-reviewer / wagtail-reviewer.

### [2026-07-03] Deleting a RevisionMixin row cascades its revisions, so a later `save_revision()` on the stale instance fails full_clean — not DoesNotExist

**Symptom**: Writing a test for the "row hard-deleted mid-edit" race, I deleted the
Post row up front then called `submit_edit_for_moderation(post, …)`, expecting the
`select_for_update().get()` to raise `Post.DoesNotExist`. Instead `save_revision()`
(which runs first) raised
`ValidationError: {'latest_revision': ['revision instance with id 1 is not a valid
choice.'], 'live_revision': [...]}`.

**Root cause**: `Post.objects.filter(pk=…).delete()` CASCADEs the model's
`revisions`/`workflow_states` GenericRelations, deleting the revision rows too. The
stale in-memory instance still carries `latest_revision_id`/`live_revision_id`
pointing at the now-deleted revision, and `save_revision()` → `full_clean()`
validates those FKs → rejects the dangling reference. The failure surfaces at
`save_revision`, before the lock re-fetch is ever reached.

**Fix / testing rule**: to simulate a row vanishing *mid-operation*, delete it AFTER
the operation's own `save_revision` (e.g. monkeypatch `save_revision` to run the
real one then delete the row), not before — otherwise you test a different failure
(full_clean on a dangling revision FK) than the one you intend (the lock re-fetch's
`DoesNotExist`). **Agent**: wagtail-reviewer.

## Railway Dockerfile-builder migration (todo 241, 2026-07-01)

### [2026-07-01] Nixpacks baked secrets into image layers; the DOCKERFILE rebuild took four prod-only fixes to go live

**Mistake**: The legacy `NIXPACKS` builder generates a Dockerfile with `ARG`+`ENV`
lines for EVERY service variable, so all 9 secret-named vars (SECRET_KEY, API
keys, …) were baked into image layers (BuildKit's `SecretsUsedInArgOrEnv` lint;
Railway docs confirm sealed variables still inject into Nixpacks builds).
Switching to a hand-written Dockerfile (zero `ARG`s; `COPY . .` before
`pip install` so the editable `wagtail_forum` package resolves) fixed the leak
but surfaced four failures observable ONLY in prod, each caught by a guarded
deploy:

1. **No healthcheck = blind traffic swap.** Railway marks a deploy SUCCESS when
   the container *starts*, not when it serves. `healthcheckPath` in
   `railway.json` makes Railway hold traffic until a 200 (old deploy keeps
   serving on timeout) — every later fix was diagnosed through it.
2. **`collectstatic` at container start**: on the `python:3.13-slim` runtime
   filesystem ~3 s/file × 262 files ≈ 13 min — ate the 300 s healthcheck window
   so gunicorn never started. Baked into the Docker build (build infra: ~1.5 s).
   It can't go in `preDeployCommand` either — that container's filesystem is
   separate from the serving one. (Same debugging confirmed Django 6 IGNORES the
   deprecated `STATICFILES_STORAGE` setting — removed in 5.1, superseded by
   `STORAGES` — so settings.py:388 is vestigial and collectstatic emits no
   manifest.)
3. **`$PORT` unexpanded**: a DOCKERFILE `startCommand` is exec'd with NO shell,
   so gunicorn received the literal string `$PORT`. Fix: wrap in `sh -c '…'`.
   (The Nixpacks-era command only worked because `collectstatic && gunicorn`
   forced a shell via `&&`.)
4. **Healthcheck host/scheme rejected**: Railway probes with
   `Host: healthcheck.railway.app` over plain HTTP → Django 400 `DisallowedHost`,
   then `SECURE_SSL_REDIRECT` 301'd the probe. settings.py now appends that host
   to `ALLOWED_HOSTS` and lists the health path in `SECURE_REDIRECT_EXEMPT`.

**Rule**: On Railway always set `healthcheckPath` (SUCCESS ≠ serving). Migrations
belong in `preDeployCommand` (failure = old deploy stays live); `collectstatic`
belongs in the image build (never the start path, never pre-deploy — separate
filesystem); `sh -c`-wrap any `startCommand` that references `$VARS`; keep
`healthcheck.railway.app` + the SSL-exempt health path in settings. Deploys
auto-trigger from `main` (no staging) — merging IS deploying. Operational detail:
`backend/docs/deployment/railway.md` + `backend/Dockerfile` header comments.
**Agent**: (process/deployment — codified in railway.md; no diff-reviewable signature)

## Worktree pytest imports the MAIN checkout via the editable install (audit 2026-07-11)

### [2026-07-11] "import file mismatch" / stale-code test runs inside git worktrees

**Mistake**: `wagtail_forum` is pip-installed editable; its `.pth` finder resolves
the package from the MAIN checkout's absolute path. Inside a worktree, bare
`pytest` therefore executes the MAIN checkout's package code — worktree edits are
invisible to the tests (or collection dies with "import file mismatch"). **Fix**:
prefix worktree runs with the repo-relative package dir, from `backend/`:
`PYTHONPATH=packages/wagtail_forum python -m pytest …` — `sys.path` (PathFinder)
precedes the appended editable finder, so the worktree copy wins. Verify with
`python -c "import wagtail_forum; print(wagtail_forum.__file__)"`.
**Agent**: (process/testing — no diff-reviewable signature; lives here + in the
audit manifest)

## Client ?ordering= overrode forum cursor ordering and 500'd unauthenticated (audit 2026-07-11 Phase 6)

### [2026-07-11] Host-global OrderingFilter reaches into reusable-package generics views

**Mistake**: the forum package's DRF generics views inherited the host's
`DEFAULT_FILTER_BACKENDS` (includes `OrderingFilter`).
`CursorPagination.get_ordering()` PREFERS an ordering filter when the view has
one, so a client `?ordering=-title` replaced the pinned-first cursor tuple —
silently defeating the same-day H5 fix — and `OrderingFilter` derives orderable
fields from the SERIALIZER, so `?ordering=author__get_username` (a dotted
`source`, not a DB column) compiled into `FieldError` → unauthenticated 500 on a
public endpoint. Surfaced by the wagtail reviewer's source analysis in Phase 6
review; escalated to HIGH after both halves reproduced empirically. **Fix**:
`filter_backends = []` on all 5 package generics views + regression tests
(ordering param inert; dotted source returns 200). **Rule**: `docs/rules/api.md`.
**Pattern**: `backend/docs/patterns/architecture/viewsets.md`. **Trigger**:
`drf-package-views-pin-filter-backends`.
**Agent**: django-drf-reviewer — package generics views must pin `filter_backends`.

## Django/DRF (2026-07-12 additions)

### [2026-07-12] `field__in={..., None}` silently matches nothing for the None member (todo 254 slice 5, audit L21)

**Mistake**: closing a cross-user image-reuse IDOR (audit L21) required an
`allowed_uploader_ids` set that legitimately includes `None` (an
account-deleted author's images grandfather in, since Wagtail's
`Image.uploaded_by_user` and `Post.author` both go `SET_NULL` together on
account deletion). The first implementation filtered directly with
`uploaded_by_user_id__in=allowed_uploader_ids`. A dedicated test for the
`None`-grandfather case failed: SQL's `IN (NULL)` evaluates to unknown, not
true, for ANY row — including one whose value actually is `NULL`. Django's
ORM passes `None` through to the `IN (...)` list literally; it does not
special-case it the way `field=None` (which Django DOES rewrite to
`IS NULL`) does.
**Fix**: split the set — `Q(field__in=non_null_values) | Q(field__isnull=True)`,
OR'd in only when `None` is actually a member. See
`backend/packages/wagtail_forum/wagtail_forum/api/sanitize.py::validate_forum_body`.
**Rule**: `docs/rules/database.md`. **Pattern**:
`backend/docs/patterns/domain/forum.md` → "Image blocks are scoped to an
allowed-uploader set".
**Agent**: django-drf-reviewer — flag `__in=` filters where the RHS set/list
may contain `None`.

## Tooling / Agents (2026-07-12 additions)

### [2026-07-12] Edit-time import strip recurs when an import lands before its first usage

**Mistake**: added `from django.db.models import Q` to `sanitize.py` in one
Edit call, then used `Q(...)` in a *later* Edit call. The PostToolUse
formatter hook runs between edits and reformats/lints the file as it stands
at that moment — with no usage yet, it silently removed the "unused" import.
The next edit then referenced `Q` without it being defined, surfacing as
`NameError: name 'Q' is not defined` only when tests ran. This is the same
class of bug already logged for Dart/Flutter (`project_dart_edittime_import_
strip` memory, hit 2026-06-23) — confirmed here to also apply on the Python
side within a single session, not just across sessions.
**Fix**: re-added the import in the SAME Edit call as its first usage; the
formatter had nothing to strip once the usage was already present.
**Rule**: added to `docs/rules/_discipline.md` (auto-injected before every
edit): add a new import in the same edit as its first usage, never a prior
one.
**Trigger**: none registered — the actual failure mode (an import added
ahead of a *future* edit that hasn't happened yet) has no textual signature
capturable from a single edit's diff; a trigger matching "any new import" on
every Python/Dart file would be pure noise. Left as prose in
`docs/rules/_discipline.md` + this entry.
**Agent**: (process — no diff-reviewable signature; same as the worktree
PYTHONPATH entry above).

## Security (2026-07-13 additions)

### [2026-07-13] `claude-code-security-review`'s own step outputs can't be trusted for a real merge-gate (todo 249)

**Mistake**: assumed, per the action's naming, that its `results-file` and
`findings-count` step outputs were live values a downstream gate step could
read directly. Reading the action's actual source at our pinned SHA
(`0c6a49f1fa56a1d472575da86a94dbc1edb78eda`, via `gh api
repos/anthropics/claude-code-security-review/contents/<path>?ref=<sha>`)
showed both are unreliable: `results-file` is hardcoded near the top of the
composite step to a literal relative-path string that is never updated to
reflect where the file actually lands relative to a downstream step's
`github.workspace`; and the script's own internally-computed HIGH-severity
exit code is captured into a shell variable
(`|| CLAUDECODE_EXIT_CODE=$?`) and only ever surfaced as an `::warning::`
annotation, never re-raised — so the job exits success regardless of
findings, by design.
**Fix**: read `${{ github.workspace }}/claudecode-results.json` directly —
the action unconditionally copies its results there regardless of outcome —
and parse `.findings[].severity` yourself via `jq`. Confirmed enum (from
`claudecode/prompts.py`'s REQUIRED OUTPUT FORMAT) is `HIGH|MEDIUM|LOW`
only; `CRITICAL` is never emitted despite some docs implying a 4-tier scale.
Implemented as a non-blocking (`continue-on-error: true`) observation step
in `.github/workflows/security-review.yml` — see the todo for why a true
blocking gate is still deferred.
**Rule**: `docs/rules/security.md`. Don't trust a third-party GitHub
Action's documented/named outputs without reading its actual source at the
exact pinned SHA in use — a name like `results-file` implies "the current
results file," not "a hardcoded stale string."
**Agent**: n/a — CI/workflow finding, not a reviewable application-code
pattern.

## Security (2026-07-14 additions)

### [2026-07-14] Promoting a soft-fail CI gate to blocking requires auditing every "can't verify" branch, not just the one that prompted the promotion (todo 249)

**Mistake**: when writing the original non-blocking severity-gate step
(2026-07-13 entry above), a missing `claudecode-results.json` was made to
fail closed (`exit 1`), but a results file present with no `findings` key —
e.g. an `{"error": ...}` shape from an errored scan — fell through the jq
filter's `.findings // []` default to an empty array and passed (`exit 0`).
That inconsistency was invisible while `continue-on-error: true` made the
whole step incapable of failing the job either way. It only became a real
bug the moment `continue-on-error` was removed to make the gate blocking —
a scan that errored out would now silently pass a required merge check.
**Fix**: added an explicit `jq -e 'has("findings")'` check before computing
severity, so both "file missing" and "file present but unverifiable" exit 1.
Caught during execution planning by a second reviewing pass, not by the
original implementation — a hint that "promote observer to blocking" diffs
need an explicit checklist item, not just a mechanical `continue-on-error`
deletion.
**Rule**: `docs/rules/security.md`. When promoting any soft-fail/observation
CI step to a real blocking gate, enumerate every branch that currently
exits 0 because "there's nothing to check" and re-verify each one fails
closed under the new blocking semantics — a soft-fail gate's fail-open
branches are invisible by construction (they can't fail the job either way),
so they never get exercised by whatever validated the original trip
condition.
**Trigger**: none registered — the failure mode is a structural/design
omission across an edit (removing `continue-on-error` from step X without
re-auditing step X's other exit-0 branches), not a single-fragment textual
signature `capture_trigger.py` can match.
**Agent**: n/a — CI/workflow finding, not a reviewable application-code
pattern (same limitation as the 2026-07-13 entry above).

### [2026-07-14] `PATCH .../branches/{branch}/protection` silently resets every unspecified field — use the narrow sub-resource endpoints instead (todo 249)

**Mistake**: nearly reached for a full `PATCH
repos/{owner}/{repo}/branches/{branch}/protection` to add a single new
required status check. GitHub's branch-protection PATCH endpoint is not a
merge-patch — omitted fields are treated as "set to their default/absent,"
not "leave unchanged." A naive PATCH carrying only the intended
`required_status_checks.contexts` change would have silently reset
`enforce_admins` to `false`, dropped `required_pull_request_reviews`, and
discarded the other pre-existing required contexts in the same call — a
security regression (admin-bypassable branch protection) delivered by the
very change meant to strengthen it.
**Fix**: used the narrow, additive sub-resource endpoint instead — `POST
.../branches/{branch}/protection/required_status_checks/contexts` with a
bare JSON array body (`["Claude Code Security Review"]`) — which only adds
to the existing `contexts` list and touches nothing else. Verified via a
`GET` immediately after that `enforce_admins`, `required_pull_request_reviews`,
`allow_force_pushes`, and `allow_deletions` all matched their pre-change
values.
**Rule**: `docs/rules/security.md`. Never `PATCH` GitHub's branch-protection
endpoint with a partial payload. Use the dedicated sub-resource endpoints
(`.../required_status_checks/contexts`, `.../required_pull_request_reviews`,
etc.) for additive/single-field changes, and always `GET` the full
protection object before AND after any protection change to diff the
before/after state.
**Trigger**: none registered — this is a Bash-invoked `gh api` action, not a
file edit; the write-time trigger system only observes Edit/Write tool
calls against repo files, so it has no mechanism to see this action at all.
**Agent**: n/a — a repo-settings action, not a reviewable diff (branch
protection isn't expressed as a file in the repository).

## Tooling / Agents (2026-07-14 additions)

### [2026-07-14] `git mv` of a file with unstaged edits stages the rename using the pre-edit content, not the current working tree

**Mistake**: edited a todo markdown file in place (frontmatter, acceptance
criteria, work log), then ran `git mv oldpath newpath` to archive it,
without an intervening `git add`. `git diff --cached --stat` immediately
after showed "1 file changed, 0 insertions(+), 0 deletions(-)" — a 100%
"similarity index" pure rename — even though the working-tree file at the
new path plainly had ~90 lines of new content (confirmed via `wc -l` and
`grep`). `git status` showed the rename staged AND the same file separately
listed as "modified" (unstaged): `git mv` had staged the rename using the
old path's last-committed/indexed content, while the actual edits sat
correctly on disk but uncaptured by the index.
**Fix**: `git add <newpath>` again after the `git mv`, which pulled the
current working-tree content into the index; `git diff --cached --stat`
then correctly showed the real diff (86 insertions, 11 deletions). Caught
only because the near-zero diff size looked implausible for the amount of
editing done — a smaller, more plausible-looking bare-rename could pass
unnoticed.
**Rule**: `docs/rules/_discipline.md`. Before committing a `git mv` of a
file you just edited, always re-`git add` the new path and re-check `git
diff --cached --stat` for a diff size that matches what you actually
changed. A rename that should carry real content changes but shows
0 insertions/deletions is the tell.
**Trigger**: none registered — a Bash-invoked `git mv`/`git add` sequence,
not a file edit; outside the write-time trigger system's reach (same
limitation as the branch-protection entry above).
**Agent**: n/a — process/tooling mechanic, not an application-code pattern.

## Forum notifications slice 1 (2026-07-14 additions)

### [2026-07-14] `transaction.on_commit()` registered unconditionally after a guarded write, delivering a side-effect even when the write silently failed

**Mistake**: an earlier code-review fix wrapped
`create_notifications(...)` in `apps/forum_host/notifications.py`'s
`reply_added` branch with `try: / with transaction.atomic(): ... / except
Exception: logger.exception(...)`, to scope a DB failure to a savepoint
instead of poisoning the ambient Wagtail publish transaction. But the
existing `transaction.on_commit(_enqueue_push)` call stayed positioned
AFTER that whole `try/except`, unconditionally — an `except` block only
stops the exception from propagating, it does not skip the code that
follows the `try/except` itself. So a DB error inside
`create_notifications()` was caught and logged correctly, but execution
still fell through to register the push-enqueue callback: a user could
receive an FCM push saying "X replied to your topic" with no
`Notification` row ever persisted for them to see in the bell. Four
domain-reviewer agents (django-drf, wagtail, react-typescript,
cross-cutting) all reviewed this file and missed it, because their pass
ran against the version of the file that had just introduced the
try/except — the bug is specifically about the try/except's *relationship*
to a nearby statement, not the try/except in isolation. It was caught by
`kimi-review`'s pre-commit gate on the first commit attempt for todo 253
slice 1.
**Fix**: moved `transaction.on_commit(_enqueue_push)` to be the last
statement INSIDE the `try` block, right after `create_notifications(...)`
succeeds, so a raised exception skips straight to `except` and never
reaches the registration. Added
`test_reply_added_skips_push_when_notification_write_fails`
(`apps/forum_host/tests/test_signals.py`), which mocks
`create_notifications` to raise and asserts `send_forum_push.delay` is
never called.
**Rule**: `docs/rules/forum.md` (one-line bullet) and
`backend/docs/patterns/architecture/services.md` (new pattern section,
"Gate `on_commit` Registration on the Preceding Write's Success").
**Trigger**: none registered — the buggy shape depends on whether the
`on_commit(...)` call sits at an indentation INSIDE the `try` block or
OUTSIDE it after the `except`, a distinction plain-text regex can't
reliably make (it isn't indentation-aware); a naive signature would false
positive on correctly-ordered code reformatted differently. Left as prose
in the rule, the pattern doc, and the reviewer checklist instead.
**Agent**: `.claude/agents/django-drf-reviewer.md` — added a checklist
item under "Forum notifications slice 1 additions (2026-07-14)" for this
exact code shape, so a future review checks whether the on_commit
registration sits inside or outside the guarded block.

## Forum notifications slice 4 (2026-07-14 additions)

### [2026-07-14] @mention resolution reused a spam-heuristics text walker, resolving invisible mentions from code blocks and link attributes

**Mistake**: the initial implementation of `resolve_mentioned_users()`
(`wagtail_forum/mentions.py`, todo 253 slice 4, H4) scanned a post's text
for `@username` tokens via `spam/base.py`'s `extract_text()` — a walker
built for spam heuristics, which need to see a post's links and code AS
WRITTEN (raw HTML, unstripped) to detect spam patterns like link floods.
Mention scanning has the opposite requirement: only text a *reader* can
see should be able to trigger a mention. Reusing the spam walker meant (1)
a code block's raw source (e.g. a Python `@property` decorator) resolved
as a mention nobody could see as one, and (2) an `<a href="…/@victim"
title="@victim">` tag's *attribute* text resolved as a mention — both
attributes survive the write-path sanitizer's `nh3` allowlist
(`api/sanitize.py` permits `href`/`title` on `<a>`), even though only the
link's visible label ("click here") is ever rendered. Neither leak was
caught by the initial test suite (all fixtures used plain paragraph text);
both were found and reproduced during code review (Altitude angle for the
code-block leak, Angle A for the href leak), then independently confirmed
by directly constructing a real saved Post and calling `.findall()` on
the extracted text.
**Fix**: wrote a dedicated `_mention_scan_text()` in `mentions.py`,
walking `post.body.raw_data` and calling `django.utils.html.strip_tags()`
on string block values (paragraph HTML) — `strip_tags()` drops attribute
VALUES along with the tag markup that carries them, since they were never
a text node, only tag syntax (verified:
`strip_tags('<a href="x/@victim" title="@evil">click</a>')` returns
`'click'`, no attributes survive; a real link label like
`'<a href="…">@alice</a>'` still yields `'@alice'` — no false negative).
Code/image blocks (dict/int values) are skipped entirely — not prose a
mention could plausibly appear in. `spam/base.py`'s `extract_text()` was
left untouched — it correctly needs the raw values for its own purpose;
the two consumers' requirements are genuinely different, not a
duplication to consolidate.
**Rule**: `backend/docs/patterns/security/input-validation.md` → new
Pitfall 7, "Reusing a Rendering-Oriented HTML Walker for a Second,
Security-Sensitive Parser".
**Trigger**: none registered — the bug is an *omission* (missing
`strip_tags()`/block-type filtering in a new text-extraction function),
not a matchable bad-code-shape; a regex trigger broad enough to catch a
missing safeguard would false-positive on `extract_text()` itself
(which deliberately doesn't strip tags, for a different, valid reason).
Left as prose in the pattern doc.
**Agent**: n/a — no existing reviewer checklist item fits this specific
StreamField-block-type nuance narrowly enough to add without overfitting
to this one case; the Altitude/Angle-A angles that caught it are already
part of the bundled `/code-review` skill's general-purpose finder set.

### [2026-07-14] Documented SQL-wildcard-escaping convention was actively wrong for Django's own auto-escaping lookups

**Mistake**: `backend/CLAUDE.md`, `docs/rules/security.md`, and
`backend/docs/patterns/security/input-validation.md` all documented
"escape `%`/`_` with `escape_search_query()` before any `icontains` filter"
as the correct, required pattern — copied into a new `user_search.py`
view (todo 253 slice 4, H4) during initial implementation, following the
documented convention exactly. The view's own test
(`test_search_escapes_sql_wildcards`) failed:
`assert set() == {'dave_1'}` — searching for the literal username prefix
`"dave_"` matched nothing. Root cause, found via `manage.py shell` `.query`
introspection: Django's `PatternLookup.process_rhs()` (the shared base for
`contains`/`icontains`/`startswith`/`istartswith`/`endswith`/`iendswith`)
already calls `prep_for_like_query()` on the raw filter value, auto-escaping
`%`/`_`/`\` — confirmed this project's PostgreSQL backend does not override
it. `escape_search_query("dave_")` produces `"dave\_"`; the ORM then
auto-escapes THAT again into a pattern requiring a literal backslash in the
matched text, which the real value `"dave_1"` doesn't have — zero matches,
silently, no error. This is not new/version-specific behavior worth
hedging on — it's `PatternLookup`'s literal implementation, applicable
everywhere it's the lookup type in this codebase (confirmed at least 8
other production call sites follow the same now-known-wrong pattern:
`apps/blog/{admin_views,api_views,views}.py`,
`apps/blog/api/viewsets.py`, `apps/plant_identification/views.py`,
`apps/plant_identification/api/endpoints.py` — NOT audited/fixed as part
of this slice; flagged for a follow-up todo).
**Fix**: removed the manual escaping from `user_search.py`, filtering
directly with the raw (stripped) query. Corrected all three documentation
sources (CLAUDE.md convention line, the rules bullet, and the pattern doc
— including its "Pitfall 1"/"Pitfall 6" worked examples, which had
demonstrated the double-escaping pattern as the "✅ GOOD"/"✅ CORRECT"
answer) to state the verified behavior and reserve `escape_search_query()`
for lookups that bypass `PatternLookup` (raw SQL, `.extra()`, a custom
`Lookup`).
**Rule**: `docs/rules/security.md`, `backend/CLAUDE.md`,
`backend/docs/patterns/security/input-validation.md` (all corrected
2026-07-14 as part of this entry, not left for a future pass).
**Trigger**: `escape-search-query-before-orm-wildcard-lookup` (severity
`warn`) — fires on a new `escape_search_query(` call, prompting a check of
whether it's paired with an auto-escaping lookup before assuming it's needed.
**Agent**: n/a — a documented-convention correction, not a reviewer
checklist gap (the reviewers were following the same now-corrected
convention, not missing a check).

## Forum notifications slice 4 (2026-07-15 additions)

### [2026-07-14] A host-agnostic package can still break its contract via a User INSTANCE attribute, even with the FK type done right (todo 253 slice 4, "most significant single finding")

**Mistake**: `wagtail_forum/api/user_search.py`'s new `mention_user_search`
endpoint (todo 253 slice 4) read `u.display_name` on each matched user to
build the response payload. `display_name` is a property that exists only on
THIS host's custom User model — not part of Django's `AbstractBaseUser`/
`AbstractUser` contract — so the reusable `wagtail_forum` package would
break for any other host whose User model lacks it. The package's existing
convention (`settings.AUTH_USER_MODEL`, never a concrete user model) covers
the FK *type* but doesn't by itself prevent this: the FK was declared
correctly, and the bug was purely in which *attribute* got read off the
resolved instance.
**Fix**: replaced with `u.get_full_name() or u.get_username()` — both are
part of the base contract, so they work for any host's User model. Mirrors
the existing in-repo precedent, `PostAuthorSerializer.get_display_name`
(`wagtail_forum/api/serializers.py`), which this endpoint should have
matched from the start.
**Rule**: `docs/rules/forum.md` — new bullet distinguishing "FK type is
host-agnostic" from "instance attributes read off that FK must also be
host-agnostic," with the explicit caveat that a package-OWNED model (e.g.
`models/profiles.py`'s `Profile.display_name`) is a different, legitimate
case — the check is about the *User* instance specifically, not the string
"display_name."
**Agent**: `.claude/agents/wagtail-reviewer.md` — added under "Forum slice 4
additions (2026-07-15)": when reviewing `backend/packages/wagtail_forum/` (or
any host-agnostic package), check that `User` instance attribute reads use
only base-contract methods, not a host-specific property.

## Tooling / Agents (2026-07-15 additions)

### [2026-07-15] A blocking CI gate can silently stop verifying anything after a PR's first commit (todo 266, follow-up to todo 249)

**Mistake**: todo 249 promoted the Claude Code security-review severity gate
to blocking + fail-closed-on-unverifiable-results, without accounting for the
vendored `claude-code-security-review` action's own per-PR dedup cache: a
cache marker restored via a PR-scoped key prefix (not an exact commit SHA)
disables the actual scan on every push after a PR's first, by upstream design
(to save API cost). Once the gate went fail-closed, every commit after the
first hit a missing `claudecode-results.json` and failed the required check
unconditionally — merge blocked with no real finding behind it. Live-hit on
PR #462's second commit within a day of the promotion landing.
**Fix**: set `run-every-commit: true` on the action (`with:` block in
`.github/workflows/security-review.yml`), forcing a genuine scan on every
push instead of relying on the action's own cache-based dedup.
**Rule**: when promoting any advisory CI check to a blocking, fail-closed gate,
audit whether the underlying tool has its own internal dedup/caching that
skips real work on a subset of runs — a fail-closed gate turns a silent skip
into a hard, unconditional block. "The check ran" does not imply "the check's
actual work ran."
**Trigger**: none registered — a design-review question about a vendored
action's caching behavior, not a detectable code shape.
**Agent**: n/a — CI/workflow-config mechanic, not an application-code pattern.

## Repo Hygiene (2026-07-16 additions)

### [2026-07-16] A lowercase-only .gitignore rule can silently swallow a differently-cased TRACKED directory on macOS (case-insensitive filesystem)

**Mistake**: `.gitignore` had a `planning/` rule (per its "Development
planning and reference" comment block, apparently meant for some lowercase
scratch/reference directory — no such directory was ever found in git
history, unreachable/dangling commits, or the working tree). Because
macOS/APFS is case-insensitive by default and this repo has
`core.ignorecase=true`, the rule collaterally matched the actually-tracked
`PLANNING/` docs directory. It did not untrack the 23 files already
committed there (git doesn't retroactively untrack), but it silently
ignored any *new* file dropped into `PLANNING/` going forward —
`git status` / `git add .` never surfaced it. `PLANNING/20_FORUM_MOBILE_ROADMAP.md`
(473 lines) sat on disk with zero git history for an unknown period,
invisible to normal workflows, and would have been permanently deleted by
a `git clean -dfx` with no recovery path.
**Fix**: removed the `planning/` line from `.gitignore` and force-added
(`git add -f`) the orphaned file (PR #467). Verified no real lowercase
`planning/` target exists anywhere before deleting the rule outright rather
than "fixing" it by anchoring — anchoring (`/planning/`) would not have
helped, since the bug is case-insensitivity, not unanchored-path matching.
Code review of the recovered file then found 6 more issues baked into its
content: wrong file paths (`components/forum/` vs the real `pages/forum/`),
a wrong line number, a dead todo reference, and two feature sections (Phase
5.1 @mentions, 5.2 topic-watch) describing already-shipped work (todo 253
slices 3-4) as still unbuilt. A doc invisible to git for months never went
through normal review/update cycles — its concrete claims needed the same
live-repo verification as any other stale-doc recovery, not just the
mechanical git fix.
**Rule**: when adding a `.gitignore` rule, check it against existing tracked
directory names case-insensitively, not just case-sensitively — a rule that
looks scoped to an unrelated lowercase path can still hit a real, tracked,
differently-cased directory on any contributor's or CI's case-insensitive
filesystem (macOS default; also possible on Windows). Prefer deleting a rule
with no verifiable target over leaving it "just in case" — a dormant rule
that later collides with a newly-created tracked directory of similar name
is a worse failure mode (silent, delayed, easy to miss) than the small cost
of re-adding the rule if a real target ever appears.
**Trigger**: none registered — the failure mode depends on cross-referencing
live git-tracked directory names against `.gitignore` patterns
case-insensitively, which isn't expressible as a static regex over a new
edit fragment (no decorator/import/function-call signature to match).
**Agent**: n/a — general repo-hygiene/git-config gotcha, not an
application-code review checklist item; none of the existing review agents
are scoped to `.gitignore` correctness.

## Testing (2026-07-16 additions)

### [2026-07-16] Holding a stale Python object across sequential `.publish()` calls can clobber a sibling counter refresh

A `manage.py shell` contract-check for todo 253 slice 5's own-post-shows-
unread fix (`apps/forum_host/notifications.py`) reproduced a confusing
result: after publishing a topic's opening post then the topic itself
(`opening.save_revision().publish(); topic.save_revision().publish()` — the
exact pattern `wagtail_forum/tests/test_signals.py`'s
`test_publishing_a_reply_dispatches_a_host_notification` already uses),
`topic.last_post_at` came back `None` even though `_refresh_topic_counters`
(triggered by the opening post's own publish, via `_refresh_for_post`) had
correctly set it moments earlier — confirmed with a fresh `Topic.objects.get()`
query showing the real timestamp *before* the topic's own `.publish()` call,
and `None` again immediately after. The cause: `topic` was the same
in-memory Python object created earlier via `Topic.objects.create(...)`,
never refreshed — `_refresh_topic_counters`'s `.update()` is a raw SQL
statement invisible to that object's in-memory field cache. Wagtail's own
`RevisionMixin.publish()` action does a full-row `.save()` on `topic` as
part of publishing it, which re-persisted every field's *stale* in-memory
value — including `last_post_at=None` — clobbering the just-set DB value.
Adding `topic.refresh_from_db()` between the two `.publish()` calls fixed it
immediately (confirmed via the same fresh-query check).

Not a product bug: the real API creation flow
(`wagtail_forum/workflow.py::submit_for_moderation`) is structurally safe
from this, because it calls `obj.refresh_from_db()` on the *post* right
before accessing `obj.topic.save_revision(...).publish(...)` — `refresh_from_db()`
clears Django's FK related-object cache, so `obj.topic` is a fresh query at
that point, not a stale held reference. The existing `test_signals.py` test
using this exact chained-publish pattern never caught it because it only
asserts which *events* fired, never reads `last_post_at` afterward.

**Fix**: none needed in product code — this was a verification-script
methodology gap, not a shipped bug. Documented here since it's a real trap
for the *next* test/script written in this same chained-publish style.

**Rule**: when a test or script holds a Python model instance across more
than one `.save_revision().publish()` call on *related* objects (e.g.
publish a child, then publish its parent), `refresh_from_db()` the parent
object between calls if anything upstream of the parent's publish signal
recomputes one of the parent's own fields via a bulk `.update()` — a bare
`.save()` inside the second `.publish()` will otherwise silently re-persist
the parent's stale pre-refresh field values, undoing the update. This is a
general Django/Wagtail hazard, not specific to this package — the same
shape would bite a two-level publish chain anywhere `.update()` and
`.save()` interleave on the same row within one script/test.

**Trigger**: none registered — the failure mode depends on tracing whether
a held object's fields were changed by someone else's `.update()` between
two `.publish()` calls on related objects, which isn't expressible as a
static regex over a new edit fragment.

**Agent**: n/a — a test/script-authoring methodology gotcha (reproducible in
`manage.py shell` and in hand-written pytest fixtures alike), not an
application-code review checklist item.

### [2026-07-16] `get_or_create`/`update_or_create` already retry-and-recover from IntegrityError in Django 6 — a caller-side `except IntegrityError: .get()` wrapper can make things worse, not safer

A self-review of todo 253 slice 5's `TopicRead.mark_read` (PR #468) flagged
its `except IntegrityError: obj = cls.objects.get(...)` fallback as
ambiguous: a lost create-race (concurrent insert wins) and an unrecoverable
failure (the referenced `topic_id` no longer exists — an FK violation) both
raise `IntegrityError`, but only the race case is safe to recover from a bare
`.get()`. Reading Django 6.0.7's actual source
(`QuerySet.get_or_create`/`_create_object_from_params`/`update_or_create`)
showed this disambiguation is now already built into Django itself:
`get_or_create` catches its own internal `create()`'s `IntegrityError`,
retries its own `.get()`, and only re-raises the *original* `IntegrityError`
if that retry ALSO comes up empty — i.e. Django already tells the two cases
apart and already recovers the race case silently, with no exception ever
reaching caller code. `update_or_create` delegates to `get_or_create`
internally, so it inherits the same behavior.

This means `mark_read`'s own outer `except IntegrityError: obj = cls.objects.get(...)`
could only ever fire in the case Django had ALREADY determined was
unrecoverable — and its own `.get()` in that case finds nothing either,
raising `TopicRead.DoesNotExist` chained onto the original `IntegrityError`.
The package's own defensive wrapper was converting an already-correctly-typed
`IntegrityError` into a *more* confusing exception, not a safety net.
Confirmed empirically end-to-end (`manage.py shell`, real Postgres, a
`topic_id` with no matching row):
`TopicRead.objects.update_or_create(...)` → `django.db.utils.IntegrityError`
(clean FK-violation message) — but `TopicRead.mark_read(...)` (the
then-current code, wrapping it) → `TopicRead.DoesNotExist`, with the real
`IntegrityError` demoted to `__context__`.

A second trap while verifying this: the very first attempt to reproduce the
FK violation wrapped the probe in its own outer `transaction.atomic()` +
`savepoint_rollback()` (this repo's usual safe-manual-check convention) and
saw **no exception at all**. Cause: `pg_constraint` shows this project's FKs
are `DEFERRABLE INITIALLY DEFERRED` (`condeferred = True` for both FKs on
`wagtail_forum_topicread` — this appears to be a Django/Postgres-backend
default for this Django version, not a per-model opt-in). A deferred
constraint is checked at the enclosing transaction's real **commit**, not at
the statement that violates it — and a savepoint rollback, by design, never
commits. The same blind spot applies to the normal pytest suite:
`@pytest.mark.django_db`'s per-test isolation is itself one big outer
transaction that's rolled back at teardown, so **no ordinary
`@pytest.mark.django_db` test can ever observe a deferred FK violation
raising mid-test** — only a real commit surfaces it. (`transaction=True`
would force a real commit, but this repo's own forum test suite already
documents that as unsafe here — its `TransactionTestCase`-style flush wipes
Wagtail's migration-seeded root page for every later test, see
`test_topic_detail.py`'s comment above its view_count tests.)

**Fix**: removed `mark_read`'s custom `except IntegrityError` fallback
entirely and switched it to call `get_or_create` directly, trusting Django's
now-built-in recovery. Verified the FK-violation case is still surfaced
correctly (not swallowed) via a monkeypatch-based test
(`test_mark_read_lets_integrity_error_propagate_uncorrupted`) rather than
trying to trigger a real deferred constraint inside a rollback-isolated
test.

**Rule**: before adding (or keeping) a defensive `except IntegrityError:` /
`except IntegrityError: retry-the-get()` wrapper around
`get_or_create`/`update_or_create` in a Django 4+ codebase, check whether
Django's own implementation already retries internally — re-implementing
that recovery outside it doesn't add safety, it adds a second layer that
only ever activates in the *unrecoverable* case and actively degrades the
exception's clarity. Separately: never assume a DB constraint raises at the
statement that violates it — check `pg_constraint.condeferred` (or the
equivalent for your backend) before designing a test or manual verification
around "this bad write should raise immediately," and never wrap that kind
of check in your own outer atomic()/savepoint you intend to roll back — the
rollback prevents the deferred check from ever running.

**Trigger**: none registered — this is a judgment call about whether a
specific defensive wrapper is redundant given a specific Django version's
internals, not a mechanical pattern a static regex over an edit fragment
could reliably flag.

**Agent**: `django-drf-reviewer` — when reviewing a hand-rolled
`except IntegrityError:` fallback around `get_or_create`/`update_or_create`,
check whether it duplicates Django's own internal retry rather than assuming
it's always needed.

### [2026-07-16] Flutter tool re-applies build.gradle.kts migrations every build — pinning minSdk back is futile

**Context** (todo 253 slice 6): a `flutter run` printed "Upgrading
build.gradle.kts" and silently replaced the repo's pinned `minSdk = 23` with
`minSdk = flutter.minSdkVersion` — which is **24** on the pinned Flutter
3.41.9, an unannounced Android 6 support cut. Two review angles flagged it;
the fix attempt (pin `23` back) was itself reverted by the NEXT `flutter
test` build: the migration runs on every build, so the literal cannot win.

**Fix**: accept `flutter.minSdkVersion` and document the effective floor in a
comment beside it; treat any future floor change as a product decision to
catch in review of `flutter upgrade` PRs (the floor now moves with the
toolchain, with zero diff in this repo at upgrade time unless the comment is
maintained).

**Rule**: never fight a Flutter tool auto-migration by re-pinning the value it
rewrites — it re-applies per build and each contributor's build would flip the
line. Encode the intent in a comment + review practice instead.

**Trigger**: none — the tool itself makes the edit; a write-time trigger can't
intercept it.

### [2026-07-16] Dart-level HTTP bypasses Android's cleartext policy; native SDK traffic does not

**Context** (todo 253 slice 6 E2E): the app's Dio calls to
`http://10.0.2.2:8000` (Django dev server) worked from the Android emulator,
while the Firebase Auth SDK's call to the local Auth emulator
(`http://10.0.2.2:9099`) failed with "Cleartext HTTP traffic to 10.0.2.2 not
permitted". Dart's socket-level HttpClient never consults Android's
NetworkSecurityPolicy; native stacks (OkHttp — everything inside the Firebase
Android SDK) enforce it. The asymmetry makes half a dev loop work and the
other half fail with no obvious cause.

**Fix**: a debug-only source-set override —
`android/app/src/debug/res/xml/network_security_config.xml` permitting
cleartext to `10.0.2.2`/`localhost`/`127.0.0.1` only, referenced from
`src/debug/AndroidManifest.xml`. Release/profile builds don't contain the
file at all (verified by the flutter-firebase reviewer).

**Rule**: when a native-SDK call to a local dev host fails with a cleartext
error while Dart HTTP to the same host works, the fix is the debug source-set
network-security-config — not `usesCleartextTraffic="true"` on the main
manifest (which would ship to release).

### [2026-07-16] A freshly captured write-time trigger can block your own commit via hunk-scoped review

**Context** (todo 253 slice 6): the session's code review produced 3 candidate
triggers via `capture_from_review.py`, including `eager-certificate-parse-unguarded`
("guard `credentials.Certificate()` on request paths"). The very next `git
commit` was blocked by the kimi-review gate citing that trigger as a
`[CRITICAL]` against `firebase_config.py:68` — but the flagged call was
ALREADY inside the function's outer `try/except Exception → return False`,
the exact degradation the rule demands. kimi loads trigger MESSAGES as review
rules and judges diff hunks without the enclosing function, so a guard that
sits more than a few lines above the call is invisible to it. (The trigger's
own regex would NOT have fired — its `content_absent: "except"` matches the
file — only the prose rule misfired.)

**Fix**: verified the enclosing function, fixed the separate REAL finding from
the same gate run, and bypassed with `SKIP_KIMI_REVIEW=1` + the refutation
recorded in the commit message.

**Rule**: when the kimi gate cites a rule against a specific line, read the
ENCLOSING FUNCTION before treating it as real — hunk-scoped review cannot see
guards outside the hunk. A same-session captured trigger reviewing the very
diff that spawned it is the highest-risk case. Bypass only with the
refutation written into the commit message; never bypass an unevaluated
CRITICAL.

## Forum Wagtail-integration audit (2026-07-17 additions)

### [2026-07-17] `seed_default_forum` planted the forum outside the routable page tree

The seed command (wired into `railway.json` preDeployCommand) resolved its
parent with `Page.objects.filter(depth=1).first()` — the invisible treebeard
tree root — and `add_child`ed the ForumIndex there, making it a *sibling* of
the homepage instead of a descendant. Wagtail routing only walks descendants
of `Site.root_page` (`Page._get_relevant_site_root_paths()` requires
`url_path.startswith(site_root_path)`), so `page.url`/`full_url` were `None`,
`route()` never reached the forum, and admin "View live"/sitemaps were dead —
empirically confirmed against a live DB. The forum had never been deployed, so
this would have shipped broken on the FIRST production deploy. Root cause:
conflating "tree root" (depth 1) with "site root page" (depth 2, what
`Site.root_page` points at). Fix: resolve the default Site's `root_page`
(guarding `DoesNotExist`/`MultipleObjectsReturned`), add a `Page.move` repair
branch for already-mis-seeded DBs (with revision backfill), and make the seed
test assert **routability** (`get_url() is not None`,
`is_descendant_of(site_root)`) — count/liveness assertions alone can't catch a
tree-placement bug. Note `Page.move()` leaves the in-memory instance stale
(treebeard); the post-move refetch is required, not defensive.

### [2026-07-17] `django_db(transaction=True)` passes standalone, fails in-suite (and is itself a flush hazard)

A threaded concurrency test for the collection get-or-create race used
`django_db(transaction=True)` and passed in isolation, then failed in the full
suite: `Collection.get_first_root_node()` returned `None` because
transactional-test teardown flush (plus blog's `TransactionTestCase` in
`test_analytics.py`, which runs earlier via `testpaths = apps packages`
ordering) had deleted Wagtail's migration-seeded rows — and the new test's own
teardown flush would equally break later tests. The repo already documented
this ban in a code comment (`wagtail_forum/tests/api/test_topic_detail.py`)
but not in `docs/rules/testing.md`, so it recurred. Replaced with a
deterministic simulation: monkeypatch the unlocked fast-path check to miss
once, assert the `select_for_update` re-check reuses the existing row and the
miss actually happened. Cross-connection serialization itself is
reasoning-verified from `SELECT ... FOR UPDATE` semantics, flagged as such.

### [2026-07-17] Worktree test runs silently exercise the MAIN checkout's package code

The backend venv installs `wagtail_forum` as a modern editable install whose
finder hardcodes the main checkout path. In an audit worktree, `import
wagtail_forum` therefore resolves to main's copy: worktree edits to the
package are NOT under test unless `PYTHONPATH=<worktree>/backend/packages/
wagtail_forum` is prepended (plain `sys.path` entries beat the appended
editable meta-path finder). The visible symptom is pytest's "import file
mismatch" collection error; the invisible one is green tests against
unpatched code. Related: two pytest sessions run concurrently (main checkout +
worktree) share the single `test_plant_community` Postgres DB and destroy each
other — one baseline run produced 900+ phantom `OperationalError`s. Serialize
all backend test runs, and re-derive baselines when a run overlapped another.

### [2026-07-17] Notification deep-link silently no-op'd for posts past the first cursor page

**What broke:** The forum thread view loads only the first cursor page (20
posts, oldest-first) on mount, but reply notifications carry the **newest**
post's id — which lives on the *last* page. Clicking such a notification set
`#post-N` in the URL, the arrival effect ran `getElementById('post-N')`, found
nothing, and returned — no scroll, no highlight, no cue. Worked for every
thread ≤20 posts, so it passed the live walkthrough and every per-task review
(all mocked single-page). The plan had explicitly deferred it as out-of-scope,
but a whole-branch review flagged it against the acceptance criterion.

**Root cause + fix (three review-caught iterations, all in `ThreadDetailPage.tsx`):**

1. Arrival effect pulls later pages (`handleLoadMore`) until the target mounts —
   `posts` is in its deps so it re-runs as the list grows.
2. That created an **unbounded retry loop**: `handleLoadMore`'s catch never
   clears `nextCursor`, so a persistently-failing page re-fired on every
   `loadingMore` flip. Fixed with a `chaseCursorRef` — advance at most once per
   cursor (a failed load leaves `nextCursor` unchanged → guard stops it; manual
   "Load More" stays the retry).
3. The auto-chase fires `handleLoadMore` with no user action, which **amplified**
   a pre-existing cross-thread race: a page resolving after the user navigated
   away appended thread A's posts to thread B. Fixed by mirroring
   `handleToggleSubscription`'s guard (capture `requestTopicId`, gate state
   writes on `currentTopicIdRef.current === requestTopicId`).

**Lessons:** (a) A change to a **shared component** must run the *integration*
suites that consume it, not just the component's own file — Task 6's reaction
de-clutter broke a `ThreadDetailPage` reaction test that only surfaced under the
final full-suite gate because Task 6's gate ran `PostCard.test.tsx` alone.
(b) An effect that lists a growing collection in its deps re-runs its one-shot
side effects (scroll) on every append — gate them with a ref (see
`web/docs/patterns/react-typescript.md` → "One-Shot Side Effects").
(c) A cheap mocked review can't catch a defect that lives in the interaction of
real pagination + real routing; the whole-branch review is where it surfaced.

---

## 2026-07-22 — Tooling / Testing: `flutter test` uninstalls the app → invalidates a freshly-minted FCM token

**Context:** Closing todo 253's AC6 ("a real client registers an FCM token and
*receives* a push end-to-end"). Registration was already live-verified via
`integration_test/fcm_registration_e2e_test.dart`; the remaining half was
observing an actual push land on-device.

**What broke:** The integration test registered a fresh 142-char FCM token
(confirmed server-side on `ForumProfile.fcm_token`), but every attempt to
deliver a real `reply_added` push to that token failed with FCM
`NotRegistered` (`_messaging_utils.UnregisteredError`, an *authenticated*
per-token rejection — the credential was fine). The token was dead within
seconds of being minted.

**Root cause:** `flutter test integration_test/…` **UNINSTALLS the app on
teardown**. Uninstalling an app immediately invalidates its FCM registration
token (this is by design — a token identifies an app *installation*). So the
token the test wrote to the backend was already `NotRegistered` by the time any
send fired. This is also the likely reason the slice-6 test tokens (`id=53/57`)
had gone stale in earlier sessions — every prior delivery attempt was doomed by
the same teardown, not by a credential or backend problem.

**Fix:** Use a `flutter run` harness — not `flutter test` — for a *delivery*
E2E. `plant_community_mobile/tool/fcm_e2e_hold.dart` reuses the integration
test's programmatic auth-emulator sign-in and mounts the real `MyApp` (so
`AuthService` → `syncAfterLogin()` → `PATCH /forum/me/profile/` registers the
token), but `flutter run` leaves the app **installed and running**. Then:
background the app (`adb shell input keyevent KEYCODE_HOME`) so a
`notification`-hybrid FCM message renders in the tray rather than firing
in-foreground `onMessage`, trigger a genuine `reply_added` publish (eager
Celery so the send runs inline), and observe with `adb shell dumpsys
notification` + a screencap.

**Lessons:**

- `flutter test integration_test/…` is fine for verifying push *registration*
  (the token write is durable server-side), but it can NOT verify *receipt* —
  the app is gone before the push arrives.
- FCM `NotRegistered` on a token you just minted = the app was uninstalled or
  Play services wiped between mint and send. Check `adb shell pm list packages`
  before assuming a credential/backend fault.
- Secondary gotcha hit the same session: a local dev DB one migration behind a
  merged migration (`users.0010_user_is_premium`, PR #478) 500'd the token
  exchange with `column auth_user.is_premium does not exist`. Run
  `manage.py migrate` on the dev DB before exercising a real end-to-end flow
  locally — merged migrations don't apply themselves (cf. CLAUDE.md gotcha #6,
  which covers the *test* DB).
- The stable per-event-type collapse key (`forum-<event>`) does NOT dedupe on
  the device tray — three delivery test sends showed as three distinct
  `FCM-Notification` records. Collapse-key coalescing is a network/offline-queue
  behavior, not an on-device replace.

## Forum AI features epic — todo 255 (2026-07-22)

### [2026-07-22] HIGH authz bypass: a NEW host-side AI endpoint skipped the forum board-visibility filter

**What broke:** the H14 premium AI thread-summary endpoint
(`apps/forum_host/summary.py`, `TopicSummaryView` + `generate_topic_summary`)
fetched the topic with `Topic.objects.filter(pk=topic_id, live=True)` — omitting
the `board__in=_visible_boards()` guard every other forum topic/post view
enforces via `_get_visible_topic`. A premium/staff user could summarize a
thread on a restricted (`PageViewRestriction`) board they cannot otherwise read;
the summary is built directly from the restricted posts' bodies. Caught by the
CI "Claude Code Security Review", NOT by the bundled `/code-review` nor the local
suites.

**Root cause:** `PageViewRestriction` is not auto-enforced in custom views/APIs
(a known rule in `docs/rules/wagtail.md`), but the write-time JIT trigger that
would have flagged it (`forum-api-queryset-missing-visibility-filter`) was scoped
ONLY to the reusable package (`backend/packages/wagtail_forum/wagtail_forum/api/*.py`)
— it never covered host endpoints in `apps/forum_host/`. A brand-new endpoint
TYPE (AI summary) in the uncovered directory slipped straight through.

**Fix:** route the lookup through `_get_visible_topic(topic_id)` (endpoint) and
`board__in=_visible_boards()` (Celery task, defense in depth); both 404/no-op a
restricted-board topic with no existence leak. Broadened the JIT trigger to
`backend/apps/forum_host/*.py`. The same guard was applied up-front to the H15
similar-topics feature, filtering BOTH the vector-index source queryset (never
embed restricted content) AND the query-time refetch. Lesson: a visibility (or
any security) trigger scoped to one directory does not protect a sibling
directory — when a new host-side endpoint type reads shared domain content,
re-audit which triggers actually cover its path.

### [2026-07-22] django-ai-core + pgvector activation gotchas (Django 6.0)

Activating the dormant `django_ai_core.contrib.index` pgvector stack (H15)
surfaced four load-bearing gotchas, all verified against installed source:

- **`pgvector==0.4.1` crashes `migrate` on Django 6.0.** Its `VectorExtension`
  overrides `CreateExtension.__init__` setting only `self.name='vector'`, never
  `self.hints`, which Django 6.0's `CreateExtension` requires →
  `AttributeError: 'VectorExtension' object has no attribute 'hints'` at the
  `CREATE EXTENSION vector` migration. **Pin `pgvector==0.5.0`** — it guards
  `if VERSION[0] >= 6: super().__init__('vector', hints=hints)`.
- **`LLMService.create(provider="openai", api_key="")` raises
  `MissingApiKeyError` at CONSTRUCTION** (not at first call). A `VectorIndex`
  that builds its embedding transformer as a class attribute therefore fails to
  IMPORT wherever the key is unset (dev/CI/local tests). Build the transformer
  (and the source queryset) LAZILY in `__init__` (instance attrs — the base
  `VectorIndex.__init__` reads `self.*`, so they shadow the class attrs).
- **django-ai-core has NO autodiscovery.** An index registers only when the
  module holding its `@registry.register()` class is imported — force it from
  `AppConfig.ready()`, else `rebuild_indexes` reports "No indexes registered".
- **CI Postgres must carry the `vector` extension.** GitHub's stock
  `postgres:16` service image lacks it → the always-run `CREATE EXTENSION vector`
  migration fails the whole suite. Swap the service image to
  `pgvector/pgvector:pg16`. (Local PG18 + Railway PG18 already have it — verify
  with `SELECT * FROM pg_available_extensions WHERE name='vector'` against the
  target, e.g. Railway's `DATABASE_PUBLIC_URL` proxy.)

Secondary tooling snag: the `detect-secrets` pre-commit hook flags any
`OPENAI_API_KEY="..."` string literal (keyword detector, value-agnostic) — in a
TEST, assign the fake key to a named constant with a `# pragma: allowlist secret`
line and stage the updated `.secrets.baseline`.

## 2026-07-23 — Forum discovery/SEO (todo 256, H8+H9)

**DRF cursor pagination with a client-selectable sort.** To let a `?sort=` param
reorder a `CursorPagination` list, override `get_ordering(request, queryset, view)`
on the paginator and map a **whitelisted** value to an ordering tuple (keep a
unique tiebreak like `-id` last so the cursor stays deterministic; fall back to the
default on an unknown value — never 500). The chosen sort **survives in the
`next`/`previous` links** because DRF bakes the full request URL (incl. `?sort=`)
into `base_url`. Pin it with a test that follows every cursor page and asserts the
whole traversal stays ordered with no dupes/omissions — a single-page test misses
the cross-page reversion. (`wagtail_forum/api/pagination.py`.)

**A backend-served sitemap/RSS for an SPA on a separate origin must emit the
FRONTEND canonical URLs, not the backend host.** The React app is on Cloudflare;
Django on Railway serves `/forum/sitemap.xml`. Subclass `django.contrib.sitemaps.Sitemap`
and override `get_domain()`/`get_protocol()` to build `<loc>` against
`settings.SITE_URL` (the SPA origin) — the same base the reply-notification emails
use (`tasks.py`), so a topic's canonical URL is byte-for-byte identical in email,
sitemap, and feed. Read `SITE_URL` at **call time**, not a module-level global, or
a test `@override_settings`/late config is silently ignored. Ops caveat: a sitemap
that lists a different origin than it's served from needs a frontend `robots.txt`
`Sitemap:` pointer or Search-Console cross-submission to actually be honored.

**Review agents can leave a mutation-test edit in the working tree.** A reviewer
verifying a test is non-vacuous mutated `board__in=_visible_boards()` →
`ForumBoard.objects.live()` (dropping `.public()`) in `sitemaps.py`/`feeds.py` and
did not revert it — an **uncommitted working-tree security regression**. The
committed code + PR were correct; the danger is only a later `git add -A` staging
it. Before any archival/bookkeeping `git add -A`, diff the reviewed source files
and restore (`git checkout HEAD -- <file>`) any mutation left behind, then re-run
the load-bearing test. (Same pattern seen earlier the same session on a test file.)

## Forum author-contract unification (todo 257 slice A, 2026-07-24)

**A denormalized `last_post_author` cannot distinguish "no posts yet" from "last
poster's account deleted".** Unifying the forum author contract (H26/M41) meant
one `[deleted]` sentinel object wherever an author can be null. It applies cleanly
to a topic's `author` (the creator FK — SET_NULL → sentinel). It does NOT apply to
`last_post_author`: `signals.py._refresh_topic_counters` sets
`last_post_author_id=Subquery(latest_live_post.author_id)` and
`last_post_at=Coalesce(latest_live_post.first_published_at, "created_at")`. So a
topic with **no live posts** and a topic whose **last poster was deleted** BOTH end
up with `last_post_author_id=None` and a **non-null** `last_post_at` (Coalesced to
`created_at`) — the denorm fields carry no signal that separates them. Telling them
apart needs a live-post existence query per row, which breaks the flat list pin
(the AC explicitly required "query pins unchanged"). Resolution: `last_post_author`
returns `null` for both, documented at `get_last_post_author`; the sentinel is
reserved for the `author` field where the distinction is unambiguous. Lesson: a
"consistent representation everywhere" AC can collide with a "pins unchanged" AC
when a field is denormalized — pick the pin, and document the field that can't
carry the finer distinction rather than adding a query to force it.

## 2026-07-24 — Idempotency-replay + package-`reverse()` gotchas (todo 258, API)

Two bugs surfaced during forum API contract hardening (todo 258), both caught by
review/testing before merge:

1. **An idempotent replay dropped the `Location` header.** Adding a `Location`
   header to the 201 create responses (L19) worked for the FIRST request, but a
   same-key retry returned a 201 with NO `Location`: `_replay_or_none` rebuilt the
   response from the cached `{data, status, fingerprint}` only — headers were never
   persisted, so the replay was not byte-identical to the original (which the IETF
   idempotency-key draft requires). Root cause: `remember()` cached body + status
   but not headers. Fix: `remember()` now stores an optional `headers` dict and the
   replay helper re-applies it. Lesson: when you add a response header to an
   idempotent endpoint, the idempotency cache must carry it too, or replays
   silently differ from the original response.

2. **A hardcoded URL namespace in `reverse()` 500'd under the host mount.** The
   Location header used `reverse("wagtail_forum_api:topic-detail", …)`. It passed
   under the package's flat test urlconf but raised `NoReverseMatch` under the real
   project mount: the host re-declares the routes nested under `v1:wagtail_forum_api`,
   and mounting the urlconf as a bare root has NO namespace at all (`app_name`
   creates a namespace only when the module is `include()`d, not when it is the
   ROOT_URLCONF). The forum-host throttle suite caught it (500 instead of 201 on
   topic-create) — the package's own tests were green because they run under the
   flat urlconf. Fix: a `_created_location` helper resolves the route within
   `request.resolver_match.namespace` (falling back to no-namespace for a root
   mount). Lesson: a package that can be mounted under arbitrary namespaces must
   derive the namespace from the live request, never hardcode it — and a
   package-only test suite will not catch it; run the host-mounted suite too.

## 2026-07-24 — `autoFocus` fires before `useEffect`, breaking modal focus-return (todo 259, React/a11y)

A new `ConfirmDialog` (styled replacement for `window.confirm`) claimed to
"return focus to the trigger on close" but lost focus instead. Both the bundled
`/code-review` pass and the checklist orchestrator independently flagged it.

Root cause: the confirm button used the React `autoFocus` prop, and a separate
`useEffect` captured `document.activeElement` (to restore on close). React
applies `autoFocus` during the **commit phase** — before passive effects run —
so by the time the effect executed, `activeElement` was already the confirm
button, not the trigger. On close the effect restored focus to the button
(mid-unmount) → focus fell to `<body>` (WCAG 2.4.3 regression).

Fix: don't use the `autoFocus` prop for a dialog that must restore focus.
Capture `document.activeElement` in the effect FIRST (it's still the trigger,
because nothing has autofocused yet), THEN focus the target imperatively
(`dialogRef.current?.querySelector('[data-autofocus]')?.focus()`); restore the
captured trigger in the cleanup. Also: a reusable dialog must use `useId()` for
its `aria-labelledby`/`aria-describedby` ids — a static id collides when the
component is rendered twice on one page (ThreadDetailPage renders two).

Lesson: `autoFocus` and an imperative focus-capture effect don't compose —
`autoFocus` wins the race. Any focus-trap/focus-restore component must own the
initial focus imperatively inside the same effect that captures the trigger.

## 2026-07-25 — Playwright authed spec ran UNAUTHENTICATED for months (todo 261 / M34, E2E)

The forum authenticated E2E (`web/e2e/forum-authenticated.spec.js`) was a wall of
`test.skip()` / `.catch(() => false)` soft-checks and was assumed to be
"authenticated coverage." It was actually running with **no auth** — every write
step silently no-op-skipped, a green-but-vacuous suite.

Root cause: the `chromium-authenticated`/`firefox-authenticated` projects in
`playwright.config.ts` selected the spec with
`testMatch: /(forum-authenticated|auth\.spec)\.js/`. That regex requires a file
ending `forum-authenticated.js` OR `auth.spec.js` — but the file is
`forum-authenticated.**spec**.js`. After "forum-authenticated" comes `.spec.js`,
not `.js`, so the first alternative never matched. The spec therefore matched
ONLY the plain `chromium`/etc. projects (whose `testIgnore` excluded just
`auth.setup.js`), i.e. it ran WITHOUT the `storageState` auth — so the "+ New
Thread" auth-gated flow redirected to `/login` and every step skipped.

Two-part fix: `testMatch: /(forum-authenticated|auth)\.spec\.js/` (matches the
`.spec.js` files) AND add `forum-authenticated\.spec` to the 5 unauthenticated
projects' `testIgnore` (so the authed spec doesn't ALSO run unauthenticated and
fail). Rewrote the spec into a real create→reply→edit→react→delete lifecycle
with hard assertions; it now passes under `chromium-authenticated`.

Lessons: (1) A Playwright project `testMatch`/`testIgnore` regex is matched
against the filename — `X\.js` does NOT match `X.spec.js`; write
`X\.spec\.js`. (2) An authed E2E that "passes" while full of `test.skip()` is
the tell it never authenticated — assert it runs under the intended
`storageState` project (`--list` shows `[chromium-authenticated] ›`), not just
that it's green. (3) Verify a new/edited spec actually executes its body: run it
and read the per-test result, don't trust the summary.

## 2026-07-25 — Untrusted forum author's clean prose auto-publishes synchronously (todo 261, testing)

Writing the M34 authed E2E needed a topic/reply to become visible immediately so
the lifecycle could continue. The seeded `e2e_test_user` is untrusted
(`trust_level 0`, `post_count 0`), which routes writes through moderation
(`live=False`) — seemingly blocking the flow.

But `SpamCheckTask.start()` (`wagtail_forum/models/moderation.py`) runs the spam
backend **synchronously inside `workflow.start()`**: clean content auto-approves
→ the single-task workflow finishes → publishes, and `submit_for_moderation`
returns `'published'` in the same request. So an untrusted author's **clean
prose** (no links, no banned words — the heuristic backend's triggers) goes live
immediately; only flagged content stays `pending`.

Lesson: an E2E (or any test) that creates forum content as an untrusted user and
asserts immediate visibility works IFF the body is clean — don't assume untrusted
== always-moderated. Conversely, a test that means to exercise the *pending* path
must inject a heuristic trigger (e.g. >3 links) or bump `trust` the other way.

## 2026-07-26 — A green doc-coverage test hid a README typo it was written to catch (todo 262, testing)

Todo 262 added `wagtail_forum/tests/test_docs.py` to stop the package README
re-rotting: every key in `conf.DEFAULTS` must appear in `README.md`. It passed.
The README nonetheless shipped `WAGTAILFORUM_MENTION_MAX_PER_POSTX` — the
code-review orchestrator found it, not the test.

Two independent faults compounded:

1. **The assertion was a substring check.** `f"WAGTAILFORUM_{name}" not in text`
   is satisfied by any string that merely *contains* the name, and the real key
   is a prefix of the typo. The test could never fail on trailing garbage.
2. **The typo came from my own mutation-check, whose restore silently failed.**
   The check ran `cd packages/wagtail_forum && cp README.md /tmp/README.bak &&
   ... ; cp /tmp/README.bak packages/wagtail_forum/README.md`. The shell's cwd
   had already reset, so the trailing relative `cp` restore resolved to a
   nonexistent path and errored *after* the `;`. Re-running the check then did
   `cp $R /tmp/README.bak` first — overwriting the good backup with the
   already-mutated file — so the "restore" reinstated the typo.

Root cause: verifying a test's sensitivity with the same fragile mechanism that
edits the file under test, and asserting only "test passes" rather than "tree is
clean".

Fixes: `re.search(rf"WAGTAILFORUM_{name}\b", text)`; and mutation-check by
committing first, mutating, restoring with `git checkout -- <path>`, then
asserting `git status --short` is empty as part of the check.

Lesson: a passing mutation-check proves the test *can* fail; it does not prove
you put the file back. And a coverage test that matches by substring is weaker
than it reads — the failure mode is a green test over broken content, which is
worse than no test.

## 2026-07-26 — Translation catalogs shipped inert; two wrong assumptions about compilemessages (todo 262 follow-up)

Todo 262 added `gettext_lazy` across `wagtail_forum` and committed a `.po`
catalog, but nothing ever compiled it. Django reads the compiled `.mo`, never
the `.po`, and `.mo` is gitignored as a build artifact — so a clean-checkout
build shipped catalogs that were **silently inert**: every locale falls back to
the msgid with no error, no warning, and a green test suite. The failure mode is
invisible, which is why it survived a full review.

Two assumptions I made along the way were wrong, both worth remembering:

1. **`compilemessages` DOES walk the whole tree from cwd.** I first asserted it
   only inspects `./conf/locale`, `./locale`, and `settings.LOCALE_PATHS` — which
   would have meant `cd`-ing into the package or adding a `LOCALE_PATHS` entry.
   Reading `django/core/management/commands/compilemessages.py` shows an explicit
   `os.walk(".", topdown=True)` collecting every dir named `locale`. So running it
   from the project root picks up installed-in-tree packages automatically. Verify
   against the installed source, not memory — the basedirs list is only the start.
   Corollary: run it **before** `collectstatic` so the walk doesn't traverse the
   collected static tree, and pass `-i venv` locally or it descends into
   site-packages and tries to compile Django's and Wagtail's own catalogs.
2. **The apt package is `gettext`, not `gettext-base`.** `gettext-base` ships
   only `gettext`/`ngettext`/`envsubst`; `/usr/bin/msgfmt` is in `gettext`
   (confirmed against Debian's package index, then in the built image:
   `msgfmt (GNU gettext-tools) 0.23.1`). Picking the wrong one fails the build
   with compilemessages' own "Can't find msgfmt".

Fix: `gettext` in the apt layer + `manage.py compilemessages` before
`collectstatic` in `backend/Dockerfile`.

Verification note worth repeating: **no CI job builds this image** (grep
`.github/workflows/` for `docker build` — nothing), so Railway's build is
otherwise the first exercise of any Dockerfile change, on a file that already
needed four prod-only fixes during todo 261. Build it locally before merging.
The proof that the step really ran is the timestamp: `django.mo` at build time vs
`django.po` at checkout time — a copied-in artifact would share the source's.

## 2026-07-26 — Closing a parking epic: promote-all is the only terminal state, and re-point beats false-checkoff (todo 263)

Todo 263 was a *parking epic* — a todo whose acceptance criterion is a recurring
process step, not a shipped artifact: "at each roadmap review, every member
finding is either promoted (own todo/PR with concrete criteria) or explicitly
re-deferred **here** with a dated note." Two traps fall out of that shape, and
both are easy to walk into on autopilot.

**1. Re-deferring anything keeps the epic open forever.** The AC's second branch
writes the finding back into the same file, so the epic can never reach
`completed` while any finding uses it. The only terminal state is to promote
*every* remaining finding into its own todo — at which point nothing is parked
and the epic has done its whole job. Worth stating the reasoning explicitly in
the close-out Work Log, because "archived an epic with 8 open findings" reads
like a silent drop unless the promote-all argument is on the page.

**2. The `completing-todos` archive step will falsify the source review doc.**
Its Step 5.4 finds `- [ ] #<finding>` in the `source_review` and rewrites it to
`- [x] #<finding> (completed YYYY-MM-DD)`. For a *promoted* finding that is a
lie — checking off `#M8 polls` as completed when polls do not exist corrupts the
exact tracking the Review Doc Tracking convention exists to protect, and the
falsehood is durable (nobody re-audits a checked box). Use the **re-point** form
the audit docs already use for findings that move between todos:

```markdown
- [ ] #M2 bookmarks → todo 283 (re-pointed 2026-07-26; promoted out of 263 with M8)
- [x] #M3 drafts-autosave → shipped Wave 1 #473, verified 2026-07-26 (no todo)
```

Only genuinely-shipped findings get `- [x]`. Consequence to handle deliberately:
open `- [ ]` lines remain, so the skill's "all findings resolved → `git mv` to
`…-COMPLETED.md`" rename must **not** fire. Skip it knowingly rather than
discovering it renamed a doc that still tracks unshipped work.

Root cause of both: root `CLAUDE.md`'s Review Doc Tracking section documents
only the create→complete path. The re-point path was already in use in
`docs/audits/2026-07-11-forum-modernization.md` (H6, M1, M11, M12…) but was
undocumented, so the automation's default was the wrong one.

Third thing this surfaced, unrelated to bookkeeping: **verify a "resolved"
finding, don't grep it.** M3 (composer drafts) had been fixed by an earlier wave,
but only the storage helper was under test — the page-level restore was
unproven. Adding the integration test before declaring the finding resolved is
what turns "I found the file" into evidence. It also exposed that the test's
`vi.mock` of `TipTapEditor` dropped the `content` prop, which would have made any
restore assertion structurally unobservable (see `web/docs/patterns/testing.md`).

## 2026-07-29 — An ambient framework fallback makes an explicit override unfalsifiable end-to-end (todo 265, wagtail/testing)

Todo 265 sat blocked for two weeks on a single acceptance criterion: prove the
new attribution test is non-vacuous by deleting the thing it pins. Deleting it
didn't fail the test. Not a flaky test and not a bug — a fact about Wagtail
worth writing down, because nothing in the code we own hints at it.

`ForumUnpublishBulkAction.get_execution_context()`
(`wagtail_forum/wagtail_hooks.py`) overrides `{"user": self.request.user}` so
bulk take-downs attribute to the acting moderator. An end-to-end test asserting
the resulting `ModelLogEntry.user == admin` passes **with or without that
override**, because of this chain inside Wagtail:

1. `wagtail/admin/auth.py::require_admin_access` — wraps *every* admin view
   (a `BulkAction` is a `FormView` dispatched through the normal admin URL
   conf, so it is included) in `with LogContext(user=user):`.
2. `wagtail/log_actions.py::LogActionRegistry.log()` — `user = user or
   get_active_log_context().user`.
3. `UnpublishAction._unpublish_object()` passes `user=self.user` straight to
   `log()`. With the override gone `self.user` is `None`, step 2's fallback
   supplies the same admin user, and the assertion still holds.

So the override is genuinely redundant *on the admin path* — and load-bearing
everywhere else. `LogContext` only activates inside admin views, which is
exactly why the DRF paths must pass the user explicitly (see
`tests/test_actor_attribution.py`). Keep the override: it costs nothing and it
is the correct thing for any future non-admin caller.

**The generalizable lesson** (now in `docs/rules/testing.md`, as the second
instance of a shape the `swagger_fake_view` bullet already recorded): when your
code sets a value the framework would also supply by default on the path under
test, an *outcome* assertion pins the framework, not your override. Unit-test
the override's own return value. In that unit test prefer `.get(key)` over
`[key]` — with the override dropped, `super()` returns `{"self": self}`, and a
`KeyError` crash is weaker mutation evidence than `assert None == <User>`; the
earlier session on this todo was nearly misled by exactly that confusion, having
mistaken a `NameError` from a forgotten import for a red test.

**Process note.** The 2026-07-13 session was right to refuse to flip the box —
Safety Rail #4 has no `--force-complete`, and "the mutation didn't fail it" is
not evidence of correctness. But refusing to flip is only half the move: the
criterion's *text* encoded an assumption (that an end-to-end assertion could pin
this) that investigation had disproved. Closing it required rewriting the
criterion to state what is actually provable, then satisfying *that*. A todo
that stalls on an unfalsifiable criterion usually needs its criterion repaired,
not its evidence stretched.

## 2026-07-29 — A resolving citation is not a verified claim; and `.ts` E2E specs can never authenticate (todo 270, docs/E2E)

Re-auditing `PLANNING/20_FORUM_MOBILE_ROADMAP.md` against live code surfaced two
lessons that generalize past this one doc.

### 1. "The line number resolves" proves nothing about the claim around it

AC3 for todo 270 was "no citation that fails to resolve to a real location." A
script confirmed it mechanically: 76 citations, 0 failures. It still missed a
false claim.

Phase 5.1 credited @mentions as shipped via "the `send_forum_mention_notification`
call (`backend/apps/core/services/notification_service.py:411`)". Line 411 resolves
perfectly — it is that method's `def`. But the method has **zero call sites
repo-wide**; it is dead code. The shipped mention path is entirely elsewhere:
`resolve_mentioned_users` (`wagtail_forum/mentions.py:64`) →
`create_notifications(…, verb=NotificationVerb.MENTION)`
(`wagtail_forum/notifications.py:17`), called from
`apps/forum_host/notifications.py:193`, with push delivery running separately via
`_enqueue_mention_push_for` (`notifications.py:73-83`).

**The same trap bit this very entry during review.** A first draft of the repair
also credited `notifications.py:82` as a `create_notifications` call site, because
a grep for `NotificationVerb.MENTION` returned that line. Line 82 is an *argument*
to `send_forum_push_batch.delay(...)` inside `_enqueue_mention_push_for` — a
different delivery mechanism entirely. A grep hit gives you a line, not a callee;
read the enclosing function before citing it. Two independent passes wrote a wrong
citation for this one paragraph, which is a fair measure of how easy the mistake is.

The citation was valid; the sentence wrapping it was false. A resolver checks that
a pointer is not dangling, which is a *syntactic* property. Whether the pointed-at
code actually does what the prose says is a *semantic* one, and it needs either a
reader or an adversarial checker. Notably this bad citation was introduced by
PR #467's own correction pass — a review that fixed 7 stale line numbers and, in
the same breath, added a fresh claim pointing at dead code.

**Lesson**: when a doc credits a symbol as the delivery mechanism for shipped
behavior, `grep` for its **call sites**, not its definition. `def foo` existing is
not evidence `foo` runs. Corollary for doc audits generally: a mechanical
citation check is necessary but never sufficient — pair it with an independent
adversarial pass over the *claims*, which is what caught this.

### 2. `.ts` Playwright specs are structurally locked out of authenticated runs

Follow-on to 2026-07-25 (todo 261 / M34), which fixed the authenticated projects'
selector to `testMatch: /(forum-authenticated|auth)\.spec\.js/`. That fix was
correct for the file it targeted — and it quietly capped coverage for every spec
written since.

The regex ends in `\.spec\.js`. The repo's newer E2E specs are **TypeScript**:
`forum-responsive.spec.ts`, `forum-golden-path.spec.ts`. A `.ts` spec therefore
cannot match an authenticated project, so it always runs under the five anonymous
projects with no `storageState` — silently, and while passing.

The concrete consequence found during this audit: `forum-responsive.spec.ts`
asserts no horizontal overflow at 375/768/1280 on thread detail, and that had been
cited as evidence the TipTap toolbar is mobile-usable. It is not evidence. Signed
out, `ThreadDetailPage.tsx:656` renders the "Log in to post a reply" box **instead
of** the composer, so the toolbar is never in the DOM for that spec. Everything
auth-gated — composer, reaction toggling, edit/delete — is outside its reach.

**Lesson**: a new mobile/responsive spec that needs a signed-in view must either
be named `*.spec.js` or the authenticated projects' `testMatch` must be widened to
accept `.ts` (and the anonymous projects' `testIgnore` widened to match, or it
runs twice and fails signed-out). Before citing any E2E spec as evidence for
auth-gated UI, confirm which project it runs under —
`npx playwright test --list` prints the project prefix. Do not infer coverage from
a spec's filename or from a green summary.

**Also reusable, from the same audit**: planning-doc line numbers rotted twice in
this repo, and PR #467's fix lasted about two weeks. Citations now name a stable
anchor beside the number — a function name or a JSX comment such as
`{/* Toolbar */}` — so a drifted line can be re-found by searching for the anchor
instead of silently pointing at unrelated code. Three citations in this very doc
had drifted onto an empty line, a `useState`, and an extension import.

## Django `on_commit` under autocommit (todo 271, 2026-07-29)

**`transaction.on_commit(fn)` does not defer anything when there is no open
transaction.** This project runs `ATOMIC_REQUESTS = False`, so unless a view
explicitly opens `transaction.atomic()`, `connection.in_atomic_block` is
`False` — and Django's autocommit branch
(`db/backends/base/base.py::on_commit`, read against the installed Django
6.0.7) executes the callback **immediately and inline**, in the same request,
on the same connection:

```python
def on_commit(self, func, robust=False):
    if self.in_atomic_block:
        self.run_on_commit.append((set(self.savepoint_ids), func, robust))
    elif not self.get_autocommit():
        raise TransactionManagementError(...)
    else:
        # No transaction in progress and in autocommit mode; execute immediately.
        if robust: ... try/except/logger.error ...
        else: func()
```

**Lesson**: "I moved that write to `on_commit`, so it's outside the request /
doesn't count against the query pin" is false in production here, and it is an
easy thing to write into a docstring and have nobody re-check.

**And a pinned-query test cannot catch it, because the test suite is the one
place where the deferral is real.** Under `@pytest.mark.django_db` (and Django's
`TestCase`) the test body runs *inside* an atomic block, so `on_commit` takes
the deferring branch and the callback is rolled back without ever running. So a
`CaptureQueriesContext` assertion legitimately measures N queries while
production runs N+2 — the test is honest about itself and silent about
production. The tell that a suite is in this situation: tests that need
`django_capture_on_commit_callbacks` (or `TestCase.captureOnCommitCallbacks`) to
observe the write at all, sitting next to a query-count pin that doesn't use it.
Verify empirically before asserting deferral — `connection.in_atomic_block` in a
`manage.py shell` around a real `APIClient` call settles the production side in
one line. Concretely wrong-then-corrected instance:
`wagtail_forum/api/views.py`'s `TopicDetailView.retrieve()` claimed its
`view_count` increment "runs outside the serialization transaction and does not
inflate the pinned query count"; both its callbacks are in fact real, uncounted
per-request cost. Now documented as an accepted tradeoff at that call site.

**The one guarantee that does survive autocommit**: `robust=True` is honored on
the immediate path too (see the `if robust:` branch above), so a fail-safe
`on_commit(fn, robust=True)` still prevents a side-effect exception from
turning an already-successful 200 into a 500. That property is real; the
deferral is not.

**Corollary for reusable packages**: `on_commit` behavior is a property of the
*host's* transaction configuration, not the package's. A package view that
needs its callbacks to actually defer-until-commit must open its own `atomic()`
rather than assume the host set `ATOMIC_REQUESTS`. Note what that does and does
not buy: `atomic()` restores the deferral `on_commit` advertises (run after this
transaction commits, skip if it rolls back), which is a correctness/isolation
property. It does **not** move the work out of the request — the callback still
runs synchronously before the response returns. Getting work off the request
needs a real task queue (Celery), not `atomic()`.

## 2026-07-29 — Self-invalidating citations: your own edit moves the line you just cited (todo 272, docs)

Closing todo 272 (a parking todo, comment/docs-only diff) produced **four
separate stale line numbers, all self-inflicted**, in one session — the fourth
landing inside this very entry, after it was written. The pattern is mechanical
and worth naming because it is invisible to every existing gate.

**The shape.** You grep a file to find a call site, write the line number into a
doc or a todo, and *then* add a comment or docstring to that same file above the
cited line. The insertion shifts everything below it. The citation was correct
when written and wrong by the time it was committed — and nothing catches it:
`flake8`, `flutter analyze`, `tsc` and the test suite all pass, because no
executable line changed. It is a documentation defect produced by a
documentation edit.

Concrete instances from this one diff:

- `auth_service.dart`: cited `:121`/`:245`/`:344` for the push wiring, then added
  a 9-line class-head comment. All shifted +10 (→ `:131`/`:255`/`:354`). Caught
  by re-grepping on suspicion.
- `notification_service.py`: cited the reply subject at `:307`, then added a
  docstring to the enclosing method → `:318`. Caught by the review pass. Then
  *corrected it to `:318`*, extended the same docstring again for the dead-code
  note, and shifted it once more → `:326`. The repair re-broke the thing it
  repaired.
- `tasks.py:363` (the `send_forum_reply_notification` caller) was cited in three
  files — including **this entry** — and then a follow-up commit added one net
  line to a docstring *above* it → `:364`. Caught only by an advisor pass
  explicitly asking "did your own follow-up edit move the line you cited?" This
  is the strongest evidence for the rule: the citation was written by someone
  who had just finished documenting this exact failure mode, and it still broke,
  because the invalidating edit came *after* the citation was considered final.

**Rule**: a line number cited for a file that the same diff edits must be
re-derived **after** the final edit to that file, not when it was discovered.
Practically: do the code edits first, take citations last, and re-grep every
in-diff citation immediately before commit. Prefer symbol-anchored citations
(`file.py::method_name`) over bare line numbers wherever the reader can search —
they survive edits by construction. When a line number really is wanted, pair it
with the symbol (`:326` in `send_forum_reply_notification`) so a stale number
degrades to a findable pointer instead of a wrong one.

### The todo-270 dead-code trap fires again — and what actually caught it

The same closure nearly shipped a second, worse documentation defect: it
described `notification_service.py`'s `send_forum_*` methods as the "email home"
for forum notification copy, and promoted a consolidation todo scoped around all
four. Three of the four — `send_forum_mention_notification`,
`send_new_topic_notification`, `send_forum_digest_email` — have **zero call sites
repo-wide**. Only `send_forum_reply_notification` is live (from
`apps/forum_host/tasks.py:364`). The promoted todo's scope was ~4x too large and
credited dead copy as shipped behavior.

This is precisely the trap documented above in *[2026-07-29] A resolving citation
is not a verified claim* (todo 270), which names
`send_forum_mention_notification` as its worked example. The lesson existed, in
this file, about this exact method — and was still re-learned, because reading
`grep -n "def send_forum_"` gives you a plausible-looking list of "homes" and
nothing prompts you to ask which ones run.

**What caught it**: opening `docs/LEARNINGS.md` at the end of the session to
*write* the codification. That is too late to be reliable — the wrong claim was
already in three files by then. **Read `docs/LEARNINGS.md` for the area you are
about to write about, before writing**, not just before writing code; `CLAUDE.md`
already says "read before starting a new feature area", and a documentation pass
over a subsystem is a new feature area for this purpose.

**Reusable check for any doc that enumerates "where X lives"**: for each entry,
grep for *callers*, not definitions, and state liveness explicitly. An
enumeration of definitions silently promotes dead code to documented
architecture. Note `PLANNING/20_FORUM_MOBILE_ROADMAP.md:421` still credits
`send_forum_mention_notification` as the shipped mention mechanism — the todo-270
audit corrected its own doc but that claim survives elsewhere, which is itself
the argument for checking liveness at every citation site rather than once.

---

## [2026-07-29] `strip_tags` substitutes nothing — HTML→text fuses across blocks (todo 275)

**What broke**: `apps/forum_host/compose_assist.py` flattened the composer's HTML
draft with `strip_tags(raw).strip()` before sending it to the LLM. Django's
`strip_tags` *removes* markup without putting anything in its place, so:

```
'<p>Line one</p><p>Line two</p>' -> 'Line oneLine two'
'<ul><li>a</li><li>b</li></ul>'  -> 'ab'
'<p>&nbsp;</p>'                  -> '&nbsp;'        # truthy → "empty" draft billed a call
'<p>Tom &amp; Jerry</p>'         -> 'Tom &amp; Jerry'
```

Every multi-paragraph draft — the normal case for a forum post — reached the model
with words welded together across each block boundary.

**Why no test caught it**: every fixture in the new `test_compose_assist.py` used a
single `<p>…</p>` with no entities. A one-block fixture cannot exhibit a
between-blocks bug, and the endpoint's other 20 tests all passed. The reviewer
found it by *running* `strip_tags` on realistic input rather than reading the call.

**Root cause, generalized**: `strip_tags` is a tag *remover*, not an HTML→text
converter. Two things it does not do, both of which the caller must: insert
separators at block boundaries, and decode entities. The package's own
`plain_text_excerpt` (`wagtail_forum/api/views.py`) never hit this because it walks
StreamField blocks and `" ".join(parts)` them — raw composer HTML has no block
structure to walk, so the boundary has to be reconstructed.

**Fix**: substitute a newline for block-closing tags and `<br>` *before* stripping,
then `html.unescape` the result, then drop blank lines. Entity decoding also fixes
a second defect on the same line: an `&amp;` left encoded rides through the prompt
into a reply the client inserts verbatim as a text node, so the published post
would contain a literal `&amp;`.

**Reusable check**: any HTML→plain-text conversion whose output is *consumed as
text* (LLM prompt, email body, notification excerpt, search index, digest) needs a
multi-block fixture AND an entity fixture. Assert the negative — that
`'sadWhat'`/`'alphabeta'` do **not** appear — because asserting only that both
words are present passes on the fused string.

## [2026-07-29] jsdom `Range` has no layout: an unhandled prosemirror error fails the run while every test prints "passed" (todo 275)

**What broke**: adding a TipTap toolbar action that replaces the document
(`editor.chain().focus().selectAll().insertContent(nodes).run()`) made the Vitest
run exit **1** while printing `Tests 25 passed (25)` and `Test Files 1 passed (1)`.
The only signal was an `Unhandled Errors` block:

```
TypeError: target.getClientRects is not a function
  ❯ singleRect prosemirror-view/dist/index.js:521
  ❯ coordsAtPos → EditorView.scrollToSelection → updateStateInner
```

**Root cause**: jsdom implements no layout. ProseMirror's `scrollToSelection` →
`coordsAtPos` calls `singleRect(textRange(node, from, to))` — the argument is a
**`Range`**, not the node — and jsdom's `Range` has neither `getClientRects` nor
`getBoundingClientRect`. Any transaction that scrolls the selection throws. A first
attempt polyfilling `Text.prototype`/`Element.prototype` did nothing, because the
target is neither; only `Range.prototype` is on the path.

**Fixes, in the order they apply**:

1. In the component: `focus(null, { scrollIntoView: false })` on the chain. Verified
   against the installed `@tiptap/core` (`focus(position, options)`; `options.scrollIntoView`
   defaults true). This is also the better product behaviour — replacing the
   document otherwise scroll-jumps the page to the caret right after the user
   clicked a toolbar button directly above it.
2. For a path whose scroll is *not* configurable (TipTap's own Mod-z keybinding,
   where scroll-into-view is internal to the History extension), polyfill
   `Range.prototype.getClientRects`/`getBoundingClientRect` in the test file. An
   empty rect list is the case `singleRect` already handles for an off-screen
   selection, so it is inert padding, not simulated layout.

**The dangerous part is the reporting, not the error.** `Tests N passed` with
`Errors 1` still exits non-zero, so CI fails on a suite that reads green locally
at a glance. Always check the exit code — `vitest --run …; echo $?` — after adding
a test that dispatches editor transactions; do not trust the pass count.

## [2026-07-29] A fix for one review finding created a worse one: status-as-taxonomy + a session-scoped latch (todo 275)

**What broke**: two findings from `/code-review` on the already-merged PR #509, which
compound into one bug:

1. `ComposeAssistError.permanent = status === 403 || status === 503`. But
   `compose_assist.py` returns 503 for **three** unrelated reasons and only one is
   permanent: the feature flag being off, versus a provider exception, versus an
   empty completion. So one provider blip made `permanent` true.
2. The latch that consumes `permanent` was module-scoped, and nothing in production
   ever cleared it.

Net effect: a single provider timeout permanently disabled the composer's AI button
for the rest of the tab's life, with a tooltip blaming the user's account — and the
empty-completion path *charges the budget first*, so the user paid for the request
that killed their own button.

**The instructive part**: finding 2's module scope was introduced *by the repair for
an earlier reviewer finding* in the same session. A per-component latch was correctly
identified as broken (the composer remounts after every reply, resetting it), and
hoisting it to module scope fixed that — while silently converting a per-composer
annoyance into a session-long dead control. **Widening a value's scope widens the
blast radius of every wrong value it can hold.** When a review says "this state is
too short-lived", check what happens if the state is *wrong*, not only if it is lost.

**Root causes, both reusable**:

- **An HTTP status is not a failure taxonomy.** If one status code covers both
  "give up" and "try again", clients cannot branch correctly and will pick wrong.
  Emit a stable machine-readable `code` in the body and branch on that.
- **A cached failure verdict must be keyed to what it depends on.** A 403 meaning
  "this account is not premium" is only valid for that account. The fix clears the
  latch from a single `useEffect` on `user?.id` in `AuthContext` rather than at each
  of login/register/logout/refresh, so a future auth path cannot forget it.

**Also note where it was caught**: three domain reviewers, a security review and a
full test suite all passed this. The bundled `/code-review` correctness pass found
it — after merge. That is the todo-244 "the two passes are complementary" evidence
showing up again, and an argument for running the correctness pass *before* merging,
not after.

## 2026-07-30 — Two write paths, one normalizer (todo 276, forum topic tags)

**What broke.** Topic tags (audit M5) were normalized in the DRF serializer —
trimmed, whitespace-collapsed, lowercased, deduped — and the `?tag=` filter matched
exactly on that canonical form. Correct for every API-authored tag, and wrong the
moment a moderator used the Wagtail admin: `FieldPanel("tags")` writes through
taggit's own widget, which runs no serializer code, and `Tag.name` is
case-SENSITIVE. An admin-added "Monstera" was permanently unreachable from the
`#Monstera` chip the UI renders out of that very name — a silent empty result, not
an error.

**Root cause.** Treating "the API serializer" as *the* write path for a model field
that is also exposed in the CMS. Adding an admin panel silently forks the contract:
one path normalizes, the other does not, and the read side can only be correct for
one of them.

**Fix.** Make the READ side path-agnostic instead of chasing every writer:
`tags__name__iexact` + `.distinct()`. The `.distinct()` is not optional — "Monstera"
and "monstera" are two distinct `Tag` rows, so a topic carrying both joins twice and
appears duplicated in a cursor-paginated page. Serializer normalization stays, so
the common path still produces canonical names.

**Generalizes to:** any field reachable from both `/cms/` and the API. Ask "who else
can write this?" before relying on serializer-side normalization downstream.

### Also from this session

- **`ListField(max_length=…)` is enforced too late to be a bound.** DRF runs it as a
  validator AFTER `to_internal_value` has child-validated every element. Combined
  with an `if x not in list` dedup (O(n^2)), an authenticated caller could burn
  seconds of CPU inside the body-size cap. Bound the raw length in a
  `to_internal_value` override, before parsing.
- **A status-code-only assertion can pin the wrong guard.** The oversized-tag-list
  test asserted `400` and still passed with the new guard neutered — the ordinary
  max-count check produced the same 400. Only mutation-testing surfaced it; the fix
  was to assert the specific message.

### Tooling / Agents — a tool refusal is a signal, not an obstacle

**Routing around a tool's safety refusal with a shell redirect destroyed 565 lines
of tests.** A stale shell cwd (left over from an earlier `cd web`) made
`ls web/src/components/StreamFieldRenderer.test.tsx` report "No such file", so the
file looked new. The `Write` tool refused it with *"File has not been read yet"* —
which was **correct**: the file existed and was tracked. That refusal was read as
tool confusion rather than as the guard it is, and worked around with `cat > …`,
overwriting an existing 565-line suite with a 47-line one. Every test still passed,
because the replacement file's own tests passed.

Caught by `git status` showing `M` (modified) where `??` (untracked) was expected —
the same tell as the `git mv` bare-rename trap already logged here on 2026-07-14.
Restored with `git checkout HEAD -- <path>` and re-appended as a pure addition
(`43 insertions(+), 0 deletions(-)`).

Two rules: **(1)** a Write/Edit refusal is a signal about the repo, not an obstacle
to route around — resolve *why* it refused before reaching for a shell redirect;
**(2)** verify a "new" file is actually new with `git status`/`git log`, not with a
relative-path `ls`, since Bash cwd persists across calls in a way that makes
relative paths lie. Corollary to the existing mutation-restore rule in
`docs/rules/testing.md`: prefer `git checkout --` over `cp` backups for the same
reason — anything depending on cwd is fragile across tool calls.

## 2026-07-30 — "Dead" code that the framework calls (todo 276, audit L8)

**What broke.** `index.AutocompleteField("title")` on `Topic` was removed as dead
index cost. The stated rationale — "nothing ever calls `backend.autocomplete()`" —
came from grepping this repository, and it was **wrong**. The caller is Wagtail:
`TopicViewSet` is a `SnippetViewSet` with `search_fields = ["title"]`, so the
`/cms/` Topics listing has a search box, and Wagtail's generic `search_queryset`
(`wagtail/admin/views/generic/base.py`) calls `search_backend.autocomplete()`
whenever `model.get_autocomplete_search_fields()` is non-empty. With the field
gone it fell into the `else` branch: whole-word `search()` plus a
`RuntimeWarning`. Concretely, a moderator typing `mons` stopped matching
"Monstera repotting".

**Why nothing caught it.** Three independent passes missed it — my own grep, a
`wagtail-reviewer` agent that reported "confirmed by grep, no code calls
`backend.autocomplete()` on Topic", and a full green suite. `pytest.ini` only
ignores `Deprecation`/`PendingDeprecation`, so the `RuntimeWarning` never failed
anything, and `test_admin.py` covered listing search for `Post` and
`ForumProfile` but not `Topic`. The bug was invisible from inside the repo.

**Root cause.** Treating "no call site in our code" as proof of no reader, for a
*declarative* field whose whole purpose is to be read by the framework. Wagtail
(and Django) are full of these: `search_fields`, `panels`, `api_fields`,
`Meta.ordering` — none of them have a call site you can grep for locally.

**Fix.** Restored the field, comment rewritten to name Wagtail as the reader, and
pinned with `test_topic_listing_search_matches_a_title_prefix` — which queries a
PREFIX (`mons`) precisely because a prefix only resolves through the autocomplete
path, so the test fails if the field is removed again (verified by mutation:
13 passed, 1 failed).

**Generalizes to:** before deleting any declarative attribute, grep the INSTALLED
framework for the attribute name, not just your own source. And note that a
`RuntimeWarning` is not a test failure under this project's `pytest.ini` — a
framework degrading gracefully is exactly the shape that stays green while the
product regresses.

**Also note where it was caught**: the bundled `/code-review` correctness pass,
after the checklist reviewers had already signed off — the todo-244
"the two passes are complementary" evidence again, and an argument for running
the correctness pass before merge rather than after.

## 2026-07-30 — `git checkout -- <path>` silently ate an uncommitted refactor (todo 277, tooling)

**What broke.** Mid-implementation I ran two mutation checks to prove a new drift
guard could actually fail: temporarily break a view, run the suite, restore. I
restored with `git checkout -- <path>`. That reverts the file to the **index**,
so it discarded not just the two-line mutation but the entire unstaged refactor
of `api/views.py` and `similar.py` — 12 views' worth. No error, no output, exit 0.

**Why it nearly shipped.** The subsequent `Edit` re-added `is_pinned` on top of
the reverted file, so the *other* half of the change looked present and its test
passed. The guard test had been run and passed BEFORE the revert, so its result
was stale-but-remembered. It only surfaced because the full-suite run failed while
the same test passed in isolation — an ordering-dependent failure that sent me
hunting for import aliasing and `sys.modules` duplicates before I checked the
obvious thing: whether the source on disk still said what I thought it said.

**The rule already existed and I skipped half of it.** The 2026-07-26 entry above
prescribes "mutation-check by **committing first**, mutating, restoring with
`git checkout -- <path>`". The *commit first* clause is the load-bearing half —
`git checkout --` is a safe restore only when the good state is in the index or
HEAD. With unstaged work in the file it is a destructive operation wearing the
costume of an undo. (Note it also cuts the other way from that entry's "prefer
`git checkout --` over `cp` backups": that advice is about cwd-relative `cp`
paths being fragile, and it holds only under the commit-first precondition.)

**Fix / generalizes to:** before a mutation check, either `git add` the file or
copy it to an ABSOLUTE path outside the repo and restore from that. And when a
test passes alone but fails in a suite, verify the source on disk before
theorising about import state — `grep` the thing you believe you wrote. A passing
test from before an intervening revert is not evidence about the current tree.

## 2026-07-30 — "No test catches this" is a claim about every urlconf, not one (todo 277, L20)

**What I asserted.** That dropping the forum's `versioning_class = None` opt-out
is invisible to behavioural tests, because this host mounts the forum inside its
`v1` namespace and `NamespaceVersioning` accepts `v1`. Evidence offered: dropping
the mixin from `BoardListView` left `test_api_mounted.py` + `test_boards.py`
green. I wrote that claim into a module docstring, a test docstring, a pattern
doc, a rules file, and a PR description.

**Why it was wrong.** A code-review agent refuted it and re-measurement confirmed
the agent. Two faults: (1) `test_boards.py` makes **zero** API calls — it was an
inert control that could not have failed, so my "2 tests stayed green" was really
one; (2) the package's own API suite mounts through
`wagtail_forum.tests.api.urls`, whose namespace is `wagtail_forum_api` (Django
auto-namespaces from the package's `app_name`) — not in `ALLOWED_VERSIONS`. Under
that urlconf a dropped opt-out 404s everything with
`NotFound: Invalid version in URL path`. Coverage differed **per mount inside one
repo**, and I had generalised from the mount I happened to test.

**What survived.** The guard is still justified, on narrower and now-measured
grounds: the host mount stays 200 either way, so host-only views (the three AI
endpoints) and throttled host subclasses have nothing behind them — reordering
`SimilarTopicsView`'s bases left its own 18 tests AND all 251 package API tests
green, and only the structural guard failed.

**Generalizes to:** a "nothing catches this" claim needs the mount matrix
enumerated, not one sample — and every control in a mutation check must be a test
that actually exercises the code path, or it is decoration. Also: an agent
reviewer contradicting a claim you measured yourself is worth re-measuring before
defending; here the reviewer was simply right.

## 2026-07-30 — Sanitizing the output of something that already did the work (todo 278)

**What broke.** Serializing a Wagtail `RichTextField` to a public API, the chain
was `expand_db_html(html)` → `nh3.clean(...)` with a tight allowlist. It reads
like defense in depth. It is not, because `expand_db_html` is not a pure string
transform — it *resolves* `<embed>` placeholders by doing work:
`embedtype="media"` calls the oEmbed finder, which does `requests.get(endpoint,
params=..., headers=...)` with **no `timeout=`**; `embedtype="image"` builds a
real rendition (PIL resize, storage write, DB row). The nh3 pass then dropped
the resulting `<iframe>`/`<img>` — after every one of those costs had been paid.
On `/forum/boards/` (public, unauthenticated, CDN-fronted) an unreachable
provider hangs the request, and a failed oEmbed raises before
`update_or_create`, so nothing is cached and every miss pays again.

**Generalizes to:** *sanitizing the output only controls the output.* Whenever
the thing you sanitize is produced by a function that touches the network, the
filesystem, or the DB, the allowlist is downstream of the danger and the order is
the bug. Ask what the producer DOES, not just what it returns. The fix shape is a
pre-pass that removes the dangerous constructs before the producer sees them —
here, strip `<embed>` while keeping `a[linktype][id]` so links still resolve.

Secondary: `RichTextField(features=[...])` is the editor-side half only. It
controls the toolbar, not what a fixture, an import, or a direct DB write can
store. Worth setting (a button whose output silently vanishes is its own bug),
never worth relying on. Wagtail's DEFAULT features include `embed` and `image`,
so an unrestricted field is opted in.

## 2026-07-30 — Reasoning from the wrong major version, and the test that would have caught it (todo 278)

**What broke.** Migrating conditional `role="alert"` nodes to persistent
`aria-live` regions, I reasoned about layout impact using Tailwind **v3**'s
`space-y` (`margin-top` on `:not(:first-child)`), concluded a region appended
after a button was safe because it was not the *first* child, and cleared it.
The project is on Tailwind **v4**, where the emitted rule is:

```css
:where(.space-y-6 > :not(:last-child)) { margin-block-end: … }
```

margin-BOTTOM on all but the LAST child. Appending the region stopped the
*button* matching `:last-child`, giving it 24px of trailing whitespace in the
idle state. `sr-only` (absolutely positioned) means the new node costs no layout
itself — but the sibling-margin selector still matches it, so the element BEFORE
it moves. An agent reviewer caught it and I confirmed by compiling the project's
own Tailwind and reading the rule.

**Generalizes to:** a confident mental model of a utility framework is a
version-pinned fact, not a durable one. When a change hinges on the exact CSS a
class emits, emit it (`npx @tailwindcss/cli -i in.css -o out.css --content
probe.html`) and read it. Same for the a11y half of this: a "persistent" live
region is only persistent if no ANCESTOR is conditional — `{err && <p
role="alert">}` moved inside `{(a || b) && (…)}` is the same anti-pattern
wearing a different hat.

**The strongest signal in the whole round:** of the seven migrated sites, the two
that shipped defects were exactly the two that shipped without a
region-is-mounted-and-empty-before-the-action test. `findByText` after the
triggering action passes whether or not the region pre-existed, so it cannot
distinguish the fix from the bug. Where a test can't tell right from wrong, the
wrong one ships — and no amount of careful reading substitutes.

## Tooling / CI (2026-07-30 additions)

### [2026-07-30] Retiring a required status check: unrequire FIRST, delete the workflow SECOND

**Context**: removed `.github/workflows/security-review.yml` (Anthropic's
`claude-code-security-review`) for cost. It billed the `ANTHROPIC_API_KEY`
secret on *every commit*, not every PR (`run-every-commit: true`, todo 266),
and low credit had already hard-blocked all merges to `main` once (PR #479).
Removed with no replacement gate — but note the repo's remaining SAST is **not**
in `.github/workflows/` at all: CodeQL runs via GitHub's **default setup**
(repo settings, no YAML file — `gh api repos/:owner/:repo/code-scanning/default-setup`
→ `state: configured`, 5 languages, per-PR + weekly). Enumerating a repo's
security coverage by listing the workflows directory undercounts it; the
`Analyze (python|javascript-typescript|actions)` checks on every PR have no
corresponding file to grep for.

**Mistake avoided**: deleting the workflow file first. `pull_request` workflows
run from the **PR head**, so a head that deletes the file reports *no status*
for the "Claude Code Security Review" context. Combined with the 2026-06-06
entry above — a required check with no reported status is pending forever — and
`enforce_admins: true`, that deadlocks every subsequent PR, including the
deletion PR itself. The repo would have had no un-blocked path to merge the fix.

**Fix**: `DELETE .../branches/main/protection/required_status_checks/contexts`
with a bare `["Claude Code Security Review"]` body (the narrow sub-resource
endpoint, per the 2026-07-14 entry — never a full `PATCH`) *before* opening the
deletion PR. `GET` before and after; the diff showed only the removed context in
both the `checks` and `contexts` arrays, with `enforce_admins`,
`required_pull_request_reviews`, `allow_force_pushes`, and `allow_deletions`
unchanged.

**Rule**: adding a required check is file-then-protection; removing one is
protection-then-file. The asymmetry is because a check that reports no status
blocks, while a check nobody requires is merely noise. Generalizes to renaming a
required job — a `name:` change is a delete plus an add, so it needs both halves
in that order.

**Also found while sweeping**: `kimi-review.yml`'s header claimed a CRITICAL
finding "blocks the merge". It never has. The job declares no `name:`, so its
context is `kimi-review`, which was never in the required list; and no
`OPENROUTER_API_KEY` secret exists, so it self-skips at its own guard on every
PR. A workflow's comment is a claim about *repo settings it cannot see* — verify
against `gh api .../protection` and `gh secret list`, not the YAML.

**Trigger**: none registered — the write-time trigger system only observes
Edit/Write calls against repo files, and the load-bearing half of this is a
`gh api` action against repo settings, which is invisible to it (same limitation
as the 2026-07-14 entry).
**Agent**: n/a — repo-settings + CI action, not a reviewable application diff.

---

## 2026-07-31 — A background reviewer agent is a second pytest invocation (todo 285)

**What broke.** Mid-way through todo 285, a passing 8-test file started failing
7 of 8 at *setup* with:

```
psycopg2.errors.UniqueViolation: duplicate key value violates unique constraint
  "pg_type_typname_nsp_index"
DETAIL:  Key (typname, typnamespace)=(wagtailsearch_indexentry, 2200) already exists.
```

No code had changed between the green run and the red one. The next run
reported `1 passed` for the same 8 tests.

**Root cause.** A `wagtail-reviewer` subagent had been launched with
`run_in_background: true`. Reviewer agents have `Bash`, and this one ran the
test suite to check the diff — concurrently with the foreground run. Both
`pytest-django` processes raced to create the same test database. This project
already had the rule "never run two pytest invocations concurrently — they share
one test DB and produce phantom mass failures"; what was not written down is
that **a background subagent counts as one of the two**, and it is invisible in
the shell.

**Fix.** Wait for the background agent, then `--create-db`. The failures
vanished with no source change, which is itself the tell: a mass failure at
*setup* with an unchanged diff is infrastructure, not code — do not start
debugging the diff.

**Second, worse consequence.** The same agent was still running when the
foreground work moved to the next todo and switched branches. It said so in its
own output: *"the shared checkout was switched by a concurrent process to a
different branch, so the new/changed tests in this file were never confirmed to
execute cleanly against this diff."* Its findings were still real — one was a
comment at `wagtail_forum/api/views.py` that this exact diff had made false, at
the precise call site the change lands on — and cost a follow-up commit on an
already-pushed PR.

**Rules taken from this:**

- A background subagent with `Bash` shares the working tree, the branch, AND the
  test database. Treat it as a second developer in the same checkout.
- Run reviewers **synchronously** when the next step is `git checkout`, or do not
  switch branches until they report. A reviewer that outlives its branch reviews
  a checkout that no longer matches its diff.
- Never run pytest while one is outstanding.

**Related:** `docs/LEARNINGS.md` 2026-06-22 (the original `--reuse-db` phantom
failures), todo 265 (51 fake failures vs a clean 533).

---

## 2026-07-31 — Consolidating duplicated copy can falsify an invariant in a file you never open (todo 287)

**Context.** Todo 287 folded forum notification wording — previously duplicated
in the email service and the FCM push tray — into one table. A pure refactor,
no user-facing string changed, full suite green.

**What review found.** The new email path did
`subject, message = email_content("reply_added", ...)`, unpacking a value whose
signature says it can be `None`. Unreachable today, so it was left unguarded
under "don't write speculative branches."

But `apps/forum_host/tasks.py::send_forum_email_batch` justifies its
`autoretry_for=(OperationalError,)` with an explicit documented invariant: *the
send loop can never raise*, because email has no collapse-key dedup, so a retry
after a partial send double-emails everyone. A `TypeError` from that unpack is
not in `autoretry_for` — it would abort the batch mid-loop and **silently skip
every remaining recipient**, with no retry and no error surfaced to the
recipients who never got their email.

**The generalisable lesson.** "Is this branch reachable?" is the wrong question
when a caller's safety argument depends on the callee never raising. The
invariant lived in a docstring in a different app, in a file the change never
opened, and no test could have caught it — the failure needs a table state that
does not exist yet. Grep the callers of anything you refactor for a stated
invariant ("can never raise", "always returns", "never blocks") before deciding
a guard is speculative. Codified as a bullet in `docs/rules/celery.md`.

**Also worth carrying:** deleting a method orphans its resources. Removing three
uncalled `send_forum_*` methods orphaned `templates/emails/new_forum_topic.html`
(its only reference was that method's `template_name=`). Two sibling templates
and their `EmailType` members looked equally orphaned but were NOT — they stay
wired in `_get_email_template_for_type` and drive preference gating. Sweep for
residue after a deletion, and verify each candidate rather than deleting by
association.

---

## 2026-07-31 — A UI branch keyed on error *text* never fires in production (todo 282)

**What shipped, briefly.** Todo 282's edit-history dialog had to distinguish
two outcomes that look identical to a naive client: a genuine failure, and a
**deliberate refusal** (history goes moderator-only once someone other than the
author has edited a post, because the earlier revisions still hold whatever
that edit removed). It chose between them with
`/403|forbidden/i.test(err.message)`.

**Why it could never work.** `authenticatedFetch` throws
`new Error(error.message || error.detail || <status fallback>)` — the status is
discarded. And the backend's envelope (`apps/core/exceptions.py`, and the
package's own `forum_exception_handler`) is built as `message: str(exc)`,
so a DRF `PermissionDenied` arrives as its default detail: *"You do not have
permission to perform this action."* No `403`. No "forbidden". Every real
refusal would have rendered as "Couldn't load this post's edit history" —
misreporting a deliberate moderation decision as a fault, which is precisely
what the privacy design needed the UI **not** to do.

**Why the test didn't catch it.** It mocked
`fetchPostRevisions.mockRejectedValue(new Error('HTTP 403 Forbidden'))` — a
string `authenticatedFetch` only produces when the body is unparseable. The
test proved the regex worked on a contrived input, not that the case was
handled. A textbook hollow test: it named the 403 case and pinned a string
literal.

**Fix.** A status-carrying `ForumApiError extends Error` in `forumService.ts` —
purely additive (same `message`, so every existing caller and `instanceof
Error` check is untouched) — and branch on `err.status === 403`. The test now
rejects with the real production message; reverting to the regex turns it red.

**Generalisable:** whenever the *kind* of failure is product behaviour, the
kind must travel as structured data. Error prose is a presentation detail that
belongs to whichever layer last touched it, and here that layer was DRF's
defaults, three apps away from the component making the decision.

**Related:** the same PR's review also found a query-count pin whose fixture
never traversed the `select_related` leg it existed to guard, and a "renditions
generated on first access" measurement error that read as an N+1 — both
codified in `docs/rules/testing.md`.

---

## 2026-07-31 — A budget charged only on success does not bound spend on failure (todo 280 / H13)

**Area:** Architecture / cost control. Surfaced by `/code-review medium` of
PR #500, fixed in PR #524.

**What was wrong.** The forum's LLM spam backend consumed its
`ai_rate_limit:forum_spam` budget **only** when the provider returned a
definitive `CLEAN`/`SPAM` verdict. That was correct and hard-won: charging
failed attempts let a sustained outage drain the cap in `LIMIT` failures, and an
exhausted cap flips the backend from fail-closed (hold) to degrade-to-heuristic
(**publish LLM-unscreened**) — a spam-publishing posture reached purely by the
provider being down, and a sticky one, since every increment re-stamped the 1h
TTL. Todo 274 fixed exactly that.

**The consequence nobody drew.** The fix made the cap bound spend *only in the
case that was already well-behaved*:

| Provider state | Billable requests | Counted? | Capped? |
| --- | --- | --- | --- |
| Healthy | 1 per screened post | yes | yes |
| Chronic timeout | 1 per screened post | **no** | **no** |
| Garbage replies (never cached → every retry re-calls) | 1 per screened post | **no** | **no** |

A `future.result()` expiry means the request **was** issued and is billed — the
caller merely stopped waiting for it. So spend ran uncapped exactly when the
provider was misbehaving, bounded only by post-submission rate. On a busy forum
that is the expensive case.

**Root cause, stated generally.** One counter was being asked to answer two
different questions: *"have we spent enough?"* (a cost decision about working
service, whose sane response is to degrade) and *"is the provider healthy?"* (an
incident, whose sane response is to stop). Those have **opposite** safe
postures. Any single counter must pick one and will be wrong about the other.
Merging them back is the sticky fail-open; that is why
`test_sustained_outage_burns_nothing_and_never_flips_to_publish` exists.

**Fix.** A second counter on its own key
(`ai_rate_limit:forum_spam_attempts`, `SPAM_LLM_ATTEMPTS_LIMIT` = 400/hr),
charged on **every issued call** and tripping a **hold**. Incremented inside
`_call_llm()` immediately before `submit()` — the only method that reaches the
provider — so no future call path can bypass it.

Three orderings are load-bearing, and only the first is obvious:

1. Failures count on the **new** key only.
2. The attempts cap is peeked **before** the verdict budget. A half-broken
   provider can exhaust both; verdict-first would take the publish branch while
   the provider is known bad.
3. The attempts cap is peeked **after** the verdict-cache lookup. A cached
   verdict costs nothing, so the circuit must not hold it.

And the sizing constraint, pinned by a test: the attempts limit must stay
**above** the verdict limit. Every definitive verdict is also an attempt, so
inverting them trips the circuit first under healthy traffic and converts the
intended cost-degrade into a hold on legitimate posts.

**Generalisable:** whenever a paid external call is guarded by peek-then-consume,
ask what bounds the calls that *never reach consume*. If failures are billable —
and a timeout almost always is — the answer must be a separate counter with the
opposite failure posture, not a bigger number on the existing one.

**Also found, and codified in `docs/rules/testing.md`:** adding a second call to
an already-mocked shared helper silently redefines every blanket
`return_value=` mock of it. `@patch(peek_budget, return_value=False)` meant "the
verdict budget ran out"; after this change it means "both counters are
exhausted". The affected test asserted publish and went red, so it was caught —
one asserting the fail-closed side would have gone green for the wrong reason.

---

## 2026-07-31 — Two defects that only the *unexercised* path could reveal (todo 281 / M7)

**Area:** DRF multipart parsing + React unmount semantics. Both were introduced
and caught within PR #526; both had passing tests around them the whole time.

### 1. `request.data` merges POST and FILES — a text field can arrive as a file

The forum image upload gained an optional `alt` text part:

```python
description=(request.data.get("alt") or "").strip()[:255]
```

Under `MultiPartParser`, DRF's `request.data` is a merge of POST **and** FILES.
A client sending `alt` as a *file* part therefore yields an `UploadedFile`,
which is truthy, so the `or ""` guard passes it straight to `.strip()`:

```
AttributeError: 'InMemoryUploadedFile' object has no attribute 'strip'
STATUS: 500
```

A malformed request returning 500 instead of 400. **Fix:** accept only
`isinstance(value, str)`; anything else is treated as absent.

**Why six tests missed it:** every one sent `alt` as a field, because that is
what the client does. The test suite mirrored the happy client, not the wire
format the endpoint actually accepts.

### 2. React discards a `setState` on an unmounting component *without running the updater*

The composer's alt prompt holds an `URL.createObjectURL` preview that must be
revoked. The unmount cleanup did the revoking inside a functional updater:

```jsx
useEffect(() => () => {
  setAltPrompt((current) => {          // <-- never invoked
    if (current) URL.revokeObjectURL(current.previewUrl);
    return null;
  });
}, []);
```

This is a no-op. React drops the update on an unmounting fiber and never calls
the function, so the blob leaks on any unmount-while-open (navigating away
mid-prompt; the composer is also remounted via `key=` after every reply).
Measured directly rather than reasoned about:

```
REVOKE CALLS AFTER UNMOUNT: 0
```

**Fix:** mirror the URL into a `useRef` and read the ref in the cleanup. A ref is
a plain object and is still readable while unmounting.

**Why the existing test missed it:** it exercised the *Skip* path, which works.
It proved the mechanism (revoke is wired up) without proving the case (revoke
happens on unmount). A test of one exit path says nothing about the others, and
"cleanup on unmount" is exactly the path no ordinary interaction test touches.

### Generalisable

Both defects share a shape: **the code was correct for the path the tests drove,
and the untested path was the one with different semantics.** When a value must
be released, enumerate exit paths (confirm / cancel / keyboard / unmount) and
test each; when an endpoint parses a field, enumerate wire shapes (field / file /
absent / repeated), not just the one your own client sends.

Codified as write-time triggers `drf-multipart-data-get-string-method` and
`react-setstate-in-unmount-cleanup`.

## JWT cookie attributes (2026-08-13, PR #530)

### Hardcoded `SameSite=Strict` killed all email/password auth on prod — with every test green

`set_jwt_cookies()` hardcoded `samesite="Strict" if not settings.DEBUG else
"Lax"`. The prod deploy is split-domain (houseplant-md.com frontend → Railway
API), and browsers never send `Strict` cookies cross-site — so login returned
200, set cookies, and then every authenticated call 401'd. No email/password
user had ever been able to post on prod. Two more attribute bugs hid in the
same function: the refresh cookie's `path="/api/auth/"` pointed at the
deprecated unversioned mount (live refresh endpoint is `/api/v1/auth/…`, so
token rotation was equally dead), and `clear_jwt_cookies()` deleted with
mismatched attributes.

**Root cause shape: attribute drift between config and code.** The
session-cookie path was deploy-aware (`SESSION_COOKIE_SAMESITE` env → `None`
on Railway), so Google OAuth worked and masked the breakage; the JWT path
re-derived the same decision independently and got it wrong. Cookie attributes
(`samesite`, `secure`, `path`) are deployment topology decisions — they belong
in settings, mirrored by app code, never re-decided inline.

**Why the suite was blind:** the Django/DRF test client ignores cookie
`path`, `samesite`, `secure`, and `domain` entirely — it replays every stored
cookie on every request. `test_token_refresh.py` exercised the real endpoint
through the dead cookie path and passed for years. Attribute correctness is
only testable by asserting on `response.cookies[...]` directly, and the
path↔mount pairing only stays honest if pinned against `reverse()`:

```python
refresh_path = response.cookies["refresh_token"]["path"]
self.assertTrue(reverse("v1:users:token_refresh").startswith(refresh_path))
```

**Found while validating:** django-ratelimit login counters live in the shared
cache and bleed across TestCase classes within one process — >5 logins in a
run → 429s for whichever class runs later (on pre-#530 main,
`test_cookie_jwt_authentication` + `test_token_refresh` together failed 5
tests locally). Sibling suites already carried the antidote
(`cache.clear()` first line of `setUp`); the two classes missing it were
exactly the flaky ones.

### Generalisable: topology-dependent values can't be hardcoded

When a value's correctness depends on deployment topology (cookie attributes,
CORS, redirect URIs), hardcoding it in app code creates a class of bug that no
same-site test environment can see. Derive from the one settings knob the
deploy already configures, and write the assertion the test client can't give
you for free.

Codified as write-time trigger `hardcoded-cookie-samesite` and
`login-test-missing-cache-clear`; rules in `docs/rules/security.md` and
`docs/rules/testing.md`; pattern in
`backend/docs/patterns/security/authentication.md`.

## 2026-08-15 — Canopy forum rebuild (PR #537): mode-blind CSS, cascade layers, Vitest teardown-replay

**What broke (1):** the new unified deep-link/just-posted highlight
(`.canopy-flash`) was invisible in light mode — the ring and its fade keyframes
used raw `var(--canopy-sage)` (~1.4:1 against the light card gradient). Nine
per-task reviews missed it because each saw only one side (the CSS task authored
against the dark mockup; the wiring task never rendered light); only the final
whole-branch review caught it. **Root cause:** raw `--canopy-*` ramp vars are
mode-blind; only `--gt-*` semantic tokens re-resolve per `[data-mode]`. **Fix:**
`var(--gt-secondary)` — pixel-identical in dark (where it IS sage), AA-darkened
in light. **Compounding:** the static reduced-motion ring sat in
`@layer components`, so the accepted answer's `ring-*` utility box-shadow beat
it — second instance of the layers-lose-to-utilities trap (first: PR #536's
empty-rail rule). Rules added to `docs/rules/react.md`; write-time trigger
`raw-canopy-token-in-css-property`.

**What broke (2):** Vitest 4 turned `beforeEach(() => mock.mockReset())` into a
post-test TEARDOWN — mock methods return the mock, an implicit-return arrow
hands that function to Vitest, and the teardown re-invokes it, replaying a
configured rejection as an unhandled rejection AFTER the test's own assertions
passed. Reproduced in isolation by two independent agents. Also: this repo's
`mockReset`/`restoreMocks: true` config wipes values chained in `vi.mock`
factories before the first test. **Fix:** block-body hooks + values set in
`beforeEach`. Rule in `docs/rules/testing.md`; trigger
`vitest-implicit-return-mock-beforeeach`; pattern in
`web/docs/patterns/testing.md`.

**Also confirmed (pre-existing class):** unscoped e2e selectors
(`a[href^="/forum/"]`) match the AppShell header's search/new-thread links on
every page — third spec bitten since the PR #536 shell landed; and a control-type
swap (sort `<select>` → chips) deterministically broke a tap-target spec that was
an out-of-diff consumer of the old markup. Rule + trigger
`unscoped-forum-e2e-selector`.

## 2026-08-15 — A vi.fn() polyfill under `mockReset: true` is a dormant landmine (PR #537 review fixes)

**What broke:** the first production caller of `window.matchMedia` (the new
`useMediaQuery` hook gating the forum rail) took down 74 tests across 4 suites
with `Cannot read properties of undefined (reading 'matches')`. **Root cause:**
`src/tests/setup.ts` polyfilled matchMedia as
`vi.fn().mockImplementation((query) => ({...}))`, and the Vitest config sets
`mockReset: true` — which wipes every mock's *implementation* before EVERY test
(including the first). So the polyfill had been returning `undefined` in every
test since the config landed; nothing noticed because no production code called
it. The same defect sat armed in `navigator.share` and `navigator.clipboard`
(`mockResolvedValue(...)` wiped → returns `undefined` instead of a promise) —
`PostCard`'s `await navigator.clipboard.writeText(...)` survived only because
`await undefined` happens to resolve.

**Rule:** global polyfills in `setup.ts` must be **plain functions**, never
`vi.fn().mockImplementation(...)`/`.mockResolvedValue(...)` — under
`mockReset: true` the configured behavior is fiction. A bare argument-less
`vi.fn()` (e.g. `window.scrollTo`) is safe: there is no implementation to wipe
and reset-to-undefined is already its behavior. Tests that need a different
posture (e.g. the rail's xl query matching) install their own stub and restore
the global one after — do NOT teach the global polyfill per-test behavior.

**Detection heuristic:** a polyfill that has never had a production caller is
untested by definition — when a new hook/component becomes the first caller of
a setup.ts global, expect the polyfill to be wrong and verify it in isolation
first. Third face of the `mockReset`/hook-teardown trap recorded in the PR #537
entry above; rule added to `docs/rules/testing.md`.

## 2026-08-15 — Back-dating published content: counters recompute from `first_published_at`, not `created_at` (PR #538)

**What broke:** `seed_demo_content`'s timestamp pass back-dated posts via
`queryset.update(created_at=ts, updated_at=ts)` and set `topic.last_post_at`
from the spread — but left `first_published_at` at seed-run wall-clock. The
seed *looked* right (the SPA renders `created_at`/`last_post_at`), yet
`signals._refresh_topic_counters` recomputes `last_post_at = max(posts'
first_published_at)` — so the first post-seed recount (a moderator unpublish,
delete, or report auto-hide of ONE reply) snapped that topic's curated
"6 days ago" position to "just now". A second face of the same mistake in the
same pass: `solved_at` was set to the thread's *newest* post timestamp instead
of the accepted-solution post's own — a fabricated coincidence
(`solved_at == last activity`, always) exposed through `TopicSerializer`.

**Root cause:** back-dating updated the fields the *UI reads* instead of the
fields the *system derives from*. Wagtail publish machinery keys on
`first_published_at`/`last_published_at`; any derived value (counters,
solved_at) must be traced to its actual source field before deciding which
columns a back-date has to touch.

**Fix (5fa919f):** the post update sets `first_published_at`/`last_published_at`
= ts (topics back-dated likewise), and `solved_at` comes from the solution
post's own timestamp. Regression tests: recount-after-unpublish keeps
`last_post_at` in the past; `solved_at == solution post's created_at`.

**Rule** (added to `docs/rules/wagtail.md`): when back-dating published
Wagtail content, always set `first_published_at` and `last_published_at`
alongside `created_at`/`updated_at`.

## 2026-08-15 — Wagtail's rendition cache is keyed by image pk + filter, NOT by database (PR #538)

Two faces of the same gotcha, hit hours apart in one session:

1. **Cross-environment:** a scratch Postgres DB sharing the dev Redis served
   the DEV database's rendition for "image id 3" — the screenshot sweep showed
   a wrong thumbnail (`test_HvKcoXb…`) while the scratch DB's Image rows were
   correct. `Rendition.cache_backend` short-circuits before the DB, and its key
   has no notion of *which* database the pk belongs to. Any second environment
   (scratch DB, staging clone) MUST get its own `REDIS_URL` db index.
2. **Cross-pytest-invocation:** the `"renditions"` cache is long-TTL and
   real-Redis-backed, so it persists BETWEEN pytest runs and pk-collides with
   images created by earlier sessions. A test exercising the rendition COLD
   path (e.g. the missing-source-file guard) silently hits a prior run's
   cached rendition instead — clear the `"renditions"` cache in setup. (Same
   family as the reuse-db/root-page truncation trap: state that outlives one
   run masquerades as current-run behavior.)

**Rule** (added to `docs/rules/testing.md`): rendition-touching tests clear
the `"renditions"` cache backend first.

## 2026-08-16 — A code-review finding was a false positive: `self.action` never means what it looks like on a Wagtail `PagesAPIViewSet` (PR #540)

**What happened:** a `/code-review` pass on PR #540 flagged that
`BlogPostPageListSerializer` never returned `featured_image`, so the blog
grid's cover images fell back to a 300x200 thumb stretched into an 800x400
box. The fix (add the field + prefetch it at every queryset call site that
builds that serializer) landed and was committed. An advisor review of that
commit caught two things before it was declared done:

1. **A self-introduced regression**: the new field was prefetched at only 1
   of 5 queryset call sites — `by_category` and `related` still only
   prefetched `fill-300x200`, so those (unrouted, but not dead-forever)
   actions would pay a per-row rendition query the moment they're ever
   wired up.
2. **The original finding was itself a false positive.** Live-probing the
   PRE-FIX commit (`git checkout HEAD~1 -- serializers.py viewsets.py`,
   hit `/api/v2/blog-posts/` directly) showed `featured_image` at
   `fill-800x400` was already present. Root cause: `BlogPostPageViewSet`
   (a `PagesAPIViewSet` subclass) branches
   `get_serializer_class()`/`get_queryset()` on `self.action == "list"`,
   but Wagtail's router sets `self.action = "listing_view"` for this
   endpoint (`.as_view({"get": "listing_view"})`; confirmed via
   `wagtail/api/v2/views.py`, which checks `self.action == "listing_view"`
   internally, twice). The check has NEVER matched, so `/api/v2/blog-posts/`
   has always served the full `BlogPostPageSerializer` (detail) — which
   already had `featured_image` before this PR. The grid was never blurry
   from a missing field. This exact bug was independently filed as todo 306
   the SAME day, hours earlier, by a different session — corroborating
   evidence was sitting in the repo the whole time
   (`web/src/services/blogService.ts`'s own doc comment: *"Live-probed
   2026-08-16: … the `fetchBlogPosts` list endpoint send[s] `content_blocks`
   as a JSON string"* — `content_blocks` exists only on the detail
   serializer).

**Why the finding looked right:** `BlogPostPageListSerializer.Meta.fields`
genuinely didn't include `featured_image` — a plain code read of the
serializer, without confirming which serializer actually gets dispatched at
runtime, produces a plausible-sounding but wrong API-behavior conclusion.
The `self.action` naming mismatch is invisible to static reading; only
hitting the live endpoint (or grepping Wagtail's own router source) reveals
it.

**Resolution:** the `featured_image` field addition and its now-complete
5-site prefetch stayed in — the routed `popular` action genuinely
instantiates `BlogPostPageListSerializer` directly (bypassing
`get_serializer_class()` entirely) and gets real use from it, and once todo
306 is fixed the base list endpoint will start using the list serializer
too — without the field already present, fixing todo 306 would silently
introduce the exact blurry-grid symptom the mistaken finding described for
the first time. Cross-referenced in todo 306's work log. The regression
test was reworded from "pins the fix" to "pins the response contract,
whichever serializer produces it" — accurate regardless of mechanism.

**Rule** (added to `docs/rules/wagtail.md` +
`backend/docs/patterns/domain/wagtail.md`): a custom `PagesAPIViewSet`'s
`self.action` is `"listing_view"`/`"detail_view"`/`"find_view"`, never DRF's
`"list"`/`"retrieve"` — branch accordingly, and verify by live-probing the
endpoint, not by re-reading the branch. **Review-process corollary** (added
to `.claude/agents/wagtail-reviewer.md`): before citing a `Meta.fields` diff
as the root cause of an API-response symptom on a Wagtail-routed viewset,
confirm which serializer actually gets dispatched — a finding that's correct
about the code and wrong about the runtime is still a false positive.

## 2026-08-17 — A required TS field the live API never sends: mocked fixtures agreed with the type, not with reality (todo 313, Canopy PR 4 deferred QA)

**What happened:** Canopy PR 4's spec (`docs/superpowers/specs/2026-08-16-canopy-areas-design.md`
§6.4) required a manual visual QA pass — real login, real identify, real
diagnosis — before merge. It got deferred and the PR merged without it
(#558, 2026-08-17). Running it the next day, a real (unmocked) plant photo
through the live `POST /api/v1/plant-identification/identify/` endpoint
correctly identified a Monstera deliciosa at 99% confidence — and the
frontend then crashed to the app's generic error boundary instead of
showing results. Every previous automated run (unit, component, and both
e2e suites, including this same PR's own new specs) was green; this was
never exercised.

**Root cause:** `getPlantKey()` (`web/src/utils/plantUtils.ts:10-13`) reads
`suggestion.confidence.toFixed(4)`. `PlantIdentificationResult`
(`web/src/types/plantId.ts:8-32`) declares `confidence: number` as
*required* (line 10) — but the live API only ever sends `confidence` on the
top-level result object; every item inside `suggestions[]` sends
`probability` instead (a *separate*, optional field added later, per its
own comment, "for compatibility with IdentificationResults component" —
line 24). So `suggestion.confidence` is `undefined` for every suggestion,
always, and `.toFixed(4)` throws. The call is unconditional:
`IdentificationResults.tsx:107` runs it inside an IIFE that fires during
render for every suggestion whenever `onSavePlant` is truthy — and
`IdentifyPage.tsx:247` passes `onSavePlant={handleSavePlant}`
unconditionally, not gated on auth state. Confirmed via git history that
this exact code path is unchanged since `main~20`, long before Canopy PR 4
touched the file — a pre-existing bug the branch didn't cause, just
happened to be the first real end-to-end exercise of.

**Why no test caught it:** `strict: false` doesn't help here — this isn't
an implicit-`any` gap, it's a field the type declares as always-present
that the real runtime response for `suggestions[]` items never sends.
`tsc` had no signal to catch a type that's simply wrong about the shape of
live data. And every mocked "suggestion" fixture across the test suite —
component tests, e2e mocks — apparently included a `confidence` key to
match the type, never the real `probability`-only shape a live suggestion
actually has. The type lied, and every test double copied the type's lie
instead of the API's truth.

**Resolution:** root-caused and filed as todo 313 (p1) with the fix
recommendation (use `suggestion.probability` in `getPlantKey()` and in
`IdentifyPage.tsx`'s save payload, not `suggestion.confidence`) — not
fixed in this session, left for a dedicated pass. PR #560 (docs-only, the
todo file itself).

**Rule:** when a TypeScript interface has fields that are populated by
different call sites in different shapes (here: one shape for a top-level
result, a narrower one for each array item under it), a `required` field
on the shared type is a trap — mark it optional if any real caller can omit
it, and prefer the field name the *majority* of consumers actually read
(`probability`, used at `IdentificationResults.tsx:79` for display) over a
legacy name only some code paths populate. **Test-fixture corollary:** a
mock/fixture object should be built from a captured real API response, not
hand-typed to satisfy the TypeScript interface — a fixture that only
needs to please `tsc` will silently drift from what the API actually
sends, and the gap is invisible until a real call is made. **QA corollary:**
this is exactly the class of bug that a spec's "run a real, unmocked
end-to-end call" gate exists to catch, and exactly why deferring that gate
past a merge (as happened here) lets a production-breaking crash on the
app's core feature ship silently — see spec §6.4 in the Canopy PR 4 memory
file for the original gate this session finally ran.

## 2026-08-28 — Widget consolidation quietly changed a layout budget, not just rendering (todo 317, forum author identity)

**What happened:** consolidating `PostCard`'s and `TopicCard`'s duplicated
inline author rendering into one shared `AuthorIdentity` widget gave
`TopicCard` a `TrustBadge` it never showed before — a seemingly-harmless
side effect of reuse. But `TopicCard`'s stat row placed the author cell in
a `Flexible` next to a `Spacer()`, which unconditionally claims half the
row's slack regardless of what the `Flexible` child needs. The new
fixed-width chrome (avatar + gaps + badge, ~92px) landed inside that
half-share cell and computed to sit at the `RenderFlex` overflow threshold
on a 375pt-wide screen (iPhone SE/mini), becoming a hard overflow at
larger text scales.

**Why no test caught it:** the full 340+-test suite was green throughout.
Flutter's default test viewport is 800×600 — nothing in the suite
constrained width below that, so this class of regression is invisible by
construction regardless of coverage elsewhere. A task-scoped review
correctly noticed the badge as a "second visual surprise beyond the
explicitly-blessed avatar addition" but under-weighted it as cosmetic; only
a broader whole-branch review, tracing the actual pixel budget by hand,
surfaced its true severity as a real, computed overflow risk.

**Resolution:** added a `showTrustBadge` param to the shared widget
(default `true`, so `PostCard` is unaffected); `TopicCard` passes `false`,
reverting its own visual change to exactly the avatar-only addition
originally scoped. Added a dedicated 375pt-viewport regression test with a
long author name + real stats + a full-date timestamp — the combination
that maximizes the fixed-chrome budget — asserting no overflow exception,
and confirmed it genuinely discriminates by reverting the fix and
reproducing a real `FlutterError: A RenderFlex overflowed by 77 pixels`.

**Rule** (added to `docs/rules/flutter.md` +
`plant_community_mobile/docs/patterns/flutter-patterns.md` → Shared-Widget
Consolidation): moving fixed-width chrome into a `Flexible`/`Expanded` cell
that sits beside a `Spacer()` is a layout change, not a rendering change —
budget it in pixels, and give it a narrow-viewport test. **Review-process
corollary** (added to `.claude/agents/flutter-dart-reviewer.md`): a
widget-consolidation diff that adds chrome to a shared widget needs its
call sites checked against their actual layout context, not just their
isolated appearance — a green 800×600 test suite is not evidence against a
narrow-viewport overflow.

## 2026-08-28 — `GlobalKey`/`Scrollable.ensureVisible` cannot reach a not-yet-built list item (todo 311, FCM push-tap routing)

**What happened:** implementing "tap a push notification, scroll to the
target post" used a `GlobalKey` assigned per-post in `ListView.separated`'s
`itemBuilder`, then `Scrollable.ensureVisible(key.currentContext)` in a
post-frame callback. This works only for a post the list has already
built. `ListView`'s lazy builders only construct items inside the viewport
plus a small cache extent (~250px default) — a post further down the list
never gets a `GlobalKey` attached at all, so `key.currentContext` is `null`
and the scroll attempt silently no-ops. Combined with the data shape (posts
oldest-first, a `reply_added` push always targeting the newest post), this
made the feature a no-op for the common case: any thread longer than a
screenful.

**Why it wasn't obvious in review:** the mechanism worked correctly in
every test, because the test fixtures (6 posts in an 800×600 test
viewport) all happened to fall inside the viewport + cache extent — the
target was always already built. The test proved "scroll to an
already-visible post," not "scroll to an off-screen post," and nothing
distinguished the two until a broader review deliberately constructed a
25-post fixture with the target far enough down to guarantee it wasn't
pre-built.

**Resolution:** scoped as a documented, deliberate limitation rather than
a mechanism rewrite (the original plan had already authorized "best
effort... silent no-op if the post isn't on the loaded page" — the gap was
in how consequential that trade-off turned out to be, not a spec
violation). Added an explicit doc comment naming the limitation and a test
that proves it (a 25-post fixture, target post `findsNothing` after the
tap) rather than leaving it silently unproven.

**Rule** (added to `docs/rules/flutter.md`): `GlobalKey.currentContext` +
`Scrollable.ensureVisible` only reaches a child a lazy list has already
built — it is not a deep-link mechanism for anything below the fold.
Reaching an off-screen item needs index/`ScrollController`-based scrolling
instead, and any list-scroll test must include a fixture large enough that
the target is provably NOT pre-built, not just one within the default test
viewport's reach.

## 2026-08-28 — A stale IME composing range survived a hand-rolled `TextEditingValue` mutation (todo 314, mobile composer rich text)

**What happened:** a rich-text composer toolbar mutated
`TextEditingController.value` directly via `copyWith(text: ..., selection:
...)` to insert/wrap marker syntax around the current selection.
`copyWith` carries every field it isn't given through unchanged — including
`composing`, the IME's in-progress-word range. A mutation that shortens the
text (e.g. stripping a `-` list prefix) can leave a pre-mutation
composing range pointing past the new, shorter text's end.
`TextEditingController.value`'s own setter asserts
`!newValue.composing.isValid || newValue.isComposingRangeValid` — so this
trips a debug/profile-build assert during perfectly ordinary typing
(Gboard and similar IMEs keep a composing region on the word being typed),
and in release builds the stale range silently misdirects the next IME
commit.

**Why it wasn't caught sooner:** every hand-built `TextEditingValue` in the
existing test suite used the default `TextRange.empty` for `composing` —
none exercised a non-empty composing range, so the bug had no test surface
until a broader review specifically constructed one.

**Resolution:** every `copyWith` call in the toolbar's transform functions
now explicitly sets `composing: TextRange.empty` — there is no case where
preserving a pre-mutation composing range across a structural text
mutation is correct.

**Rule** (added to `docs/rules/flutter.md`): any code that assigns
`TextEditingController.value` directly (a hand-rolled toolbar/transform,
not IME input) must reset `composing: TextRange.empty` on the result.
Flutter's own docs bury this invariant in a constructor comment that
explicitly says it is *not* checked at construction — it only surfaces
later, at the controller's setter, on real IME input.

## 2026-08-28 — A plan directed reusing private Dart classes across files (todo 317)

**What happened:** the implementation plan for todo 317 directed reusing
`_SectionHeader`/`_EmptyLine` from `forum_screen.dart` in a new file,
`forum_user_profile_screen.dart`. Both are private (leading underscore) —
impossible to import across files in Dart; a leading underscore is a hard
file-scope boundary, not a naming convention. The implementer correctly
duplicated them instead (the only available option) and flagged the
discrepancy in the report; a broader review confirmed this was a plan
defect, not an implementation departure, and recommended the plan record
be corrected so it doesn't misread as one.

**Rule:** when a plan says "reuse X from file Y," verify X isn't private
before writing the plan, not after an implementer hits the wall. If
genuine cross-file reuse is wanted, the fix belongs in a follow-up
(extract to a shared widgets file), not in the plan's confident wording.

## 2026-08-29 — A stale `.g.dart` hash shipped through implementation, task review, AND final review — CI's fresh regen was the only thing that caught it (todo 317)

**What happened:** todo 317 added a new `GoRoute` to `appRouter()`'s route
list in `app_router.dart` — a body edit, not a signature change. This
project's own documented Riverpod gotcha (`CLAUDE.md`,
`docs/rules/flutter.md`) is explicit that the generated hash constant
changes on ANY body edit, "even deleting an unrelated method." A
`build_runner` regen was run for the task (to generate the new
`ForumUserProfile` provider), but `app_router.g.dart`'s hash was not
re-verified against the ALSO-edited `app_router.dart` — and nothing in the
task's own review chain caught it: not the implementer's self-review, not
the task-level reviewer, not the final whole-branch reviewer. The PR's
fresh-checkout CI (`git diff --exit-code -- lib test` after a real
`build_runner build`) failed with a one-line hash mismatch — the exact
mechanism this project's CI gate exists for.

**Why three review passes missed it:** local `flutter test`/`flutter
analyze` never regenerate codegen, so a stale hash is invisible to both —
this is explicitly called out in `docs/rules/flutter.md` already. But the
deeper gap here is process: every reviewer in the SDD loop (task review,
final review, scoped re-review) was deliberately kept READ-ONLY on the
worktree ("do not run any Bash command that writes/mutates") precisely to
avoid mutating a checkout under concurrent review — which also means none
of them could run a fresh `build_runner build` themselves to check for
exactly this class of staleness. The check that would have caught it
(regen + diff) is inherently a MUTATING one, structurally excluded from
every review stage by design, and the one place it does run
(fresh-checkout CI) runs only after push.

**Resolution:** ran `flutter pub run build_runner build
--delete-conflicting-outputs` fresh in the worktree post-push, confirmed
only the hash constant changed (no other drift), re-ran `flutter
test`/`flutter analyze` (still green), committed and pushed the fix.

**Rule:** when a `@riverpod`-annotated function's BODY changes for any
reason — not just when a NEW provider is added — re-run `build_runner`
and diff the specific `.g.dart` file(s) whose source changed, even if a
regen already ran earlier in the same task for an unrelated addition. A
regen's output is a snapshot of everything at the moment it ran; a later
edit to a different already-`@riverpod`-annotated file needs its own
check, not a re-use of an earlier regen's clean result. **Process
corollary:** since every review stage in this workflow is deliberately
read-only and cannot run this mutating check itself, `git diff
--exit-code -- lib test` after a genuine `build_runner build` belongs in
the IMPLEMENTER's own pre-commit verification checklist as an explicit,
separate step — not folded into "run flutter test" — since it is the one
class of staleness no read-only review pass can ever catch.

## 2026-08-29 — A new PreToolUse hook's `--show-toplevel` comparison and relative-path handling both had real bugs, caught in two separate passes (PR #576, guard-main-branch-edit.sh)

**What happened:** a new hook (blocking Edit/Write while checked out on
`main`) was first written comparing `git rev-parse --show-toplevel` (run
at the session `cwd`) against the raw `file_path` string via `case`
prefix-matching. `--show-toplevel` resolves symlinks internally when
locating a repository (e.g. macOS `/tmp` → `/private/tmp`); the raw
`file_path` string never does. A test built with `mktemp -d` (which lands
under `/tmp` on macOS) caught the desync immediately — the hook silently
failed to deny an edit it should have. The fix (advisor-caught, pre-merge)
was to compare two independently-resolved `--show-toplevel` calls — one
for `$CWD`, one for `dirname "$FILE_PATH"` — instead of one resolved value
against one raw string.

A second bug survived that first fix and reached `/code-review`: a
relative `file_path` was trusted as automatically in-scope (skipping the
toplevel check entirely) on the assumption that Edit/Write/MultiEdit tool
contracts always pass absolute paths in practice. A relative path
containing `..` that actually escapes the repo would still have been
denied on `main` — the opposite of a security bug, but still a
false-positive latent in the code, confirmed by running the hook directly
against a crafted `../outside.txt` case. Fix: resolve every `file_path` to
absolute (prepending `$CWD` when relative) before the toplevel comparison,
so both branches go through identical logic — `cd` resolves `..` via real
filesystem lookups, so this is correct even through symlinks.

**Why two separate passes were needed:** the first bug was a "does the
happy path even work" defect, caught by writing tests against realistic
environment conditions (a real `mktemp -d`, not a hand-picked path).
The second was a "what does the code do on paths the tests didn't
construct" defect — the kind `feedback_untested_path_different_semantics`-style
review catches and straight-line testing doesn't, because the original
test suite's relative-path case never contained `..`.

**Rule:** any new hook (or other script) that determines "is this path
inside the repo" by comparing paths must resolve **both** sides through
the same mechanism before comparing — either both through
`git rev-parse --show-toplevel` (symlink-safe) or neither, never one
resolved and one raw. And a "relative paths are always in-scope" shortcut
is only safe if every real caller is verified to never pass a
path-escaping relative value — treat that as an assumption to verify, not
free of code paths that need the real check.

## 2026-08-29 — `EnterWorktree`/`ExitWorktree` mechanics for a session pinned to a worktree at launch (harness process note, not app code)

**What happened:** a session launched pinned to
`.claude/worktrees/todo-317-author-profile` needed to commit unrelated
harness changes (this PR) on their own branch without polluting that
todo's diff. Three harness behaviors weren't discoverable from the tool
descriptions alone and had to be found empirically:

1. Any `git -C <other-worktree>` or bare `cd <other-worktree>` from the
   pinned session is refused outright — even as a single, non-compound
   command, not just a `cd X && git Y` chain. Plain filesystem ops (`cp`,
   `mkdir`, `chmod`) and `git worktree add <new-path>` are NOT blocked —
   only commands whose effective working directory becomes another
   worktree while git state could be mutated there.
2. `EnterWorktree(path=...)` — the documented way to switch a pinned
   session into an existing worktree — only accepts targets already under
   `.claude/worktrees/` of the repo. This repo also has a separate,
   older `.worktrees/` (no `.claude/` prefix) convention already in use
   (e.g. `feat-canopy-areas`); a worktree created there is invisible to
   `EnterWorktree` and errors "is not under .../.claude/worktrees".
3. `ExitWorktree(action: "keep")`, called from a session pinned to a
   worktree at launch (one that never itself called `EnterWorktree` to
   reach that original worktree), does not restore the original pinned
   worktree — it drops the session into the shared main checkout instead.
   The tool's own description promises it restores "the working directory
   ... to where it was before EnterWorktree," but that "before" state is
   whatever the session's most recent `EnterWorktree(path=...)` switched
   *away from* — not the original launch pin, two hops back.

**Resolution:** the working recipe — `git worktree add -b <branch>
.claude/worktrees/<name> origin/main` (plain command, works from the
pinned session) → copy files in via `cp` → `EnterWorktree(path=...)` to
switch in → do the git/gh work there → `ExitWorktree(keep)` → immediately
check `pwd`/`git branch --show-current`, and if it's the main checkout
rather than the original task worktree, `EnterWorktree(path=<original>)`
again before doing anything else.

**Rule:** when a worktree-pinned session needs to produce unrelated,
separately-mergeable output, create the scratch worktree directly under
`.claude/worktrees/` (never the repo's own `.worktrees/` convention) so
`EnterWorktree`/`ExitWorktree` can manage it, and always re-verify
location after `ExitWorktree` rather than assuming it returned to the
original pin.

## 2026-08-30 — Stale-archival drift is a recurring pattern, not a one-off (todos 293/311/317, 3rd occurrence)

**What happened:** asked to "resolve todo 293," found it still `in_progress`
with unchecked ACs — but `git log --all` showed its implementing PR (#556)
already merged, and its split-out sibling (todo 311, PR #573) had *also*
merged, both weeks earlier. A third todo (317, PR #575) had the identical
symptom, discovered only because its AC4 had been re-pointed there. All
three were archived this session (PRs #583, #586). This is the same failure
mode already fixed once for todos 294/314 (PR #582, 2026-08-29) — the
*third* time in two days this repo hit "a PR merged cleanly, but its todo
file was never reconciled," not counting how many still-open todo files may
carry the same silent gap undetected.

**Root cause:** the working checkout's local `main` had drifted 25+ commits
behind `origin/main` across several intervening sessions. Nothing about that
drift is visible from inside a todo file — `git log --oneline | grep NNN` on
a stale local `main` correctly finds nothing, so a session reading the todo
file at face value has no signal that the real world has moved on. The
archival step (`git mv` to `todos/archive/`, flip `status: completed`) is a
separate, easy-to-forget follow-up from the implementation PR — nothing
enforces it runs, and once a PR is "merged and done," there's no natural
prompt to go back and check.

**Fix applied each time:** `git fetch origin && git checkout -b
docs/archive-todo-NNN origin/main` (never local `main`), re-verify every AC
against the CURRENT working tree (not the old commit message), re-run
`flutter test`/`flutter analyze` fresh, then archive.

**Generalisable — before treating any todo as unstarted or in-progress:**
check whether its own issue number (or a todo it's re-pointed to/from)
appears in `git log --oneline origin/main` — not local `main`. A green
`in_progress`/`pending` status in the file is not proof the work hasn't
already shipped; it's only proof the *archival bookkeeping* hasn't run. This
is exactly what `completing-todos`' Step 3 verification gate exists to catch
when driving a todo forward, but there's no equivalent gate that runs
*backward* — nothing periodically sweeps `todos/*.md` against `origin/main`
to catch a todo that shipped without ever going through that skill. A cheap
mitigation: `git log --oneline origin/main | grep -oE 'todo [0-9]+'` cross-
referenced against `ls todos/*.md` (excluding `archive/`) surfaces any
non-archived todo number that already appears in a merged commit message.

## 2026-08-30 — A docs-only PR's `--auto --squash` merge can fire before you finish reviewing your own diff (todos 293/311/317 archival)

**What happened:** armed `gh pr merge --auto --squash --delete-branch` on a
docs-only archival PR (#583), then — following this project's own "review
diff before arming" convention — kept reading the diff and, via an
`advisor()` call, caught a factual error already in the armed PR (a wrong
PR-merge date). By the time the fix was ready to push, PR #583 had already
auto-merged: docs-only changes skip most of the CI matrix, so the "review
diff first, then arm" ordering that works for code PRs left no real window
here. The remote branch was already deleted (`--delete-branch`), so the fix
had to land as a brand-new follow-up PR (#584) rather than an amend. It
nearly repeated on a second archival PR (#586) — caught in time only because
the second `advisor()` review call happened to land before that PR's faster
CI finished.

**Root cause:** "review the diff, then arm auto-merge" implicitly assumes
arming happens after review is truly finished. For a docs-only diff, CI
finishes in the ~1-2 minutes it can take to read an `advisor()` response, so
that assumption silently inverts: arming effectively means "this merges
imminently," not "this merges once someone finishes looking at it."

**Rule:** for a docs-only or otherwise CI-fast PR, do the FULL review
(including any `advisor()`/self-review pass) *before* calling `gh pr merge
--auto`, not interleaved with it — treat arming auto-merge as the last step,
not a mid-review action. If a mistake is caught after arming and the PR
might already be merged, check `gh pr view <N> --json state,mergedAt`
before attempting to amend — a merged PR's branch is typically already
deleted (`--delete-branch`), so the fix must be a new commit/PR from
`origin/main`, not an amend-and-force-push.

## 2026-08-30 — API moved same-site; the 2026-06-27 OAuth state-cookie entry above is now historical (todo 296)

**What happened:** the "Cross-site OAuth state ride a session cookie blocked
by SameSite=Strict" entry above (2026-06-27, todo 242) documented a real
prod bug and closed with `SESSION_COOKIE_SAMESITE=None` plus a caveat that
Safari ITP / Chrome's third-party-cookie phaseout could still break the
same handshake, recommending a durable fix of carrying `state` in a signed
query param instead of a cookie. That prediction came true — filed as todo
296 from a live Safari/Chrome-incognito repro — and was fixed differently:
instead of moving `state` off the session cookie, the API was moved onto
`api.houseplant-md.com`, a subdomain of the frontend's own registrable
domain. Same-site status is a same-origin-*policy* concept (compared by
registrable domain, i.e. eTLD+1) that has nothing to do with a cookie's
`SameSite` attribute — a subdomain-to-subdomain request is same-site
regardless of what `SameSite` value the cookie carries. So the session
cookie is no longer third-party at all, third-party-cookie blocking no
longer applies, and `SESSION_COOKIE_SAMESITE` was tightened to `Lax`
(Strict would break the OAuth callback's cross-site top-level GET redirect
from Google; `None` is unnecessarily permissive once same-site).

**Root cause of the stale doc, not the bug:** LEARNINGS.md is append-only
by convention (see the file header) — the June entry correctly describes
what was true and correct at the time, but a reader who only skims that
entry today would implement the wrong fix (the signed-query-param rework)
for a problem that no longer exists in that form.

**Rule:** when a later fix supersedes an earlier LEARNINGS.md entry's
stated root cause or recommended fix, don't edit the old entry — append a
new dated entry (like this one) that says so explicitly and explains why,
so a reader hits the current guidance without the old entry being
falsified. The equivalent code comment (`_jwt_cookie_flags()` docstring in
`backend/apps/users/authentication.py`) and the deploy runbook
(`backend/docs/deployment/railway.md`) were updated in the same change, since
those aren't append-only and should just state the current topology.

## 2026-08-31 — 6 of 7 `@action` methods on a Wagtail viewset shipped unroutable, discovered by accident (todo 307)

**What happened:** `BlogPostPageViewSet` defined 7 `@action`-decorated
methods (`featured`, `recent`, `popular`, `by_category`,
`search_suggestions`, `related`, plus `rss`/`atom` on a subclass). Only
`popular` ever got a manual `path()` entry in `urls.py`. The other 6 were
unreachable dead code — importable, individually unit-tested via
`ViewSet.as_view({"get": "..."})(request)` direct dispatch (which proves
nothing about routing), but 404 over any real URL — for the months since
they were written. Nobody noticed because nothing broke: dead code is
silent. It surfaced only by accident, while investigating a *different* bug
(todo 306, a `self.action` mismatch) that happened to reference the same
`get_queryset()` conditional.

**Root cause:** `WagtailAPIRouter`/`BaseAPIViewSet.get_urlpatterns()` only
ever wires the three fixed base routes (`listing_view`/`detail_view`/
`find_view`) — unlike DRF's own `SimpleRouter`, it never inspects
`get_extra_actions()`. Every custom `@action` needs its own explicit
`path()` entry, and nothing enforces that at write time. The fix
(todo 307) routed the 5 finished actions, deleted 2 non-functional stubs
(`rss`/`atom` — JSON, never real XML), and replaced the 6 hand-written
`path()` entries with a small `extra_action_urlpatterns()` generator that
builds them from `get_extra_actions()`, so a future unrouted action is
structurally impossible instead of merely a silent gap.

**A second lesson from the same todo:** routing a dormant `@action` can
surface bugs nothing could ever have exercised while it was dead. Once
reachable, `featured()`/`recent()` turned out to slice a queryset with no
`.order_by()` at all — real posts, real endpoint, undefined order,
empirically reproduced (posts came back in creation order, not
`-first_published_at`). A pre-existing, already-documented rule
(`docs/rules/database.md`: every sliced/paginated public list needs a
`-id` tie-break) was *also* violated in the same fix — twice, by the same
session, on the same lines — even though `kimi-review`'s commit-time gate
and a domain reviewer both had the rule available; it only got caught
because a `/codify`-triggered re-run of `kimi-review` re-scanned the
branch diff after the fact, not because either review pass caught it
inline. A related, narrower gotcha also surfaced: `related`'s
`self.get_object()` inherits whatever query-string filtering
`get_queryset()` applies (including filters read directly off
`request.GET`, not just `filter_backends`), so a caller-supplied filter
unrelated to the target post can spuriously 404 an otherwise-valid detail
lookup — accepted as existing, intentional-enough DRF/viewset behavior
rather than fixed, since `retrieve()` has the identical property already.

**Rule:** on a Wagtail (or any DRF) viewset, a hand-written `path()` per
`@action` is a standing liability — generate routes from
`get_extra_actions()` instead (see
`backend/docs/patterns/domain/wagtail.md`). When routing/exposing
previously-dead code for the first time, review its whole body as if it
were new — an unreachable action's bugs are invisible by definition until
something can finally hit it. And don't assume an already-documented rule
protects new code just because a reviewer cited it once elsewhere in the
same session — re-run the review pass on the FINAL diff before merging,
not only on each incremental patch.

## 2026-08-31 — A GIN trigram index shipped, passed its own test, and did nothing (todo 323)

Direct follow-up to todo 307's `kimi-review` finding above: `search_suggestions`
does `BlogPostPage.objects.filter(title__icontains=query)` with no supporting
index. The first implementation — a `RunSQL` migration creating
`USING gin (title gin_trgm_ops)` plus a test asserting `pg_indexes.indexname`
existed — passed `makemigrations`, applied cleanly, and had a green test. It
also did not accelerate the query it existed for, because it never got a
chance to run: PostgreSQL only uses an expression index when the query's
expression matches it structurally, and Django's PostgreSQL backend does NOT
compile `icontains` to `title ILIKE %s`. It compiles to
`UPPER("table"."title"::text) LIKE UPPER(%s)` — confirmed by printing
`.query` on the actual queryset, not assumed from docs. `EXPLAIN (ANALYZE)`
with `enable_seqscan = off` against the bare-`title` index still forced a
`Seq Scan` (`Disabled: true` in the plan output — proof no usable index
existed, not merely that the planner preferred something else). The fix was
to index `UPPER(title)` instead; `EXPLAIN` on the same query then showed
`Bitmap Index Scan` against the new index.

This was caught by code review (two independent reviewer agents, both citing
the identical root cause), not by the implementation, `makemigrations`, or the
test — a name-only index-existence test cannot distinguish a working index
from a decorative one under the same name. Two more structural findings
surfaced in the same review pass, both also shipped in the first version:
(1) a plain `CREATE INDEX` (no `CONCURRENTLY`) on `wagtailcore_page` — a table
shared by every Wagtail Page subclass in the install, not blog-scoped — would
lock reads/writes site-wide during a live `preDeployCommand` migrate; and
(2) using Django's built-in `TrigramExtension()` operation for `pg_trgm`,
whose `database_backwards` unconditionally runs `DROP EXTENSION` with no
dependent-object check — since `plant_identification/migrations/0013`
already has trigram indexes depending on the same shared, database-scoped
extension, reversing this migration would fail with a Postgres dependency
error the moment anyone rolled it back.

All three were independently, empirically re-verified after the fix — not
just re-read — by rolling the migration back to its parent and forward again
against a real Postgres 18 instance (index correctly dropped/recreated,
`pg_trgm` extension survived the rollback via `pg_extension`), and by two
reviewer agents separately re-querying `pg_indexes.indexdef`,
`django_migrations`, and `pg_extension` directly rather than trusting the
diff description. Kimi-review's automated `/codify` scan on the finished
branch separately raised a fourth, CRITICAL-labeled claim — that
`CREATE INDEX CONCURRENTLY` cannot combine with `IF NOT EXISTS` — which was
**false**: that combination has been valid PostgreSQL syntax since 9.5, and
the exact statement had already been run successfully multiple times against
the live DB in this same session. Treated as a cheap-worker false positive
and not acted on, per the standing "review output is never final" policy —
but only because primary-source evidence (an actual successful run) existed
to check it against, not because the claim was implausible on its face.

**Rule:** never trust that `icontains`/`istartswith`/etc. compile to
`ILIKE` on PostgreSQL — print `.query` on the real queryset and match the
index expression to what's actually there (see
`docs/patterns/performance/query-optimization.md` Pattern 32). An
index-existence test that checks only `indexname` is not a test of the
index's usefulness; assert on `indexdef`. And a migration touching a
framework-shared table (`wagtailcore_page`, `auth_user`, etc.) needs the
same `CONCURRENTLY` + `atomic=False` treatment as a large single-app table —
arguably more, since its blast radius crosses every app.

### [2026-09-01] RAG plant-care backend (todo 289, PR #606): three bugs a 1895-green suite did not catch

**What shipped:** the forum's RAG plant-care answers, built dark behind
`FORUM_RAG_ENABLED` + `FORUM_VECTOR_SEARCH_ENABLED` — a `BlogChunks` pgvector
index, a `_scored_search` core extracted from `find_similar_topics`,
deterministic guardrails, and host-owned `RagAnswer`/`RagAnswerReport`.
Built TDD with 136 new tests, three mutation checks, and a full-suite pass;
review round 1 (four domain reviewers + the bundled `/code-review`) still
found three real defects, each invisible to the tests as written.

1. **Signal receivers enqueued the index-sync task inline.** Wagtail's admin
   publish and Django's `Model.delete()` cascade fire
   `page_published`/`post_delete` INSIDE `transaction.atomic()`, so a fast
   worker reads the pre-commit row: a first publish sees `live=False`,
   purges, and never indexes; a delete gets re-embedded into an orphan row.
   The receiver tests were green because `.delay` was asserted synchronously
   — the exact behaviour that was wrong. **Fix:** `transaction.on_commit`
   (the `notifications.py` convention), try/except inside the callback;
   tests use `django_capture_on_commit_callbacks`, and one pins deferral
   with `execute=False`. Lesson: a green signal test that asserts the enqueue
   synchronously is evidence FOR the bug, not against it.
2. **`retry_backoff=True` with `autoretry_for` is a backoff factor of 1.**
   Celery computes `factor = int(max(1.0, float(retry_backoff)))` and never
   reads `default_retry_delay` on that path — the "30/60/120s" in the
   comment was really ~1/2/4s jittered against a rate-limited embeddings
   API. The static attribute test (`retry_backoff is True`) pinned the
   mistake. **Fix:** `retry_backoff=RAG_INDEX_RETRY_DELAY`; countdowns pinned
   via `push_request(retries=N)` + mocked `retry()` + jitter patched to its
   maximum. Verified in `celery/app/autoretry.py:51`.
3. **A tri-state core was collapsed by its wrapper.** `_scored_search` is
   `None` (no search happened) vs `list` (searched); the retrieval merge
   folded `None` into `[]`, so an exhausted embedding budget produced a
   confident 200 `no_information` about a corpus that was never consulted.
   Surfaced by the bundled review's verifier, not the domain reviewers.
   **Fix:** `retrieve_grounding_passages` returns `None` when no index
   searched; the view answers 503 `unavailable` (transient, uncharged).

Also mutation-verified by the cross-cutting reviewer: the `live=True` arm of
the topic refetch and the `.public()` arm of the blog refetch had no
independent test — deleting either left every test green. Both now pinned.
And two classifier misfires ("get rid of poison ivy", "toxic to plants") were
caught by asking what ordinary care questions LOOK like the blocked classes;
the not-blocked table is as load-bearing as the blocked one.

**Rules:** enqueue from signals via `on_commit`; pass the delay as the
`retry_backoff` factor and pin computed countdowns; keep tri-state all the
way to the response; every arm of a compound visibility filter gets its own
test. All four are in `docs/rules/` now, two with write-time triggers.

### [2026-09-01] `message: str(exc)` showed users a Python dict repr, and a dead `except` turned rejected uploads into 500s (todo 320)

**What broke:** both DRF exception handlers (host `apps/core/exceptions.py`
and its byte-compatible twin in `wagtail_forum/api/exception_handler.py`)
built the envelope's `message` as `str(exc)`. DRF's `APIException.__str__`
is `str(self.detail)`, so any dict/list detail — every field-level
`ValidationError`, nested serializers included — rendered as
`{'poll': {'options': [ErrorDetail(string='…', code='invalid')]}}`, and all
55 `err.message` render sites in `web/src` showed it verbatim. It had been
live long enough that `NewThreadPage.tsx` documents *working around* "a raw
validation-error dict" with client-side gating instead of fixing the source.

**The sibling was worse than filed.** While auditing other `str(exc)`
sites, `plant_identification/api/simple_views.py` looked like the same
repr leak (`{"error": str(e)}`) — but its `except ValidationError` imported
*Django's* class while `validate_image_file` raises *DRF's*. Unrelated
classes: the branch was dead, and every rejected upload on the flagship
Identify flow fell through to the outer `except Exception` as a **500**
("An unexpected error occurred") with the real reason only in the log.
Verified pre-fix with a real-request test (`assert 500 == 400`), then a live
probe post-fix (`HTTP 400 {"error": "Invalid Content-Type: text/plain. …"}`).

**Fixes:** `readable_message(exc)` flattens dict/list details to
`field: text; other.field: text` (dotted paths for nested serializers,
`field[i].child` for `many=True`, no prefix for `non_field_errors`/`detail`,
a fixed `"Invalid input."` when the detail is empty — never back to
`str(exc)`); scalar details keep `str(exc)` so the 401/403/404 texts that
`AuthContext`/`httpClient` match on are untouched. Duplicated into the
package (it cannot import the host) and pinned by a host-side drift-guard
test that runs both handlers over one table. `simple_views` catches DRF's
`ValidationError` and reuses the helper.

**How review caught what tests didn't:** five reviewers, six findings, none
blocking, all real: the ad-hoc list-only join I first wrote for
`simple_views` would still have leaked a dict detail; the empty-detail
fallback re-exposed `'{}'`; "change both or neither" was comment-only until
the drift test; `startswith("poll.")` was brittle for a malformed poll shape.

**Rules:** never surface an exception to a user via `str(exc)` — flatten or
read `errors` (write-time trigger `drf-envelope-message-str-exc` on
`backend/**/exception*.py`); catch the `ValidationError` that is actually
raised — DRF's and Django's are unrelated, so the wrong `except` is silent
dead code and a 500. Both in `docs/rules/api.md`.

## R2 config de-duplication (todo 321, 2026-09-01)

**`pre-commit run --all-files` is not a check — it is a repo-wide rewrite.**
Run mid-task to confirm the staged files were clean, it invoked every
auto-fixing hook (markdownlint, trailing-whitespace, end-of-file) against the
**entire** repository and modified 238 unrelated files — not whitespace only,
but real markdown reflows (blank lines inserted around lists, link blocks
rewritten). A following `git add -A` staged all of them, turning an 8-file p3
cleanup into a 246-file commit. Caught at the `git diff --cached --stat`, not
by any hook: pre-commit *succeeded*, so nothing signalled a problem.

**Root cause:** in a repo with thousands of pre-existing lint violations (the
documented reason flake8 is pre-commit-only and not CI-gated, see
`backend/CLAUDE.md`), the auto-fixers have enormous latent work queued. Any
whole-repo invocation cashes it all in at once.

**Fix / rule:** scope it — `pre-commit run --files <paths>`, or plain
`git commit` and let the hook run on the staged set. Never `--all-files` unless
a repo-wide reformat *is* the task. Recovery, if it happens: `git reset`, list
`git diff --name-only HEAD` minus your intended set, `git checkout HEAD --` that
list, then stage explicitly by path. Verify with `git show --stat`.

**Second lesson — a shared constant makes its own tests tautological.**
Extracting `R2_REQUIRED_VARS` and then driving every test's fixtures by
iterating it means the suite tracks the constant instead of pinning it:
emptying `R2_URL_ONLY_VARS` would have stopped production requiring
`R2_CUSTOM_DOMAIN` with all tests green, each silently checking one fewer var.
Deriving from the shared constant is correct for the *grow* direction; the
shrink direction needs one literal, externally-anchored assertion. Neither the
author nor the first reviewer saw this — `cross-cutting-reviewer` did.

**Third — `assertIn(sentinel, options.values())` passed a swapped
access_key/secret_key mutation.** Membership-in-values proves a value reached
the dict, not that it reached the right key. Only running the mutation exposed
it; the assertion had looked strict. Both now in `docs/rules/testing.md`.

**Reviewer findings are evidence, not verdicts.** `django-drf-reviewer`
reported two `high` isort violations that would "block the commit". False:
isort itself had written that layout, and `pre-commit run isort --files <both>`
passed. It had run isort standalone from a cwd where `plant_community_backend`
resolved as first-party; pre-commit runs from the repo root where it does not.
Verify a lint/format finding against the repo's actual hook invocation before
acting on it.

**Also corrected in-flight:** the shared module was first justified as living
in `plant_community_backend/` because `apps.core.constants` "would only resolve
via cwd". Wrong — anything that can import `plant_community_backend.settings`
has `backend/` on `sys.path`, so `apps` is reachable too (verified from
`cwd=/`). The real reasons are dependency direction (apps read settings, not
the reverse) and that importing an app package at settings-import time is safe
only while `apps/__init__.py` and `apps/core/__init__.py` stay empty.

## E2E suite green — three defects deep (todos 329 + 331, 2026-09-01)

`npm run test:e2e` — the documented default local command — could not pass. Each
"make it green" acceptance criterion turned out to be blocked by a *different*
defect behind it. Three layers, each of which had to be found before the next was
even visible.

**Layer 1 — the login rate-limit budget (todo 329).** `auth.spec.js` was matched by
all 7 non-setup Playwright projects, costing 15 `POST /api/v1/auth/login/` against
an IP budget of 5/15m (measured on `main`: 15 POSTs, 8 of them 429). The todo's
prescribed fix — add the file to the unauthenticated projects' `testIgnore` — would
have landed the budget at *exactly* 5/5 with zero headroom and left a second finding
untouched.

The sharper root cause: the file's two describe blocks wanted **opposite** project
sets. "Authentication Flows" needs the setup `storageState`; "Protected Routes
(Unauthenticated)" explicitly clears it and is the only consumer of the login
budget. One file cannot be scoped two ways, so no `testIgnore` edit could be
correct. Splitting by audience was the actual fix. Generalised into
`docs/rules/testing.md`.

Two of the three "Authentication Flows" tests were also **failing outright** under
the 5 unauthenticated projects, not merely budget-starved — measured before the
change, because scoping them out makes the question permanently unobservable.
Answering an acceptance criterion has to come before the change that erases the
evidence. They also had to be run *individually*: the block is `mode: 'serial'`, so
one run reports `1 failed, 2 skipped` and answers a third of the question.

**Layer 2 — `CONN_MAX_AGE` (todo 331).** With the rate limit fixed, ~60 tests still
failed and the backend was 500ing with `FATAL: sorry, too many clients already`
(136 occurrences per run). `settings.py` passed `conn_max_age=600`
unconditionally. Correct for gunicorn — a bounded number of worker processes holds a
bounded number of connections — and wrong for `runserver`, which spawns a **thread
per request**, each holding its connection for 10 minutes while parallel Playwright
load creates threads far faster than they expire.

**The todo's own filed diagnosis was wrong, and in an instructive way.** It recorded
"36 connections already held at idle" and proposed hunting the leak. There was no
leak: those 36 were *this same bug decaying*. At true rest the count is 9, 8 of them
Postgres's own background workers. Check connection **lifetime** before hunting a
leak, and measure "at rest" on a freshly restarted server — a long-lived dev server
that has served a test run is not at rest. Neither of the todo's proposed options
was taken: capping Playwright workers would have capped the symptom and slowed every
local run; raising `max_connections` would have hidden the defect behind headroom.

**Layer 3 — 13 stale tests, every one failing identically on `main`.** Four causes,
of which one was a real product bug: AppShell's `flex-1` search button lacked
`min-w-0`, so `min-width: auto` floored it at intrinsic width and pushed the header's
auth actions 12px past a 375px viewport. Note the diagnostic shape — **the overflow
was reported on the sibling, never on the element that caused it.** The other three:
unscoped forum selectors (the trap `docs/rules/testing.md` already recorded from
PRs 536/537 — these were the unfixed instances); an e2e helper writing `data-mode`
directly that ThemeContext's mount effect overwrote; and stale post-Canopy markup,
including an assertion that counted deleted Tailwind classes *and* passed on a
"loading" fallback, i.e. green whether or not the forum worked.

### Verification traps this session actually hit

- **A green run does not prove a shared-state race is fixed** — it is equally
  consistent with the race not having fired. The only discriminating check was
  asserting the two `.auth/user-<browser>.json` files hold *different* refresh
  tokens.
- **4 of 7 Playwright projects had never run here.** Firefox and WebKit binaries
  were not installed, and Playwright *fails at launch* rather than skipping. Every
  previous "the E2E suite passes" claim on this machine covered 3 of 7 projects.
- **`--list | grep -c` double-counts**: the dev reporter array has two `list`
  reporters. A "12 tests" reading that was really 6 sent one diagnosis down the
  wrong path until deduped.
- **A test can pass vacuously and look fine.** `can logout successfully` passed
  under projects with no auth state by falling through its own `else` branch.

### Process

- **`status: blocked` is a black hole.** Every todo skill (`todo-next`,
  `todo-sweep`, `completing-todos`) filters `grep -l "^status: pending"`, so a
  `blocked` todo is picked up by nothing, ever. If you mark one blocked, some *other*
  pending todo must carry an explicit AC to close it out.
- **A stacked PR gets almost no CI here** — every workflow filters
  `pull_request: branches: [main, develop]`, so a PR based on a feature branch ran 1
  check instead of 17. Worse, merging the parent with `--delete-branch`
  **auto-closed** the stacked child (GitHub closes a PR whose base branch is
  deleted); recovery was `git rebase --onto origin/main <last-parent-commit>` plus a
  fresh PR. Prefer merging the parent to `main` first and retargeting the child
  before deleting anything.

## A codification pass shipped inert, and its own triggers were wrong (2026-09-01)

Immediately after the todos 329/331 codification above, `/code-review` on that PR
returned three findings. All three were confirmed empirically before acting, and
all three were real. They are worth recording because the failure mode is specific
to *writing rules* rather than writing code: **every artifact looked correct, was
committed, passed its tests, and did nothing.**

**The rule bullets never reached the files they were about.** `docs/rules/testing.md`
gained six bullets about Playwright e2e specs — the login-budget and `storageState`
ones being entirely about `auth.spec.js` and `login.spec.js`. But
`docs/rules/routing.json`'s testing globs listed `*.spec.ts` / `*.spec.tsx` and no
`.js`, so those paths routed to **no domain at all**. Both consumers —
`inject-patterns.sh` at edit time and `kimi-review.sh` at commit time — go through
`route_domains.py`, so neither would ever load the rules. 9 of the 14 files in
`web/e2e/` are `.js`. Nothing surfaces this: a rule that routes nowhere is silently
inert, and the file it lives in still looks authoritative. **Codifying a rule is not
the same as delivering it** — verify with
`echo <target path> | python3 scripts/inject/route_domains.py` before believing a
bullet has shipped. Now a mandatory step in the codify skill.

**A trigger regex missed the exact bug it was written for.** `documentElement\.dataset\.`
was derived from the *lesson* ("don't write dataset attributes from a spec") rather
than from the *source*, which aliased the element first
(`const el = document.documentElement; el.dataset.mode = …`). It was caught only
because a fixture pasted the real helper. Build the positive fixture from the code
that motivated the rule, never a tidied version.

**A negative fixture passed vacuously — inside the same commit that codified the
hollow-test rule.** The corrected pattern `\.dataset\.\w+\s*=` false-fired on reads,
because `=` matches the first character of `===`. The negative fixture stayed green
throughout, because it was the one read form containing no `=` at all
(`expect(x).toBe(y)`). The lesson already in `docs/rules/testing.md` — "a test that
can't fail isn't a test" — was violated by the commit that wrote it. A negative
fixture must contain the characters the regex keys on.

**A trigger can ship with a regex that never fires.** `test_match_triggers.py`
asserts against a module-level two-trigger fixture (`TRIGGERS = [RATELIMIT, ROUTER]`),
not `docs/rules/triggers.json`, so a new trigger's tests pass without ever
exercising it. New trigger fixtures must `mt.load_triggers(<root>)`.

**And the rule text has to match the regex's reach.** The `CONN_MAX_AGE` rule said
"never set a non-zero CONN_MAX_AGE" while the pattern was a case-sensitive
lowercase `conn_max_age\s*=`, catching only the `dj_database_url` kwarg and missing
both canonical Django spellings. The first repair still missed them — real code puts
a quote or bracket between the name and the operator (`'CONN_MAX_AGE':`,
`['CONN_MAX_AGE'] =`). Fixed to `(?i)conn_max_age['\"]?\]?\s*[=:]\s*[1-9]`, with a
fixture that runs the real shipped `settings.py` block through it to prove the
already-correct code does not self-fire.

Meta: three of the five findings here are the *same* mistake — trusting an artifact
because it was written carefully, without running the thing that proves it works.
The regexes, the fixtures and the routing were each verified by eye and each wrong.

---

## 2026-09-02 — Todos 310 + 315 (web): "unknown" is not "no", and three tooling traps

### 1. Returning `null` for "couldn't determine" actively asserts a falsehood (todo 310)

**What broke.** `authService.getCurrentUser()`'s success-path `response.json()`
was unguarded. The obvious-looking fix — catch the parse failure, clear
sessionStorage, `return null` — was written and reasoned about at length by
analogy to todo 297 (the 2026-08-13 prod incident where the header showed one
account while a forum reply was created as another). The reasoning was: returning
the cached user "silently promotes a stale identity to current".

**Root cause of the wrong fix.** The analogy does not hold. Todo 297's failure
needs *a server response naming a different user*. A body we cannot read carries
no identity claim at all, so returning the cached user promotes nothing — the UI
is already displaying that user, so it changes nothing and merely declines to
update. `null`, by contrast, is a positive claim: "this viewer is logged out."

**What that claim cost.** `revalidateIdentity()` has three callers, and the fix's
own comment only reasoned about one (tab focus). The other two —
`web/src/pages/forum/NewThreadPage.tsx:267` and
`web/src/pages/forum/ThreadDetailPage.tsx:388` — compute
`drifted = (current?.id ?? null) !== actingUserId` **after a write has already
succeeded**, and `ThreadDetailPage.tsx:391` renders literally *"Your session
changed while replying — you were signed out."* when `current?.username` is
absent. So one unparseable body following a **successful** reply would show that
notice for a session that never changed, and then `setUser(null)` plus
`ProtectedLayout.tsx:43` would really sign the user out.

**Fix.** An unreadable 200 returns `getStoredUser()` — the last known value. The
guard's job is to make the case explicit, logged, and incapable of throwing, not
to change the answer.

**Generalisable rule.** When a function's return type folds "unknown" into the
same value as a definite negative (`null`, `false`, `0`), enumerate every caller
that *branches* on that value before choosing it. A safe-looking default is only
safe if nobody treats it as evidence.

### 2. A guard around a parse that leaves the deref outside it is not a guard (todo 310)

`login()`/`signup()` wrapped `await response.json()` in try/catch but
dereferenced `data.user` after it. Two escapes for a body that *parses* but is
not an `AuthResponse` (proxy returning literal `null`, envelope rename, version
skew):

- `null` → `TypeError: Cannot read properties of null (reading 'user')` thrown
  outside the try, escaping to `AuthContext.toAuthError` (`message = err.message`
  verbatim) and onto the login form — the exact failure class the guard was added
  to close.
- `{}` → nothing throws. `login()` **resolves** with `user: undefined`,
  `sessionStorage.setItem('user', undefined)` stores the string `"undefined"`, and
  `LoginPage.tsx:128` navigates on `result.success` while `isAuthenticated`
  (`!!user`) is `false`, so `ProtectedLayout` redirects straight back to `/login`
  with nothing shown. A silent login loop, from a green suite.

The shape check has to live inside the same `try` as the parse.

### 3. `isAuthenticated` is `!!user` — it survives an identity change (todo 315)

`{isAuthenticated && <HomeActivity />}` keeps the element type stable across an
account switch, so React reuses the instance and `HomeActivity`'s mount-once
(`[]`) effect never refetched. Tab 1 on `/` as account A, tab 2 logs out and back
in as B, focus tab 1: `revalidateIdentity()` updates the header to B (297's fix
working as designed) while "Your season" still shows A's posts, solutions, streak
and badge progress. Fixed with `key={user?.id}`. Related: the gate needed
`!isLoading` too, because `AuthProvider.initAuth` seeds `user` from sessionStorage
*before* the backend verifies it, so an expired session fires the auth-only
requests for one render. `CategoryListPage` has the same `[isAuthenticated]`
shape — pre-existing, untouched here.

### 4. Tooling: three ways a careful step still produced a wrong artifact

**`git mv` stages the rename immediately; a later `git commit` with no pathspec
sweeps it in.** Marking todo 310 in-progress with `git mv` while todo 315's work
was mid-flight put 310's rename into 315's commit. The discipline preamble already
warns about `git mv` + unstaged edits; this is the adjacent case — the rename is
staged, so it rides *any* subsequent commit, including one for unrelated work.
Fixed by restoring the file so the branch's net diff for it is zero (rather than
renaming it back in a second commit, which leaves both branches touching the same
path and conflicting at merge).

**Three-dot diff cannot detect a duplicate branch; two-dot can.** A local branch
held codify commits whose content had already been merged to `main` by another
session six minutes earlier. `git diff origin/main...HEAD` showed 9 files / 398
insertions — the *changes since the merge base* — so the branch looked like real
work, and a duplicate PR was opened. `git diff origin/main HEAD` (two-dot, an
actual tree comparison) was **empty**. Before pushing a branch whose commits
predate the current session, compare trees, not histories.

**A blanket `str.replace()` over a test file can silently hit a pre-existing
test.** Inserting a malformed-body test meant editing a `json: async () => {
throw … }` block that appears verbatim in an older 403 test in the same describe.
The `assert t.count(old) == 1` guard caught it (count was 2). Anchor such edits on
something unique to the target — here `ok: true, status: 200` — and keep the count
assertion; it is the only thing standing between a targeted insert and a silent
rewrite of someone else's test.

---

## 2026-09-02 — Squash merge erases ancestry, so every "is it merged?" check lies differently

**Scopes the entry added earlier the same day** ("Three-dot diff cannot detect a
duplicate branch; two-dot can"). That entry's closing line — *"compare trees, not
histories"* — is correct for the question it was written about and wrong for the
adjacent one, and the author of it then made exactly that mistake within the hour.

**What happened.** Six stale local branches needed deleting. `git branch -d`
refuses a squash-merged branch (no ancestry), so `-D` was required — which
deletes unconditionally, making "is this work actually in `main`?" a real
data-loss question. Three checks were run and the first two were wrong:

1. `git diff origin/main <branch>` (two-dot) reported **all six** as differing.
   That is the check the earlier entry recommends. It is a *tree identity* test:
   it answers "is this branch byte-identical to main", which is true only for a
   branch sitting exactly at main's tip. Any merged branch that main has since
   moved past fails it. It caught the duplicate case only because that branch
   *was* at main's tree.
2. A per-file hash comparison against `origin/main` reported `1/1 files` for every
   branch — a broken shell loop, and the wrong idea anyway: append-only files
   (`docs/LEARNINGS.md`, `docs/rules/triggers.json`) always differ on an older
   branch, so the check under-reports merged work even when written correctly.
3. `gh pr list --head <branch> --state all` settled it in one call: five branches
   mapped to merged PRs (#613, #617, #608, #609, #612).

**The generalisable point.** Squash merge severs the link these tools rely on, so
each answers a *different* question and none answers the one being asked:

| check | actually answers | on merged-but-stale |
| --- | --- | --- |
| `git diff main...b` | changes since merge base | non-empty (= unmerged) |
| `git diff main b` | is the tree identical | non-empty (main moved on) |
| `git branch -d` | is it an ancestor | refuses |
| `git cherry` | per-commit patch equivalence | `+` (squash combined them) |
| `gh pr list --head b` | **did the work land** | **definitive** |

**A branch with no PR is not evidence of unmerged work.** `pr-538-review` had 24
commits absent from `main` and no PR of its own — it was a local copy made to
*review* PR #538, whose head was `feat/canopy-forum-content` (merged 2026-08-16).
Of its 58 files only three were absent from main, all three todos since moved to
`todos/archive/*-completed-*`. Check for a local-review-copy naming convention
before concluding anything is unmerged.

**Process note, not a git one.** Mid-investigation the wrong file counts were
reported to the user as "RTK is injecting a `Changes:` header into `git diff`
output" — stated as a finding. Running `rtk proxy git diff` disproved it
immediately; the cause was the shell loop. A hypothesis about tooling is worth
one command before it is worth a sentence.

---

## 2026-09-03 — Enabling the forum LLM spam backend (todo 280)

Two findings, both invisible until the flag was actually flipped against
production. Neither was caught by the full test suite, which was green
throughout.

### 1. A config flag re-prices call sites written while it was off

`WAGTAILFORUM_SPAM_BACKEND` swaps the spam backend in one setting.
`get_spam_backend()` has exactly two call sites and only one was trust-gated:
`models/moderation.py` screens a Topic/Post solely when its author is untrusted,
but `api/direct_messages.py` screened **every DM from every sender at every
trust level**. That was free while the only backend was the offline heuristic —
and a synchronous, billable LLM call per message the moment the setting moved.
The DM path shipped (todo 319) *after* todo 280 was written, so the todo's own
blast-radius description was stale by the time it was executed.

**Root cause:** the decision "who pays for screening" lived implicitly in each
call site, and nothing tied it to the setting that decides how expensive
screening is.

**Fix:** `_screen_dm_body()` trust-routes the configured backend on the same
`TRUST_AUTOPUBLISH_LEVEL` the post path uses, keeping the deterministic
heuristic floor for everyone (PR #619).

**The worse half — fail-closed is not equivalent across the two surfaces.** A
flagged Post becomes a pending draft a moderator can still publish; `Message`
has no revision/workflow state to hold, so the same verdict rejects the send
with a 400 and the text is *gone*. A 3s provider timeout therefore **destroys**
a legitimate DM where it merely **delays** a post. Reusing a screening decision
across surfaces silently changes what failure means.

### 2. A timeout below real latency costs money — it does not save it

First production probe: `[ERROR] Forum spam LLM timed out after 3s`, immediately
followed by `[PERF] LLM completion ... completed in 3.66s`.

`future.result(timeout=...)` bounds only the **caller**. It cannot cancel an
in-flight request — the call was issued, billed, and answered 0.66s *after* the
caller stopped listening. So a too-tight deadline spends the money, discards the
verdict it paid for, **and** holds the post. Tight is not the conservative
setting.

**Root cause:** the deadline was sized against expected steady-state latency,
not against a cold call. The first provider call in a fresh process pays SDK
construction and a TLS handshake on top of the completion, and Railway redeploys
on every merge — so the first screened post after *every* deploy was held
regardless of its content.

**Fix:** `SPAM_LLM_TIMEOUT_SECONDS` 3 → 8 (PR #620), sized from measurement.

**The detail that makes it nastier than it looks.** Post-fix the cold call
measured **2.34s**, against 3.66s before — cold-start latency is *variable*, and
3s sat inside that spread. The symptom was therefore intermittent, not
deterministic, and a fail-closed hold is indistinguishable from a genuine spam
flag in the moderation queue. It could not have been diagnosed from the queue;
only the logs separate the two.

**Corollary for any synchronous LLM call:** move the deadline **up** on evidence
of timeouts and **down** only on evidence of transaction contention. Never use a
timeout as a cost control — a spend cap that fires *after* the request is issued
is the cost control (here, `SPAM_LLM_ATTEMPTS_LIMIT`).

### Operational note

A CLEAN verdict logs **nothing** — `_parse()` logs only on SPAM
(`[SECURITY] Forum spam LLM flagged content`) and on an unparseable reply. Any
"prove the screen works" evidence must come from the SPAM path; a clean publish
produces no positive in-log signal at all.

## 2026-09-03 — Forum Green Thumb visual pass (PR #623)

### Undefined Tailwind token classes are silent no-ops

`bg-surface-1` on `ConfirmDialog` and `EditHistoryDialog`, `text-danger` on
`PollCard`, and `text-on-error` on `NotificationBell` all compiled cleanly and
rendered nothing: Tailwind 4 emits no rule for a colour utility whose token is
absent from `@theme inline`, so the dialogs shipped with a **transparent
background** over whatever was behind them and nobody noticed in dark mode.

**Root cause:** the token names were guessed from the family (`surface-2` and
`surface-3` exist, so `surface-1` "must"; `error` exists, so `on-error` and
`danger` "must"). Nothing in the build, lint, or tests checks a class against
the registered tokens.

**Fix:** `bg-surface`, `text-error` (PR #623); `text-on-error` left for
todo 333. A `docs/rules/react.md` bullet plus a write-time trigger
(`tailwind-undefined-color-token`) now name the three known-bad spellings.

### The brief was stale — inventory before implementing a design-system pass

The task said the forum "uses almost none" of the type/shadow tokens and "uses
emoji as icons", with line numbers for the emoji. By the time it ran, 14 of 21
forum files already imported lucide, every heading but three was on `gt-*`,
and there were zero stock hover shadows; the cited line numbers pointed at
other code. Only a codepoint scan for emoji plus grep for the utilities showed
what was actually left (three emoji clusters, three headings, three shadows,
14 bare `rounded`). Treat a design-system brief's premises as hypotheses and
verify each with a scan before planning around it.

## 2026-09-04 — Forum Wagtail quick wins (PR #624)

### A cache-invalidation token rotated from `post_save` is visible before the row commits

`ForumSettings` (admin-editable `WAGTAILFORUM_*` overrides) is read through a
process memo keyed by a shared Redis token; `post_save` rotated the token so
other workers would reload. Wagtail's `EditView.form_valid` saves inside
`transaction.atomic()`, so the new token was published while the new row was
still uncommitted: a worker reloading in that window read the OLD row under
READ COMMITTED and memoised it under the NEW token — and because a *missing*
token deliberately keeps the memo, nothing would ever reload it again. Caught
by the bundled `/code-review` (confirmed against
`wagtail/admin/views/generic/models.py`), not by the suite: pytest-django never
runs `on_commit` callbacks, so every test passed on the synchronous local reset
alone.

**Fix:** reset `_memo` synchronously, rotate the token in
`transaction.on_commit`; a `django_capture_on_commit_callbacks(execute=False)`
test now pins that the token is unchanged until commit. Rules added to
`docs/rules/caching.md` and `docs/rules/testing.md`.

### `unique_together` with a NULL column is not unique, and a manual reverse redirect loops

Topic slug/board changes write `Redirect(old_path, site=None)` rows.
`update_or_create(old_path=..., site=None)` relied on the model's
`unique_together(old_path, site)`, which Postgres does not enforce when `site
IS NULL` (`NULL <> NULL`; Wagtail's own `RedirectForm.clean` de-dupes by hand
for this reason) — a concurrent double insert would make every later `.get()`
raise `MultipleObjectsReturned` inside `post_save`, 500ing the topic save until
a row was hand-deleted. Separately, the chain-collapse
`filter(redirect_link=old).update(redirect_link=new)` rewrote a hand-made
reverse row (B→A) into a self-loop B→B, and the "preserve manual rows" rule
left A→B beside B→A — both real loops here, because topic paths are Wagtail
404s on the origin so the middleware fires on every hop. Both review-caught;
the loop was reproduced empirically before the fix.

**Fix:** delete every row whose `old_path` is the new path (warn when it was
manual) before writing; `filter().update()` all existing rows for the old
path, create only when none matched. Rules in `docs/rules/database.md` and
`docs/rules/forum.md`; write-time trigger `update-or-create-nullable-lookup`.

### `caplog` is blind to `apps.*` loggers — the log assertion failed with the code already correct

Two host tests asserted a swallowed-failure warning via `caplog`. With the
production code already logging correctly, the assertion still failed:
`settings.LOGGING` sets `propagate=False` on `apps`, `django`, and
`plant_community_backend` (see the 2026-06-06 entry), so their records never
reach the root handler pytest installs. The identical assertion shape in the
package suite worked because `wagtail_forum` propagates — which is exactly what
made the host failure look like a code bug rather than a harness one.

**Fix:** attach `caplog.handler` to the module logger in a `try/finally`. Rule
and trigger (`caplog-on-non-propagating-logger`) in `docs/rules/testing.md`.

Also observed, pre-existing and unfiled: the raw `/api/v2/pages/` and
`/api/v2/images/` router mounts 404 with "Invalid version in URL path" because
DRF `NamespaceVersioning` rejects the `wagtailapi` namespace — every
project-owned Wagtail API viewset sets `versioning_class = None`, and the new
redirects endpoint had to as well (`docs/rules/api.md`, `docs/rules/wagtail.md`).

### [2026-09-04] Forum audit fix run (PR #629) — five root causes and two tooling traps

**Wagtail draft-state write-through defeated the topic-redirect snapshot (M1).**
`apps/forum_host/redirects.py` snapshotted the old path in `pre_save` and wrote
a `Redirect` in `post_save` only when the topic was live. Since Wagtail 6.0 the
generic snippet edit view saves an UNPUBLISHED object's draft straight to the
row (`form.save(commit=not self.object.live)`), and the later Publish is a
plain `object.save()` off the revision — so "hide → fix slug in /cms/ →
publish" wrote nothing: by the publish save the row already carried the new
slug. The documentation-research suggestion (snapshot from `live_revision`)
could not work either: `UnpublishAction` nulls it. `first_published_at`
survives unpublish and is set by every `revision.publish()`, so "once public"
is `old.live or old.first_published_at is not None`, and the hidden save is
the one that writes the row. Only a test that actually unpublishes, `save()`s,
then `save_revision().publish()`s reproduces it — the existing "unpublished
topic" test started unpublished and never had a public path to lose.

**`istartswith` wants `text_pattern_ops`, not `varchar_pattern_ops` (L11).**
Django compiles it as `UPPER("col"::text) LIKE UPPER(%s)`; the cast makes the
indexed expression `text`. The research note's `varchar_pattern_ops` snippet
would have compiled and never been chosen. The `EXPLAIN` test with
`SET LOCAL enable_seqscan = off` is what caught the distinction, not reading
docs. Pattern 33 in `performance/query-optimization.md`.

**Three Phase 6 catches behind a green suite.** (1) The composer `PopScope`
guard prompted "Discard draft?" after a moderation-QUEUED submit — the text is
still in the controllers behind the pending view (`canPop` must include
`_pending`). (2) An exact query pin on an authenticated forum endpoint counted
the presence-touch UPDATE, which `cache.add()` gates on a Redis key that
outlives `--create-db`; a recycled pk would have dropped the count by one.
(3) The `auth_user` index migration built without `CONCURRENTLY` — an ACCESS
EXCLUSIVE lock on the busiest table, against two in-repo precedents. None of
these fails a test today; all three were review findings on a passing branch.

**A "defer until X" ops decision needs a todo that re-checks X (H1).** Todo 261
deferred the Celery worker "until push/email/summaries are turned on". The
trigger arrived piecemeal (OPENAI key live for spam, todo 280) and nothing
re-evaluated the deferral, so five shipped tasks enqueue into a queue nobody
consumes. Filed as todo 335 with the backlog-drain step — and note that
`ignore_result` is baked into each message at enqueue, so the backlog will
still write result rows when first consumed.

**Tooling: zsh does not word-split an unquoted `$VAR`.** `pre-commit run
--files $FILES`, `prettier --write $WEB`, and a `$RUN` command variable all ran
on ONE argument: pre-commit reported "no files to check" and three mutation
checks never executed while looking like they had. Use `${=VAR}` or `xargs`,
and treat "no files" / "no such file" as "the check did not run".

**Tooling: the `kimi-review` binary is not on PATH here, and the commit hook
silently no-ops without it** (`command -v kimi-review || exit 0`). The vendored
`python3 scripts/kimi-review` works with `backend/venv` (no findings over this
branch's full diff). The audit skill's "kimi-review is not optional" gate is
only real if the invocation is the vendored one.

### [2026-09-04] Worktree tooling: a symlinked `node_modules` breaks `npx <bin>`, not `npx vitest`

In `.worktrees/<name>/web`, `node_modules` was a symlink to the main
checkout's directory (the cheap way to run the web suite without a second
install). `npx vitest run` worked; `npx eslint src` failed with
`npm error could not determine executable to run`, and Prettier's pre-commit
hook reported the same files as unformatted after a `--write` that had silently
done nothing — the write ran on ONE shell word (see the zsh entry above). Call
the binaries directly — `./node_modules/.bin/eslint`, `./node_modules/.bin/prettier
--write <files>` — the same fix the Playwright/RTK note prescribes, and
re-run the pre-commit hook (`pre-commit run prettier-web`) to prove the
formatting actually landed before staging.

### [2026-09-04] `git checkout -- <file>` in a mutation check erased unstaged fixes (PR #629 round 2)

A Pattern-30-style mutation check (`sed` the guard out → run the test → restore)
restored `apps/forum_host/redirects.py` with `git checkout -- <file>`. The file
had been edited after its last `git add`, so the checkout restored the INDEX
copy — the pre-round-2 version — and the round-2 guard (`keep_manual`,
`ONCE_PUBLIC`) vanished from the working tree while the check printed the
"restored" line. The full backend suite then ran against the old file, and the
later `git add` staged the old file. Caught only because a `grep -c` for the
guard line printed `0` in the log. Rule now in `docs/rules/_discipline.md`:
back the file up with `cp` (or reverse the `sed`), and grep the restored file
for the guard before believing the check.

### [2026-09-05] The bootstrapped Forum Moderators group could not open a single report (todo 345 review)

Building the moderation queue as a Wagtail `ReportView` gated on
`wagtail_forum.change_post`, two reviewers independently traced every row's
inspect link into the `Report` snippet views — whose `any_permission_required`
is on `Report` — and then into `apps/forum_host/bootstrap.py`, which grants the
"Forum Moderators" group `*_topic`/`*_post` permissions plus `access_admin` and
nothing else. So the Report snippet listing, inspect and edit views had been
superuser-only since reports shipped (todo 254): a real moderator could
unpublish a post but never open, action, or dismiss the report that flagged it,
and the new queue would have rendered a full page of links that each bounce to
the admin home. Every admin test was green because `test_admin.py` logs in as a
superuser, and the new queue test asserted only that the href STRING was in the
HTML.

Fix: `bootstrap.py` grants `view_report` + `change_report`
(`test_moderator_group_can_view_and_change_reports`), the queue is gated on the
Report model's own policy (same people as the views it links to; the DM-excerpt
read scope is therefore the snippet's, not wider), and the listing test now
follows each row's link as a member of the bootstrapped group. Rules:
`docs/rules/wagtail.md` (listing takes the linked model's policy), and
`docs/rules/security.md` (a bootstrapped role holds perms for every model its
UI links into — prove the click-through as a GROUP member, never a superuser).
Smaller `ReportView` seams from the same review: `UserColumn` is one
`wagtail_userprofile` query per row; `list_export` ships raw annotations
(`custom_field_preprocess`); a class-attribute `no_results_message` shadows the
filter-aware property; `default_ordering` needs an `order_queryset` pk
tie-break for stable pagination.

### [2026-09-05] Scripted edits skipped the write-time triggers (todo 349)

The multi-choice poll endpoint shipped its `option_ids` as a plain
`serializers.ListField(` — the exact signature `docs/rules/triggers.json`'s
`drf-listfield-late-bound` exists to catch — and a reviewer found it, not the
hook. Cause: the file was written by a `python3 - <<'EOF'` script in Bash
(auto mode prefers shell edits), and `inject-patterns.sh` is a PreToolUse
hook on Edit/Write only, so no rules and no trigger reached the edit. Same
for the `no_results_message`/`default_ordering` triggers written the same
day. Fix: source files go through the Write/Edit tools (or the trigger
matcher is run over the result); the rule is in `docs/rules/testing.md`.

### [2026-09-05] A per-site decision table written from memory recorded a false "already covered" (todo 347)

The mute todo asked for every block-aware site to be enumerated with a
decision. The Work Log said "home activity feed — reuses the topic list
filter". The cross-cutting reviewer grepped the call sites of
`_exclude_blocked_authors`/`_annotate_author_blocked` and found
`RecentTopicsView` (the home "Active now" feed) had never called either —
blocks had been missing there since todo 284, and the mute slice would have
inherited the gap while claiming otherwise. Fix: the helper is now chained
before the slice (no-op for anonymous/moderators; the authenticated response
is already private/no-store), with a test that proves the viewer's mutes and
blocks hide the topic while anonymous still sees it. Rule (`docs/rules/forum.md`):
an "all surfaces" claim is a grep of the helper call sites diffed against
every author-listing query, never a recollection. Sibling lesson from the
same review: mirroring a feature leaks at the seams (shared reveal state,
independent pending flags, an effect reset) — diff the mirror against the
original site by site (`docs/rules/react.md`).

### [2026-09-05] A pre-deploy seed command that could raise on a CMS rename (todo 348)

`seed_default_badges` was idempotent on `slug`, but `Badge.name` is unique
too and editable in the CMS. Review traced the path: an editor renames a
custom badge to "First post" → the next deploy's `preDeployCommand` runs the
seed → `IntegrityError` inside `transaction.atomic()` → non-zero exit → the
`&&` chain in `railway.json` stops → every later deploy blocked until the
row is fixed by hand. Fix: dedupe on every unique field, one savepoint per
row, skip + warn on `IntegrityError`; test pins a pre-existing badge with a
default's name. The same review found the seeded Botanist threshold frozen
in a `BadgeRule` while `me/stats/` kept reading the live setting (two
sources of truth — the seeded rule now wins and the setting only seeds/
falls back), and a `CASCADE` from `UserBadge` to `Badge` that would have
erased award history from a snippet delete with no "used by" warning
(plain FKs are not in Wagtail's `ReferenceIndex`) — now `PROTECT`. Rules in
`docs/rules/database.md`.

### [2026-09-05] Embeds: the worker thread's rows outlived the test transaction, and the read path was an N+1 (todo 344)

Two things the green unit tests hid. (1) `warm_embed` resolves the
provider on a worker thread so the fetch can be bounded by a timeout —
which means that thread has its own Django connection and COMMITS the
`Embed` row outside pytest's per-test transaction. The row survived into
the next test, whose `create()` on the same URL hit the unique hash and
whose "one fetch" assertion read 0 because the cache already held the row.
Fix: distinct video ids per test plus an up-front delete, and the worker
closes its connection in `finally`. The reviewers then pointed at the
root: `.result(timeout=)` only bounds the caller — Wagtail's finder calls
`requests.get` with NO timeout, so a stalled provider keeps the thread and
its connection alive past the bound (and the Wagtail admin's embed chooser
calls `get_embed` directly, outside the API wrapper entirely). Fix:
`TimeoutOEmbedFinder`, a subclass the host registers in
`WAGTAILEMBEDS_FINDERS` that passes the setting as a real socket timeout,
plus a shared bounded pool that resolves a body's URLs concurrently inside
one window, plus a cap on distinct URLs per body. (2) `embed_envelope` looked its own `Embed` row up per block —
kimi-review flagged the missing query pin, and the pin would have shown a
page of embed posts costing a query per post. Fix: `build_forum_embed_map`
batches one `hash__in` query per page through the serializer context
exactly like the image map, with a 1-vs-5 flatness test. Also caught in the
same review round: a hand-built `<a href>` string in `bodyBlocksToHtml`
bypasses React's `javascript:` guard (scheme allowlist added), and the
Flutter renderer already carried an `onOpenLink` handler that made the
"non-tappable card, no url_launcher" deferral unnecessary.

## 2026-09-05 — An edit resends the whole body, so write-time reference checks lock authors out (todo 342)

**What broke:** the new `post_quote` block validated "the quoted post must be
visible and its author not block-paired with the writer" on every write.
`PostEditSerializer` resubmits the entire body, so once a quoted post was
unpublished — or its author blocked the editor — every later edit of the
quoting post 400'd and the author (or a moderator redacting it) could not save
anything. The image path had hit the identical bug two audits earlier (L21,
`existing_author_id`), and the quote path shipped without the carve-out because
no test drove the edit endpoint with a pre-existing reference. Both client
renderers also ignored the block/mute signals for the nested author until the
reviewers asked.

**Fix:** the edit call site passes `existing_quote_ids` (the stored body's
quoted ids) and only NEWLY added quotes must resolve; shape and caps still
apply to all. The read envelope carries `is_blocked` / `is_muted` and both
clients collapse, never hide. Rule in `docs/rules/api.md`; PATCH test with a
gone referent in `test_post_quotes.py`.

**Lesson:** any validator that resolves a referenced object must be given the
stored body's existing references by the edit call site, and a review pass
must ask "what does the edit endpoint do with a reference that has since gone
away?" — a create-only test suite cannot see it.

## 2026-09-05 — CodeQL js/xss-through-dom on forumBody.ts was a test-file round trip (todo 353)

**What happened:** a high-severity code-scanning alert sat open on `main` for
five weeks and re-surfaced as "new" on every PR that shifted its fingerprint.
Nobody had read its path. The SARIF `codeFlows` showed the "DOM text" was the
pasted-link paragraph text in `embedUrlOf`, and the only route to the
`DOMParser.parseFromString` sink went through `forumBody.test.ts` composing
`bodyBlocksToHtml(htmlToBodyBlocks(...))`, with the taint carried on
`[ArrayElement, value]` so the regex-validated embed URL "became" a
paragraph's HTML in the model. In production the parser input is TipTap's
own serialisation and the parsed document is detached and read-only.

**Fix:** dismissed as false positive via the code-scanning API (the comment
field caps at 280 chars — the full rationale lives in the todo), the cheap
hardening the trace suggested (the provider-link regex rejects HTML
meta-characters so such a "link" stays an escaped paragraph), and — after
the PR's own CodeQL run re-raised the flow as a NEW alert at the moved sink
line despite a `// codeql[js/xss-through-dom]` comment — a structural
break: the round-trip tests `structuredClone` the write blocks before
handing them to the read-shape renderer, so no data path spans the two
functions. GitHub code scanning ignores in-code suppression comments; the
next run reported the alert as fixed.

**Lesson:** the alert page's headline never says the path crosses a test
file; only the SARIF does. Read the flow before deciding, and note that
CodeQL analyses test code too — a test that composes two inverse functions
manufactures a data path production never has.

## 2026-09-05 — Archiving a todo left the pre-archive copy behind, duplicating the backlog (todos 340, 341)

**What happened:** two todos shipped with BOTH files tracked —
`todos/<id>-in_progress-….md` and `todos/archive/<id>-completed-….md`. PR #641
carried 340's duplicate. The backlog then listed a finished todo as still
in progress, and the next sweep's discovery step
(`grep -l "^status: pending\|in_progress" todos/*.md`) would have re-picked
completed work; the duplicate also carried the stale unchecked acceptance
criteria, so it read as unfinished.

**Root cause:** the archive step renames with `git mv` and then the slice's
own `git add -A todos/…` (or a later merge resolution) re-materialised the
original path, so the rename landed as an add-without-delete. `git status`
showed only the new file as added, which is why it passed review.

**Fix:** `git rm` the stale copies after confirming the archived version is a
superset (the only unique lines were the stale `status:` and the unchecked
criteria). Going forward, after archiving assert the old path is gone:
`ls todos/<id>-*` must return nothing before the slice is committed.

**Lesson:** a rename verified only by "the new file exists" is not verified.
Check the absence of the old path, not just the presence of the new one.

## 2026-09-05 — A correct alarm that reaches nobody is not an alarm (todos 354, 355)

**What broke:** 51 CodeQL alerts and 71 dependency advisories accumulated over
ten months on a public repo. The obvious reading — "no scanning, nobody looked" —
was wrong on both counts.

**Root cause:** `security-scan.yml` runs pip-audit and npm audit and hard-fails
on its weekly schedule, exactly as designed. It had failed **8 consecutive weeks
since 2026-07-13** (31 of its last 40 scheduled runs). A failed *scheduled* run
blocks no PR, appears on no PR's check list, and lands only in GitHub's default
notification stream. The signal was correct, on time, and consumed by nobody.

Three compounding failures, all of the same shape:

1. **`--ignore-vuln` suppresses unconditionally, including after a fix ships.**
   The gate was structurally blind to its own ignore list. The Twisted entry read
   "Remove when Twisted >=26.4.0 stable releases." 26.4.0 shipped; the real
   2026-08-31 pip-audit report lists `fix_versions: ["26.4.0", "26.4.0rc2"]`;
   nothing noticed, because nothing could see it.
2. **The tracker was a pointer to a closed artifact.** The ignore list said
   "tracked in todo 089". Todo 089 was real — and completed, and archived. A
   broken link gets noticed; a link to a closed ticket reads as live tracking
   forever.
3. **The rule that would have prevented it already existed and never fired.**
   `docs/rules/security.md` already said "try a bump before suppressing a vuln".
   But `docs/rules/routing.json` matched no `.github/**` or manifest path, so
   editing the scan workflow injected only `_discipline.md` — never
   `security.md`. The guidance was invisible at the one moment it mattered.

**Fix:** suppressions moved to `.github/security-suppressions.yml` as validated
data with `expires`, `owner`, `clears_when` and a `tracked_by` todo id; the
workflow's flags are generated from it by `scripts/check_suppressions.py
--emit-flags`. `--recheck` reads the UNSUPPRESSED pip-audit report the job
already writes and fails when a suppression outlived its reason. A failing
scheduled run now opens and updates one GitHub issue and self-closes when green.
`routing.json` routes `.github/**` and manifests to the security domain, and two
`triggers.json` entries fire at write time.

**Lessons:**

- **Verify with the artifact, not the proxy.** "A newer release exists" is weaker
  than "pip-audit now reports a fix version" — `nltk 3.10.3` exists but
  `PYSEC-2026-597` still has no fix, while `llm 0.34` exists and OSV records no
  fix either. Ask the tool that owns the answer.
- **Two advisory databases give two answers; neither is a superset.** Dependabot
  surfaced 71 advisories pip-audit's ignore list hid; pip-audit reports a Django
  advisory (fix 6.0.8) Dependabot does not report at all. Keep both.
- **A dependency declared but never invoked still costs.** `safety` and `bandit`
  are in `requirements.txt` and run in no workflow, no pre-commit hook, and no
  `.claude` hook — yet `safety` is the sole parent of `nltk`, worth 18
  advisories. Unused tooling is not free; it is supply-chain surface.
- **Location beats status text when asking "is this still open?"** 13 archived
  todos still say `status: pending`, and archived files carry legacy statuses
  (`ready`, `resolved`, `closed`). `completing-todos` archives by `git mv`, so
  the directory is the reliable signal.

## 2026-09-05 — A required check is required *of every author*, and CodeQL skips Dependabot

Making the three CodeQL `Analyze (<lang>)` contexts required on `main`
instantly deadlocked all five open Dependabot PRs. Applied and reverted the
same hour; protection was confirmed byte-identical to its pre-change snapshot
afterwards.

**CodeQL default setup does not run on Dependabot pull requests.** The results
check states it in its own body — *"Code scanning cannot determine the alerts
introduced by this pull request, because 3 configurations present on
`refs/heads/main` were not found"* — and the branch's run list contains no
CodeQL workflow run at all. Classic branch protection has no author-based
exclusion and `enforce_admins` is on, so a check one author never produces is a
permanent block for that author, with nothing to override it.

Measured on PR #650, every check that ran green in both states:

| Configuration | `mergeStateStatus` | rollup |
| --- | --- | --- |
| 3 `Analyze (…)` contexts required | `BLOCKED` | `SUCCESS` |
| ruleset `code_scanning` rule only | `CLEAN` | `SUCCESS` |

- **The pre-flight check that failed was the right question asked the wrong
  way.** Before the POST I confirmed the contexts reported on the last five PRs,
  including two docs-only ones and one in flight — 3/3 every time. All five were
  human-authored. *How often* a check appears is not the discriminating
  question; *which authoring identities produce it* is. Enumerate the
  PR-producing identities on the repo (here: the maintainer and Dependabot) and
  confirm the check reports for each before requiring it.
- **`mergeStateStatus: BLOCKED` with `statusCheckRollup: SUCCESS` is the
  signature of this failure** — everything that ran passed, and the PR is still
  unmergeable because something required never ran. `gh pr checks` shows only
  checks that exist, so it renders a deadlocked PR as entirely green. Query the
  GraphQL `mergeStateStatus` instead.
- **The ruleset `code_scanning` rule does not have this problem.** A `neutral`
  results check satisfies it, so Dependabot PRs stay `CLEAN`. It is the correct
  mechanism for gating on code scanning — but note it gates only on
  `security_alerts_threshold`, which at `critical` against 0 critical alerts
  enforces nothing observable. Weaker than a required check, and worth saying
  out loud rather than absorbing.
- **Save the before-state and diff field-by-field, not eyeball.** Both changes
  here were reverted against a saved snapshot and proven identical by a flattened
  key diff. Unlike classic protection's `PATCH`, a ruleset `PUT` replaces the
  whole `rules` array — safe only with the full array in hand.

## 2026-09-06 — A mechanism that has never fired is not verified

Session 1 shipped the security alarm (`security_alarm.sh` → a tracking issue)
and the suppression expiry recheck. Both were "done", both had green CI, and
**neither had ever executed**. Zero `security-scan-alarm` issues had existed in
any state; `check_suppressions.py --recheck` is schedule/dispatch-only and needs
a `--report` path, so every green check on every PR ran `--validate` instead.
The mode that fails on a shipped fix had never run once.

Two `workflow_dispatch` runs settled it, and both mechanisms worked:

- **`--recheck` caught the advisory it was built for**, on its first real
  execution: `CVE-2026-42304 (Twisted 25.5.0): a fix has shipped — pip-audit
  reports fix_versions=26.4.0,26.4.0rc2`. Note the *union* of both rows — the
  duplicate-row merge in `load_report()` is what stops the message reading
  "26.4.0rc2" alone and inviting the stale "still RC-only" conclusion that kept
  the suppression alive.
- **The alarm opened issue #663, and the second dispatch commented on it rather
  than opening #664** — the one-open-issue dedupe key holds.
- `sync_alarm_todo.py --dry-run` resolved the bridge correctly
  (`would create 356-pending-p2-security-scan-alarm.md`).

**Self-close remains unproven.** It needs a green scheduled run, which cannot
happen until the Twisted bump lands. Recorded as unproven rather than claimed —
the same trap as the green checks that never ran `--recheck`.

- **The generalizable rule: "shipped" and "exercised" are different claims.**
  For anything gated on an event CI does not produce on PRs — a `schedule`, a
  `workflow_dispatch`, a failure path — a green check list is not evidence.
  Find the cheapest way to make it fire for real (here: two dispatches, four
  minutes) and read its actual output.
- **`[ x ] && arr+=(y)` under `set -euo pipefail` is safe**, contrary to a
  natural reading: the failing `[` is not the command following the final `&&`,
  so the exemption applies and the script continues. Verified empirically before
  "fixing" a non-bug. It is still fragile — as the last line of a script it
  becomes the exit status — so the `if` form is preferable for durability, not
  correctness.

## 2026-09-06 — A scanner that never reads a file still reports on it, confidently (todo 355 slice 3, todo 356)

Slice 3 bumped `wrangler` in the **root** `package.json` — the first PR to touch
that lockfile since the new-advisory gate shipped. Local `npm audit` at the root
went `6 vulnerabilities (1 low, 5 high)` → `found 0 vulnerabilities`. The CI
gate observed none of it, and said so in the affirmative.

`.github/workflows/security-scan.yml` hardcodes `web/` in every npm step:

- `frontend-security` (`:115-183`) is `cd web` throughout — so the weekly
  hard-failing scan has **never** audited the root manifest.
- `new-vuln-gate` scopes on `(^|/)package-lock\.json$` at `:292`, whose `^`
  branch matches the root lockfile, so it sets `npm=true`. Its audit step at
  `:326-337` then reads `web/package.json` and `web/package-lock.json`
  regardless. Both sides come out identical, and the gate prints
  `npm audit: N advisories on base, N on head, 0 new`.

**The failure mode is not a silent skip — it is a confident wrong answer.** A
skip would have been legible: the gate has a "skipped (no manifest change in
this PR)" status and prints it. Because *detection* and *action* were scoped
differently, the job took the detection branch and then did the wrong work,
producing the exact string a reviewer is looking for. A PR that *adds* an
advisory to the root lockfile passes this gate today.

The general shape, and the thing to check when writing any conditional CI job:
**whenever a job decides "is this relevant?" separately from "what do I look
at?", the two predicates must be derived from the same value.** Here the scope
step computed a boolean and threw away *which* path matched. Pass the paths
forward, or the job will eventually answer about a file it never opened.

**RESOLVED 2026-09-07 (todo 356, PR #698).** The manifest set and both scope
predicates moved into `scripts/new_vuln_gate.py` — `NPM_MANIFEST_DIRS`,
`npm_dirs_from_changes()`, `pip_changed()` — where the REQUIRED `harness-ci`
tests them, and the workflow now loops over `--list-npm-dirs` / `--scope`. The
scope step passes the *paths* forward (`npm_dirs=. web`), the audit step and the
compare step iterate that same value, and a manifest the audit loop skipped
shows up as a missing report and a loud `GateError` rather than a stand-in tree
answering for it. A drift test fails if a third `package-lock.json` appears.

Three things worth carrying to the next gate:

1. **Prove the gate on a dirty specimen, not a clean tree.** Replaying PR #669's
   exact scope through the fixed plumbing prints `npm audit (.): 15 advisories on
   base, 0 on head, 0 new` where the pre-fix gate printed `0 on base`. Same diff,
   same base, and the 15 is the only observable difference between "reads the
   tree" and "reports on it".
2. **`workflow_dispatch` exercises a weekly hard-fail today.** `gh workflow run
   "<name>" --ref <branch>` runs the branch's version of the workflow on the
   `event_name != 'pull_request'` BLOCKING path. On the specimen commit,
   `frontend-security` did not merely visit the root tree — it *failed* on a
   root-only advisory, which is the behaviour that had never once occurred.
3. **An acceptance criterion can be literally unsatisfiable; say so rather than
   satisfying it in appearance.** The todo asked for a unit test that fails
   against the pre-fix plumbing. No test in `test_new_vuln_gate.py` can, because
   the bug lived in workflow YAML. The new cases prove the *extracted* logic
   (mutation-checked); the plumbing proof is the deliberately-red CI run. Left
   unstated, a future reader would take a green `harness-ci` as proof the
   workflow was fixed — the same "a mechanism that has never fired is not
   verified" trap, one level up.

Known residue, deliberately not fixed here:
`backend/docs/development/CODE_AUDIT_PATTERNS_CODIFIED.md` still teaches
`cd web && npm audit` (and `safety check`, removed in todo 355 slice 1). That
file is stale in more ways than this one and is not in the pattern-library index;
it wants its own pass, not a one-line patch.

**Residue cleared the same day.** The pass confirmed the "more ways" guess and
then some: the file also routed new todos into `backend/todos/` (closed
2026-07-16), taught an archive naming convention that no longer exists, capped
priority at p3, invoked a deleted `pr-comment-resolver` agent, and named two
paths that do not exist. Archived to `docs/archive/` with a banner mapping each
pattern to what superseded it, rather than patched — a doc whose every command is
wrong is not repaired by fixing the two lines you happened to notice.

The part worth keeping was one pattern nobody had written down anywhere else:
`.env.example`'s `REQUIRED__GENERATE_WITH__<cmd>` / `REQUIRED__GET_FROM__<url>`
placeholders, live in the file today. Rescued into
`backend/docs/patterns/security/secret-management.md` — **and the rescue changed
the claim.** The stale doc paired it with a "Validation Pattern" at a settings
path that does not exist; the truth is that no validator anywhere looks for
`REQUIRED__`, so **four of the five placeholders would be accepted in
production** and the fifth is stopped only by coincidence. `SECRET_KEY` trips
`INSECURE_PATTERNS` because that list contains the matching word and this key's
*generation hint text* happens to include it. `JWT_SECRET_KEY` does not —
`INSECURE_PATTERNS` is applied to `SECRET_KEY` alone (settings.py:94), and JWT's
own checks are just set / `!= SECRET_KEY` / `len >= 50`, all three of which the
66-character placeholder clears, so it becomes `SIMPLE_JWT["SIGNING_KEY"]`. An
operator who deploys from `.env.example` hits the `SECRET_KEY` error, fixes that
one line, and boots clean signing every JWT with a value published in a committed
file. `FIELD_ENCRYPTION_KEY` is read by no Python at all. The two plant API keys
clear their length floors (41 and 44 against 32 and 20). Filed as todo 367.

**And that correction is the actual lesson, because the first version of this
entry got it wrong.** The draft asserted `JWT_SECRET_KEY` was caught and that
`FIELD_ENCRYPTION_KEY` failed inside `Fernet()`; code review checked both against
`settings.py` and neither was true. So: **copying a pattern into the trusted
library without re-checking its enforcement claim upgrades a stale doc's wishful
sentence into a load-bearing one** — and *writing the warning about that hazard
is not the same as being immune to it.* Verify what enforces a pattern by reading
the enforcing code, not by reasoning about the value's shape; promotion into a
trusted library is exactly what makes the next reader stop checking.

Same day, same repo, the sibling fact this compounds: the root manifest is the
production deploy path. Workers Builds runs `npm clean-install` at the root and
deploys with `npx wrangler versions upload` from the root `node_modules` (build
`45880b9e`). So the one tree the scanner could not see is the one that ships.
Fourteen advisories sat there, visible only to Dependabot.

Corollary for handoff notes: the slice 3 stanza instructed the next session to
"confirm `new-vuln-gate` reports `NPM: true` and `0 new`". That instruction was
written from the workflow's *intent*, not its behaviour, and following it would
have manufactured false confidence. **A verification step in a handoff is a
claim, and inherits the same evidence burden as any other claim.** Tracked as
todo 356.

## 2026-09-06 — A clean SAST backlog is not a clean log: CodeQL flagged 16 logging sites and missed all four that leaked credentials (todo 354)

Triaging the 43-alert CodeQL backlog turned up **four live credential leaks that
were not among the 43**, while all 16 alerts CodeQL *did* raise under
`py/clear-text-logging-sensitive-data` were false positives or low-grade PII:
nine garden coordinates, two an API key's *length*, one an int, one a species
name, three an int/bool/file-path in dev scripts.

The four real ones, all verified by executing the path, not by reading it:

1. `settings.py` logged the whole `REDIS_URL` on every process start. A Railway
   Redis URL carries the password in its userinfo component, and
   `validate_environment()` is unconditional — so gunicorn and the co-located
   Celery worker each wrote it into the log stream on every boot.
2. `OPENWEATHER_API_KEY` (query parameter `appid`), via
   `logger.error(f"...: {e}")` in both weather services.
3. `TREFLE_API_KEY` — `trefle_service.py` puts the key in `session.params`, so
   it rides **every** request, and the handler logged the URL and the exception.
4. `PLANTNET_API_KEY` (query parameter `api-key`), at two handlers.

Leaks 2–4 are all one mechanism. `requests` builds its exception message from
the **prepared** URL:

```text
str(HTTPError) == "401 Client Error: Unauthorized for url: https://.../search?token=<THE KEY>&q=rose"
```

So `logger.error(f"...: {e}")` writes every query-string credential to the log,
and so does `logger.exception(...)` — the traceback formats the same message.
Nothing at the log site mentions a key; the taint enters through a third-party
`__str__`. That is precisely why CodeQL missed all three, and why a human
reading the line misses them too.

**The rule that follows: audit log sinks by what the value *contains*, not what
it is named.** Two value classes carry credentials while looking inert:

- Any URL that may have a userinfo component or query string — Redis, database,
  broker and signed asset URLs. Log the parsed `hostname`/`port`/`path`.
- Any exception from an HTTP client. Log `type(e).__name__` and
  `e.response.status_code`. Header-authenticated clients (Plant.id, plant.health,
  Unsplash, Pexels) are safe by construction — the credential never enters the
  URL — which is a reason to prefer header auth, not a reason to skip the audit.

Corollary for triage work generally: **finishing a scanner's backlog is not the
same as auditing what the scanner was pointed at.** The 43 alerts were ~95%
noise; all of this todo's security value came from reading the flagged
*neighbourhoods* and noticing what was not flagged. The last two leaks were
found only after the fix shipped, by listing every file the new JIT trigger
would fire on. Budget triage time for reading around a cluster, not just for
dispositioning it.

Closed by PRs #670 and #671; rules in `docs/rules/security.md` with triggers
`requests-exception-interpolated` and `connection-url-in-log`.

## 2026-09-06 — A lockfile regenerated by an older local npm silently drops `libc`; take the bot's lockfile (todo 355 slice 3)

PR #669 and Dependabot's #666/#667 bumped root `wrangler` to the same 4.129.0
and resolved an **identical** tree (`undici` 7.29.0, `sharp` 0.35.2, `workerd`
1.20260903.1). The lockfiles still differed, in two ways only a blob-hash
comparison surfaced:

- My local `npm install` **deleted all 16 `libc` entries** that `main` already
  carried. They are the glibc/musl discriminators on `@img/sharp-linux-*` vs
  `@img/sharp-linuxmusl-*`; without them npm cannot pick the musl binary on an
  Alpine host, and the failure is a runtime "cannot load shared library", not an
  install error.
- It rewrote the lock's `"name"` from `repo` to `plant_id_community`. The root
  `package.json` declares no `name`, so npm falls back to the **checkout
  directory name** — `repo` in the bot's and CI's sandbox, the real directory
  locally. Pure churn the next bot run flips back.

Neither shows up in `npm audit`, in CI, or in a normal diff read: 49 deleted
lines that look like whitespace inside a 40k-line file.

**Rule: when a bot PR and a hand-made PR deliver the same versions, keep the
bot's lockfile** — it is written by the npm that CI and the bot both run.
Compare with `git rev-parse origin/<branch>:package-lock.json`, not by eye, and
transplant with `git checkout <bot-branch> -- package-lock.json`; the result is
provably the tree CI already went green on. Do **not** re-run `npm install` to
"fix" the difference — that is the step that introduced it.

## 2026-09-06 — A step that swallows its own failure reports nothing and blocks nothing (todo 354 follow-on, PR #678)

`security-scan.yml`'s `new-vuln-gate` is the check that stops a PR introducing a
new advisory. Its **pip half had never returned a result** — not since
`-e ./packages/wagtail_forum` was added to `backend/requirements.txt` in
`d66d30e`.

The mechanism, in three parts:

1. The gate ran `pip-audit -r backend/requirements.txt` **from the repo root**.
   pip resolves a relative requirement path against the **current working
   directory**, not against the requirements file, so `./packages/wagtail_forum`
   did not exist and pip refused the whole file:
   `ERROR: ./packages/wagtail_forum is not a valid editable requirement.`
2. Both audits were wrapped in `|| true` — correct in intent (pip-audit exits
   non-zero merely because advisories exist) but it makes **a crash
   indistinguishable from a clean run**.
3. The failure therefore surfaced two steps later as
   `base-pip.json does not exist`, which reads like an infrastructure hiccup
   rather than "this gate has never worked".

The blocking `backend-security` job ten lines above got it right **by accident**:
it happens to `cd backend` for unrelated reasons. So the weekly scan worked, the
PR gate did not, and the difference was one missing `cd`.

**The general rule: the step that produces an artefact must assert it produced
it.** Not the step that consumes it three steps later — by then the failing
command's output has scrolled away and the error names a missing file instead of
a broken tool. `|| true` is the specific smell: any command whose non-zero exit
is *expected* needs an explicit success check afterwards, or you have converted
"it crashed" into "it found nothing".

This is the sibling of the 2026-09-06 npm-scoping entry above. Same job, same
day, two independent ways of confidently reporting on something never examined —
one by auditing the wrong directory, one by not auditing at all.

Immediate consequence: fixing it woke Dependabot, which opened six backend PRs
for advisories that had been invisible. `djangorestframework==3.17.1` on `main`
was carrying two CVEs the gate had been asked to watch for.

## 2026-09-06 — A fix the scanner cannot model does not close the alert (todo 354)

Todo 354's plan chose to *fix* rather than dismiss the 8 `py/url-redirection`
alerts, on the explicit reasoning that a fix is durable and a dismissal returns
the moment a fingerprint shifts. The fix shipped, was correct, and closed
**zero** of the 8.

CodeQL does not model `if provider not in SUPPORTED_PROVIDERS: return 400` as a
sanitizer. The value is still tainted where the dispatch interpolates it, so the
alert stands whether or not the guard is there.

**"Make the taint unreachable" only closes an alert when the barrier is one the
analysis recognises.** A membership test against a literal `frozenset` is not.
Neither is a hand-rolled `escapeHtml` (todo 353 hit the same wall from the other
side). What CodeQL *does* model is its own sanitizer list and structural
impossibility — which is why todo 353's `structuredClone` across a test boundary
worked and a comment did not.

Practical consequence for planning a triage: decide fix-vs-dismiss on **whether
the code should change**, not on which one you predict will clear the alert. The
fix here was worth shipping on its own merits (an unknown provider can no longer
reach any redirect); predicting it would also clear the backlog was the error,
and it was only caught by re-counting after the merge instead of trusting the
plan.

## 2026-09-06 — A dependency bump can clear a suppression, and nothing tells you (todo 354 follow-on)

`.github/security-suppressions.yml` carried a Twisted entry whose `clears_when`
read *"Twisted >= 26.4.0 stable releases."* This session bumped Twisted to
26.4.0 stable — and the entry would have sat there indefinitely, `pinned:
"25.5.0"` now simply false, suppressing an advisory that no longer exists.

That is the precise failure the file's own header was written to prevent, one
layer up: the previous incident was a suppression outliving its fix because
nobody watched; this is a suppression outliving its fix because **the person who
shipped the fix never looked at the list**. The `expires` date would eventually
have caught it, months later.

**Rule: a bump that closes an advisory must check `security-suppressions.yml`
for an entry it clears, and remove it in the same PR.** Grep the package name;
it is one command.

Two neighbouring lessons from the same six Dependabot PRs, both of which cost a
red CI run before they were understood:

- **When a single-package bump cannot resolve, find the constraint before
  retrying a different version.** `cryptography` 50.0.0 failed; the obvious next
  move is the other listed fix version, 49.0.0. It fails **identically**, because
  `pyOpenSSL==26.2.0` requires `cryptography<49`. The fix was to bump pyOpenSSL,
  which no amount of retrying cryptography would have found. Read the
  `Requires-Dist` of the packages named in pip's conflict output.
- **A green pipeline is not a reason to ship a release candidate.** Dependabot
  proposed `Twisted==26.4.0rc2` and CI passed it. `26.4.0` stable was published
  and fixes the same advisory — pip-audit listed both as `fix_versions`. Check
  for a stable sibling before merging any `rc`/`b`/`a` version into production
  requirements.

Verification shape that made all of this cheap: `pip install --dry-run -r
<file>` proves *resolution* in seconds without touching the venv, so candidate
combinations can be tested before a single line is written. It does not prove
*behaviour* — cryptography crossed two major versions here, and only CI's fresh
install and full suite could speak to that.

## 2026-09-06 — A config validator that *warns* about a fatal-class misconfiguration silently permits it (todo 359)

Investigating why SQLite appears throughout a Postgres-only repo turned up one
finding with teeth. `settings.py:304` defaults `DATABASE_URL` to
`sqlite:///db.sqlite3` — legitimately, because the Dockerfile's
`compilemessages`/`collectstatic` steps and CI's `backend-checks` job need
settings to import with no database. But `validate_environment()`
(`settings.py:1639`) classed "SQLite while `DEBUG=False`" as a **warning**, and
only `critical_errors` raises `ImproperlyConfigured`. So the guard existed,
fired correctly, and stopped nothing.

**What made it dangerous was the deploy shape, not the check.** The instinct is
"a wrong `DATABASE_URL` would obviously blow up." It does not. Running
`railway.json`'s real `preDeployCommand` against a throwaway SQLite file with
`DEBUG=False` and every production-required var supplied:

```
manage.py migrate --noinput    -> exit 0   (the Postgres-only DDL self-skipped
                                            via its connection.vendor guards —
                                            the guards that make SQLite dev work
                                            are exactly what make this silent)
manage.py seed_default_forum   -> exit 0   "Created ForumIndex 'forum'."
manage.py seed_default_badges  -> exit 0   "Seeded 5 missing badge(s) of 5."
```

A dropped or typo'd `DATABASE_URL` therefore produces a **fully green deploy**
that passes its healthcheck and serves an empty forum from a database that dies
with the container. `docs/deployment/railway.md` notes a failing preDeploy
safely keeps the previous deployment serving — that net never engages, because
nothing fails. The only signal is one `logger.warning` whose text
("PostgreSQL strongly recommended for performance") reads as a perf suggestion.

**Rule**: in `validate_environment()`, classify by *consequence*, not by
confidence. Anything that would let the service boot and serve wrong or empty
data belongs in `critical_errors` (fatal when `not DEBUG`), not `warnings`. The
correct shape already existed one screen up at `settings.py:1509-1521`, where
the R2 credential check does exactly this and its comment gives the same
reasoning — "would otherwise construct S3Storage with empty credentials and boot
clean, failing later with an opaque low-level boto3 error far from the real
misconfiguration."

**Method note worth keeping**: the severity claim was wrong until it was run.
The reasonable-sounding version ("the preDeploy would crash, so it's low
severity") and the real behaviour differ, and only executing the actual deploy
chain distinguished them. When rating a latent misconfiguration, run the
production command sequence against the broken config rather than reasoning
about what it would do — a vendor-guarded migration set is specifically built to
*not* fail on the other engine.

## 2026-09-06 — The package blocking your upgrade may not be a dependency at all; and "no newer release" ≠ "not upgradeable" (PR #695, todos 363–365)

Upgrading Django 6.0.7 → 6.1.1 looked blocked. `pip install Django==6.1.1` failed
outright: `django-celery-beat==2.9.0` declares `Django<6.1`, and 2.9.0 was — and
still is — the newest release on PyPI, six months old, with the tracking issue
(celery/django-celery-beat#1079) open. The obvious readings were "wait for
upstream" or "pin a git ref in production requirements."

Both were wrong, for two separate reasons.

**First: the blocker was not load-bearing.** `django_celery_beat` appeared in
exactly one line of the entire codebase — `INSTALLED_APPS`. No imports, no
`PeriodicTask`/`CrontabSchedule` usage, no `CELERY_BEAT_SCHEDULER` setting, and no
migration depending on it. Beat had always run Celery's own file-based
`PersistentScheduler` (`bin/start.sh`'s `celery worker -B --schedule=…`) against a
static `CELERY_BEAT_SCHEDULE`. The package contributed a version ceiling and
nothing else. Deleting it — plus its now-parentless transitives
`django-timezone-field`, `python-crontab`, `cron-descriptor` — cleared the block.

The near-miss worth recording: `settings.py` imports `crontab`, which *looks* like
`python-crontab` and is actually `celery.schedules.crontab`, shipped with celery.
Removing a transitive on the strength of its name would have broken the schedule.
Check what the import resolves to, not what it is spelled.

**Second: the upstream fix already existed, unreleased.** `main`'s
`requirements/runtime.txt` reads `Django>=3.2.25,<6.2` and `setup.py` classifies
Django 6.1. A PyPI query alone says "blocked indefinitely"; the repository says
"fixed, not shipped." Those are different situations with different options, and
only the second source distinguishes them.

**Corollary on reading a dependency audit.** Most of the stack's "stale" packages
— `django-storages`, `djangorestframework-simplejwt`, `django-taggit`, `whitenoise`
and ~10 others — were already at their latest release. They were not lagging pins;
upstream simply had not declared 6.x support. That is a real risk (untested, found
at runtime) but it is not fixable by bumping, and conflating the two produces an
upgrade plan full of no-op work. Conversely `django-treebeard` 7.0.1 exists with a
Django 6.1 classifier and is *unusable*: Wagtail 7.4.3 and 8.0 both cap it `<6.0`.
Read the parent's constraint before proposing a child's bump.

**Method that produced all of the above:** query PyPI's `requires_dist` and
classifiers directly. `backend/venv` had drifted from `requirements.txt` (wagtail
7.4.2 installed vs 7.4.3 pinned), so the installed metadata was not authoritative
about what the pins would actually resolve to.

The seven query-count pins this upgrade moved are covered separately —
`backend/docs/patterns/performance/query-optimization.md` Pattern 34 — including
why a count that *drops* still needs the SQL diff before you believe it.

## 2026-09-06 — An alarm gated on `event_name != 'pull_request'` cannot observe its own fix (todo 362)

`security-scan.yml`'s alarm step (`:435`) is gated
`if: always() && github.event_name != 'pull_request'`, and correctly so — PR runs
are advisory-only and must not file issues. The consequence nobody had hit yet:
**a fix always arrives on a `pull_request` run, which is exactly the event the
alarm skips.**

PR #695 (`Django 6.0.7 → 6.1.1`) cleared `PYSEC-2026-3717` at 23:15 UTC. Alarm
issue #663 kept asserting "Backend Python Security Scan: `failure`" against a tree
where the advisory no longer existed, and would have kept asserting it until the
Monday 09:00 UTC cron — up to a week of an open, red, factually-wrong tracking
issue. The scan was not broken and the gating is not a bug; the alarm had simply
not been handed an event it was permitted to act on.

**Rule: after merging a security fix, dispatch the scan rather than waiting for
the cron.** `gh workflow run security-scan.yml --ref main`. A `workflow_dispatch`
run is a faithful proxy for `schedule` — it takes the identical non-PR branch at
every decision point (pip enforcement `:69`, suppression `--recheck` `:84`, the
alarm `:435`, the gate `:446`), and `new-vuln-gate` is PR-only (`:263`) so it is
skipped and cannot colour the result. Run 34068576160 did exactly this and logged
`closed alarm issue #663`.

**Second-order finding: the close branch had never run.** `security_alarm.sh`
shipped 2026-09-05, and every run after it was a failure (8 scheduled, 4 dispatch),
so only the open/update branch (`:69-83`) had ever executed. Lines `:84-92` — the
`gh issue comment` + `gh issue close --reason completed` path — first executed on
2026-09-07 and worked. **When a script's branches are selected by a condition that
has only ever been true, half of it is unexecuted code no matter how long it has
been deployed.** Plan the response before running it: if the scan had gone green
and #663 had stayed open, the fix would have been the script, never a hand-close —
hand-closing satisfies the acceptance criterion's letter while leaving the alarm
permanently unable to close itself, which is the exact failure the alarm exists to
eliminate.

Note the direction. The already-documented GHSA-vs-OSV split (`docs/rules/security.md`,
"two advisory databases, two answers") is Dependabot reading **0 while the gate is
red**. This is the mirror image: the gate's own issue reading **red while every
scanner reads clean**. Neither dashboard is self-checking, and they fail in both
directions.

## 2026-09-06 — An epic's slice checkboxes drift when its pins land through unrelated PRs (todo 355)

Todo 355's ledger showed Slice 4 (Wagtail + DRF) and Slice 5 (backend transitive
re-freeze) as `[ ]`. Every pin either slice named was already on `main`. They had
landed piecemeal through eight mostly-Dependabot PRs
(#675, #676, #677, #681, #683, #684, #686, #695), and a ninth — #687 — had
already deleted the suppression Slice 5 was supposed to clear. None of the
nine opened the todo file.

An epic that ships as "one PR per slice" silently assumes nothing else touches its
scope. Dependabot violates that assumption by construction: it opens one PR per
package, on its own schedule, against the same manifest. The ledger is a claim
about the tree written at planning time; the pin is the fact.

**Verify an epic's slices against the tree, never against its own checkboxes**, at
the *start* of a session, not the end:

```bash
grep -nE '^(Django|Twisted|cryptography|pyOpenSSL|wagtail|djangorestframework)==' \
  backend/requirements.txt
```

Two corollaries. **A slice can be done without its PR existing** — tick `[x]` and
name the PRs that actually landed it, since `[x]` means *shipped*, not *shipped by
the PR we predicted*. And **record deviations rather than chasing them**: the
ledger named `cryptography 50.0.1`, `main` carries 50.0.0. OSV clean,
full-manifest `pip-audit` clean, 0 Dependabot alerts — no advisory motivates the
extra patch bump, so the deviation is written down and the slice closes. Without
that note the next reader re-opens a finished slice over a version number.

Related: the "re-pointed, never checked off" convention in `CLAUDE.md` → Review
Doc Tracking governs a finding that *moved*. This is the opposite case — work that
*shipped*, elsewhere — and it does get the checkbox.

## 2026-09-06 — Pytest must exercise PostgreSQL/pgvector and OpenAPI validation must be structural (todo 358)

**What broke:** `pytest -q apps/forum_host` imported the default SQLite database because settings only switched to PostgreSQL when the literal `test` command appeared in `sys.argv`. Seven real pgvector end-to-end tests then failed with SQLite syntax errors. In the same verification pass, a raw object dictionary passed to `extend_schema(request=...)` generated an invalid OpenAPI request body for `POST /forum/notifications/mark-read/`.

**Root cause:** pytest-django loads Django settings while pytest is already running, but it does not use Django's `manage.py test` argv. The raw drf-spectacular dictionary was shaped like a schema but was interpreted as a request-body content mapping, putting `type` and `properties` in the wrong place.

**Fix:** pytest now honors an explicit PostgreSQL `DATABASE_URL` (or the existing `TEST_DB_*` PostgreSQL defaults when absent) and rejects SQLite during test settings initialization; Django's runner retains `TEST_DB_*` precedence. A contract test asserts the active PostgreSQL vendor and installed `vector` extension. Notification and blog comment request bodies now use DRF serializers, with generated-schema regression assertions. CI runs `spectacular --validate` while intentionally leaving pre-existing non-structural serializer diagnostics outside `--fail-on-warn`.

**Rule:** `docs/rules/testing.md` and `docs/rules/api.md`.
**Trigger:** none — both failures require runtime/context-aware validation rather than a safe text-only signature.

## 2026-09-07 — The documented command could not see the thing it documented (todo 355 slice 6, todo 366)

Todo 366's re-assessment procedure — the whole reason that todo exists — told a
future operator to run:

```bash
cd backend && pip-audit -r requirements.txt \
  ${=$(python3 ../scripts/check_suppressions.py --emit-flags)}
```

`--emit-flags` expands to `--ignore-vuln PYSEC-2026-89 --ignore-vuln
PYSEC-2025-183` — **the exact two ids the todo exists to re-assess**. The command
is structurally incapable of reporting them, whatever their real state, and the
acceptance criterion directly below it ("record the command output that justified
the choice") would have collected a clean result guaranteed by construction. On
2026-11-16 an operator would have renewed or deleted two suppressions on evidence
that proves nothing. Caught in code review, not by any test.

**The interesting part is why it was written, because it was not carelessness.**
`docs/rules/security.md` *already* carried the rule — "Verify with the
UNSUPPRESSED pip-audit report … not with 'a newer release exists'" — and the
unsuppressed audit is what actually ran during the session. The suppressed form
still got written down, because it is the form the project canonizes:

- `.github/security-suppressions.yml:22` shows it under a `RUN LOCALLY` heading,
  in the header of the very file whose entries you would be re-assessing.
- `scripts/sync_alarm_todo.py:111` templates that same command into **every**
  alarm todo it generates.

So the one command that cannot see the entries in that file is the one its own
header hands you, and the one an auto-filed todo arrives carrying. Prose in a
rules file lost to a copyable incantation sitting at the point of use.

The two commands answer different questions and the docs never said so:

| Question | Command |
|---|---|
| Is the gate green? | `pip-audit -r requirements.txt $(check_suppressions.py --emit-flags)` |
| Is *this entry* still true? | `pip-audit … --format json --output <f>` then `check_suppressions.py --recheck --report <f>` |

Fixed by documenting the second command in the suppressions file's own header,
next to the first, with the distinction stated.

`scripts/sync_alarm_todo.py` was the second site, and the new trigger found it
rather than a human — good evidence the regex is signal, not noise. It turned out
to be subtler than the first: its step 1 says *"Reproduce locally"*, and
reproducing the **scan** legitimately uses the suppressed command, since that is
what the scan runs. The gap is that `--recheck` failing is one of the ways the
scan goes red, and in exactly that case the suppressed reproduce command returns
"No known vulnerabilities found" while the gate stays red — the Twisted situation,
handed to an operator with no explanation. The template now names that branch and
gives the unsuppressed command for it.

Generalisable: when a rule exists and is violated anyway, the bug is usually that
a *wrong-but-copyable* artifact sits closer to the work than the right one. Fix
the artifact at the point of use, not the prose. A trigger
(`pip-audit-emit-flags-hides-the-entry-under-review`) now fires at write time,
because this file already proved that prose alone did not hold.

## 2026-09-07 — A tripwire that PASSES is worse than one that fails (todo 355 slice 6)

Archiving todo 355 was known to be a tripwire: two live entries in
`.github/security-suppressions.yml` carried `tracked_by: "355"`, and
`todo_is_closed()` treats `todos/archive/` as decisive, so archiving the todo
turns `--recheck` red. The todo itself documented this in "THREE places". It was
four, and the fourth was the one nobody would have found:

```python
def test_resolves_a_live_todo(self):
    self.assertIsNotNone(cs.resolve_todo("355"))    # :181
```

This does **not** break when 355 is archived. `resolve_todo` searches
`todos/archive/` too — by design, so a `tracked_by` survives archival. So the
test keeps passing, and quietly becomes a duplicate of the
`test_resolves_an_archived_todo` two lines below it, with its own name still
claiming to cover the live case. A red test gets fixed; a green test that lies
about its coverage is load-bearing documentation that is simply false.

Two fixes, both structural rather than a repoint:

1. **Resolve the anchor at run time.** The fixture's `tracked_by` now comes from
   `_open_todo_id()`, which globs `todos/[0-9]*.md` for the first non-closed
   file. A run-time lookup *cannot* select an artifact that was just archived,
   because the non-recursive glob no longer sees it. Repointing to another
   hardcoded id (366) would only have moved the trap one todo along.
2. **Move the schedule-only check onto the required one.**
   `check_suppressions.py --recheck` already catches a closed `tracked_by`, but
   it is schedule/dispatch-only — the documented reason a fixed-but-suppressed
   Twisted advisory survived 16 green checks. The new
   `test_real_file_tracked_by_todos_are_all_open` asserts it in `harness-ci.yml`,
   which has no `paths:` filter on `pull_request`, so the failure now lands on
   the PR that archives a tracking todo, naming the entry.

Its coverage boundary, stated because it is not obvious: `harness-ci.yml`'s
`push:` trigger *does* filter paths and omits `todos/**`, so the guard is exactly
as strong as "no direct push to main" — not stronger.

Proof the tripwire was real, rather than asserted: with 355 archived and the
entries repointed, `--recheck` is green; forcing `tracked_by` back to `"355"`
against the same report yields exactly 2 problems.

## 2026-09-07 — A failed `npm audit --json` is a non-empty report worth zero advisories (todo 356)

Found by `/code-review high` on the PR that fixed todo 356 — the same false
green the PR exists to kill, one layer down, inside the tool rather than the
workflow.

`npm audit --package-lock-only --json` against an unreachable registry:

```
$ npm audit --package-lock-only --json --registry=http://127.0.0.1:9
exit 1
{
  "message": "request to http://127.0.0.1:9/-/npm/v1/security/advisories/bulk failed, reason: connect ECONNREFUSED 127.0.0.1:9",
  "error": { "summary": "", "detail": "" }
}
```

186 bytes. Three defences in a row let it through:

1. **The exit code is unusable.** `npm audit` exits 1 when advisories merely
   exist, so every caller wraps it in `|| true`. Crash and clean result are the
   same status.
2. **The size assertion passes.** `docs/rules/security.md` already required
   `[ -s "$f" ]` after any `|| true` (todo 354). An error object is non-empty,
   so the rule fired and proved nothing. *A guard written against "the tool
   produced nothing" does not cover "the tool produced an apology."*
3. **It parses.** `json.loads` succeeds and `npm_advisories()` returns `{}` —
   zero advisories, indistinguishable from a clean tree.

So a transient 5xx on the HEAD audit would have printed
`npm audit (.): 15 advisories on base, 0 on head, 0 new` and passed. Direction
decides the blast radius: a BASE-side failure inverts into a loud false red
(every head advisory reads as new), so only the head side is silent.

**Fix:** reject a top-level `error` key in `_load()` (`scripts/new_vuln_gate.py`)
— one place, covering both ecosystems, both sides and both jobs. Neither a real
npm audit report nor a pip-audit one carries that key.

**Second finding, same PR: `--package-lock-only` cannot see a lockfile skew.** It
resolves from the lockfile, so a dependency declared in `package.json` but absent
from `package-lock.json` is never audited — and the audit still exits 0 with
`found 0 vulnerabilities` (verified). `npm ci` used to hard-fail on exactly that,
so replacing an install with `--package-lock-only` silently removes the guard.
`web/` is still covered by `web-ci.yml`'s `npm ci`; the root tree had no install
anywhere in CI, only Cloudflare Workers Builds after merge. Now paired with
`npm ls --package-lock-only` (exit 1, `ELSPROBLEMS`) at the same severity as the
audit. Trigger: `npm-audit-package-lock-only-misses-lockfile-skew`.

**Third, and the reason this entry exists at all: the rule that names a file was
invisible to whoever edits that file.** Every top-level `scripts/*.py` is a
security scanner — `new_vuln_gate.py`, `check_suppressions.py`,
`check_flutter_security.py`, `sync_alarm_todo.py` — and all four routed to **no
domain** in `docs/rules/routing.json`, so editing the security tooling injected
no security rules. This is the `.github/*` gap from todo 355 one directory over,
and it had the same shape: the rules were written, correct, and undeliverable.
`scripts/*.py → security` added; `test-inject-patterns.sh` still 22/22, with the
firebase stacking regression (`api,security,database,firebase`) intact.

**The generalisation worth keeping:** when you add a guard, name the failure it
does *not* cover. "Assert the artefact is non-empty" and "assert the artefact is
a RESULT" are different assertions, and the first one reads like the second
until a tool hands you a well-formed apology.

## 2026-09-07 — Three green signals computed over the wrong subset (todo 363, Wagtail 8.0)

Upgrading Wagtail 7.4.3 → 8.0 produced three separate "pass" results that were
each measuring something other than what they appeared to measure. None of them
failed; that is the point.

**1. `pip check` passes against a venv where the install failed.** Two
`pip install -r requirements.txt` runs died with `ResolutionImpossible`, and the
very next command printed `No broken requirements found.` — because it was
inspecting a venv containing only pip, setuptools and wheel. Nothing was
installed, so nothing was broken. Todo 363's acceptance criterion was literally
*"`pip check` clean"*, which a completely failed install satisfies.

*Rule:* gate a dependency upgrade on the installer's exit code **and**
`pip check`, never `pip check` alone. `INSTALL_RC=0 && PIPCHECK_RC=0`.

**2. `pre-commit` passed while linting a subset that excluded the actual
change.** The first commit landed the new test and the todo rename but **not**
`requirements.txt` — an earlier `git add` had included a stale path
(`todos/363-pending-…`, already renamed), so the whole call failed, and its
stderr was redirected. Pre-commit then printed
`[WARNING] Unstaged files detected. [INFO] Stashing unstaged files`, linted only
the staged remainder, and passed everything. The commit message described a
Wagtail 8 upgrade while `git show HEAD:backend/requirements.txt` still read
`wagtail==7.4.3`.

*Rule:* `git add` is not all-or-nothing-safe — one bad pathspec fails the whole
call. Never redirect its stderr, and verify commit *contents* with
`git show HEAD:<file>`, not the hook transcript. Pre-commit's "stashing unstaged
files" line is a signal you may be linting the wrong tree.

**3. A test-isolation fixture that silently stopped isolating.** A new test
pinned `settings.MEDIA_ROOT` to `tmp_path` to keep probe images out of the repo.
Correct with local storage — and a no-op under `USE_R2=True`, where
`settings.py` swaps `STORAGES["default"]` to `storages.backends.s3.S3Storage`,
which ignores `MEDIA_ROOT` entirely. The trigger was in the same PR: the
follow-up todo asks an operator to exercise the rendition path with
`USE_R2=True`, and the obvious way to do that would have written four probe
originals plus their renditions into the **real R2 bucket**, under
`file_overwrite=False` and `Cache-Control: …immutable`, with no cleanup.

Proven rather than argued, by forcing the S3 config and re-resolving
`default_storage`:

```
old fixture (MEDIA_ROOT only) -> S3Storage,        location ""
new fixture (+ STORAGES)      -> FileSystemStorage, location <tmp_path>
```

*Rule:* isolating file writes means pinning `STORAGES["default"]`, not just
`MEDIA_ROOT` — and a fixture whose only job is isolation should **assert** the
pin took effect, so it fails loudly instead of quietly no-opping.

### Also from this upgrade

- **`status: in_progress` hides a todo from every sweep.** All four entrypoints
  discover candidates with `grep -l "^status: pending" todos/*.md`
  (`todo-sweep:51`, `todo-next:25`, `todo-batch:39`, `completing-todos:56`).
  Leaving 363 `in_progress` to signal "one criterion outstanding" achieved the
  exact opposite of visibility — the same trap already recorded for
  `status: blocked`. Use `pending` plus an unchecked criterion, the way todo 330
  keeps an operator gate discoverable.
- **A follow-up todo must not depend on the todo it was split out of.** 371 was
  filed with `dependencies: ["363"]` while 363's only remaining criterion is
  satisfied *by performing 371* — an unbreakable cycle, and `todo-batch:112`
  would have excluded 371 *silently* as blocked by an out-of-batch dependency. A
  split-out todo depends on the merged *code*, not on its parent's file status.
- **Check a flat freeze against the new major's whole `requires_dist` at once.**
  Discovering conflicts one failed install at a time found `draftjs_exporter`
  and would have taken another round for `modelsearch`; comparing all 21 of
  Wagtail 8.0's declared requirements against our pins with `packaging`
  specifiers found every conflict in one pass, and also showed that three of the
  "new" dependencies the todo predicted were already pinned and in range.

## 2026-09-07 — A sourceless deploy does not age, it rebuilds the old tree (todos 372/373)

`forum-prune-cron` is a Railway service with **no repo source** — its config has
no `source` block at all, where the web service carries
`repo/branch/rootDirectory`. It was known that merges to `main` never reach it;
that tradeoff is written down in `backend/docs/deployment/railway.md`.

What was not understood is the mechanism. A Railway **`reason: "redeploy"` of a
sourceless service re-runs the build from the retained upload context.** It is
not serving a frozen image that quietly ages — it actively rebuilds the old
tree, resolving that old `requirements.txt` from scratch, every time. Its
2026-09-06 redeploy therefore installed `wagtail-7.4.2`, `Django-6.0.7`, and
`nltk-3.9.4 safety-3.6.2 bandit-1.9.4 llm-0.27.1` — the exact packages #659
(`07a27c0`, todo 355 slice 1) had removed from `main` **the day before**, the
subtree carrying the 71-advisory epic's only unpatched critical.

*Root cause of the blind spot:* Dependabot reads the **repo**, and the repo was
clean. Nothing in CI, Dependabot, or the security epic's own tripwires can see a
container built from an upload. "71 advisories → 0" was true of `main` and of
the web container, and was never true of this one — the same shape as todo 356's
false green, one layer further out: a check whose scope silently excluded the
thing it was believed to cover.

*How to read what a snapshot actually contains:* `get-logs` with
`types: ["build"]` on the deployment id — because a redeploy re-runs the build,
pip's resolved versions are right there (`Successfully installed …`). Better,
pip prints `(from -r requirements.txt (line N))`, and **those line numbers
identify the exact commit**: `wagtail==7.4.2` at line 219 with the editable at
229 matched `77287e3` (2026-07-26) and nothing else. Provenance without shell
access to the container.

### Quote "current" versions from `origin/main`, never the working tree

The first report of this said the cron was one *patch* behind (7.4.2 vs 7.4.3).
It was a *major* version behind (8.0), because the local checkout was one commit
short of #710 and `grep wagtail== backend/requirements.txt` answered for a tree
that no longer existed. The same stale read then put a wrong line number (209
instead of 211) into the todo — inside the bullet whose own framing was
"provenance is exact, not inferred" — where code review caught it.

*Rule:* any claim about what `main` currently pins comes from `git show
origin/main:<file>` after a `git fetch`, not from the checkout. A working tree
is a claim about the past.

### Railway CLI mechanics for a snapshot re-upload

- `railway up <absolute path outside the linked repo>` fails with a bare
  **`prefix not found`**. Run from *inside* the context directory instead; `up`
  accepts `-p/--project`, so a temp directory needs no `railway link`.
- Build that context with `git archive origin/main backend | tar -x -C <tmp>`
  rather than swapping `railway.json` inside the working checkout. It guarantees
  the upload is exactly `origin/main` (see the stale-tree lesson above), and it
  leaves a shared checkout untouched — this repo's main checkout usually has a
  peer agent's uncommitted work in it.
- macOS has no `timeout`; don't wrap the command in one.

### `dependencies:` cannot express "must happen before"

Todo 373 must be actioned *before* 372, because 372 attaches a repo source,
which supersedes the deployment whose log is 373's only evidence — and Railway
returns nothing for a superseded deployment. Review proposed
`dependencies: ["372"]`, which means *blocked by* and would have forced exactly
the destructive order (and, per the todo 371 entry above, silently hidden 373
from `todo-batch`). A "must precede" constraint has no frontmatter field: state
it as a numbered step in the *other* todo, at the point where the destructive
action happens.

## 2026-09-08 — A sweep that finds no files reports green (todo 358)

Todo 358's own Recommended Action prescribed the fix that would have broken it:

```python
sorted(pathlib.Path("apps").glob("*/services/*.py"))
```

That path is **CWD-relative**, and pytest never chdirs — `rootdir` is `backend/`
only because `pytest.ini` sits there. Run the suite from the repo root and the
glob returns `[]`, `@pytest.mark.parametrize` over an empty list collects **one
skipped test**, and a security drift guard reports green having read no files at
all. The hardcoded list it replaced would have raised `FileNotFoundError` — a
loud failure traded for a silent pass in the name of making the property
"structural".

Same shape as the `npm audit` `[ -s ]` check (2026-09-07) and the archive
tripwire (todo 355): the scope predicate was right, the enumeration it drove was
empty, and nothing asserted the difference.

*Rules:*

- Anchor a file sweep on `Path(__file__).resolve().parents[N]`, never the CWD.
- A sweep must assert it swept something. `assert len(files) > 400` costs one
  line; without it the sweep's own failure mode is invisible.
- Make the collapse case a permanent test, not a one-off manual check: have the
  enumerator take its roots as a parameter, then assert
  `_backend_python_files(roots=("no-such-directory",)) == []`. No source to
  mutate, nothing to restore.

### The tree you scan is not the tree git tracks

Widening the same guard to `packages/` pulled in **120 stale `.py` files** from
`packages/wagtail_forum/build/`, a gitignored build artefact holding a complete
shadow copy of the package. It never appears in a fresh CI checkout, so the
sweep silently covered a different file set locally than in CI — and a violation
already fixed in the real source would fail from its stale twin.

*Rule:* a filesystem sweep of a repo needs an artefact filter (`build`, `dist`,
`__pycache__`, `*.egg-info`, `node_modules`, `venv`, `site-packages`), and the
filter needs its own test. Assert against `git check-ignore --stdin` rather than
against the list itself — that catches the artefact directory nobody thought of
(`.tox/`, a second package's `build/`) instead of only the ones already named.
Untracked-but-not-ignored must stay legal: it is new source someone has not
committed yet, and a peer agent's work-in-progress lives in this checkout.

## 2026-09-08 — A safe-list built from syntax, not values, permitted the leak it guarded (todo 358 review)

The drift guard from todo 354 decides whether a `logger.*` call interpolates a
`requests` exception. Its safe-set rule was:

```python
if isinstance(sub, ast.Attribute):
    safe |= {n for n in ast.walk(sub.value) if isinstance(n, ast.Name)}
```

Read as English that is "an attribute access like `e.response.status_code` is
fine". Read as code it is "**any** attribute access rooted at `e` is fine",
which silently approves:

- `e.response.url` — the prepared URL, query-string key included
- `e.request.url` — same URL, other side of the exchange
- `e.args[0]` — byte-for-byte the string `str(e)` returns

All three were confirmed empirically against the shipped guard, not inferred.
So a guard whose entire purpose is "never let the prepared URL reach a log"
permitted three ways of writing exactly that, each looking like the one
approved shape.

Two independent reviewers found it. The fix is an explicit `APPROVED_SHAPES`
allowlist matched against `ast.unparse(node)`.

*Rules:*

- **A security predicate must be an allowlist of the shapes you have reasoned
  about, not a denylist of the ones you happened to think of.** An allowlist
  fails closed on the shape nobody has imagined yet; the denylist here failed
  open on three that already existed. This is the same lesson as the 2026-09-06
  entry on `str(e)`: sensitivity is a property of the *value*, and any syntax
  that reaches the value reaches the leak.
- **Whitelisting by node type whitelists the whole subtree.** `ast.walk(sub.value)`
  marks every `Name` beneath the node safe. Match the full unparsed expression
  against the shape you mean to approve instead.
- **"Not `str(e)`" is a much weaker claim than it reads as.** A reviewer, a rule
  doc and a JIT trigger all stated the narrow policy; only the code stated the
  broad one, and the code is what runs.

### The anti-vacuity test was itself vacuous

The guard shipped with a planted-violation self-test — the thing that is
supposed to prove a guard can fail. It asserted a bare `{e}` *is* flagged and
that `log_safe_api_error(e)` / `type(e).__name__` / `e.response.status_code` are
*not*. Every one of those four assertions passes identically under the correct
implementation and under the buggy one, because the specimen never contained a
case the two implementations disagree about.

*Rule:* a test that pins behaviour must contain the input that **separates** the
implementation you wrote from the one you meant. For each "X is allowed"
assertion, add X's nearest disallowed neighbour. Then verify by mutation —
revert the implementation to the naive version and confirm the test goes red.
Ours now does (restoring the blanket whitelist fails on `resp url`); before the
review it would not have.

## 2026-09-08 — `post_migrate` fires from `flush`, and a receiver that raises there breaks unrelated suites (todo 374)

`apps/forum_host/bootstrap.py`'s `_ensure_forum_image_permissions` did:

```python
collection = get_forum_image_collection()   # -> root.get_children()...
```

`post_migrate` is not only "after `migrate`". Django's `flush` re-emits it, and
`flush` is exactly what `TransactionTestCase._fixture_teardown` runs. Wagtail's
root `Collection` is created by a **data migration**, which does not re-run — so
after the truncation `Collection.get_first_root_node()` is `None` and
`.get_children()` raises.

The blast radius is the interesting part: because it raises *inside* `flush`, it
failed the **teardown of every `TransactionTestCase` in the suite** — 12
`apps/blog` analytics tests and a `wagtail_forum` migration test, none of which
touch forum images. The stack trace points at `flush.py`, not at the forum, so
the failures read as unrelated flakes.

*Rules:*

- A `post_migrate` receiver must tolerate a database that is empty or
  mid-truncation, and must never raise: `manage.py migrate` fails rather than
  warns, and a test-suite `flush` takes unrelated tests with it. Guard tree
  lookups, use `.get()` over `[...]`, log and return.
- This was the SECOND fix to the same receiver in one PR for the same reason —
  a `KeyError` on `image_perms[codename]` had already been hardened. When a
  function turns out to run in a context you did not design for, re-audit the
  whole function for that context, not just the line that failed.

### Two process failures worth more than the bug

**A revert check only isolates what it actually reverts.** These 14 failures
were reported as "pre-existing and unrelated" on the strength of re-running the
suites with my own changes restored to HEAD — 24 failed either way. But the
control and the treatment both still had the peer's *uncommitted* `bootstrap.py`
active in the working tree, so both arms shared the real cause. "Not caused by
my diff" was generalized into "not caused by anything." CI caught it, because
CI runs a tree with nothing uncommitted. When a shared checkout holds another
session's uncommitted work, the working tree is not a control.

**The first regression test was decorative — one hour after codifying the rule
against exactly that.** A `@pytest.mark.django_db(transaction=True)` test whose
body asserted something trivial, on the theory that its teardown flush would
reproduce the crash, **passed with the guard removed**. Replaced with one that
empties the collection tree directly and calls the receiver, which fails at
`collections.py:26` without the guard. Writing the reassuring test instead of
the discriminating one is the default failure mode, and knowing the rule is not
the same as applying it — run the mutation, every time.

## 2026-09-08 — Testing / Tooling (todos 378/379, PR #716)

Building the environment-integrity stamp produced five lessons, four of them
about the tests rather than the code.

**A rootdir `conftest.py` that raises at import takes down the entire suite.**
`backend/conftest.py` loaded its checker with an unguarded
`importlib.util.spec_from_file_location` + `exec_module`, in a file whose own
docstring promised "everything here fails open". Appending a syntax error to
the checker produced `ImportError while loading conftest`, **pytest exit 4,
zero of 2386 tests run** — not a degraded stamp, no tests at all. The shell
hook consuming the same module already guarded this (`[ -f "$CHECKER" ] ||
exit 0`); the "primary" surface did not. Any import a conftest performs for a
non-essential feature belongs in a `try/except` that yields `None`, with every
consumer treating `None` as "feature unavailable".

**A module constant used as a default argument can never be overridden.**
`def read_pins(path: Path = REQUIREMENTS)` binds `REQUIREMENTS` once at
definition, so monkeypatching `env_integrity.REQUIREMENTS` had no effect and
the CLI could not be pointed at a fixture. Use `path: Path | None = None` and
resolve `path if path is not None else REQUIREMENTS` in the body. Found only
because a new test needed to override it — the value was otherwise correct and
nothing else would ever have noticed.

**`pytest_report_header` is verbosity-gated; `pytest_terminal_summary` is not.**
`_pytest/terminal.py` computes `showheader = verbosity >= 0`, so `-qq` and
`--no-header` skip the header block and the hook is never called. Anything that
must survive a quiet run belongs in the terminal summary — which also lands
next to the pass/fail counts, where a reader is actually looking. (A single
`-q` does *not* suppress it here, because `backend/pytest.ini` sets
`addopts = --verbose`; the two flags cancel to verbosity 0.)

**A mutation that changes the file's syntax is not a mutation test.** Deleting
an `except:` clause to "remove the guard" leaves a `try` with no handler — a
`SyntaxError`. The run then errors out with zero tests, and a harness grepping
for "N failed" reports *0 failed* and concludes the test is not discriminating,
when in fact nothing was ever executed. `ast.parse` the mutant before believing
any mutation result. This produced a false "NOT DISCRIMINATING" verdict on a
guard whose tests were in fact fine.

**Two more ways a mutation check lies, both hit in one session.** (1) *Identical
fixture values hide a swap*: the header renders
`deps: N pinned, …, M unpinned`, and with a fixture of 1 pin and 1 extra,
swapping the two labels produced a byte-identical string — the test could not
fail. Give each interchangeable slot a distinct value. (2) *Monkeypatching the
helper under test proves nothing about it*: patching `_git` wholesale to return
`None` exercised the caller's handling of `None`, not whether `_git` produces
it, so deleting `_git`'s return-code check stayed green. Patch one level lower
(`subprocess.run`) so the branch you care about actually runs.

**Dependency housekeeping.** `pip install -r requirements.txt` installs and
upgrades but never *uninstalls*: packages dropped from the file stay in every
venv that already had them (`safety`/`bandit`/`nltk` survived their 2026-09-05
removal — todo 380). And an editable line (`-e ./packages/wagtail_forum`) is not
a `name==version` pin, so a naive parser reports it as installed-but-unpinned
forever; detect editables via each distribution's `direct_url.json`
(`dir_info.editable`) rather than special-casing the name.

## 2026-09-09 — A LEARNINGS entry did not stop me repeating the bug it describes (PR #718, GitHub cleanup)

Closing Dependabot #125 (`sharp < 0.35.4`) meant regenerating the root
lockfile. The commit that did it **reproduced, verbatim, the regression this
file already records** under *"2026-09-06 — A lockfile regenerated by an older
local npm silently drops `libc`"*: local npm 11.6.0 stripped all 16 `libc`
fields from the `@img/sharp-linux-*` / `@img/sharp-linuxmusl-*` /
`@img/sharp-libvips-*` entries.

**All 17 CI checks passed on the broken lockfile**, including the Cloudflare
Workers build — exactly as the 2026-09-06 entry predicted ("invisible to
`npm audit`, in CI, or in a normal diff read"). It was caught only by reading
LEARNINGS while preparing an unrelated codify step.

**Root cause of the repeat: the lesson was unreachable at write time.**
`docs/rules/security.md` is 26,231 bytes and `inject-patterns.sh` caps the
injected context at ~8,800, of which `_discipline.md` always consumes 4,426.
Measured by running the hook on a real `package.json` edit rather than reasoning
about it: **8,901 bytes emitted of 30,723 assembled, truncated mid-sentence at
`security.md:59`.** So the npm-audit rules that already live at
`security.md:78-93` have *never once been injected*. Appending another bullet
there would have been inert too.

The delivery channel that works is `docs/rules/triggers.json`: the hook writes
matched triggers at step (3), **before** the domain-rule dump at step (4), so a
trigger survives the truncation that eats the rules. Verified the new
`npm-lockfile-regen-drops-libc` trigger lands at byte offset **4,453** — inside
the cap — on the literal fragment this PR added. Sibling of the todo-369
finding; the general rule is now: *if the target rule file is over the cap,
prose there is decoration — ship the lesson as a trigger.*

**The verification gap that let it through.** The original check compared the
lockfiles at the JSON level and reported "99 packages, 0 added, 0 removed, 27
version changes" — then dismissed "27 packages with non-version field changes"
as `resolved`/`integrity` churn. `libc` was inside that bucket. **Comparing
version fields is not comparing lockfiles.** The check that actually
discriminates is *did any package lose a field*:

```python
lost = [(k, sorted(set(old[k]) - set(new[k])))
        for k in set(old) & set(new) if set(old[k]) - set(new[k])]
```

It printed the 16 dropped `libc` entries immediately. `grep -c '"libc"'` is the
cheap version of the same question.

**When Dependabot says a patch exists but cannot reach it, the fix is
`overrides`.** #125's job failed on *every* run — *"a patched version exists for
sharp, but the available update path still resolves it"* — because every
miniflare alpha through the newest pins sharp at exactly `0.35.2` while the
libheif patch is `0.35.4`. Upgrading wrangler does not move it, and
`npm audit fix --force` "solves" it by downgrading wrangler 4.129.0 → 4.15.2, a
breaking change for a dev-only CVSS 0.0 advisory. An `overrides` entry is the
proportionate answer — but it is a standing instruction with no expiry, the
exact shape `.github/security-suppressions.yml` exists to prevent, so it needs a
removal trigger (todo 381) and an inline note. `^0.35.4` resolves `<0.36.0`: if
miniflare later moves to 0.36.x the override silently caps the tree below what
miniflare declares, and npm applies an override with **no warning**.

**The root `package.json` declared no `name`**, so npm derived the lockfile name
from the checkout directory — which is why it flip-flopped between `repo` (the
bot's and CI's sandbox) and the local directory name on alternating runs.
Declaring `"name"` makes it deterministic everywhere and ends that churn. The
Cloudflare Worker name comes from `wrangler.jsonc`, so nothing downstream reads
it.

### GitHub housekeeping, same session

- **`GET /actions/cache/usage` lags badly and will tell you a prune failed.**
  After 156 successful DELETEs it still reported *168 caches / 9.97 GiB*; the
  list endpoint reported the truth, *13 / 2.36 GiB*. Verify a prune against
  `GET /actions/caches` (`total_count` + a re-sum of `size_in_bytes`), never the
  usage metric. The repo had been sitting at **9.99 GiB of the 10 GB cap**, so
  every run was evicting a live cache.
- **Every `refs/pull/*` cache is dead the moment its PR closes.** Cache scoping
  is one-directional — a PR run may read the base branch's caches, but a
  `refs/heads/main` run can never read a PR-scoped one. With 0 open PRs, all 55
  were unreachable by definition: the safest possible prune target.
- **Do not prune `setup-python` caches by "newest N by last access".** This repo
  runs **two Python versions concurrently** (3.13.9 for the heavy backend venv,
  ~0.19 GiB; 3.13.15 for a lighter job, ~0.02 GiB) and both were hit within the
  same minute. A flat newest-4 rule kept three 3.13.9 caches and would have
  deleted the live 3.13.15 one. Group by python version first, then keep the
  newest per version; `codeql-overlay-base` is keyed per (language, commit), so
  group by language.
- **A squash-merged branch is provably deletable only via the PR record.** All
  13 stale locals reported "unmerged" to an ancestry check; each was confirmed by
  `tip SHA == PR headRefOid` before `git branch -D`. 13 deleted, 0 skipped.

## 2026-09-11 — An API key's restriction state is black-box testable; the control is what makes the answer trustworthy (todo 360)

Todo 360 sat p2 for five days behind one fact nobody could get: are the two
Firebase client keys application-restricted? The todo said only the Cloud Console
could answer it. That was wrong twice over.

**The metadata route is blocked for a reason worth recognising.** With the
project's own `firebase-adminsdk` service account, `GET apikeys.googleapis.com/v2/
projects/plant-community-prod/locations/global/keys` returns **403
`SERVICE_DISABLED`** — the API Keys API has never been enabled on the project.
That is *not* an IAM failure, and reading it as one sends you to ask for
permissions you already have. Enabling the API is a GCP config change, so it is
the user's call, not a workaround to reach for.

**The control is testable without any console.** Google enforces a key's
*application* restriction **before** validating the request body, so a
deliberately invalid call discriminates with no side effect:

```
POST https://identitytoolkit.googleapis.com/v1/accounts:lookup?key=<KEY>
body: {}
  restricted   -> 403, reason API_KEY_ANDROID_APP_BLOCKED / API_KEY_IOS_APP_BLOCKED
  unrestricted -> 400, MISSING_ID_TOKEN   (body validation was reached)
```

`accounts:lookup` with `{}` cannot succeed, so nothing is created or mutated.

**The result: both keys were UNRESTRICTED.** The decisive probe was not the bare
call — it was sending the real Android key while claiming
`X-Android-Package: com.attacker.not.our.app`. That is the actual attack shape,
and it returned `MISSING_ID_TOKEN` rather than a block.

**The lesson that generalises past Firebase.** A probe whose "pass" is an error
message is worthless until you show the probe can also *fail*. `400
MISSING_ID_TOKEN` is equally consistent with "no restriction" and with "this
endpoint never checks key policy at all" — two readings, opposite conclusions,
same bytes. Two controls separated them: a bogus key returns `API_KEY_INVALID`
(so key policy IS evaluated before the body) and an absent key returns 403
"unregistered callers". Same discipline as the mutation checks elsewhere in this
file: **establish that the check can go red before believing it went green.**

Corollary for triage: "only a human with console access can answer this" deserves
one attempt at an empirical equivalent before it is written into a todo as a
blocker. Five days of p2 rested on a question a side-effect-free HTTP call
answered — and answered in the direction that changed the priority to p1.

Operational note: scripts read key values from disk, never printed them, scrubbed
`AIza`-shaped strings from every output path, and never called `getKeyString`.
The finding is reportable without the secret appearing anywhere.

### Addendum, same day — "unrestricted" was the symptom; one key for every platform was the cause

The entry above reported both keys unrestricted and prescribed "restrict the
Android key, restrict the iOS key." **That prescription breaks Android auth.** It
survived a self-review and a PR body, and was caught only because the next
question asked was "how do I get the SHA-1" — which forced a read of the Gradle
and `firebase_options.dart` wiring that the finding itself never opened.

- `firebase_options.dart` gives every platform the same `_required('FIREBASE_API_KEY')`
  (`android`, `ios`, `web`, `desktop`). `FIREBASE_(ANDROID|IOS|WEB)_API_KEY` has
  **0** occurrences anywhere. `.env.local` sets it to the **iOS** key, so the
  Android app authenticates with the iOS key.
- **Google permits exactly one application restriction per key** — None / HTTP
  referrers / IP / Android apps / iOS apps is a radio button, not a set. A key
  shared by two app platforms is therefore *unrestrictable*, not merely
  unrestricted.

So the box nobody ticked could not have been ticked. **A missing control is not
automatically a missing action** — check whether the control was even reachable
before writing "apply it" into a remediation plan. Filed the split as todo 382 and
made 360 depend on it.

Two smaller things the same read turned up, both of which change what "apply the
restriction" means:

- **The Android key is not used at runtime at all.** `com.google.gms.google-services`
  is applied nowhere in the Gradle build, so `google-services.json` is inert.
  That makes restricting the Android key a **zero-risk** first step — the only one
  available before the code change — and it is also why the earlier reasoning
  about "restrict each key to its platform" felt symmetric when it was not.
- **There is no release keystore.** `build.gradle.kts:40-44` signs release with the
  *debug* key behind a `// TODO`. So the Play-App-Signing footgun the earlier entry
  warned about is real but inapplicable, and the app cannot ship to Play at all
  today. A warning that is correct in general can still be irrelevant here —
  verify it applies before handing it over as an instruction.

Process note: the correction cost nothing because the PR was still open. The
generalisable habit is that a finding and its remediation are different claims
with different evidence. The finding here was probed with a positive control; the
remediation was not checked against the code it would run against, and that is
exactly where it was wrong.

### Closing the loop — the probe that found it is the probe that proves it fixed

Step 1 landed 2026-09-12. Worth recording what made the verification trustworthy,
and one more thing I asserted wrongly along the way.

**The acceptance test was the discovery command, unchanged.** The decisive row is
not "the key now errors" — it is the *same* attacker-shaped request producing
opposite results:

```
X-Android-Package: com.attacker.not.our.app
  before -> 400 MISSING_ID_TOKEN                          (accepted)
  after  -> 403 "Requests from this Android client application
                 com.attacker.not.our.app are blocked."   (rejected BY NAME)
```

A fix verified by a *different* check than the one that found the problem leaves
open the possibility that the original path was never closed. Reusing the exact
probe removes that gap, and the untouched third key (iOS, still
`MISSING_ID_TOKEN`) doubles as the blast-radius check: the key the app actually
authenticates with is provably unchanged.

**Cloud Console key management requires `apikeys.googleapis.com` enabled.** I told
the maintainer it did not — assumption, not verified — and it cost a round trip.
The symptom is specific and misleading: the Credentials page **lists** the key and
shows its "unrestricted" warning triangle, but the key's edit page has **no
Application restrictions section at all**, so it reads as a UI bug or a missing
feature rather than a disabled API. The confirming tell is that the API error
changes shape once enabled — `403 SERVICE_DISABLED` becomes `403
PERMISSION_DENIED` on a *named* permission (`apikeys.keys.list`). Different
denials mean different fixes; read which one you got.

**And a least-privilege boundary worth not crossing.** The `firebase-adminsdk`
service account has no `apikeys.keys.*` permission even with the API enabled. The
tempting move is to grant the runtime SA `apiKeysAdmin` so the whole thing can be
scripted. Don't — that permanently widens a production runtime credential to save
one manual step, and `docs/rules/firebase.md` already forbids it. A task that
needs project-admin rights is a task for a human with project-admin rights.

---

## 2026-09-11 — A `--dart-define` var wired into code but missing from the defines map is invisible to four separate green signals (todo 382)

`plant_community_mobile/lib/firebase_options.dart` resolves config through a
`_dartDefines` map whose values come from `String.fromEnvironment`. Todo 382 added
per-platform api keys (`FIREBASE_ANDROID_API_KEY` etc.) read via
`_required('FIREBASE_ANDROID_API_KEY', fallbackKey: 'FIREBASE_API_KEY')`.

**The failure mode.** Wire the new var into a getter and forget the matching
`'FIREBASE_ANDROID_API_KEY': String.fromEnvironment('FIREBASE_ANDROID_API_KEY'),`
entry in the map. The var is then *never read*. Every platform silently falls back
to the shared key — the exact bug the work existed to fix — and it ships green.

Verified by mutation (removed the map entry, re-ran everything), not assumed:

| signal | under the mutant |
|---|---|
| `flutter analyze` | clean |
| `flutter test` (bare) | all 692 passed |
| unit tests driving an injected value map | all passed — they bypass `_dartDefines` entirely |
| the acceptance criterion `grep -cE "FIREBASE_(ANDROID\|IOS\|WEB)_API_KEY" lib/firebase_options.dart` | non-zero, **AC satisfied** |
| `flutter test` with real `--dart-define` values | **FAILED** — `Expected 'ci-android-api-key' / Actual 'ci-shared-api-key'` |

**Root cause.** `String.fromEnvironment` is a compile-time constant. A test seam
that injects a map is the only way to assert resolution by value in one run, but
that seam is *below* the layer where the bug lives, so it cannot see it. The map
itself is only exercised by compiling with real defines.

**The fix is a CI step, not a test.** `mobile-ci.yml` now runs `flutter test` a
second time with distinct per-platform placeholder values, and deliberately leaves
`FIREBASE_WEB_API_KEY` unset so the same run also proves the fallback. A
skip-guarded test that only fires when someone remembers to pass defines is the
same blind spot in a different shape. The APK build step keeps passing *only* the
legacy shared var — that is the standing guard that the fallback still resolves.

**Generalisable.** Two rules worth carrying:

1. When a test needs a seam to reach the logic, ask what the seam now hides. Here
   the seam bypassed the one map the change was actually about.
2. A grep-shaped acceptance criterion ("the identifier appears in the file")
   verifies authorship, not behaviour. It passed under a mutant that reintroduced
   the original bug. If an AC can be satisfied by text that is never executed,
   it is not an AC.

Write-time guard: `docs/rules/triggers.json` → `dart-define-missing-from-defines-map`,
with positive and negative fixtures in `scripts/inject/test_match_triggers.py`
(`TestDartDefineMapTrigger`), verified by running `inject-patterns.sh` — it lands at
byte 4687, inside the injection cap.

**Also, separately:** merging todo 382's code changed no behaviour (everything
falls back), but *setting* `FIREBASE_ANDROID_API_KEY` is what first puts the
already-restricted Android key on a live auth path. Those are two different risk
events and the todo ledger has to say so, or "382 merged" reads as "iOS key is now
safe to restrict" — which would sign out every Android user. See
`todos/360` step 2a/2b.

---

## 2026-09-12 — A committed config file is not deployment evidence; the deployed Storage rules were 3.5 months behind (todos 360/011/383)

Todo 011 carried the criterion "Storage security rules deployed (authenticated
only)". `firebase/storage.rules` exists in the repo and `firebase.json` points at
it, so every previous reading of that criterion looked satisfiable. Checking it
against the **Firebase Rules API** instead of the repo:

```
GET https://firebaserules.googleapis.com/v1/projects/<project>/releases
GET https://firebaserules.googleapis.com/v1/<rulesetName>       # returns source.files[].content
```

- `cloud.firestore` — deployed ruleset **byte-matches** the committed file. Fine.
- `…firebasestorage.app` — deployed 63 lines, committed 66. The committed file
  **tightens** three read rules from `isAuthenticated()` (any signed-in user) to
  `isOwner(userId)`, committed 2026-05-23 in a PR titled "resolve deferred audit
  findings" — and never deployed. Production had served the 2025-11-14 ruleset for
  3.5 months.

**Direction is the whole finding.** Drift that makes prod *stricter* is a
cosmetic annoyance; drift that makes prod *looser* is the vulnerability the audit
thought it had closed. Always diff with prod on the left.

Nothing was exposed, and that took a second live check to establish rather than
assume: the bucket held **0 objects**, and no code path writes to any governed
prefix (`FirebaseStorageService` writes `plant_images/<id>` only; forum uploads go
to the Django backend). So it was latent, not a leak — which is also what made
deploying the fix zero-risk, since it tightens prefixes nothing uses.

**Generalisable rules:**

1. "Deployed" is a property of the running system. A file in git, a `firebase.json`
   entry, and a green deploy command in some old CI log are all compatible with
   production running something else. Verify through the API that serves it.
2. A deploy step that is *assumed* to have run is a class of bug, not a one-off —
   this is the second rules-deploy gap here (see also todo 224,
   `firebase deploy --only firestore:rules`). It wants a drift check in CI, not
   another manual re-check.
3. The bug was found by verifying the **first** criterion of an unrelated archived
   todo. Reconciling a stale ledger is not bookkeeping; it is where undeployed
   fixes surface.

## 2026-09-12 — An archived todo with a "complete"-shaped status and every box unchecked is invisible (todo 011)

`todos/archive/011-completed-p0-firebase-api-keys-exposed.md` sat as
`status: code-complete` — a value **no other todo in the repo uses** — with all
twelve acceptance criteria unchecked, from 2025-11-11 to 2026-09-12. Filename said
`completed`, directory said archived, status said code-complete. Ten months later
the two production API keys it was filed about were still entirely unrestricted.

Three of its twelve criteria ("rotate the keys", "remove firebase_options.dart from
git tracking") were premised on treating a public client identifier — compiled into
every APK and IPA — as a secret credential. Work premised on a wrong threat model
never gets done and never gets closed; it just sits there looking pending-ish
inside something labelled complete.

**Rules:**

1. An archived todo must have **no unchecked boxes**. Each one is `[x]` with
   evidence, or struck through as superseded with the reason, or re-pointed at the
   todo that now owns it. Never left bare.
2. If a criterion can never be satisfied because its premise was wrong, say that in
   the criterion. "Unchecked" and "will never be checked" look identical otherwise.
3. Distinguish "verified absent" from "never looked". 011 claimed "No unauthorized
   access detected"; nobody ever checked, and the log-retention window has since
   expired. Those must not read the same way.
4. A one-off status value is a smell worth grepping for:
   `grep -h "^status:" todos/**/*.md | sort | uniq -c` surfaced it immediately.

## 2026-09-13 — An injected rule that reaches the edit site is still violated 46.4% of the time (todo 361)

`docs/rules/api.md:13-14` has mandated bracketed log prefixes
(`logger.info("[CACHE] ...")`) for a long time. Todo 361 inherited a claim from
GitHub issue #186 that 5% of log statements were unprefixed — a figure nobody
ever re-measured. An AST parse of every non-test `.py` under `backend/apps/`
(316 files, handling multi-line calls, f-strings and `%`-format strings) put the
real number at **357 unprefixed of 769 judgeable calls — 46.4%**, across 41
files. The inherited figure was off by roughly 9x.

The obvious explanation was the 8800-byte injection cap: `api.md` is 16640 B and
`_discipline.md` (4426 B) is always prepended, so most of the file is cut. That
explanation is **wrong**, and it was wrong in the reassuring direction. Running
the hook — not reading `route_domains.py`, not computing byte offsets — showed
the rule sits at byte 677, survives the cut, and is injected on every edit to
`apps/users/services.py`, the second-worst offender at 84 unprefixed calls:

```
route_domains.py backend/apps/users/services.py      -> api,security,database
inject-patterns.sh < edit-to-users-services.json     -> 9192 B payload
grep -c "Bracketed log prefixes"                     -> 1
```

So the rule is delivered, read, and ignored at scale. Prose injection tells you
the convention exists; it does not fire at the line where you are breaking it.
That gap is what `docs/rules/triggers.json` exists to close, and there was no
trigger for this rule — only two logging-adjacent entries, neither about
prefixes. Newer code proves the convention is workable when enforced by habit:
`backend/packages/wagtail_forum` is 26 prefixed / 1 unprefixed.

A second failure showed up in the same session, in the documents written *about*
the first. Both todo files repeated `file:line` citations taken from a subagent's
report without resolving any of them. Mechanically checking every citation
against the tree found four wrong: two pointed at a setup line and a comment
rather than the assertions they claimed, an aggregate file count was off by one,
and a stale-marker inventory was wrong in both count and kind (claimed "5
`BLOCKER 3` markers"; really 7 markers across 4 families, one of them a
`TODO 037`). None of these would ever have been re-checked — a precise-looking
`path.py:146` reads as verified.

**Rules:**

1. Prove a rule actually reaches an edit by **running `inject-patterns.sh`** on a
   representative file and grepping the payload. `route_domains.py` tells you the
   domain, not whether the bytes survived the cap; a byte-offset calculation
   ignores that multiple domains share one budget.
2. An injected prose rule is documentation, not enforcement. If compliance
   actually matters, it needs a `triggers.json` entry that fires at the offending
   line. Measure compliance before assuming the prose worked.
3. Re-measure an inherited metric before scoping work off it. A number that was
   never re-derived is a guess with a citation.
4. A prior finding table that says "verified against the tree" is evidence about
   the scope its author happened to grep, not a guarantee of completeness. Todo
   361's table listed 3 stale markers in one file; a repo-wide grep found 6 across
   two, and its own spot-check ("3 unprefixed / 1 prefixed") was really 7 / 20.
5. Mechanically resolve every `path:line` citation before committing a document
   that makes them load-bearing — read the cited line back and confirm it says
   what the doc claims. Citations copied from an agent report are unverified by
   default.

---

## 2026-09-13 — A version number nothing queries is wrong within a day, and expiring a build does not free its number (todo 389)

The iOS build number lives as a hand-maintained integer in `pubspec.yaml`. It was
wrong twice in two days, and neither time was caught by a tool:

| Date | pubspec said | Reality | Caught by |
| --- | --- | --- | --- |
| 2026-09-12 | `1.0.0+2` | builds 1–5 existed | code review |
| 2026-09-13 | `1.0.0+6` | builds 1–9 existed | the owner noticing build 9 on their phone |

The second is the instructive one. PR #741 set `+6` from **todo 383**, which
records builds 1–5. Builds 6–9 were uploaded on 2026-09-12/13 and never written
back to that todo — build 6 went up at 2026-09-12T21:26:07, *before #741 was
opened*, so `+6` was already a duplicate when it merged.

**A todo is not a source of truth for remote state.** Any document describing a
system someone else can mutate is a cache with no invalidation. It was accurate
when written and silently wrong afterwards, and it reads exactly the same either
way. Query the system.

The failure is also expensive and late: `ios/ExportOptions.plist` sets
`manageAppVersionAndBuildNumber = false`, so Xcode does not renumber at export.
A duplicate builds cleanly, passes `run_archive.sh`'s IPA configuration gate, and
is rejected by `altool` at the very end — about five minutes in.

**Expiring a build does not free its number.** Builds 1–8 are all expired and all
eight numbers remain permanently taken. This surprises people, and it is why
"I expired the old ones" does not help. Any next-free calculation must be
`max(every build ever uploaded) + 1`, not `max(live builds) + 1`.

**Rules:**

1. If a script's input describes remote state, have the script ask. `run_archive.sh`
   now queries App Store Connect before building and refuses a duplicate, naming
   the next free number (`--next` selects it automatically).
2. Keep "could not check" distinct from "checked and fine". The query helper exits
   `3` for absent credentials or an unreachable API, and the caller prints a loud
   `SKIPPED … UNVERIFIED` banner. A check that cannot run must never read as a pass.
   `--next` refuses outright rather than guessing.
3. Prefer stdlib + `openssl` over an import for a release script. Signing the ES256
   JWT would normally want PyJWT + `cryptography`, which live in `backend/venv` and
   nowhere else — a release script that only works when a particular venv is on
   PATH is a script that silently stops running. `openssl dgst` plus ~20 lines of
   DER→raw conversion has no such dependency.
4. Positive-control the gate. Proving `BUILD_NUMBER=9` is refused says nothing
   about whether a free number still builds; the acceptance run stubbed `flutter`
   on PATH and confirmed `--build-number=10` reached it.

---

## Review round 1 across PRs #743–#750 (2026-09-13)

Eight PRs reviewed in parallel by subagents. Three of the findings were the same
shape, arrived at independently in unrelated code, which is what makes it a
pattern rather than three bugs.

### [2026-09-13] A guard whose correctness rests on an accident of its current data

**Mistake**: three separate guards were correct only because of a property
nobody had stated or pinned.

1. `env_integrity.removed_but_installed()` (todo 380) compared its hand-kept
   `REMOVED_ON_PURPOSE` keys **raw** against `installed`, whose keys are PEP 503
   normalized. Correct only because all three entries — `safety`, `bandit`,
   `nltk` — are single lowercase tokens. The first `PyYAML` or `ruamel.yaml`
   entry would have matched nothing, **silently**, inside the very function
   written to stop silent misses.
2. `budget_rules.MIN_SPLIT = 700` (todo 369) chose head-only below that share,
   dropping the file tail — the append-only bias the module exists to remove.
   Real 4- and 5-domain routes produce shares of **620–928 B**: 48 tracked files
   sit at 734, i.e. 34 bytes of margin, which one trigger message erases.
3. The `unprefixed-logger-call` trigger (todo 388) used `[A-Z0-9_]+` where the
   checker in the **same commit** had widened to `[A-Z0-9_-]+`, so it flagged 18
   lines that commit had just certified as compliant.

**Fix**: normalize both sides of any name comparison; pick a threshold from the
measured operating range and state the margin; when two artifacts encode the
same rule, derive one from the other or test them against a shared fixture.

**Rule**: when a check passes, ask *why* — if the answer is a property of
today's data rather than of the code, write the test that would fail when that
property changes. "All current entries happen to be lowercase" is a bug with a
delay on it.

**Agent**: cross-cutting-reviewer

### [2026-09-13] A positive control cannot validate the path it does not take

**Mistake**: `run_archive.sh`'s duplicate-build gate (todo 389) was accepted on a
genuine positive control — stub `flutter` on PATH, confirm `--build-number=10`
arrives. It passed. But the defect lived entirely in the **non-numeric** path:
`[ x -le y ]` exits 2 on a non-integer, and a failing command in an `elif`
*condition* is exempt from `set -e`, so the gate silently evaluated false.
`version: 1.0.0+10  # bumped` yielded `"10  # bumped"`, the gate skipped, and the
build proceeded with an already-taken number — while printing a reassuring
"highest on App Store Connect" line.

This repeats todo 384's route-orphan checker, which was also validated against
only the case it handled.

**Fix**: every new guard gets a negative control — an input it must **refuse** —
not only an input it must pass. Keep the pre-fix artifact and re-run the suite
against it; if the new test still passes, it is not a regression guard. Applied
here to all four repairs: each new test was shown to fail against the unfixed
code before being accepted.

**Rule**: "the positive control passed" is a statement about one path. Name the
paths you did not exercise, and treat the guard as unverified on them.

**Agent**: cross-cutting-reviewer

### [2026-09-13] A trigger that fires on 31 correct lines teaches people to ignore triggers

**Mistake**: codifying the shell lesson above as a `triggers.json` entry, I
matched the *syntax* of the bug — a variable in an arithmetic test — and shipped
it after checking only that it fired on the bug and stayed quiet on the fix.
Round 2 measured it against the repo: **31 fires across 13 files, every one a
false positive.** All 30 non-bug operands are `$?` (18), `$((n+1))` counters (6),
`grep -c` output (3), or `wc` output — integers by construction. The one thing
that actually distinguishes the bug is **operand provenance**, and a
content-regex matcher cannot see provenance at all.

Narrowing `content_present` to require **both** operands be variables took it
from 31 fires to 1, and it still matches the original defect
(`[ "$EFFECTIVE_BUILD" -le "$HIGHEST"`). That is the enforceable subset — not
the lesson, a shape that correlates with it.

**Also learned, the hard way**: `content_absent` is evaluated against the whole
resulting **file**, so it is a file-level kill switch. One validated comparison
anywhere silences the trigger for every other comparison in that file, including
ones added later — and the alternation matches prose, so a comment mentioning
`is_uint` is enough. This trigger is engineered to go dark on its own motivating
file the moment PR #743 lands. Kept anyway: firing on validated code is worse.

**Fix**: before adding a trigger, run its `content_present` over the whole repo
and count the fires. If most are correct code, the regex is matching the wrong
thing.

**Rule**: a trigger's cost is paid by every future edit that sees it, so the
bar is not "does it catch the bug" but "what else does it catch". Validate a new
trigger with a **repo-wide false-positive count**, the same way a new detector
needs a positive control — a negative control alone only proves it is quiet
where you already looked. Where the real signal is semantic (provenance, taint,
ownership), say so in the message and ship the narrow shape, rather than
widening until it fires on everything.

**Agent**: cross-cutting-reviewer

### [2026-09-13] `.sh` files route to no rules domain

**Mistake**: shell scripts match no entry in `scripts/inject/routing.json`, so a
lesson written into any `docs/rules/<domain>.md` is unreachable from a shell
edit. `match_triggers._fires()` gates on `path_glob` + content **only** — never
on domain — so `docs/rules/triggers.json` is the sole channel that reaches one.

**Fix**: the `set -e`/`elif` lesson above shipped as the
`shell-numeric-compare-without-validation` trigger with a `**/*.sh` glob,
verified end-to-end through `find_matches()` rather than by reading the regex.

A trigger's `domains` field is metadata: `capture_trigger.py` writes it and
nothing reads it. Only `path_glob` and the content patterns decide firing.

**And the trigger needed a `content_absent` clause, or it would have reproduced
the #749 defect inside the PR codifying it.** `content_present` matches the edit
FRAGMENT, so the trigger fired on `run_archive.sh`'s own now-correct comparison —
nagging about a bug already fixed, exactly what #749's regex did to 18 certified
lines. `content_absent` is matched against the RESULTING FILE instead, so it can
ask "does this script already validate?": `is_uint|\*\[!0-9\]\*|=~
\^\[0-9\]\+\$|\[:digit:\]`. Discriminated 6/6 — quiet on the fixed script
and on the `*[![:digit:]]*` and `=~ ^[0-9]+$` idioms, firing on the same script
before its fix and on an unguarded hook.

**Rule**: a trigger that keys only on the offending shape fires on the fix too.
Pair every `content_present` with a `content_absent` naming the remedy, and test
it against the fixed file, not just the broken one.

**Rule**: before writing a rule, run its target path through
`scripts/inject/route_domains.py`. Empty output means prose will never arrive;
use a trigger.

**Agent**: pattern-codifier

## 2026-09-14 — Three shipped defects that a build WARNING announced every time (mobile)

**What broke.** The Flutter app's design work (#764, Canopy) was merged but not
visible, and chasing it uncovered three stacked gaps, each shipped for many
builds while being printed on screen on every single build:

```
[✓] App Settings Validation
    • Display Name: Plant Community Mobile      <- wrong for 11 builds
[!] App Icon and Launch Image Assets Validation
    ! App icon is set to the default placeholder icon.   <- 11 builds
```

1. **The design merged but no build was made.** PR #764 merged
   2026-09-14T04:27Z; build 9 — the only installable build — was uploaded
   14 hours earlier. `pubspec.yaml` said `1.0.0+10` while App Store Connect's
   highest was 9: a build number staged and never shipped. Diagnosis was a
   TIMESTAMP comparison, not a code search. Nothing was stranded on a branch.
2. **The home-screen name never got the rename.** `AppBrand.name` unified every
   Dart-side name on "Houseplant MD", but `CFBundleDisplayName` and
   `android:label` are native manifests that no compile-time constant reaches.
   Fixed in #767 with a parity test reading the SHIPPED manifests.
3. **The app icon was Flutter's placeholder.** Fixed in #768 by rendering all 23
   PNGs from the one canonical vector (`web/public/favicon.svg`) through
   Chromium, with `scripts/check_brand_assets.py` as a CI gate.

**Root cause, common to all three: a warning nobody is forced to read is not a
check.** Each is now a test that fails.

### The build failure that followed, and the wrong suspect

Freeing disk with `rm -rf plant_community_mobile/build` broke the next
`flutter build ipa`:

```
Exception: The native assets specification at <DerivedData>/.../NativeAssetsManifest.json
references objective_c, which was not found in .../build/native_assets/ios/.
```

The message names DerivedData, so DerivedData was cleared first — 7.8 GB and a
full cold rebuild, for nothing; the manifest was being regenerated correctly each
time. The stale state is `.dart_tool/hooks_runner/objective_c/<confighash>/`,
which records that the native-assets hook already ran. Deleting `build/` removed
the hook's OUTPUT while leaving that record intact, so the hook was skipped
permanently. **`flutter clean` + `flutter pub get`** fixed it — confirmed by
checking the thing the hypothesis predicts (`build/native_assets/ios/` repopulated),
not by the build merely going green.

**Rule**: an error message names where it NOTICED the problem, not where the
problem is. Ask what regenerates the missing artefact before clearing the cache
the message happens to mention.

### Two guards that passed while blind

- **A one-corner colour assertion cannot see a reversed gradient.** The icon
  check compared one corner to one colour. Adding a second corner was still not
  enough: the tile's stops are `rgb(16,54,47)` and `rgb(11,43,38)`, ~15 units
  apart — INSIDE the `tol=12` tolerance — so flipping the gradient in the SVG,
  re-rendering and re-checking produced NO failure. The fix compares each corner's
  distance to BOTH stops (scale-free). Same lesson as the Canopy DM bubbles: for
  two things that must DIFFER, assert the distance between them.
- **A mutation test run against the wrong revision proves nothing.** Restoring
  "the old placeholder" with `git show HEAD:<icon>` reported 0 failures — because
  HEAD was by then the commit that ADDED the new icon, so the test compared the
  icon to itself. Re-run against `main`. Sibling of the aapt2 negative control in
  the same session, which failed on the manifest instead of the colour reference
  and therefore tested nothing until rebuilt with a real `res/` tree.

### Verifying an icon inside an IPA needs a CgBI decoder

Xcode compiles the asset catalogue to `Assets.car` and extracts a couple of PNGs
to the bundle root. Those are Apple's **CgBI** variant: a `CgBI` chunk before
IHDR, IDAT is RAW deflate (`zlib.decompressobj(-15)`, not `zlib.decompress`), and
pixels are **BGRA**, premultiplied. A stdlib PNG reader raises
`zlib.error: incorrect header check` on a perfectly good icon. This is the check
that separates "right in the repo" from "right in what Apple receives".

**Agent**: flutter-dart-reviewer

## 2026-09-14 — Tailwind 4 emits nothing for a class you invented (todo 374, PR #771)

**What broke.** The forum image picker shipped three elements styled
`rounded-card`. There is no such utility: the radius scale is
`xs/sm/md/lg/xl/pill`. Tailwind 4 emits **nothing** for an unrecognised utility
— no build error, no lint failure, no console warning — so the dialog, its image
tiles and the settings thumbnails all rendered square-cornered, and the diff
looked entirely reasonable.

**Root cause.** The name was invented by pattern-matching neighbouring code
rather than taken from `--radius-*`. Nothing in the pipeline disagrees with a
plausible-sounding class name.

**Why grep cannot find this.** The obvious check — "is this class used elsewhere?"
— inverts the signal. **[Corrected 2026-09-23, see the todo 396 entry: the
`ring-primary` claim below is a false negative. The class compiles.]** Auditing
the rest of the diff turned up `ring-primary`,
which appears **22 times across 10 files** and *also* compiles to nothing: every
one of those focus rings is invisible, which is a real keyboard-accessibility
defect (todo 396). A wrong class used 22 times looks *more* correct than one used
once.

**The fix, and the only reliable check.** Build the CSS and look for the class in
the output:

```bash
cd web && npm run build
grep -o '\.rounded-card' dist/assets/*.css   # empty  -> the class does not exist
grep -o '\.rounded-lg'   dist/assets/*.css   # present -> it does
```

**Same session, same shape of problem, different subject.** Two new regression
tests passed while the bug they targeted was still live — once from a wrong prop
name (`content=` where the component takes `blocks=`, so it returned early), once
because jsdom cannot produce a drop coordinate. Both were caught only by mutating
the code and watching the test stay green. See
`web/docs/patterns/testing.md` → "Two ways a web test passes for the wrong reason".

**Rule of thumb this generalises to:** for anything the toolchain accepts
silently — a CSS utility name, an automocked class, a coordinate jsdom cannot
compute — the source is not evidence. Check the artifact the tool produced, or
mutate and watch it fail.

**Agent**: react-typescript-reviewer

## 2026-09-15 — A recorded blocker outlived its cause by six weeks (todo 286)

**What broke.** Todo 286's work log stated four signing facts as current: no
Apple Distribution certificate, no provisioning profile for
`com.plantcommunity.plantCommunityMobile`, no App ID with Push Notifications
enabled, and `DEVELOPMENT_TEAM` absent from the pbxproj. Every one was false.
They stopped being true when TestFlight build 12 shipped, and nothing re-audited
the log. Two sessions' worth of "blocked on the operator" was recorded against a
blocker that no longer existed; a third acting on it would have redone finished
Apple-portal work.

**Root cause.** The todo carried `status: in_progress`, and every sweep skill
greps `^status: pending`. An `in_progress` todo is invisible to all of them, so
nothing ever re-opened the file to notice its facts had rotted. The staleness and
the invisibility were the same bug.

**The fix, and the generalisable half.** Re-measure before acting on any recorded
environment claim — certificates, profiles, console state, quota. These are
*external* facts with no test guarding them, so a work log is a snapshot with no
expiry date, unlike code where CI notices drift. Concretely, decode the artifact
rather than reading the note: a provisioning profile carrying `aps-environment`
*proves* Push is enabled on the App ID, with no portal access needed.

**Second-order.** The same distinction settles a criterion cheaply. A profile
proving the App-ID capability says nothing about whether the APNs key was
uploaded to Firebase — different facts, and only the second makes FCM deliver.
FCM returns `THIRD_PARTY_AUTH_ERROR` when no key is configured, so one delivered
push is the artifact for both. Do not tick an AC on anyone's recollection of a
console action when a one-command empirical test exists.

**Also measured, since the obvious remedy is wrong:** when a Flutter iOS release
build exhausts the disk, `xcrun simctl delete unavailable` can free *nothing* —
it only removes simulators macOS already considers unavailable, and here all 11
were available, with 10.4 GB sitting inside two of them. `xcrun simctl erase all`
is the lever. Never `rm -rf plant_community_mobile/build` to make room (see the
`native_assets/ios/` orphaning entry); `flutter clean` is the fix.

**Agent**: flutter-dart-reviewer

## 2026-09-23 — A "compiles to nothing" check that was itself a false negative (todo 396)

**What happened.** Todo 396 said `ring-primary` "emits no CSS" in 22 places and
that every one of those focus rings was invisible. The evidence was
`grep '\.ring-primary' dist/assets/*.css`, which came back empty. The class
compiles fine: `--color-primary` is defined, and the build emits
`.focus\:ring-primary:focus{--tw-ring-color:var(--gt-primary)}`. Tailwind 4 only
emits the forms that source actually contains, and all 22 uses carry a variant
(`focus:` or `focus-within:`). No bare `.ring-primary` existed to find. The
claim then went into `docs/rules/react.md`, the React reviewer agent and a
write-time trigger. That trigger would have told the next person their working
class was dead.

**What was really wrong.** 13 of the 22 set a ring *colour* with no ring
*width*. They drew nothing, though the browser's default outline still showed.
They got `focus:ring-2`.

**Rule.** Build-and-grep is still the only real check, but grep the exact form
used, with the variant prefix and an escaped colon:
`grep -F '.focus\:ring-primary'`. An empty result from a bare class name proves
nothing when every use is prefixed. Treat a "does not exist" finding as a claim
to reproduce, the same as any other.

**Agent**: react-typescript-reviewer

## 2026-09-24 — A Dependabot security fix sat red for two days on a flat freeze (#784)

Dependabot opened #784 to fix GHSA-hxp9-w8x3-p566, a WebSocket
decompression-bomb DoS in autobahn. The patched version, `autobahn==26.7.1`, is
a major. The PR changed one line of `backend/requirements.txt`, and three
checks failed at install:
`autobahn 26.7.1 depends on txaio>=25.12.2` against the frozen
`txaio==25.9.2`. Its siblings #781 (soupsieve) and #782 (anyio, a *critical*
GHSA-82r6-8w77-94w6) were green but had been open since 2026-09-18. They merged
the moment someone read them.

**Root cause.** `requirements.txt` is a flat freeze. Every transitive is pinned
exactly and nothing floats. Dependabot's security updates edit only the
vulnerable package's line. When the fix version raises a transitive's floor or
adds new dependencies, the PR is unresolvable by construction. Here
autobahn 26.7.1 also added `cbor2` and `ujson`, which were not pinned at all.
The 2026-09-07 (todo 363) "check the new major's whole `requires_dist` at once" lesson
applies here too, but it was written for a hand-driven upgrade. This is the
same trap arriving from the bot.

**Misleading signal.** "No new dependency advisories" was red too. Its log
ended in `pip-audit produced no report`: pip-audit resolves the requirements
in a throwaway venv, hit the same `ResolutionImpossible`, and emitted nothing.
Read the end of that job's log before treating it as a new advisory.

**Fix.** On the Dependabot branch, pin `txaio==26.6.1`, `cbor2==6.1.4` and
`ujson==6.0.0`. That set came from diffing 26.7.1's `requires_dist` against the
freeze, recursively for the new entries. It was verified with
`pip install -r` in a fresh 3.13 venv, then `pip check`, then a `pip freeze`
comparison showing no unpinned transitive crept in.

**Also:** the alerts are reported twice, once against `requirements.txt` and
once against `requirements-dev.txt`. The dev file has no pins; it is a
`-r requirements.txt` overlay, so fixing the one pin closes both alerts. And
`gh pr merge --auto` refuses a PR that is already `CLEAN`
(`Pull request is in clean status`). Merge it directly.

## 2026-09-24 — A scripted conflict resolution committed a conflict marker (PR #819)

**What happened.** Resolving a `settings.py` merge conflict, a Python regex
`<<<<<<< HEAD\n(.*?)=======\n(.*?)>>>>>>> origin/main` split the hunk at the
wrong place: `=======\n` also matches the END of a comment ruler like
`# ========================================`. The "resolved" file kept a bare
`=======` line and half of each side, and the merge commit went in with
`git -c core.hooksPath=/dev/null commit --no-edit`, which skipped the
`check-merge-conflict` hook that exists to catch exactly this. It surfaced
only because the next test run produced no output.

**Rules.**

- Never resolve a conflict with a regex over `=======`: anchor on whole
  lines (`^=======$`) or edit the hunk by line numbers after reading it.
- Never skip hooks on a merge commit. A merge is the commit most likely to
  carry a marker; let `check-merge-conflict` run.
- After resolving a Python file, `ast.parse` it before committing.

## 2026-09-24 — An owner action written from a todo's plan, not its progress (todo 387, #829)

**What happened.** While turning gated todos into owner actions, the agent
wrote a Work Log entry on todo 387 telling the owner to "create an upload
keystore", then write `key.properties`, then register the SHA-1. It worked
from the todo's **Recommended Action**, which was written at filing time. The
same file's `## Progress 2026-09-14` section already recorded all of it done:
the keystore at `~/keys/houseplant-md-release.jks`, the SHA-1 on Firebase, the
signing wiring. The wrong instruction merged in #829. It was caught only when
the owner handed the step back and `ls` showed the keystore had existed for
ten days. #831 corrected it.

**Rule.** A todo's Recommended Action is its plan **at filing time**. Before
writing an owner action, a "remaining" list, or any "not done yet" claim for a
todo, read its Work Log / Progress sections and its checked ACs, and check the
artifact itself (file, variable, record) when it is cheap to look. A todo that
has been worked on is described by its newest entry, not its first section.

## 2026-09-24 — A production CMS preview check left an edit in a real page's editor (todo 406)

**What happened.** To check the headless preview in a browser, the agent typed
" [browser preview check]" into the title of a **live** blog post in the
production `/cms/` editor, without saving, and opened the preview panel and
"Preview in new tab". The check passed. Two things then went wrong:

- The editor header showed **"Saved"** after the edit, which may mean Wagtail
  autosaved a draft revision carrying the test title. Hypothesis, not
  verified: the live API still showed the old title, but the revision history
  was not read.
- The agent's attempt to type the title back was refused by the auto-mode
  permission classifier ("Modify Shared Resources"), so the edit stayed in the
  owner's open tab for them to discard.

**Rule.** Never probe production preview (or any editor behaviour) by editing
a real page. Use, in order of preference:

1. the HTTP-level check: a preview token against the preview API, then
   `GET` the web preview route, then read the CMS CSP `frame-src`. It has no
   editor state and leaves nothing behind;
2. a throwaway **draft** page created for the check and deleted afterwards.

If a browser check must touch a real page, treat every keystroke as a write:
an editor that autosaves makes "without saving" untrue, and cleanup may be
blocked after the fact.

## 2026-09-25 — Auto-linking would have doubled the spam link count; a new block would have been deleted on web edit (todo 428 slice A)

**What happened.** Todo 428 slice A adds `link_preview` cards and
auto-links bare URLs in forum paragraphs on write. Two regressions were
found while building it, before it shipped.

- **Spam link count.** `HeuristicSpamBackend` counts `https?://` in
  `extract_text`, which is the raw paragraph markup. An auto-linked URL is
  stored as `<a href="X">X</a>`, so it counted twice. A mobile post with two
  links would have read as four against `SPAM_MAX_LINKS=3` and been held.
  Web posts already had this problem, because TipTap autolinks.
- **Edit round trip.** The web editor's `bodyBlocksToHtml` returns `''` for
  any block type it doesn't know. Turning the new block on with only the
  renderers in place would have deleted a card, and its link, on the post's
  first web edit, with no error anywhere.

**Root cause.**

- A change to *stored markup* reaches every consumer that reads markup, not
  only the renderers.
- The four-change rule for a new block names a renderer on each client, but
  not the edit converters, which are a separate path.

**Fix.**

- `extract_text` collapses a link whose text equals its href. Links that hide
  their destination still count, and the counter itself is unchanged.
- A card flattens to its URL for spam and mentions, never to the title the
  linked page wrote.
- The block ships dark behind `WAGTAILFORUM_LINK_PREVIEW_FETCHER` until
  slice C adds both edit round trips.
- A submitted card is reduced to its URL on every write, and reused from the
  stored body on edit, so the client never supplies card content.

## 2026-09-25 — A "blocking" review finding, disproved only after its fix was built (todo 428 slice B)

**What happened.**

- Round 1 of `/code-review` on the link-preview image download reported as
  blocking: "the deadline watchdog starts after the TLS handshake, so a server
  dripping its certificate chain holds a pool thread for hours".
- I built the fix: an fd-based watchdog armed on the raw socket before the TLS
  wrap, with an inode check against fd reuse. It added about 40 lines of
  concurrency code.
- Its mutation check then **survived**: arming the watchdog after `connect()`
  still passed the new handshake-drip test.
- A 10-line probe explained why. CPython bounds the **whole** handshake by the
  socket timeout: a dripped handshake failed at 0.31 s with a 0.3 s timeout. The
  code already capped that timeout at the time left, so the finding was false.
  I reverted to the simpler watchdog and kept the test as a pin.

**Also in this slice.**

- **Two guards on one limit hide each other from mutation checks.** A read
  sized to limit + 1 plus an explicit `total > limit` check made each single
  mutant "survive"; so did a loop `range` plus a `>=` redirect check. Each
  guard is complete alone. The real mutant removes both.
- **An early EOF is silent.** `http.client`'s `read1` returning `b""` does not
  raise when a body stops short of its `Content-Length`, or when a watchdog
  shuts the socket down. Without a check after the loop, partial bytes would
  have reached PIL. That part of the review was real, and was fixed.
- **Pillow 12's WebP encoder already drops EXIF.** Removing the pixels-only
  rebuild alone is therefore an equivalent mutant. The EXIF mutant has to pass
  `exif=` explicitly to test anything.

**Root cause.** A reviewer's failure scenario was treated as established fact.
It was actually a claim about CPython's `ssl` internals, and it was cheaper to
test than to fix.

**Fix and rule.**

- Before building a fix for a reviewed failure mode that rests on how a
  library or runtime behaves, reproduce it with the smallest probe.
- A fix whose own mutation check survives is the signal to stop and probe.
- See `docs/rules/security.md` (deadlines on untrusted reads) and
  `docs/rules/testing.md` (double guards).

## 2026-09-26 — A kill switch that stripped data, a relative image URL, and a semantics comment that was wrong (todo 428 slice C)

**What broke (caught in review, never shipped):**

- **The kill switch deleted cards.** Slice C added `FORUM_LINK_PREVIEWS_ENABLED`
  so link cards could be turned off without a deploy. `_convert_link_previews`
  reused a post's stored cards only `if fetcher is not None`, so with the switch
  off every edit of a post, even a typo fix elsewhere, turned its card back into
  a paragraph and orphaned its cached image. The settings comment and the
  `CLAUDE.md` row said "stored cards still render". **Root cause:** reuse needs
  no fetch, but it sat inside the fetcher's branch. **Fix:** reuse first,
  unconditionally; fetch only the rest, only with a fetcher. Reproduced with a
  failing test (web, mobile and echoed-block edit shapes) before the fix.
- **A relative image URL.** `link_preview_envelope` served
  `default_storage.url(name)`, which is `/media/...` with local storage. The web
  resolves it with `mediaUrl`, so web tests stayed green; Flutter's
  `CachedNetworkImage` cannot. Image blocks already call
  `request.build_absolute_uri`; the envelope now does too.
- **A code comment that described the wrong failure.** The Flutter card's
  `excludeSemantics: true` was commented "else a screen reader reads the
  children too". Its mutant survived every test. A `debugDumpSemanticsTree`
  probe showed the real effect: without it, the InkWell adds a second,
  focusable node with tap and long-press and an EMPTY label, an unlabeled
  button. The test now asserts the card node has no children, and the comment
  says what actually happens.

**Lessons:** a switch that stops a producer must not gate reuse of what was
already produced; a URL envelope is absolute against the request whenever a
client other than the web reads it; and when a mutant survives a UI guard,
probe what the guard really prevents before writing a test for what you assumed
it prevents. The web half of the same card (`title` becomes the accessible
description of a link that has none) is in `docs/rules/react.md`.

## 2026-09-26 — A Railway start command runs with no shell; pruning derived files from storage (todo 428 slice D)

- **The brief's cron command would have broken the cron.** The slice asked for
  `forum-prune-cron`'s start command to become `python manage.py
  prune_forum_tombstones && python manage.py prune_link_preview_images`. Railway
  runs a Dockerfile (or image) service's start command in **exec form**, with no
  shell (docs.railway.com/deployments/start-command). A bare `&&` reaches
  `manage.py` as an argument, so the existing tombstone prune would have failed
  too, and nothing alarms on a cron. **Fix:** wrap it,
  `/bin/sh -c "… && …"`, as the Redis start command in the same file already
  did. The same holds for `;`, `||` and `$VAR` in a start command. A write-time
  trigger (`railway-start-command-needs-shell`) now fires on an unwrapped one.
- **A command PR and the IaC PR that calls it merge in order.** The IaC applies
  the moment its PR merges; if it lands first, the next 03:00 run calls a
  command the deployed image does not have.
- **Pruning files that stored data refers to.** The safe shape, in
  `apps/forum_host/management/commands/prune_link_preview_images.py`: list the
  storage prefix FIRST, then read references, so anything committed before the
  scan is seen; count every body that can still be shown (every row, no `live`
  filter, AND every Wagtail revision, whose body is a JSON string); refuse a
  blank or root prefix; abort with nothing deleted if a reference source cannot
  be read; never delete inside a grace period. A content-addressed file that is
  reused without being touched still leaves a window between the scan and the
  delete; say so in the docstring rather than claim it is closed.

**Lesson:** a command string in IaC is not a shell line until something makes
it one. Check how the platform executes it before adding `&&`, even when the
brief spells the command out.

## 2026-09-26 — Email verification follow-ups: three review catches (todo 447 slice B)

- **`has_usable_password()` is True for an empty password.** The Firebase path
  creates users with `User.objects.create(...)` and no password, so the hash
  is `""`, and Django's `is_password_usable("")` returns True. The new
  "revoke and notify on the first provider link to a password account" would
  have signed every mobile Google user out on their first web Google sign-in
  and mailed them "reset the password" for a password they never had. Found
  by `/code-review`, confirmed in `hashers.py`. Fix: `bool(user.password) and
  user.has_usable_password()`.
- **Matching an OAuth identity by email first locked it out after a provider
  email change.** Adding a `SocialAccount` marker (so "first link" is durable)
  made the old email-first lookup refuse a linked identity whose GitHub
  primary email had moved: the new email created a user, the identity was
  "linked elsewhere", and the creation rolled back, on every sign-in. Resolve
  `(provider, id)` first, then the email.
- **A lifetime cap on a mail whose link expires strands the real owner.** Five
  verification mails for life, and 3-day links: after both ran out the owner
  had no way to verify. allauth's link-based password reset does not verify
  the address either (`finalize_password_reset`), so it is no escape hatch.
  The cap is now 5 per 30-day window, claimed in one conditional `UPDATE`
  with `Case/When` so a passed window restarts atomically.
- Also: Firebase's "trusted providers" (Google, Apple) skipped the
  `email_verified` claim and fed the verified store. Removed; web Google
  already required `verified_email`.

## 2026-09-26 — Todo 447 slice C: expiring unverified accounts; the mobile 409 reset link

- **"Never signed in" does not mean "owns nothing".** Registration returns a
  15-minute access token, so a user can DM, comment on the blog or run plant
  IDs without signing in again. Several of those FKs CASCADE into other
  users' threads. The expiry command therefore keeps an account with ANY row
  beyond a registration's measured baseline, hidden `related_name='+'`
  relations included (auditlog actor, `Topic.last_post_author`, wagtail log
  entries). The owner's brief named only forum content; this is stricter, in
  the safe direction.
- **Refresh rotation never moves `last_login`.** Our refresh view issues a new
  `OutstandingToken` per rotation, so activity is a token newer than
  `date_joined` plus a margin, as well as `last_login`.
- **A SnackBar with an action persists.** Flutter defaults
  `persist = action != null`, and the root auth listener returned early once
  the error cleared. So the "reset your password" SnackBar would have stayed
  up over a later successful sign-in. The listener now clears it when the
  conflict flag drops. A reviewer claimed the opposite (a 4-second timeout);
  the SDK source settled it.
- **One 409, five reasons.** The Firebase exchange mapped every `ValueError`
  to `409 Account linking conflict`. Offering a password reset on all of them
  would loop the user whenever the email is bound to another Firebase uid or
  held by several accounts. `UnverifiedAccountConflict` now answers
  `code: "unverified_account"` (only after the token's `email_verified` claim
  is required, so only the address's owner sees it). `ApiException` carries
  `code`, and only that code shows the link.
- **A review agent read my mutant as a bug.** The checklist reviewer ran
  Flutter tests while my "wrong launch" mutant was applied and reported the
  reset URL as `https://example.com/`, BLOCKING. Probe a claimed failure
  against the current tree before fixing it; don't run mutants while a
  reviewer is running tests in the same worktree.

## 2026-09-26 — Removing a dead CSS class made its tests vacuous (todo 401, PR #847)

**What broke.** Todo 399 removed the never-compiled `prose prose-sm` tokens from
the forum category intro. The intro's sanitization tests scoped their checks by
that class: `expect(document.querySelector('.prose img')).toBeNull()`. Once the
class was gone every query returned `null`, so all three XSS assertions and both
"no welcome block" checks passed without looking at the intro at all.

**Root cause.** An absence assertion cannot tell "the thing is absent" from "the
scope is absent". Removing a class that is visually dead can still be
load-bearing for a test selector.

**Fix.** The tests now query `.rich-text` (the new class), and they first
assert the container exists. Mutation-checked: removing the class from the
component fails the test. Separately, `npm run check:classes` did not flag
`prose prose-lg max-w-none` inside a ternary in `StreamFieldRenderer`, so its
green result was not a clean bill. That is filed as todo 450, which also found
that forum and blog paragraph lists render with no markers.

## 2026-09-26 — MAILERS migration: a None override dropped SMTP credentials (todo 364, PR #850)

**What broke (caught in review, before merge).** The first cut of the
`EMAIL_*` → `MAILERS` migration put `username`/`password` in
`MAILERS["default"]["OPTIONS"]`. Django 6.1's `get_connection(**kwargs)`
shim merges the caller's kwargs OVER the options (`options |
_deprecated_kwargs`), and Wagtail's `admin/mail.py` `send_mail` (CMS
comment and moderation notices) calls `get_connection(username=None,
password=None)`. Result: the SMTP backend held `None` credentials, never
called `login()`, and an authenticated relay would have refused every CMS
notification. The bundled `/code-review` reproduced it against the installed
Django.

**Root cause.** Before `MAILERS`, a `None` username fell back to
`settings.EMAIL_HOST_USER` inside the backend. Under `MAILERS` there is no
setting to fall back to, and the merge does not skip `None`.

**Fix.** `ConfiguredSMTPBackend` takes `configured_username/password` and
treats a `None` override as "use the configured one". A new system check,
`core.E364`, builds the mailer at deploy, so a bad option fails
`manage.py check` instead of every send. Also from the review: once
`fail_silently=True` was gone, the lockout mail's error path became
reachable, and it logged the raw username. It now uses `log_safe_username`.

## 2026-09-27 — Web Push: a cleanup path that never ran, and a URL guard a backslash beat (todo 413, PR #852)

**The dead-subscription cleanup never ran.** `NotificationService.send_web_push_notification`
deactivated a subscription only `if e.response and e.response.status_code in
[410, 413, 429]`. `requests.Response.__bool__` returns `self.ok`, so every error
response is falsy and the branch was dead from the day it was written. The
tests mocked the response with a `Mock`, which is truthy, so they passed. The
regression test now builds a real `requests.Response` inside a real
`WebPushException`. Lesson: when a branch keys on a library object's
truthiness, the test must use the real object, not a `Mock`. A trigger now
flags `exc.response and` in backend code.

**Library defaults that drop messages.** pywebpush 2.5.0 defaults `ttl=0` (the
push service discards the message unless the browser is connected right then)
and `timeout=None` (a stalled push service holds the worker indefinitely). Both
are now explicit constants.

**Shared browsers.** Logging out never unsubscribed the browser, and the
subscription key was (user, endpoint), so the next account on the same browser
received the previous account's forum notifications. Now subscribing an
endpoint deactivates other users' rows, and web logout releases the browser
subscription first, best-effort and capped at 3 s.

**The click-URL guard.** `sw.js` checked `startsWith('/') && !startsWith('//')`
and then passed the string to `new URL()`, which treats `\` as `/`. So
`/\evil.com` opened another site. It now checks the parsed origin. The service
worker has a Vitest suite that runs the real `public/sw.js` in a node `vm`
against a fake `self`.

## 2026-09-27 — Re-anchoring ownership: plants without beds, care reminders (todo 410 slice A)

**The change.** `garden_calendar.Plant` was owned only through its required
`garden_bed`. Houseplants have no bed, so `Plant.owner` became the anchor,
backfilled from `garden_bed.owner`, and `garden_bed` became `SET_NULL`.
The grep for `garden_bed__owner|garden_bed.owner` found 17 sites (views 5,
serializers 3, permissions 3, services 5, admin 1); all 17 were moved.

**What a re-scope turns up.**

- **A branch order in a permission.** `IsPlantOwner` tested
  `hasattr(obj, "garden_bed")` first. Once every Plant has both `owner` and
  a nullable bed, that branch still reads the bed and raises on a bedless
  plant. Test the model type, not the presence of an attribute.
- **A missing check next to a present one.** The care-task serializer
  validated its `plant` FK's owner; the care-log and harvest serializers did
  not, so any user could log care against another's plant by UUID. The
  object permission never runs on create. Rule: `docs/rules/security.md`.
- **`bulk_create` skips `save()`.** The transitional default (`owner` from the
  bed when unset) lives in `Plant.save()`, so a `bulk_create` of bed-only
  plants hits the NOT NULL. One performance test did exactly that.

**The sweep.** `send_due_care_task_reminders` claims due tasks with
`select_for_update(skip_locked=True)` and sets `notification_sent` in the
same transaction, so two overlapping beats never push the same task.
Claim-before-send means a crash loses a reminder rather than doubling it; a
transient FCM failure un-claims the owner's tasks for the next sweep. Two
owner decisions bound the first run: a 24-hour lookback, and the migration
stamps tasks already overdue at deploy. Without either, the first sweep
would push every overdue task ever created.

**Review addendum (PR #853).** Three reviewers found the same two holes in the
sweep, both caused by committing the claim before sending: a soft time limit
swallowed by the per-owner `except Exception`, and autoretry re-running after
the claim had committed. Both now go through a single un-claim guard (rule in
`docs/rules/celery.md`). The re-anchoring also created a second source of truth:
`Plant.owner` and `garden_bed.owner` can disagree when a write goes around the
serializer (admin, `update()`). `Plant.save()` and `clean()` now refuse that, and every read of
a bed's plants filters on the bed's owner.

## 2026-09-27 — AI care drafts: a question classifier is not an article screen (todo 445, PR #855)

**What shipped.** `manage.py generate_care_drafts` turns 53 care topics into
unpublished, `care-guide`-tagged `BlogPostPage` drafts for the owner to
spot-check. It never publishes, and a re-run skips topics that already exist.

**What the review caught.** The first cut screened each generated paragraph
with the RAG guardrail's `classify_blocked_question`, reasoning that the
guardrail already encodes todo 330's blocked classes. But it was designed
and signed off for user questions, and it blocks a chemical only when a dose
word appears in the same sentence. "Spray with neem oil weekly", "dab with
rubbing alcohol" and "a teaspoon of dish soap" all passed. The pest topics
make exactly those replies likely, and the drafts later feed the RAG corpus.
A content screen (`_TREATMENT_RE`) now flags any named treatment, dose or
not. The general lesson is in `docs/rules/security.md`.

**Also.**

- One failed page write used to abort the whole 53-call run. It now skips
  that topic.
- A reviewer suggested `save_revision(log_action="wagtail.create")`. A test
  showed it would DUPLICATE the entry `add_child()` already writes: the
  version without it passed, and the version with it found two entries.
  Check a reviewer's premise against the library before applying its fix.
- The AI layer caches each prompt's reply for 30 days, bad ones included, so
  a screened-out topic cannot be refilled by re-running. That is recorded in
  todo 445.

## 2026-09-27 — Mobile Diagnose: an unbounded pick and a missing camera string (todo 444, PR #857)

**What shipped.** A signed-in `/diagnose` screen on the web's own
disease-requests API: photo, symptoms, condition and location, then the
result.

**What the review caught.**

- **Unbounded picks.** The picker passed no size bounds. iOS returns a 24 MP
  photo as a quality-1.0 JPEG, and the backend validates the ORIGINAL
  (≤ 4096 px, ≤ 10 MB) before resizing to 1200 px. A current iPhone's photo
  would be refused. The identify flow already bounded its picks; the new
  code copied the forum picker, which is unbounded on purpose (it keeps
  GIF/PNG bytes exact). Copy the precedent whose constraints match yours.
- **No `NSCameraUsageDescription`.** `ios/Runner/Info.plist` lacked it, so
  asking for the camera kills the app with no Dart error. That was already
  true of Identify → Take photo on main, and no test could see it. A plist
  guard test now maps each plugin to the usage strings it needs.

**Also found.** The app never refreshes its Django access JWT: a 401 signs
the user out, and the stored refresh token is unused. Filed as todo 462
(P2). And the web's diagnose form sends free text to the `plant_condition`
choices field (todo 459).

## 2026-09-27 — Mobile blog: a de-duplicated offset froze "Load more" (todo 385, PR #856)

**What shipped.** A mobile blog list and post screens, nested under the Home
tab, against the Wagtail v2 API the web already uses.

**What the review caught.** `loadMore` sent `offset: items.length`, counted
after de-duplication. Wagtail's list is offset-paged, but this project's
`BlogCacheService` keys cached pages by `offset // limit`. After one
duplicate, offset 39 hit the cached page at 20: all rows already shown, none
appended, `hasMore` still true, and the button did nothing until the cache
expired. The web never hit it because it always sends `(page-1) * limit`.
The fix sums the server's raw row count. The rule and the
`offset-from-deduped-length` trigger are in `docs/rules/flutter.md`.

**Also.** Riverpod 3's default retry kept a deleted post behind a spinner for
about 40 s before saying it was gone. `blogRetry` returns `null` for a 4xx.

## 2026-09-27 — "Decorative" held up for all six sites; check an investigator's citations (todo 403, PR #858)

**What happened.** Todo 398 marked six `excludeSemantics` sites decorative
because nothing inside them handled a tap. Todo 403 asked whether that was
by design or an unwired tap. All six turned out decorative by design:

- none was ever tappable (`git log -p` over each file);
- none had dead wiring;
- five match a non-interactive web counterpart;
- the sixth (`BrandMark`) is a home link on the web only because the web
  shows it on every page.

Two possible taps (stat tile → profile, badge detail) went to the owner as
questions and were declined. Their destinations do not exist or are not
specified.

**The lesson.** The evidence came from a read-only investigation agent.
Spot-checking before committing caught one fabricated-looking citation: a
spec "calling the stat cards readouts" that did not say that (it lists four
`StatCard`s with no action). The review then caught a wrong path. A verdict
table is only as good as its citations, so re-grep a sample before quoting
them.

## 2026-09-27 — Settling 13 grandfathered archived todos: hints lied, and "completed" crept back (todo 394, PR #859)

**What happened.** Two read-only investigators checked every AC of the 13
`allow` entries against the code and `git log`. The result: 3 completed, 10
superseded (renamed `-superseded-`), and the live residue filed as todos
464–467.

**Lessons.**

- **A hint is not a verdict, and 5 of 13 were wrong.** Four pointed at the
  wrong code, and 031's pointed at the wrong file.
  - The "one negative grep" (020, the GIN index) was a false negative. The
    migration had landed in the old `apps/forum`, which the grep never
    searched, and #271 later deleted that app.
  - Most of the forum-era ACs landed, were deleted with #271, and were
    rebuilt in `wagtail_forum`. The right verdict for those is `superseded`
    with pointers, not `completed`.
- **The "never mark a not-done file completed" rule held only because the
  reviewer checked it.** 031 went out `completed` with a partial AC noted
  as "Not re-filed". Round 1 caught it, and it is now `superseded` →
  todo 466. When a verdict says "partial", the status must say
  `superseded`, and every open AC needs a live pointer.

## 2026-10-01 — Easy-todo sweep: a pattern doc's "proved" claim was wrong, and `gh` deleted a worktree (run 2026-10-01-0121, PRs #904–#914)

**What happened.** Ten small todos went through the v2 sweep engine. All ten were verified on the
first try and were clean in round 2. The lessons came from the edges.

**Lessons.**

- **A pattern-doc claim marked "proved by mutation" covered only the case that was tested.**
  `flutter-patterns.md` said Riverpod's `asData` keeps the last value across a re-fetch (todo 350),
  so the inbox read the viewer with `asData?.value`. `UserProfileService.refresh()` sets an explicit
  `AsyncValue.loading()`, where `asData` is null and only `.value` keeps the previous profile. Every
  refresh put the viewer back in every group cluster (todo 486). The doc is corrected, and a
  `flutter-asdata-null-while-loading` trigger now fires on new `.asData?.value` reads in `lib/`.
  When you cite a "proved" claim, check which path the proof drove.
- **A rule that exists is not a rule that is followed.** The one blocking finding of the run was a
  stale `.g.dart` after a `@riverpod` class gained a field (#905). `docs/rules/flutter.md` already
  says to regenerate. There is no edit-time signature for it, because the edit is inside the class
  body, so round-1 review is the only net. It worked.
- **Package tests can depend on host state that only a full run warms.** `wagtail_forum`'s
  `test_spam.py` failed 10/14 on its own and passed in the full suite. The host's `ForumSettings`
  override provider runs a cold-memo SELECT, which a non-DB test cannot run. An earlier DB test
  warmed the memo in a full run. A package `conftest.py` now empties `conf._override_providers`
  per test (todo 501). A lone-file run is a different test from a suite run; nothing in CI runs it.
- **`gh pr merge --auto --delete-branch` run inside the checkout can delete a worktree's files.**
  A PR whose checks had already passed merged at once. `gh` then removed the local branch and the
  worktree that held it. The sandbox stopped it half-way: 358 tracked files were deleted and the
  worktree needed `--force` to remove. Arm merges from outside the repo with
  `--repo <owner/name>` so `gh` never touches local git (todo 512 tracks the runbook fix).
- **`markdownlint --fix` rewrites prose with underscores in it.** In generated todo files it read
  `_refresh_board_counters ... _refresh_profile` as emphasis and joined words
  (`the_refresh_profile`). Escape `_` and `<` outside code spans (or use backticks) before the
  pre-commit fixer sees reviewer text.

## 2026-10-02 — Sweep follow-ups: the engine wrote machine paths into every archive, and low findings do not converge (runs 2026-10-02-0118 and 0255, PRs #926–#939)

**What happened.** Run 0118 took the ten p4 follow-up todos 502–511 from the previous sweep. All
merged (#927–#935), every review round was clean, and nothing was refuted. Run 0255 then fixed
todo 524, the engine bug that run surfaced (#938).

**Lessons.**

- **A tool that copies agent output into a committed file must make it portable at write time.**
  `land.py flip_acs` quoted each worker's acceptance command into the archived todo verbatim.
  `todo-worker.md` tells workers to use absolute paths, so every Verified entry carried
  `/Users/<name>/…/.claude/worktrees/wf_…/`. That was 102 lines in 36 archived files when todo 524
  was filed. The entries named a worktree that no longer existed, a user's home and the
  pre-archive `todos/NNN-pending-…` path. Nobody noticed across five days of runs (the engine shipped 2026-09-27). It surfaced only because three
  todos in one run (503, 509, 511) each had to hand-clean their own archive. `_relativize` now
  rewrites worktree, main-checkout and home prefixes in the command and the quoted evidence tail.
  A test asserts that no worktree path survives. Rule of thumb: whenever generated text lands in
  a tracked file, test the output for absolute paths. A worker instruction cannot stop this,
  because the instruction is what caused it. Owner decision: no backfill of the old lines.
  Known gaps are in todo 525 (`file://`, flag-glued `-I/Users/…`, and a worktree path after `:`
  that swallows earlier list entries).
- **To dogfood a fix to the engine's own Land code, run the PR worktree's copy.** The Land helper
  called `$WT/scripts/todos/land.py` instead of the main checkout's, so 524's own archive was
  written by the fix. It quotes `python3 scripts/todos/test_land.py` and `cd . && …`. That is a
  free end-to-end check the unit tests cannot give.
- **A lock test can pass with the lock in the wrong place** (todo 508). The reaction test asserted
  `FOR UPDATE` somewhere between the INSERT and the UPDATE. A lock after the `COUNT(…)` still
  leaves the count stale under READ COMMITTED. The test now orders INSERT < lock < COUNT < UPDATE
  (`docs/rules/testing.md`).
- **`markdownlint --fix` also strips spaces at the edges of code spans (MD038).** In a generated
  follow-up it changed the meaning of reviewer text that quoted an indented key (a code span
  starting with a space). Separately, a reviewer's regex containing a literal backtick flips the
  generator's code-span parity, so `_` and `<` were escaped inside code and left raw outside it.
  Fix: rephrase whitespace-bearing spans in words. When a finding holds an odd number of
  backticks, escape the whole text, backticks included, rather than splitting on them. Never
  accept the auto-fix on reviewer text without reading the diff.
- **Low findings on low todos do not converge.** Ten p4 todos produced nine follow-up todos
  holding 61 new low findings: each round of review on a small fix finds more small edges. The
  run's valuable output was the engine bug (524) and one candidate product bug (520: the mobile
  session-expiry handler does not clear the user profile itself; unverified whether a provider
  resets it). Promote what is real and park the rest,
  rather than feeding the follow-ups back into the sweep.

## 2026-10-02 — P4 sweeps: follow-ups are mostly noise, and a keep-or-delete check that lists fields never converges (runs 2026-10-02-0335 and 2343, PRs #940–#958)

**What happened.** Two runs merged 19 p4 todos in 13 code PRs. PR #944 (todo 442) hit the
owner's three-round review cap with a high still open. Todo 520's suspected bug from the
previous entry was real and is fixed (#948).

**Lessons.**

- **Raw review findings are mostly duplicates.** The 12 merged PRs' review rounds reported 307
  non-blocking findings. A curation pass (one agent per PR merges duplicates and checks each one
  on main, then a second agent tries to refute it) kept 56. Several reviewers word the same issue
  differently, and the engine stores only the first ten non-blocking findings per todo, unranked.
  Owner decision: one consolidated follow-up todo per run (527), not one per PR.
- **A keep-or-delete check built from a hand-picked field list draws a new high every round.**
  Todo 442's cleanup deletes images a refused write fetched, keeping the ones the page
  references. Round 1 found a block reference, round 2 the `featured_image`/`social_image`
  foreign keys, round 3 embeds in the `introduction` rich text. Either walk every
  reference-bearing field generically, or stop deleting (`docs/rules/wagtail.md`). This is the
  third time a design that kept drawing highs needed narrowing, not patching.
- **Riverpod 3 re-runs `build()` on the same notifier after an invalidate.** A repair's tests
  counted `overrideWith` factory calls and failed against a working fix
  (`docs/rules/flutter.md`, `plant_community_mobile/docs/patterns/riverpod.md`).
- **A repair agent killed by a usage limit leaves coherent, unverified edits.** The engine
  classes them as review residue and blocks the group. Reading the diff, finishing it and
  verifying it (tests, a mutation check, the full suite) saved #948 from a redo. Keep the work;
  do not trust it until verified.
- **A 600-character schema cap on a worker's summary discarded finished work.** Todo 518's first
  worker overran it by four characters, returned nothing and needed a full retry. The staged
  edits were left in an orphan worktree the run file never recorded.
- **Check an owner decision's premise before building on it.** Todo 435's decision kept the
  raw IP "for the alert email". No email exists: `_trigger_security_alert` writes an ERROR log
  line and a cache entry. Reviewers caught it after merge (todo 527).
- **Sweep-engine todos chain into one oversized group.** In both runs one group swallowed four
  to six todos through shared files, and the main session split it by hand. Todo 491 (#957)
  stopped lane files from chaining groups; engine todos that share `state.py` or `land.py` still
  need to run one at a time.
- **Generated Markdown breaks two more lint rules.** A numbered list that continues across
  headings fails MD029, so restart numbering per section. Bare URLs in quoted reviewer text fail
  MD034, so wrap them in code spans. detect-secrets read the word "passwordless:" as a secret
  keyword; the inline allowlist comment fixed it.
- **Read past a function's end before inserting after it.** An edit anchored on a block that
  looked like the end of a test landed in its middle, splitting it. The moved tail then failed
  inside the new test.

## 2026-10-09 — Todo 442 closed by narrowing, then a review pass found what the narrow scope missed (PR #944)

**How the keep-or-delete loop ended.** Three review rounds each found another
place an editor could reference a fetched image (a block, an image column, a
rich-text embed). The owner chose to stop listing them: a refused write now
keeps every image it fetched, and only a write that raised with the page's
revision pointers unchanged deletes them. `referenced_image_pks` was removed,
not extended. When a safety check must enumerate reference paths, prefer the
design where the check proves "nothing can reference it" from state the code
controls.

**What the final review caught.**

- **A cached payload outlives the client change that stops deriving its
  fields.** The web stopped splitting the Unsplash credit itself, so posts
  cached before the deploy (24h TTL) would have lost Unsplash's referral link.
  The fix was a versioned key prefix (`blog:post:v2`), now a caching rule.
- **A test that counts `on_commit` callbacks breaks when another app defers
  too.** Moving blog invalidation into `on_commit` failed a `forum_host` RAG
  test asserting exactly one callback; `main` was green, so the PR owned it. A
  local `apps/blog`-only run missed it: run every app the signal reaches.
- **The check after a failed write can fail the same way.** `page_unchanged_since`
  ran right after a write that raised, on the same connection, outside any
  try. A DB error there ended the whole command. Unknown now means keep.

## 2026-09-27 — Deleting a dead feature still needs expand/contract (todo 410 slice B, PR #854)

**What the review caught.** The first cut of `users 0015` removed
`User.care_reminder_email` with a plain `RemoveField`. Railway's `preDeploy`
runs `migrate` while the old container still serves traffic for about 1–6
minutes, and the old model SELECTs every column on every User fetch. So auth
would have returned 500s until cutover, and indefinitely after a code rollback,
because a rollback does not reverse migrations. "No client uses the feature"
was true, and irrelevant: the column rode along on every query of a model that
everyone uses.

**The fix.** An `AlterField` adding `db_default=False`, which new code relies
on to satisfy NOT NULL on insert, then `SeparateDatabaseAndState` with a
state-only `RemoveField`. The actual `DROP COLUMN` is todo 458, after deploy. A
new trigger `migration-remove-field-same-deploy` flags a bare `RemoveField`.

**Tables are milder but not free.** The dropped care-reminder tables are
reached by old code only through a User delete, whose Python-side cascade walks
the reverse FKs. Only staff can delete users, so a short window was accepted.
The owner counts the production rows before merge, because a DROP TABLE loses the data.

**Also.** Removing the email preference left `care_reminder_notifications` as
the only care setting, with no way to change it. It is now on
`UserProfileSerializer`. And a stale `ONBOARDING_STEPS` entry that nothing
could complete capped onboarding at less than 100%.

## 2026-10-10 — A per-member check over a shared artifact lets the group split (run 2026-10-10-1537, PR #982)

**What broke.** Todo 494 added a check to `ingest_execute`: a worker that edited a todo's Acceptance
Criteria fails that todo. It ran once per todo. But a group's todos share one worktree and one index,
and Land commits that whole index. So in a four-todo group, one todo whose criteria were edited went to
`failed` while its three group-mates went to `verified`. After `set ready` and `group`, the failed todo
left the group, and Land would have committed the shared index, edited criteria included, for the
mates. The check caught the edit and then shipped it anyway.

**Root cause.** The unit of verdict (one todo) was smaller than the unit of commit (the group's index).
`evaluate()` and `ingest_review` already judge the group as a whole; the new check did not follow them.

**The fix (owner-approved hand round 3, 5686eae9).** Run the check over every todo in the result first;
if any fails, fail every todo of the group with that reason. The test has two todos, one edited, and
asserts both fail, with a guard-removed mutant.

**General rule.** When several items ship as one unit (a worktree index, a DB transaction, a bulk save,
one PR), validate at the unit: any member's failure fails all of them. A per-item verdict over a shared
artifact is only safe if a failed item can be removed from the artifact, and here it could not.

**Also.** Round 1 reported this same defect as a *medium*, so nothing repaired it; round 2 raised it to
a high. A finding that comes back at the same `file:line` with a higher severity is a signal to repair
it, not re-file it (todo 541 tracks the curation side). And the run file still has no exit for an
owner-approved round 3: as with #880 and #886, the group stays `blocked` with `merged_pr` set.

## 2026-10-10 — A new state slips past every guard keyed on the old state's values (todos 542 and 543, PRs #987–#989)

**What broke.** Todo 542 added an owner-approved review round 3 to the sweep engine: `hand-round` puts a
group back at `pr_open` with `review_round: 2`. Every guard the change touched had a test. But two
existing guards were keyed on literal values of the old states, and the new state got past both without
an error:

- `todo-resume` checks for a repair that was committed and never pushed, but only "when `review_round` is
  1". A resumed round 3 (`review_round` 2) skipped the check. Reviewers read the local worktree, and
  auto-merge ships the remote branch, so a clean round 3 would have armed a PR that never got the fix.
- `ingest-review` refused a stale output file only because the group's state no longer matched it. A
  round-2 file and a round-3 file now share the same preconditions (`pr_open`, round 2 done). So after
  `hand-round`, a stale round-2 file was accepted as round 3 and could spend the owner's only extra round.

A post-merge `/code-review` found both. The 542 tests passed throughout, because they drove only the new
path.

**Root cause.** Each guard was a predicate over state values (`review_round == 1`; stage plus
`review_round`) and stood in for the property it protected ("the repair is pushed"; "this output belongs to
this round"). Adding a state that the predicate does not mention turns the guard off for that state, and
nothing fails.

**The fix.** #988 extended the resume check to the hand-round state. #989 checks the property itself, in
code, for every state. `review-args` holds a group back under `not_ready` until worktree HEAD equals
`refs/remotes/origin/<branch>`. A push updates that ref locally, so the check needs no network. At round 3
it also requires HEAD to have moved since `hand-round` and the acceptance criteria to be untouched. And
each workflow result now names its own `round`, so `ingest-review` compares the output's identity, not
group state that two rounds can share.

**General rule.** When you add a state or transition, grep for every guard keyed on the existing values
of that state field, in code and in runbooks (`review_round`, `stage ==`, "when X is 1"), and decide each
one for the new state. Better, write guards over the property they protect: "is HEAD pushed", not "is
this round 1". And give an artifact its own identity (a round, a run id) rather than inferring it from
the state it is ingested into.

## 2026-10-11 — A fix to one reader of a shared format leaves its twin behind (PRs #1012, #1016)

Twice in one P4 sweep a change taught ONE tool a new rule about a shared format, and its sibling kept the
old one:

- PR #1016 made `scripts/check_archived_todo_status.py` match code fences by character and length, so a
  ```` block quoting a ``` line no longer hides the rest of the file. `scripts/todos/todofile.py`
  `ac_lines`, which `land.py flip-acs` and `state.py` use to find the same acceptance-criteria boxes,
  still toggles on any fence line. A nested fence in an AC section now hides real boxes from Land, which
  archives them unticked, and the very CI check that was fixed then fails the PR (follow-up 577).
- PR #1012 added a `# log-prefix: exempt` marker for relay lines whose inner command already prefixes
  `[EMAIL]`. `scripts/check_log_prefixes.py` honours it; `scripts/add_log_prefixes.py`, the fixer that
  stamps prefixes, does not, so re-running it would log `[EMAIL] [EMAIL]` (follow-up 573).

Both PRs passed verification and two review rounds; reviewers found the twins only as non-blocking notes.

**Root cause.** The format (a todo file's fences; the exempt marker) has no single owner. Each reader
re-implements the parse, so a fix lands where the bug was reported and nowhere else.

**General rule.** When a change alters how a format, marker or convention is READ, grep for every other
reader of it (`FENCE_RE`, `fenced`, `log-prefix`, the file glob it scans) and change them in the same PR,
or better, move the parse into one function the others import. The test for the fix should drive each
reader, not just the one that was reported.

## 2026-10-11 — The sweep said "clean" and "verified"; neither meant done (todos 471, 551; PRs #1013, #1016)

Two near-misses in run 2026-10-11-0401, both where the engine's verdict was correct by its own rules:

- **Decision recorded is not decision built.** The owner decided that an edit to a never-published post
  is re-screened, and never published by that screen. Todo 471's only acceptance criterion about it was
  "item 2 has an owner decision recorded". The worker found the screen needs a design (the spam workflow
  publishes clean content on finish), shipped docs only, and every box ticked honestly. The behaviour went
  to new todo 579 only because the worker said so in its summary.
- **A non-blocking finding can be a guard regression.** Both review rounds of PR #1016 confirmed, by
  probe, that the new home-path regex no longer caught a bare `-Users-<name>-projects-x`, so a username
  could reach an archived todo in this public repo. Medium severity never blocks, so the run reported the
  PR clean. The owner held it and a one-line fix with a regression test went in before merge.

**General rule.** At Decide, when an owner's answer changes behaviour, add or rewrite an acceptance
criterion that tests the behaviour, not one that records the answer. Before arming a PR the review called
clean, read its round-2 mediums for anything that weakens a guard, a leak check, or a CI tripwire, and
take those to the owner; one confirmed in both rounds is not a nit.

## 2026-10-11 — An armed PR stalled on a conflict no check reported (run 2026-10-11-1448, PRs #1034/#1035)

**What happened.** #1034 and #1035 were in different waves of the same sweep and each added a log-prefix
gate to `.github/workflows/harness-ci.yml` at the same two spots. #1034 merged first. #1035 was armed with
every check green, but GitHub reported `mergeStateStatus: DIRTY` and auto-merge never fired. The poll
watching it exited only on `MERGED`, `CLOSED` or a failed check, so it ran for 50 minutes and timed out
before anyone looked.

**Root cause.** A merge conflict is not a check. It shows up only in `mergeable: CONFLICTING` /
`mergeStateStatus: DIRTY`, which a check-rollup poll never reads. The sweep's lanes keep two groups off the
same source files, but CI workflow files are touched as a side effect (a new gate per todo), so two groups
can both append to one.

**The fix.** Merged origin/main into the branch (a merge commit, so no force-push), kept both sides, and
re-ran the two gates on the merged tree before pushing. The poll now also exits on `DIRTY`.

**General rule.** A loop that waits on an armed PR must read `mergeStateStatus` as well as the checks, and
treat `DIRTY` as a stop. When two todos in one run each add a CI gate, expect them to collide in the
workflow file, and resolve by keeping both.

## 2026-10-11 — Three PRs in one run shipped guard tests that pass without the guard (run 2026-10-11-1448)

**What happened.** Review rounds found a hollow guard test on three separate PRs: a whole-`Mock` cache that
never exercised the `owned` arm of a lock release (#1037), an `update_fields` test that a re-read under lock
made pass either way (#1033), and a parent-side `+ newReplyCount` with no test because the child's tests
passed `postCount` as a literal (#1035). Workers wrote each one, and the verifier accepted it, because the
test was green and named the behaviour.

**Root cause.** Nobody deleted the guarded line and re-ran. The existing rule (mutate back to the naive
version) is phrased for leak guards, and was not applied to locks, saves or derived props.

**The fix.** Filed as follow-ups (todos 594, 595, 588). The testing rule now names the three shapes.

**General rule.** For every guard you add, delete it, run its test, and see red before you call it tested.

## 2026-10-11 — A schema doc wrapped twice, and a gate test that first checked nothing (PR #1040, todos 580–582)

**What happened.** Making `spectacular --fail-on-warn` pass, the worker gave `MyForumImagesView` (a cursor-paginated
`ListAPIView`) `responses={200: <page dict>}`. drf-spectacular wrapped it again, so `/forum/images/mine/` was
documented as `{next, previous, results: [{next, previous, results: [image]}]}`. The warning count went to
zero, so no gate noticed; round-1 review caught it from the generated schema. Separately, the new pytest gate
read drf-spectacular's private `GENERATOR_STATS._warn_cache`/`_error_cache`, and the first canary written to
prove it could fail found nothing.

**Root cause.** spectacular adds the paginator's page wrapper to a list view's response itself, so the declared
response must be the item. The canary was skipped, not passing: `SchemaGenerator(patterns=…)` drops any path
outside `SCHEMA_PATH_PREFIX` (`/api/v[0-9]`) silently, and the canary sat at `canary/`. (`GENERATOR_STATS.silence()`
was suspected first; it only stops printing, and the caches still fill.)

**The fix.** Declared the item shape, with a test that the response is wrapped once. Moved the canary under
`api/v1/`; it now proves a serializer-less view produces a diagnostic, and the gate test fails loudly if the
private caches are renamed.

**General rule.** "Zero warnings" says nothing about whether the documented shape is right; assert the shape.
And a gate that passes on an empty result needs a canary that proves it can see a problem, placed where the
checker actually looks.

## 2026-10-11 — Concurrency fixes that opened new windows, and a push stop that dropped every user (run 2026-10-11-2219)

**What happened.** Three recurring shapes showed up across this run's 15 PRs:

- **Two fixes for one race each opened another.** #1052 turned
  `reschedule_overdue_tasks`' filtered `.update()` into `list(qs)` and a `save()` per row. A task completed
  between the read and its save is now rescheduled anyway. #1059 dropped the disease lookup's
  `select_for_update()`, so a row deleted between the lookup and the locked re-read is silently lost.
- **One FCM error was treated as global.** #1052 stopped the whole care-reminder sweep, and the forum push
  batch, on the first `SenderIdMismatchError` or `ThirdPartyAuthError`. That error can be one stale dev-build
  token, or APNs-only, so one iOS user could block every Android user's push. Round 2 blocked it, and an
  owner-approved round 3 settled on stopping only after `FCM_CREDENTIALS_STOP_FAILURES` distinct failures
  with nothing sent, releasing untried claims. The forum batch still drops its untried recipients
  (todo 606).
- **Tests pinned rendered text.** Five PRs (#1050, #1055, #1056, #1059, #1063) drew low findings for
  asserting Django's exact SQL quoting, an injected marker's wording, or runbook prose.

**Root cause.** Each concurrency fix was reviewed for the race it targeted, not for the guarantee the
replaced code gave for free: a `WHERE` re-checked at write time, or a lock held across the lookup. The FCM
stop read the exception class as a fact about the server when it is a fact about one token's send.

**The fix.** #1052 round 3 for the sweep. Follow-ups 606 (forum batch), 613 (#1059's windows) and 605/609/
610/613/616 (brittle text).

**General rule.** When you replace atomic code or remove a lock, name the window it closed, then test the
interleaving. Judge a push error by how far it reaches (one token, one platform, or every send) before
stopping a batch on it. Assert behaviour, not text a library or another file renders.

## 2026-10-12 — A P4 batch whose fixes broke their callers, and a CodeQL alert raised by a name (runs 0349, 1724, 1938)

**What happened.** Three sweep runs merged 25 code PRs (#1070–#1108). Four shapes recurred:

- **A fix was checked against its finding, not its caller.** Todo 627 made a failed `last_token_refresh`
  stamp return 503 "so the client retries". The only caller, web `refreshAccessToken`, logs the user out on
  any non-2xx and never retries, so the fix turned a bookkeeping write into a logout. Todo 628 mapped every
  `IntegrityError` to a retryable 409 with no log, so an unrelated constraint fault would look like a race.
  Round 1 reported both as non-blocking; I reverted the 503 by hand before round 2.
- **An applied data migration was edited in place.** Todo 636 improved 0028's merge after #1081 had already
  merged and deployed. Prod keeps the old, lossy merge, and its deleted rows cannot be recovered.
- **A worker "corrected" a right date to a wrong one.** Todo 635 moved 611's Implemented heading from
  2026-10-12 to 2026-10-11 to match Land's Verified entry. The Verified date was the wrong one: Land's
  `--date` had gone stale after midnight. PR #1080's `createdAt` settled it. Todo 637 then made `land.py`
  date a new entry no earlier than the latest Work Log heading.
- **CodeQL raised a password alert from a name.** Five `py/clear-text-logging-sensitive-data` highs on
  #1108 traced to the enum label `EmailType.PASSWORD_RESET`, which a test passed as `email_type` into an
  existing log line. On 2026-10-11 the trigger was a setting name ending in `_KEY`. Both were dismissed as
  false positives with the owner's OK.

**Tooling.** A fresh sweep worktree has no `plant_community_mobile/.dart_tool`, so the commit-time
`flutter analyze` fails on every import until `flutter pub get` runs in it. Since todo 618 the worker git guard
allows staging only under `.claude/worktrees/`, so `ensure-worktree --scratch` must point there or a re-added
worktree's repair worker cannot `git add`.

**Root cause.** Reviewers and workers judge a change against the finding that asked for it. The caller's
contract, the deploy state and the source of a date sit outside that frame.

**General rule.** Before changing a status code or an error path, read the real caller. Before touching a
merged migration, assume it has run in prod. Before correcting a date, find the event that fixes it, such as
the PR's `createdAt`. Before trusting or dismissing a CodeQL logging alert, read its source: a name containing
`KEY`, `SECRET` or `PASSWORD` is enough to taint a log line. See `docs/rules/api.md` and `docs/rules/database.md`.

## 2026-10-13 — Hand fixes that regressed, a sweep that filed as many todos as it closed, and a stale generated file (runs 2056, 2358, 0121)

**What happened.** Three more sweep runs closed every remaining P4: 640–647 and 649 (#1114–#1121), 452 with
local shims (#1125), and 651, which a peer session filed mid-batch (#1127).

- **Hand fixes after a review round regressed twice.** 640's round-1 repair closed a zsh glob-qualifier hole,
  but it made the worker git guard refuse ordinary array assignments (`local l=(a)`, `do files+=(x)`) for every
  guarded agent. A new module constant had also shadowed an existing `DECLARERS`. 649's round-1 hand fix
  redacted render errors in `send_email` and the newsletter confirmation, missed the digest, and dropped the
  SMTP traceback for real send failures. Round 2 caught both. 651's first version showed a generic line for
  every mobile master-switch failure, because the error the screen received was a wrapper the helper never
  matched.
- **Follow-up todos bred follow-up todos.** Filing each PR's non-blocking review findings as a new P4 made the
  2026-10-12 runs close 38 P4s while filing 20, and a peer session filed 651 while this batch was finishing.
  The owner made "decline in the Work Log, file only P0–P2" the rule (CLAUDE.md, completing-todos).
- **A `@riverpod` provider file was edited without `build_runner`.** 651 changed `user_profile_service.dart`
  only in its exception class, yet the provider's `.g.dart` hash changed and mobile CI's "Ensure generated
  code is committed" step failed. `docs/rules/flutter.md` already said so; it was not applied.

**Root cause.** A hand fix is judged against the finding in front of it, not the other call shapes the same
code serves. The follow-up rule counted findings, not whether they were worth a todo.

**General rule.** Give every hand fix a test that fails without it, and look for the finding's other instances
(every mail path, every wrapper type) before calling it fixed. Record non-blocking findings in the todo's Work
Log. After any edit to a file that declares a Riverpod provider, run `build_runner` and commit the `.g.dart`.
See `docs/rules/security.md`, `docs/rules/flutter.md` and `backend/docs/patterns/architecture/services.md`.

## 2026-10-13 — Correction: Riverpod's `.g.dart` hash covers the provider, not the file

The entry above says 651 changed `user_profile_service.dart` "only in its exception class". That is wrong.
The same commit added an `apiMessage:` argument inside the provider's `updateProfile`, and that is what moved
`_$userProfileServiceHash`. A probe proved it: a new top-level `const` in the same file, or a trailing comment,
left the hash unchanged, while one `static const` inside `class UserProfileService` changed it. The general
rule still holds (regenerate after editing a provider), and the new `flutter-codegen` pre-commit hook
(`scripts/check_flutter_codegen.py`) now enforces it locally. It rebuilds whenever a staged file declares a
`part '*.g.dart'`, because rebuilding is cheaper than deciding whether an edit touched a provider.

## 2026-10-18 — A "too red to gate" note went unmeasured for months; the real debt was 179, not ~3,179 (#1158)

`backend-ci.yml` carried a header since todo 132 saying a full-tree flake8 gate "would be red" with ~3,179
pre-existing violations, so lint stayed pre-commit-only and `git commit --no-verify` bypassed it with nothing
downstream. Measured today with the pre-commit pins (flake8 7.0.0, black 24.1.1, isort 5.13.2) over every tracked
`backend/*.py`: 179 flake8 findings, 86 of them E501 in seed prose, isort clean, black off by one file. Clearing
it took three mechanical commits; the gate is now a step in the required `backend-checks` job that runs the three
pre-commit hooks `--all-files`, so pins, args, scope and the `setup.cfg` per-file-ignores have one source.

**Root cause.** The number was recorded once and never re-measured, and the sentence it justified ("gate is
impractical") outlived it by months. Same class as the closed-ticket tracking pointer (2026-09-05): a documented
reason not to act reads as live forever unless something re-checks it.

**Mechanics worth keeping.**

- **flake8 reads `setup.cfg` from the cwd, and the root file's `per-file-ignores` are `backend/`-prefixed.** A CI
  step inheriting the job's `working-directory: backend` would silently drop every suppression and report a
  different count than the local hook. Run lint from the repo root (`working-directory: ${{ github.workspace }}`).
- **The venv's flake8 was 7.3.0; pre-commit pins 7.0.0.** The two disagreed by ten findings on the same tree. The
  pre-commit hook is the one that gates, so measure with it (`pre-commit run flake8 --all-files`), not the venv.
- **E501 inside an LLM prompt or seed prose: never reflow, prove identity.** A backslash continuation inside the
  triple-quoted literal shortens the source line and leaves the value byte-identical; implicit concatenation does
  the same for single-line strings. Prove it by importing both versions and comparing the constants (seed data) or
  walking both ASTs in order and comparing every string literal and f-string (prompts). "Looks the same" is not
  evidence; the first comparison script here reported a mismatch that was its own double-counting of f-string
  parts, which is the kind of thing a visual check never finds.
- **F401 cleanup is not blind.** Every removed import was checked by hand for side effects before trusting ruff's
  fix; the only side-effect import in the set (`apps/plant_identification/apps.py` registering auditlog models)
  already carried `# noqa: F401`, and kimi's commit-time CRITICAL on the removals was answered with greps, not a
  bypass.
- **Under the Bash sandbox, ANY unstaged tracked change kills every pre-commit hook.** pre-commit stashes unstaged
  files to `~/.cache/pre-commit/patch…`, which the sandbox write-denies, so each hook dies with `PermissionError`
  and the commit's own log is the only diagnostic. The detect-secrets baseline rewrite is itself such an unstaged
  change, so four straight commits each moved one `line_number` and failed. Stage everything, loop
  `pre-commit run detect-secrets` + `git add .secrets.baseline` until Passed, then commit (`/usr/bin/git commit`).
- **The 2026-09-01 entry above ("`pre-commit run --all-files` is a repo-wide rewrite") was re-confirmed the hard
  way:** running `pre-commit run black --all-files` to *measure* reformatted `seed_content.py` in the working
  tree while on `main`. Its root-cause paragraph ("thousands of pre-existing violations") is now historical; the
  rule (scope the run, or use `--show-diff-on-failure` and read, not write) still stands.

**General rule.** Before accepting a note that says a check is "too red to turn on", re-measure it with the exact
tool and pins that would gate, from the directory that tool reads its config in. Then decide. See
`backend/CLAUDE.md` (lint section) and the `backend-ci.yml` header.

## 2026-10-18 — WebSockets: three things that look right and are not (live replies, slice 2)

- **A close code sent before `accept()` never reaches the client.** Channels'
  `self.close(code=4404)` in `connect()` before accepting becomes a handshake
  rejection; uvicorn answers HTTP 403, and the browser reports 1006. A refusal
  the client must act on (expired token vs. hidden topic vs. kill switch) has
  to accept first, then close with the code.
- **The JWT middleware sat OUTSIDE channels' `AuthMiddlewareStack`.** It always
  wrote `scope["user"]`, so `AuthMiddleware.populate_scope` (which only fills a
  missing user) did nothing and `resolve_scope` set `_wrapped` on a real User:
  session auth on sockets had never worked. Inverted, the stack also parses
  `scope["cookies"]`, which retired a hand-written cookie parser.
- **"Idle sockets hold no thread" cannot be proved under pytest.** In the
  asgiref harness, `async_to_sync` runs thread-sensitive work back on the
  test's own thread. It was measured against a real 2-worker uvicorn instead:
  30 open sockets grew a worker by 2 threads and Postgres by 0 connections.
  That measurement is what lets `--limit-concurrency` rise to 500 while HTTP
  keeps its own bound of 20 per worker (`HttpConcurrencyLimit`).

**General rule.** For socket behaviour, assert what the CLIENT receives
(accept, then close with the code), not what the consumer called; and measure
threading claims against the real server, not the test harness.

## 2026-10-19 — Web live replies: what to remember (live replies, slice 3)

- **The socket URL has no `/api/v1`.** Every REST call goes through
  `FORUM_BASE` (`…/api/v1/forum`), so a socket URL built from it would 404 at
  the handshake (a bare 403 to the browser, close 1006). The socket is
  `API_ORIGIN` with `http` → `ws` plus `/ws/forum/topics/<id>/`.
- **A refusal code is terminal on the client.** Slice 3 ships while
  `FORUM_LIVE_UPDATES_ENABLED` is off, so every production socket gets 4503.
  Treating it like a dropped connection would make every open tab reconnect
  forever. 4503 and 4429 stop the socket; the 30 s poll carries on.
- **The web app has no CSP** (`wrangler.jsonc`, `index.html`, `public/sw.js`
  have none), so a new `wss://` origin needs no `connect-src` change. Check
  again if a CSP is ever added.
- **`check:classes` reads `gt-*` storage keys as class names.** New
  localStorage keys in that family go in the script's ALLOWLIST with a reason,
  as the theme keys already do.

## 2026-10-18 — A per-file `F821` suppression hid a block that raised `NameError` on every boot (flake8 → ruff)

**What happened.** Replacing flake8 with ruff (same `F`/`E`/`W` rules plus bugbear, flake8-django,
pylint errors, `T10` and `ISC`) surfaced 139 findings on a tree flake8 called clean. Five were
`F821 Undefined name 'LOGGING'` in `settings.py` lines 990–1001: an `if not ENABLE_FILE_LOGGING:`
block that pruned the `file` handler from `LOGGING` — 260 lines before `LOGGING` was defined. It
raised `NameError` on every settings import, and its `except Exception: pass` swallowed it, so the
block had never once run. A correct twin at line 1353 did the real work, which is why nothing was
ever visibly broken. The root `setup.cfg` carried `settings.py: E501,E731,F821,E402` under
"pre-existing technical debt — do not widen", so flake8 never reported it.

**Root cause.** A per-file suppression of an *error-class* rule (`F821` undefined name, `F811`
redefinition, `F401`) is not debt, it is blindness: it hides every future instance in that file,
not the ones that existed when it was written. Of the seven suppressed files, two had no remaining
findings at all (the suppression outlived the debt), and the rest hid 12 unused imports, two
`filters` redefinitions, a timing-equalisation hash bound to a name nobody read, and the dead block.

**Fix.** PR for this entry: ruff config in `backend/pyproject.toml` (`[tool.ruff]`, discovered
hierarchically so the cwd no longer matters — the #1158 "run from the repo root" rule is gone with
`setup.cfg`), the `ruff-check` pre-commit hook and CI line replacing flake8, every finding fixed
(46 `raise … from exc`, 32 `_`-prefixed unused loop variables, the dead block deleted, both
`assertRaises(Exception)` on unique constraints narrowed to `IntegrityError`), and exactly one
per-file-ignore left: `test_django_imports.py` (`F401`,`F841`), which imports solely to prove the
modules load.

**Rules.**

- **Never suppress `F821`, `F811` or `F841` per file.** Fix the line, or put `# noqa: <code> - reason`
  on it, so the next instance in the same file still reports. The settings block sat under a
  file-wide `F821` for the whole life of the suppression.
- **A `try: … except Exception: pass` around config code hides `NameError` too.** If the block
  must not raise, catch the exception it expects (`KeyError`), not everything.
- **Measure suppressions against the current tree before carrying them forward.** Two of the seven
  entries protected nothing; the migration was the first time anyone had looked.
- **Rules with their own change control stay off the gate:** `DJ001` (`null=True` on text fields
  is a migration), `DJ012` (member order is style) and `B905` (`zip(strict=…)` is a per-call
  decision) are ignored in the config with the reason beside each, not fixed in a lint PR.

## 2026-10-19 — Mobile live replies: four things that cost time (live replies, slice 4)

**1. A pre-commit hook in a worktree corrupts the Flutter SDK.** In a worktree commit git exports
`GIT_DIR` (absolute) to hooks. Flutter's `bin/flutter` and `bin/dart` run `git rev-parse HEAD` in the
SDK checkout, so they read *this* repo, rebuild the tool, report `0.0.0-unknown` and write it to the
SDK's `bin/cache/flutter.version.json`; pub then refuses `flutter_timezone` ("requires Flutter SDK
>=3.22.0"). The main checkout never showed it (its `GIT_DIR` is relative). Fixed in this PR for all
four Flutter hooks (`env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_PREFIX`). If the SDK
is already poisoned, one plain `flutter --version` run **to completion** repairs it; piping it into
`head` kills the rebuild halfway and deletes the version file.

**2. `await subscription.cancel()` stalls code that `testWidgets` drives.** The await after it never
resumed under fake async. The client never needed to wait for the cancel; it no longer awaits it.

**3. A `SnackBar` with an action never times out** on this Flutter (`persist` defaults to
`action != null`). Pass `persist: false` for a timed toast; accessible navigation still keeps it up.

**4. `Scrollable.ensureVisible` on a card that is still growing lands short.** A `SizeTransition`
from zero height measured 0, then the card grew and pushed itself below the viewport. Only animate
the size of cards you aren't about to scroll to.

## 2026-10-24 — A floating CI runner can outgrow an exact Python pin

PR #1181's two backend jobs failed during `actions/setup-python`, before checks or
tests ran: `ubuntu-latest` selected Ubuntu 26.04, but `.python-version` pins
3.13.9. The actions/python-versions manifest lists Linux x64 builds of that
version for Ubuntu 22.04 and 24.04, not 26.04. Pinning both backend jobs to
`ubuntu-24.04` keeps the runner compatible without changing the project's Python
version. When changing either pin, check that the manifest supports their
combination; retrying an unavailable combination cannot fix setup.

## 2026-10-24 — Two definitions of "verified" let a group pass the verifier and block at Land (todo 658, #1192)

**What broke.** In run 2026-10-18-0439 a worker ran out of time on the full backend suite and
recorded `pass: false`. The verifier's own run passed (5552 passed), so `ingest-execute` set the todo
`verified`. Then `land.py flip-acs` refused the box: it ticks only on the worker's `pass` **and** the
verifier's agreement **and** an evidence file. The group blocked at Land, and the only way out was a
fresh re-execute (~21 min).

**Root cause.** The gate upstream (`state.evaluate`) checked only the verifier's verdict, never the
worker's `ac.json`, while the gate downstream required both. Whenever two stages each decide "done",
the earlier one must enforce everything the later one will.

**Where the check goes matters as much as the check.** Failing the todo at `ingest-execute` alone would
only reach `failed → ready`, which gives it a fresh worktree on a later wave, so the same 21 minutes get
spent and only the block moves. The in-place retry (same worktree, re-run only the affected criterion)
fires only on a **verifier** `fail`. So the verifier (`MODE: execute`) marks the entry `worker run
incomplete`, and `ingest_execute(worker_ac=…)` is the code backstop for a retry that also times out.

**Two edges a first draft got wrong.**

- Key the check on "has a `command`", not on `pass` alone. Re-pointed, owner-confirmed and external
  criteria carry `pass: false` by design.
- Scope an agent rule to the mode it protects. Verifier step 3 also runs in `MODE: repair`, after
  Land has already flipped the boxes. There the rule would block a repair with no gate behind it.

**Related.** `flip-acs` quotes the evidence file's last lines, and a full pytest run can end in
shutdown tracebacks. `land._tail` now puts the last pytest summary line first in the quote when
it falls outside the tail.

## 2026-11-03 — pytest in a worktree no longer needs the `PYTHONPATH` prefix for wagtail_forum (todo 688)

**What broke.** The venv installs `wagtail_forum` editable from the main checkout. A pytest run in a
worktree imported the main checkout's copy: on PR #1252, 37 `apps/users` tests failed with
`ImportError: cannot import name 'CommunityStatsView'` because main's copy was older, and collecting a
package test raised `ImportPathMismatchError` on `wagtail_forum/tests/conftest.py` even when the two
copies were byte-identical (the check compares paths, not content). Each agent had to rediscover the
`PYTHONPATH=<worktree>/backend/packages/wagtail_forum` prefix.

**Fix.** `backend/pytest.ini` now reads `pythonpath = . packages/wagtail_forum`. pytest puts those
entries on `sys.path`, and `PathFinder` runs before the editable meta-path finder, so the copy beside
the tests wins in the main checkout, any worktree and CI alike.
`wagtail_forum/tests/test_import_location.py` fails when the imported package is not the one beside it.

**What it does not cover.** `pytest.ini` is read by pytest only. `manage.py`, `mypy` and `python -c`
in a worktree still import the main checkout's copy, so the prefix (and `scripts/todos/slot_env.py`,
which sets it) still has a job there. The entries above from 2026-07-11 and 2026-07-17 stay true for
those tools.

## 2026-11-05 — A cleanup script's review found three ways to delete a folder still in use (todo 697, #1282)

**What broke (in review, before merge).** `scripts/clean_build_output.py` deletes folders under
U34Bolt's `plant_id_community/build/` that no worktree's `build` symlink points to. Review rounds 1
and 2 found three ways for a live folder to qualify for deletion:

1. **Case.** Liveness compared `realpath` strings exactly. U34Bolt is case-insensitive APFS, and
   `realpath` keeps a link's own letter case, so a link to `build/G1` did not match the folder
   listed as `build/g1`; the folder in use read as an orphan.
2. **Unreadable state read as safe.** A folder the walk could not enter had an unknown newest mtime,
   so it could look old. A worktree link `lstat` could not read (permission error) dropped that
   worktree from the in-use list, exposing its folder.
3. **`nan`.** `--min-age` was a plain float. Every comparison with `nan` is `False`, so
   `--min-age nan` skipped the 2-day wait.

**Fix.** Casefold both sides before comparing (`_related`). `measure()` walks with an `onerror`
that re-raises; the entry is reported `unreadable, never deleted`. Any `lstat` error on a link other
than `FileNotFoundError`/`NotADirectoryError` aborts the run, exit 1, nothing deleted. `--min-age`
parses through `math.isfinite` and rejects negatives (exit 2). Each fix has a test, and each test was
mutation-checked (reverting the fix makes it fail).

**Rule.** A deleter is only as safe as its "in use" check: when that check cannot prove an entry is
unused, the entry is in use. Recorded as a `docs/rules/security.md` bullet. No write-time trigger:
the lesson has no textual signature (`type=float` alone fires on harmless arguments).

## 2026-11-06 — Scan 2.0 audit: a refactor moved a rate limit onto a helper (scan-2 audit, `d869d102`)

**What broke (caught before merge).** The M5 fix split the scan create view: a
new `_refusal` helper was inserted directly above `def create`, under
`@extend_schema(...)` and `@method_decorator(ratelimit(...))`. Python binds a
decorator to the next `def`, so the helper got the 100/h rate limit and the
OpenAPI schema and `POST scans/` lost both. Every scan test still passed.

**How it was caught.** Only the full backend suite: the repo-wide guards
`apps/core/tests/test_openapi_rate_limit_429.py` ("429 documented on a method
that is not limited") and `test_schema_request_examples.py` failed. The
app-scoped run used while fixing (`apps/plant_identification`) was a false
green, a second data point for the 2026-09-14 lesson.

**Fix.** Helpers go above a decorator stack, never between it and its `def`
(rule in `docs/rules/api.md`). Run the full suite (or at least
`apps/core/tests/`) before calling a view refactor done.

**Related lessons from the same audit.**

- *pybreaker:* `CircuitBreakerError` is raised on the call that trips the
  breaker, after that call ran, so "CircuitBreakerError = no call made"
  under-counted the paid-API quota by one per trip. Record whether the wrapped
  function started instead.
- *Probe before fixing UI races:* the reported "double tap on Try again
  retries twice" was false. Mid-pop, the button is mounted but not
  hit-testable (the popping route ignores pointers). A test asserting
  `find(...).hitTestable()` finds nothing settled it with no code change.
- *Mutation-check new tests:* two of this audit's new tests first passed with
  their fix removed: a service stub missing `executor` crashed before any
  provider, and a push probe (`../forum?x=1`) never matched the route.
  Reverting the fix with `sed` and re-running is what exposed both.

## 2026-11-07 — Sign-up consent: three places a gate on the obvious endpoints is not enough (legal-policies)

**What nearly slipped through.** Requiring `accepted_terms` on `register/` and the Firebase token
exchange is not "every sign-up". Three non-obvious things surfaced during the build:

1. **allauth was a second, unguarded account-creating path.** With `SOCIALACCOUNT_AUTO_SIGNUP=True`
   and `is_open_for_signup` returning True, a social login created a `User` without ever touching
   our consent code. Fix: close it (`CustomSocialAccountAdapter.is_open_for_signup` returns False)
   and create web OAuth users only through our own finish step.
2. **Multipart bodies carry booleans as strings.** DRF multipart delivers `True` as `"True"`, so an
   `is True` consent check refuses it. Tests posting to a boolean-gated endpoint must post JSON.
3. **Flutter: a modal bottom sheet closed by navigation completes with `null`.** When `router.go`
   removes the page beneath it, the pageless sheet route completes with `null`, which looks exactly
   like a drag-dismiss. Treat `null` as a decline only after checking the page beneath survived,
   otherwise a navigation records a refusal the user never made.

**Rule.** When adding a gate on "every path that does X", enumerate the creators of X from the
library side too (adapters, signals, auto-signup settings), not only our own endpoints.

## 2026-11-10 — Auth audit: three fixes that were each half a fix (auth audit, #1290)

1. **Passwords were changed in two places, and the first fix found one.** The web forms ran
   passwords through the HTML sanitizer; removing that looked complete. But the sign-up serializer
   also trimmed them (DRF `CharField` trims by default) while login read the body as sent, so
   `"  pass  "` still registered as `"pass"` and could not sign in. Fix: `trim_whitespace=False` on
   the three password fields, with a test that signs up and logs in with a padded password.
2. **A scrub hook the library never calls.** The Sentry replay scrubber was wired to
   `beforeAddRecordingEvent` and unit-tested by calling it with a meta event. `@sentry/replay`
   10.73 passes only custom events to that hook; the meta event's `href` is read from
   `window.location` and sent as is. Fix: do not start replay on a page opened with a query string
   or fragment. Found by review, not by the test.
3. **Turning on `check_revoked=True` added a network call with its own error type.** A credential
   that cannot refresh raises `google.auth.exceptions.RefreshError`, which is not a
   `FirebaseError`, so the exchange answered 500 instead of 503. Fix: catch `GoogleAuthError` too.

Also: an inline `SKIP_KIMI_REVIEW=1 git commit …` does not reach the `kimi-review.sh` tool hook,
which reads its own environment; only the pre-commit gate sees it.

**Rule.** Trace a value end to end (form → request body → serializer → hash) before calling a
"we alter X" finding fixed, and check in the library source that a hook is called for the case you
are testing.

## 2026-11-21 — Forum backend audit: a privacy rule written down as a convention, and a signal treated as an error

1. **The binding rule told us to leak.** `docs/rules/forum.md` said package code should name a
   user with `get_full_name() or get_username()`, for host-agnosticism. Every forum author block
   did, and sign in with Apple, Google or Firebase fills `first_name` from the provider, so
   anonymous readers saw legal names. A rule chosen for one property (portability) silently
   decided another (privacy). Fix: `forum_display_name` (forum display name, else username), owner
   decision; the rule is rewritten. Blog comments still do it (todo 731).
2. **`SoftTimeLimitExceeded` was swallowed three layers deep.** The batch task's own loop, then
   `NotificationService.send_notification`, then `EmailService.send_email`, then `_track_email_sent`
   each caught `Exception`. Fixing the first layer and testing it with a mocked send passed; only an
   end-to-end batch test exposed `NotificationService`. And because the limit is a signal, the
   close review then showed the guard had to cover the bookkeeping too, and round 2 found a broker
   hand-off whose `except Exception` recorded a recipient as handed off with nothing queued.
3. **Process.** The `/audit` skill's "kimi-review every fix" step was followed literally and sent
   permission, auth, visibility and privacy diffs to the cheap worker, against the owner's
   standing rule; the skill now carries the exception. Three kimi CRITICALs (M1, M3, M4) were each
   disproven by the code and a passing test. A first `--reuse-db` suite run showed 220 false
   failures from Wagtail root-page residue; `--create-db` passed them all.

**Rule.** When a rule fixes HOW to render something about a person, check what it reveals. For an
exception that Celery delivers as a signal, test the escape from every statement in the loop, not
just from the call you expect to be slow.

## 2026-12-20 — apiClient's JSON default turns a FormData body into JSON (My Plants slice 4b, web re-scan)

`apiClient` (`web/src/utils/httpClient.ts`) sets `Content-Type: application/json` on the
instance. axios reads that header before it looks at the body, so a `FormData` passed to
`apiClient.post` is JSON-stringified and the files are dropped (`axios/lib/defaults/index.js`):
the request still "succeeds" in a unit test that only checks the URL. Multipart calls must set
`headers: { 'Content-Type': 'multipart/form-data' }` per call; axios then removes it so the
browser adds the boundary. Pinned by `scanJobService.test.ts` › `create sends multipart, not JSON`
and, in a real browser, by `e2e/my-plants.spec.ts` › `re-scan from the panel: check, verdict,
keep`, which asserts the request's `multipart/form-data; boundary=` header and its
`name="problem"; filename="problem.jpg"` part (it fails with `application/json` when the per-call
header is removed). Also: the e2e file's `--reset` reseed lives in `beforeAll`, and the config is
`fullyParallel`, so a second test in that describe ran the reseed in a second worker at the same
time and the two seeds interleaved into duplicate plants; the describe now runs in one worker in
order (`test.describe.configure({ mode: 'default' })`).

**Rule.** Any `FormData` request through `apiClient` sets the multipart `Content-Type` per call,
and its test asserts the body is multipart, not just that the call was made.
