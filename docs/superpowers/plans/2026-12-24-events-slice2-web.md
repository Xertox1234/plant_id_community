# Events Slice 2 (Web Section) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** People can browse, open, reply to, publish, edit, cancel and put back events on the web.

**Architecture:** The backend first gains what the owner decided after slice 1: editing a cancelled event, putting a cancelled date or event back on, and a "back on" email. The web section is then a set of pages under `/events` over one service module (`eventsService`). The list route stays mounted under the event route, so an event opened from the list on a wide screen is a side panel and any other visit is a full page.

**Tech Stack:** Django, DRF, Celery, PostgreSQL; React 19, TypeScript, react-router-dom 7, Tailwind 4, axios, lucide-react, Vitest, Playwright. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-23-events-design.md`

**Mockups (approved by the owner 2026-12-24):** `main.tsx` and `data.ts` in `.claude/worktrees/vigilant-shannon-7c2df7/.impeccable/mocks/events/`, relative to the main checkout. Git ignores them, so a fresh worktree does not have them: give implementers the absolute path. They are the visual authority for every web task: layout, copy, spacing, states. Build with `node node_modules/vite/bin/vite.js build` there. Copy the markup's structure and classes, not its state handling.

**Delivery:** three PRs, each from fresh `origin/main` after the one before it merged.

| PR | Tasks | What ships |
|---|---|---|
| A | 1–4 | Backend: edit after cancelling, back on, emails, privacy text |
| B | 5–10 | Web: list, event page and panel, replies, report, calendar, notice switches |
| C | 11–14 | Web: create, edit, cancel, put back on; end-to-end check |

PR A builds on <https://github.com/Xertox1234/plant_id_community/pull/1526>, merged 2026-12-24.

## Global Constraints

- `backend/packages/` never imports `apps/`; `wagtail_events` never imports `wagtail_forum`.
- Every write goes through `wagtail_events.services`, which locks the event, then its dates. One write sends at most one `event_changed`; one edit gives each person one notice.
- Other people see usernames, never first or last names.
- `LEGAL_POLICY_VERSION` does not change. Privacy text changes in `en`, `es` and `fr` together.
- Import from `react-router-dom`, never `react-router`. Timers live in `useRef`.
- Member-written URLs reach an `href` only through `safeExternalUrl`. Descriptions render as text, never HTML.
- Canopy tokens and existing components (`Button`, `Card`, `Chip`, `ConfirmDialog`). No raw colours, no eyebrow above a heading, no nested cards, no one-sided accent bars. Tap targets at least 44 px on phones; text contrast at least 4.5:1; light and dark both checked.
- Times come from the API's `local_start` / `local_end` strings for in-person events, because older browsers do not know Alberta stopped changing its clocks. Only online events use the viewer's zone.
- "Create forum thread" is slice 3: no trace of it here.
- Tests first. Run `npm run type-check`, `npm run lint` and `npx vitest run` in `web/` before each web commit; in `backend/` the events, users and core suites.
- `docs/` is public: no personal details, no Luma screenshots. Commits end with the attribution trailer the session supplies.

- Web tasks that draw a screen (6–8, 11–13) use the `crafting-ui` skill while building and one `verify-ui` look at that screen before their commit.

**Running backend things.** From this worktree's `backend/`, with the main checkout's venv, then `python -m pytest <path>`:

```bash
export PYTHONPATH="$PWD/packages/wagtail_events:$PWD/packages/wagtail_forum"
export PATH="$PWD/../../../../backend/venv/bin:$PATH"
```

## Review Focus

1. **A host cancels one Saturday, later cancels the whole market, then puts the market back on:** the Saturday they cancelled first stays cancelled. (Task 1)
2. **A host moves the market from 9 to 10 AM while one date is cancelled, then puts that date back on:** it returns at 10 AM, and the notice says 10. (Task 1)
3. **Cancel and put back on within a minute, before the first notice left:** nobody gets a "back on" push or email about a cancellation they never heard of. (Task 3)
4. **A weak connection drops the answer to Publish and the host presses it again:** one event, and the photo is attached to it. (Task 11)
5. **Back button after opening an event from a filtered, scrolled list:** same filters, same rows loaded, same place in the list, on a phone too. (Task 8)

## Decisions this plan makes

- **A cancelled event takes edits to its details, photo and date notes, not its dates.** Changing dates while it is off would create live dates inside a cancelled event. The host puts it back on, then changes the dates.
- **Putting an event back on restores the dates that cancellation took off, and only those still to come or under way.** Dates cancelled one at a time stay off, each with its own "Put it back on".
- **A restored date takes the event's current times**, unless the host had given that date its own.
- **A date whose day has left the repeat schedule can't be put back on.** The button is not offered; the API answers 409.
- **"Back on" emails go to members attending a restored date,** following the event email switch.
- **No "back on" where the cancellation never arrived.** On each channel, if the member's cancellation was overtaken or was still waiting, the "back on" is dropped too, unless the time or place is different now.
- **A place changed while a date was off is announced with the "back on"** ("New place: …"), as nobody was told at the time.
- **When one edit both brings dates back and moves others, the member hears "Back on" first** (today it says "New time"), so the email is about the date they were told was off.
- **Event notices get their own section in Settings,** not a row in the forum's grid as the mockup drew it: they are saved elsewhere, and the forum's master switch does not control them.
- **The dialog for turning off repeats says "anyone attending them is told"** instead of the mockup's exact head count. The cancel dialog keeps exact counts, from a new host-only field.
- **Pressing the reply you already gave withdraws it.**
- **"Hosting" shows for anyone who can create or has ever hosted,** so a member whose premium ended still finds their events.

## File Structure

```
backend/packages/wagtail_events/wagtail_events/
  models.py, migrations/0002_*.py   EventDate.cancelled_with_event, place_changed_while_off
  services.py                       restore_event, restore_date, edits while cancelled
  schedule.py                       scheduled_times
  api/{views,urls,serializers,queries}.py
