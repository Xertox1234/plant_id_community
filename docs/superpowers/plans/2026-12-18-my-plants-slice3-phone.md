# My Plants Slice 3 — Phone: List, Expanded Card, Morph, Care List, Reminders — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone's My Plants tab reads the server's Firestore mirror and writes care actions to the outbox, so it works offline. It gains the expanded plant card (reached by a card morph), the Care list, re-scans and local reminders, and the Garden screen's entry points move to My Plants.

**Architecture:**

- **Read:** a Riverpod stream of `users/{uid}/my_plants`, the mirror slice 2 writes. Its metadata drives the existing Offline/Syncing badge.
- **Write:** every change is an action doc in `users/{uid}/my_plants_actions/{uuid}`, written fire-and-forget (Firestore queues it offline). After writing, the phone asks the server to apply the queue with `POST /calendar/api/my-plants/actions/flush/`. The 5-minute server sweep is the backstop.
- **Show offline changes at once:** a pure function lays the phone's pending actions over the mirror.
- **Reminders:** local notifications are scheduled from the mirror. The device then tells the server not to push care reminders to it as well.
- **Scans:** new scans, re-scans, keep and dismiss still use the scan API.

**Tech Stack:**

- Flutter;
- Riverpod 3.5 with `riverpod_generator` (generated files are committed);
- go_router 18;
- cloud_firestore 7.2, with `fake_cloud_firestore` in tests;
- `flutter_local_notifications` 23 (already a dependency, not used yet), `timezone`, and `flutter_timezone` 5;
- Django for one small backend change.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md`, sections "Offline (phone)", "Screens", "Morph interaction", "Mobile navigation", "Design process". Approved mockups: `docs/superpowers/mockups/my-plants/` (`index.html`, `my-plants-mockups.png`, screens 1–3). The plan builds on slices 1 (#1503) and 2 (#1504), both merged. Slice 2's prod steps are done: the rules are deployed, the migration has run and the mirror is rebuilt.

## Global Constraints

- **Paths and contract** (from slice 2, already deployed, do not change):
  - The mirror is `users/{uid}/my_plants/{plant_uuid}`, with doc fields exactly those of `MyPlantDetailSerializer` plus `schema` (1) and `mirrored_at` (ISO UTC). Dates are ISO strings.
  - The outbox is `users/{uid}/my_plants_actions/{action_id}`. Each doc has exactly `type`, `payload` (a map of at most 8 keys) and `client_ts` (a Firestore `Timestamp`, never a string). The action id is at most 64 characters (use a uuid v4).
  - Action types and payloads: `log_care {plant, activity: watering|fertilizing}`, `set_schedule {plant, watering_days?, fertilizing_days?, reminders_enabled?}`, `set_health {plant, status: thriving|healthy|fair|struggling}`, `edit {plant, common_name?, notes?}`, `remove {plant}`, `keep_scan {scan}`.
  - The server deletes a doc once it is applied. A rejected doc stays with `status: "rejected"` and a `reason`, and the server deletes it after 7 days. The phone can never update or delete a doc.
- **Flush URL:** the phone calls `post('/calendar/api/my-plants/actions/flush/')`, because `ApiService.baseUrl` already ends in `/api/v1`. Not `/calendar/my-plants/…`.
- **Limits:**
  - watering days 1–60;
  - fertilizing days 0 (stop feeding) or 7–180;
  - common name at most 200 characters, notes at most 5000.

  These are the server's `WATERING_DAYS_RANGE` and `FERTILIZING_DAYS_RANGE` and `PlantEditSerializer`. Put them in one Dart constants file, citing those names.
- **Health labels:** thriving → "Thriving", healthy → "Healthy", fair → "Needs attention", struggling → "Struggling". Show `health.label` from the mirror. Use this map only for pending overlays.
- **Naming:**
  - The tab and title say **My Plants**.
  - Tabs stay Home · My Plants · Forum · Profile. The mockup's "Scan" tab is not built; the shell FAB stays.
  - The phone routes are `/my-plants/:uuid` (the expanded card) and `/my-plants/care` (the Care list). The tab stays `/collection`.
- **Light mode first.** Build with Canopy tokens (`GreenThumbExtension`, `AppSpacing`, `AppTypography`). No raw hex colours.
- **No writes to `users/{uid}/identified_plants` any more,** and no reads of it from My Plants. Its existing docs are left in place, not deleted.
- **Private photos:**
  - Load private photos with `ApiImage`. It sends the bearer token only to the API host.
  - A mirror `photo_url` that is a bare path (dev, where `API_PUBLIC_URL` is unset) is resolved against the origin of `ApiService.baseUrl`.
  - After a remove, evict the plant's scan photos with the existing per-job eviction in `api_image.dart`.
- **Project rules:**
  - Write hand fakes, not mockito.
  - Run `dart run build_runner build --delete-conflicting-outputs` and commit what it generates. CI fails on a diff.
  - `flutter analyze` must report 0 issues.
  - Every tappable control is at least 44×44 with a semantics label, and text scales to 200 % without overflow (`docs/rules/flutter.md`, `plant_community_mobile/docs/patterns/flutter-ui-design.md`).
- **Design process (owner):**
  - Use the `crafting-ui` skill while building each screen.
  - A screen is done only after a simulator render on a 375-pt device with the owner's real plants. Compare it with the mockup and walk the owner's whole list.
  - Add haptics on Watered, Log, Keep and the done box.

## Review Focus

1. **An action is written while offline and the app is killed, or the phone stays offline for days.** It is still applied when the phone comes back: Firestore's persisted queue sends it and the next flush or sweep applies it. Nothing is held only in memory past the 4-second undo window, and the window commits immediately when the app goes to the background. *(Task 2: `test_pending_commit_flushed_on_pause`.)*
2. **The gap between "applied" and "mirror rebuilt".** The server deletes the action doc about 3 s before the rebuilt mirror arrives. During that gap the change must not flicker back. An applied action keeps its overlay until that plant's mirror doc changes its `mirrored_at` from the value it had when the action doc disappeared, or the plant's doc is deleted. That compares server time with server time, so a wrong phone clock cannot make the overlay stick. A write the rules refuse also makes the doc vanish locally; the `set()` error must drop that overlay and show a notice, not read as "applied". *(Task 2: `overlay kept until that plant's mirror changes`, `rules-refused write drops overlay with notice`.)*
3. **A rejected action** (plant removed on the web, or a bad value). Its overlay drops, the mirror's truth shows, and a one-time notice names the reason in plain words. That notice is never shown again after a restart. *(Task 2: `rejection shown once`.)*
4. **Double or missing notification.** A device that has scheduled local reminders up to some date must not also get the server's care push for watering or fertilizing due by that date. It must still get the push for anything later than that date, or of another type. A device that has scheduled nothing (permission denied, or an old build) gets every push. *(Task 1 backend tests, Task 8 `reports horizon only when permission granted`.)*
5. **Time zones and the day boundary.** Whether a task is "Today", "1 day late" or "In 3 days" is decided by the phone's local calendar date, not by UTC or by 24-hour spans. A task due at 23:30 local is "Today" and becomes "1 day late" just after midnight. *(Task 2: `dueLabel` tests across midnight with a non-UTC offset.)*

