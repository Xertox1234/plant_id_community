# My Plants Slice 3: Phone (mirror, outbox, screens, reminders) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone's My Plants tab reads the server's Firestore mirror and writes every change as a queued outbox action. It has these screens:

- the list;
- the expanded plant card, opened with a morph;
- the Care list.

Care reminders fire as local notifications, also offline. Re-scans attach to their plant. The Garden screen and the old `identified_plants` path are retired.

**Architecture:**

- **Reading.** The list and the card read `users/{uid}/my_plants` (slice 2's mirror) with Firestore metadata, so the list opens offline as it does today.
- **Writing.** Every change is a doc in `users/{uid}/my_plants_actions`. Each action is shown at once by overlaying the pending actions on the mirror. The phone calls the slice 2 flush endpoint whenever it is online.
- **Expanded card.** A real go_router route (`/my-plants/:uuid`), so pushes and links open it directly. The morph is a `Hero` flight from the grid card plus a fade of the rest.
- **Reminders.** Local notifications are scheduled from the mirror's `next_tasks`. A phone that schedules them marks its `PushDevice`, and the server's care push skips that device. That way each due task notifies exactly once.

**Tech Stack:**

- Flutter, Riverpod 3, go_router;
- `cloud_firestore` with `fake_cloud_firestore` in tests;
- `flutter_local_notifications` 23, already a dependency and unused until now;
- `flutter_timezone`, plus `timezone` for `TZDateTime`;
- `uuid`;
- Django/DRF for the one backend task.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md`, sections "Offline (phone)", "Screens", "Morph interaction", "Mobile navigation" and "Design process".

**Builds on:**

- slice 1, #1503 (API, scan↔plant link, `POST scans/` accepts `plant`);
- slice 2, #1504 (mirror, outbox applier, flush endpoint, rules).

**Mockups (approved, build from these):** `docs/superpowers/mockups/my-plants/index.html`, frames 1–3.

## Global Constraints

- **Names.** The tab, the page title and the large title say **My Plants**. The care page title is **Care**.
- **Light mode first.** Dark is not designed. Screens must still not break in dark: they take their colors from the Canopy theme and hard-code nothing.
- **The phone never writes to `my_plants`.** Every change is an outbox doc.
- **Outbox doc shape.** Doc id = action id, a `const Uuid().v4()`. Fields: exactly `type`, `payload`, `client_ts`, where `client_ts` is a Firestore `Timestamp` of the device clock. `payload` is a map of at most 8 keys. These are the slice 2 rules; a doc of any other shape is refused by the rules.
- **Action types and payloads** (slice 2):
  - `log_care {plant, activity: "watering"|"fertilizing"}`;
  - `set_schedule {plant, watering_days?, fertilizing_days?, reminders_enabled?}`;
  - `set_health {plant, status}`, where status is one of `thriving` / `healthy` / `fair` / `struggling`;
  - `edit {plant, common_name?, notes?}`;
  - `remove {plant}`;
  - `keep_scan {scan}`.
- **Rejection reasons the phone can see:** `plant_gone`, `invalid_payload`, `unknown_type`, `scan_not_found`, `not_undecided`, `error`. Each rejection is shown once.
- **Flush endpoint:** `POST /api/v1/calendar/api/my-plants/actions/flush/` (the router sits under `calendar/api/`; an earlier draft said `/calendar/my-plants/...`, which 403s) returns 200 `{applied, rejected[]}`. A 503 `firebase_unavailable` is not an error to the user: the 5-minute sweep catches up.
- **Next watering date.** The phone never computes it; it comes from the mirror. While an action is pending, the overlay only marks the task "done, updating" and does not guess the new date (owner rule 2026-10-10: the server uses the later of the due date and the logged time).
- **Health statuses.**
  - Labels come from the mirror's `health.label`.
  - The hand-pick list is **Thriving · Healthy · Needs attention · Struggling**. "Needs attention" sends `fair`.
- **Removing a plant** asks for confirmation first. Its copy says the plant's scan photos are erased and that this cannot be undone.
- **Haptics:**
  - `HapticFeedback.lightImpact` on log care and on Keep;
  - `selectionClick` on health pick and on the steppers.
- **Reduced motion.** When `MediaQuery.disableAnimationsOf(context)` is true, the morph becomes a 150 ms fade with no Hero flight (`HeroMode(enabled: false)`).
- **Tab roots use `go`, never `push`** (`docs/rules/flutter.md`). The My Plants branch root path becomes `/my-plants`. `/collection` and `/garden` redirect to it.
- **Flutter commands run unsandboxed** (the Homebrew flutter cache). Build output and simulator recordings go on U34Bolt (`/Volumes/U34Bolt/plant_id_community/build/<worktree>/`).
- **Backend project rules:**
  - `get_permissions()` calls `super()`;
  - `@extend_schema` on changed endpoints;
  - `spectacular --validate --fail-on-warn` stays at 0;
  - `[FCM]` log prefix.
- **Design process (owner):** `crafting-ui` while building Tasks 4–7. The finished screens are checked on the simulator at 402 × 874 pt and 375 × 812 pt with the owner's real mirror data (Task 9). They are not reported done from placeholders.

## Review Focus

1. **Offline, then back online.** Water a plant, set its health and remove another, all offline. The list shows all three changes at once, with the Offline badge. After reconnecting they apply in the order they were made, and the screen settles on the server's mirror with no flicker back to the old state. (Task 3 overlay test; Task 9 device check.)
2. **A rejected action.** For example, the plant was removed on the web while the phone was offline. The overlay drops it and one SnackBar says why. It is not shown again after a restart, and the queue behind it still applies. (Task 3.)
3. **A mirror doc that is incomplete or of a newer schema.** Missing `care`, null `photo_url`, an unknown `task_type`, or `schema` > 1. The plant still renders, using defaults and placeholders. Unknown task types are skipped, and nothing throws. (Task 2.)
4. **A reminder for a plant removed or watered on another device.** The local notification is cancelled when the mirror changes, so it never fires for a gone or done task. A push tap on a gone plant opens My Plants with "This plant was removed". (Tasks 8 and 10.)
5. **Two notifications for one due task.** It never happens: a device with local reminders on is skipped by the server push. If notification permission is denied, the flag stays false and the server push still reaches that phone. (Tasks 1 and 8.)

---

## File Structure

| File | Responsibility |
|---|---|
| `backend/apps/core/models.py`, `push_devices.py`, push-devices view/serializer, `garden_calendar/tasks.py` (modify) | `PushDevice.local_care_reminders`; care push skips such devices; push data gains `plant_uuid`. |
| `lib/features/my_plants/models/my_plant.dart` (new) | `MyPlant` and its parts, parsed from a mirror doc. |
| `lib/features/my_plants/data/my_plants_repository.dart` (new) | Streams of the mirror and of the user's own action docs. |
| `lib/features/my_plants/data/my_plants_outbox.dart` (new) | Writes actions, flushes, surfaces rejections once. |
| `lib/features/my_plants/data/pending_overlay.dart` (new) | Pure function: the mirror plus pending actions gives what to show. |
| `lib/features/my_plants/providers.dart` (new) | Riverpod wiring: `myPlantsProvider`, `myPlantProvider(uuid)`, `dueCareProvider`. |
| `lib/features/my_plants/my_plants_screen.dart` (new; replaces `collection/collection_screen.dart`) | List (mockup frame 1). |
| `lib/features/my_plants/plant_screen.dart` + `widgets/…` (new) | Expanded card (frame 2) and the morph route page. |
| `lib/features/my_plants/care_list_screen.dart` (new) | Care list (frame 3). |
| `lib/features/my_plants/reminders/care_reminder_scheduler.dart` (new) | Local notifications from the mirror. |
| `lib/features/scan/scan_decisions.dart`, `scan_job_api.dart`, `scan_result_screen.dart`, `scan_screen.dart` (modify) | Keep goes through the outbox; re-scan carries `plant`. |
| `lib/core/routing/app_router.dart`, `main_shell.dart`, `features/home/home_page.dart`, `services/push_message_router_service.dart`, `services/push_registration_service.dart` (modify) | Routes, redirects, push taps, the registration flag. |
| `lib/features/garden/**`, `lib/features/collection/**`, `identified_plants` code in `services/firestore_service.dart` and their tests (delete) | Retired. |

---

### Task 1: Backend: one notification per due task

**Files:**

- Modify:
  - `backend/apps/core/models.py` (`PushDevice.local_care_reminders`, plus a migration);
  - `backend/apps/core/push_devices.py`;
  - the push-devices register serializer and view;
  - `backend/apps/garden_calendar/tasks.py`.
- Test: `backend/apps/core/tests/test_push_devices.py`, `backend/apps/garden_calendar/tests/test_care_reminders.py`

**Interfaces:**

- Produces:
  - `PushDevice.local_care_reminders = BooleanField(default=False)`.
  - `POST /push-devices/` accepts an optional `local_care_reminders: bool`. A request without it leaves the stored value unchanged.
  - `device_tokens_for_users(user_ids, *, skip_local_care: bool = False) -> dict[int, list[str]]`. With `skip_local_care=True` it leaves out every token of a device with the flag set. That includes the same token when it is also in the legacy `ForumProfile.fcm_token` column.
  - The care push data gains `"plant_uuid": str(task.plant.uuid)` next to `care_task_uuid`.

- [ ] **Step 1: Write the failing tests.**
  - `test_register_sets_local_care_flag`, and `test_register_without_flag_keeps_value`.
  - `test_skip_local_care_excludes_flagged_device_and_its_legacy_copy`: the flagged token is also stored as the legacy token, and neither is returned.
  - `test_care_push_skips_local_care_device_but_marks_sent`:
    - setup: user A has a flagged device; user B has a normal device;
    - asserts: only B's token is sent, and both tasks get `notification_sent=True`, so A's task is not retried every sweep.
  - `test_care_push_data_has_plant_uuid`.
- [ ] **Step 2:** Run `pytest apps/core/tests/test_push_devices.py apps/garden_calendar/tests/test_care_reminders.py -v`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** The care sweep calls `device_tokens_for_users(..., skip_local_care=True)`. Forum pushes are unchanged.
- [ ] **Step 4:** Run the two files plus `python manage.py spectacular --validate --fail-on-warn`. Expected: PASS, 0 warnings.
- [ ] **Step 5: Commit** `feat(push): skip care pushes for devices that remind locally`.

### Task 2: `MyPlant` model and the mirror repository

**Files:**

- Create:
  - `lib/features/my_plants/models/my_plant.dart`;
  - `lib/features/my_plants/data/my_plants_repository.dart`.
- Test:
  - `test/features/my_plants/my_plant_test.dart`;
  - `test/features/my_plants/my_plants_repository_test.dart`.

**Interfaces:**

- Produces:
  - Immutable classes with `fromMirror(Map<String, dynamic>)`. They are hand-written, no codegen.
  - `MyPlant`:
    - `uuid`, `commonName`, `scientificName`, `photoUrl?`;
    - `health` (`PlantHealth{status, label, source, summary, updatedAt?}`);
    - `nextTasks: List<NextTask{type: CareType, due: DateTime}>`;
    - `addedAt`, `notes`;
    - `care` (`CareSettings{wateringDays?, fertilizingDays?, remindersEnabled, editedByOwner, suggestedWatering?, suggestedFertilizing?}`);
    - `conditions?` (`Conditions{light, tempMinC, tempMaxC, humidityMin, humidityMax}`);
    - `recentCare: List<CareEntry{uuid, activity, notes, at}>`;
    - `healthHistory: List<HealthEntry{scanUuid?, at, status, summary, source}>`;
    - `pendingRescans: List<PendingRescan{scanUuid, createdAt}>`.
  - `enum CareType { watering, fertilizing }`. A `task_type` of any other value is skipped.
  - `class MirrorSnapshot { final List<MyPlant> plants; final bool fromCache; }`.
  - `MyPlantsRepository(FirebaseFirestore db)`:
    - `Stream<MirrorSnapshot> watchPlants(String uid)` reads `users/{uid}/my_plants` with `includeMetadataChanges: true`, ordered by `addedAt` newest first, client-side;
    - `Stream<List<ActionDoc>> watchActions(String uid)` reads the user's `my_plants_actions`, also with metadata, where `ActionDoc{id, type, payload, clientTs, status?, reason?, pendingWrite}`.

- [ ] **Step 1: Write the failing tests.**
  - `fromMirror_full_doc`: a fixture copied from the slice 2 `mirror_document` test output parses every field.
  - `fromMirror_missing_care_and_null_photo` (Review Focus 3): defaults apply and nothing throws.
  - `fromMirror_unknown_task_type_skipped`.
  - `fromMirror_newer_schema_still_parses`.
  - `watchPlants_from_fake_firestore_orders_newest_first`.
  - `watchActions_reports_status_and_reason`.
- [ ] **Step 2:** Run `flutter test test/features/my_plants/`. Expected: FAIL.
- [ ] **Step 3: Implement.** Firestore `Timestamp` and ISO strings both parse to a UTC `DateTime`; the mirror stores ISO strings.
- [ ] **Step 4:** Run the same command. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): parse the mirror on the phone`.

### Task 3: Outbox, pending overlay, flush and rejections

**Files:**

- Create:
  - `lib/features/my_plants/data/my_plants_outbox.dart`;
  - `lib/features/my_plants/data/pending_overlay.dart`;
  - `lib/features/my_plants/providers.dart`.
- Test:
  - `test/features/my_plants/pending_overlay_test.dart`;
  - `test/features/my_plants/my_plants_outbox_test.dart`.

**Interfaces:**

- Consumes: Task 2.
- Produces:
  - **`MyPlantsOutbox`**. Each method writes one action doc and then calls `flush()` without awaiting it:
    - `logCare(String plant, CareType activity)`;
    - `setSchedule(String plant, {int? wateringDays, int? fertilizingDays, bool? remindersEnabled})`;
    - `setHealth(String plant, String status)`;
    - `edit(String plant, {String? commonName, String? notes})`;
    - `remove(String plant)`;
    - `keepScan(String scan)`.
  - **`Future<void> flush()`** posts to the flush endpoint. It is a no-op while a flush is in flight. Every error is swallowed: debugPrint `[MY_PLANTS]` with the runtime type only.
  - **Flush triggers.**
    - Called on app resume (`AppLifecycleState.resumed`).
    - Called when Firestore reports the `my_plants_actions` snapshot as no longer `fromCache`, which is the reconnect signal; no new connectivity dependency.
    - Called after each write.
  - **`List<MyPlant> applyPending(List<MyPlant> mirror, List<ActionDoc> pending)`.** `pending` means actions with no `status`, in `clientTs` order.
    - `remove` hides the plant.
    - `set_health` sets the status and label, with source `"manual"`.
    - `edit` sets the name and notes.
    - `set_schedule` sets the intervals.
    - `log_care` marks that task type `awaitingServer` (a `NextTask.awaitingServer` bool) and adds a `CareEntry` dated `clientTs`.
    - `keep_scan` changes no plant.
  - **`Set<String> pendingKeptScans(List<ActionDoc>)`.** The New scans strip hides these scans.
  - **`rejectionNotices`.** It emits each rejected action once, as a `RejectionNotice{actionId, type, reason}`. Seen ids are stored in `SharedPreferences` under `my_plants_seen_rejections` (the last 200).
  - **Copy for each reason:**
    - `plant_gone`: "That plant was already removed.";
    - `not_undecided`: "That scan was already decided on another device.";
    - `scan_not_found`: "That scan is no longer available.";
    - anything else: "A change couldn't be saved. Try again.".
  - **Providers:**
    - `myPlantsProvider`: `AsyncValue<(List<MyPlant>, {bool fromCache, bool hasPending})>`;
    - `myPlantProvider(String uuid)`: `MyPlant?`;
    - `dueCareProvider`: `List<DueItem{plant, task, lateDays}>`, built from the overlaid plants;
    - `myPlantsOutboxProvider`.

- [ ] **Step 1: Write the failing tests.**
  - `overlay_applies_in_client_ts_order`: `set_health` then `remove` on the same plant hides it. Two `edit`s apply last-wins by `clientTs`.
  - `overlay_log_care_marks_awaiting_without_new_date`.
  - `overlay_ignores_processed_actions`.
  - `outbox_doc_matches_rules_shape`: with fake Firestore, the written doc has exactly the keys `type`, `payload`, `client_ts`, and `client_ts is Timestamp`. The doc id parses as a UUID.
  - `rejection_shown_once_across_restarts` (Review Focus 2): the same rejected doc in two streams, with a new notifier between them on the same prefs, gives one notice.
  - `flush_swallows_503_and_network_errors`.
  - `flush_not_reentrant`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** The flush goes through the existing authenticated API client, the one `ScanJobApi` uses.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): outbox writes with an optimistic overlay`.

### Task 4: Keep, re-scan and remove go through the server

**Files:**

- Modify:
  - `lib/features/scan/scan_decisions.dart`;
  - `lib/features/scan/scan_job_api.dart`;
  - `lib/features/scan/scan_result_screen.dart`;
  - `lib/features/scan/scan_screen.dart`;
  - the camera route in `app_router.dart`.
- Test: the existing `test/features/scan/` tests (update them), plus `scan_decisions_test.dart`.

**Interfaces:**

- Consumes: `myPlantsOutboxProvider` (Task 3).
- Produces:
  - **`ScanDecisions.keep(ScanJob job)`** calls `outbox.keepScan(job.id)`, then `invalidate(undecidedScansProvider)`. It no longer writes `identified_plants`.
  - **`ScanDecisions.dismiss`** is unchanged: an API call, since dismiss is online only.
  - **`ScanDecisions.removePlant(MyPlant plant)`** calls `outbox.remove(plant.uuid)`. It then evicts the cached photos of every `plant.healthHistory` scan uuid and every `pendingRescans` scan uuid.
  - **`ScanJobApi.create(..., {String? plantUuid})`** sends `plant` in the body when set.
  - **The camera route accepts `?plant=<uuid>`** and passes it through to `create`.
  - **`ScanJob.plantUuid`** is parsed from the job JSON's `plant` field.
  - **The scan result screen.** Its "in collection" check becomes `job.decision == kept`, and the Firestore-plants lookup goes. After Keep it `go`s to `/my-plants/<plantUuid>` when the job names one, else to `/my-plants`.
  - **The undecided-scans card** shows "Re-scan of {plant name}" when `job.plantUuid` names a mirror plant.

- [ ] **Step 1: Write the failing tests.**
  - `keep_writes_keep_scan_action_not_identified_plants`.
  - `remove_writes_remove_action_and_evicts_linked_scan_photos`.
  - `create_sends_plant_when_given`.
  - `undecided_rescan_labelled_with_plant_name`.
- [ ] **Step 2:** Run `flutter test test/features/scan/`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Delete the now-unused `savePlant` and `deletePlant` from `firestore_service.dart`. Delete `plantsStreamProvider` once `grep -rn plantsStreamProvider lib` is empty.
- [ ] **Step 4:** Run `flutter test test/features/scan/ && flutter analyze`. Expected: PASS, no issues.
- [ ] **Step 5: Commit** `feat(my-plants): keep, re-scan and remove through the server`.

### Task 5: My Plants list (mockup frame 1)

**Files:**

- Create: `lib/features/my_plants/my_plants_screen.dart`, plus `widgets/plant_grid_card.dart`, `widgets/needs_care_strip.dart` and `widgets/new_scans_strip.dart`.
- Modify:
  - `app_router.dart`: branch root `/my-plants`, plus redirects from `/collection` and `/garden`;
  - `main_shell.dart`;
  - `home_page.dart`: the Care Schedule and My Plants tiles go to `/my-plants`.
- Delete: `lib/features/collection/`, and its test once the new test covers it.
- Test: `test/features/my_plants/my_plants_screen_test.dart`

**Interfaces:**

- Consumes:
  - `myPlantsProvider`, `dueCareProvider`, `pendingKeptScans` (Task 3);
  - `undecidedScansProvider`, `ScanDecisions` (Task 4).
- Produces:
  - `PlantGridCard(plant)`. It wraps its photo in `Hero(tag: 'plant-photo-${plant.uuid}')` and its name and chip in `Hero(tag: 'plant-head-${plant.uuid}')`. Task 6 uses the same tags.

The layout is mockup frame 1, top to bottom:

1. The large title "My Plants", which scrolls away, with the existing Offline/Syncing badge. Syncing shows while there are pending actions.
2. "Search your plants". It filters by common or scientific name, case-insensitively.
3. **"Needs care today"** (`dueCareProvider`, hidden when empty).
   - A summary row: "Water N plants", the names, and "(1 day late)" where late.
   - "See all" opens `/my-plants/care`.
   - Up to 3 rows, each with a one-tap **Watered** button: `logCare(watering)` with a light haptic. The row shows "Watered ✓" while the action is pending.
4. **"Your plants"**, with a count.
   - A 2-column grid of `PlantGridCard`s.
   - Each card shows a 4:3 photo. With no photo it shows the accent tile and an "Add photo" hint, which opens the re-scan camera for that plant.
   - A next-water badge sits on the photo: "Today", "1 day late", or "In N days".
   - Then the name, the scientific name (1 line, ellipsis) and the health chip.
   - The last tile is the dashed "Scan a new plant" tile.
5. **"New scans — keep or dismiss"**, only when some scans are undecided and not pending keep. Re-scans are labelled per Task 4.
6. The empty state stays the existing one, retitled.

- [ ] **Step 1: Write the failing widget tests,** with a fake mirror of 4 plants shaped like the mockup's data.
  - `shows_needs_care_strip_with_late_label`.
  - `watered_writes_log_care_and_shows_pending`.
  - `search_filters_by_scientific_name`.
  - `badge_texts_today_late_in_days`.
  - `no_photo_card_shows_add_photo`.
  - `new_scans_hidden_when_none_or_all_pending_keep`.
  - `opens_offline_from_cache` (Review Focus 1): with `fromCache` true, the badge says "Offline" and the grid renders.
  - `text_scale_1_5_no_overflow`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement with `crafting-ui`.** Reuse the #1495 card work in `collection_screen.dart`, the summary line and the keep-or-dismiss card, by moving it rather than rewriting it.
- [ ] **Step 4:** Run `flutter test test/features/my_plants/ test/core/ && flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): the My Plants list on the mirror`.

### Task 6: Expanded plant card and the morph (mockup frame 2)

**Files:**

- Create: `lib/features/my_plants/plant_screen.dart`, plus `widgets/health_chip_picker.dart`, `widgets/schedule_stepper.dart` and `widgets/health_history_strip.dart`.
- Modify: `app_router.dart`, which adds `GoRoute(path: ':uuid')` under `/my-plants` with a `CustomTransitionPage`.
- Test: `test/features/my_plants/plant_screen_test.dart`

**Interfaces:**

- Consumes:
  - `myPlantProvider(uuid)`, `MyPlantsOutbox`, `ScanDecisions`;
  - the Hero tags from Task 5.
- Produces:
  - Route `/my-plants/:uuid`.
  - `/my-plants/care` is matched before `:uuid`, because Task 7 owns it.

**The page.**

- **Transition.** The `CustomTransitionPage` fades the body over 300 ms with `Curves.easeOutCubic`. Under reduced motion it is a 150 ms fade with Heroes off.
- **Swipe down.** A vertical drag of 120 pt or more at scroll offset 0 pops the page.

**Content, in order (frame 2):**

1. Back, and a "···" menu holding **Remove plant**.
2. The large photo, or the placeholder tile.
3. Name, scientific name, then the health chip and "· scan {date}" or "· set by you {date}". The chip opens the hand-pick sheet and sends `setHealth`.
4. The last scan's summary sentence, when there is one.
5. **Log watering** (light haptic) and **Re-scan**, which opens the camera with `?plant=`.
6. "Next care": water and fertilize, with due text, "every N days" and "last {date}" from `recentCare`.
7. "Likes" (`conditions`). Hidden when null.
8. "Health over time", newest first.
   - A pending re-scan is a dashed tile with Keep and Dismiss.
   - History entries are labelled "scan" or "you".
9. "Schedule".
   - Water every (−/+, 1–60) and fertilize every (−/+, 0–365, where 0 means "Off").
   - Each shows "Suggested N for this species" when `suggested` is set.
   - A stepper change is debounced 600 ms, then sends one `setSchedule`.
   - A reminders switch.
10. "About": name and notes. Editing saves on blur with `edit`.

**A plant that is not in the mirror** (removed, or not yet synced) shows "This plant was removed" and a button back to My Plants.

- [ ] **Step 1: Write the failing widget tests.**
  - `renders_all_sections_from_mirror`.
  - `conditions_hidden_when_null`.
  - `health_pick_sends_set_health_fair_for_needs_attention`.
  - `stepper_debounces_to_one_set_schedule`.
  - `fertilize_zero_shows_off`.
  - `remove_requires_confirm_then_sends_remove_and_pops`.
  - `pending_rescan_tile_keep_sends_keep_scan`.
  - `missing_plant_shows_removed_message` (Review Focus 4).
  - `reduced_motion_disables_hero`.
  - `text_scale_1_5_no_overflow`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement with `crafting-ui`** (the motion plan for the morph and the press states). Check `Hero` and `CustomTransitionPage` against current docs through Context7 before writing.
- [ ] **Step 4:** Run the tests and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): expanded plant card with the morph`.

### Task 7: Care list (mockup frame 3)

**Files:**

- Create: `lib/features/my_plants/care_list_screen.dart`.
- Modify: `app_router.dart` (`/my-plants/care`).
- Test: `test/features/my_plants/care_list_screen_test.dart`

**Interfaces:**

- Consumes: `myPlantsProvider`, `MyPlantsOutbox`.
- Produces: route `/my-plants/care`, which also accepts `?tab=today|upcoming|done`.

**The page.** Title "Care", with three tabs:

- **Today · N.** Groups LATE ("was due yesterday" or "N days ago") and TODAY.
- **Upcoming.** THIS WEEK, then LATER, with dates such as "Sun, Dec 21".
- **Done.** The `recentCare` entries of the last 7 days, newest first.

**Rows.**

- Tapping the box marks the task done: a light haptic, the row moves to Done, and a SnackBar offers **Undo** for 4 s.
- The `logCare` write is held until the SnackBar closes without Undo. Undo cancels it, and nothing is written.
- Tapping the plant name opens `/my-plants/<uuid>`.

- [ ] **Step 1: Write the failing tests.**
  - `groups_late_today_this_week`.
  - `check_then_undo_writes_nothing`.
  - `check_without_undo_writes_one_log_care_after_4s`.
  - `tap_plant_opens_plant_route`.
  - `empty_today_says_nothing_due`. Its copy is "Nothing needs care today."
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** A pending-undo log that is still waiting when the screen is disposed is written immediately, so leaving the page does not lose it.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): the Care list`.

### Task 8: Local care reminders

**Files:**

- Create: `lib/features/my_plants/reminders/care_reminder_scheduler.dart`.
- Modify:
  - `pubspec.yaml`: add `timezone`, at the version `flutter_local_notifications` 23 already resolves (`flutter pub deps | grep timezone`);
  - `lib/main.dart` or the app bootstrap: initialise once;
  - `lib/services/push_registration_service.dart`: send `local_care_reminders`;
  - iOS and Android notification setup, as the plugin's docs require (Android `SCHEDULE_EXACT_ALARM` is not needed, see below).
- Test: `test/features/my_plants/care_reminder_scheduler_test.dart`, using a fake `FlutterLocalNotificationsPlugin` behind an interface.

**Interfaces:**

- Consumes: `myPlantsProvider` (overlaid plants).
- Produces:
  - **`CareReminderScheduler.sync(List<MyPlant> plants)`.** Called on every mirror change, debounced 2 s.
    - It cancels every notification it owns that is not in the new set.
    - It schedules one notification per (plant, task type) whose `nextTasks` date is in the future, for plants with `remindersEnabled` and no `awaitingServer` task.
    - Each fires at that due date's local 09:00, or now + 1 min when that time has passed but the date is today.
    - Notification id: `plantUuid.hashCode ^ type.index`, masked to 31 bits.
    - Title "Time to water {name}" or "Time to fertilize {name}"; body "Tap to log it."
    - Payload `/my-plants/<uuid>`.
    - Android schedule mode: `AndroidScheduleMode.inexactAllowWhileIdle`, so there is no exact-alarm permission prompt.
  - **`bool get enabled`.** True only once notification permission is granted.
  - **`PushRegistrationService`** sends `local_care_reminders: scheduler.enabled` on each registration, and registers again when permission changes.
  - **A notification tap** `go`es to its payload route.

- [ ] **Step 1: Write the failing tests.**
  - `schedules_one_per_plant_task_at_9am_local`.
  - `removed_plant_notification_cancelled` (Review Focus 4).
  - `awaiting_server_task_not_scheduled`.
  - `reminders_disabled_plant_not_scheduled`.
  - `registration_sends_flag_false_when_permission_denied` (Review Focus 5).
  - `tap_payload_routes_to_plant`.
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** Check the `flutter_local_notifications` 23 `zonedSchedule` signature and its iOS and Android setup through Context7 first.
- [ ] **Step 4:** Run the tests, `flutter analyze`, and a debug Android build plus an iOS simulator build. All must compile. Build output goes on U34Bolt.
- [ ] **Step 5: Commit** `feat(my-plants): local care reminders, one notification per task`.

### Task 9: Retire the Garden screen, route push taps, check on device

**Files:**

- Modify:
  - `lib/services/push_message_router_service.dart`: a care tap `go`es to `/my-plants/<plant_uuid>`, falling back to `/my-plants` when `plant_uuid` is absent or not a UUID; `onCareFocus` is removed;
  - `app_router.dart`: drop the `garden` route body and keep only the redirect;
  - `main_shell.dart`: drop the `/garden` "Add plant" FAB rule.
- Delete: `lib/features/garden/**`, `test/features/garden/**`, `gardenFocusProvider`.
- Test: `test/services/push_message_router_service_test.dart` (update).

- [ ] **Step 1: Update the tests first.**
  - `care_tap_opens_plant_route`.
  - `care_tap_without_plant_uuid_opens_my_plants`.
  - `garden_path_redirects_to_my_plants`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement and delete.** `grep -rn "garden_screen\|gardenFocus\|gardenProvider\|GardenApiService" lib test` must come back empty.
- [ ] **Step 4:** Run the full suite: `flutter analyze && flutter test`. Expected: no issues; everything passes except the tests skipped by design.
- [ ] **Step 5: Device check with the owner's real data.**
  - Sign in on the iOS simulator as the owner's account, or as `simtest` with plants kept for the check. Ask the owner which. The owner's real mirror (7 plants) is the target.
  - At 402 × 874 and 375 × 812, screenshot frames 1–3.
  - Record the morph, normal and with reduced motion, into `/Volumes/U34Bolt/plant_id_community/tmp/`, then run `frames.mjs video` from `crafting-ui`.
  - Walk Review Focus 1 with airplane mode: water, set health and remove offline, then reconnect.
  - Run an accessibility pass: contrast of the chips and badges, 44 pt targets, and text scale 1.5.
  - Send the stills and the morph clip to the owner. Fix what one look shows before looking again.
- [ ] **Step 6: Commit and open a draft PR** titled `feat(my-plants): slice 3 — phone list, plant card, care list, local reminders`. Link the spec, the mockups and the device stills. Review with `/code-review low`, matching the slice 1 and 2 PRs, unless the owner sets a priority. Merge only when the owner says so.

---

## Out of this slice

- The web (slice 4).
- Retiring `UserPlant` and the old web page (slice 4).
- Dark mode.
- Deleting the `identified_plants` Firestore data. The migration copied it, and account deletion still erases it with `users/<uid>`.
