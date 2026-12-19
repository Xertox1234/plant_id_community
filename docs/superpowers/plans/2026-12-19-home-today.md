# Home tab "Today" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the brochure Home tab of the Flutter app with a screen built from the user's own plants: care due today, a plant that needs a look, this week, one blog post, one forum thread.

**Architecture:** Pure functions in `home_today.dart` decide which screen shows and what the headline says. Small section widgets under `lib/features/home/widgets/` each read one existing provider. `HomePage` picks the screen and lays the sections out. No backend, Firestore-rules or web change.

**Tech Stack:** Flutter, Riverpod 3 (`@riverpod` + build_runner), go_router, the existing My Plants data layer (`myPlantsViewProvider`, `logDueCare`), Canopy tokens (`GreenThumbExtension`, `AppTypography`).

**Spec:** `docs/superpowers/specs/2026-12-19-home-today-design.md` (approved by the owner 2026-12-19; the bundled example photo is kept).

## Global Constraints

- All paths are relative to `plant_community_mobile/` unless they start with `docs/` or `todos/`.
- Work in the worktree `.claude/worktrees/home-today-design`, branch `docs/home-today-design` renamed to `feat/home-today` before the first code commit. Never edit the main checkout.
- "Signed in" means `currentUserIdProvider` is not null.
- Care is logged only through `logDueCare` (`lib/features/my_plants/widgets/log_care.dart`).
- Plants open with `context.push(myPlantPath(uuid))`; photos use `PlantPhoto`; `PlantTile` and its static keys are not used on Home.
- A forum thread opens with `context.pushNamed('forumTopic', pathParameters: {'id': '${topic.id}'}, extra: topic.title)`. A blog post opens with `context.pushNamed('blogPost', …)` exactly as `blog_list_screen.dart:46` does.
- Tabs are switched with `context.go(AppRoutes.profile)` / `context.go(AppRoutes.myPlants)`.
- Test keys: `HomePage.checkPlantKey = Key('home-check-plant')` opens `AppRoutes.camera`; `HomePage.justIdentifyKey = Key('home-just-identify')` opens `'${AppRoutes.camera}?mode=identify'`.
- Colours and type come from `context.canopy` / `Theme.of(context).colorScheme` and `AppTypography` only. No raw `Color(0x…)` or font sizes. `.withValues(alpha:)`, never `.withOpacity`.
- Every tap target is at least 44 × 44 logical pixels. Layout must hold at text scale 1.5 on a 375-wide screen.
- With `MediaQuery.disableAnimationsOf(context)` true, animated changes cut.
- Bottom padding keeps `MainShell.fabClearanceOf(context)`. No second floating button.
- `FeatureCard` (`lib/shared/widgets/feature_card.dart`) is not deleted.
- After any `@riverpod` change: `flutter pub run build_runner build --delete-conflicting-outputs`, and commit the `.g.dart`.
- Before each commit: `dart format .` and `flutter analyze` report nothing new. If the commit hook's review gate blocks, stop and ask the owner; do not set `SKIP_KIMI_REVIEW`.
- Exact copy is quoted in the tasks. Do not reword it.

## Review Focus

1. Returning user on a new phone: first snapshot is an empty cached read. Expect placeholders, not "Let's meet your first plant." (Task 1, Task 7).
2. `view.error` set before the first snapshot (`loaded` false): expect the message row, not endless placeholders; `permission-denied` gets the verify-email copy (Task 1, Task 7).
3. Plant with no photo, an empty common name and a 40-character scientific name on a due card at text scale 1.5: no overflow, name on one ellipsised line (Task 3).
4. "Watered" tapped, then Undo: the card leaves and comes back; the pager does not throw when its page count drops to zero or one mid-swipe (Task 3).
5. Blog and forum requests fail or return nothing: their cards are absent, the two link rows still show, no error text (Task 5).

## File Structure