backend/apps/events_host/           throttled restore views, notice order, back-on email

web/src/types/events.ts             wire types
web/src/services/eventsService.ts   every request, and its error classes
web/src/utils/eventDates.ts         every date and time string on screen
web/src/utils/eventForm.ts          form state <-> request body, field errors, repeat preview
web/src/hooks/useEvents.ts          useEventOptions, useEventList, useEvent
web/src/components/events/          EventCover, EventCard, EventFilters, EventBody, ReplyCard,
                                    Attendees, OtherDates, ReportDialog, EventDialog, HostBar,
                                    ChoiceDialog, EditDateDialog, EventForm
web/src/pages/events/               EventsPage, EventPage, EventPanel, CreateEventPage, EditEventPage
web/src/components/settings/EventNotificationsSection.tsx
```

---

## PR A: backend

### Task 1: Put a cancelled event or date back on

**Files:**

- Modify: `models.py`, `services.py`, `schedule.py`, `form_mapping.py` (in `wagtail_events/`); create migration `0002_eventdate_back_on.py`
- Test: `wagtail_events/tests/test_restore.py`; extend `tests/test_schedule_edits.py`, `tests/test_calendar_file.py`

**Interfaces — produces:**

- `EventDate.cancelled_with_event: BooleanField(default=False)`: set on the rows `cancel_locked_event` cancels, cleared on restore.
- `EventDate.place_changed_while_off: BooleanField(default=False)`: set by `update_event` on every cancelled date not yet over when the place changes. Every restore, by a repeat-rule edit too, sends `place_changed=True, venue_changed=True` when a restored row has it.
- `services.restore_event(event: Event, *, actor: AbstractBaseUser | None) -> Event`
- `services.restore_date(event_date: EventDate, *, actor: AbstractBaseUser | None) -> EventDate`
- `schedule.scheduled_times(event: Event) -> dict[date, Occurrence]`: the current schedule by local day.
- New `EventError` codes: `not_cancelled` ("This is not cancelled."), `event_cancelled` ("Put the event back on first."), `not_in_schedule` ("That day is no longer in the schedule.").

Rules:

- `restore_event` locks the event. Status must be `CANCELLED`: `LIVE` raises `not_cancelled`, `REMOVED` raises `not_live`. No date with `ends_at > now` raises `event_over`. It sets `LIVE`, restores rows with `cancelled_with_event=True` and `ends_at > now`, and sends one `event_changed` of kind `RESTORED` for them. With no such row it still goes `LIVE` and sends nothing.
- `restore_date` needs a `LIVE` event (`event_cancelled` when it is cancelled), a cancelled row (`not_cancelled`) that has not ended (`date_over`), on a day in `scheduled_times` (`not_in_schedule`). Unless `time_overridden`, the row takes that day's scheduled times when their start is still to come. A row whose own start has passed keeps its times.
- `_match_dates`: a row the host cancelled by hand with hand-set times has them converted by `_hand_set_times` on a zone edit, as other rows already do. Today it is skipped, which nobody could see while cancelling was final.
- Every restore clears `cancelled_at`, `cancelled_by_rule`, `cancelled_with_event` and `place_changed_while_off`.

- [ ] **Step 1: Write the failing tests** in `test_restore.py`, using the builders in the package's existing service tests:

| Test | Asserts |
|---|---|
| `test_event_comes_back_with_the_dates_it_took_off` | status `live`; every upcoming row has `cancelled_at is None`; one signal, all kinds `RESTORED`, attendees listed |
| `test_date_cancelled_earlier_stays_cancelled` | cancel date 2, cancel event, restore event: only date 2 is still cancelled |
| `test_date_comes_back_at_the_events_new_time` | cancel date, edit series 9:00→10:00, restore date: local start 10:00; the `DateChange` has old 9:00 and new 10:00 |
| `test_hand_set_time_survives_cancel_zone_edit_and_restore` | hand-set 11:00 stays 11:00 on the new zone's clock |
| `test_day_dropped_from_the_rule_is_refused` | code `not_in_schedule` |
| `test_single_event_round_trip` | `cancel_date` on a single event, then `restore_event`: live, same instants |
| `test_place_changed_while_off_is_sent_with_the_restore` | for a hand-cancelled date of a live event: change the venue, restore the date, `place_changed` is true and the flag is cleared; without the edit it is false |
| `test_replies_survive` | attending rows unchanged after cancel and restore |
| `test_refusals` (parametrized) | live event `not_cancelled`; removed `not_live`; all over `event_over`; date over `date_over`; date in a cancelled event `event_cancelled` |

In `test_calendar_file.py`: a restored date has no `STATUS:CANCELLED` line and keeps its UID.

- [ ] **Step 2: Run** `python -m pytest packages/wagtail_events/wagtail_events/tests/test_restore.py`. Expected: ImportError on `restore_event`.
- [ ] **Step 3: Implement** as above. `form_mapping.MESSAGES` gets the three codes.
- [ ] **Step 4: Run** the whole `packages/wagtail_events` suite and `python manage.py makemigrations --check --dry-run`. Expected: all pass, no changes detected.
- [ ] **Step 5: Commit** `feat(events): a cancelled event or date can be put back on`

### Task 2: Edit a cancelled event

**Files:**

- Modify: `services.py` (`update_event`, `update_date`, locks), `images.py` (`replace_cover`), `admin_views.py:190-197`
- Test: `tests/test_services.py`, `tests/test_images.py`, `tests/test_admin.py`

**Interfaces — produces:** `services.lock_editable_event(pk: int) -> Event`: live or cancelled; `not_live` when removed. `lock_live_event` stays for cancelling and replying.

Rules: on a cancelled event `update_event` refuses with `event_cancelled` when `schedule_changed(event, data)` or `data.all_day` differs from the stored flag; otherwise it saves, sends no signal, and marks the dates when the place changed (`place_changed_while_off`, Task 1). `update_date` accepts a note on a cancelled date, in a cancelled event too, while the date has not ended, and refuses times there with `date_cancelled`.

- [ ] **Step 1: Failing tests:** `test_details_of_a_cancelled_event_can_change` (title, address, description saved; no signal; restoring it then sends `place_changed`), `test_dates_of_a_cancelled_event_cannot` (start, rule, zone and all-day each give `event_cancelled`, nothing saved), `test_photo_of_a_cancelled_event_can_change_or_go`, `test_note_on_a_cancelled_date`, `test_times_on_a_cancelled_date_are_refused`, `test_removed_event_is_never_editable`, and in admin `test_cancelled_event_opens_for_editing`. Existing tests asserting the old refusal change with the owner decision; name each one in the commit body.
- [ ] **Step 2: Run them.** Expected: FAIL with `not_live`.
- [ ] **Step 3: Implement.** In the admin, the edit form opens for cancelled events; the Cancel action stays live-only.
- [ ] **Step 4: Run** the package suite. Expected: pass.
- [ ] **Step 5: Commit** `feat(events): a cancelled event can still be edited`

### Task 3: "Back on" notices and email

**Files:**

- Modify: `backend/apps/events_host/notices.py`, `tasks.py`
- Test: `backend/apps/events_host/tests/test_notices.py`, `test_notice_delivery.py`

**Interfaces — consumes:** `ChangeKind.RESTORED` changes from Task 1.
**Produces:** `EMAILED_KINDS = URGENT_KINDS | {ChangeKind.RESTORED}`; suppression reason `cancel_not_sent`; `Notice.news: bool`, true when a restored date's times moved or the place changed. `from_payload` reads a payload without it as true, so rows queued before the deploy still send.

Rules:

- `KIND_ORDER` becomes removed, cancelled, restored, changed.
- `on_event_changed` writes `EVENT_EMAIL` rows for `EMAILED_KINDS`. `urgent` stays as it is: a restore does not break quiet hours beyond the existing "starts before they end" rule.
- On all three channels, before sending a restored notice with `news` false: find the member's newest earlier row of the same outbox kind and slug whose notice is urgent and shares a date with `restored_ids`. If it ended `superseded`, or is still pending or held, finish this one as suppressed, `cancel_not_sent`. No such row (pruned after 14 days) means send. Read this with the other reads, before the claim.
- The event email's template, subject and unsubscribe label must read right for good news too: check `event_notice` for wording that assumes a cancellation.

- [ ] **Step 1: Failing tests:** `test_restore_is_emailed_to_those_attending`; `test_restore_email_follows_the_event_email_switch`; `test_no_back_on_when_the_cancellation_never_left`, for each channel (cancel, restore, then run both batches: nothing sent, reasons `superseded` and `cancel_not_sent`); `test_back_on_with_a_new_time_or_place_is_always_sent`; `test_back_on_email_after_the_cancellation_was_sent` (one of each, in order); `test_cancelled_again_before_the_back_on_email_left` (back-on row `superseded`); `test_back_on_is_said_before_new_time`; `test_queued_payload_without_news_is_sent`; `test_event_email_reads_right_for_a_restored_date`.
- [ ] **Step 2: Run.** Expected: FAIL, no `event_email` rows for a restore.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `python -m pytest apps/events_host apps/core apps/users`. Expected: pass.
- [ ] **Step 5: Commit** `feat(events): members told an event was off are told it is back on`

### Task 4: API and documents

**Files:**

- Modify: `wagtail_events/api/{views,urls,serializers,queries}.py`, `backend/apps/events_host/{api,api_urls}.py`
- Modify: `web/src/content/legal/privacy.{en,es,fr}.md`, `docs/legal/data-inventory.md`, `docs/operations/notification-baseline.md`, `docs/notifications-policy.md`, the spec's Notices, API and Approved calls sections
- Test: `wagtail_events/tests/api/test_restore.py`, `test_detail.py`, `test_options.py`, `test_schema.py`; `apps/events_host/tests/test_throttles.py`

**Interfaces — produces:**

- `POST events/<slug>/restore/` and `POST events/<slug>/dates/<uuid>/restore/` → 200 event detail. Host or staff; throttle name `edit`. `not_cancelled`, `event_cancelled`, `not_in_schedule` are 409.
- Detail: `can_edit` is true for a cancelled event too. New `can_restore: bool`. New `cancel_scope: {dates: int, people: int} | null`: dates still on and distinct members attending any of them; null unless the viewer can manage a live event with a date still on.
- Each date in the detail (`next_date`, `upcoming_dates`, `past_dates`) gains `can_restore: bool`, always false for viewers who cannot edit. The list's dates do not carry it.
- Options: `has_hosted: bool`; when two cities share a label, both labels end with the region code ("Springfield, IL").

- [ ] **Step 1: Failing tests:** a host's round trip through both routes; 403 for another member, 401 signed out, 404 for a removed event; `can_restore` false for a day no longer in the schedule, for a date in a cancelled event and for a non-host; `cancel_scope.people` counts a member attending three dates once; the scope is null for a visitor; the page's query count does not grow with the number of dates; `has_hosted` for a lapsed host; two Springfields get region codes, one Calgary does not; both routes spend the `edit` budget.
- [ ] **Step 2: Run.** Expected: 404s and missing keys.
- [ ] **Step 3: Implement.** Compute `scheduled_times` once per page, and only for a manager when a listed date is cancelled.
- [ ] **Step 4: Documents.** Privacy and inventory: the sentences saying a cancelled event can't be edited, its photo can't be removed and a cancelled date's note is fixed become the new rules (details, photo and notes can change after cancelling; a note until its date is over). Event notices: email also when a date is back on. Baseline: the outbox table row, the kind order, `cancel_not_sent`. Spec: record the three owner decisions of 2026-12-24.
- [ ] **Step 5: Run** the events, users and core suites, the schema test, and `npx vitest run src/pages/legal` in `web/`. Expected: pass.
- [ ] **Step 6: Commit** `feat(events): API to put events back on, and the documents that describe it`

Open PR A. Review once with `/code-review medium`, fix what blocks, verify those fixes.

---

## PR B: browsing and replying

### Task 5: Types, service and date text

**Files:**

- Create: `web/src/types/events.ts`, `web/src/services/eventsService.ts`, `web/src/utils/eventDates.ts`, each with a `.test.ts` for the last two

**Interfaces — produces:**

```ts
// types/events.ts: field names exactly as the API sends them
export type Reply = 'attending' | 'not_attending';
export interface EventDateRow { uuid; starts_at; ends_at; local_start; local_end; local_date; cancelled; note; attending_count; my_reply: Reply | null; can_restore?: boolean }
export interface EventSummary { slug; title; cover_url: string | null; category: {slug; name}; venue_name; city; region; country; is_online; timezone; all_day; status: 'live' | 'cancelled'; repeat_text; host: {username; display_name; avatar_url} }
export interface DateCard extends EventDateRow { event: EventSummary }
export interface EventDetail extends EventSummary { /* the detail serializer's fields, incl. can_restore, cancel_scope */ }
export interface EventFilters { when: 'upcoming' | 'past'; category?: string; city?: string; mine?: 'attending' | 'hosting' }

