# My Plants: care tracking on phone and web — design

Date: 2026-12-18 · Status: draft for owner approval · Platforms: Flutter mobile + React web, built together

## Intent

My Plants becomes the one place to look after your plants: watering, health
and reminders, the same on the phone and the web. Today it only displays
plants, and the web page shows a different list from the phone.

The owner opens My Plants to **track care for each plant**: what needs water
today, how each plant is doing, and a nudge when something is due.

## Goals

- One plant list, shared by phone and web (feature parity, built together).
- Each plant has a care schedule (watering, fertilizing) **suggested from its
  species**, which the owner can adjust.
- Reminders when care is due, including on a phone that is offline.
- Health tracked by **re-scanning the plant over time**: each plant shows its
  diagnoses in order, and the latest one is its current health.
- Tapping a plant card **lifts it to the top of the screen and morphs it** into
  the plant's full view (stats, health history, settings).
- **The phone keeps working offline** as My Plants does today.

## Non-goals

- Web offline. Phone offline is enough (owner, 2026-12-18).
- Web notifications (browser push or email). The web shows what's due; the phone
  is notified. Possible later.
- Outdoor garden features (beds, positions, harvests, seasonal templates,
  weather alerts). The `garden_calendar` models stay; this project uses only its
  houseplant core, as the Garden screen already does (owner decision 2026-09-24).
- Dark mode. **Light mode first**; dark comes later.
- A separate Care tab. The bottom tabs stay Home · My Plants · Forum · Profile.

## Anti-goals (would be failures even if they technically work)

- A plant kept on the phone that doesn't appear on the web, or the reverse.
- Two copies of a plant that can disagree and need code to decide which wins.
- Offline getting worse than today: the list not opening offline, or a keep
  or care action made offline being lost.
- A restyle that looks like "no change": the result is judged rendered on a
  device with the owner's real plants, not on placeholders.
- Confident, wrong watering advice presented as fact.

## Constraints

- **Name:** the tab, page title and web menu say **My Plants** (final, owner).
- **Not live; one real user.** No backwards-compatibility shims for old clients
  are needed, but the owner's existing plants must not be lost.
- **Plant.id app-wide cap:** `PLANT_ID_DAILY_QUOTA` defaults to 3 calls/day, and
  a diagnosis uses 2. With today's settings the whole app gets roughly one health
  diagnosis a day. Building isn't blocked; using re-scans at scale needs a bigger
  plan or a higher cap. Per-user diagnose allowance (1 free / 3 premium per
  rolling 24 h) also applies to re-scans.
- **Two identity systems:** the web signs in with Django (JWT cookies); the phone
  signs in with Firebase and exchanges for Django JWT. The web never reads Firebase.
- **Account deletion** already erases `users/<uid>` in Firestore
  (`apps/users/deletion.py`); new Firestore paths must live under `users/<uid>`
  so that keeps working.
- Project rules apply: ViewSet `get_permissions()` calls `super()`, the
  `react-router-dom` import rule, `request_account_deletion` only, docs/rules
  checklists.
- **Design process (owner):** the owner's design skills are used. `impeccable`
  mockups come first (buildPath = comp), `crafting-ui` while building, then
  `verify-ui` on web pages and simulator renders on the phone, with real data,
  before anything is reported done.

## What exists today (the starting point)

| Store | Read by | Has |
|---|---|---|
| Firestore `users/{uid}/identified_plants` | Phone My Plants (`collection_screen.dart` via `plantsStreamProvider`) | Display only; offline persistence; written by Keep in `scan_decisions.dart` |
| Django `plant_identification.UserPlant` | Web `/my-plants` (`MyPlantsPage.tsx`, user menu only) | Display only |
| Django `garden_calendar.Plant` + `CareTask` + `CareLog` + `PlantImage` | Phone Garden screen (`garden_screen.dart`, "Care Schedule" card on Home, route `/garden`) | `health_status`, notes, recurring care tasks (`recurrence_interval_days`), care log, due-task push reminders (`send_due_care_task_reminders`, todo 410/621) |

Scans: `ScanJob` (Scan 2.0) with `decision` undecided/kept/dismissed/expired/removed
and a JSON `result`. A kept scan currently becomes a Firestore plant only.

