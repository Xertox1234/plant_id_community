# My Plants slice 4b (web re-scan) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The web plant panel gets the **Re-scan** button the approved mockup shows. It opens a sheet where the owner adds photos (Problem required; Leaf, Whole and Flower optional) and starts a health check linked to that plant. The sheet shows the progress, then the verdict with **Keep / Dismiss**. A kept re-scan updates the plant's health exactly as a phone re-scan does.

**Architecture:**

- **Web only. The backend already does all of it:**
  - `POST /api/v1/plant-identification/scans/` takes `plant=<uuid>` (a 404 `plant_not_found` when the plant is gone) and `X-Scan-Decisions: 1`. That header is already in `CORS_ALLOW_HEADERS`, `settings.py:1053`.
  - Polling is `GET scans/<id>/`, Cancel is `POST cancel/`, and the allowance is `GET allowance/`.
  - Keep and Dismiss are already wired on the web (`myPlantsService.keepScan` and `dismissScan`).
- **One module store, `rescanTracker`, holds the user's one running re-scan,** like `careLogQueue`.
  - The server allows one scan at a time per user, so a single slot matches it.
  - Closing the sheet or the panel loses nothing. Polling goes on, and the page reloads its list, its "New scans" strip and the open panel when the scan ends.
- **The sheet is a layer over the panel.** It uses `onLayer('rescan', …)`, so Escape closes it first, as the health picker and the Remove question do.

