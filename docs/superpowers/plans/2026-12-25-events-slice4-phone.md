# Events Slice 4 (Phone) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Everything the web can do with events works in the phone app, in a fifth tab between My Plants and Forum.

**Architecture:** A new `lib/features/events/` over one `EventsApi`, with Riverpod providers keyed on the viewer. The date, form and error rules are ports of the tested web modules, so both apps say the same thing. One small in-memory record of recent changes keeps the list, the event page, the thread card and the forum's Next event card in step. The server does not change.

**Tech Stack:** Flutter 3.47.9 (CI's pin), Riverpod 3, go_router, Dio, `timezone`, `flutter_timezone`, `image_picker`, `url_launcher`. One new dependency: `share_plus` ^13.3.1.

**Spec:** `docs/superpowers/specs/2026-12-23-events-design.md`

**Mockups (approved by the owner 2026-12-25, with five choices):** `.claude/worktrees/vigilant-shannon-7c2df7/.impeccable/mocks/events-phone/`, relative to the main checkout. `screens.dart` holds the 48 screens, `kit.dart` their parts, `shots/` the pictures. Git ignores them, so give implementers the absolute path. They are the visual authority: layout, copy, spacing, states. Tasks name screens by shot id. Copy the structure, not the state handling.

**Delivery:** three PRs, each from fresh `origin/main` after the one before it merged.

| PR | Tasks | What ships | What it leaves out until later |
|---|---|---|---|
| A | 1–8 | The tab, list, event page, replies, attendees, report, calendar, share, pushes, notice switches | No "Create event", host bar or thread row. A host uses the web meanwhile |
| B | 9–12 | Create, edit, photo, cancel, put back on | No forum section in the form |
| C | 13–15 | Threads for events, the card in the thread, the Next event card | |

## Global Constraints

- Other people see usernames, never first or last names.
- In-person times come from the API's `local_start` / `local_end` strings, never from the instants: a phone's zone data may not know Alberta stopped changing its clocks. Only online events use the viewer's zone.
- `MainShell` stays a `StatelessWidget` that reads no provider. One floating button per screen.
- Riverpod 3 `@riverpod` notifiers, `forumRetry`-style retry (no retry of a 4xx), `ref.mounted` checked after every await. Generated `.g.dart` files are committed with their source.
- Canopy tokens and existing widgets first: `ClayButton`, `CanopyCard`, `CanopyGroupedCard`, `CanopyChip`, `CanopyNotice`, `ForumSectionHeader`, `ForumEmptyState`. No raw colours. Read `docs/patterns/flutter-ui-design.md` first.
- Every new screen has widget tests at 320 and 393 wide, text scale 1.0 and 2.0, in light and dark, with no overflow. Tap targets are at least 48. Decorative pictures are hidden from screen readers; errors are announced.
- Member-written links open only through `openableForumLink`. Descriptions render as plain text.
- The phone says "Sign in", not "Log in", and never mentions "another tab".
- No fallbacks for older data: the app has no live users. `LEGAL_POLICY_VERSION` does not change.
- Tests first. `docs/` is public: no personal details. Commits end with the session's attribution trailer.

**Checks, from `plant_community_mobile/`, outside the command sandbox:** `dart run build_runner build --delete-conflicting-outputs`, then `git diff --exit-code -- lib test` once committed, `flutter analyze`, `flutter test`. From the repository root: `python3 scripts/check_flutter_route_reachability.py`. A task runs its own tests while working and everything before its commit.

**Looking at a screen** (the "Look" steps):

1. Render the real screens over `FakeEventsApi` to pictures at 393 and 320 wide, light and dark, and compare them with `shots/`. The mock's `render_test.dart` shows how; the renderer stays git-ignored.
2. Run the app on an iOS simulator against the local demo server (`seed_events_demo`, port 8010, `--dart-define=API_BASE_URL=http://localhost:8010/api/v1`). Phone sign-in goes through Firebase, so a signed-in look uses a git-ignored entry point that swaps in a fake sign-in with a token issued by that local server. Task 5 builds it and proves it works. If it cannot, simulator looks are signed out only, and the report says so.
3. Real sign-in, a real push and a real phone are the owner's check after each PR.

## Review Focus

1. **The answer to Publish is lost and the host presses again:** one event, and the words say it may already be live. (Task 11)
2. **A signed-out visitor presses Attending, signs in, and expects the same event and date,** whether they came from the list, a push or a forum thread. (Tasks 5, 7)
3. **A phone set to another zone looks at a market in Calgary:** it reads 9:00 AM with "Calgary time", in winter and in summer. (Task 2)
4. **An event push arrives with the app closed, open, or already on that event, or with a malformed address:** the event opens once, or nothing happens. (Task 8)
5. **A small phone with 200% text:** the five tabs, the list card and "Put it back on" can all be read and pressed. (Tasks 5, 6, 12)

## Decisions this plan makes

- **Sharing uses the phone's own share sheet,** which needs the new `share_plus` package. Copying a link by hand was the alternative.
- **"Add to calendar" opens the phone's own new-event screen,** filled in with the date on screen (`add_2_calendar`), on iPhone and Android. Only iOS 16 asks for permission. The server's calendar file, tried first, offered an iPhone a subscription and gave Android a choice of browsers.
- **A shared link opens the website,** even on a phone with the app. Opening the app from a web link needs changes to both store setups and is not in this slice.
- **Signing in returns to where you were.** A test on 2026-12-25 showed that today's sign-in drops anyone who came from an event page on the list, or on the forum's front page when they came from a thread. The sign-in screens get a return address, used by events and by the thread's own "Sign in to reply".
- **The reply is not sent for them after signing in.** They press again, as on the web.
- **Every signed-in or signed-out person sees the plant-check button on Events until the app knows they may create,** and if that question fails.
- **A half-filled form is not kept** if the app is closed, as the approved "Leave without publishing?" sheet says. It does survive the session ending and signing in again.
- **A photo is sent after its event is published.** If the app is closed before it finishes, the photo is lost and the event stays. The event page shows the progress and offers "Try again".
- **One line is added to the approved settings:** while the account's email switch is off, "Event email is held back while Email notifications is off." The web says the same.
- **The Next event card is the soonest event anywhere,** like the web's forum page. It never delays the forum and is left out if it fails to load.

## File Structure

```
lib/features/events/
  models/event.dart            EventSummary, EventDateRow, DateCard, EventDetail, EventOptions, ...
  models/thread_event.dart     the event inside a forum topic
  services/events_api.dart     EventsApi, HttpEventsApi, eventsApiProvider, EventFailure
  services/event_photos.dart   photos on their way to the server
  providers/events_providers.dart   options, list, detail, attendees, changes, next event
  utils/event_dates.dart  event_rows.dart  event_errors.dart  event_form.dart  event_zones.dart  host_text.dart
  screens/events_screen.dart  event_screen.dart  event_form_screen.dart
  widgets/   event_cover, event_card, event_day, event_facts, reply_card, reply_buttons,
             attendees_list, other_dates, event_sheets, host_bar, photo_notice,
             thread_row, forum_field, thread_event_card, next_event_card
lib/core/routing/{app_router,main_shell}.dart     fifth tab, routes
lib/features/auth/{login,register}_screen.dart    the return address
lib/services/push_*                               event pushes
lib/features/forum/{forum_screen,screens/forum_thread_screen,models/forum_topic}.dart
```

Tests mirror these under `test/features/events/`, with one `support/fake_events_api.dart` that every task extends. Forty existing test files show app screens over `FakeForumApi`. Whatever shows the tabs or the forum also needs `eventsApiProvider` replaced: Task 5 for the routing tests, Task 15 for the forum's. The shared helper `test/features/forum/support/forum_test_support.dart` gets it once, not each file.

---

## PR A: browse and reply

### Task 1: Models and the API client

**Files:** Create `models/event.dart`, `services/events_api.dart`, `utils/event_errors.dart`, `test/features/events/support/fake_events_api.dart`. Test `event_test.dart`, `events_api_test.dart`, `event_errors_test.dart`.

**Port from:** `web/src/types/events.ts`, `web/src/services/eventsService.ts`, `web/src/utils/eventErrors.ts`.

**Interfaces, produces:**

```dart
enum Reply { attending, notAttending }            // API: attending | not_attending
enum EventsWhen { upcoming, past }
enum MineFilter { attending, hosting }
enum FailureKind { offline, rateLimited, server, refused, gone }

class EventFailure implements Exception {
  FailureKind kind; String message; int? status; String? code; Map<String, String> fields; // dotted names
  bool get isUnconfirmed; // offline or server: the write may have happened
}

enum ReportReason { spam, wrongInfo, unsafe, other }   // spam | wrong_info | unsafe | other
class MemberCard { String username; String? avatarUrl; }   // display_name is not kept
typedef ReplyResult = ({int attendingCount, Reply? myReply});
class EventOptions { bool canCreate, hasHosted; List<EventCategory> categories; List<EventCountry> countries; List<EventCity> cities; }

abstract interface class EventsApi {
  Future<EventOptions> options();
  Future<CursorPage<DateCard>> list(EventFilters filters);
  Future<CursorPage<DateCard>> nextPage(String next);
  Future<EventDetail> detail(String slug, {String? date});
  Future<List<EventDateRow>> allUpcomingDates(String slug);
  Future<ReplyResult> reply(String slug, String date, Reply? reply);   // null withdraws
  Future<List<MemberCard>> attendees(String slug, String date);
  Future<void> report(String slug, ReportReason reason, String detail);
}
Uri eventWebUri(String slug, {String? date});  // https://houseplant-md.com/events/<slug>?date=
```

`EventFilters({when, category, city, mine})` has value equality. Read the exact field names from the web types; the API's names are the authority. Tasks 9–13 add the write methods.

Rules:

- A 404 under an event is `gone`. No status code at all (timeout, no connection, unknown) is `offline`; 5xx is `server`.
- `nextPage` refuses an address that is not on our own API origin or not under `/api/v1/events/`.
- `event_errors.dart` drops the web's CSRF branches. A 401 reads "Your session has ended. Sign in again."

- [ ] **Step 1: Write the failing tests:** `parses_a_recurring_event` and `parses_an_online_all_day_event` from two recorded payloads (take them from the API running on `seed_events_demo`, with invented names); `unknown_status_or_missing_field_does_not_throw`; `a_404_is_gone`; `a_timeout_is_offline_and_unconfirmed`; `nested_errors_become_dotted_names` (`{"repeat": {"until": ["x"]}}` gives `fields['repeat.until'] == 'x'`); `a_foreign_next_page_is_refused` (no request is made); `withdrawing_sends_delete`.
- [ ] **Step 2: Run them.** Expected: compile failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.
- [ ] **Step 5: Commit** `feat(mobile): events API client`

### Task 2: Day, time and row rules

**Files:** Create `utils/event_dates.dart`, `utils/event_rows.dart`. Test one file each.

**Port from:** `web/src/utils/eventDates.ts`, `eventRows.ts` and both test files. Port every web test case, then the code.

**Interfaces, produces:** the web's functions under the same names: `dayKey`, `dayHeading`, `dayName`, `dayText`, `dayTile`, `timeText`, `cardTime`, `isHappeningNow`, `zoneNote`, `timeWithZone`, `placeText`, `findDate`, `shownDate`, `patchDate`, `withDate`, `withLaterDates`, `addAllDates`. Each that needs the clock or the viewer's zone takes `DateTime now` or `String? viewerZone` as an argument. `viewerZoneProvider` (`Future<String?>`, from `flutter_timezone`, null on failure) is the only place that asks the phone.

- [ ] **Step 1: Write the failing tests:** the ported cases, and `a_calgary_market_reads_nine_in_any_phone_zone`: with `viewerZone` `America/Toronto` and `Europe/London`, for one date in January and one in July 2027, the time is "9:00 AM to 3:00 PM" and the note "Calgary time"; `an_unknown_phone_zone_shows_the_events_own_time`.
- [ ] **Step 2: Run them, implement, run again.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): event dates and times`

### Task 3: Providers, and one record of changes

**Files:** Create `providers/events_providers.dart`. Test `events_providers_test.dart`.

**Interfaces, produces:**

- `eventOptionsProvider(viewer)`, `eventsListProvider(filters, viewer)` (`PagedList<DateCard>`, `loadMore()`, `refresh()`), `eventDetailProvider(slug, viewer)` (`load(String? date)`, `loadAllDates()`), `eventAttendeesProvider(slug, date, viewer)`. `viewer` is `forumViewerProvider`'s value.
The date on screen belongs to the screen, not to the provider's key, so choosing another date never shows a loading page.

- `eventChangesProvider`, kept alive, cleared when the viewer changes:

```dart
sealed class EventChange {}
class DateChanged extends EventChange { String slug, date; int? attendingCount; Reply? myReply; bool replyKnown; bool? cancelled; }
class EventReplaced extends EventChange { EventDetail event; }   // edited, cancelled, put back on
class EventRemoved extends EventChange { String slug; }