---

## File Structure

| File | Responsibility |
|---|---|
| `backend/apps/core/models.py`, migration, `apps/core/api/push_devices.py`, `apps/core/push_devices.py`, `apps/garden_calendar/tasks.py` (modify) | `PushDevice.local_care_until`; care pushes skip what a device reminds about locally |
| `lib/features/my_plants/models/my_plant.dart` (new) | `MyPlant` and its parts, parsed from a mirror doc; `dueLabel` / day maths |
| `lib/features/my_plants/my_plants_constants.dart` (new) | Limits, labels, undo window, reminder caps |
| `lib/features/my_plants/data/my_plants_mirror.dart` (new) | `myPlantsMirrorProvider(uid)` stream + metadata |
| `lib/features/my_plants/data/my_plants_outbox.dart` (new) | `MyPlantsOutbox`: build/write action docs, undo window, flush call, lifecycle commit |
| `lib/features/my_plants/data/pending_actions.dart` (new) | Stream of own action docs; `overlay()` pure function; applied-gap bookkeeping; rejection notices |
| `lib/features/my_plants/data/my_plants_view.dart` (new) | `myPlantsViewProvider`: mirror + overlay → what screens render; due groups |
| `lib/features/my_plants/screens/my_plants_screen.dart` (new, replaces `collection_screen.dart`) | The tab: title, search, Needs care today, grid, New scans |
| `lib/features/my_plants/screens/plant_screen.dart` (new) | Expanded card |
| `lib/features/my_plants/screens/care_list_screen.dart` (new) | Today / Upcoming / Done |
| `lib/features/my_plants/widgets/` (new) | `PlantTile`, `DueRow`, `HealthChip`, `HealthSheet`, `IntervalStepper`, `HealthHistoryStrip`, `CardMorphPage` |
| `lib/features/my_plants/reminders/care_reminder_scheduler.dart` (new) | Local notifications from the mirror |
| `lib/features/scan/…` (modify) | `plant` on create; `ScanJob.plant`; Keep without `identified_plants`; re-scan return |
| `lib/core/routing/app_router.dart`, `lib/services/push_message_router_service.dart`, `lib/services/push_registration_service.dart`, `lib/features/home/home_page.dart` (modify) | Routes, push/notification tap routing, local flag, Home card |
| `lib/features/garden/` (modify) | Kept for other task types; focus provider removed |

---

### Task 1: Backend — devices with local reminders get no care push

**Files:**

- Modify: `backend/apps/core/models.py` (`PushDevice`), a new `backend/apps/core/migrations/00NN_pushdevice_local_care_until.py`, `backend/apps/core/api/push_devices.py` (register serializer), `backend/apps/core/push_devices.py`, `backend/apps/garden_calendar/tasks.py` (`_push_to_owners`)
- Test: `backend/apps/core/tests/test_push_devices.py`, `backend/apps/garden_calendar/tests/test_care_reminder_local_devices.py` (new)

**Interfaces:**

- Produces:
  - `PushDevice.local_care_until = DateTimeField(null=True, blank=True)`: the device has scheduled local watering and fertilizing reminders for every such task due up to this time.
  - The register endpoint accepts an optional `local_care_until: datetime | null`. Omitted, the row keeps its value; `null` clears it.
  - `care_tokens_for_users(user_ids, tasks_by_owner: dict[int, list[dict]]) -> dict[int, list[str]]` in `apps/core/push_devices.py`. It starts from `device_tokens_for_users` and leaves out a device when **every** claimed task of that owner is `watering` or `fertilizing` with `scheduled_date <= local_care_until`. It also leaves out the legacy `ForumProfile.fcm_token` when it equals an excluded device's token. `device_tokens_for_users` itself is unchanged (forum pushes).
  - The care sweep uses `care_tokens_for_users`. An owner left with no tokens gets nothing pushed, and the claim stands: it counts as `suppressed`, not as a failure, so it is not retried.