Species: `plant_identification.PlantSpecies` has `light_requirements` and
`water_requirements`, unevenly filled. Plant.id v3 identification already
requests the `watering` detail (a dryness level, not a day count; it's missing
when PlantNet alone answers).

The forum already has an offline-mirror pattern on the phone
(`forum_sync_store.dart`: `/sync/` deltas with tombstones into a local store).
The web already uses React Router `viewTransition` with shared
`viewTransitionName`s (forum thread title morph).

## Approaches considered

### 1. One plant list

- **A. Server-owned list, Firebase as the phone's offline copy and outbox. ← chosen.**
  Django `garden_calendar.Plant` is the only real list. The server mirrors each
  user's plants and upcoming care into Firestore; the phone reads that mirror
  (offline for free) and writes its changes as queued "action" documents, which
  the server applies in order. Data flows one way (phone → server → mirror), so
  no reconciliation is needed. Firebase stays; nothing the owner relies on is removed.
- **B. Firebase is the phone's real list; the server copies from it.** Rejected:
  two authoritative copies that must be reconciled field by field, forever.
  The reconcile-on-reconnect follow-up from June was never solved for this reason.
- **C. Move everything to Firebase.** Rejected: the web would need Firebase sign-in
  (touching consent, sign-up and deletion rules); scans, quotas and private photo
  storage must stay on Django; reminders and AI profiles would be rebuilt as Cloud
  Functions, which the project doesn't run. Its main win, web offline, isn't wanted.
- An earlier version of A with a custom on-phone store (forum-style) instead of
  Firestore was dropped when the owner chose to keep Firebase.

### 2. Species care suggestions

- **A. AI-generated care profile per species, generated once and stored. ← chosen.**
  On first sight of a species the server generates a profile (watering interval
  in days, fertilizing interval, light, temperature range, humidity range), using
  Plant.id's watering level as a hint when present. Stored on the species and
  reused; editable by the owner in `/cms/`; shown as "suggested"; budget-capped
  like the forum AI features.
- **B. Hand-checked list of ~100 common houseplants.** Most trustworthy, but has
  gaps. A good later complement: hand-check the species the owner actually owns.
- **C. External plant-care data API.** Third-party dependency and uneven
  houseplant coverage. Fallback only if A's quality disappoints.

### 3. Card morph

Web: React Router `viewTransition` + shared `viewTransitionName`, as the forum
does. Phone: Flutter's shared-element transition (Hero or a container-transform),
confirmed against current docs at planning time. The feel is settled by mockups
and a motion test, not by the tool.

## The design

### Data (backend)

- **The plant.** `garden_calendar.Plant` (owner, `plant_species` FK,
  `common_name`, `scientific_name`, `health_status`, notes, `is_active`) is the
  My Plants record. Outdoor-only fields (bed, position, growth stage, planted date
  semantics) are left alone and not shown.
- **Scans attach to plants.** `ScanJob` gains an optional link to the plant it is
  about. Keeping a new scan creates the plant (plus its suggested care tasks) and
  links the scan. A re-scan started from a plant's view is linked to that plant
  when it's created, and doesn't create a new plant. **A re-scan goes through
  keep or dismiss like any new scan** (owner): it starts `undecided`; the
  plant's health and health history change only when it is **kept**; dismiss
  or the 24 h expiry erases it as today and the plant is untouched. *(My call:)*
  an undecided re-scan shows on that plant's expanded card as a pending entry
  with Keep / Dismiss, and in the "New scans" strip labelled "Re-scan of
  (plant name)"; keeping it there adds it to that plant, never a new plant.
- **Current health = latest kept linked diagnosis (or hand-set status).** When a
  linked diagnose scan is kept, the plant's health (status + short summary + date) updates from it.
  Identify-only scans and degraded diagnoses don't change health.
  A new plant starts **Healthy** (owner). **Tapping the health chip lets the
  owner set the status by hand** (owner). The newest of manual or diagnosed
  wins: a hand-set status holds until the next diagnosis, and a later hand
  change overrides a diagnosis. The health history marks each entry as
  "scanned" or "set by you". Mapping *(my call)*: a diagnosis Plant.id calls
  healthy → **Healthy**; otherwise → **Needs attention** with the top issue's
  name as the summary. The hand-pick list is Thriving · Healthy · Needs
  attention · Struggling *(my call; drawn from the existing `health_status`
  values)*. Setting status by hand is an outbox action, so it works offline.
