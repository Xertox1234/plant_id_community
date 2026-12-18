# My Plants Slice 2 — Firestore Mirror, Outbox, Rules, Migration — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The server keeps a per-user Firestore copy of My Plants that the phone reads offline. It applies the phone's queued actions in order, exactly once. A one-time command (dry run first) moves the owner's existing plants into My Plants.

**Architecture:** Django stays the only real list; data flows one way.

- **Mirror.** A coalesced Celery task rebuilds `users/{uid}/my_plants/{plant_uuid}` from the slice-1 detail serializer whenever a user's plants change.
- **Actions.** The phone writes `users/{uid}/my_plants_actions/{action_id}`. The server picks them up from a flush endpoint the phone calls when it comes back online, plus a 5-minute beat sweep as a backstop. It applies them through the slice-1 service functions, idempotently by action id, in client-timestamp order.
- **Rules.** Firestore rules make the mirror read-only for its owner and the actions create-and-read only.
- **Migration.** A management command moves the phone's `identified_plants`, `UserPlant` rows and Garden plants into My Plants. It runs `--dry-run` first.

**Tech Stack:**

- Django 5 / DRF, Celery + beat, Redis cache;
- `firebase-admin` Firestore (via `apps.core.firebase_config.get_firestore_client`);
- Firestore security rules with the emulator test script;
- pytest, using a mocked Firestore client in backend tests and the real emulator for rules.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md`, sections "Offline (phone): Firebase mirror + outbox", "One-time migration", "Left to the builder". It builds on slice 1, merged as #1503 (`5571195f`).

## Global Constraints

- New Firestore paths live under `users/{uid}/…`, so account deletion's `recursive_delete(users/<uid>)` keeps erasing them. `uid` is `User.firebase_uid`. A user with an empty `firebase_uid` has no mirror and no actions.
- No Cloud Functions. Everything runs in Django or Celery.
- Actions are applied **idempotently by action id, in client-timestamp order** (tie: action id).
- **Firestore rules:**
  - `my_plants`: owner-only read, no client writes.
  - `my_plants_actions`: owner-only create and read, with a shape check.
  - Owner means `isVerifiedOwner(userId)` (verified email), as in today's rules.
- Rules deploy needs an interactive `firebase login`. The plan never deploys; the owner does.
- The migration runs `--dry-run` first. The real run deletes nothing: it does not touch `identified_plants`, `UserPlant` or bed plants.
- The phone's Keep path, local reminders and the retirement of `UserPlant` and the old web page are **not** in this slice (slices 3 and 4).
- Row-lock order stays Plant → ScanJob → CareTask (`services/my_plants.py` module docstring).
- Project rules:
  - constants in each app's `constants.py`;
  - `[CELERY]`, `[FIREBASE]` and `[MY_PLANTS]` log prefixes;
  - type hints on service functions;
  - `get_permissions()` calls `super()`;
  - every new endpoint has `@extend_schema`, and `spectacular --validate --fail-on-warn` stays at 0;
  - no exception text in response bodies (`apps/core/tests/test_requests_exception_drift.py`).
- Tests use a test DB isolated from other sessions (see the SDD `env-notes.md`). Never mock the database; mock only the Firestore client.

## Review Focus

1. **The same action arrives twice** (flush and sweep race, or the phone re-sends after a timeout). It is applied once. The second pickup only cleans up the document.
2. **An action for a plant that is gone or belongs to someone else** (removed meanwhile, or a forged uuid). It is rejected with a reason and changes nothing. It never 500s, and it never blocks the actions queued behind it.
3. **Firestore is down or not configured** (`get_firestore_client()` returns None, or a write raises). The API and slice-1 writes still succeed. The mirror task logs `[FIREBASE]` and retries. The flush endpoint answers 503 `firebase_unavailable`, never 500.
4. **A burst of changes** (logging care touches CareLog, two CareTasks and the Plant). It results in one mirror rebuild per user, not one per save.
5. **A removed plant** disappears from the mirror, and its actions queued afterwards are rejected `plant_gone`.

Each line has a test in the task that owns it: 1 and 2 in Task 4, 3 in Tasks 1 and 4, 4 in Task 2, 5 in Tasks 1 and 3.

---

## File Structure

| File | Responsibility |
|---|---|
| `backend/apps/garden_calendar/services/my_plants_mirror.py` (new) | Build one plant's mirror document. Rebuild a user's whole mirror (write active, delete stale). |
| `backend/apps/garden_calendar/mirror_signals.py` (new) | Model signals that schedule a coalesced mirror rebuild. |
| `backend/apps/garden_calendar/models.py` (modify) | `MyPlantsAction` audit and idempotency row. |
| `backend/apps/garden_calendar/services/my_plants_actions.py` (new) | Validate and apply one action through the slice-1 services. Apply a batch in order. |
| `backend/apps/garden_calendar/services/my_plants_outbox.py` (new) | Read pending action docs from Firestore, run the batch, write back status, clean up. |
| `backend/apps/garden_calendar/tasks.py` (modify) | `rebuild_my_plants_mirror`, `sweep_my_plants_actions` Celery tasks. |
| `backend/apps/garden_calendar/api/my_plants_views.py` (modify) | `POST my-plants/actions/flush/`. |
| `backend/apps/plant_identification/services/scan_keep.py` (new) | `keep_scan()`, extracted from `ScanViewSet.keep`, shared with the `keep_scan` action. |
| `backend/apps/garden_calendar/management/commands/migrate_my_plants.py` (new) | One-time migration, `--dry-run`. |
| `backend/apps/garden_calendar/management/commands/rebuild_my_plants_mirror.py` (new) | Backfill or repair the mirror for one user or all users. |
| `firebase/firestore.rules`, `scripts/test_firebase_rules_emulator.py` (modify) | Rules and emulator cases. |
| `backend/apps/garden_calendar/constants.py`, `settings.py` beat schedule (modify) | Constants and the sweep schedule. |

---

### Task 1: Mirror document builder and per-user rebuild

**Files:**

- Create: `backend/apps/garden_calendar/services/my_plants_mirror.py`
- Modify: `backend/apps/garden_calendar/constants.py`
- Test: `backend/apps/garden_calendar/tests/test_my_plants_mirror.py`

**Interfaces:**

- Consumes (slice 1):
  - `my_plants_queryset(user)`, `MyPlantDetailSerializer`, `MyPlantListSerializer` (its `due_today` shape);
  - `apps.core.firebase_config.get_firestore_client()`.
- Produces:
  - `MIRROR_COLLECTION = "my_plants"`, `MIRROR_SCHEMA_VERSION = 1` (constants).
  - `mirror_document(plant: Plant) -> dict`: the `MyPlantDetailSerializer` data plus `"schema": MIRROR_SCHEMA_VERSION` and `"mirrored_at"` (ISO UTC). JSON-safe values only: strings, numbers, bools, None, lists and dicts.
  - `rebuild_user_mirror(user) -> tuple[int, int]` returns `(written, deleted)`. It writes every plant in `my_plants_queryset(user)` to `users/{uid}/my_plants/{plant.uuid}` with `set()`, and deletes every doc in that collection whose id is not an active plant's uuid. Writes go through one Firestore `batch()` committed in chunks of `MIRROR_BATCH_SIZE = 400`.
  - `MirrorUnavailable(Exception)` is raised when the client is None.
  - A user with an empty `firebase_uid` returns `(0, 0)` and touches nothing.

- [ ] **Step 1: Write the failing tests.**
  - Use a `MagicMock` Firestore client patched at `apps.garden_calendar.services.my_plants_mirror.get_firestore_client`, and make the user's `firebase_uid="uid-1"`.
  - `test_document_has_detail_fields_and_schema`: `mirror_document(plant)` has the keys `uuid`, `common_name`, `health`, `care`, `recent_care`, `health_history`, `schema == 1`, and `json.dumps(doc)` does not raise.
  - `test_rebuild_writes_active_plants_and_deletes_stale`:
    - setup: two active plants, one removed (`remove_plant`), and an existing mirror doc id `"stale-uuid"` returned by `collection(...).list_documents()`;
    - asserts: two `batch.set` calls whose refs end in each active uuid, one `batch.delete` for `stale-uuid` and the removed plant's uuid if listed, and a return of `(2, 1)`.
  - `test_rebuild_skips_user_without_firebase_uid`: with `firebase_uid=""` it returns `(0, 0)`, and `get_firestore_client` is never called.
  - `test_rebuild_raises_when_firebase_unavailable`: with the client patched to None, it raises `MirrorUnavailable` (Review Focus 3).
  - `test_bed_plant_not_mirrored`: a plant with a `garden_bed` is not written.
  - `test_rebuild_query_count_does_not_grow_with_plants`: 1 plant versus 5 plants gives the same query count. Use `CaptureQueriesContext` and compare the two counts, so the test catches an N+1 in the detail serializer. If the detail serializer is N+1, add prefetches to `my_plants_queryset` and do not loosen the test.
- [ ] **Step 2:** Run `pytest apps/garden_calendar/tests/test_my_plants_mirror.py -v`. Expected: FAIL, import error.
- [ ] **Step 3: Implement** `mirror_document` and `rebuild_user_mirror` in `my_plants_mirror.py`.
  - The serializer runs with `context={"request": None}`. Wherever it builds an absolute URL (scan photo links), fall back to `settings.API_PUBLIC_URL` and a relative path when there is no request.
  - Check `MyPlantDetailSerializer` for `request` use before changing anything, and keep its API output identical. The existing `test_my_plants_api.py` must still pass.
- [ ] **Step 4:** Run the Task 1 tests plus `apps/garden_calendar/tests/test_my_plants_api.py`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): build and rebuild the per-user Firestore mirror`.