int mark();                                   // call before a read
void add(EventChange change);
Iterable<EventChange> since(int mark);        // apply to that read's answer
```

- `EventReplies` on the detail: `Future<void> send(EventDateRow row, Reply pressed)`, `withReply(row)`, `failureFor(date)`. It ports `web/src/hooks/useEventReplies.ts`: a reply shows at once, for its own date; pressing the given reply withdraws it; a refusal puts it back with its message.

Every mounted provider listens to changes and patches itself. Every read takes a `mark()` first and applies `since(mark)` to its answer, so an old answer cannot undo a newer reply. A list drops a removed event and patches rows in place, keeping its scroll position. `EventReplaced` reloads the list, whose rows may have moved.

- [ ] **Step 1: Write the failing tests:** `a_reply_on_the_page_shows_on_the_list`; `an_older_read_does_not_undo_a_reply` (start a detail read, reply, then complete the read); `a_refused_reply_goes_back`; `two_quick_presses_send_one_request`; `a_new_viewer_never_sees_the_last_ones_reply`; `a_removed_event_leaves_the_list`; `a_failed_next_page_keeps_the_rows_and_can_be_retried`; `a_4xx_is_not_retried`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): events state`

### Task 4: Shared event widgets

**Files:** Create `widgets/event_cover.dart`, `reply_buttons.dart`, `event_facts.dart`, `event_sheets.dart`, and `event_parts.dart` (the mock kit's `Pair`, `Line`, `Two`, `Pill`, `RowBox`, `Trouble`, `Face`). Test `event_parts_test.dart`.

**Interfaces, produces:**

- `EventCover({required String? url, required String categorySlug, double? width, required double height, double radius, bool muted})`: the category's icon on its tint without a photo, and when the photo fails to load.
- `ReplyButtons({required Reply? reply, required ValueChanged<Reply>? onReply, bool busy})`: each is a toggle to screen readers ("Attending, selected").
- `Pair({required Widget first, required Widget second, required double need, ...})`: side by side when width ÷ text scale is at least `need`, else stacked.
- `EventSheet({required String title, required List<Widget> children, required String confirm, required String back, bool danger, bool busy, String? error})` and `PickRow`. A sheet scrolls, stays above the keyboard, and does not close on an outside tap while busy.
- `Trouble({required IconData icon, required String title, List<String> lines, String? action, VoidCallback? onAction})`

Reuse a forum widget where one already does the job (avatars, sheets) and say so in the report.

- [ ] **Step 1: Write the failing tests:** `pair_stacks_at_large_text`; `cover_without_photo_shows_the_category`; `a_busy_sheet_ignores_outside_taps`; `reply_buttons_are_48_high_and_say_which_is_selected`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): event widgets`

### Task 5: The fifth tab, the routes, and signing in and back

**Files:** Modify `app_router.dart`, `main_shell.dart`, `login_screen.dart`, `register_screen.dart`, `verify_email_screen.dart`, `forum_thread_screen.dart` (its sign-in button), `docs/patterns/flutter-ui-design.md` (the floating-button record). Create `events_screen.dart` and `event_screen.dart` with only a title and, on the event, a sign-in button; Tasks 6 and 7 build them. Test `app_router_test.dart`, `navigation_shell_test.dart`, `auth_dismiss_test.dart`.

**Interfaces, produces:**

- `AppRoutes.events = '/events'`; branch index 2, `LucideIcons.calendarDays`, label "Events". Forum becomes 3, Profile 4.
- Nested under `/events`, in this order: `new` and `:slug/edit` on the root navigator (added in Task 11), `:slug` in the tab. No event's address can be `new`: each ends in a six-character suffix.
- `String eventPath(String slug, {String? date})`. **Everything opens an event with `context.push(eventPath(...))`:** the list, a push, the thread card, the Next event card. **The two form screens open with `context.go`,** because signing in again keeps a page opened that way and rebuilds a pushed one empty (both tested 2026-12-25). Back from them leads to the list, or to the event for an edit.
- `Future<void> pushSignIn(BuildContext context, {required String from})` opens `/login?from=<encoded>`. Register and the verify-email step carry `from` along.
- `dismissAfterAuth`: goes to the location underneath as today, then pushes `from` if it differs from that location. `from` must start with a single `/` and not be a sign-in route, else it is ignored.
- `IdentifyFab({required Object heroTag})`, taken out of the shell. The shell hides its own on `/events` and `/events/<slug>`.

- [ ] **Step 1: Write the failing tests:** `sign_in_from_an_event_returns_to_it_and_its_date`, run three times: opened from the list, from a pushed forum thread, and with register instead of login; after each, Back leads to the list or the forum's front page, not to sign-in; `sign_in_from_a_thread_returns_to_the_thread`; `a_from_that_is_not_a_path_is_ignored` (`https://x.test`, `//x.test`, `/login`); `five_tabs_fit_at_320_and_200_percent`: the real `MainShell`, no overflow, each at least 48 high; `each_tab_opens_its_own_screen`; `no_shell_button_on_events`. Existing tests change only where they count tabs.
- [ ] **Step 2: Run, implement, run** those files and the reachability script. Expected: fail, then pass.
- [ ] **Step 3: Build the signed-in demo entry point** and open the tab with it.
- [ ] **Step 4: Commit** `feat(mobile): Events tab, and sign-in returns to where you were`