| File | Responsibility |
|---|---|
| `lib/features/home/home_today.dart` | Pure functions: screen choice, headline, standfirst, plant needing a look, this-week rows |
| `lib/features/home/home_providers.dart` (+ `.g.dart`) | `homeDisplayName`, `homeLatestPost`, `homeThread` |
| `lib/features/home/home_motion.dart` | Home's duration, curve and corner-radius constants |
| `lib/features/home/widgets/home_header.dart` | Date label and avatar / Sign in |
| `lib/features/home/widgets/home_headline.dart` | Headline and standfirst |
| `lib/features/home/widgets/due_pager.dart` | Due cards and pager |
| `lib/features/home/widgets/health_card.dart` | "Needs a look" |
| `lib/features/home/widgets/week_list.dart` | "This week" |
| `lib/features/home/widgets/reading_section.dart` | Blog card, thread card, two link rows |
| `lib/features/home/widgets/check_row.dart` | "Something look off?" row, allowance line, identify link |
| `lib/features/home/widgets/new_user_card.dart` | Example photo card with the two scan controls |
| `lib/features/home/widgets/home_skeleton.dart` | Loading placeholders |
| `lib/features/home/home_page.dart` | Screen choice, layout, rollover, rejections, refresh |
| `assets/images/home_example_plant.jpg` | Example photo |
| `test/features/home/support/home_test_support.dart` | `plant(…)`, `viewOf(…)`, `wrapHome(…)` |

---

### Task 1: Screen choice and copy as pure functions

**Files:**

- Create: `lib/features/home/home_today.dart`
- Test: `test/features/home/home_today_test.dart`
- Create: `test/features/home/support/home_test_support.dart`

**Interfaces:**

- Consumes: `MyPlantsView`, `DueCare`, `MyPlant`, `daysUntil`, `PlantTile.nameOf`.
- Produces:

  ```dart
  enum HomeScreenKind { newUser, loading, loadError, verifyEmail, today }
  HomeScreenKind homeScreenKind({required String? uid, required MyPlantsView view, required bool emptyCacheTimedOut});
  String homeHeadline(MyPlantsView view, {String? displayName});
  String? homeStandfirst(MyPlantsView view, DateTime now);
  ({MyPlant plant, int others})? plantNeedingLook(List<MyPlant> plants);
  List<DueCare> weekRows(MyPlantsView view, DateTime now); // within 7 days, at most 4
  ```

- Test support produces:

  ```dart
  MyPlant plant(String uuid, {String common = '', String latin = '', String? photoUrl, String status = 'healthy', String source = 'default', String summary = '', DateTime? healthAt, int? wateringDays, List<NextTask> tasks = const [], List<PendingRescan> rescans = const []});
  MyPlantsView viewOf(List<MyPlant> plants, DateTime now, {bool loaded = true, bool fromCache = false, Object? error});
  ```

  `viewOf` fills `dueToday` and `upcoming` with the same rule as `myPlantsView` (`days <= 0`; `1..14`).

- [ ] **Step 1: Write the support file and the failing tests**

`homeScreenKind` cases (name each test after its row):

| uid | view | timedOut | expect |
|---|---|---|---|
| null | any | false | newUser |
| 'u' | error = `FirebaseException(plugin: 'x', code: 'permission-denied')`, no plants | false | verifyEmail |
| 'u' | error = `Exception()`, loaded false | false | loadError |
| 'u' | error set, one plant | false | today |
| 'u' | loaded false, no error | false | loading |
| 'u' | loaded, no plants, fromCache | false | loading |
| 'u' | loaded, no plants, fromCache | true | newUser |
| 'u' | loaded, no plants, not fromCache | false | newUser |
| 'u' | loaded, one plant | false | today |

`homeHeadline` (with `now = 2026-12-19`):

```dart
expect(homeHeadline(viewOf([monsteraWaterDue], now)), 'Monstera needs you today.');
expect(homeHeadline(viewOf([monsteraWaterDue], now), displayName: 'Sam Lee'), 'Monstera needs you today, Sam.');
expect(homeHeadline(viewOf([monsteraWaterAndFeedDue], now)), 'Monstera needs you today.');
expect(homeHeadline(viewOf([a, b], now)), 'Two plants need you today.');
expect(homeHeadline(viewOf(elevenDue, now)), '11 plants need you today.');
expect(homeHeadline(viewOf([notDue], now), displayName: 'Sam'), 'Nothing to do today.');
expect(homeHeadline(viewOf([monsteraWaterDue], now), displayName: '  '), 'Monstera needs you today.');
```

