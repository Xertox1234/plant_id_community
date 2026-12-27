# Events slice 5: remove the old events API

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove `CommunityEvent`, `EventAttendee`, their API, admin, signal and tests from `garden_calendar`, and drop both tables.

**Architecture:** One backend PR. A migration first refuses to run if either table has a row, then drops both. The rest is deletion, plus one serializer rename where a kept endpoint shares code with the old one.

**Tech Stack:** Django 6.1, DRF, PostgreSQL, pytest.

**Spec:** `docs/superpowers/specs/2026-12-23-events-design.md` (Slices, item 5; Approved calls, item 10)

## Before this starts

The owner checks production for rows in `CommunityEvent`. If there are any, stop and decide what to keep. No code is written before the answer.

## Global Constraints

- Nothing in `web/` or `plant_community_mobile/` calls `/api/v1/calendar/api/events/` (searched 2026-12-26). No client code changes; the privacy policy text on the website does (Task 2).
- Keep every other `garden_calendar` endpoint and its response unchanged: templates, weather alerts, garden beds, plants, care tasks, care logs, harvests, images, growing zones, My Plants.
- Usernames only in public responses, never first or last names (owner, 2026-12-24).
- `wagtail_events`, `events_host` and `/api/v1/events/` are not touched, except one test (Task 2).
- Never edit an applied migration.

## Review Focus

1. A row is added between the owner's check and the deploy: the migration stops, nothing is dropped, and the old version keeps serving.
2. A person who read the old privacy text: the policy no longer says we take map coordinates or contact details for events, in all three languages.
3. `GET /api/v1/calendar/api/templates/` still shows the author's username and avatar, and no real name, after the rename.
4. Deleting an account still works once the two tables are gone.
5. Migrating back to `0010` recreates both tables, empty.

## Known and accepted

Railway runs `migrate` before the new version takes over. For those few minutes the old version still expects the tables, so the old events endpoint and an account deletion would fail. There are no users, no client calls the endpoint, and a failed deletion can be run again.

---

### Task 1: Remove the code and drop the tables

**Files (under `backend/`):**

- Create: `apps/garden_calendar/migrations/0011_remove_community_events.py`
- Create: `apps/garden_calendar/tests/test_remove_community_events.py`
- Rename: `apps/garden_calendar/tests/test_event_public_names.py` to `test_template_public_names.py`
- Delete: `apps/garden_calendar/signals.py`
- Modify: `apps/garden_calendar/{models,admin,urls,apps,constants,permissions}.py`, `apps/garden_calendar/api/{serializers,views}.py`
- Modify tests: `apps/garden_calendar/tests/{test_audit_aggregates,test_performance}.py`, `apps/core/tests/test_legacy_api_mount_removed.py`

**Interfaces:**

- Produces: `TemplateAuthorSerializer` (was `EventOrganizerSerializer`, same fields `uuid`, `username`, `avatar_thumbnail`), used by `SeasonalTemplateSerializer.created_by`.
- Produces: `refuse_if_rows(apps, schema_editor) -> None` in migration `0011`.

- [ ] **Step 1: Write the failing tests** in `test_remove_community_events.py`, following the `MigrationExecutor` pattern in `test_my_plants_migration.py`:
  - `test_the_old_events_route_is_gone`: `/api/v1/calendar/api/events/` is not an app route.
  - `test_both_tables_are_dropped`: neither `garden_calendar_communityevent` nor `garden_calendar_eventattendee` is in `connection.introspection.table_names()`.
  - `test_the_migration_refuses_when_an_event_exists`: at `0010`, create one event; migrating to `0011` raises `RuntimeError` whose message has the count, and the row is still there.
  - `test_going_back_recreates_empty_tables`: from `0011` to `0010`, both tables exist with 0 rows.
  - `test_an_account_can_still_be_erased`: `request_account_deletion` and the erasure run finish for a user with a garden plant.
