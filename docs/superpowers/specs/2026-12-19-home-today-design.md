# Home tab "Today" — design

Date: 2026-12-19
Status: approved by the owner 2026-12-19
Scope: `plant_community_mobile` only. No backend, web or Firebase change.

## Why

The owner's words: the Home tab "offers no visual excitement and looks like it
was made by AI", and "personalization is key". Today Home is a brochure: a
hero, the onboarding checklist, five identical feature cards and a second
"Get Started" button. Nothing on it changes with the user's plants.

Three directions were mocked on a canvas. The owner picked **A, "Today"**: Home
leads with what the user's own plants need today. He then chose to build it
from data the app already has, and to file the day-by-day treatment plan as
todo 741.

## Goals

- Home shows the signed-in user's own plants: which need care today, with
  their photos, and lets them log that care without leaving Home.
- A new or signed-out user gets a Home that points at one action: scan a
  first plant.
- Canopy colours and fonts are unchanged. Layout, scale and photography are
  free.
- Every route Home reaches today is still reachable.

## Non-goals

- The "day 4 of 14" treatment step track (todo 741).
- Room names on plants. The model has none.
- Guides or threads matched to the user's plants. The app shows the latest.
- A notification bell. The app has no app-wide notification centre.
- Any backend, Firestore-rules or web change.

## Anti-goals