`homeStandfirst`: null when anything is due; `'Next up: Fiddle-leaf fig on Tuesday.'` when nothing is due and the soonest upcoming task is Tue 22 Dec; null when nothing is upcoming.

`plantNeedingLook`: null for all-healthy; null for `status: 'diseased', source: 'default'`; picks `struggling` over `diseased`; picks the later `healthAt` on a tie; an unknown status `'odd'` ranks after `fair`; `others` is the count of the rest that qualify.

`weekRows`: a task in 8 days is excluded; five tasks within 7 days return the soonest four.

- [ ] **Step 2: Run to verify failure**

Run: `flutter test test/features/home/home_today_test.dart`
Expected: FAIL, `home_today.dart` does not exist.

- [ ] **Step 3: Implement `home_today.dart`**

Order of checks in `homeScreenKind` is the table's order. Counts are of distinct plant uuids in `view.dueToday`. Number words: two, three, four, five, six, seven, eight, nine, ten; digits from 11. The name is the first whitespace-separated word of the trimmed `displayName`. Weekday in the standfirst: `DateFormat('EEEE')` on the local date. Severity rank: `struggling`, `dying`, `dead` = 0; `fair`, `diseased`, `pest_damage` = 1; anything else = 2. A plant qualifies when `status` is not `thriving`/`healthy` and `source != 'default'`.

- [ ] **Step 4: Run to verify pass**