- **Care profile.** A new per-species care profile model (or fields on
  `PlantSpecies`): watering days, fertilizing days, light, temp range, humidity
  range, source (`ai` / `edited`), generated_at. Generation is a Celery task,
  triggered when a plant with a species that has no profile is created, and
  budget-capped with its own counter. Until it arrives, the plant gets the default
  of watering every 7 days, marked "adjust as needed", replaced when the profile lands
  unless the owner has already changed it.
- **Care tasks.** A new plant gets recurring `CareTask`s from the profile:
  watering, and fertilizing. Other task types (pruning, repotting) can be added by hand,
  as the Garden screen allows today. The owner's edits to an interval persist and are
  never overwritten by a later profile.
- **Removing a plant** (owner): erases every linked scan's photos and result,
  as Remove does for a single scan today (`ScanViewSet.remove` / `erase_scan`),
  matching the privacy policy's "kept photos stay until Remove". The plant
  leaves My Plants and the mirror; its care tasks stop and no more reminders
  fire. No archive or restore. *(My call:)* the plant row may be soft-deleted
  (`is_active=False`) for the audit trail, but it holds no photos.
- **Logging care.** "Log watering" writes a `CareLog`, completes the due task,
  and schedules the next one from the **later of the due date and the logged
  time** (owner decision 2026-10-10, todo 457, reconfirmed 2026-12-18): a late
  watering doesn't leave you behind, and an early one doesn't pull the next
  one earlier.
- **One-time migration.** Existing Firestore `identified_plants` and any
  `UserPlant` rows for each user become garden plants (deduplicated by species +
  name per user), linked to their scans where the scan is known. Afterwards the
  Keep path stops writing `identified_plants`; `UserPlant`'s list endpoint and the
  old web page are retired. Existing `garden_calendar.Plant` rows (Garden
  screen) appear in My Plants as they are and join the deduplication; on a
  duplicate, the Garden plant's care schedule wins (hand-set). Plants with a
  `garden_bed` are hidden from My Plants, not deleted. The owner doesn't know
  what data exists (sole user), so *(my call)* the migration command runs
  **`--dry-run` first**, printing every plant it found, every merge and every
  hidden bed plant; the owner reads that before the real run. Nothing is deleted.

### Offline (phone): Firebase mirror + outbox

- **Mirror (server → Firestore).** After any change to a user's plants, tasks,
  logs, profile-derived fields or linked scans, the server writes a denormalized
  copy under `users/{uid}/my_plants/{plant_uuid}` (plant card fields, health,
  next due tasks, recent care log, scan history summaries, photo URLs). Removed
  plants are deleted from the mirror. Writes go through one service, and are
  debounced/coalesced per user so a burst of changes means one write per plant.
- **Outbox (phone → server).** Phone actions (log care, edit schedule, edit
  reminders on/off, rename/notes, remove plant, keep a scan) are written as
  documents under `users/{uid}/my_plants_actions/{action_id}` with a client-made
  id, a type, a payload and a client timestamp. Firestore queues them offline.
  The server applies them **idempotently by action id, in client-timestamp
  order**, then deletes or marks them applied. Rejected actions (e.g. plant
  already removed) are marked with a reason the phone can show once.
