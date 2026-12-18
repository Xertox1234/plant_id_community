# My Plants — Slice 1 (backend data) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `garden_calendar.Plant` the single My Plants record: scans link to plants, species get AI care profiles that seed care schedules, health follows kept diagnoses or a hand-set status, and a My Plants API serves web and phone.

**Architecture:** New logic lives in a `my_plants` service module in `apps/garden_calendar`, called by the scan `keep` action and by a new `MyPlantViewSet`. Care profiles are a new model in `apps/plant_identification`, filled by a budget-capped Celery task. The existing `CareTask` recurrence (`_resolve`/`_create_next_occurrence`) and reminder sweep are reused, not rewritten.

**Tech Stack:** Django 5 / DRF, Celery, PostgreSQL, Redis (budget counters), wagtail-ai `generate_ai_text`.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md` (approved 2026-12-18). Slices 2 (Firebase mirror + outbox + migration command), 3 (phone) and 4 (web) get their own plans.

## Global Constraints

- Name in all copy: **My Plants**.
- Health shown to users: **Thriving · Healthy · Needs attention · Struggling**. Stored values: `thriving`, `healthy`, `fair` (labelled "Needs attention"), `struggling`. A kept unhealthy diagnosis stores `fair`.
- New plant health = `healthy`, `health_source = "default"`.
- Default schedule before a profile exists: watering every **7** days, no fertilizing task.
- An owner-edited interval is never overwritten by a later profile.
- A re-scan goes through keep or dismiss; only a **kept** linked diagnosis changes health. Identify-only and degraded scans never change health.
- Removing a plant erases every linked scan's photos and result (`erase_scan(..., "removed", ...)`), soft-deletes the plant (`is_active=False`, `removed_date`, `removal_reason="removed_by_owner"`), and stops its pending tasks.
- Plants with a `garden_bed` never appear in My Plants responses.
- ViewSets: `get_permissions()` calls `super()` (CLAUDE.md gotcha 1). Rate-limit with `django-ratelimit` as existing garden actions do.
- Care-profile AI spend: own budget key `ai_rate_limit:care_profile`, limit `CARE_PROFILE_BUDGET_LIMIT = 100` per window; peek before, consume after a call that returned (forum summary pattern, `apps/forum_host/tasks.py:1690-1730`).
- No Kimi in review (owner 2026-12-18). Run backend tests with `--create-db` when migrations change.

## Review Focus

1. **Keeping a re-scan of a plant that was removed meanwhile** → the keep succeeds as a scan decision but must not resurrect the plant or change its health; response says the plant is gone. Test in Task 4.
2. **Double keep (double tap) of a new-plant scan** → exactly one Plant created. Test in Task 4 (second keep returns the same plant uuid).
3. **Profile arrives after the owner already changed the watering interval** → interval untouched. Test in Task 3.
4. **Hand-set health, then a re-scan kept afterwards** (the scan was taken before the hand change but kept after it) → "newest change wins" is measured at keep time, so the kept diagnosis wins. Test in Task 3.
5. **AI returns malformed / out-of-range profile JSON** (e.g. watering 0 or 400 days, prose instead of JSON) → profile not saved, plant keeps the 7-day default, task does not retry forever. Test in Task 2.

---

### Task 1: Schema — scan↔plant link, plant health + schedule fields, care profile model

**Files:**

- Modify: `backend/apps/plant_identification/scan_models.py` (ScanJob)
- Modify: `backend/apps/garden_calendar/models.py` (Plant, ~line 866-940)
- Modify: `backend/apps/garden_calendar/constants.py`
- Create: `backend/apps/plant_identification/care_profile_models.py` (import it from `models.py` the way `scan_models` is)
- Create: migrations via `makemigrations` (plant_identification after 0032, garden_calendar after 0008)
- Test: `backend/apps/garden_calendar/tests/test_my_plants_models.py`

**Interfaces:**

- Produces:
  - `ScanJob.plant = ForeignKey("garden_calendar.Plant", null=True, blank=True, on_delete=SET_NULL, related_name="scans")`
  - `Plant.health_source: CharField(choices=HEALTH_SOURCE_CHOICES, default="default")` where `HEALTH_SOURCE_CHOICES = [("default","Default"),("scan","Scan"),("manual","Set by owner")]`
  - `Plant.health_summary: CharField(max_length=200, blank=True)`
  - `Plant.health_updated_at: DateTimeField(null=True, blank=True)`
  - `Plant.reminders_enabled: BooleanField(default=True)`
  - `Plant.schedule_edited_by_owner: BooleanField(default=False)`
  - `MY_PLANTS_HAND_HEALTH = ("thriving", "healthy", "fair", "struggling")` and `HEALTH_LABELS_MY_PLANTS = {"thriving": "Thriving", "healthy": "Healthy", "fair": "Needs attention", "struggling": "Struggling", "diseased": "Needs attention", "pest_damage": "Needs attention", "dying": "Struggling", "dead": "Struggling"}` in `garden_calendar/constants.py`
  - `SpeciesCareProfile(species: OneToOne(PlantSpecies, related_name="care_profile", on_delete=CASCADE), watering_days: PositiveSmallIntegerField, fertilizing_days: PositiveSmallIntegerField(null=True), light: CharField(120), temp_min_c / temp_max_c: SmallIntegerField(null=True), humidity_min / humidity_max: PositiveSmallIntegerField(null=True), source: CharField(choices=[("ai","AI"),("edited","Edited")]), generated_at: DateTimeField(auto_now_add=True))`, registered in Wagtail/Django admin so the owner can edit it in `/cms/` (editing sets `source="edited"` in `save_model`).

- [ ] **Step 1: Write failing tests** `test_plant_defaults_for_my_plants` (new Plant: `health_status=="healthy"`, `health_source=="default"`, `reminders_enabled is True`, `schedule_edited_by_owner is False`), `test_scanjob_plant_link_set_null_on_plant_delete`, `test_care_profile_one_per_species` (second create for same species raises `IntegrityError`).
- [ ] **Step 2: Run** `cd backend && pytest apps/garden_calendar/tests/test_my_plants_models.py -v --create-db` → FAIL (fields missing).
- [ ] **Step 3: Add the fields/model/constants above; run `python manage.py makemigrations plant_identification garden_calendar`.** Migrations add nullable/defaulted columns only (no data migration).
- [ ] **Step 4: Run** the same command → PASS; also `python manage.py makemigrations --check --dry-run` → "No changes detected".
- [ ] **Step 5: Commit** `feat(my-plants): link scans to plants; plant health and schedule fields; species care profiles`.

### Task 2: Care profile generation (AI, budget-capped, once per species)

**Files:**

- Create: `backend/apps/plant_identification/services/care_profile_service.py`
- Create task in: `backend/apps/plant_identification/tasks.py` (append)
- Modify: `backend/apps/plant_identification/constants.py` (add `CARE_PROFILE_BUDGET_CACHE_KEY = "ai_rate_limit:care_profile"`, `CARE_PROFILE_BUDGET_LIMIT = 100`, `CARE_PROFILE_ALIAS = "default"`, `CARE_PROFILE_PROMPT_TEMPLATE`, bounds `WATERING_DAYS_RANGE = (1, 60)`, `FERTILIZING_DAYS_RANGE = (7, 180)`)
- Test: `backend/apps/plant_identification/tests/test_care_profile.py`

**Interfaces:**

- Consumes: `SpeciesCareProfile` (Task 1); `generate_ai_text(prompt, *, alias, timeout)` from `apps/blog/wagtail_ai_v3_integration.py`; `AIRateLimiter.peek_budget(key, limit) -> bool`, `AIRateLimiter.consume_budget(key, limit)` from `apps/blog/services/ai_rate_limiter.py`.
- Produces:
  - `parse_care_profile(text: str) -> dict | None` — accepts a JSON object (optionally fenced) with keys `watering_days, fertilizing_days, light, temp_min_c, temp_max_c, humidity_min, humidity_max`; returns None if not JSON, `watering_days` missing/out of `WATERING_DAYS_RANGE`, or `fertilizing_days` out of range (None allowed); clamps humidity to 0–100.
  - `ensure_care_profile(species_id: int) -> None` — Celery task `generate_species_care_profile.delay(species_id)`; no-op if a profile exists or budget peek fails; on a parsed profile: create it, then call `my_plants.apply_profile_to_plants(species)` (Task 3).
  - Celery task `generate_species_care_profile(self, species_id: int)`: `max_retries=2`, retries only on provider exceptions; a parse failure logs `[ERROR]` and returns (no retry).
  - Prompt asks for indoor houseplant care, JSON only, names the species by `scientific_name` and first common name.

- [ ] **Step 1: Write failing tests**: `test_parse_accepts_fenced_json`, `test_parse_rejects_prose`, `test_parse_rejects_watering_zero_and_400` (Review Focus 5), `test_task_skips_when_profile_exists` (`generate_ai_text` not called), `test_task_skips_when_budget_exhausted`, `test_task_consumes_budget_after_success_and_saves_profile` (patch `generate_ai_text` to return `'{"watering_days": 9, "fertilizing_days": 30, "light": "Bright indirect", "temp_min_c": 18, "temp_max_c": 27, "humidity_min": 60, "humidity_max": 80}'`; assert profile `watering_days==9`, `source=="ai"`), `test_task_malformed_output_does_not_retry` (assert `self.retry` not called).
- [ ] **Step 2: Run** `pytest apps/plant_identification/tests/test_care_profile.py -v` → FAIL.
- [ ] **Step 3: Implement** the constants, `parse_care_profile`, and the task. Patchable call site: `care_profile_service.generate_ai_text`.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat(my-plants): AI care profile per species, generated once and budget-capped`.