Run: `flutter test test/features/home/home_today_test.dart`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git branch -m feat/home-today
git add lib/features/home/home_today.dart test/features/home
git commit -m "feat(home): screen choice and headline rules for Today"
```

---

### Task 2: Home providers, header and headline

**Files:**

- Create: `lib/features/home/home_providers.dart`, `lib/features/home/home_motion.dart`, `lib/features/home/widgets/home_header.dart`, `lib/features/home/widgets/home_headline.dart`
- Modify: `test/features/home/support/home_test_support.dart`
- Test: `test/features/home/home_header_test.dart`

**Interfaces:**

- Consumes: Task 1 functions; `authServiceProvider`, `blogPostsProvider(null)`, `homeRecentTopicsProvider`, `forumViewerProvider`, `myPlantsClockProvider`.
- Produces:

  ```dart
  @riverpod String? homeDisplayName(Ref ref);            // firebaseUser?.displayName, trimmed, null when empty
  @riverpod Future<BlogPostSummary?> homeLatestPost(Ref ref);   // first item of blogPostsProvider(null), null on empty or error
  @riverpod Future<ForumRecentTopic?> homeThread(Ref ref);      // first topic with isPinned false, null on empty or error
  const homeFade = Duration(milliseconds: 200); const homeCurve = Curves.easeOutCubic;
  const homeRadiusLg = 22.0; const homeRadiusXl = 28.0; // Canopy radius lg / xl; the theme extension has no radius tokens
  class HomeHeader extends ConsumerStatefulWidget { const HomeHeader({super.key, this.now}); final DateTime Function()? now; }
  class HomeHeadline extends StatelessWidget { const HomeHeadline({super.key, required this.title, this.standfirst}); }
  ```

- Test support gains:

  ```dart
  Widget wrapHome(Widget child, {String? uid = 'u1', MyPlantsView? view, String? displayName, BlogPostSummary? post, ForumRecentTopic? thread, ScanAllowance? allowance, DateTime? now, Brightness brightness = Brightness.light, GoRouter? router});
  ```

  It overrides `currentUserIdProvider`, `myPlantsViewProvider` (`overrideWithValue`), `homeDisplayNameProvider`, `homeLatestPostProvider`, `homeThreadProvider`, `scanAllowanceProvider`, `myPlantsClockProvider`, and wraps in `MaterialApp.router` with a recording `GoRouter` whose routes cover `/home`, `/profile`, `/my-plants`, `/my-plants/care`, `/my-plants/:uuid`, `/camera`, `/care`, `/blog`, `/login`, and the named routes `blogPost` and `forumTopic`.

- [ ] **Step 1: Write failing widget tests**

```dart
testWidgets('shows the date in the label style', …);        // now 2026-12-19 → finds 'SAT 19 DEC'
testWidgets('avatar shows the initial and opens Profile', …); // displayName 'sam' → finds 'S'; tap → location '/profile'
testWidgets('no display name shows a person icon', …);        // finds LucideIcons.user
testWidgets('signed out shows Sign in and opens login', …);   // uid null → tap 'Sign in' → '/login'
testWidgets('date changes after midnight while signed out', …); // clock 23:59:30, pump 31 s with clock advanced → 'SUN 20 DEC'
testWidgets('avatar tap target is at least 44', …);
```

- [ ] **Step 2: Run to verify failure**

Run: `flutter test test/features/home/home_header_test.dart` — FAIL, files missing.

- [ ] **Step 3: Implement**

`HomeHeader` owns a midnight `Timer` and an `AppLifecycleListener(onResume:)` that call `setState`; both are disposed. Date format: `DateFormat('EEE d MMM')` upper-cased, style `AppTypography` label (mono, letter-spaced), colour `ext.ink3`. `HomeHeadline`: title in the display style, standfirst in body-lg `ext.ink2`. The two future providers catch errors and return null. Run build_runner.

- [ ] **Step 4: Run to verify pass** — `flutter test test/features/home/home_header_test.dart`, all pass.

- [ ] **Step 5: Commit** — `git commit -m "feat(home): header, headline and Home providers"`

---

### Task 3: Due cards

**Files:**

- Create: `lib/features/home/widgets/due_pager.dart`
- Test: `test/features/home/due_pager_test.dart`

**Interfaces:**

- Consumes: `DueCare`, `logDueCare`, `dueLabel`, `daysUntil`, `PlantPhoto`, `PlantTile.nameOf`, `myPlantPath`.
- Produces: `class DuePager extends ConsumerStatefulWidget { const DuePager({super.key, required this.due, required this.now}); final List<DueCare> due; final DateTime now; }`

- [ ] **Step 1: Write failing tests**

```dart
testWidgets('one task: full-width card, no page dots', …);
testWidgets('three tasks: pager with three dots, next card peeks', …);
testWidgets('chip shows dueLabel text', …);            // due today → 'Today'; 2 days ago → '2 days late'
testWidgets('interval line shows when known', …);       // wateringDays 9 → 'Every 9 days'; null → absent
testWidgets('button reads Watered for watering, Fed for fertilizing', …);
testWidgets('Watered sends LogCare through the outbox', …); // override myPlantsOutboxProvider with a recorder; expect one LogCare(plant: uuid, activity: 'watering')
testWidgets('card tap opens the plant', …);             // location '/my-plants/<uuid>'
testWidgets('semantics label names plant and task', …);  // 'Monstera, watering due today'
testWidgets('no photo, empty common name, 40-char latin, text scale 1.5, width 375: no overflow', …);
testWidgets('list shrinking from 3 to 1 to 0 while on page 3 does not throw', …);
```

- [ ] **Step 2: Run to verify failure** — `flutter test test/features/home/due_pager_test.dart`, FAIL.

- [ ] **Step 3: Implement `DuePager`**

Card: aspect 3:4 capped at 404 high, radius `homeRadiusXl`, `PlantPhoto` filling it, chip top-left (late: `ext.berry` fill; today: `ext.clay` fill, text colour with contrast ≥ 4.5:1), bottom panel on `ext.surface2` with the name (h2, one line, ellipsis), scientific name italic (one line, ellipsis, hidden when it equals the name), the interval line, and a filled pill button. Two or more: `PageView` with `viewportFraction` 0.82 and `padEnds: false`, dots below. Clamp the controller's page when `due.length` shrinks. Keys: `ValueKey('due-${plant.uuid}-${task.taskType}')` on each card.

- [ ] **Step 4: Run to verify pass.**

- [ ] **Step 5: Commit** — `git commit -m "feat(home): due-today photo cards with care logging"`

---

### Task 4: "Needs a look" and "This week"

**Files:**

- Create: `lib/features/home/widgets/health_card.dart`, `lib/features/home/widgets/week_list.dart`
- Test: `test/features/home/health_card_test.dart`, `test/features/home/week_list_test.dart`

**Interfaces:**

- Consumes: `plantNeedingLook`, `weekRows`, `healthColorOf`, `PlantPhoto`, `PlantTile.nameOf`.
- Produces:

  ```dart
  class HealthCard extends StatelessWidget { const HealthCard({super.key, required this.plant, required this.others}); }
  class WeekList extends StatelessWidget { const WeekList({super.key, required this.rows}); final List<DueCare> rows; }
  ```

- [ ] **Step 1: Write failing tests**

Health card: heading `'Needs a look'`; title `'Marble Queen · Diseased'` (name, ` · `, `health.label`); the summary text; button `'Re-check with a photo'` → location `/camera?mode=diagnose&plant=<uuid>`; with one `PendingRescan` the button is absent and `'Re-check in progress'` shows; `others: 2` shows `'and 2 more'` → `/my-plants`; `others: 0` shows no such link; empty summary shows no empty gap (finder for the summary key finds nothing).

Week list: heading `'This week'`; one row per entry with the name, `'Water'` or `'Feed'`, and the day as `'TUE 22'`; row tap → `/my-plants/<uuid>`; each row at least 44 high.

- [ ] **Step 2: Run to verify failure.**
- [ ] **Step 3: Implement both widgets.** Health card on `ext.surface2`, radius `homeRadiusLg`, 84 px photo, outlined full-width button. Week rows: 48 px `PlantPhoto` thumb radius 14, divider `ext.line` between rows, day in the label style.
- [ ] **Step 4: Run to verify pass.**
- [ ] **Step 5: Commit** — `git commit -m "feat(home): health card and this-week list"`

---

### Task 5: Reading section and check row

**Files:**

- Create: `lib/features/home/widgets/reading_section.dart`, `lib/features/home/widgets/check_row.dart`
- Test: `test/features/home/reading_section_test.dart`, `test/features/home/check_row_test.dart`

**Interfaces:**

- Consumes: `homeLatestPostProvider`, `homeThreadProvider`, `scanAllowanceProvider`, `ScanMode`.
- Produces:

  ```dart
  class ReadingSection extends ConsumerWidget { const ReadingSection({super.key}); }
  class CheckRow extends ConsumerWidget { const CheckRow({super.key}); }
  class AllowanceLine extends ConsumerWidget { const AllowanceLine({super.key, this.align = TextAlign.center}); } // moved from home_page.dart's _AllowanceLine, text rules unchanged
  ```

- [ ] **Step 1: Write failing tests**

Reading: heading `'From the blog'`; link `'All posts'` → `/blog`; post card shows the title and `'4 min read'` (absent when `readingTime` is null) and opens named route `blogPost`; thread card shows the title, `topic.board.title`, `'12 replies'` (`'1 reply'` for one), a `'Solved'` chip only when `isSolved`, and opens named route `forumTopic` with `extra == title`; post null → no post card; thread null → no thread card; both null → heading and `'All posts'` still show, and rows `'Care list'` → `/my-plants/care` and `'Look up care for any plant'` → `/care` always show; no text containing `'error'` or `'Couldn't'` anywhere.