### Task 2: Coalesced rebuild on change (signals + task + backfill command)

**Files:**

- Create: `backend/apps/garden_calendar/mirror_signals.py`, `backend/apps/garden_calendar/management/commands/rebuild_my_plants_mirror.py`
- Modify: `backend/apps/garden_calendar/tasks.py`, `backend/apps/garden_calendar/apps.py` (connect the signals in `ready()`), `constants.py`
- Test: `backend/apps/garden_calendar/tests/test_my_plants_mirror_sync.py`

**Interfaces:**

- Consumes: `rebuild_user_mirror(user)`, `MirrorUnavailable` from Task 1.
- Produces:
  - **Constants:**
    - `MIRROR_DEBOUNCE_SECONDS = 3`;
    - `MIRROR_PENDING_KEY = "my_plants:mirror:pending:{user_id}"`;
    - `MIRROR_PENDING_TTL_SECONDS = 60`.
  - **`schedule_mirror_rebuild(user_id: int) -> None`.**
    - Inside `transaction.on_commit`, it runs `cache.add(MIRROR_PENDING_KEY, 1, MIRROR_PENDING_TTL_SECONDS)`.
    - Only when the add succeeds does it call `rebuild_my_plants_mirror.apply_async(args=[user_id], countdown=MIRROR_DEBOUNCE_SECONDS)`.
    - A broker error is caught and logged with `[CELERY]`; it never fails the caller.
  - **Celery task `rebuild_my_plants_mirror(self, user_id: int)`** (bind, `max_retries=3`, `default_retry_delay=30`).
    - It deletes the pending key *first*, so a change made during the rebuild schedules another one, then calls `rebuild_user_mirror`.
    - It retries on `MirrorUnavailable` and on Firestore `GoogleAPICallError`. A missing user is a no-op.
  - **Signals** (`post_save` and `post_delete`) on `Plant`, `CareTask` and `CareLog`, plus `post_save` on `ScanJob` when `plant_id` is set. Each calls `schedule_mirror_rebuild(owner_id)`, where the owner is `plant.owner_id`, `task.plant.owner_id`, `log.plant.owner_id` or `job.user_id`.
    - Skip it when the related plant has a `garden_bed`.
    - Skip it when the owner has no `firebase_uid`, using a cheap `.values_list` lookup.
  - **Command** `rebuild_my_plants_mirror [--user <id>] [--all]` calls `rebuild_user_mirror` synchronously and prints `written/deleted` per user.