// services/eventsService.ts
export class EventGone extends Error {}
export class EventRequestError extends Error { kind: 'offline' | 'server' | 'rate_limited' | 'refused'; status?: number; code?: string; field?: string | null; fields: Record<string, string> }
export const eventsService: {
  options(): Promise<EventOptions>;
  list(filters: EventFilters, next?: string): Promise<{ results: DateCard[]; next: string | null }>;
  datesOf(slug: string, next?: string): Promise<{ results: DateCard[]; next: string | null }>;
  get(slug: string): Promise<EventDetail>;
  reply(slug: string, date: string, reply: Reply | null): Promise<{ attending_count: number; my_reply: Reply | null }>;
  attendees(slug: string, date: string, next?: string): Promise<{ results: MemberCard[]; next: string | null }>;
  report(slug: string, reason: ReportReason, detail: string): Promise<void>;
  calendarUrl(slug: string, date?: string): string;
};

// utils/eventDates.ts
dayKey(row: DateCard): string                      // YYYY-MM-DD the row is listed under
dayHeading(key: string): { date: string; weekday: string }   // "Dec 26", "Saturday"
timeText(row, event): string                       // "9:00 AM to 3:00 PM", "All day"
cardTime(row, event, now: Date): string            // "9:00 AM", "7:00 PM your time", "Until Jan 3"
isHappeningNow(row, now: Date): boolean
zoneNote(event, viewerZone: string): string        // "" when both zones read the same at that moment
```

A paging `next` is absolute; request its path and query against `API_ORIGIN`, never another origin. `EventGone` is a 404 on a route under one event. `fields` comes from the error body's `errors`, first message each.

- [ ] **Step 1: Failing tests.** Service: each method's URL, verb and body; `reply(…, null)` sends DELETE; 404, 429, 500, no response and a 409 with `code` and `field` map as above; a `next` on another origin is refused. Dates: an in-person 9:00 AM Calgary market reads 9:00 AM with the browser zone set to Tokyo; an online event reads in the viewer's zone with "your time"; an all-day range ending at exclusive midnight reads "Until Jan 3"; a date over midnight; a different year is shown; `local_start` is never passed through `new Date()` with an implied zone.
- [ ] **Step 2: Run** `npx vitest run src/services/eventsService.test.ts src/utils/eventDates.test.ts`. Expected: modules not found.
- [ ] **Step 3: Implement** on `apiClient`, following `myPlantsService.ts`.
- [ ] **Step 4: Run again.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): events service and date text`