Check row: `'Something look off?'`; key `home-check-plant` tap → `/camera`; key `home-just-identify` with text `'Just identify a plant'` tap → `/camera?mode=identify`; allowance 1 → `'1 check left today'`; allowance null → no allowance text; the row's right edge is at least 74 px from the screen's right edge.

- [ ] **Step 2: Run to verify failure.**
- [ ] **Step 3: Implement.** Post card: cover at 16:10, radius `homeRadiusLg`, title h3; no cover image → a `CanopyTile` tone block of the same size. Thread card on `ext.surface2`. Link rows: 48 high with a chevron.
- [ ] **Step 4: Run to verify pass.**
- [ ] **Step 5: Commit** — `git commit -m "feat(home): reading section and check row"`

---

### Task 6: New-user card, example photo and skeleton

**Files:**

- Create: `assets/images/home_example_plant.jpg`, `lib/features/home/widgets/new_user_card.dart`, `lib/features/home/widgets/home_skeleton.dart`
- Modify: `pubspec.yaml` (add under `flutter:` an `assets:` list with `- assets/images/home_example_plant.jpg`)
- Test: `test/features/home/new_user_card_test.dart`

**Interfaces:**

- Produces: `class NewUserCard extends StatelessWidget { const NewUserCard({super.key}); }`, `class HomeSkeleton extends StatelessWidget { const HomeSkeleton({super.key}); }`