- [ ] **Step 1: Write the failing tests.** Patch `rebuild_my_plants_mirror.apply_async`, and use `django_capture_on_commit_callbacks(execute=True)`.
  - `test_log_care_schedules_one_rebuild` (Review Focus 4): `log_care(plant, user, "watering")` touches a CareLog, two CareTasks and the Plant, and `apply_async` is called exactly once with `args=[user.id]` and `countdown=3`.
  - `test_second_change_after_task_started_schedules_again`: call `schedule_mirror_rebuild`, run the task body (which clears the key), then make another change, and `apply_async` is called twice in total.
  - `test_no_rebuild_for_user_without_firebase_uid`.
  - `test_no_rebuild_for_bed_plant_change`.
  - `test_broker_error_does_not_fail_the_write`: `apply_async` raises `OperationalError`, and `log_care` still returns a log.
  - `test_task_retries_when_firebase_unavailable`: `rebuild_user_mirror` raises `MirrorUnavailable`, so `self.retry` is called. Use the existing Celery task-test style in `apps/plant_identification/tests/test_care_profile.py`.
  - `test_command_rebuilds_one_user`: `call_command("rebuild_my_plants_mirror", "--user", str(user.id))` calls `rebuild_user_mirror` once.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement** as specified. Connect the signals in `GardenCalendarConfig.ready()`.