### Task 6: Events list

**Files:**

- Create: `hooks/useEvents.ts`, `components/events/{EventCover,EventCard,EventFilters}.tsx`, `pages/events/EventsPage.tsx`, tests beside the hook and the page
- Modify: `App.tsx` (the public `RootLayout` group, not `ProtectedLayout`), `layouts/AppShell.tsx` (`NAV`: Events with `CalendarDays`, after Identify) and its test

**Interfaces — produces:** `useEventOptions()`, `useEventList(filters)` → `{ rows, loading, error, hasMore, loadMore, reload, patchRow(uuid, partial) }`; `EventsOutletContext = { rows, patchRow, reload }`; `EventCard({ row, onOpen })`, a real link to `/events/<slug>?date=<uuid>`.

Behaviour: filters live in the query string (`when`, `category`, `city`, `mine`); a changed filter drops an answer still in flight; `mine` from a signed-out visitor is ignored; days group rows by `dayKey` and stay whole across "Show more"; Happening now comes first; Past has no such group. Create event shows only when `can_create` and only once PR C lands; until then members see no Create control and no premium note.

- [ ] **Step 1: Failing tests:** day groups and Happening now; two pages sharing a day give one heading; signed-out has no Attending or Hosting; a lapsed host has Hosting; a chosen filter is in the URL and the request; a slow first answer never replaces the second; empty text differs for no events at all, no matches (with Clear filters), Attending and Hosting; a failed load offers Try again; a cancelled row reads "Cancelled" in text; no-photo tile per category.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from mockup screens `list`, `list-out`, `list-member`, `list-empty`, `hosting`. Loading uses the app's skeletons.
- [ ] **Step 4: Run** the tests and type-check. Expected: pass.
- [ ] **Step 5: Commit** `feat(web): events list`