### Task 3: `my_plants` service — create from scan, health, schedule, log, remove

**Files:**

- Create: `backend/apps/garden_calendar/services/my_plants.py`
- Modify: `backend/apps/garden_calendar/tasks.py` `_due_tasks` (add `plant__reminders_enabled=True`)
- Test: `backend/apps/garden_calendar/tests/test_my_plants_service.py`

**Interfaces:**

- Consumes: Task 1 fields; `ScanJob.result` shape from `summarize_scan_result` (`plant_name`, `scientific_name`, `diagnosis: {state: "healthy"|"found"|"unavailable", name, ...} | None`); `CareTask.mark_complete(user)`; `erase_scan(job_id, decision, from_decisions=...)` from `apps/plant_identification/scan_jobs.py`; `generate_species_care_profile` (Task 2).
- Produces (all in `my_plants.py`; each runs in `transaction.atomic()`):
  - `class PlantGone(Exception)`
  - `my_plants_queryset(user) -> QuerySet[Plant]` — `owner=user, is_active=True, garden_bed__isnull=True`.
  - `plant_from_kept_scan(job: ScanJob) -> Plant` — locks the job row; if `job.plant_id` set, returns that plant (idempotent, Review Focus 2); else get-or-create `PlantSpecies` by `scientific_name`, create Plant (`owner=job.user`, `common_name=plant_name`, `scientific_name`, `planted_date=job.created_at.date()`), link `job.plant`, call `seed_schedule(plant)`, call `apply_kept_diagnosis(plant, job)`, and `generate_species_care_profile.delay(species.id)` via `transaction.on_commit` when the species has no profile.
  - `seed_schedule(plant: Plant) -> None` — creates one pending recurring `watering` CareTask (`recurrence_interval_days = profile.watering_days` or 7, `scheduled_date = now + interval`), plus `fertilizing` when the profile has `fertilizing_days`. Never creates a duplicate pending task of the same type.
  - `apply_profile_to_plants(species: PlantSpecies) -> int` — for each active plant of that species with `schedule_edited_by_owner=False`: set pending watering/fertilizing intervals from the profile (create fertilizing if missing). Returns plants updated (Review Focus 3).
  - `apply_kept_diagnosis(plant: Plant, job: ScanJob) -> bool` — only when `job.mode == "diagnose"`, `job.status == "done"`, `job.decision == "kept"`, diagnosis state in (`healthy`, `found`): sets `health_status` (`healthy` or `fair`), `health_summary` (`""` or diagnosis name), `health_source="scan"`, `health_updated_at=now`. Returns whether health changed. Called at keep time, so a diagnosis kept after a hand change wins (Review Focus 4).
  - `set_health(plant: Plant, user, status: str) -> None` — `status in MY_PLANTS_HAND_HEALTH` else `ValueError`; `health_source="manual"`, `health_summary=""`, `health_updated_at=now`; writes `CareLog(activity_type="observation", notes=f"health:{status}")` so the health history needs no new table.
  - `set_schedule(plant: Plant, *, watering_days: int | None = None, fertilizing_days: int | None = None, reminders_enabled: bool | None = None) -> None` — updates the pending recurring task's `recurrence_interval_days` and re-dates `scheduled_date` from the last completion (or now) + new interval; `fertilizing_days=0` ends fertilizing (deletes the pending fertilizing task); any interval change sets `schedule_edited_by_owner=True`. Bounds from Task 2 ranges.
  - `log_care(plant: Plant, user, activity: Literal["watering","fertilizing"]) -> CareLog` — completes the pending task of that type via `mark_complete(user)` (so the next occurrence follows the existing rule, owner decision 2026-10-10: later of due date and completion. **Open question for the owner:** the spec says "from the logged time"; the existing rule matches it for a late watering but dates an EARLY watering from the old due date. Changing it changes todo 457's rule for the Garden screen too. Builder: keep the existing rule unless the plan is amended) and writes a `CareLog(activity_type=activity)`. With no pending task: just the log.
  - `remove_plant(plant: Plant, user) -> None` — erase each linked scan not already erased with `erase_scan(job.id, "removed", from_decisions=("kept","undecided"))`; delete pending tasks; `is_active=False`, `removed_date=today`, `removal_reason="removed_by_owner"`.
  - `link_rescan(job: ScanJob, plant: Plant) -> None` — raises `PlantGone` if `not plant.is_active`; sets `job.plant`.

- [ ] **Step 1: Write failing tests** (one per bullet, names as follows; assertions use the constraint values above):
  `test_plant_from_kept_scan_creates_plant_and_7_day_watering_when_no_profile`,
  `test_plant_from_kept_scan_is_idempotent` (two calls → one Plant, `Plant.objects.count()==1`),
  `test_plant_from_kept_scan_uses_profile_intervals` (profile 9/30 → watering 9, fertilizing 30),
  `test_profile_queues_generation_on_commit_when_missing` (`django_capture_on_commit_callbacks`),
  `test_apply_profile_skips_owner_edited_plant`,
  `test_kept_unhealthy_diagnosis_sets_fair_with_summary`,
  `test_identify_or_degraded_scan_never_changes_health`,
  `test_diagnosis_kept_after_manual_wins`,
  `test_set_health_rejects_diseased`, `test_set_health_writes_observation_log`,
  `test_set_schedule_marks_owner_edited_and_redates`,
  `test_set_schedule_fertilizing_zero_ends_fertilizing`,
  `test_log_watering_completes_task_and_writes_log` (next task exists, `CareLog.activity_type=="watering"`),
  `test_remove_plant_erases_all_linked_scans` (two kept scans → both `decision=="removed"`, photos deleted via patched `delete_scan_photos`),
  `test_removed_plant_excluded_and_reminders_stop` (`my_plants_queryset` empty; `_due_tasks(now)` excludes its task),
  `test_reminders_disabled_excluded_from_due_tasks`,
  `test_bed_plant_excluded_from_my_plants_queryset`,
  `test_link_rescan_to_removed_plant_raises`.
- [ ] **Step 2: Run** `pytest apps/garden_calendar/tests/test_my_plants_service.py -v` → FAIL.
- [ ] **Step 3: Implement** `my_plants.py` and the one-line `_due_tasks` filter.
- [ ] **Step 4: Run** the file plus `apps/garden_calendar/tests/test_care_reminders.py` → PASS.
- [ ] **Step 5: Commit** `feat(my-plants): service for plants from scans, health, schedules, care logs and removal`.

### Task 4: Scan API — re-scan a plant, keep creates or updates the plant

**Files:**

- Modify: `backend/apps/plant_identification/api/scan_views.py` (`create` ~384, `keep` ~549, `remove` ~631; serializer for job response)
- Test: `backend/apps/plant_identification/tests/test_scan_my_plants.py`

**Interfaces:**

- Consumes: `my_plants.plant_from_kept_scan`, `apply_kept_diagnosis`, `link_rescan`, `PlantGone`, `my_plants_queryset` (Task 3).
- Produces:
  - `POST scans/` accepts optional form field `plant` (Plant uuid). Must be in `my_plants_queryset(request.user)` else **404** `plant_not_found`. The job is linked at creation. Everything else (allowance, quotas, `X-Scan-Decisions`) unchanged.
  - `POST scans/{uuid}/keep/` after a successful keep (and on an idempotent re-keep): unlinked job → `plant_from_kept_scan(job)`; linked job whose plant is active → `apply_kept_diagnosis`; linked job whose plant is inactive → keep stands, no plant change. Response job JSON gains `plant: {"uuid": str, "is_active": bool} | null`.
  - `POST scans/{uuid}/remove/` on a scan linked to a plant: erases that one scan only; the plant stays. (Plant removal is Task 5.)
  - Old clients that never send `plant` and keep via Firestore still work; keep now also creates the server plant.

- [ ] **Step 1: Write failing tests**: `test_create_with_foreign_plant_404`, `test_create_with_removed_plant_404`, `test_create_links_plant`, `test_keep_unlinked_creates_plant_and_returns_uuid`, `test_double_keep_returns_same_plant` (Review Focus 2), `test_keep_linked_rescan_updates_health`, `test_keep_rescan_of_removed_plant_does_not_resurrect` (Review Focus 1: `plant.is_active is False`, `health_status` unchanged, response `plant.is_active == False`), `test_dismiss_rescan_leaves_plant_health`.
- [ ] **Step 2: Run** `pytest apps/plant_identification/tests/test_scan_my_plants.py -v` → FAIL.
- [ ] **Step 3: Implement.** Call the service inside the keep path after the decision update; keep the existing 409 semantics untouched.
- [ ] **Step 4: Run** the new file plus `test_scan_api.py test_scan_decisions.py` → PASS.
- [ ] **Step 5: Commit** `feat(my-plants): scans link to plants; keep creates the plant or updates its health`.

### Task 5: My Plants API

**Files:**

- Create: `backend/apps/garden_calendar/api/my_plants_views.py`, `backend/apps/garden_calendar/api/my_plants_serializers.py`
- Modify: `backend/apps/garden_calendar/urls.py` (`router.register(r"my-plants", MyPlantViewSet, basename="my-plants")` → `/api/v1/calendar/api/my-plants/`)
- Modify: `backend/apps/garden_calendar/constants.py` (rate strings `RATE_LIMIT_MY_PLANTS_WRITE = "60/h"`)
- Test: `backend/apps/garden_calendar/tests/test_my_plants_api.py`

**Interfaces:**

- Consumes: everything in Task 3; `SpeciesCareProfile`.
- Produces (`MyPlantViewSet(AuditActorMixin, GenericViewSet)`, lookup `uuid`, `IsAuthenticated`, queryset `my_plants_queryset(request.user)`):
  - `GET my-plants/` → `{"due_today": [{"task_uuid","plant_uuid","plant_name","task_type","scheduled_date"}], "results": [card]}` where card = `{uuid, common_name, scientific_name, photo_url, health: {status, label, source, summary, updated_at}, next_tasks: [{task_type, scheduled_date}], added_at}`; `due_today` = pending tasks with `scheduled_date <= end of today` in the user's timezone offset passed as `?utc_offset_minutes=` (reuse `parse_utc_offset`). Not paginated (one owner's plants), ordered newest first. Query count bounded: assert ≤ 6 queries for 20 plants.
  - `GET my-plants/{uuid}/` → card + `care: {watering_days, fertilizing_days, reminders_enabled, edited_by_owner, suggested: {watering_days, fertilizing_days} | null}`, `conditions: {light, temp_min_c, temp_max_c, humidity_min, humidity_max} | null` (from profile), `recent_care: [CareLog, last 10]`, `health_history: [{scan_uuid, finished_at, status, summary, source:"scan"}]` (kept linked diagnose scans, newest first) plus manual entries, `pending_rescans: [{scan_uuid, created_at}]` (linked undecided).
  - `POST my-plants/{uuid}/health/` `{status}` → 200 card; 400 for a value outside `MY_PLANTS_HAND_HEALTH`.
  - `PATCH my-plants/{uuid}/schedule/` `{watering_days?, fertilizing_days?, reminders_enabled?}` → 200 detail; 400 out of range.
  - `POST my-plants/{uuid}/log/` `{activity: "watering"|"fertilizing"}` → 201 `{log_uuid, next_scheduled_date | null}`.
  - `POST my-plants/{uuid}/remove/` → 204; idempotent 204 when already removed (lookup must include inactive own plants for this action only).
  - `PATCH my-plants/{uuid}/` `{common_name?, notes?}` → 200.
  - Other users' plants → 404. Manual health-history entries come from the `observation` CareLogs `set_health` writes.
  - OpenAPI: `@extend_schema` on every action (the cross-cutting reviewer checks this).