- [ ] **Step 2: Turn the public-names test into one for templates.** A `SeasonalTemplate` whose `created_by` is `fern_host` / `Orgfirst` / `Orglast`: the signed-out `GET /api/v1/calendar/api/templates/` contains `fern_host` and neither real name.
- [ ] **Step 3: Run them.** The route, table and refusal tests fail. The template test passes already: it guards the rename.
- [ ] **Step 4: Write migration `0011`**, depending on `0010_myplantsaction`: `RunPython(refuse_if_rows, RunPython.noop)`, then `DeleteModel("EventAttendee")`, then `DeleteModel("CommunityEvent")`. The error text: `"Not removing the old community events: {events} events and {attendees} replies are still stored. Delete or move them first."`
- [ ] **Step 5: Remove the code.**
  - `models.py`: both models. `admin.py`: both admins and the inline.
  - `serializers.py`: the four event serializers and `RSVPSerializer`; rename the organizer one and rewrite its docstring for templates.
  - `views.py`: `CommunityEventViewSet`, and the imports only it used (`math` among them).
  - `urls.py`: the `events` route. `apps.py`: the `signals` import only; `mirror_signals` and the audit log stay.
  - `constants.py`: `CACHE_TIMEOUT_COMMUNITY_EVENT`, `RATE_LIMIT_EVENT_CREATE`, `RATE_LIMIT_EVENT_RSVP`.
  - `permissions.py`: the `organizer` branch of `IsOwnerOrReadOnly`, which no test uses. No view uses the class; it stays.
  - Module docstrings that still name community events.
  - Tests: `CommunityEventDetailRSVPQueryTest`, `CommunityEventListPerformanceTest`. In `test_legacy_api_mount_removed.py`, use `/calendar/api/templates/` for the calendar family.
- [ ] **Step 6: Check.** `makemigrations --check --dry-run` reports no changes; mypy and the OpenAPI schema check from `backend-ci.yml` pass; `rg -i "CommunityEvent|EventAttendee|EventOrganizer" apps packages` finds only migrations and the new migration test; `pytest apps/garden_calendar apps/core apps/users packages/wagtail_events` passes with `--create-db`.
- [ ] **Step 7: Commit** `feat(events)!: remove the old community events API and tables`.

### Task 2: Words that still describe it

**Files:**

- Modify: `docs/legal/data-inventory.md` (the "Community events" entry, and "separate from the community events above" in the next one)
- Modify: `backend/docs/patterns/domain/garden-calendar.md` (the `CommunityEvent` line)
- Modify: `docs/superpowers/specs/2026-12-23-events-design.md` (slice 5 is done)
- Modify: `backend/packages/wagtail_events/wagtail_events/tests/test_models.py` (`test_related_names_do_not_clash_with_garden_calendar`: keep the assertion on the package's own names, drop `taken`, rename to `test_related_names_on_the_user_model`)

- Modify: `web/src/content/legal/privacy.{en,fr,es}.md`: remove the "Community events" section (map coordinates, contact email and phone, chosen visibility) and any later text that is only about it. Spanish has two such places: the list of purposes ("eventos comunitarios que usted crea, con el lugar, la dirección y los datos…", about line 178) and the list of choices ("elegir quién puede ver cada evento comunitario que crea…", about line 212). "Events and markets", "Attending an event" and "Event notices" stay word for word. No `LEGAL_POLICY_VERSION` bump: the owner's decision for events is policy text only, and this removes a use of data rather than adding one.

Archived todos, audits, old plans and `PLANNING/` are history and stay as they are.

- [ ] **Step 1: Make the edits.** Search each language for coordinates, contact details and "community events" again afterwards, and check that no language still describes the old feature.
- [ ] **Step 2: Run** `pytest packages/wagtail_events`, and in `web/` the legal tests (`npx vitest run src/content/legal src/pages/legal`) and `node scripts/check-legal-publish.mjs`.
- [ ] **Step 3: Commit** `docs(events): the old community events are gone`.

### Finish

Full backend suite, one `/code-review low` on the PR, at most two rounds, then ask the owner before merging. After the deploy, check the site's health endpoint and that `/api/v1/events/` answers.