### Task 7: Event page

**Files:**

- Create: `components/events/{EventBody,ReplyCard,Attendees,OtherDates,EventDialog,ReportDialog}.tsx`, `pages/events/EventPage.tsx`, tests
- Modify: `App.tsx` (`/events/:slug`, public)

**Interfaces — produces:** `useEvent(slug)` → `{ event, gone, error, loading, reload, setEvent }`; `EventBody({ event, dateUuid, onDateChange, onEventChange, layout: 'page' | 'panel' })`; `EventDialog({ open, title, onClose, children })`, centred at `sm` and up and a bottom sheet below, on `useModalFocus` and `useBodyScrollLock`.

Behaviour: the shown date is `?date=`, else `next_date`, else the newest past date; an unknown uuid falls back the same way. Picking another date replaces the URL. A reply updates at once and goes back with a message if refused; `date_cancelled` and `date_over` reload the event. Signed out, either button goes to `/login` with `state.from` holding path and query. Names load only for signed-in viewers. Add to calendar downloads the shown date of a repeating event. Copy link confirms through `AnnouncerContext` and falls back to a selectable field when the clipboard is refused. Description keeps line breaks. "Show all" pages through `datesOf` past the first 60. The page sets its title through `PageMeta`.

- [ ] **Step 1: Failing tests** for each behaviour above, plus: the route renders signed out; a cancelled event shows the cancelled notice and no reply buttons; a past date shows no buttons; `javascript:` in `external_url` renders no link; Report hides after `has_reported` and never shows to the host; a 404 shows "This event isn't available" with a link to the list; a double press sends one request.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from screens `event`, `event-out`, `event-plain`, `event-cancelled`, `report`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): event page with replies, reporting and calendar file`

### Task 8: Side panel

**Files:**

- Create: `pages/events/EventPanel.tsx`, `EventPanel.test.tsx`
- Modify: `EventsPage.tsx`, `App.tsx` (`/events` parent with a `:slug` child)

**Routing:** a card opened at 1024 px and wider navigates with `state: { panel: true, list: location.search }`; a narrower one with `{ list: location.search }`. `EventsPage` shows list plus panel when that state is present and the screen is wide, taking its filters from `state.list`; with `list` alone the full page shows and the list stays mounted but `hidden`, so its loaded rows survive; on return the page scrolls to where the list was (check `useScrollToTop` does not undo it). A direct visit has no state and renders no list. `PlantPanel` sits under `ProtectedLayout`; this one must not. "Open full page" replaces the entry without the state. Up and Down step through the loaded rows with `replace`, so Back always returns to the list. Closing goes to `/events` + `state.list`.

- [ ] **Step 1: Failing tests:** a wide click keeps the list mounted and opens a dialog named by the event; a narrow click shows the page alone, and Back brings back both loaded pages and the scroll position without a new request; a direct visit renders no list; filters survive open and close; Up is disabled on the first row, Down on the last; a reply in the panel changes the card's count; Escape closes the panel, but only the report dialog when that is open; focus returns to the card; shrinking below 1024 px turns the panel into the page.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from screen `panel`, following `PlantPanel.tsx` for focus, scroll lock and layered Escape. Respect `prefers-reduced-motion`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): events open beside the list on wide screens`