- [ ] **Step 1: Write failing tests**: `test_list_excludes_bed_inactive_and_foreign`, `test_list_due_today_respects_offset`, `test_list_query_count_bounded`, `test_detail_includes_conditions_from_profile`, `test_detail_conditions_null_without_profile`, `test_health_post_sets_manual_and_history_entry`, `test_health_post_rejects_diseased_400`, `test_schedule_patch_out_of_range_400`, `test_log_watering_201_returns_next_date`, `test_remove_204_and_idempotent`, `test_foreign_plant_404_on_every_action`, `test_unauthenticated_401`.
- [ ] **Step 2: Run** `pytest apps/garden_calendar/tests/test_my_plants_api.py -v` → FAIL.
- [ ] **Step 3: Implement** views and serializers; `get_permissions()` returns `super().get_permissions()`.
- [ ] **Step 4: Run** the file → PASS.
- [ ] **Step 5: Commit** `feat(my-plants): My Plants API for web and phone`.

### Task 6: Full-suite verification and PR

- [ ] **Step 1: Run** `cd backend && pytest --create-db -q` → all pass (an app-scoped run is not enough; memory: app-scoped pytest is a false green).
- [ ] **Step 2: Run** `python manage.py spectacular --validate --fail-on-warn --file /dev/null` → exit 0.
- [ ] **Step 3: Review**: bundled `/code-review` and the `code-review-orchestrator` on the branch diff (two-round budget).
- [ ] **Step 4: Push and open a draft PR** titled `feat(my-plants): slice 1 — server plant list, care profiles, My Plants API`, linking the spec.

## Not in this slice

The Firestore mirror, outbox, Firestore rules, migration command (`--dry-run`), local reminders, and all UI. Old Firestore Keep writes continue until slice 3 switches the phone.
