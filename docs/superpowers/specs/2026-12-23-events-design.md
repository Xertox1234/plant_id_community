# Events: a standalone section, with optional forum threads — design

Date: 2026-12-23 · Status: approved by the owner 2026-12-23 · Platforms: Django backend, React web, Flutter mobile

## Intent

Give the community a place to find and announce plant events: markets and farmers
markets first, and promo events for plant stores. Events have their own section.
They are not forum posts. A host can choose to open a forum thread for an event,
and that thread shows a live preview of the event with attendance buttons.

## Who decided what

**Owner decisions (2026-12-23)**

- Events have their own section and never appear as forum posts by themselves.
- Anyone with a premium account can create events.
- Luma's web app is the reference for the experience.
- Creating an event offers an optional "Create forum thread". The thread shows a
  preview of the event page with Attending / Not attending.
- Main uses: markets, farmers markets, plant store promos.
- Approach 1 below: a separate events package, joined to the forum by this app.
- On the phone, Events is a fifth tab, between My Plants and Forum.
- The web forum page's "Community event" hero shows a real event, not a CMS-picked
  topic (slice 3).
- Update the privacy policy text. No new `LEGAL_POLICY_VERSION`: there are no users to
  ask again.

**Owner decisions (2026-12-24, after slice 1)**

- Hosts may edit a cancelled event: its details, photo and date notes. Its dates can
  change only once it is back on.
- Members told of a cancellation are told, by email too, when the date is back on.
- Hosts can put a cancelled date or event back on.

**Everything else was proposed and approved with this document.** The ones that change
what gets built are listed under "Approved calls".

## Goals

- Browse upcoming events by day, open one, and say whether you're attending.
- A premium member can publish an event from one short form.
- A weekly market is one event with many dates, each with its own attendance.
- A thread's event card is always current: edits and cancellations show at once.
- `wagtail_events` installs and works without `wagtail_forum`, and the reverse.

## Non-goals (first version)

Paid tickets, waitlists, capacity, host approval of guests, hidden addresses, guest
check-in, maps, a month view, event themes, co-hosts, comments on the event page,
day-before reminders, buying premium in the app, and wiring events into Learning
Studio.

## Anti-goals

- An event showing up in forum lists, search or feeds when its host did not ask
  for a thread.
- A thread card that disagrees with the event page.
- A 9 AM market moving to 8 or 10 AM when the clocks change.
- Someone travelling to a cancelled market because nobody told them.
- Two events systems in the codebase once the project is finished.

## Constraints

- The app is not live and has no users, so no shims for old clients.
- `backend/packages/` code must not import from `apps/`. Host behaviour comes in
  through settings and signals, as `wagtail_forum` does it.
- `docs/` is public. Link to Mobbin; do not commit Luma screenshots.
- Visual design follows Canopy, in light mode, mockups first (see "Look and feel").
- `is_premium` has no purchase flow, and nothing in the code was found that sets it
  automatically or shows it in an admin screen. Slice 1 adds it to the Django admin
  user form, so the owner can enable hosts by hand.
- Each slice ships as a merged PR.

## Approaches considered

| Approach | For | Against |
|---|---|---|
| **1. Separate `wagtail_events`, joined by this app (picked)** | Standalone section, live card with buttons, either package usable alone | This app owns a small connector, and another host needs its own |
| 2. Events inside `wagtail_forum` | Simplest thread link | Events can't be installed without the forum, and a large package grows |
| 3. Separate package plus an ordinary link card | Cheapest | Link cards are saved snapshots: no buttons, and they go out of date |

The owner picked 1 because it is the only one that gives both a standalone section
and a live card.

Research behind this: Discourse, NodeBB and one Flarum extension put events in posts;
another Flarum extension keeps events as their own records with an optional thread,
which is the model used here. The two Wagtail event packages found (`ls.joyous`, last
release 2021; `wagtail-events`, archived) are not usable bases.

## Architecture

```
wagtail_events (package)          apps/events_host (this app)         wagtail_forum (package)
  Event, EventDate,       <----   EventThread (event <-> topic)  ---->  Topic
  Attendance, Category,           premium gate, thread creation,        create_topic service (new)
  EventReport, API, admin         `event` on topic detail,
  signals                         notices, account erasure
```

### Package models (`backend/packages/wagtail_events/`)

- **EventCategory**: name, slug, order. Edited in the Wagtail admin. This app seeds
  Farmers market, Market, Store promo and Other.
- **Event**: uuid, unique slug, host, title, description (plain text with line breaks),
  category, cover image, venue name, address, city, region, country, online URL,
  external link, IANA time zone, all-day flag, repeat rule, status
  (`live`, `cancelled`, `removed`), timestamps. It needs a venue or an online URL.
- **EventDate**: one row per occurrence, with uuid, event, `starts_at` and `ends_at` in
  UTC, `cancelled_at`, a short host note ("Indoors today"), and a flag for a time
  changed by hand.
- **Attendance**: event date, user, `attending` or `not_attending`. Unique per
  (date, user). Counts are computed from these rows, never stored, like forum polls.