### Task 9: Notice switches

**Files:**

- Create: `components/settings/EventNotificationsSection.tsx` and test
- Modify: `types/auth.ts` (both `event_*_notifications` fields on `UserProfile` and `AccountUpdate`), `pages/SettingsPage.tsx`, `pages/UnsubscribePage.tsx` and its test, `docs/notifications-policy.md`

Two switches, push and email, under "Events I'm attending", saved with `updateProfile` as `AccountNotificationSwitchesSection` does: optimistic, back on failure, 429 wording shared. Extract the shared toggle logic only if the second copy would exceed the switch list itself. With the account's email switch off, the section says event email is held back by it. Help text: "When a date is cancelled, moved or back on. Email is for cancelled and back on only." `UnsubscribePage`'s "stop every optional email" sentence adds event notices.

- [ ] **Step 1: Failing tests:** each switch patches its own field only; a refused save returns to the old value and says so; a profile without the fields renders no section; the master-off hint; the unsubscribe sentence.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** in the settings page's own style; screen `settings` shows the wording.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): event notice switches in Settings`

### Task 10: See PR B working

**Files:**

- Create: `backend/apps/events_host/management/commands/seed_events_demo.py` and test. DEBUG only, `--email <host>` and `--reset`, which removes every event that account hosts: the end-to-end test publishes one each run, and cancelled events count towards the limit of 10 a day. It makes the mockup's events through the services: a weekly market with one cancelled date and one note, a multi-day sale under way, an online event, one with no photo, one cancelled.