### Task 6: The list

**Shots:** `list, list-member, list-out, list-city, list-attending, list-past, list-loading, list-none, list-nomatch, list-error`

**Files:** `screens/events_screen.dart`, `widgets/event_card.dart`, `widgets/event_day.dart`. Test `events_screen_test.dart`.

**Consumes:** Tasks 2–5. **Produces:** `EventsScreen`, `EventCard({required DateCard card, required DateTime now, required String? viewerZone, required VoidCallback onTap})`.

Rules:

- "Happening now" comes first and holds only dates lasting several days. Then one group per day, by `dayKey`.
- "Attending" shows when signed in; "Hosting" when `can_create || has_hosted`. The filters stay when the member leaves the tab and returns; a new viewer starts with none.
- Load the next page near the end of the list. Pull to refresh.
- At text above 1.4× the photo goes above the words.
- Until Task 11 there is no premium note, and the corner shows the plant check for everyone, padded with `MainShell.fabClearance`.
- Copy is the mockups', word for word.

- [ ] **Step 1: Write the failing tests:** one per shot, each asserting its words; `an_event_across_new_year_is_happening_now`; `an_overnight_party_stays_under_its_day`; `filters_send_the_right_request`; `clear_filters_resets_all_of_them`; `the_last_card_clears_the_button`; `card_fits_at_320_and_200_percent`; `returning_after_a_reply_shows_it`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Look** at it on the simulator beside the mockups, with `seed_events_demo` data, light and dark. Fix what differs.
- [ ] **Step 4: Commit** `feat(mobile): events list`