- [ ] **Step 4:** Run the Task 2 tests plus all of `apps/garden_calendar/tests/`. Expected: PASS. No existing test may start calling Firestore: the test settings run without Firebase, and `schedule_mirror_rebuild` only enqueues.
- [ ] **Step 5: Commit** `feat(my-plants): rebuild the mirror once per burst of changes`.

### Task 3: Action model, `keep_scan` service, and the action applier

**Files:**

- Modify: `backend/apps/garden_calendar/models.py` and a new migration `0010_myplantsaction.py`, `constants.py`
- Create:
  - `backend/apps/plant_identification/services/scan_keep.py`
  - `backend/apps/garden_calendar/services/my_plants_actions.py`
- Modify: `backend/apps/plant_identification/api/scan_views.py` (`keep` calls `keep_scan`)
- Test: `backend/apps/garden_calendar/tests/test_my_plants_actions.py`, plus the existing `apps/plant_identification/tests/test_scan_decisions.py` and `test_scan_my_plants.py` (must stay green)

**Interfaces:**

- Consumes (slice 1): `set_health`, `set_schedule`, `log_care`, `edit_plant`, `remove_plant`, `PlantGone`, `my_plants_queryset`, and the input serializers `HealthInputSerializer`, `ScheduleInputSerializer`, `LogInputSerializer`, `PlantEditSerializer`.
- Produces:
  - **Model `MyPlantsAction`.** Fields:
    - `user` FK CASCADE;
    - `action_id` CharField(64);
    - `action_type` CharField(32);
    - `client_ts` DateTimeField;
    - `status` CharField(16) with choices `applied` / `rejected`;
    - `reason` CharField(64, blank);
    - `applied_at` auto_now_add.

    `UniqueConstraint(user, action_id)`. No payload is stored: the plant name and notes stay out of the audit row.
  - **Constants:**
    - `MY_PLANTS_ACTION_TYPES = ("log_care", "set_schedule", "set_health", "edit", "remove", "keep_scan")`;
    - reasons `plant_gone`, `invalid_payload`, `unknown_type`, `scan_not_found`, `not_undecided`, `already_applied`.
  - **`keep_scan(job: ScanJob) -> bool | None`** in `scan_keep.py`. It holds the body of today's `ScanViewSet.keep` transaction, unchanged:
    - plant lock;
    - conditional UPDATE;
    - `_apply_keep_to_plant`, moved into this module as `apply_keep_to_plant`.

    It returns True for a first keep, False when the scan was already kept, and None when the scan is not undecided. The view maps None to its existing 409 and is otherwise unchanged. The logged message stays `[SCAN] job=… kept by user=…`.
  - **`@dataclass(frozen=True) class ActionResult`** with fields `action_id: str`, `status: Literal["applied","rejected"]` and `reason: str = ""`.
  - **`apply_action(user, action_id: str, action_type: str, payload: dict, client_ts: datetime) -> ActionResult`.** It is idempotent:
    - If a `MyPlantsAction(user, action_id)` row exists, return its stored status and reason unchanged.
    - Otherwise, in one `transaction.atomic()`:
      - Validate the payload with the matching slice-1 input serializer, plus `plant` (a uuid string) for the plant actions, or `scan` (a uuid) for `keep_scan`.
      - Resolve the plant through `my_plants_queryset(user)`, so another user's or a removed plant reads as `plant_gone`.
      - Call the service and write the `MyPlantsAction` row.
    - Payload shapes:
      - `log_care {plant, activity}`;
      - `set_schedule {plant, watering_days?, fertilizing_days?, reminders_enabled?}`;
      - `set_health {plant, status}`;
      - `edit {plant, common_name?, notes?}`;
      - `remove {plant}`;
      - `keep_scan {scan}`, resolved through the user's own `ScanJob`s.
    - Failures write a `rejected` row with the reason:
      - a `PlantGone` from a service;
      - a serializer error;
      - an unknown type;
      - a scan that is missing or someone else's;
      - `keep_scan` returning None (`not_undecided`).
    - An `IntegrityError` on the unique constraint (a concurrent apply of the same id) reloads and returns the winner's row: `apply_action` runs the insert in a savepoint.
    - Any other exception propagates.
  - **`apply_actions(user, actions: list[dict]) -> list[ActionResult]`.** It sorts by `(client_ts, action_id)` and calls `apply_action` for each. One action's rejection never stops the rest. An unexpected exception for one action is logged with `[MY_PLANTS]` and returned as `rejected/"error"`, and the next action still runs.