- [ ] **Step 1:** Write the command's test (refuses without DEBUG; running twice with `--reset` leaves one set; another host's events stay), then the command.
- [ ] **Step 2:** Run the app against the seed and use the `verify-ui` skill on the list, page, panel and Settings at 390, 900 and 1440 px in light and dark. Compare each with its mockup and fix differences in one batch.
- [ ] **Step 3:** By keyboard only: open an event, reply, report, close. Fix what traps or loses focus.
- [ ] **Step 4:** Run all web and events tests. Commit `feat(events): demo data for the events pages`.

Open PR B. Review once with `/code-review medium`.

---

## PR C: hosting

### Task 11: Create an event

**Files:**

- Create: `utils/eventForm.ts`, `components/events/EventForm.tsx`, `pages/events/CreateEventPage.tsx`, tests
- Modify: `eventsService.ts`, `App.tsx` (`/events/new` under `ProtectedLayout`), `EventsPage.tsx` (Create button; premium note for members who can't create)

**Interfaces — produces:**

```ts
eventsService.create(body: EventInput, key: string): Promise<EventDetail>
eventsService.setCover(slug: string, file: File): Promise<EventDetail>
eventsService.removeCover(slug: string): Promise<EventDetail>
eventForm.emptyForm(now: Date, zone: string): EventFormState
eventForm.fromEvent(event: EventDetail): EventFormState
eventForm.toBody(form: EventFormState): EventInput
eventForm.check(form: EventFormState): Record<string, string>     // field -> message
eventForm.repeatPreview(form: EventFormState): string             // "18 Saturdays, from Jan 9 to May 8"
```

Behaviour: field names in `check` and the server's `fields` are the same keys (`start_time`, `repeat.until`, …), so one renderer shows both, moves focus to the first wrong field and announces how many there are. A server error on a key the form does not show goes in the summary. `useIdempotencyKey` fingerprints the body. The photo uploads after the event exists: if that fails, go to the event page with "Your event is live, but the photo didn't upload" and a Try again. Files over 10 MB or not JPEG, PNG, GIF or WebP are refused before sending. In person clears nothing the host typed under Online until publishing, when only the chosen side is sent. The time zone defaults to the browser's. Leaving with unsaved changes asks first. Someone who can't create and opens the URL sees the premium explanation, not the form.

- [ ] **Step 1: Failing tests:** `toBody` for single, all-day, weekly, two-weekly and online; the preview counts by calendar date and matches `[start, until]` inclusive for two weekdays every other week; `check` for a missing name, no category, end before start, first date off the chosen weekdays, no last date, over 12 months, over 60 days, no city; a retry after a lost answer sends the same key and a changed form a new one; a double press sends one request; a photo failure keeps the event; `daily_limit` and a rate limit read differently; the address hint is present.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from screens `create`, `create-error`, `list-member`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): publish an event`

### Task 12: Edit an event or one date

**Files:**

- Create: `components/events/{HostBar,ChoiceDialog,EditDateDialog}.tsx`, `pages/events/EditEventPage.tsx`, tests
- Modify: `eventsService.ts`, `EventForm.tsx`, `EventBody.tsx`, `App.tsx` (`/events/:slug/edit`)

**Interfaces — produces:** `eventsService.update(slug, body: Partial<EventInput>)`, `eventsService.updateDate(slug, date, { start_time?, end_time?, note? })`; `ChoiceDialog({ title, options, onChoose, onClose })`.

Behaviour: Edit on a repeating event asks "Only Sat, Dec 26" or "All upcoming dates"; a single event goes straight to the form. The form sends changed fields only. On a cancelled event the date, repeat, time zone and all-day fields are read-only, with "Put the event back on to change its dates." Turning repeat off on a running series confirms first. The one-date dialog hides times for an all-day event and shows only the note for a cancelled or started date. Someone who can't edit is sent to the event page.

- [ ] **Step 1: Failing tests** for each behaviour, plus: nothing changed sends nothing; an edit that fails because the event was removed says so; saving returns to the page showing the new values; an admin-made event with no host opens for staff.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from screens `edit`, `edit-choice`, `edit-date`, `repeat-off`, `event-host`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): edit an event or one of its dates`