**Tech Stack:** React 19, TypeScript, React Router 7 (`react-router-dom`), Tailwind 4 (Canopy tokens), axios `apiClient`, Vitest + Testing Library, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-18-my-plants-care-design.md`, section "Scans attach to plants" ("A re-scan goes through keep or dismiss like any new scan"). Slice 4 plan: `docs/superpowers/plans/2026-12-19-my-plants-slice4-web.md`, ruling 2, which deferred this slice. Mockup: `docs/superpowers/mockups/my-plants/index.html` (web panel, `acts2` row: Log watering + Re-scan).

## Decisions for you (rulings this plan makes; overrule any before execution)

1. **A comp comes first** (your mockups-first rule).
   - The approved mockup shows only the Re-scan button, not what happens after it.
   - Task 1 adds one artboard to the existing mockup file: the sheet in its states (choosing photos, uploading, checking, slow, result, refused) at 1280 and 390 wide.
   - You approve it before Task 5 builds the UI. Tasks 2–4 (service, photo prep, tracker) don't depend on it and go ahead meanwhile.
2. **A web re-scan is always a diagnosis**, as on the phone (`app_router.dart:467`).
   - An identify-only re-scan never changes health, so it has no use here and there is no mode switch.
3. **Photos are re-encoded in the browser before upload:** JPEG, at most **1080 px wide**, quality **0.85**, the phone's `maxWidth: 1080, imageQuality: 85`.
   - This keeps a 12 MB camera photo under the server's 10 MB cap.
   - It also turns an iPhone HEIC into a JPEG wherever the browser can decode HEIC (Safari can). The server accepts no HEIC.
   - A photo the browser can't decode gets "This photo can't be read. Try a JPEG or PNG." on its slot.
   - The file input has no `capture` attribute, so a phone browser offers both the camera and the photo library.
4. **The verdict is shown before Keep**, in the sheet.
   - It is one line, as the phone's `scanDiagnosisLine`: the issue name, "Looks healthy" or "Health check didn't run".
   - Closing the sheet without deciding is allowed. The scan then waits as the dashed tile under "Health over time" (already built) until the 24 h expiry.
5. **Try again:**
   - On a **degraded** scan it resends the held photos with `retry_of`, so the charge is refunded, and with `plant` again (`retry_of` does not carry the link).
   - On a **failed** scan it resends the held photos without `retry_of`.
   - After a page reload the photos are gone, so Try again is not offered and the copy says to start a new re-scan.
6. **Finding a running scan again:**
   - **After a page reload:** on the 201 the tracker stores `{ jobId, plantUuid }` in `sessionStorage` (key `myPlants.rescanJob`), and clears it when the job ends or is decided. At module load it adopts that job and polls it. The list endpoint returns finished scans only, so this is the web's own way back.
   - **A 409 `scan_in_progress` with `job_id`** (for example, a phone scan is running): the tracker adopts that job and takes `plantUuid` from `job.plant?.uuid`.
     - When the adopted job is a re-scan **of this plant**, the sheet shows its progress and result as its own.
     - Otherwise (another plant's re-scan, or a phone's first scan, which has no plant) the sheet shows "Another scan is still running. Try again when it's done." with no Keep/Dismiss. Keeping a first scan under a "Re-scanning Monstera" title would create a new plant. That job is decided where it belongs: the "New scans" strip or its own plant's panel.
     - The photos the owner just chose stay in the sheet for the next try.
7. **The allowance is read when the sheet opens.**
   - With no diagnosis left, or Plant.id busy, the sheet shows the phone's refusal copy and the Check button is disabled. Photos can't be added either, so no work is wasted.
   - An active scan counts against the allowance (`counted_created_at`). On the free tier, a phone scan still running therefore reads as "No checks left today" until it ends. That is accepted: the phone shows its own progress.
   - The server's answer still wins: a 429 or 503 on create shows the same copy.
8. **Who holds the photos:**
   - The sheet owns the chosen photos until Check.
   - From Check on, the tracker holds the prepared copies, for Try again.
   - On `cancelled`, the tracker goes back to `idle` with those photos as `heldPhotos`, and the sheet starts its slots from them.
   - When the scan is decided or forgotten, the tracker drops them.
9. **Leaving an end state:** `rescanTracker.forget(scanId?)` returns to `idle`. It fires in four cases:
   - the sheet opens or closes while the tracker is `refused`, `gone`, or `failed` without a retry;
   - the sheet opens while `finished` and `get(job)` shows the scan is no longer `undecided`;
   - a pending tile or a "New scans" tile decides the tracked scan (`forget(scanId)`);
   - the sheet's own Keep/Dismiss succeeds (`decided()` is `forget()`).

   A finished scan left undecided stays in the tracker, so reopening the sheet shows its result again.
10. **Review:** the PR gets `/code-review medium` (P2: it uploads user photos and spends the shared Plant.id quota), two rounds.

## Global Constraints

- **Copy (verbatim from the phone where it exists):**
  - Button: "Re-scan". Sheet title: "Re-scanning {name}".
  - Slot chips: "Problem" · "Leaf" · "Whole" · "Flower". Slot prompts: "Point at the problem" · "Now the whole leaf" · "Whole plant" · "A flower, if it has one". The Problem slot is marked required.
  - Uploading: "Uploading…". Checking: "Checking your plant…".
  - Slow: "This scan is taking a little longer than usual.", with "Wait" and "Cancel".
  - Failed: "We couldn't check your plant", with "Try again".
  - Cancel failed: "Couldn't cancel the check. Try again."
  - Verdict: the issue name · "Looks healthy" · "Health check didn't run".
  - Result buttons: "Keep" · "Dismiss".
  - Refusals:
    - `allowance_exhausted`, not premium: "No checks left today · Go premium for {premium_diagnose_limit}"
    - `allowance_exhausted`, premium: "You've used today's {limit} checks. More at {time}."
    - `plant_id_busy`: "Plant checks are busy right now, try again later"
    - other: "Couldn't start the check. Try again."
  - Allowance line before starting: "{n} check left today" / "{n} checks left today".
  - Gone plant: "It may have been removed on another device." (the panel's existing gone state).
- **Times:** `{time}` is `resets_at` in local time, `toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })`.
- **Request shape for create:**
  - The fields are `mode=diagnose`, `utc_offset_minutes = -new Date().getTimezoneOffset()`, `plant=<uuid>`, optionally `retry_of=<scan id>`, and one file part per role named `problem|leaf|whole|flower`, with filename `{role}.jpg` and type `image/jpeg`.
  - It sends the header `X-Scan-Decisions: 1`. Without it the scan starts `kept`, which skips keep-or-dismiss: an anti-goal.
- **Multipart through `apiClient`:**
  - The instance default `Content-Type: application/json` makes axios JSON-stringify a `FormData` body and drop the files (`axios/lib/defaults/index.js:56`).
  - So the create call passes `headers: { 'Content-Type': 'multipart/form-data' }` (axios then lets the browser add the boundary) and `timeout: 120_000`.
- **Polling:** every **3 s**. On a failed poll the wait doubles, up to **60 s**, and resets on success (the phone's `scanJobPollInterval` and `scanJobPollBackoffCap`). Wait/Cancel shows once `allowance.slow_after_seconds` (default 45) have passed since the upload finished.
- **Terminal statuses:**
  - `done` and `degraded` are finished.
  - `failed` is a failure.
  - `cancelled` returns the sheet to the photo step with the photos kept.
  - An unknown status reads as `failed`.
- **Project rules:**
  - Import from `react-router-dom`; keep timers in `useRef` or the module store, never `useState`.
  - Every request goes through `apiClient`. Service tests use `web/src/tests/apiClientHarness.ts`.
  - The `docs/rules/react.md`, `typescript.md` and `testing.md` checklists apply.
- **Design:** Canopy tokens only (no hex), light mode first, nothing broken in dark. Build with `crafting-ui`; verify with `impeccable shot` at 1280 and 390, plus an accessibility review (focus order in the sheet, labelled file inputs, `aria-live` on progress), before reporting done.
- **Reduced motion:** progress is a static label and spinner; no travelling animation.
- **Public repo:** test fixtures use made-up plants and generated images only.

## Review Focus

1. **A HEIC or a large camera photo from a phone browser.** Expected: it is re-encoded to a JPEG under 10 MB and uploads, or it gets the "can't be read" message on its slot. Never a server 400 the owner can't act on. *Test: Task 3, `prepareScanPhoto` throws `ScanPhotoUnreadable` when decoding fails; Task 5, the slot shows the message.*
2. **The panel closed, or the page left, mid-scan.** Expected: polling goes on, and when the scan ends the list, the "New scans" strip and any open panel reload, so the tile is there. *Test: Task 4, `finishes after the sheet unsubscribes`; Task 6, `list reloads when the tracked scan finishes`.*
3. **The plant removed on another device between opening the sheet and pressing Check.** Expected: the 404 `plant_not_found` becomes `MyPlantGone`, and the panel shows its gone state. No scan is charged: the server checks the plant first. *Test: Task 2, `create maps plant_not_found to MyPlantGone`; Task 6, `re-scan of a gone plant shows the gone state`.*
4. **The network drops while checking.** Expected: polls back off (3, 6, 12 … 60 s), the sheet keeps "Checking your plant…", and it recovers by itself. *Test: Task 4, `poll failures back off and recover`.*
5. **A double click on Check, or Check pressed while a phone scan runs.** Expected: one request, and a 409 adopts the running job rather than showing an error. *Test: Task 4, `start while active is ignored` and `409 adopts the running job`.*

---

### Task 1: Comp of the re-scan sheet (owner gate)

**Files:**

- Modify: `docs/superpowers/mockups/my-plants/index.html` (append one artboard section after the web panel artboards)

- [ ] **Step 1:** Run `impeccable` (buildPath = comp) on the existing mockup file. Add artboard "5 · Re-scan (web)" showing the sheet over the panel at 1280 and as a full-screen sheet at 390, in these states:
  - photos chosen (Problem filled, Leaf empty);
  - uploading;
  - checking;
  - slow (Wait / Cancel);
  - result "Leaf spot" with Keep / Dismiss;
  - refused ("No checks left today · Go premium for 3", Check disabled).

  Use the copy from Global Constraints verbatim, the made-up plant "Monstera", and the Canopy tokens already in the file.
- [ ] **Step 2:** Render it with `impeccable shot` at 1280 and 390 and look at both. Fix what one look shows.
- [ ] **Step 3: Commit.** `docs(my-plants): re-scan sheet comp for slice 4b`
- [ ] **Step 4: STOP for the owner's approval** of the artboard. Tasks 2–4 may run meanwhile; Task 5 waits. Record his changes in the ledger as rulings.

### Task 2: Scan job types and service

**Files:**

- Create: `web/src/types/scans.ts`
- Create: `web/src/services/scanJobService.ts`
- Test: `web/src/services/scanJobService.test.ts`
- Modify: `web/src/services/myPlantsService.ts` (export the existing `translate` as `translateWriteError`; no behaviour change)

**Interfaces:**

- Produces, in `types/scans.ts`:
  - `type ScanRole = 'problem' | 'leaf' | 'whole' | 'flower'`, and `DIAGNOSE_ROLES: readonly ScanRole[] = ['problem','leaf','whole','flower']`.
  - `type ScanStatus = 'pending' | 'processing' | 'done' | 'degraded' | 'failed' | 'cancelled'`.
  - `interface ScanDiagnosis { state: string; name: string | null; probability: number | null; description: string | null }`.
  - `interface ScanJob { id: string; mode: 'diagnose' | 'identify'; status: ScanStatus; charged_as: string; result: { plant_name: string; scientific_name: string; diagnosis: ScanDiagnosis | null } | null; cover_photo: string | null; created_at: string; decision: string; plant: { uuid: string; is_active: boolean } | null }`.
  - `interface ScanAllowance { is_premium: boolean; diagnose: { remaining: number; limit: number }; resets_at: string; plant_id_available: boolean; slow_after_seconds: number; premium_diagnose_limit: number }`.
- Produces, in `scanJobService.ts`:
  - `class ScanRefused extends Error { code: 'allowance_exhausted' | 'plant_id_busy' | 'scan_in_progress'; kind?: string; jobId?: string }`.
  - `class ScanPhotoRejected extends Error { byRole: Partial<Record<ScanRole, string>> }`, for a 400 keyed by role.
  - `scanJobService.allowance(): Promise<ScanAllowance>`
  - `scanJobService.createRescan(plantUuid: string, photos: Partial<Record<ScanRole, Blob>>, opts?: { retryOf?: string; onProgress?: (fraction: number) => void }): Promise<ScanJob>`
  - `scanJobService.get(id: string): Promise<ScanJob>`
  - `scanJobService.cancel(id: string): Promise<ScanJob>`
  - Failures:
    - 404 on create is `MyPlantGone`; a 404 on `get`/`cancel` is not plant-scoped.
    - 409/429/503 with one of the three codes is `ScanRefused`.
    - A 429 without `allowance_exhausted` (the 100/h burst limit) and everything else go through `translateWriteError`.

- [ ] **Step 1: Write the failing tests** (adapter harness; `vi.mock('../utils/csrf', …)` as the other service tests do):
  - `create sends multipart, not JSON`:
    - `config.data instanceof FormData`;
    - `data.get('mode') === 'diagnose'`, `data.get('plant') === 'p-1'`, `data.get('utc_offset_minutes')` is a string number;
    - `(data.get('problem') as File).name === 'problem.jpg'`, and `.type === 'image/jpeg'`;
    - no `leaf` part when none was given;
    - `config.headers['X-Scan-Decisions'] === '1'`, `config.timeout === 120000`.
  - `create sends retry_of only when given`.
  - `create maps plant_not_found to MyPlantGone` (404 body `{code:'plant_not_found'}`).
  - `create maps allowance_exhausted to ScanRefused` (429 `{code, kind:'diagnose'}`); `plant_id_busy` (503); `scan_in_progress` (409 `{job_id:'j-9'}` gives `jobId === 'j-9'`).
  - `create maps a burst 429 without a code to rate_limited` (`MyPlantsWriteError`, kind `rate_limited`).
  - `create maps a role-keyed 400 to ScanPhotoRejected`. The fixture is the real envelope from `apps/core/exceptions.py` (validation errors go under `errors`, as `test_scan_api.py:641` asserts): `{code: 'invalid', message: '…', status_code: 400, errors: {problem: ['Not a readable image.']}}` gives `byRole.problem === 'Not a readable image.'`. A 400 whose `errors` has no role key is `MyPlantsWriteError('invalid')`.
  - `get 404 is not MyPlantGone`.
  - `allowance sends utc_offset_minutes`.
- [ ] **Step 2: Run them; expect them to fail.** Run `cd web && npx vitest run src/services/scanJobService.test.ts`. Expected: FAIL, module not found.
- [ ] **Step 3: Implement** the types and service. The error body is the project's flattened envelope: `code`, plus `job_id`/`kind` at the top level (see `_error` in `backend/apps/plant_identification/api/scan_views.py:177`).
- [ ] **Step 4: Run** the new test file plus `src/services/myPlantsService.test.ts`. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(web): scan job service for re-scans (multipart create, poll, cancel, allowance)`