- **How the server picks actions up** is left to the builder (see below). Options:
  the phone calls a small "flush" endpoint when it comes back online, a Firestore
  listener in the Celery worker, or a beat sweep. It must work with no Cloud Functions.
  (As built: the flush endpoint is mounted at
  `POST /api/v1/calendar/api/my-plants/actions/flush/`, under the garden_calendar
  router's `calendar/api/` prefix; plans that write `/calendar/my-plants/...` omit `api/`.)
- **Optimistic UI.** Because the phone reads the mirror and writes actions, an
  offline action shows immediately by overlaying pending actions on the mirror
  (Firestore's pending-write metadata), with the existing Offline/Syncing badge.
- **Firestore rules.** Owner-only read on `my_plants`; owner-only create and
  read on `my_plants_actions` with a shape check (read so the phone can show a
  rejection reason); no client writes to `my_plants`.
  Deployed with the project (deploy needs an interactive `firebase login`).
- **Local reminders.** The phone schedules local notifications for the next due
  tasks from the mirror, so reminders fire offline. Server push stays as the
  backup. A task already notified locally isn't pushed again: the phone reports
  what it scheduled, or the server only pushes after a grace window. The builder
  picks one; there must not be double notifications.
- **Needs network:** new scans and re-scans (diagnosis is server-side), and
  generating care profiles. The web is online only.

### API (web + phone online paths)

A My Plants API on the server: list (with today's due tasks), detail (stats,
care tasks, recent log, scan history), log care, edit schedule/reminders, edit
name/notes, remove, start re-scan for a plant. The phone uses the mirror and
outbox instead of most of these. It calls the API directly only for scans.
Built on the existing `garden_calendar` viewsets where they fit.

### Screens (light mode first; layout loosely after the owner's reference)

Reference: an AI-made three-screen concept the owner found (Pinterest). Used for
**layout only**; other design details may be borrowed later.

**My Plants (list)**, phone and web:

```
My Plants                                   (large title, scrolls away)
[ search your plants ]
Needs care today
  💧 Water 2 plants · Monstera, Peace Lily    ›   → Care list page
Your plants
  [photo]     [photo]     [photo]   ...
  Name        Name        Name
  ● Healthy   ● Healthy   ● Needs attention     ← latest re-scan
New scans (keep or dismiss)                     ← only when some wait
```

The current mobile list's card work (#1495: 4:3 photos, accent placeholder,
dashed add tile, summary line, keep-or-dismiss cards) is the base, reshaped
to this layout.

**Care list page**: the reference's Care screen, Today / Upcoming / Done, opened
from the "Needs care today" strip. Not a tab. Tapping a task opens that plant's
expanded card.

**Expanded plant card**, reached by the morph:

```
‹                                            ···
[ large photo ]
Monstera Deliciosa
● Healthy · scanned Dec 3
Care: 💧 Water in 2 days   🌿 Fertilize in 12 days
      ☀ Bright indirect   🌡 18–27 °C   💧 60–80 %   (from species profile)
Health over time: [scan][scan][scan] →
[ Log watering ]  [ Re-scan ]
Settings: watering every [7] days (suggested) · fertilize every [30] · reminders on/off
          name, notes · Remove plant
```

**Morph interaction** (owner): tapping a card lifts it out of the grid, moves it
to the top and grows it to full width. Its photo becomes the large photo, and the
name and health chip stay in view. The rest fades in below. Back or swipe-down
returns it to its slot. Web: the same card expands into a large panel over the
dimmed grid (not a split view). Each expanded plant has its own URL
(`/my-plants/<uuid>` on web, a matching route on the phone) so links and
reminders open straight to it. With reduced motion, the morph becomes a quick fade.

**Mobile navigation:** the Home "Care Schedule" card and the `/garden` route
point at My Plants; reminder pushes open the plant's expanded card (replacing
`gardenFocusProvider` highlighting). The Garden screen is retired once My Plants
covers it. **Web navigation:** My Plants gets a primary nav entry, not only the
user-menu link.

### Design process

1. `impeccable` mockups (comp first) of list, expanded card, care list, web
   list and panel, all in light mode, at the owner's device size, with real-looking plants.
2. A throwaway motion test of the morph on both platforms for the owner to feel.
3. Build with `crafting-ui` (motion, haptics on log and keep, feedback).
4. Check: `verify-ui` on web routes, simulator renders on phone with the owner's
   real data, and an accessibility review (contrast, tap targets, text scaling).

## Delivery shape (suggested slices; each a merged PR)

1. Backend: scan↔plant link, care profiles + generation, My Plants API, log/schedule rules.
2. Backend: Firestore mirror writer + action applier + rules; migration command.
3. Phone: My Plants list + expanded card + morph on the mirror/outbox; local
   reminders; re-scan path; Garden screen folded in.
4. Web: My Plants list + panel morph + care list on the API; nav entry; old page retired.

Phone and web slices 3 and 4 are designed together (same mockups) and can be
built in parallel once 1–2 land.

## Left to the builder

- How the server picks up outbox actions (flush endpoint, worker listener, or
  sweep), within "no Cloud Functions" and "applied in client-time order, idempotently".
- How local and server reminders avoid double-notifying.
- Exact mirror document shape and coalescing.
- Whether the care profile is its own model or fields on `PlantSpecies`.
- The AI model and prompt for profiles, and the budget cap value.
- Flutter transition widget choice, after checking current docs.
- Deduplication rule details for the migration.