- [ ] **Step 1: Write the failing tests** (real DB, no Firestore).
  - `test_log_care_action_applies_once` (Review Focus 1): calling `apply_action` twice with the same id gives one `CareLog`, a second result of `applied`, and one `MyPlantsAction` row.
  - `test_action_on_removed_plant_is_rejected_plant_gone` (Review Focus 5).
  - `test_action_on_other_users_plant_is_rejected_plant_gone` (Review Focus 2). Assert the other user's plant is unchanged.
  - `test_invalid_payload_rejected`: `set_schedule {watering_days: 0}` gives `invalid_payload`, and the interval is unchanged.
  - `test_unknown_type_rejected`.
  - `test_batch_applies_in_client_ts_order`: `edit` to name "B" at t=2 and `edit` to "A" at t=1, passed in the order [t=2, t=1], leave the final name "B".
  - `test_batch_continues_after_rejection`: a rejected action followed by a valid one gives the second `applied`.
  - `test_keep_scan_action_creates_plant`: an undecided done scan, then the `keep_scan` action, creates a plant (as `plant_from_kept_scan` does).
  - `test_keep_scan_action_on_dismissed_scan_rejected_not_undecided`.
  - The existing scan keep tests (`test_scan_decisions.py`, `test_scan_my_plants.py`) must pass unchanged. They pin the view's behaviour after the extraction.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Run `makemigrations garden_calendar` and commit the generated `0010`.
  - Move the keep body into `scan_keep.py`, keeping the lock-order docstring.
  - Write the applier.