### Task 3: Photo preparation and scan copy

**Files:**

- Create: `web/src/utils/scanPhoto.ts`, `web/src/utils/scanCopy.ts`
- Test: `web/src/utils/scanPhoto.test.ts`, `web/src/utils/scanCopy.test.ts`

**Interfaces:**

- Produces:
  - `scaledSize(width: number, height: number, maxWidth = 1080): { width: number; height: number }`. It never upscales and rounds to integers.
  - `class ScanPhotoUnreadable extends Error`, with message "This photo can't be read. Try a JPEG or PNG."
  - `prepareScanPhoto(file: File, deps?: { decode?: (f: Blob) => Promise<ImageBitmap>; encode?: (bmp: ImageBitmap, w: number, h: number) => Promise<Blob> }): Promise<Blob>`. Defaults: `createImageBitmap(file, { imageOrientation: 'from-image' })`, and an `OffscreenCanvas` (or a `<canvas>` when absent) `convertToBlob`/`toBlob` with `'image/jpeg', 0.85`. Any decode or encode failure throws `ScanPhotoUnreadable`. jsdom has no canvas, so the tests use the `deps` seam.
  - `diagnosisLine(job: ScanJob): string`, as the phone's `scanDiagnosisLine` (`short_scan_card.dart:25`).
  - `refusalMessage(e: ScanRefused, allowance: ScanAllowance | null): string | null`, with the Global Constraints copy. `scan_in_progress` gives null.
  - `allowanceLine(a: ScanAllowance): string`.