- [ ] **Step 1: Write the failing tests.**
  - `test_register_sets_local_care_until`, `test_register_without_field_keeps_value`, `test_register_null_clears`.
  - `test_care_tokens_exclude_device_covering_all_tasks`: one local device covering the due watering task and one plain device give only the plain token.
  - `test_care_tokens_keep_device_for_task_past_horizon`: a watering task after `local_care_until` keeps the local device.
  - `test_care_tokens_keep_device_for_other_task_type`: a `pruning` task keeps the local device.
  - `test_care_tokens_exclude_legacy_duplicate_of_local_device`.
  - `test_forum_tokens_unchanged`: `device_tokens_for_users` still returns both.
  - `test_sweep_skips_local_only_owner_without_retry`: no `send_fcm_message` call, the task stays `notification_sent=True`, and the outcome is suppressed.
- [ ] **Step 2:** Run `pytest apps/core/tests/test_push_devices.py apps/garden_calendar/tests/test_care_reminder_local_devices.py -v`. Expected: FAIL.
- [ ] **Step 3: Implement.** Run `makemigrations core` and commit the migration. Add `@extend_schema` for the new request field.
- [ ] **Step 4:** Run those tests, the existing care-reminder tests in `apps/garden_calendar/tests/`, `makemigrations --check --dry-run`, `spectacular --validate --fail-on-warn --file /dev/null` and `mypy` on the changed files. Expected: PASS, exit 0.
- [ ] **Step 5: Commit** `feat(push): no care push for tasks a device reminds about locally`.

### Task 2: Phone data layer — model, mirror stream, outbox, overlay

**Files:**

- Create:
  - `lib/features/my_plants/models/my_plant.dart`
  - `lib/features/my_plants/my_plants_constants.dart`
  - `lib/features/my_plants/data/{my_plants_mirror,my_plants_outbox,pending_actions,my_plants_view}.dart`, plus their generated `.g.dart` files
- Test: `test/features/my_plants/{my_plant_test,outbox_test,overlay_test,view_test}.dart`, using `FakeFirebaseFirestore` through the `firebaseFirestoreProvider` override and a `RecordingApiService` for flush (copy the garden test-support pattern)

**Interfaces:**

- **Model (`my_plant.dart`):**
  - `MyPlant` holds:
    - `uuid`, `commonName`, `scientificName`, `photoUrl?`;
    - `health` (`MyPlantHealth {status, label, source, summary, updatedAt?}`);
    - `nextTasks` (`List<NextTask {taskType, scheduledDate}>`);
    - `addedAt`, `notes`;
    - `care` (`CareSettings {wateringDays?, fertilizingDays?, remindersEnabled, editedByOwner, suggested?}`);
    - `conditions?` (`Conditions {light, tempMinC?, tempMaxC?, humidityMin?, humidityMax?}`);
    - `recentCare` (`List<CareEntry {uuid, activityType, notes, logDate}>`);
    - `healthHistory` (`List<HealthEntry {scanUuid?, at?, status, summary, source}>`);
    - `pendingRescans` (`List<PendingRescan {scanUuid, createdAt}>`);
    - `mirroredAt`.
  - `MyPlant.fromMirror(String id, Map<String, dynamic>) -> MyPlant`. It tolerates missing optional keys and a `schema` other than 1, which it logs and parses anyway.
  - `MyPlant copyWith(...)`.