- [ ] **Step 4:** Run the Task 3 tests, `test_scan_decisions.py`, `test_scan_my_plants.py`, `test_scan_api.py`, and `makemigrations --check --dry-run`. Expected: PASS, "No changes detected".
- [ ] **Step 5: Commit** `feat(my-plants): apply queued phone actions once, in order`.

### Task 4: Outbox pickup — Firestore reader, flush endpoint, beat sweep

**Files:**

- Create: `backend/apps/garden_calendar/services/my_plants_outbox.py`
- Modify:
  - `backend/apps/garden_calendar/api/my_plants_views.py` (a `flush` action on `MyPlantViewSet`, `detail=False`, `url_path="actions/flush"`);
  - `tasks.py`, `constants.py`;
  - `backend/plant_community_backend/settings.py` (beat entry).
- Test: `backend/apps/garden_calendar/tests/test_my_plants_outbox.py`

**Interfaces:**

- Consumes: `apply_actions`, `ActionResult` (Task 3); `get_firestore_client()`.
- Produces:
  - **Constants:**
    - `ACTIONS_COLLECTION = "my_plants_actions"`;
    - `OUTBOX_LOCK_KEY = "my_plants:outbox:lock:{user_id}"`, `OUTBOX_LOCK_SECONDS = 120`;
    - `OUTBOX_SWEEP_MINUTES = 5`;
    - `REJECTED_ACTION_KEEP_DAYS = 7`;
    - `RATE_LIMIT_MY_PLANTS_FLUSH = "30/m"`.
  - **`process_user_outbox(user) -> list[ActionResult]`.**
    - It returns `[]` when the user has no `firebase_uid`, and raises `OutboxUnavailable` when the client is None.
    - It takes the `cache.add` per-user lock and returns `[]` when the lock is held. The lock is released in `finally`.
    - It reads `users/{uid}/my_plants_actions` docs that have no `status` field, plus rejected docs older than `REJECTED_ACTION_KEEP_DAYS`.
    - **Doc fields as the phone writes them:**
      - `type`: str;
      - `payload`: map;
      - `client_ts`: Firestore timestamp, converted to an aware datetime.

      The doc id is the action id.
    - It calls `apply_actions`. Then, per result:
      - `applied`: delete the doc;
      - `rejected`: `update({"status": "rejected", "reason": r.reason, "processed_at": SERVER_TIMESTAMP})`.
    - It deletes the old rejected docs.
    - A doc with a missing or ill-typed field is applied as `invalid_payload`, so it is still recorded and marked.
  - **`POST /api/v1/calendar/my-plants/actions/flush/`** (owner, authenticated).
    - It returns 200 `{"applied": int, "rejected": [{"action_id", "reason"}]}`.
    - It returns 503 `firebase_unavailable` (error envelope) on `OutboxUnavailable`.
    - It is rate-limited with `RATE_LIMIT_MY_PLANTS_FLUSH` through `apps.core.ratelimit`, like the slice-1 writes.
    - It has `@extend_schema`.
  - **Celery task `sweep_my_plants_actions()`.** It processes every user with a non-empty `firebase_uid` who has at least one `garden_calendar.Plant` or one kept `ScanJob`, catches and logs `[CELERY]` per user, and returns the count processed. The beat entry is every `OUTBOX_SWEEP_MINUTES`.

- [ ] **Step 1: Write the failing tests.** Fake the collection with `MagicMock` docs (`.id`, `.to_dict()`, `.reference`). `client_ts` is a `datetime` with tzinfo, as `firebase-admin` returns `DatetimeWithNanoseconds`, a datetime subclass.
  - `test_applied_docs_deleted_rejected_docs_marked`.
  - `test_flush_and_sweep_same_doc_applies_once` (Review Focus 1): call `process_user_outbox` twice on the same unchanged fake docs. There is one `CareLog`; the second pass only deletes.
  - `test_lock_held_returns_empty`.
  - `test_malformed_doc_rejected_invalid_payload` covers a missing `payload` and a `client_ts` that is a string.
  - `test_old_rejected_docs_cleaned`.
  - `test_flush_endpoint_200_shape`.
  - `test_flush_endpoint_503_when_firebase_unavailable` (Review Focus 3): body code `firebase_unavailable`, no exception text.
  - `test_flush_requires_auth` gives 401.
  - `test_sweep_continues_after_one_user_fails`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Add the beat entry next to `send_due_care_task_reminders` in `settings.py`.