### Task 13: Cancel and put back on

**Files:**

- Modify: `eventsService.ts` (`cancel`, `cancelDate`, `restore`, `restoreDate`, each → `EventDetail`), `HostBar.tsx`, `OtherDates.tsx`, `EventBody.tsx`, tests

The mockups predate "Put it back on"; it uses their parts: an outline button in the host bar of a cancelled event, in the cancelled notice of a cancelled date, and as a text button on that date's row under Other dates. It confirms first: "Put Sat, Jan 2 back on? The 11 people attending are told." For a whole event: "Put Rare aroid market back on? Its upcoming dates return, and everyone attending is told."

- [ ] **Step 1: Failing tests:** the choice dialog on a repeating event; counts from `cancel_scope` and the date's own count, with "1 person" and nobody worded right; cancelling reloads page and list row; Put it back on shows only when `can_restore`; a restored event has its reply buttons again; `not_in_schedule` shows its message and reloads; staff who are not the host see the same actions under "You can manage this event".
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement** from screens `cancel-choice`, `cancel-event`, `event-cancelled`.
- [ ] **Step 4: Run.** Expected: pass.
- [ ] **Step 5: Commit** `feat(web): cancel an event and put it back on`

### Task 14: End-to-end check

**Files:**

- Create: `web/e2e/events.spec.ts`, run in one browser project with its own login, set up as `chromium-my-plants` is in `playwright.config.ts` (read constraints 1 and 2 there: sign-ins are rate limited)

- [ ] **Step 1:** One spec, in order, on the seed: browse and filter; open in the panel; reply; publish a weekly event with a photo; edit one date; cancel it; put it back on; cancel the event; edit its description; put it back on. No console errors. At phone width: open, reply, back.
- [ ] **Step 2:** `verify-ui` on every hosting screen at three widths in both themes, then the keyboard pass on the form and dialogs. Take screenshots of Put it back on for the owner, since it was not in the mockups.
- [ ] **Step 3:** Run every web and backend events test. Expected: pass.
- [ ] **Step 4: Commit** `test(web): events end to end`

Open PR C. Review once with `/code-review medium`. After it merges, the owner checks publishing one event in production.