- [ ] **Step 1: Write the failing tests:**
  - `scaledSize(4032, 3024)` gives `{width:1080,height:810}`; `scaledSize(800, 600)` gives `{800,600}`; `scaledSize(3024, 4032)` gives `{1080,1440}`.
  - `prepareScanPhoto` passes the scaled size to `encode`.
  - `prepareScanPhoto` throws `ScanPhotoUnreadable` when `decode` rejects.
  - `diagnosisLine`:
    - degraded → "Health check didn't run";
    - found + name "Leaf spot" → "Leaf spot";
    - healthy → "Looks healthy";
    - unavailable or null diagnosis → "Health check didn't run".
  - `refusalMessage`:
    - free exhausted → "No checks left today · Go premium for 3";
    - premium exhausted → "You've used today's 3 checks. More at " + the local time + ".";
    - busy → the busy copy;
    - `scan_in_progress` → null.
  - `allowanceLine` gives "1 check left today" and "2 checks left today".
- [ ] **Step 2: Run them; expect them to fail.** Run `npx vitest run src/utils/scanPhoto.test.ts src/utils/scanCopy.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement** both modules.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(web): re-scan photo preparation (1080 px JPEG) and phone-matched scan copy`

### Task 4: The re-scan tracker (module store) and its hook

**Files:**