- [ ] **Step 4:** Run the Task 4 tests, `apps/garden_calendar/tests/`, `apps/core/tests/test_requests_exception_drift.py` and `manage.py spectacular --validate --fail-on-warn --file /dev/null`. Expected: PASS, exit 0.
- [ ] **Step 5: Commit** `feat(my-plants): pick up phone actions on flush and every 5 minutes`.

### Task 5: Firestore rules and emulator tests

**Files:**

- Modify: `firebase/firestore.rules`, `scripts/test_firebase_rules_emulator.py`

**Interfaces:**

- Consumes: the paths and doc fields from Tasks 1 and 4.
- Produces:
  - `match /users/{userId}/my_plants/{plantId}`: `allow read: if isVerifiedOwner(userId); allow write: if false;`
  - `match /users/{userId}/my_plants_actions/{actionId}`: `allow read: if isVerifiedOwner(userId);` and `allow create: if isVerifiedOwner(userId) && validAction();`; `update` and `delete` are false.
  - **`validAction()`:**
    - `request.resource.data.keys().hasOnly(['type','payload','client_ts'])`;
    - `&& request.resource.data.keys().hasAll(['type','payload','client_ts'])`;
    - `&& request.resource.data.type in ['log_care','set_schedule','set_health','edit','remove','keep_scan']`;
    - `&& request.resource.data.payload is map && request.resource.data.payload.size() <= 8`;
    - `&& request.resource.data.client_ts is timestamp`;
    - `&& actionId.size() <= 64`.
  - The catch-all deny comment is updated to name the two new paths.

- [ ] **Step 1: Add the emulator cases** in the script's existing style:
  - the owner can read `my_plants`, and cannot create, update or delete there;
  - another verified user cannot read;
  - an unverified owner cannot read;
  - the owner can create a valid action;
  - creation is rejected for an extra `status` field, an unknown type, a string `client_ts`, a non-map payload, or an over-long id;
  - the owner cannot update or delete an action;
  - another user cannot create under the owner's path.
- [ ] **Step 2:** Run `firebase emulators:exec --only firestore,storage --project demo-rules "python3 scripts/test_firebase_rules_emulator.py"`.
  - Expected: FAIL on the new cases before the rules change.
  - If the Firebase CLI or Java is not installed, report it and stop at the rules diff. Do not install anything.
- [ ] **Step 3:** Write the rules.
- [ ] **Step 4:** Rerun. Expected: every case passes. Do not deploy.
- [ ] **Step 5: Commit** `feat(my-plants): Firestore rules for the mirror and the action outbox`.

### Task 6: One-time migration command (`--dry-run` first)

**Files:**

- Create:
  - `backend/apps/garden_calendar/management/commands/migrate_my_plants.py`
  - `backend/apps/garden_calendar/services/my_plants_migration.py` (the logic, so it is testable without the command layer)
- Test: `backend/apps/garden_calendar/tests/test_my_plants_migration.py`

**Interfaces:**

- Consumes:
  - `plant_from_kept_scan(job)` and `seed_schedule(plant)` (slice 1);
  - the species lookup it uses (`scientific_name__iexact`);
  - `get_firestore_client()`;
  - `UserPlant`, `ScanJob`;
  - `schedule_mirror_rebuild` (Task 2).