### Task 7: The event page

**Shots:** `event, event-yes, event-out, event-plain, event-online, event-dateoff, event-over, event-report, event-gone`

**Files:** `screens/event_screen.dart`, `widgets/reply_card.dart`, `attendees_list.dart`, `other_dates.dart`; `pubspec.yaml`, `pubspec.lock` and `ios/Podfile.lock` (`share_plus`, `add_2_calendar`). Test `event_screen_test.dart`, `event_openers_test.dart`.

**Produces:** `EventScreen({required String slug, String? date})`; `eventShareProvider` (`Future<void> Function(Uri, Rect? origin)`), `eventCalendarProvider` (`Future<bool> Function(CalendarEntry)`) and `eventBrowserProvider` (opens a `Uri` outside the app), all replaced in tests.

Rules:

- The date shown is `shownDate(event, date)`. Choosing another date changes the page in place, scrolls to the top and moves focus to the date.
- "Who's attending" opens inside the reply card, names and pictures only, signed in only.
- Calendar shows only for a live date still to come. Share gives the web address, with `?date=` only when a date was asked for. The menu with Report shows only to a signed-in member who is not the host and has not reported.
- A refused reply follows `useEventReplies.refuse`: a date cancelled meanwhile shows as cancelled, with the reason.
- With an event on screen, a failed refresh keeps it and says so in a snack bar. Pull to refresh.