- A second way to log care. Home must use the same outbox path as My Plants.
- A flash of the new-user screen for a returning user while plants load.
- Headings that claim personalisation the data does not back ("For your
  plants" over a generic latest post).

## Constraints

- Home stays mounted in the tab shell, so it must update at midnight and when
  the app resumes, as My Plants does.
- The shell's stethoscope button floats over every tab. Home keeps
  `MainShell.fabClearanceOf(context)` bottom padding and adds no second
  floating button.
- Test keys `home-check-plant` and `home-just-identify` stay, on the controls
  that open the camera in diagnose and identify mode.
- Riverpod 3 `@riverpod` providers, Canopy tokens through
  `GreenThumbExtension` and `AppTypography`, no raw colours or font sizes in
  feature code.

## Approaches considered

1. **Existing data only (chosen).** Build the whole screen from
   `myPlantsViewProvider`, the blog and forum providers and the scan
   allowance. The treatment card becomes a health card.
2. **Option 1 plus a treatment-plan backend.** Makes the step track real, but
   is a second project and would hold Home back. Filed as todo 741.
3. **Hero only.** Replace the top of Home and keep the five feature cards.
   Smallest, but keeps the part the owner disliked.

The owner picked 1 on 2026-12-19: "Option 1 but create a todo for the
treatment plan."

## What the user sees

Mockups: canvas "Home tab redesign", boards "A · Today (with plants)" and
"A · Today (new user)". Where this document and the mockup differ, this
document wins; the differences are listed under "Changes from the mockup".

### Which screen

Checked in this order. "Signed in" means `currentUserIdProvider` is not null,
as in `MyPlantsScreen`.

| Condition | Screen |
|---|---|
| No signed-in user | New-user screen, without the checklist |
| `view.error` set and no plants to show | Today screen with the plant sections replaced by one message row. The row follows `MyPlantsScreen`: for `permission-denied` it says to verify the email address; otherwise "Couldn't load your plants" with "Try again", which invalidates the mirror provider |
| `view.loaded` false, or no plants and `view.isFromCache` | Loading screen. After 3 seconds of an empty cached result it becomes the new-user screen, so an offline new user is not left on placeholders |
| Loaded, no plants | New-user screen |
| One or more plants | Today screen |

### Today screen, top to bottom

1. **Header row.** Today's date in the label style ("SAT 19 DEC") on the
   left. On the right a round avatar that opens the Profile tab: the first
   letter of the Firebase `displayName`, or a person icon when it is empty.
   The date must also change at midnight for a signed-out user, where the
   plant view never changes.
2. **Headline** in the display font, one of:
   - one task due: "Monstera needs you today."
   - several due: "Two plants need you today." (counts distinct plants, in
     words up to ten, digits above)
   - none due, something upcoming: "Nothing to do today." with a standfirst
     "Your 4 plants are on schedule." ("Your plant is on schedule." for
     one). The next task is named by the next-up card below, not here.
   - none due, nothing upcoming: "Nothing to do today."
   When the Firebase `displayName` is set, its first word is appended to the
   first two forms ("…today, Sam."). Plant names come from
   `PlantTile.nameOf`. One plant with watering and feeding both due counts as
   one plant.
3. **Due cards.** One card per entry of `view.dueToday`, in that order.
   - Each card is a tall photo card: the plant's photo fills it, a chip top
     left shows the existing `dueLabel` text unchanged ("Today", or its late
     wording), and a
     solid panel at the bottom carries the plant's name, its scientific name
     on one ellipsised line, "Every 9 days" when the interval is known, and
     a filled button "Watered" or "Fed".
   - A plant without a photo shows the same placeholder My Plants uses.
   - One card: full width. Two or more: a horizontal pager with the next
     card peeking and page dots.
   - The button calls the existing `logDueCare`. The card leaves when the
     view updates; Undo in the snack bar brings it back.
   - Tapping the card outside the button opens that plant's screen with
     `context.push(myPlantPath(uuid))`. Photos use `PlantPhoto`. `PlantTile`
     and its static keys are not reused, because My Plants stays mounted.
   - A plant with watering and feeding both due gets two cards.
   - **Nothing due, something upcoming: one next-up card** (cook session
     2026-12-20) for the soonest upcoming task, so a quiet day still opens
     on a plant. Photo on top with a chip "Next up · tomorrow" (the
     `dueLabel` text in lower case), then the name, scientific name, "Water
     every 14 days", and one quiet button "Water early" / "Feed early"
     (not the filled style: nothing is due), which logs the care early through `logDueCare`. Tapping the card opens the plant.
   - A next-up plant with no photo shows a bundled drawing of its species where
     one exists (17 common houseplants, matched on the Latin name only: a
     whole genus where its houseplants look alike, else named species;
     `species_art.dart`; AI-generated, not botanically verified; dimmed in
     dark theme; Home only, My Plants keeps its tone tiles), with the photo
     prompt still under the name. Any other plant leads with its name on a
     tinted band with a
     drawn leaf (never a photograph: a washed-out example photo was tried and
     read as that plant's own picture), then
     a tappable row "Add its photo with a health check" with the line "Uses
     one of today's checks." The button opens
     `/camera?mode=diagnose&plant=<uuid>`. It is worded as a check because it
     is one: there is no plain photo upload, a plant's picture is the best
     photo of its newest kept scan, and the scan spends a daily check. While
     that plant has a pending re-scan the row is not tappable and reads
     "Health check in progress".
   - Nothing due and nothing upcoming: no card.
4. **Check row** (see 8 for its contents). It sits directly under the cards.
5. **Health card**, only when a plant's health status is not `thriving` or
   `healthy` and its source is not `default`.
   - Heading "Needs a look".
   - Shows the plant's photo, "Marble Queen · Diseased" (name and health
     label), the health summary, and an outlined button "Re-check with a
     photo" that opens `/camera?mode=diagnose&plant=<uuid>`.
   - While that plant has a pending re-scan, the button is replaced by the
     text "Re-check in progress".
   - Several such plants: show the worst (struggling, dying, dead before
     fair, diseased, pest damage; any other status last; ties by most recent
     `updatedAt`) and a link
     "and 2 more" to the My Plants tab.
6. **This week.** Heading "This week". Up to four rows from `view.upcoming` that fall
   within seven days, grouped on one card: thumbnail, name, task, and the day
   in the label style ("TUE 22"). A row opens the plant's screen. Each row
   ends in an outlined button naming the care, "Water" or "Feed" (at
   least 44 pt, labelled "Log watering for Snake plant") that logs that care
   early through `logDueCare`, with the same Undo. The task the next-up card
   shows is left out. Hidden when empty.
7. **Reading.** Heading "Worth reading" (it holds a blog post and a forum
   thread; was "From the blog"), link "All posts" to
   `AppRoutes.blog`. `blogPostsProvider(null)` returns every post, not only
   care guides, so the heading does not say "guide".
   - The newest blog post as a wide cover card with its title and reading
     time.
   - One forum thread card: the first unpinned topic from
     `homeRecentTopicsProvider`, with its board, reply count and a "Solved"
     chip when solved. It opens the thread with
     `context.pushNamed('forumTopic', …)` as the forum home does, never `go`.
   - Each hides on loading failure or when empty; no error text.
   - Both refetch on pull-to-refresh and when the app resumes, because Home
     never unmounts.
   - Two plain rows that always show: "Care list" to `AppRoutes.careList`
     and "Look up care for any plant" to `AppRoutes.care`.
8. **Check row contents.** An outlined row "Something look off?" with the allowance
   line under it ("1 check left today"), opening the camera in diagnose mode
   (key `home-check-plant`). Under it, on the same card, a second row "Just identify a plant"
   (key `home-just-identify`). The row's right edge stops short of the
   floating button.

### New-user screen

1. The same header row (no avatar when signed out; a "Sign in" text button
   instead).
2. Headline "Let's meet your first plant." and standfirst "Take one photo.
   We'll name it, check its health and set up its care."
3. A card with one bundled example photo, labelled "Example", and under it
   the filled button "Check a sick plant" (key `home-check-plant`), the text
   link "Just identify a plant" (key `home-just-identify`) and the allowance
   line.
4. The existing `OnboardingChecklistCard`, unchanged. It already shows only
   for a signed-in user.
5. The Reading section as above.

### Loading screen

The header row, then grey placeholder blocks in the shape of the headline and
one due card. No spinner. The Reading section and check row render normally
below.

### Changes from the mockup

- No bell.
- "In treatment" with its step track becomes "Needs a look" without it.
- "For your plants" becomes "From the blog".
- The `BrandLockup` at the top of today's Home is gone from both screens, as
  in the mockup.
- No room names.
- The new-user card keeps the app's two existing buttons instead of one
  combined button.
- "Care list" and "Look up care for any plant" rows are added, so both
  screens stay reachable from Home in every state.

## How it is built

Decided by the builder's call unless marked "owner".

- `HomePage` becomes a `ConsumerStatefulWidget` using the `DayRollover`
  mixin, like `MyPlantsScreen`, and watches `myPlantsViewProvider`.
- The sections are separate widgets under
  `lib/features/home/widgets/`: header, headline, due pager, health card,
  this-week list, reading section, check row, new-user card, loading
  skeleton. `home_page.dart` only picks the screen and lays them out.
- The headline text is a pure function of the view and the display name, in
  its own file, so it is unit tested without a widget.
- Home mixes in `RejectionSnackBars`, so a care log the server refuses is
  reported on Home too. It already de-duplicates across mounted screens.
- Watching the view from Home adds no side effect: `careReminderSyncProvider`
  in `main.dart` already keeps the view, mirror and outbox alive app-wide.
- `FeatureCard` stays. Home stops using it, but a golden test and its own
  test still do.
- The example photo is one JPEG under a new `assets/images/`, 800 px on its
  long side. `pubspec.yaml` has no `assets:` section yet and gains one.
- Motion: there are no shared duration or curve tokens; Home defines its own
  constants in one file, as the other screens do. With reduced motion on,
  changes cut.
- Accessibility: every tap target is at least 44 pt; each due card has one
  semantics label ("Monstera, watering due today") and its button a second;
  the layout holds at 1.5× text scale on a 375 pt wide screen.
- Dark mode needs no separate design: all colour comes from theme tokens. It
  is checked in the stills.

## Testing

- Unit: the headline function for each count, with and without a name.
- Widget, with overridden providers: each row of the "Which screen" table;
  one and three due cards; a plant with no photo and a 40-character
  scientific name; "Watered" calls the outbox and the card leaves; the health
  card's three states (none, one, several) and the pending re-scan text; both
  test keys open the right camera mode.
- Existing tests that mount the real Home are updated, not deleted, where
  they assert behaviour that still exists. Known ones:
  `test/features/home/home_page_test.dart` (asserts `FeatureCard` and "Care
  today"), `test/integration/plant_identification_flow_test.dart` (taps "Get
  Started", expects the old hero copy), `test/routing/app_router_test.dart`,
  `test/routing/navigation_shell_test.dart` and
  `test/services/push_message_router_service_test.dart`. Home now starts blog,
  forum and Firestore reads, so each needs those providers overridden.
- Stills: Today, new-user and loading, light and dark, at the owner's device
  width with data shaped like real data, reviewed before the device check.
- The owner checks it on his phone before merge.

## Left to the builder

- Exact sizes and spacing, within the Canopy scale.
- How the pager peeks and snaps.
- Whether sections become one or several files each.

## Owner decisions

- 2026-12-20 (cook session): Home cards carry Canopy's first shadow level,
  because the light theme's cards sat too close to the page.
- 2026-12-20 (cook session; asked for "a hero of some sort", "prompt to add
  photos" and "log care from This week"): the next-up card, the photo
  prompt on it, and the log button on This week rows. Not yet approved on
  stills.
- 2026-12-19: the new-user card keeps the bundled example photo (the doc was
  approved as written).

## Round 10 (owner, 2026-12-20)

His words: "get rid of the green background, I don't like it anyway"; "Make
the water early button smaller and right aligned. Also the water the button
under This Week should be smaller or less padding"; "Under Worth Reading the
test of the header is the same size as the titles below it"; "There needs to
be some kind of accent color everything is very green"; "fix as needed so
there are no text wrap issues"; image spend approved.

- **Page colour.** Home's light page is warm paper (`homeGround`,
  #F6F4EE), not the mint `ground`. Home only: `canopy_parity_test` holds
  the shared token equal to the web app's, so changing it for every screen
  means changing web too. Dark is unchanged.
- **Accent.** Pollen. The "Next up" chip is filled with it; action and row
  icons use `tertiary`.
- **Buttons.** "Water early" is a compact pill at the right of the hero.
  This week buttons are 36 tall to the eye (48 tap target), 10 padding.
- **Worth reading.** Card titles are 15 semibold body type, under the 18
  heading.
- **Large text.** The Needs a look summary runs full width under the
  thumbnail above 1.25x. The photo prompt is "Add its photo" / "A health
  check. Uses one of today's checks."
- **Dark drawings.** A second set of 17, drawn for a dark screen
  (`assets/images/species/dark/`), replaces the dimmed light ones.

## Round 11 (owner, 2026-12-20)

His words: "When water early button is used it should change to say
Watered. I want to be able to swipe through my plants in the hero." and "It
is puzzling to me why the date is in the top right hand corner..." (it was
top left, alone on the header line), after "Why is there no logo?".

- **Swipeable hero.** On a day with nothing due the hero is `NextUpPager`:
  one card per plant with care coming (`homeUpNext`, soonest first, at most
  eight), full width, swiped sideways, with dots. Only the first card's chip
  says "Next up"; the others say when ("In 3 days").
- **Watered.** Logging early from a hero card turns its button into a done
  "Watered" / "Fed" with a check. The card keeps its place until Undo or
  until Home is rebuilt, though the plant's next care has moved on.
- **Header.** The logo and "Houseplant MD" on the left, the avatar on the
  right; the date sits under them, directly over the headline. This reverses
  the mockup's "no brand lockup on Home".

## Round 12 (critics, 2026-12-20)

- **Cards.** Home cards are near-white (`homeCard`) with a soft wide shadow
  (`homeShadow`) in light theme, so they lift off the paper page. Dark keeps
  Canopy's `surface2` and shadow.
- **Due button.** The due card's button reads "Log watering" / "Log
  feeding". "Watered" / "Fed" appears only after the tap (owner,
  2026-12-20): as the early button's done state and in the Undo bar.
- **Chips.** "Today" uses the same pollen as "Next up", in both themes. Late
  stays berry.
- **Small.** This week rows are inset 14 on both sides; the date is `ink2`;
  the logo tile has a hairline so its edge holds on the dark page.

## Round 14 (critics, 2026-12-20)

- **Early button placement.** With a picture, "Water early" sits at the
  right of the lines under the name (Latin name, cadence), not on a row of
  its own; the name keeps the card's full width. Above 1.25x text, and on
  the no-picture band, it stays under the text, right-aligned.
- **One shadow.** Due cards use the same `HomeRaised` shadow as every other
  card.
- **Small.** Water and Feed pills share a minimum width (88). The blog card
  has a "From the blog" eyebrow, like the thread card's board. Tool-link
  icons use the accent. Reading cards are a full gap apart.
- **Stills.** The stills harness turns `debugDisableShadows` off, so a still
  shows blurred shadows as the phone does (tests draw them as solid blocks).

## Round 15 (dark theme, 2026-12-20)

- **Dark cards.** `homeCard` in dark is a step above `surface2` (#1A3F38),
  and card outlines and dividers use `homeLine` (pale sage at 24%), so
  cards and rows separate on the dark page.
- **Chip.** `homeChip`: pollen fill with dark text in light; a deep ochre
  with pale text in dark, where the bright fill out-shone the photos.
- **Status.** "Needs a look" shows the health label in a chip tinted with
  the status colour instead of a bare dot.

## Round 16 (critics, 2026-12-20)

- **Hero pager peek.** The quiet-day pager is unclipped and each card stops
  12 short of its page, so the next card's edge shows in the page margin as
  the cue to swipe, and no card's shadow is cut into a block.
- **Dark chips.** "2 days late" in dark is a deep berry with pale text, the
  same pattern as the dark "Today" chip.
- **Needs a look.** The summary always runs full width under the photo row.
  The status chip's tint is stronger (24%).
- **Small.** The lone cadence line sits right under the name. "All posts"
  is 14 medium. The photo prompt reads "Add its photo / Costs one of
  today's health checks."

## Paper page on every screen and the web (owner, 2026-12-20)

Round 10 made the warm paper page Home-only. The owner then chose "Every
screen and web", so it is the shared light `ground` now:

- **Token.** Light `--gt-ground` / `CanopyPalette.light.ground` is `#F6F4EE`
  (was `#CDE9D4`); `design/canopy-tokens.json` regenerated. Dark unchanged.
  `homeGround` is gone: Home uses the theme's scaffold colour again.
- **Mobile tab bar.** Light `NavigationBar` is `#FEFDFA`, not mint `surface`.
- **Web shell.** The shell painted mint `surface` over `ground`. Sidebar,
  drawer, header, page column, the auth pages and the protected-route
  loading screen use `.app-page`: `ground` in light, `surface` in dark.
- **Left alone.** `--gt-surface` (158 web uses, mobile `ColorScheme.surface`),
  cards (`surface-2`), and the per-forum themes, which set their own green
  ground (owner decision 2026-10-30).