- **EventReport**: event, reporter, reason, detail, status, who resolved it. The
  forum's `Report` points only at posts and messages, so it cannot be reused.

Relations to the user model use `related_name`s other than `organized_events` and
`event_attendances`, which `garden_calendar` held until slice 5.

### Dates and repeats

- A single event has one start and one end, and may last up to 60 days (store promos).
- A repeating event picks one or more weekdays, every week or every two weeks, with a
  required end date at most 12 months away. Each occurrence lasts at most 24 hours.
- Occurrences are created as rows when the event is saved. They are computed from
  local wall time in the event's zone and then stored in UTC, so 9 AM stays 9 AM
  across clock changes. The standard library is enough; no recurrence dependency.
- For **one date**, the host can change the time, add a note, cancel it or put it back
  on. Venue and everything else belong to the event and change **all upcoming dates**.
  A date whose time was changed by hand keeps that time when the rest are edited.
- Changing the repeat rule never touches past dates. Attendance is kept for every date whose local
  day still exists. A removed date that has attendees is marked cancelled, not deleted.
- In-person events show times in the **event's** zone. Online events show the viewer's.
  A zone label appears when the two differ.

### API (`/api/v1/events/`)

- Place: country and region come from fixed lists and city is typed, with suggestions
  from cities already in use. A normalised country + region + city key drives the
  filter, so "calgary" and "Calgary" match. No outside place service.
- List: public, cursor-paginated by date. Filters for upcoming or past, category,
  city, attending (mine) and hosting (mine).
- Detail: public. Includes the dates, the count for each date and the viewer's own reply.
- Create, edit, cancel, put back on, cover upload, set or clear attendance, report,
  `.ics` download.
- A `can_create` value for the signed-in viewer, so clients know whether to offer
  Create. No client can read the viewer's premium status generally today.
- Permission to create comes from a dotted-path setting, which this app points at
  `User.has_premium_access()`. Staff and superusers therefore qualify too.
- Only the host or staff can edit, cancel or put back on. A host whose premium ends
  keeps their events and can still do all three, but cannot create more.
- Hosts cancel events; they cannot delete them. A cancelled event keeps its page,
  and its details, photo and date notes can still be edited, but not its dates.
- Putting an event back on restores the dates that were cancelled with it and are not
  over. A date cancelled on its own stays off until it is put back on by itself, which
  needs a live event and a day still in its schedule. It returns at the event's
  current times, unless the host had given it its own.
- Any signed-in member can reply. Replies close when the date ends or is cancelled,
  are kept through a cancellation, and open again when the date is back on.
- Writes are throttled per user. Creation is limited to 10 events a day.
- Responses containing viewer data are `private, no-store`.
- Cover uploads get the project's four-layer validation inside this package, which
  cannot import the forum's. Covers go in their own image collection.

### Who can see attendance

Everyone sees the number attending. Signed-in members also see who is attending.
"Not attending" is visible only to the member who chose it. Members blocked by the
viewer are left out of names, and their events out of lists, through a host hook.

### Forum threads

- `EventThread` lives in this app: one-to-one to an event and one-to-one to a topic. A
  repeating event has one thread for all its dates.
- `TopicListView` currently holds the topic-creation logic. Extract it into a
  host-agnostic `create_topic` service in `wagtail_forum`; the view then calls it with
  no change in behaviour. It covers slug allocation, the draft post and moderation.
- The create form has "Create forum thread", off by default, and a picker of the
  forums the host may post in. The same action is on the event page afterwards for the
  host, if there is no thread yet.
- The thread counts against the forum's existing topic-creation rate limit, which today
  sits on this app's `TopicListView` wrapper and must also be applied here.
- Order: check the forum permission, create the event, then create the thread. If the
  thread fails, the event stays and the response says so, with a way to retry.
- The topic title is the event title. The opening post holds the event description.
  Dates and address are left out because they could go out of date; the card has them.
  Later edits to the event do not rewrite the post.
- The post goes through the usual trust and spam checks. An event can therefore be
  live while its thread waits for a moderator, and the host sees "Thread awaiting
  approval". The event page links to the thread only for viewers who can see it.
- This app's `TopicDetailView` uses a serializer subclass that adds a topic-level
  `event` field: cover, title, next date, venue, repeat text, status, count and the
  viewer's reply. It is not a body block, so members cannot forge one. That response is
  already private and uncached. Topics without an event must not cost an extra query.
- The card's buttons reply for the **next** upcoming date and call the events API.

| What happens | Result |
|---|---|
| Event edited | Card shows the change on the next load |
| One date cancelled | Card moves to the next date |
| Event cancelled or finished | Card says Cancelled or Ended, with no buttons |
| Event or date put back on | Card shows the next date again, with its buttons |
| Event removed by staff | Card says the event was removed; the thread stays |
| Event deleted (staff or account deletion) | Link goes; the thread follows the forum's own rules |
| Thread deleted or erased | Link goes; the event is unaffected |

### Moderation

Events go live immediately. Every event has a Report action. Reports appear in a
Wagtail admin list where staff can dismiss them or remove the event. Reporting does
not hide an event automatically. Staff can also create and edit events there.

### Notices