- [ ] **Step 1: Write the failing tests:** one per shot; `attending_signed_out_asks_to_sign_in_with_this_event_and_date` (`from` is `/events/swap-ab12cd?date=<uuid>`); `pressing_attending_again_withdraws`; `a_date_cancelled_meanwhile_turns_the_card`; `an_event_removed_meanwhile_shows_not_found`; `a_javascript_link_is_not_a_link`; `description_shows_html_as_typed`; `another_date_shows_at_once_without_loading`; `a_reported_event_hides_report_and_says_thanks`; `share_has_an_origin_rect`; `fits_at_320_and_200_percent`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Look** on the simulator, as in Task 6. Open the new-event screen and the share sheet once each, on iOS and on Android.
- [ ] **Step 4: Commit** `feat(mobile): event page`

### Task 8: Pushes and the notice switches

**Shots:** `notices, push`

**Files:** Modify `push_message_router_service.dart`, `push_foreground_presenter.dart`, `user_profile.dart`, `user_profile_service.dart`, `profile_screen.dart`. Tests beside the existing ones.

Rules:

- The server sends `{type: "event_notice", event_slug, kind, event_date?}` with **no `event` key**, so both files check `type`, before the `topic_id` test. Every `kind` opens the event.
- The address must match `^[a-z0-9_-]{1,120}$` in any case, and the date must be a UUID. A bad address does nothing; a bad date is left out.
- Closed app: wait for the session, go home, push the event. Open app: do nothing if that event and date are on screen, otherwise push.
- While the app is open, an event push reloads that event and the list, and leaves the forum's bell alone.
- Two switches, `event_push_notifications` and `event_email_notifications`, after "Usage records" and before the forum's card. One is saved at a time; a failure puts it back with a message, like its neighbours.