- Create: `web/src/services/rescanTracker.ts`, `web/src/hooks/useRescan.ts`
- Test: `web/src/services/rescanTracker.test.ts`

**Interfaces:**

- Consumes: Task 2's `scanJobService` and error classes; Task 3's `refusalMessage`.
- Produces:
  - The state type:

    ```ts
    type RescanState =
      | { phase: 'idle' }
      | { phase: 'uploading'; plantUuid: string; progress: number }
      | { phase: 'checking'; plantUuid: string | null; job: ScanJob; slow: boolean }
      | { phase: 'finished'; plantUuid: string | null; job: ScanJob; canRetry: boolean }
      | { phase: 'failed'; plantUuid: string | null; job: ScanJob | null; canRetry: boolean }
      | { phase: 'refused'; plantUuid: string; refusal: ScanRefused }
      | { phase: 'gone'; plantUuid: string };
    ```

  - `rescanTracker.getState(): RescanState`, `subscribe(listener: () => void): () => void` (for `useSyncExternalStore`).
  - `start(plantUuid: string, photos: Partial<Record<ScanRole, Blob>>, slowAfterSeconds: number): Promise<void>`. It does nothing while uploading or checking. It holds the photos for a retry.
  - `retry(): Promise<void>`, which resends the held photos (with `retryOf` when the job is degraded).
  - `cancel(): Promise<void>`. The answer decides the state: `cancelled` → `idle` with `heldPhotos`; `done`/`degraded` (it finished first) → `finished`; `failed` → `failed`. When the request fails, the state is kept and the method throws.
  - `wait()`, which clears `slow` and restarts the slow clock.
  - `decided(): void`, which goes back to `idle` and drops the photos once the sheet's Keep or Dismiss succeeded.
  - `onFinish(listener: (job: ScanJob) => void): () => void`, fired once per job when it reaches `finished` or `failed`.
  - `forget(scanId?: string): void`: returns to `idle` and drops the held photos and the `sessionStorage` entry. With a `scanId`, only when it is the tracked job. `decided()` is `forget()`.
  - `heldPhotos(): Partial<Record<ScanRole, Blob>>`.
  - `adoptStored(): void`, which runs at module load and adopts the job in `sessionStorage['myPlants.rescanJob']`, if any.
  - `__resetForTests()`.
  - `useRescan(): RescanState & { tracker: typeof rescanTracker }`.