- [ ] **Step 1: Add the asset.** Source: the monstera mock photo on the canvas "Home tab redesign" (asset `a790c8e9bb80b99fa0bdd2937146d3df`), also at `/private/tmp/claude-501/s/661011590996/scratchpad/home/img/monstera.jpg` while the scratchpad lasts.

```bash
sips -Z 800 -s format jpeg -s formatOptions 80 <source> --out assets/images/home_example_plant.jpg
```

Expected: a JPEG whose long side is 800 px and size under 200 KB.

- [ ] **Step 2: Write failing tests**

```dart
testWidgets('shows the example photo labelled Example', …);      // Image.asset with that path; text 'Example'
testWidgets('Check a sick plant opens the camera', …);             // key home-check-plant → '/camera'
testWidgets('Just identify a plant opens identify mode', …);       // key home-just-identify → '/camera?mode=identify'
testWidgets('shows the allowance line when signed in', …);
testWidgets('photo has a semantics label', …);                     // 'Example: a Monstera in a living room'
testWidgets('skeleton has no spinner and no text', …);
```

- [ ] **Step 3: Run to verify failure.**
- [ ] **Step 4: Implement.** Card radius `homeRadiusXl` on `ext.surface2`; photo 230 high, `BoxFit.cover`, alignment `Alignment(0, -0.4)`; filled button `'Check a sick plant'` 52 high with the stethoscope icon; text link below; `AllowanceLine`. Skeleton: blocks in `ext.surface3` shaped as two headline lines and one due card; `ExcludeSemantics` with one label `'Loading your plants'`.
- [ ] **Step 5: Run to verify pass.**
- [ ] **Step 6: Commit** — `git commit -m "feat(home): new-user card, example photo and loading skeleton"`

---

### Task 7: Assemble `HomePage` and repair dependent tests

**Files:**

- Modify: `lib/features/home/home_page.dart` (rewrite), `test/features/home/home_page_test.dart`, `test/integration/plant_identification_flow_test.dart`, `test/routing/app_router_test.dart`, `test/routing/navigation_shell_test.dart`, `test/services/push_message_router_service_test.dart`

**Interfaces:**

- Consumes: everything from Tasks 1–6; `DayRollover`, `RejectionSnackBars`, `OnboardingChecklistCard`, `CanopyGround`, `MainShell.fabClearanceOf`, `myPlantsMirrorProvider`.
- Produces: `class HomePage extends ConsumerStatefulWidget { const HomePage({super.key, this.now}); final DateTime Function()? now; static const checkPlantKey, justIdentifyKey; }`

- [ ] **Step 1: Rewrite `home_page_test.dart` (failing)**

Keep the existing scan-allowance tests that still apply (allowance text rules, the `_ScanServer` flow), pointing them at the new controls. Remove only assertions on `FeatureCard`, `BrandLockup`, `CanopyLabel('Plant health check')`, "Get Started" and the old hero copy. Add:

```dart
testWidgets('signed out: new-user screen, no checklist', …);       // 'Let's meet your first plant.'; no OnboardingChecklistCard
testWidgets('signed in, no plants: new-user screen with checklist', …);
testWidgets('not loaded: skeleton, and no new-user headline', …);
testWidgets('empty cached snapshot: skeleton, then new-user screen after 3 s', …); // pump(const Duration(seconds: 3))
testWidgets('plants arriving within 3 s cancel the switch', …);
testWidgets('load error: Couldn't load your plants, Try again invalidates the mirror', …);
testWidgets('permission-denied: Verify your email to see your plants', …);
testWidgets('today: sections in order', …); // header, headline, DuePager, HealthCard, WeekList, ReadingSection, CheckRow by vertical position
testWidgets('today with nothing due: no DuePager, standfirst Next up…', …);
testWidgets('healthy plants: no HealthCard', …);
testWidgets('no upcoming: no WeekList', …);
testWidgets('a server rejection shows a snack bar', …);
testWidgets('pull to refresh invalidates the post and thread providers', …);
testWidgets('app resume invalidates the post and thread providers', …);
testWidgets('bottom padding includes the FAB clearance', …);
testWidgets('dark theme builds without overflow at 375 wide, text scale 1.5', …);
```