- [ ] **Step 1: Write the failing tests:** `closed_app_opens_the_event_once`; `already_on_it_does_not_stack`; `same_event_other_date_opens_it`; `a_bad_address_does_nothing` (`../x`, empty, 121 characters); `a_bad_date_is_left_out`; `an_event_push_does_not_touch_the_forum_bell`; `each_switch_saves_its_own_field`; `a_failed_save_goes_back`; `held_back_line_shows_with_account_email_off`.
- [ ] **Step 2: Run, implement, run** everything. Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): event pushes and their switches`
- [ ] **Step 4: Open PR A,** after a whole-branch review. One `/code-review low`. Ask the owner before merging.

---

## PR B: hosting

### Task 9: The form's rules

**Files:** Create `utils/event_form.dart`, `utils/event_zones.dart`, `utils/host_text.dart`. Test one file each.

**Port from:** `web/src/utils/eventForm.ts`, `eventZones.ts`, `web/src/components/events/hostActionText.ts`, and their tests, case by case.

**Interfaces, produces:** immutable `EventFormState` with `copyWith` and equality; `emptyForm(DateTime now, String zone)`, `fromEvent`, `toBody`, `changedBody`, `check` (messages by field), `shownFields`, `lockOf`, `repeatPreview`, `moveStart`, `stopRepeat`; `zoneGroups`, `zoneCountry`, `zoneLabel`; `cancelText`, `cancelHint`, `othersText`. The messages are the web's, word for word. A phone zone that is not listed is offered by its city name.

- [ ] **Step 1: Write the failing tests:** the ported cases; `the_body_matches_the_web` for three forms (weekly market, all-day sale, online talk) against bodies copied from the web tests.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): event form rules`

### Task 10: Photos

**Files:** Create `services/event_photos.dart`, `widgets/photo_notice.dart`. Modify `events_api.dart`, `api_service.dart` (`uploadFile` gains `method`, default `POST`). Test `event_photos_test.dart`, `photo_notice_test.dart`.

**Interfaces, produces:** `EventsApi.setCover(slug, path)` (PUT, field `image`, 180 s receive timeout) and `removeCover(slug)`; `eventPhotosProvider`, kept alive, a port of `web/src/utils/eventCover.ts`: `send(slug, change)`, `drop(slug)`, state by slug. Signing out or changing account forgets everything, and a late answer is ignored.

Pick and shrink with the forum's own picker and `downscaleForumPhoto` (10 MB; the longest side 5000 px, so at most 25 megapixels). `PhotoNotice` ports `EventPhotoNotice.tsx`: progress, "Try again", "Choose another", "Skip the photo", in the mock's words (shot `create-photo`). The picked file is always copied into the app's own temporary folder first, since the picker's copy may be cleared before a retry, and deleted once saved or dropped.