- [ ] **Step 1: Write the failing tests** (fake timers; `scanJobService` mocked):
  - `start uploads, then polls every 3 s until done`: the state goes `uploading` → `checking` → `finished`. `get` is called at 3 s and at 6 s.
  - `slow after slow_after_seconds`: with 45, `slow` is false at 44 s and true at 45 s; `wait()` resets it.
  - `poll failures back off and recover`: three rejected `get`s are spaced 3, 6 and 12 s apart, then success polls at 3 s again; the state stays `checking` throughout.
  - `start while active is ignored`: a second `start` during `uploading` makes no second `createRescan` call.
  - `409 adopts the running job`: create rejects `ScanRefused('scan_in_progress', jobId 'j-9')`, so the state is `checking` with the `get('j-9')` job and `plantUuid` from its `plant.uuid` (null for a first scan).
  - `refusal is held`: create rejects `allowance_exhausted`, so the phase is `refused`.
  - `gone`: create rejects `MyPlantGone`, so the phase is `gone`.
  - `degraded retry sends retry_of and plant`: `createRescan` is called with `('p-1', samePhotos, {retryOf: 'j-1'})`.
  - `failed retry resends without retry_of`.
  - `cancelled returns to idle and keeps photos` (`heldPhotos()` returns them).
  - `cancel answered with done goes to finished`.
  - `forget(otherId) does nothing; forget(trackedId) returns to idle`.
  - `stores the job in sessionStorage on 201 and clears it when it ends`.
  - `adoptStored picks up a stored job after a reload` (seed `sessionStorage`, call `adoptStored()`, and `get` is polled).
  - `finishes after the sheet unsubscribes`: no subscriber, and `onFinish` still fires once.
  - `unknown status reads as failed`.
