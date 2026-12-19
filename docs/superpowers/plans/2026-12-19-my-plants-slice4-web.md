# My Plants slice 4 (web) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The React web app shows the same My Plants list as the phone. It has a grid, a "Needs care today" strip, and a plant panel that morphs out of its card over the dimmed grid. It also has a Care page with Today, Upcoming and Done tabs. Everything reads and writes the server's My Plants API, and the old `UserPlant` page is retired.

**Architecture:**

- **Routes:** `/my-plants` renders the grid. A nested child route, `/my-plants/:plantUuid`, renders the panel through an `<Outlet>`, so the grid stays mounted under it. `/my-plants/care` is its own page.
- **Morph:** React Router `viewTransition` plus a `viewTransitionName` that moves from the card's photo to the panel's photo, the forum's pattern.
- **Data:** one service module on the shared axios `apiClient` and two small hooks (list, detail). There is no new state library.
- **Backend:** two small additions to the slice 1 viewset: a create for the web Identify save, and `done_recent` on the list for the Done tab.

**Tech Stack:** React 19, TypeScript, React Router 7 (`react-router-dom`), Tailwind 4 (Canopy tokens), Vitest + Testing Library, Playwright; Django REST Framework for the two backend additions.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md` (approved 2026-12-18; next-watering rule reversed 2026-12-19). Approved mockups: `docs/superpowers/mockups/my-plants/index.html`, artboard 4 (web, 1280 wide) and artboard 3 (Care).

## Decisions for you (rulings this plan makes; overrule any before execution)

1. **Web "Save to My Collection" moves to My Plants.**
   - Today the Identify page saves into the old `UserPlant` list, which this slice retires.
   - Left alone, a plant saved on the web would appear nowhere, which is the spec's anti-goal.
   - The ruling:
     - Task 1 adds `POST my-plants/` (name plus scientific name), and the Identify save calls it.
     - The scientific name is typed by the browser, so the server only **looks it up** among known species. It never creates a species or queues an AI care profile from it (the web identify endpoint stores no result the server could check). An unknown species gets the default 7-day watering and no "Likes" section.
     - A web-added plant has no photo and no scan history, so its card shows the accent placeholder until the phone re-scans it (slice 4b brings web re-scans).
     - The `plant-identification/plants/` route is removed.
     - The `UserPlant` rows stay in the database; the migration already copied them.
2. **Starting a re-scan from the web is NOT in this slice; it is slice 4b.**
   - Starting one needs photo upload by role, polling, and the allowance/busy errors, which is a plan of its own.
   - This slice shows a re-scan the phone started: its pending tile with **Keep / Dismiss**, in the panel and in the "New scans" strip.
   - The panel has **no Re-scan button** until 4b, so it never shows a dead button.
3. **Care page Done tab:** the list response gains `done_recent`, the watering and feeding logged in the last 7 days, the same window the phone uses.
4. **Undo on the web:** a log is held for 5 s with an Undo, then sent.
   - If the tab closes or the page changes during those 5 s, it is sent at once, so it is never lost.
   - There is no un-log endpoint, so an Undo after sending is not offered.
5. **Other care tasks** (pruning, repotting; your migrated Garden plants may have some): shown with their name in the strip, the Care page and the panel, but with no check box, because the API logs only watering and feeding. As on the phone, they open the plant.
6. **Narrow screens (< 768 px):** the panel fills the screen as a sheet instead of a centered panel over the grid.
7. **Fonts and colours:** use the current Canopy tokens (Atkinson Hyperlegible Next since #1506), not the mockup's Geist.

## Global Constraints

- **Names and copy:**
  - The page title and the nav entry say **My Plants** (spec: "final, owner"). The AppShell `NAV` entry labelled "My garden" is renamed.
  - Copy matches the phone, verbatim where it exists:
    - "Needs care today", "Your plants", "New scans"
    - "No plants yet" / "Take a photo of a plant to learn its name. The ones you keep live here."
    - "Log watering"
    - "Remove {name}?" / "Its photos and scans are erased with it. This can’t be undone."
    - "It may have been removed on another device."
    - "Nothing due today" / "What comes next is under Upcoming."
    - "Nothing due in the next two weeks"
    - "Nothing logged this week" / "Tick a plant under Today and it shows here."
    - "Water every", "Fertilize every", "Reminders", "Likes", "Health over time", "Schedule", "About"
    - "How is it doing?"
    - "Re-scan of {name}"
- **Health labels:**
  - Render the server's `health.label` as is; never re-map on the web.
  - The hand-set choices, in order, are `thriving` Thriving · `healthy` Healthy · `fair` Needs attention · `struggling` Struggling.
- **Interval limits:** watering 1–60 days (`WATERING_DAYS_RANGE`); fertilizing 7–180 (`FERTILIZING_DAYS_RANGE`).
- **API base:** `/api/v1/calendar/api/my-plants/`, from `garden_calendar/urls.py`, which mounts the router under `api/`. Scans live at `/api/v1/plant-identification/scans/`.
- **Requests and tests:**
  - Every request goes through `apiClient` (`web/src/utils/httpClient.ts`), not raw `fetch`.
  - The one exception is the unload flush, which needs `fetch(..., {keepalive: true})` through `csrfFetch`.
  - Service tests use `web/src/tests/apiClientHarness.ts`.
- **Today:** list calls send `utc_offset_minutes = -new Date().getTimezoneOffset()`, so "today" ends at local midnight.
- **Project rules:**
  - Import from `react-router-dom`, never `react-router` (CLAUDE.md gotcha 2).
  - Timers in `useRef`, not `useState` (gotcha 5).
  - ViewSet `get_permissions()` calls `super()`.
  - The `docs/rules/react.md`, `typescript.md` and `api.md` checklists apply.
- **Light mode first.** Dark mode is a non-goal, but nothing may break in dark mode: use tokens, not hex.
- **Reduced motion:** the morph becomes a quick fade. The existing `prefers-reduced-motion` block in `web/src/index.css` (~line 553) already zeroes view-transition animations; add the fade there.
- **Design process (spec, owner):**
  - Build with `crafting-ui`.
  - Verify with `impeccable` (`scripts/impeccable shot`) at 1280 and 390 wide, plus an accessibility review, before reporting done.
  - The owner's real plants are judged on production after merge; say plainly what the local check did not cover.
- **Public repo:** fixtures and seeds use made-up plants only (Monstera, Peace lily, Snake plant …).

## Review Focus

1. **Plant removed elsewhere while its panel is open** (phone, second tab): any write gets a 404. The panel then shows "It may have been removed on another device." with Back, and the grid refetches. No blank panel, no crash. → Task 5 test `removed elsewhere shows the gone state`.
2. **Tab closed inside the 5 s undo window:** the log is still sent. → Task 5 test `pending log flushes on pagehide`.
3. **Double click on Log watering or on a Care check box:** one request. The control is disabled while its log is pending; the server's 60 s dedup is only the backstop. → Task 5 test `a second click while pending sends nothing`.
4. **Local-day boundary:** a task due at 23:30 local is under Today, and one due at 00:30 tomorrow is not, whatever the browser's offset. → Task 2 test `dueLabel uses local days` and Task 6 test `buckets by local day`.
5. **A write that fails for another reason** (429, 500, offline) on health, schedule or name: an inline error, the previous value restored, and no stale reload overwriting a stepper the owner is still clicking. → Task 5 test `failed schedule write restores and says so`.
6. **Back to the grid inside the 5 s window:** the grid must not show the plant as still due once the log lands. → Task 5 test `in-app unmount sends through the shared queue and the list reloads when it settles`.
7. **A plant photo that fails to load** (session expired, scan erased): the card falls back to the accent placeholder, never a broken-image icon. → Task 3 test `photo error falls back to the placeholder`.

---

## File map

| File | Responsibility |
|---|---|
| `backend/apps/garden_calendar/services/my_plants.py` | `create_plant()`; species lookup shared with `plant_from_kept_scan` |
| `backend/apps/garden_calendar/api/my_plants_views.py`, `my_plants_serializers.py` | `create`; `done_recent` on `list` |
| `backend/apps/plant_identification/urls.py` | drop the `plants` route |
| `web/src/types/myPlants.ts` | API types and the hand-health choices |
| `web/src/services/myPlantsService.ts` | every My Plants and scan-decision call |
| `web/src/utils/myPlantsDates.ts` | `dueLabel`, `daysUntil`, local-day buckets |
| `web/src/hooks/useMyPlants.ts` | list and detail loading with `reload()` |
| `web/src/services/careLogQueue.ts`, `web/src/hooks/useLogCare.ts` | the 5 s deferred log with Undo, in a module store that outlives pages; the unload flush |
| `backend/apps/garden_calendar/management/commands/seed_my_plants_demo.py` | DEBUG-only local seed for the visual and e2e checks |
| `web/src/pages/myPlants/MyPlantsPage.tsx` | grid, search, due strip, New scans strip, `<Outlet>` |
| `web/src/pages/myPlants/PlantPanel.tsx` | panel shell, morph target, close, gone state |
| `web/src/components/myPlants/*` | `PlantCard`, `HealthChip`, `HealthPicker`, `IntervalStepper`, `HealthHistory`, `PendingScanTile`, `DueStrip` |
| `web/src/pages/myPlants/CarePage.tsx` | Today / Upcoming / Done |
| `web/src/App.tsx`, `web/src/layouts/AppShell.tsx` | routes, nav label |
| `web/src/pages/IdentifyPage.tsx`, `web/src/services/plantIdService.ts` | save goes to My Plants; old collection calls removed |
| `web/src/pages/MyPlantsPage.tsx` (+ test) | deleted |
| `web/e2e/canopy-areas-authenticated.spec.js`, `web/e2e/my-plants.spec.ts` | seed through the new API; golden path |

---

### Task 1: Backend: create a plant, `done_recent` on the list, and a local seed

**Files:**

- Modify: `backend/apps/garden_calendar/services/my_plants.py` (around `plant_from_kept_scan`, line ~234)
- Modify: `backend/apps/garden_calendar/api/my_plants_views.py`, `backend/apps/garden_calendar/api/my_plants_serializers.py`
- Create: `backend/apps/garden_calendar/management/commands/seed_my_plants_demo.py`
- Test: `backend/apps/garden_calendar/tests/test_my_plants_api.py` (add to the existing file; create `test_my_plants_web.py` if that file does not exist), `backend/apps/garden_calendar/tests/test_seed_my_plants_demo.py`

**Interfaces:**

- Produces (HTTP):
  - `POST /api/v1/calendar/api/my-plants/`:
    - Body: `{common_name: string (1–200, required), scientific_name?: string (≤200)}`.
    - Returns 201 with the `MyPlantDetailSerializer` body.
    - 400 when `common_name` is blank. Rate-limited like the other writes (`_write_limit("POST")`).
  - `GET .../my-plants/` gains `done_recent: [{log_uuid, plant_uuid, plant_name, activity_type, log_date}]`:
    - Only `watering`/`fertilizing` logs from the last 7 days, newest first, at most 50.
    - Only the requesting user's active My Plants.
- Produces (Python):
  - `create_plant(user, common_name: str, scientific_name: str = "") -> Plant`
  - `create_plant` looks the species up by `scientific_name__iexact` only. It never creates a `PlantSpecies` and never queues a care profile for a species that has none; `plant_from_kept_scan` is not changed.
- Produces (command): `python manage.py seed_my_plants_demo --email <address> [--reset]`:
  - Refuses with an error unless `settings.DEBUG` is true.
  - Creates for that user: Monstera (watering due today), Peace lily (watering 1 day late; fertilizing every 30 days), Epipremnum aureum ‘Marble Queen’ (watering in 3 days), Snake plant (watering in 10 days, plus a `repotting` task in 5 days).
  - Gives Monstera a kept diagnose scan (health "fair", summary "Leaf yellowing") and one undecided linked re-scan, each with a 640×480 JPEG made with PIL and saved as the `whole` photo, so scan-backed photos render locally.
  - Adds a watering log 2 days ago on Snake plant, for the Done tab.
  - `--reset` first removes that user's My Plants through `remove_plant`.

- [ ] **Step 1: Write the failing tests**

```python
def test_create_plant_seeds_watering_and_starts_healthy(api_client, user):
    r = api_client.post(URL, {"common_name": "Peace lily", "scientific_name": "Spathiphyllum wallisii"}, format="json")
    assert r.status_code == 201
    assert r.data["common_name"] == "Peace lily"
    assert r.data["health"]["status"] == "healthy"
    assert r.data["care"]["watering_days"] == 7          # DEFAULT_WATERING_DAYS until a profile lands
    assert [t["task_type"] for t in r.data["next_tasks"]] == ["watering"]

def test_create_reuses_species_case_insensitively(api_client, user):  # an existing "spathiphyllum WALLISII" row is linked

def test_create_unknown_species_creates_no_species_and_queues_no_profile(api_client, user, mocker):
    queue = mocker.patch("apps.garden_calendar.services.my_plants._queue_care_profile")
    r = api_client.post(URL, {"common_name": "Mystery fern", "scientific_name": "Fakeus inventus"}, format="json")
    assert r.status_code == 201
    assert not PlantSpecies.objects.filter(scientific_name__iexact="Fakeus inventus").exists()
    queue.assert_not_called()
    assert r.data["scientific_name"] == "Fakeus inventus"   # kept as the plant's label

def test_create_without_scientific_name_has_no_species(api_client, user)  # plant_species is None, still seeded

def test_create_requires_common_name(api_client, user):
    assert api_client.post(URL, {"common_name": "  "}, format="json").status_code == 400

def test_create_anonymous_is_401(client)

def test_list_done_recent_is_last_7_days_own_plants_only(api_client, user, other_user):
    # a watering 2 days ago and a feeding 6 days ago are listed, newest first;
    # a watering 8 days ago, a "pruning" log, another user's log and a removed plant's log are not
    assert [d["activity_type"] for d in r.data["done_recent"]] == ["watering", "fertilizing"]

def test_seed_refuses_without_debug(settings)  # settings.DEBUG = False -> CommandError, nothing created
def test_seed_creates_the_four_plants_due_today_late_and_a_pending_rescan(settings, user)
def test_list_includes_other_task_types_in_due_today(api_client, user)  # a repotting task due today is listed with task_type "repotting"

def test_list_query_count_unchanged_by_done_recent(api_client, user, django_assert_num_queries)  # 3 plants vs 6 plants: same count
```

- [ ] **Step 2: Run them, expect failures**

Run: `cd backend && python -m pytest apps/garden_calendar/tests/test_my_plants_api.py -k "create or done_recent" -q`
Expected: FAIL (405 on POST; `KeyError: 'done_recent'`).

- [ ] **Step 3: Implement**
  - `create_plant`:
    - Creates the `Plant` for `user` with `is_active=True` and the default health that kept scans get.
    - Links the species found by lookup (or none), then runs `seed_schedule(plant)`, which applies the species profile when one exists.
  - Add `create` to `MyPlantViewSet` with a `PlantCreateSerializer` (`common_name` `CharField(max_length=200)`, which DRF trims and rejects when blank; `scientific_name` optional, `allow_blank`). It returns `self._detail(plant)` with status 201, plus an `@extend_schema` like the other writes.
  - `done_recent` goes in `list`: one `CareLog` query filtered by `plant__in` the already-loaded plant ids, then `.values(...)`. That is +1 query, flat.
  - **Mirror:** read `garden_calendar/mirror_signals.py`.
    - If a `Plant` save already schedules the user's mirror write, add nothing.
    - If it does not, call the same scheduling function `plant_from_kept_scan`'s path uses, and add `test_create_schedules_mirror`.
    - The phone must see a web-added plant.

- [ ] **Step 4: Run the tests, expect them to pass; then the whole app**

Run: `cd backend && python -m pytest apps/garden_calendar apps/plant_identification -q`
Expected: all pass, including the existing `plant_from_kept_scan` tests (the refactor must not change them).

- [ ] **Step 5: Commit**

`git commit -m "feat(my-plants): create a plant from the web, recent care for the Done tab, local demo seed"`

---

### Task 2: Web types, service, date helpers and data hooks

**Files:**

- Create: `web/src/types/myPlants.ts`, `web/src/services/myPlantsService.ts`, `web/src/utils/myPlantsDates.ts`, `web/src/hooks/useMyPlants.ts`
- Test: `web/src/services/myPlantsService.test.ts`, `web/src/utils/myPlantsDates.test.ts`, `web/src/hooks/useMyPlants.test.tsx`

**Interfaces:**

- Produces, in `types/myPlants.ts`:
  - The response shapes, field names as the serializers name them:
    - `PlantHealth {status, label, source, summary, updated_at}`
    - `NextTask {uuid, task_type, scheduled_date}`
    - `DueTodayTask`
    - `DoneRecent`
    - `MyPlantCard {uuid, common_name, scientific_name, photo_url: string|null, health, next_tasks, added_at}`
    - `MyPlantDetail` extends card with:
      - `care {watering_days, fertilizing_days, reminders_enabled, edited_by_owner, ...}`
      - `conditions {light, temp_min_c, temp_max_c, humidity_min, humidity_max}`
      - `notes`
      - `recent_care`
      - `health_history[] {scan_uuid|null, finished_at, status, label, summary, source}`
      - `pending_rescans[] {scan_uuid, created_at}`
    - `MyPlantList {due_today, done_recent, results}`
    - `PendingScan {id, mode, status, created_at, finished_at, result, cover_photo, plant}` (the scan serializer's names)
  - `type CareActivity = 'watering' | 'fertilizing'`
  - `HAND_HEALTH: ReadonlyArray<{value: 'thriving'|'healthy'|'fair'|'struggling', label: string}>`, in the Global Constraints order.
- Produces, `myPlantsService`:
  - Reads:
    - `list(): Promise<MyPlantList>`
    - `get(uuid): Promise<MyPlantDetail>`
  - Writes:
    - `create({common_name, scientific_name?}): Promise<MyPlantDetail>`
    - `log(uuid, activity: CareActivity): Promise<{log_uuid, next_scheduled_date}>`
    - `logOnUnload(uuid, activity): void` (keepalive `csrfFetch` POST)
    - `setHealth(uuid, status)`
    - `setSchedule(uuid, {watering_days?, fertilizing_days?, reminders_enabled?}): Promise<MyPlantDetail>`
    - `edit(uuid, {common_name?, notes?}): Promise<MyPlantDetail>`
    - `remove(uuid): Promise<void>`
  - Scans:
    - `undecidedScans(): Promise<PendingScan[]>`
    - `keepScan(scanUuid)`, `dismissScan(scanUuid)`
    - `scanPhotoUrl(scanUuid, role): string`
  - Errors:
    - `class MyPlantGone extends Error`, thrown by any call that gets a 404 for a plant.
    - `class MyPlantsWriteError extends Error` with `kind: 'rate_limited'|'offline'|'server'|'invalid'` for every other failed write (429, no response, 5xx, 400), so panels show one message per kind.
    - Messages: rate_limited "Too many changes. Try again in a minute."; offline and server "Check your connection and try again."; invalid shows the server's field message.
- Produces, `myPlantsDates`:
  - `daysUntil(iso: string, now: Date): number` (local calendar days)
  - `dueLabel(iso, now): string`:
    - `'Today'`, `'Tomorrow'`, `'In N days'`
    - `'was due yesterday'`, `'N days late'`
  - `everyLabel(days: number|null): string`:
    - `'every day'`, `'every N days'`
    - `''` for null
  - `bucket(iso, now): 'late'|'today'|'week'|'later'|'beyond'` (week = 1–7, later = 8–14, phone's buckets)
- Produces, hooks:
  - `useMyPlantsList(): {data, error, loading, reload}`
  - `usePlantDetail(uuid): {data, gone: boolean, error, loading, reload}`
  - Both re-fetch on `reload()` and on window `focus`.
  - Neither sets state after unmount.

- [ ] **Step 1: Write the failing tests**
  - **Service (harness `installAdapter`):**
    - `list` hits `/api/v1/calendar/api/my-plants/?utc_offset_minutes=<-offset>`.
    - `log` POSTs `{activity:'watering'}` to `.../<uuid>/log/` with the CSRF header.
    - `setSchedule` PATCHes `.../<uuid>/schedule/`.
    - `remove` POSTs `.../<uuid>/remove/`.
    - `keepScan` POSTs `/api/v1/plant-identification/scans/<id>/keep/`.
    - `undecidedScans` GETs `.../scans/?decision=undecided`.
    - A 404 on `get`/`log` rejects with `MyPlantGone`; a 429 on `setSchedule` rejects with `MyPlantsWriteError` kind `rate_limited`; a network error gives kind `offline`.
    - `logOnUnload` calls `fetch` with `keepalive: true`, method POST and the same URL.
  - **Dates:**
    - `dueLabel uses local days`: with `TZ` set by `vi.setSystemTime` at 2026-12-20T22:00 local, a task at 23:30 local is `'Today'` and one at 00:30 next day is `'Tomorrow'`.
    - Two days ago is `'2 days late'`.
    - `bucket` returns the phone's buckets at the 7 and 14 day edges.
  - **Hooks:**
    - `usePlantDetail sets gone on MyPlantGone`.
    - `reload refetches`.
    - `no state update after unmount` (resolve after unmount; no React warning).

- [ ] **Step 2: Run them, expect failures**

Run: `cd web && npx vitest run src/services/myPlantsService.test.ts src/utils/myPlantsDates.test.ts src/hooks/useMyPlants.test.tsx`
Expected: FAIL (modules not found).

- [ ] **Step 3: Implement** the signatures above. `utc_offset_minutes` is computed per call, not at module load.

- [ ] **Step 4: Run the tests again, expect them to pass.** `npx tsc --noEmit` is clean.

- [ ] **Step 5: Commit** `feat(web): My Plants service, types, date helpers and data hooks`

---

### Task 3: The My Plants page (grid, search, due strip, New scans)

**Files:**

- Create: `web/src/pages/myPlants/MyPlantsPage.tsx`, `web/src/components/myPlants/PlantCard.tsx`, `HealthChip.tsx`, `DueStrip.tsx`, `PendingScanTile.tsx`
- Modify: `web/src/App.tsx` (route points at the new page), `web/src/layouts/AppShell.tsx` (`'My garden'` becomes `'My Plants'`)
- Test: `web/src/pages/myPlants/MyPlantsPage.test.tsx`, `web/src/components/myPlants/PlantCard.test.tsx`

**Interfaces:**

- Consumes: `useMyPlantsList`, `myPlantsService.undecidedScans/keepScan/dismissScan` (Task 2).
- Produces:
  - `PlantCard({plant, open: boolean})`: a `<Link to={/my-plants/${uuid}} viewTransition>`.
    - The name is set as inline style **and** mirrored in `data-vt-name`, because jsdom may drop `viewTransitionName` from `style`. Tests assert the data attribute; Task 4's manual browser check proves the style.
    - Its photo element carries `viewTransitionName: plant-${uuid}` **only when `open` is false**.
    - This keeps the name on one element at a time (Task 4 puts it on the panel photo).
  - `HealthChip({health, onClick?})`
  - `<Outlet context={{reloadList}}>` for the panel route.

Layout follows artboard 4:

- The large title "My Plants", then a search box that filters by `common_name` and `scientific_name`, case-insensitive.
- "Your plants": a grid of 4:3 photo cards with the name, the scientific name in italics (clamped to 2 lines) and the health chip.
- "Needs care today": from `due_today`, one row per task type, "Water 2 plants" over "Monstera · Peace lily", linking to `/my-plants/care`. Other types use their name ("Repot 1 plant"; label map: `repotting` Repot, `pruning` Prune, else the type with its first letter capitalized). Hidden when nothing is due.
- "New scans": only when `undecidedScans()` returns any.
  - A tile labelled "Re-scan of {name}" when the scan has a `plant`, else the scan's `result` plant name.
  - Keep / Dismiss on each tile. On success, reload the list and drop the tile.
- Empty: "No plants yet" plus the phone's two-line body, and a button to `/identify`.
- Loading: card skeletons. Error: "Check your connection and try again." with Retry.

- [ ] **Step 1: Write the failing tests**
  - `renders cards and the due strip from the list` (fixture: Monstera, Peace lily, Snake plant; two watering tasks due).
  - `search filters by common and scientific name`.
  - `due strip hidden when nothing is due`.
  - `empty state` copy.
  - `New scans tile keeps and dismisses`: keep calls `keepScan` and reloads; dismiss calls `dismissScan` and removes the tile.
  - `photo error falls back to the placeholder`: fire `error` on the `<img>`, then expect no `<img>` and the placeholder present.
  - `card carries the transition name only when not open`.
  - AppShell: `nav says My Plants`.

- [ ] **Step 2: Run them, expect failures:** `npx vitest run src/pages/myPlants src/components/myPlants src/layouts`

- [ ] **Step 3: Implement** with `crafting-ui`, from artboard 4 and current tokens. Card hover lifts 2 px; press dims. Long names wrap to 2 lines and never widen the grid.

- [ ] **Step 4: Run the tests again, expect them to pass.** Also `npm run lint` and `npx tsc --noEmit`.

- [ ] **Step 5: Commit** `feat(web): My Plants grid, care strip and new-scans strip`

---

### Task 4: The plant panel route and the morph

**Files:**

- Create: `web/src/pages/myPlants/PlantPanel.tsx`
- Modify: `web/src/App.tsx` (nested routes), `web/src/index.css` (the panel's view-transition timing and the reduced-motion fade)
- Test: `web/src/pages/myPlants/PlantPanel.test.tsx`

**Interfaces:**

- Consumes: `usePlantDetail`, `HealthChip`, the Outlet context `reloadList` (Tasks 2–3).
- Produces: routes inside the existing `ProtectedLayout > RootLayout` block:

```tsx
<Route path="/my-plants" element={<MyPlantsPage />}>
  <Route path=":plantUuid" element={<PlantPanel />} />
</Route>
<Route path="/my-plants/care" element={<CarePage />} />   {/* Task 6 fills it; a stub page until then */}
```

- Produces: `PlantPanel` regions named `data-region="actions"` (left column, under the photo) and `data-region="details"` (right column), which Task 5 fills.

Behaviour:

- **Layout:**
  - At ≥ 768 px: a centered panel over a dimmed grid. The left column holds the photo, the actions and "Next care"; the right column holds the name, health and sections (artboard 4).
  - Below 768 px: a full-screen sheet.
- **Morph:**
  - The panel photo has `viewTransitionName: plant-${uuid}`.
  - Opening comes from the card's `<Link viewTransition>`. Closing is `navigate('/my-plants', {viewTransition: true})`.
  - A direct load of `/my-plants/<uuid>` shows the panel with no morph, because the first render is not a navigation.
- **Close:**
  - The ✕ button (`aria-label="Close"`), Esc, or a click on the dim.
  - Focus is trapped inside with `useModalFocus` and returns to the card on close. Body scroll is locked with `useBodyScrollLock`.
  - The panel has `role="dialog"`, `aria-modal`, and `aria-labelledby` set to the plant name.
- **Gone** (`gone` from the hook, or an unknown uuid): the panel shows "It may have been removed on another device." with a Back button, and calls `reloadList()`.
- **Reduced motion:** a 150 ms opacity fade only.

- [ ] **Step 1: Write the failing tests**
  - `opens with the plant name, health and photo for /my-plants/:uuid`.
  - `Esc, ✕ and the dim close to /my-plants`.
  - `focus moves into the dialog and back to the card`.
  - `unknown uuid shows the gone state and reloads the list`.
  - `panel photo has the transition name and the open card does not`. Render the page at `/my-plants/<uuid>`; exactly one element in the document has `plant-<uuid>`.

- [ ] **Step 2: Run them, expect failures.**

- [ ] **Step 3: Implement** with `crafting-ui`.
  - The panel grows from the card: shared photo, the name and health in view, the rest fading in 80 ms behind.
  - Only the photo travels. Nothing overshoots.

- [ ] **Step 4: Run the tests again, expect them to pass.** Then run `python manage.py seed_my_plants_demo --email <local test user>` (Task 1), `npm run dev`, and open a plant in Chrome to confirm the morph runs both ways and that no "duplicate view-transition-name" error appears in the console.

- [ ] **Step 5: Commit** `feat(web): plant panel over the grid with a card morph`

---

### Task 5: Panel contents and actions

**Files:**

- Create: `web/src/services/careLogQueue.ts`, `web/src/hooks/useLogCare.ts`, `web/src/components/myPlants/HealthPicker.tsx`, `IntervalStepper.tsx`, `HealthHistory.tsx`
- Modify: `web/src/pages/myPlants/PlantPanel.tsx`
- Test: `web/src/services/careLogQueue.test.ts`, `web/src/hooks/useLogCare.test.tsx`, `web/src/pages/myPlants/PlantPanel.actions.test.tsx`

**Interfaces:**

- Consumes: the `myPlantsService` writes, `PendingScanTile`, `HAND_HEALTH`, `dueLabel`/`everyLabel` (Tasks 2–3).
- Produces: `careLogQueue`, a module-level store that outlives every page:
  - `hold(plantUuid, activity, name): boolean`: holds the log for 5000 ms, then sends it with `myPlantsService.log`. It returns false, and holds nothing, when the same plant and activity is already held or sending.
  - `undo(plantUuid, activity): void`, `isPending(plantUuid, activity): boolean`, `subscribe(listener): unsubscribe`.
  - `listener` receives `{type: 'held'|'sent'|'undone'|'failed', plantUuid, activity, logUuid?, error?}`. `useMyPlantsList` and `usePlantDetail` reload on `sent`.
  - Leaving a page does NOT flush: the timer keeps running in the store, the log is sent at 5 s, and the page shown then reloads on `sent`.
  - On `pagehide`, every held log is sent at once through `logOnUnload` (keepalive) and cleared.
- Produces: `useLogCare(): {log(plantUuid, activity, name): void, pending(plantUuid, activity): boolean}`, a thin hook over the store. It shows the toast "Watered {name}" or "Fed {name}" with **Undo**, and on `failed` the toast "It may have been removed on another device." (`MyPlantGone`) or the `MyPlantsWriteError` message. Task 6 uses it too.

Contents, top to bottom (artboard 4):

- **Left column:**
  - The photo.
  - **Log watering** (primary), disabled while its log is pending. Feeding is logged from the Care page, as on the phone.
  - **Next care:** "Water · Today · every 7 days", "Fertilize · In 12 days · every 30 days".
- **Right column:**
  - The name and scientific name.
  - The health chip, which opens `HealthPicker`: the title "How is it doing?", the four `HAND_HEALTH` choices, and the current one marked.
  - The last scan's summary line when `health.source === 'scan'` and `summary` is set.
  - **Likes:** light, temperature range "18–27 °C", humidity "60–80 %". The section is hidden when `conditions` is all empty.
  - **Health over time, newest first:**
    - First, a dashed `PendingScanTile` per `pending_rescans` with Keep / Dismiss.
    - Then each `health_history` entry: date, "scan" or "you", the dot and the label. A scan entry shows `scanPhotoUrl(scan_uuid, role)`, trying `whole`, `leaf`, `problem`, `flower` in that order (`COVER_PHOTO_ORDER`).
  - **Schedule:** "Water every [−] N days [+]" (1–60) and "Fertilize every" (7–180, shown only when set), each with "suggested" when `edited_by_owner` is false; a **Reminders** switch with the hint "Reminders go to your phone."
    - Each change is a `setSchedule` call, debounced 600 ms with the timer in a `useRef`. While a change is waiting or in flight, a reload does not overwrite the stepper's value.
  - **About:** Name and Notes, edited inline (Save / Cancel) through `edit`.
  - **Remove plant:** a `ConfirmDialog` with "Remove {name}?" and "Its photos and scans are erased with it. This can’t be undone." On confirm: `remove`, navigate to `/my-plants`, reload the list.
- **Other care tasks:** under Next care, a line per other pending task ("Repot · In 5 days"), with no button.
- **After any write:** reload both the detail and the list. A `MyPlantGone` from any write shows the gone state (Task 4). A `MyPlantsWriteError` restores the control's previous value and shows its message inline under that section.

- [ ] **Step 1: Write the failing tests**
  - **`careLogQueue`, with fake timers:**
    - `sends after 5 s`, `undo cancels`.
    - `a second click while pending sends nothing`.
    - `pending log flushes on pagehide`: dispatch `pagehide`, expect `logOnUnload` called once and `log` not called later.
    - `in-app unmount sends through the shared queue and the list reloads when it settles`: hold a log, unmount the panel, mount the grid, advance 5 s; `log` is called once and the list hook refetches after `sent`.
  - **Panel:**
    - `health picker sets status`: POST body `{status:'fair'}`.
    - `stepper clamps to 1–60 and sends one PATCH after 600 ms`.
    - `fertilize row hidden when fertilizing_days is null`.
    - `remove confirms then navigates`.
    - `pending re-scan keep reloads detail`.
    - `removed elsewhere shows the gone state`: `setHealth` rejects with `MyPlantGone`.
    - `edit name saves`.
    - `failed schedule write restores and says so`: `setSchedule` rejects with kind `rate_limited`; the stepper shows the old value and "Too many changes. Try again in a minute."
    - `other task types show without a button`.

- [ ] **Step 2: Run them, expect failures.**

- [ ] **Step 3: Implement.** Log success: the check icon fills and the toast slides up. No confetti, no overshoot.

- [ ] **Step 4: Run the tests again, expect them to pass.** Also lint and tsc.

- [ ] **Step 5: Commit** `feat(web): plant panel actions: log, health, schedule, edit, remove, re-scan decisions`

---

### Task 6: The Care page

**Files:**

- Create: `web/src/pages/myPlants/CarePage.tsx` (replaces the Task 4 stub)
- Test: `web/src/pages/myPlants/CarePage.test.tsx`

**Interfaces:**

- Consumes: `useMyPlantsList` (`due_today`, `done_recent`, `results[].next_tasks` for Upcoming), `useLogCare`, `bucket`, `dueLabel`, `everyLabel`.

The page (artboard 3; on the web, a page with a back link to My Plants):

- The title "Care" and three tabs: **Today · N**, **Upcoming**, **Done**. They use `role="tablist"` with arrow-key movement.
- **Today:** rows from `due_today` (the same source as the grid's strip, so the counts agree), grouped by bucket `late` (under "Late") and `today` (under "Today").
  - Each row: thumbnail, name, "Water · was due yesterday" or "Water · every 7 days", and a check box. Rows of other task types ("Repot · due today") have no check box.
  - The check box calls `useLogCare.log`. The row slides toward Done and appears there.
  - Empty state: "Nothing due today" / "What comes next is under Upcoming."
- **Upcoming:** buckets `week` ("This week") and `later` ("Later"), rows read "Water · Sun, Dec 21". Empty: "Nothing due in the next two weeks".
- **Done:**
  - `done_recent` plus logs held or sent in this session, newest first: "Watered" or "Fed" and the date. A sent log that `done_recent` already lists (same `log_uuid`) appears once.
  - Empty: "Nothing logged this week" / "Tick a plant under Today and it shows here."
- Tapping a row's name or thumbnail opens `/my-plants/<uuid>`.
- The day buckets are recomputed when the date changes. Check on `focus` and every 60 s with a `useRef` interval.

- [ ] **Step 1: Write the failing tests**
  - `buckets by local day` (late, today, week, later, using the Task 2 edges).
  - `checking a row logs it, and it shows under Done`.
  - `Done lists done_recent newest first`.
  - All three empty states.
  - `tabs move with arrow keys`.
  - `row opens the plant panel`.

- [ ] **Step 2: Run them, expect failures.**

- [ ] **Step 3: Implement.**

- [ ] **Step 4: Run the tests again, expect them to pass.**

- [ ] **Step 5: Commit** `feat(web): Care page with today, upcoming and done`

---

### Task 7: Identify saves to My Plants; retire the old page and route

**Files:**

- Modify: `web/src/pages/IdentifyPage.tsx` (~line 155), `web/src/components/PlantIdentification/IdentificationResults.tsx` (~line 137)
- Modify: `web/src/services/plantIdService.ts` (remove `saveToCollection`, `getMyPlants`) and its test
- Delete: `web/src/pages/MyPlantsPage.tsx`, `web/src/pages/MyPlantsPage.test.tsx`
- Modify: `backend/apps/plant_identification/urls.py` (drop `router.register(r"plants", ...)` and the line ~49 mention), the `UserPlantViewSet` tests that call the route
- Modify: `web/e2e/canopy-areas-authenticated.spec.js` (seed with `POST /api/v1/calendar/api/my-plants/`; assert the card by name; drop the "90%" pill assertion)
- Test: `web/src/pages/IdentifyPage.test.tsx`, `backend/apps/plant_identification/tests/` (route gone)

**Interfaces:**

- Consumes: `myPlantsService.create` (Task 2).
- **Identify save:**
  - The button reads **Add to My Plants**. It calls `create({common_name: common_names[0] ?? plant_name, scientific_name: plant_name})` from the top suggestion, and is disabled while the request is pending.
  - Signed out, the button reads "Sign in to add to My Plants" and links to `/login` with a return path to `/identify`.
  - On success the button becomes "Added · Open" and links to `/my-plants/<uuid>`.
  - On failure it shows the same error line as today.

- [ ] **Step 1: Write the failing tests**
  - `IdentifyPage adds to My Plants and links to the plant` (asserts the `create` call and the link href).
  - `plantIdService has no saveToCollection` (export check).
  - Backend: `test_user_plants_route_is_gone`: `GET /api/v1/plant-identification/plants/` returns 404.

- [ ] **Step 2: Run them, expect failures.**

- [ ] **Step 3: Implement.**
  - Remove the dead code, then grep that nothing still references it: `rg -n "saveToCollection|getMyPlants|UserPlantViewSet|plant-identification/plants" web/src backend/apps plant_community_mobile/lib`. Report the count found and fixed.
  - Leave `UserPlant` and the `auth/me/collections/` endpoints in place (data stays; out of scope).

- [ ] **Step 4: Run the tests again, expect them to pass.** Run the full web suite (`npx vitest run`) and `cd backend && python -m pytest apps/plant_identification apps/garden_calendar -q`.

- [ ] **Step 5: Commit** `feat(web): Identify adds to My Plants; retire the UserPlant page and route`

---

### Task 8: End-to-end and visual check

**Files:**

- Create: `web/e2e/my-plants.spec.ts`
- Seed: `python manage.py seed_my_plants_demo --email <e2e test user> --reset` (Task 1), run from the spec's `test.beforeAll` the way `auth.setup.js` runs `reset_ratelimits`.

- [ ] **Step 1: Write the Playwright golden path**
  1. Sign in and open `/my-plants`: four cards and "Needs care today".
  2. Open the Monstera card: the URL is `/my-plants/<uuid>` and the dialog has the name.
  3. Log watering and wait 5 s: the next-care text changes from "Today".
  4. Step watering to 8: the reload shows "every 8 days".
  5. Set health to Needs attention: the chip in the grid updates after closing.
  6. Esc returns to the grid.
  7. Open Care: Done lists the watering.
  8. Reload `/my-plants/<uuid>` directly: the panel shows with no console error.
  9. Remove a plant: it is gone from the grid.

  Run Playwright from this worktree with its own Vite server: `reuseExistingServer` otherwise serves whatever is already on :5174.

- [ ] **Step 2: Run it.** `cd web && npx playwright test e2e/my-plants.spec.ts e2e/canopy-areas-authenticated.spec.js --project=chromium`. Expected: pass.

- [ ] **Step 3: Visual check.**
  - Run `impeccable shot` on `/my-plants`, `/my-plants/<uuid>` and `/my-plants/care` at 1280 and 390 wide. Compare against artboards 3 and 4.
  - Run the `crafting-ui` frames review of the open and close morph, normal and reduced motion. No blank frame, and no text over text.
  - Run the accessibility review: contrast of the chips and the muted text, keyboard path through the grid, panel and tabs, 44 px targets, and 200 % zoom.
  - Fix what the checks find, then re-check (two rounds at most).

- [ ] **Step 4: Report honestly.** The local check uses made-up plants. The owner's real plants are judged on production after merge (Cloudflare deploys the web on merge). List that as not verified until the owner looks.

- [ ] **Step 5: Commit** `test(web): My Plants golden path`

---

## Execution notes

- **Branch:** work in a new worktree from `origin/main`, branch `feat/my-plants-slice4-web`, with `git switch -c … --no-track` (sandbox rule).
- **PR review:** the PR gets `/code-review medium`. The spec's project is P2, and the PR retires a backend route.
- **Follow-up:** slice 4b (start a re-scan from the web) gets its own short plan once this merges.