- [ ] **Step 1: Write the failing tests:** `the_photo_is_put_not_posted`; `a_failed_photo_can_be_sent_again`; `choosing_another_while_one_is_sending_sends_the_last`; `an_unusable_photo_offers_choose_another`; `sign_out_forgets_the_photo`; `post_uploads_are_unchanged`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): event photos`

### Task 11: Create and edit

**Shots:** `create-new, create, create-online, create-bad, create-leave, create-photo, edit, list-member`

**Files:** Create `screens/event_form_screen.dart` and its field widgets. Modify `events_api.dart`, `app_router.dart` (`/events/new`, `/events/:slug/edit`), `events_screen.dart`. Test `event_form_screen_test.dart`.

**Interfaces, produces:** `class CreatedEvent { EventDetail event; ThreadError? threadError; }`, with `ThreadError { String code, message; }`; `Future<CreatedEvent> create(Map<String, Object?> body, {required String key})` and `update(slug, Map body)`; `EventFormScreen.create()` and `.edit(slug)`.

Rules:

- "Create event" replaces the plant check on the list when `options.can_create`. A signed-in member without it sees the premium note above the list (`list-member`), once `options` has answered.
- The create key belongs to the exact content sent: unchanged content is sent again with the same key, changed content with a new one. A lost answer shows the web's `publishErrorText`, without "another tab".
- After publishing, the form is replaced by the event page, and the photo goes up from there. Back leads to the list.
- Someone signed out or without premium sees the premium note, or a sign-in button, in place of the form. If the session ends while the form is open, the form stays with "Your session has ended. Sign in again." and a sign-in button that comes back to it.
- Leaving a changed form, by the cross, the back gesture or the system button, asks first.
- Errors appear under their fields and as a count at the top; the first is scrolled to and focused. A server error for a field that is not on screen goes to the top.
- Editing sends only what changed. `lockOf` closes the schedule of a cancelled or finished event. Edit starts from a fresh read.

- [ ] **Step 1: Write the failing tests:** one per shot; `a_lost_answer_sends_the_same_key`, with the text checked; `changed_content_gets_a_new_key`; `two_quick_presses_publish_once`; `no_permission_shows_the_note`; `the_back_gesture_asks_before_leaving`; `an_unchanged_form_leaves_at_once`; `a_session_ending_keeps_what_was_typed`; `signing_in_again_from_the_form_keeps_what_was_typed` (the real router, create and edit); `edit_sends_only_what_changed`; `the_keyboard_never_hides_the_focused_field`; `fits_at_320_and_200_percent`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Look** on the simulator: create a weekly market with a photo, then edit it.
- [ ] **Step 4: Commit** `feat(mobile): create and edit events`

### Task 12: The host's bar and sheets

**Shots:** `host, host-edit, host-date, host-cancel, host-confirm, host-off, host-back`

**Files:** Create `widgets/host_bar.dart`. Modify `events_api.dart`, `events_providers.dart`, `event_screen.dart`, `other_dates.dart`. Test `host_bar_test.dart`.

**Interfaces, produces:** `EventsApi.updateDate(slug, date, body)`, `cancel(slug)`, `restore(slug)`, `cancelDate(slug, date)`, `restoreDate(slug, date)`; `HostActions` on the detail, a port of `web/src/hooks/useHostActions.ts`.

Rules:

- The bar shows for `can_edit`; "You're hosting this event" only to the host, so staff see the buttons without it.
- An unconfirmed or refused action reloads the event before it says anything, with `hostActionErrorText` and `hostActionRefusal`.
- "Put it back on" in the list of dates has a row of its own, full width, under the date. In the mockup it was cut off at 200% text.
- After each action a line says what happened, and screen readers hear it.

- [ ] **Step 1: Write the failing tests:** one per shot; `put_it_back_on_fits_at_320_and_200_percent` (inside its card, at least 48 high, one tap calls restore); `a_one_off_event_skips_the_choice`; `cancelling_a_date_shows_on_the_list`; `an_unconfirmed_cancel_reloads_first`; `losing_the_right_to_manage_says_so`; `staff_are_not_called_the_host`.
- [ ] **Step 2: Run, implement, run** everything. Expected: fail, then pass.
- [ ] **Step 3: Look** on the simulator: cancel a date, put it back on, cancel the event, put it back on.
- [ ] **Step 4: Commit** `feat(mobile): cancel events and put them back on`
- [ ] **Step 5: Open PR B,** as for PR A.

---

## PR C: the forum

### Task 13: A thread for an event

**Shots:** `talk-start, talk-pick, talk-wait, talk-fail, talk-hidden`, and the Forum part of `create`

**Files:** Create `widgets/thread_row.dart`, `widgets/forum_field.dart`. Modify `events_api.dart`, `event_form_screen.dart`, `event_screen.dart`, `event_errors.dart`. Test `thread_row_test.dart`, `forum_field_test.dart`.

**Interfaces, produces:** `EventsApi.startThread(slug, String forum)`; `EventDiscussion.topicId` (`int?`), from `/forum/<board>/<id>-<slug>`; `postableForumsProvider(viewer)`: from `categoriesProvider`, the forums with `canPost`, not closed or locked, with their category's name.

Rules:

- An open thread shows to everyone; `available`, `pending` and `hidden` only to the host.
- The row opens the thread in the app, by `topicId`. An address that does not parse opens nothing and hides the row.
- With no forum to post in, the switch is not offered. If the forums fail to load, the field says so with "Try again".
- A failed thread never reads as a failed event. The notice keeps the chosen forum for "Try again", and is gone after leaving the page.

- [ ] **Step 1: Write the failing tests:** one per shot; `only_the_host_sees_a_waiting_thread`; `publish_with_a_thread_sends_the_forum`; `a_failed_thread_says_the_event_is_live`; `a_closed_forum_is_not_offered`; `two_forums_with_one_name_show_their_category`; `an_odd_address_hides_the_row`.
- [ ] **Step 2: Run, implement, run.** Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): start a forum thread for an event`