- [ ] **Step 2: Run them; expect them to fail.** Run `npx vitest run src/services/rescanTracker.test.ts`. Expected: FAIL.
- [ ] **Step 3: Implement.** The poll timer and the slow timer are module-level handles, cleared on every phase change. Nothing polls in `idle`, `refused` or `gone`.
- [ ] **Step 4: Run** the test file. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(web): re-scan tracker: one running scan, 3 s polls with backoff, retry, cancel, adopt on 409`

### Task 5: The re-scan sheet (after the owner approves Task 1)

**Files:**

- Create:
  - `web/src/components/myPlants/rescan/RescanSheet.tsx`
  - `web/src/components/myPlants/rescan/PhotoSlots.tsx`
  - `web/src/components/myPlants/rescan/RescanResult.tsx`
- Test: `web/src/components/myPlants/rescan/RescanSheet.test.tsx`

**Interfaces:**

- Consumes: Tasks 2–4.
- Produces: `RescanSheet({ plantUuid, plantName, onClose, onDecided, onGone }: { plantUuid: string; plantName: string; onClose: () => void; onDecided: () => void; onGone: () => void })`.
  - The sheet:
    - is a `role="dialog"` `aria-modal` labelled by its title;
    - takes focus with `useModalFocus` and handles its own Escape;
    - is centred over the panel at md and up, and full-screen below 768 px.
  - It reads the allowance once on mount, and it renders from `useRescan()`:
    - **idle:** the allowance line plus `PhotoSlots`. Check is disabled until Problem is set, and while preparing a photo.
    - **refused:** the refusal copy.
    - **uploading:** "Uploading…" plus a progress bar.
    - **checking:** "Checking your plant…" (`aria-live="polite"`), with Wait/Cancel when slow.
    - **finished:** `RescanResult` (the verdict line, the cover photo, Keep/Dismiss, Try again when `canRetry` and the job is degraded).
    - **failed:** the failed copy, with Try again when `canRetry`.
    - **gone:** calls `onGone`.
  - A state whose `plantUuid` is not this plant (null included) shows "Another scan is still running. Try again when it's done." with no Keep/Dismiss (ruling 6). The photo slots stay filled.
  - On open and on close, the sheet calls `forget()` per ruling 9.
  - `PhotoSlots({ value, onChange, errors, disabled }: { value: Partial<Record<ScanRole, Blob>>; onChange: (role: ScanRole, blob: Blob | null) => void; errors: Partial<Record<ScanRole, string>>; disabled: boolean })`:
    - one labelled `<input type="file" accept="image/*">` per role, with the chip and prompt copy;
    - a preview from `URL.createObjectURL`, revoked on change and unmount;
    - a Remove button per filled slot.
  - Keep/Dismiss call `myPlantsService.keepScan`/`dismissScan`, then `rescanTracker.decided()` and `onDecided()`.

- [ ] **Step 1: Write the failing tests** (`rescanTracker` and services mocked; `prepareScanPhoto` mocked to resolve a Blob):
  - `Check is disabled until a Problem photo is chosen`.
  - `choosing an unreadable photo shows the message on that slot`.
  - `Check starts the tracker with the prepared photos`.
  - `refused allowance disables Check and shows the copy` (allowance `diagnose.remaining: 0`, not premium, limit 3).
  - `checking shows the live status, and Wait/Cancel when slow`.
  - `Cancel failure shows "Couldn't cancel the check. Try again."`
  - `result shows the verdict and Keep calls keepScan then onDecided`.
  - `Dismiss calls dismissScan then onDecided`.
  - `a Keep failure keeps the result and shows the message`.
  - `Escape closes the sheet, not the panel` (the panel's `onClose` is not called).
  - `gone calls onGone`.
  - `another plant's running scan shows the busy copy and no Keep`.
  - `reopening after closing undecided shows the result again`.
  - `opening when the finished scan was decided elsewhere starts fresh` (`get` answers `decision: 'kept'`).
- [ ] **Step 2: Run them; expect them to fail.** Run `npx vitest run src/components/myPlants/rescan`. Expected: FAIL.
- [ ] **Step 3: Implement** the sheet with `crafting-ui`, to the approved artboard.
- [ ] **Step 4: Run** the same command. Expected: PASS.
- [ ] **Step 5: Commit.** `feat(web): re-scan sheet: photo slots, progress, verdict, keep or dismiss`

### Task 6: Wire it into the panel and the page

**Files:**

- Modify:
  - `web/src/components/myPlants/PlantActions.tsx`: an `onRescan: () => void` prop, and the mockup's `acts2` row (Log watering primary and wider; Re-scan outline with the scan icon).
  - `web/src/pages/myPlants/PlantPanel.tsx`: open state, `onLayer('rescan', open)`, and render `RescanSheet`. `onDecided` reloads the detail, list and scans; `onGone` sets the gone state.
  - `web/src/pages/myPlants/MyPlantsPage.tsx`: subscribe to `rescanTracker.onFinish` and reload the list and scans.
  - `web/src/pages/myPlants/PlantPanel.tsx`: also reloads its detail on `onFinish` when the finished job's plant is this plant.
  - `PlantActions`: while the tracker checks this plant, a status line under the buttons, "Checking your plant…", which reopens the sheet.
  - `web/src/components/myPlants/PendingScanTile.tsx`: after a successful decision, call `rescanTracker.forget(scan.id)` before `onDecided`. This covers both the panel's tile and the "New scans" tile.
- Test:
  - `web/src/pages/myPlants/PlantPanel.actions.test.tsx` (extend)
  - `web/src/pages/myPlants/MyPlantsPage.test.tsx` (extend)
  - `web/src/components/myPlants/PlantCard.test.tsx` (unchanged; it must still pass)