- Produces:
  - `@dataclass Candidate` with fields `source: Literal["firestore","user_plant"]`, `source_id: str`, `common_name: str`, `scientific_name: str`, `notes: str` and `scan_id: str | None`.
  - **`dedup_key(common_name: str, scientific_name: str) -> tuple[str, str]`.**
    - Casefold and collapse whitespace in both.
    - Drop a cultivar in single or curly quotes from the scientific name, so `‘Marble Queen’` and `'Marble Queen'` match.
  - **`plan_user(user) -> MigrationPlan`** with lists `create`, `link_scan`, `merge_skip` and `hidden_bed`.
    - **Existing plants:** existing My Plants plants (`my_plants_queryset`, which includes Garden plants with no bed) supply the taken keys.
    - **Phone plants:** Firestore candidates come from `users/{uid}/identified_plants`, with fields `id`, `name`, `scientificName`, `description`; the doc id is a scan uuid.
      - If a `ScanJob` with that uuid belongs to the user, is `decision="kept"` and has `plant_id` None, the candidate goes to `link_scan`.
      - Otherwise it goes to `create`.
    - **Web plants:** `UserPlant` candidates have `nickname` or `species.common_name` as the name and `species.scientific_name` as the scientific name.
    - **Duplicates:** a candidate whose key is already taken, by an existing plant or by an earlier candidate, goes to `merge_skip` and names the winner. Existing plants win, then Firestore, then `UserPlant` (Garden's hand-set schedule wins, per the spec).
    - **Bed plants:** bed plants are listed in `hidden_bed` and never touched.
  - **`apply_plan(user, plan) -> dict`.**
    - In one transaction per user:
      - `link_scan` goes through `plant_from_kept_scan(job)`;
      - `create` builds a `Plant(owner, common_name, scientific_name, notes, planted_date=today)` with the species looked up the same way, then `seed_schedule(plant)`.
    - It then calls `schedule_mirror_rebuild(user.id)`.
    - It returns counts. Running it twice creates nothing the second time, because every key is then taken.
  - **Command** `migrate_my_plants [--dry-run] [--user <id>]`.
    - It prints per user: each plant to create (with source), each scan link, each merge (`"<candidate> → existing <name>"`) and each hidden bed plant.
    - `--dry-run` writes nothing, which is asserted by a test. Without `--dry-run` the command runs the same plan.
    - Photos are **not** copied. The output says so per plant that had an `imageUrl`.

- [ ] **Step 1: Write the failing tests.** Fake the Firestore `identified_plants` stream with `MagicMock` docs.
  - `test_dedup_key_ignores_case_space_and_cultivar_quotes`.
  - `test_firestore_plant_with_kept_scan_links_scan`.
  - `test_firestore_plant_without_scan_created_with_schedule`: the plant exists with a pending watering task.
  - `test_duplicate_of_garden_plant_is_merge_skip_and_garden_schedule_kept`.
  - `test_user_plant_duplicate_of_firestore_plant_skipped`.
  - `test_bed_plant_listed_hidden_not_touched`.
  - `test_dry_run_writes_nothing`: `Plant.objects.count()` and the `CareTask` count are unchanged, the output lists each section, and `schedule_mirror_rebuild` is not called.
  - `test_second_real_run_creates_nothing`.
  - `test_user_without_firebase_uid_uses_user_plants_only`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the Task 6 tests and all of `apps/garden_calendar/tests/`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): one-time migration into My Plants, dry run first`.

---

## Finishing (after Task 6)

- Run the full backend suite with test-DB isolation, then `makemigrations --check --dry-run`, `spectacular --validate --fail-on-warn`, and `mypy` on the changed sources.
- Open a draft PR. Its body tells the owner:
  1. Deploy the Firestore rules with `firebase deploy --only firestore:rules`, which needs his `firebase login`.
  2. After deploy, run `python manage.py migrate_my_plants --dry-run` on prod and read the output before any real run. That is prod access, so it is his step or needs his OK.
  3. Run `rebuild_my_plants_mirror --all` once, after the real migration.
- Nothing in this slice changes the phone. Until slice 3 the mirror is written but not read, and actions only arrive once the phone writes them.