### Task 14: The event in its thread

**Shots:** `thread, thread-yes, thread-out, thread-plain, thread-off, thread-ended, thread-removed`

**Files:** Create `models/thread_event.dart`, `widgets/thread_event_card.dart`. Modify `forum_topic.dart` (`ThreadEvent? event`, in `fromJson` and `copyWith`), `forum_thread_screen.dart`, `forum_providers.dart` (topic reads). Test `thread_event_card_test.dart`; extend the thread screen's tests.

**Interfaces, produces:** `sealed class ThreadEvent` with `RemovedThreadEvent` and `LiveThreadEvent(EventSummary summary, bool ended, EventDateRow? nextDate, EventDateRow? lastDate)`.

Rules:

- The card replaces the large title above the posts and is announced as the heading. A removed event keeps the title, with the note under it. The bar at the top keeps the title.
- It leads the page even when the first post is waiting for approval, and when the thread has no posts.
- A reply here goes through Task 3's changes. Every topic read, the live ones too, takes a `mark()` first.
- Signed out: the buttons sign in and return to this thread.
- At large text "18 attending" and "View event" go on two lines.

- [ ] **Step 1: Write the failing tests:** one per shot; `the_title_is_not_repeated`; `a_live_update_does_not_undo_a_reply`; `a_reply_here_shows_on_the_event_page`; `cancelled_while_reading_turns_the_card`; `the_card_shows_without_posts`; `a_thread_without_an_event_is_unchanged`; `fits_at_320_and_200_percent`.
- [ ] **Step 2: Run, implement, run** all of `test/features/forum` too. Expected: fail, then pass.
- [ ] **Step 3: Commit** `feat(mobile): show the event in its thread`

### Task 15: Next event, and the whole path once

**Shot:** `forum`

**Files:** Create `widgets/next_event_card.dart`. Modify `events_providers.dart` (`nextEventProvider(viewer)`), `forum_screen.dart`. Tests: `next_event_card_test.dart`; extend the forum screen's.

Rules:

- The first row of the upcoming list, at the top of the forum, for signed-out visitors too. Nothing in its place while loading, when there is none, or on failure.
- If the member has already scrolled when it arrives, it does not push the page down: it waits for the next refresh or visit.
- Pull to refresh asks again; a new viewer starts fresh.

- [ ] **Step 1: Write the failing tests:** `shows_the_soonest_event`; `no_event_leaves_no_gap`; `a_failure_is_silent`; `a_late_answer_does_not_move_a_scrolled_page`; `refresh_asks_again`; `the_forum_does_not_wait_for_it`.
- [ ] **Step 2: Run, implement, run** everything. Expected: fail, then pass.
- [ ] **Step 3: Walk the whole path** on the iOS simulator, then the Android emulator (`10.0.2.2` in place of `localhost`): create an event with a photo and a thread, reply as a second member from the thread, cancel a date, put it back on. Do the reply once with VoiceOver on. Write down what was not checked.
- [ ] **Step 4: Commit** `feat(mobile): next event in the forum`
- [ ] **Step 5: Open PR C,** as for PR A.

---

## Not in this slice

- Removing the old `CommunityEvent` API (slice 5).
- Opening the app from a web link, a map of events, reminders before an event, events near you.
- Any change to the server. If a task finds it needs one, it stops and says so.