- [ ] **Step 1: Write the failing tests:**
  - `Re-scan opens the sheet titled "Re-scanning Monstera"`.
  - `Escape with the sheet open closes only the sheet`.
  - `re-scan of a gone plant shows the gone state` (the tracker goes to `gone`, so the panel shows "It may have been removed on another device.").
  - `a decided re-scan reloads detail, list and scans`.
  - `list reloads when the tracked scan finishes` (MyPlantsPage: emit `onFinish`, and `list` plus `undecidedScans` are called again).
  - `the panel shows "Checking your plant…" while this plant is being checked`.
  - `deciding the tracked scan on a tile forgets it` (PendingScanTile: Keep resolves, then `forget` is called with the scan id).
- [ ] **Step 2: Run them; expect them to fail.** Run `npx vitest run src/pages/myPlants`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement** the wiring.
- [ ] **Step 4: Run the whole web suite and gates.** Run `cd web && npx vitest run && npx tsc --noEmit && npm run lint && npm run check:classes`. Expected: all pass, with the same test count plus the new ones.
- [ ] **Step 5: Commit.** `feat(web): Re-scan in the plant panel; page and panel reload when a re-scan ends`

### Task 7: End-to-end check, visual check, docs

**Files:**

- Modify: `web/e2e/my-plants.spec.ts` (a new test in the existing `chromium-my-plants` project)
- Modify: `docs/LEARNINGS.md` (one entry: the axios JSON default swallows `FormData`)

- [ ] **Step 1: Write the e2e test** `re-scan from the panel: check, verdict, keep`.
  - It uses Playwright `page.route` stubs so no Plant.id quota is spent:
    - `GET **/scans/allowance/**` answers remaining 1 of 1;
    - `POST **/scans/` answers 201 `{status:'pending', id:'e2e-scan'}`. The handler answers POST only and calls `route.fallback()` for anything else, so the page's `GET scans/?decision=undecided` still reaches the seeded server;
    - `GET **/scans/e2e-scan/` answers `processing` once, then `done` with diagnosis `{state:'found', name:'Leaf spot'}`;
    - `POST **/scans/e2e-scan/keep/` answers 200.
  - It sets the Problem input with a generated 64×64 PNG (`Buffer` from a fixed base64), presses Check and expects "Checking your plant…", then "Leaf spot". It presses Keep and expects the sheet to close.
  - It also asserts the POST body is multipart and contains `name="plant"` and `name="problem"; filename="problem.jpg"` (from `request.postDataBuffer()`).
- [ ] **Step 2: Run it.** Use system Chrome as in slice 4 (a throwaway config with `channel: 'chrome'`, no video or trace, Firefox projects filtered out; delete the config afterwards): `npx playwright test e2e/my-plants.spec.ts -c <throwaway>`. Expected: PASS.
- [ ] **Step 3: Visual and accessibility check.**
  - Run `impeccable shot` of the panel and of each sheet state at 1280 and 390, using the local seed (`seed_my_plants_e2e`) and stubbed scan states. Compare with the Task 1 artboard.
  - Then run the accessibility review: tab order through the slots, labels on the inputs, visible focus, live region, contrast of the dashed slot border.
  - Fix what one look shows; look once more.
- [ ] **Step 4: Write the LEARNINGS entry.** Add one dated paragraph: "apiClient's JSON default turns a FormData body into JSON; multipart calls must set `Content-Type: multipart/form-data` per call", citing `scanJobService.test.ts` `create sends multipart, not JSON`.
- [ ] **Step 5: Commit.** `test(web): e2e re-scan with stubbed scan API; learnings: FormData under a JSON default`

## Not covered locally (say so when reporting)

- A real diagnosis: Plant.id is stubbed in e2e, and the app-wide cap is about one diagnosis a day.
- Photo upload to the private R2 bucket in production.
- HEIC from iPhone Safari, and Android Chrome's camera picker.

The owner checks all three on production after merge, with a real plant. That spends his one free diagnosis.

## Follow-ups (not this slice)

- The list page's "New scans" tile shows no verdict before Keep. It is the same tile as the phone's short card minus the verdict line; add it if the owner wants it.