New-user copy, exact: headline `Let's meet your first plant.`; standfirst `Take one photo. We'll name it, check its health and set up its care.` Error row copy, exact: `Couldn't load your plants` with button `Try again`; `Verify your email to see your plants` with body `Open the link we emailed you, then finish signing in.`

- [ ] **Step 2: Run to verify failure** — `flutter test test/features/home/home_page_test.dart`.

- [ ] **Step 3: Rewrite `HomePage`**

`ConsumerStatefulWidget` with `RejectionSnackBars, DayRollover`; `initState` calls `startDayRollover(_now)` and `listenForRejections()`, and creates an `AppLifecycleListener(onResume:)` that invalidates `homeLatestPostProvider` and `homeThreadProvider`. A 3-second `Timer` starts when `uid != null && view.loaded && view.plants.isEmpty && view.isFromCache`, sets `_emptyCacheTimedOut`, and is cancelled and reset when that condition ends. Body: `CanopyGround` > `SafeArea` > `RefreshIndicator` > `SingleChildScrollView(physics: AlwaysScrollableScrollPhysics())`. Sections are separated by `ext.gapY * 3`; a section that is absent leaves no gap. Screen switches use `AnimatedSwitcher(duration: homeFade)`, or zero duration with animations disabled. Delete `_FeatureData`, `_buildFeaturesGrid`, `_buildHeroSection` and the old `_AllowanceLine`.

- [ ] **Step 4: Run to verify pass** — `flutter test test/features/home`.

- [ ] **Step 5: Repair the other tests that mount Home**

Run: `flutter test test/integration/plant_identification_flow_test.dart test/routing test/services/push_message_router_service_test.dart`
For each failure: add overrides for `homeLatestPostProvider` and `homeThreadProvider` (returning null) where Home now starts requests, and replace steps that tapped "Get Started" or expected "Houseplant MD" / "Photograph the problem" on Home with a tap on `HomePage.checkPlantKey`. Do not delete a test; if one asserts something that no longer exists anywhere, say so in the commit body.

- [ ] **Step 6: Full suite**

Run: `flutter analyze && flutter test`
Expected: analyzer clean; every test passes, including `test/core/theme/canopy_visual_golden_test.dart` and `test/shared/widgets/feature_card_test.dart`.

- [ ] **Step 7: Commit** — `git commit -m "feat(home): Today screen built from the user's plants"`

---

### Task 8: Stills and hand-over

**Files:**

- Create: `test/features/home/home_stills_test.dart`

- [ ] **Step 1: Write the stills test**, skipped unless the environment has `HOME_STILLS=1`, loading the real fonts the way `test/core/theme/canopy_visual_golden_test.dart` does. It renders at 393 × 852, device pixel ratio 3, light and dark: Today with six plants (two due, one 2 days late; one `diseased` from a scan with a summary; one with no photo; one named `Zamioculcas zamiifolia 'Raven'` with no common name), Today with nothing due, new-user signed in, new-user signed out, loading, load error. Photos come from local test images through an `apiServiceProvider`/image override, not the network. Output directory: `/Volumes/U34Bolt/plant_id_community/tmp/home-stills/` (check the drive is mounted with the `df` test from the owner's global instructions; if not, stop and ask).

- [ ] **Step 2: Render** — `HOME_STILLS=1 flutter test test/features/home/home_stills_test.dart`. Expected: 12 PNGs.

- [ ] **Step 3: Look at every still.** Check against the spec section by section: no clipped or overlapping text, chip and button contrast, the floating button not covering the check row, dark mode legible. Fix in the owning task's widget, re-run that task's tests and the stills.

- [ ] **Step 4: Commit** — `git commit -m "test(home): stills harness for the Today screen"`

- [ ] **Step 5: Hand over.** Show the owner the stills. Say what they do not cover: real photos from his account, the pager's feel, haptics, pull-to-refresh, and the 3-second empty-cache switch on a real cold start. The owner checks those on his phone before merge. Do not open a PR or push until he asks.