- **Day maths:**
  - `int daysUntil(DateTime due, DateTime now)` compares local calendar dates.
  - `String dueLabel(DateTime due, DateTime now)` returns "Today", "1 day late", "N days late", "Tomorrow" or "In N days".
  - `DateTime nextAfterLog(DateTime loggedAt, int intervalDays)` is the logged time plus the interval (the server's rule; changed 2026-12-19 from the later of due and logged time).
- **Mirror (`my_plants_mirror.dart`):**
  - `@riverpod Stream<MirrorSnapshot> myPlantsMirror(Ref, String uid)` reads `users/{uid}/my_plants` with `snapshots(includeMetadataChanges: true)`.
  - `MirrorSnapshot` holds `plants`, `isFromCache` and `hasPendingWrites`.
  - Make sure the persistence settings are applied by reading `firestoreServiceProvider` first, as `plantsStreamProvider` does today.
- **Actions:**
  - `sealed class PlantAction` with `LogCare`, `SetSchedule`, `SetHealth`, `EditPlant`, `RemovePlant` and `KeepScan`.
  - `PlantAction.type` gives the action type string, and `PlantAction.payload()` returns `Map<String, Object>` with only the keys that are set.
- **Outbox (`my_plants_outbox.dart`):** `class MyPlantsOutbox` with:
  - `String send(PlantAction a, {Duration undoWindow = Duration.zero})` returns the action id. With a zero window it writes now. Otherwise it holds the action in memory and writes when the window ends.
  - `bool undo(String actionId)` returns true when the action was still held.
  - `Future<void> commitHeld()` writes every held action now.
  - `Future<void> flush()` calls POST flush once at a time, coalescing calls within 2 s. It ignores `ApiException.connectivity` and 503, and on success invalidates nothing, because the mirror updates itself.
  - The write is `doc(id).set({'type', 'payload', 'client_ts': Timestamp.now()})`. The UI never awaits it, because offline it completes only when the server acks. **Flush is chained on that ack**: `set(...).then((_) => flush())`, so the server is never asked before the doc has landed, and a write queued offline flushes itself on reconnect. A `set()` error (a write the rules refuse) is logged, drops that action's overlay, and adds the notice "That change couldn't be saved." (Review Focus 2).
  - `myPlantsOutboxProvider` (keepAlive). It listens to `AppLifecycleState.paused`, calling `commitHeld()`, and to `resumed`, calling `flush()`. It also calls `flush()` when the mirror snapshot changes from `isFromCache: true` to false.
- **Pending actions (`pending_actions.dart`):**
  - `@riverpod Stream<List<ActionDoc>> myPlantsActions(Ref, String uid)` returns the own outbox docs with metadata. `ActionDoc` holds `id`, `type`, `payload`, `clientTs`, `status?` and `reason?`.
  - `List<MyPlant> overlay(List<MyPlant> mirror, List<PendingOverlay> pending, DateTime now)` is a pure function that applies the actions in `(clientTs, id)` order:
    - `log_care` adds a `recentCare` entry and moves that type's next task with `nextAfterLog`;
    - `set_schedule` sets the intervals and the reminders flag, marks `editedByOwner`, and moves the next task to last-log + interval when one is known;
    - `set_health` sets the status and label, sets source to manual, and adds a history entry;
    - `edit` sets the fields;
    - `remove` drops the plant;
    - `keep_scan` drops the matching `pendingRescans` entry.
  - `PendingOverlay` is an action plus `mirroredAtWhenApplied?`. The **applied-gap** rule (Review Focus 2): when a doc that had no status disappears from the stream (and its `set()` did not fail), record that plant's current `mirroredAt` (null when the plant has no doc yet, as for `keep_scan`). Keep the overlay until that plant's mirror `mirroredAt` differs from the recorded value, or its doc is gone. As a backstop, drop it after 2 minutes, so a mirror that never rebuilds cannot pin a change forever.
  - Rejected docs (status present) produce no overlay. Each one yields `RejectionNotice {actionId, type, reason}` once. Ids already shown are kept in `SharedPreferences` under `my_plants.seen_rejections`, capped at 200.
  - Reason copy:
    - `plant_gone`: "That plant was removed, so the change wasn't saved."
    - `invalid_payload`: "That change couldn't be saved."
    - `not_undecided`: "That scan was already handled."
    - anything else: "A change couldn't be saved."
- **View (`my_plants_view.dart`):**
  - `@riverpod MyPlantsView myPlantsView(Ref)` combines `currentUserIdProvider`, the mirror, the actions and `overlay`.
  - `MyPlantsView` holds `plants` sorted by `addedAt` ascending, `dueToday` (each plant's watering or fertilizing task with `daysUntil <= 0`, oldest first), `upcoming` (1–14 days), `doneRecently` (every `recentCare` entry from the last 7 days, newest first), `isFromCache`, `syncing` (true when any held or pending action exists) and `rejections`.
  - `MyPlant? plantById(String uuid)` reads from the view.

- [ ] **Step 1: Write the failing tests.**
  - `fromMirror parses a real slice-2 doc`: build the fixture from a `MyPlantDetailSerializer` doc copied from a backend test, and include null `conditions`, empty lists and a relative `photo_url`.
  - `dueLabel across midnight`: with `TZ` simulated by constructing local `DateTime`s, 23:30 today gives "Today", 00:05 the next day gives "1 day late", +3 calendar days gives "In 3 days" (Review Focus 5).
  - `nextAfterLog late and early` covers both sides of the rule.
  - `outbox writes exact rule shape`: the fake doc has exactly the keys `type`, `payload` and `client_ts`, `client_ts is Timestamp`, and the id is 36 characters.
  - `outbox payload omits unset keys`.
  - `undo within window writes nothing`.
  - `test_pending_commit_flushed_on_pause` (Review Focus 1): `send(undoWindow: 4s)`, then a lifecycle `paused` event, writes the doc before the timer ends.
  - `flush runs after the write ack`: with a fake whose `set()` completes only when the test releases it, no POST is made before the release, and one POST to `/calendar/api/my-plants/actions/flush/` is made after it.
  - `flush coalesces and swallows connectivity`: three acked sends within 2 s give one POST, and a connectivity error does not throw.
  - `rules-refused write drops overlay with notice` (Review Focus 2).
  - `overlay log_care moves next watering`.
  - `overlay remove hides plant`.
  - `overlay kept until that plant's mirror changes` (Review Focus 2), with the phone clock set a day wrong to prove clocks are not compared.
  - `rejected action drops overlay and yields one notice`.
  - `rejection shown once` (Review Focus 3): a second provider container with the same `SharedPreferences` yields no notice.
  - `view groups due today, upcoming, done`.
- [ ] **Step 2:** Run `flutter test test/features/my_plants/`. Expected: FAIL.
- [ ] **Step 3: Implement.** Run `dart run build_runner build --delete-conflicting-outputs`.
- [ ] **Step 4:** Run `flutter test test/features/my_plants/` and `flutter analyze`. Expected: PASS, 0 issues.
- [ ] **Step 5: Commit** `feat(my-plants): phone reads the mirror and queues actions`.

### Task 3: My Plants tab on the mirror (screen 1) and Keep without `identified_plants`

**Files:**

- Create: `lib/features/my_plants/screens/my_plants_screen.dart`, and `lib/features/my_plants/widgets/{plant_tile,due_row,sync_badge}.dart` (move `_SyncBadge` here)
- Modify:
  - `lib/core/routing/app_router.dart`: `/collection` builds `MyPlantsScreen`;
  - `lib/features/scan/scan_decisions.dart`: `keep` drops `savePlant`, and on `ApiException.connectivity` it sends `KeepScan` through the outbox and returns normally; `removePlant` is deleted;
  - `lib/features/scan/scan_job_api.dart`: `ScanJob.plant` is `ScanPlantRef? {uuid, isActive}`, parsed from the serializer's `plant`.
- Delete: `lib/features/collection/collection_screen.dart` and its test, once the new tests cover its cases (undecided cards, the countdown, the sign-in gate, the `permission-denied` copy, text scale).
- Test: `test/features/my_plants/my_plants_screen_test.dart`, and update `test/features/scan/scan_decisions_test.dart` (or the file that covers `keep`)

**Interfaces:**

- Consumes: `myPlantsViewProvider`, `myPlantsOutboxProvider`, `undecidedScansProvider`, `scanDecisionsProvider`, `ApiImage`, `ShortScanCard`, `_DashedBorderPainter`. Make the painter public as `DashedBorderPainter` in `short_scan_card.dart`.
- Produces:
  - `MyPlantsScreen({DateTime Function()? now})`.
  - `PlantTile({required MyPlant plant, required VoidCallback onOpen, GlobalKey? morphKey})`, where `morphKey` is the key Task 5 reads the card's rect from.
  - `DueRow({required MyPlant plant, required NextTask task, required VoidCallback onDone})`.
- **Layout, top to bottom, as in mockup 1:**
  1. A large title, "My Plants".
  2. A search field that filters the grid on the common or scientific name, case-insensitively.
  3. **Needs care today**, shown only when `dueToday` is not empty. It has a dark summary card ("Water N plants" with the names and the late count, plus a "Fertilize" line when any is due) that pushes `/my-plants/care`. Below it is one `DueRow` per due task, whose "Watered" / "Fed" button sends `LogCare` with `undoWindow: 4s`, gives a haptic, and shows a snackbar with Undo.
  4. **Your plants** and its count, then a 2-column grid of `PlantTile`. Each tile has:
     - a 4:3 photo, or a coloured placeholder chosen by a stable hash of the uuid from the Canopy ramp;
     - the watering badge `dueLabel`, coloured for late;
     - the name;
     - the scientific name in italics;
     - the health dot and label;
     - then the dashed "Scan a new plant" tile, which pushes `/camera`.
  5. **New scans**, shown only when undecided scans exist. A scan whose `plant` is set is titled "Re-scan of {plant name}", and keeping it adds it to that plant.
- The sync badge and the sign-in and verify-email states are as today. Pull-to-refresh invalidates `undecidedScansProvider` and calls `outbox.flush()`.
- The "Add photo" chip in the mockup is **not** built. There is no upload path that updates the mirror; see the owner question at the end.

- [ ] **Step 1: Write the failing widget tests**, using a fake mirror built with `FakeFirebaseFirestore` docs and the `now` clock:
  - the grid shows every mirror plant;
  - search filters;
  - Needs care today lists exactly the due plants, with the "1 day late" copy;
  - Watered sends `log_care` after the undo window, and Undo sends nothing;
  - a re-scan undecided card reads "Re-scan of Monstera";
  - removing a plant through an overlay hides its tile;
  - the cases moved from the old collection test;
  - at text scale 2.0 nothing overflows (`tester.takeException()` is null).
  - `keep does not write identified_plants`.
  - `keep offline queues keep_scan`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement**, using the `crafting-ui` skill and the mockup at 375 pt.
- [ ] **Step 4:** Run `flutter test` (the whole suite: the router and home tests read `/collection`) and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Simulator render.** Build to an iPhone simulator at 375 pt, signed in as the owner, so the screen shows his real mirror (7 plants). Screenshot it next to mockup 1 and fix the differences. Then check offline: turn off networking, tap Watered, and confirm the badge reads "Offline" and the change shows at once.
- [ ] **Step 6: Commit** `feat(my-plants): the tab reads the mirror; Keep no longer writes identified_plants`.

### Task 4: Expanded plant card (screen 2) at `/my-plants/:uuid`

**Files:**

- Create: `lib/features/my_plants/screens/plant_screen.dart`, and `lib/features/my_plants/widgets/{health_chip,health_sheet,interval_stepper,health_history_strip,text_edit_sheet}.dart`
- Modify: `app_router.dart`. Add `AppRoutes.myPlant = '/my-plants/:uuid'` with `myPlantPath(uuid)`, and `AppRoutes.careList = '/my-plants/care'` declared **before** it. Both go on the root navigator (`parentNavigatorKey: rootNavigatorKey`), so the tab bar is hidden as in the mockup, and both go in `protectedPrefixes`.
- Test: `test/features/my_plants/plant_screen_test.dart`

**Interfaces:**

- Consumes: `myPlantsViewProvider.plantById`, `myPlantsOutboxProvider`, `scanDecisionsProvider`.
- Produces:
  - `PlantScreen({required String uuid, DateTime Function()? now})`. An unknown uuid shows "This plant isn't in My Plants any more" and a Back button, never a crash. This covers a reminder for a removed plant.
  - `HealthSheet.show(context, current) -> Future<String?>` returns one of the four statuses.
  - `IntervalStepper({required int value, required int min, required int max, bool allowZero, required ValueChanged<int> onChanged})`.
- **Content, in mockup 2 order:**
  1. Back and "···" (which holds Remove plant).
  2. The large photo, the name and the scientific name.
  3. The health chip with the label and "· scan {Mon D}" or "· set by you". Tapping it opens `HealthSheet`, which sends `SetHealth`.
  4. The health summary line.
  5. Two buttons: **Log watering**, which sends `LogCare(watering)`, gives a haptic and shows a snackbar with Undo (4 s window); and **Re-scan**, which pushes the camera for this plant (Task 7).
  6. **Next care:** Water and Fertilize tiles with `dueLabel`, "every N days" and "last {date}".
  7. **Likes:** light, temperature and humidity. Shown only when `conditions` is present, with "Suggested for this species" in small text.
  8. **Health over time,** newest first. Pending re-scans come first as dashed tiles reading "Keep or dismiss", which open `scanFullResultPath`. Scan entries show the scan's photo at `{api origin}/api/v1/plant-identification/scans/{scan_uuid}/photos/{role}/`, trying the roles in the server's `COVER_PHOTO_ORDER` (`whole`, `leaf`, `problem`, `flower`) through `ApiImage`'s error builder, and fall back to a scan-icon tile. Hand entries show a check tile with "you".
  9. **Schedule:** a Water stepper with "Suggested N for this species" when `suggested` is present, a Fertilize stepper (0 shows "Off"), and a Reminders switch. Stepper changes are debounced 600 ms into one `SetSchedule`.
  10. **About:** Name and Notes rows open `text_edit_sheet`, which sends `EditPlant` and enforces the length limits.
  11. **Remove plant:** a confirm dialog says photos and scans of this plant are erased. It then sends `RemovePlant` (no undo window), evicts the plant's scan photos, and pops.

- [ ] **Step 1: Write the failing widget tests:**
  - `renders every section from a full mirror doc`;
  - `hides Likes when conditions null`;
  - `health chip sets status via set_health`;
  - `five quick stepper taps send one set_schedule with the final value`;
  - `stepper clamps at 60 and 1`;
  - `fertilize 0 shows Off`;
  - `edit name over 200 chars is refused in the sheet`;
  - `remove confirms, sends remove, pops`;
  - `unknown uuid shows the not-found state`;
  - `text scale 2.0 no overflow`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement**, using the `crafting-ui` skill.
- [ ] **Step 4:** Run `flutter test` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Simulator render** of the owner's Monstera (the plant with the most history) next to mockup 2. Scroll the whole page and fix the differences.
- [ ] **Step 6: Commit** `feat(my-plants): expanded plant card`.

### Task 5: Card morph (tile → expanded card)

**Files:**

- Create: `lib/features/my_plants/widgets/card_morph_page.dart`
- Modify: the `/my-plants/:uuid` route uses `CardMorphPage`. `PlantTile` passes its rect, and `PlantScreen` reads the morph progress.
- Test: `test/features/my_plants/card_morph_test.dart`

**Decision.** Flutter's `Hero` flies only within one `Navigator`. The tab's grid lives in a shell branch navigator, and the plant route is on the root navigator. So the morph is a **container transform done in the page transition**, not a Hero.

Before implementing, confirm with Context7 that go_router 18 `CustomTransitionPage` still exposes `transitionsBuilder` and `reverseTransitionDuration`. If it doesn't, adapt to what it has.

**Interfaces:**

- Produces:
  - `class MorphOrigin { final Rect card; final Rect photo; final String uuid; }` is the route `extra`. Both rects are in global coordinates, read from the tile's `morphKey` and its photo's key. The route builder reads `state.extra as MorphOrigin?`, so a missing or foreign extra means no origin.
  - `static Rect PlantScreen.photoRectFor(Size screen, EdgeInsets padding)` gives where the expanded card's photo sits at scroll 0, computed from the same layout constants `PlantScreen` uses, and tested against the real layout.
  - `CardMorphPage<T>({required LocalKey key, required Widget child, MorphOrigin? origin})`, a `CustomTransitionPage` with these durations: forward 380 ms with `Curves.easeOutCubic`, reverse 300 ms with `easeInCubic`. With an origin it paints three layers:
    1. A backdrop that dims from 0 to the scrim colour.
    2. A card surface whose rounded rect is lerped from `origin.card` (radius `AppSpacing.rLg`) to the full screen (radius 0).
    3. **The flying photo**: the plant's photo (`ApiImage`, the same URL and cache key as the tile, so it is decoded already) drawn in a rect lerped from `origin.photo` to `photoRectFor(...)`, with its radius lerped too.

    The page itself is drawn on the card surface. Its own photo stays hidden while `MorphProgress.t < 1`, and the name and health chip fade in over t 0.2→0.5. Everything below them fades and slides in over t 0.4→1. The reverse runs the same layers back to the tile.
    - With no origin (a deep link, push or reminder) or with `MediaQuery.disableAnimations`, it does a 150 ms fade.
  - `MorphProgress` is an `InheritedWidget` holding `double t`.
  - `morphInFlightProvider` (a `Notifier<String?>` holding a uuid). The page sets it while the route animation is running, and `PlantTile` paints nothing but its empty slot while its uuid is in flight, so the tile never shows twice.
  - `PlantTile` calls `context.push(myPlantPath(uuid), extra: MorphOrigin(...))`.
  - **Swipe-down to close:** a vertical drag from the top of the page while it is scrolled to the top. Past 120 px, or a fling of 700 px/s, it pops. Below that, it springs back.

- [ ] **Step 1: Write the failing tests:**
  - `flying photo starts on the tile photo`: on the first frame the flying photo's rect equals `origin.photo`;
  - `flying photo ends on the page photo`: after the animation it equals `photoRectFor(...)`, and the page's own photo is visible with no flying layer left;
  - `source tile hidden during flight and shown after`;
  - `photoRectFor matches the laid-out photo` at 375 and 430 pt widths;
  - `reduced motion fades without clip`;
  - `no origin fades`;
  - `drag down 150 px pops; 60 px springs back`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run `flutter test` (and check that the `navigation_shell_test` settle timing still holds) and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Owner motion check.** Record a short simulator video of open, back and swipe-down on a real tile, and send it to the owner. Tune the duration and curve to his reply before moving on. The spec puts the feel in the owner's hands.
- [ ] **Step 6: Commit** `feat(my-plants): card morph into the expanded card`.

### Task 6: Care list (screen 3) at `/my-plants/care`

**Files:**

- Create: `lib/features/my_plants/screens/care_list_screen.dart`
- Test: `test/features/my_plants/care_list_screen_test.dart`

**Interfaces:**

- Consumes: `myPlantsViewProvider` (`dueToday`, `upcoming`, `doneRecently`) and the outbox.
- Produces: `CareListScreen({int initialTab = 0, DateTime Function()? now})`, with the query `?tab=today|upcoming|done`.
- **Tabs:**
  - **"Today · N"** has two groups: **Late** (`daysUntil < 0`, in red copy: "was due yesterday" or "N days late") and **Today**.
  - **Upcoming** has two groups: **This week** (1–7 days) and **Later** (8–14 days).
  - **Done** lists `doneRecently` ("Watered · Tue 9:14").
- A row's check box sends `LogCare` with the 4 s undo window and a short haptic. The row then slides to Done, and the snackbar offers Undo. Tapping a row opens `/my-plants/:uuid` with a plain fade, not the morph.

- [ ] **Step 1: Write the failing tests:**
  - `groups late, today, this week, later by local date`;
  - `check sends log_care after window and row moves to Done`;
  - `undo keeps row in Today and sends nothing`;
  - `tab query opens Upcoming`;
  - `empty Today shows "Nothing due today"`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement** with the `crafting-ui` skill.
- [ ] **Step 4:** Run `flutter test` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Simulator render** next to mockup 3.
- [ ] **Step 6: Commit** `feat(my-plants): Care list — today, upcoming, done`.

### Task 7: Re-scan from a plant

**Files:**

- Modify:
  - `app_router.dart`: `/camera` reads `?plant=<uuid>`;
  - `scan_screen.dart`: `ScanScreen({ScanMode initialMode, String? plantUuid})`, with a header line "Re-scanning {name}";
  - `scan_job_tracker.dart`: `submit(CaptureResult r, {String? retryOf, String? plantUuid})`;
  - `scan_job_api.dart`: `create(..., {String? plantUuid})` sends the multipart field `plant`;
  - `scan_result_screen.dart`: after Keep or Dismiss on a job whose `plant` is set, go to `myPlantPath(plant.uuid)` instead of the tab.
- Test: `test/features/scan/scan_job_api_test.dart` (or the existing create test), `scan_job_tracker_test.dart`, `scan_result_screen_test.dart`

**Interfaces:**

- Consumes: `ScanJob.plant` (Task 3).
- Produces:
  - The Re-scan button calls `context.push('/camera?mode=diagnose&plant=$uuid')`. A re-scan is always a diagnosis.
  - The server returns 404 for a plant that is gone. That surfaces as the existing scan error, worded "This plant isn't in My Plants any more."
  - A retry of a re-scan must send `plant` again. The server does **not** copy the link through `retry_of`: `scan_views.py` links only the `plant` field of the new request. `ScanJobTracker.retry()` passes the original job's `plant?.uuid`.

- [ ] **Step 1: Write the failing tests:**
  - `create sends plant field`;
  - `create without plant sends none`;
  - `tracker passes plantUuid`;
  - `retry of a re-scan resends plant`;
  - `keep on a re-scan returns to the plant`;
  - `404 on re-scan shows plant-gone copy`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run `flutter test` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(my-plants): re-scan a plant from its card`.

### Task 8: Local reminders and notification routing

**Files:**

- Create: `lib/features/my_plants/reminders/care_reminder_scheduler.dart`
- Modify:
  - `lib/main.dart`: initialise the plugin and the time zones, and pass the launch payload to the router;
  - the Android `AndroidManifest.xml` receivers and the iOS `AppDelegate`, as the plugin's v23 setup requires. **Check its current setup with Context7 first.** Use `AndroidScheduleMode.inexactAllowWhileIdle`, so no exact-alarm permission is needed;
  - `push_registration_service.dart`: send `local_care_until`;
  - `push_message_router_service.dart`: `care_task_due` → `myPlantPath(plant_uuid)`, or `/my-plants/care` when `count > 1`. Remove the `gardenFocusProvider` handling;
  - `push_foreground_presenter.dart`: invalidate nothing for `care_task_due`, because the mirror updates itself.
- Test: `test/features/my_plants/care_reminder_scheduler_test.dart`, and the existing `push_message_router_service_test.dart` and `push_registration_service_test.dart`

**Interfaces:**

- Produces:
  - `abstract interface class LocalNotifier` with `Future<bool> ensurePermission()`, `Future<void> schedule(int id, DateTime at, String title, String body, String payload)` and `Future<void> cancelIds(Iterable<int>)`. `PluginLocalNotifier` is the real implementation, and the tests use a fake.
  - `CareReminderScheduler(LocalNotifier, SharedPreferences)` with `Future<void> sync(List<MyPlant> plants, DateTime now)`:
    - It runs for each plant with `care.remindersEnabled`, for each next watering or fertilizing task due in the future, within 30 days, capped at 48 notifications. iOS allows 64 pending, and the rest of the app needs room.
    - The id is `stableId(plantUuid, taskType)`, a 31-bit FNV-1a hash.
    - The title is "Water {name}" or "Fertilize {name}". The body is "Due today". The payload is `my-plants/{uuid}`.
    - Each sync cancels the ids it scheduled last time (stored in prefs) and schedules the new set.
  - `careReminderSyncProvider` listens to `myPlantsViewProvider` and syncs, debounced 2 s. On sign-out it cancels everything.
  - `DateTime? CareReminderScheduler.horizon`: after a successful sync with permission granted, the end of the 30-day window, or the due time of the last scheduled reminder when the 48 cap cut the list short. Otherwise null.
  - Registration sends `local_care_until: scheduler.horizon` (ISO UTC, or null), and re-registers when it changes by more than a day or becomes null.
  - A notification tap with payload `my-plants/{uuid}` does `go(home)` on a cold start, then `push(myPlantPath(uuid))`, the same way `_routeCareReminder` restores auth first.

- [ ] **Step 1: Write the failing tests:**
  - `schedules one per due type for plants with reminders on`;
  - `skips reminders-off plants and past tasks`;
  - `caps at 48 soonest`;
  - `resync cancels previous ids`;
  - `signs out cancels all`;
  - `reports horizon only when permission granted` (Review Focus 4), and `horizon is the last scheduled time when capped`;
  - `care push with one plant opens the plant`;
  - `care push with count 2 opens the care list`;
  - `local tap opens the plant`.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run `flutter test` and `flutter analyze`. Expected: PASS.
- [ ] **Step 5: Device check.** On the simulator, set a plant's watering to 1 day, then move the scheduled time to 2 minutes from now with a debug-only override in the scheduler. Confirm one notification arrives and that tapping it opens the plant. Remove the override before committing.
- [ ] **Step 6: Commit** `feat(my-plants): local care reminders; taps open the plant`.

### Task 9: Point Garden's entry points at My Plants

The Garden screen can still do things My Plants cannot: add a plant by hand, add other task types (pruning, repotting) and complete or skip them. The spec keeps "other task types can be added by hand". So this slice **does not delete it**. It moves the entry points and keeps Garden reachable for those jobs. Deleting it waits for the owner (see the questions at the end).

**Files:**

- Modify:
  - `home_page.dart`: the "Care Schedule" card goes to `/my-plants/care`, under the title "Care today";
  - `plant_screen.dart`: the "···" menu gets "Other care tasks", which pushes `/garden`;
  - `garden_screen.dart`: drop the `gardenFocusProvider` highlight path, since pushes no longer set it;
  - `push_foreground_presenter.dart`.
- Delete: `garden_focus_provider.dart` and its tests. **Grep first:** `rg "gardenFocusProvider|GardenFocus" lib test`, and report the count found and the count removed.
- Delete: `plantsStreamProvider` and `FirestoreService.savePlant` / `deletePlant` / `getPlantsStream`, once `rg` shows nothing references them. Keep the persistence setup, the offline cache clearer and `firebaseFirestoreProvider`.
- Test: `test/features/home/home_page_test.dart`, `test/routing/navigation_shell_test.dart`, `test/features/garden/`

- [ ] **Step 1: Update the tests first:**
  - `home care card opens care list`;
  - `plant menu opens other care tasks`;
  - the Garden tests no longer reference the focus provider.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Run `build_runner`.
- [ ] **Step 4:** Run the whole `flutter test`, `flutter analyze`, and the codegen gate (`build_runner build` then `git diff --exit-code -- lib test`). Expected: all clean.
- [ ] **Step 5: Commit** `refactor(my-plants): Home and pushes open My Plants; Garden stays for other tasks`.

---

## Finishing (after Task 9)

1. **Full checks:**
   - mobile: `flutter test`, `flutter analyze` and the codegen gate;
   - backend: the full suite with test-DB isolation, plus `makemigrations --check` and `spectacular`.
2. **Whole-feature render pass on the simulator at 375 pt with the owner's real plants.** Cover the tab, the morph open and close, the expanded card of each plant with history, the Care list tabs, a re-scan through keep, offline Watered, and the badge going Offline → Syncing → none. Walk every item in mockups 1–3, then run an accessibility pass: contrast, 44-pt targets, text scale 200 %.
3. **Review:** the `code-review-orchestrator` on the diff. Then open the PR and run `/code-review medium` on it, since this is P2-sized work. Two review rounds at most.
4. **The PR body tells the owner:**
   - The backend migration (`PushDevice.local_care_until`) deploys with the merge.
   - The phone needs a new TestFlight build for any of this to reach him.
   - Older builds keep reading `identified_plants`, which is no longer written for new keeps, and keep getting server pushes.

## Owner questions (asked with the plan, not blocking Tasks 1–9)

- **"Add photo" on tiles without a photo (mockup 1).** There is no upload path that updates the mirror today: `PlantImage` has no mirror signal, and the phone has no upload for garden plant images. The proposal is to leave it out of slice 3 and do it as a small follow-up: a backend mirror signal on `PlantImage`, plus an online-only upload from the expanded card.
- **Retiring the Garden screen.** It stays, reachable from a plant's "···" menu, because only it can add plants by hand and add, complete or skip other task types (pruning, repotting). Full retirement needs those in My Plants first: `log_care` would have to take other activities, and the Care list would have to show them. Is that a follow-up you want, or does Garden stay for those jobs?
- **The user-level care-reminder opt-out** (`User.care_reminder_notifications`) has no phone UI, and the mirror does not carry it. Local reminders follow each plant's Reminders switch only. Is that acceptable for now?