The package sends signals when a date is cancelled or back on, its time or place
changes, or staff remove the event. This app tells everyone attending an affected
upcoming date by push, and by email for cancellations, removals and dates back on. One
edit sends each person one notice, however many dates it affects. Someone who was never
told of a cancellation is not told that the date is back on, unless there is other news,
such as a new time or place.

Events get their own notification preference, on by default, with push and email
switches in web and mobile settings and an email unsubscribe type. They do not reuse
the forum's: someone who muted the forum must still hear that a market is cancelled.
Cancellations for a date starting within 24 hours ignore quiet hours. The forum's
in-app bell is not extended, because its rows point at topics and posts. Update
`docs/operations/notification-baseline.md`.

### Account deletion and privacy

- `erase_django_data` gains a resumable `events` step that runs before the `django` step.
  The host's upcoming dates are announced as cancelled to attendees, then their events
  and covers are deleted. Their attendance elsewhere is deleted.
- An event with an open report is taken down at once but held for moderators, then
  erased when the report is resolved. This matches how reported forum posts are
  handled, including the exception that under-13 deletions are never held.
- An event's thread is erased by the existing forum step.
- The create form says the address will be public and suggests not using a home address.
- Update `docs/legal/data-inventory.md` and the privacy text in the slice that first
  collects the data.
  `LEGAL_POLICY_VERSION` stays as it is (owner decision).

## Screens

| Screen | Web | Mobile | What it does |
|---|---|---|---|
| Events list | `/events` | yes | Timeline by day, Upcoming / Past, category and city filters, "Happening now" group for multi-day events, empty state |
| My events | filter on the list | same | Attending and Hosting |
| Event | `/events/:slug`, opening as a side panel from the list on wide screens | full screen | Cover, host, date, place, attendance, description, other dates, Add to calendar, Share, Report |
| Create / edit | `/events/new`, `/events/:slug/edit` | full screen | One page: cover, name, category, dates and repeat, place or online link, description, store link, forum thread |
| Edit choice | dialog | sheet | This date, or all upcoming dates |
| Thread card | thread page | thread screen | Preview, Attending / Not attending, View event |
| Not premium | note in place of Create | same | Explains that hosting is a premium feature |

Signed-out visitors can read events. Tapping Attending sends them to sign in and back.

### Look and feel

Canopy colours, type and components, with Luma's structure:
[day timeline](https://mobbin.com/screens/3fc958e7-1497-4100-99fd-071f34cc59e0),
[event panel](https://mobbin.com/screens/de6523b9-84c4-4831-9399-101a02b6ec80),
[create form](https://mobbin.com/screens/df1187a5-4d7d-4db3-ace0-23c3efc89dde).
The owner approves mockups with real-looking data before slices 2 and 4 are built.

## Slices

1. **Package and API.** `wagtail_events`, the host app, premium gate, admin, reports,
   change and cancellation notices with their preference, account erasure, privacy
   documents, and `is_premium` in the Django admin. Large enough to be two PRs: models,
   API and admin first; notices, erasure and privacy second, before any screen ships.
   Mirror every place `wagtail_forum` is wired:
   `requirements.in` and its compile script, `Dockerfile`, `INSTALLED_APPS`,
   `pytest.ini`, mypy `files`, package data, the minimum-Wagtail CI check,
   `security-scan.yml` and rule routing.
2. **Web section.** List, event, create and edit, attendance, reporting, calendar file,
   event notification settings.
3. **Forum threads.** `create_topic` service, `EventThread`, the `event` field, the web
   card, the create-form option, and the forum hero showing a real event.
4. **Mobile.** All screens, the thread card, notification settings, and opening the
   event from a push.
5. **Retire the old code.** Remove `CommunityEvent`, `EventAttendee`, their API, admin,
   signal and tests from `garden_calendar`, and drop the tables. Before this, the owner
   checks whether production has any rows; if it does, stop and decide what to keep.
   (Done: production had none on 2026-12-26.)

## Testing

Beyond normal coverage, prove these: wall time across both clock changes; attendance
kept or cancelled when a repeat rule changes; non-premium and lapsed-premium hosts;
a pending, rejected or failed thread; a thread in a forum the viewer can't see;
no extra query for topics without an event; each package importing without the other;
account deletion for a host with attendees; one notice per person per edit.

## Approved calls

1. Events go live immediately, with reporting instead of approval.
2. Any signed-in member can reply, and signed-out visitors can read events.
3. Members see who is attending. "Not attending" stays private to each person.
4. Weekly or two-weekly repeats, ending within 12 months.
5. Addresses are always public. No capacity limit in the first version.
6. Notices for cancellations, changes and dates back on, but no day-before reminders
   yet.
7. Deleting a host's account cancels and deletes their events, except that reported
   ones are held for moderators first.
8. Hosts can cancel, and put back on, but not delete. One date can change time but not
   venue.
9. Event notices have their own on/off setting, separate from the forum's.
10. The old `CommunityEvent` code is removed at the end.

## Left to the builder

Field lengths, exact endpoint shapes, admin layout, calendar file details, throttle
rates other than the daily limit, and how the side panel handles routing.
