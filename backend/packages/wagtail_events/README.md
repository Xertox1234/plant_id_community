# wagtail-events

A reusable, Wagtail-native events section. It imports nothing from its host or
from `wagtail_forum`, so it runs in a Wagtail site with no forum.

So far it has the data model, the country and region lists, the write services,
cover upload, the calendar file, the API, the Wagtail admin and the settings
below.

Write through `wagtail_events.services`, never through the models. When a write
affects upcoming dates it sends one `wagtail_events.signals.event_changed`,
inside its transaction: a receiver that raises undoes the write. Its
`place_changed`, `venue_changed` and `time_changed` are about that write only. What
changed while a date was cancelled comes with the write that puts it back on, as
`place_changed_while_off` and `time_changed_while_off` on that date's `DateChange`.

## Requirements

- Python >= 3.11
- Django >= 4.2
- Wagtail >= 8.1.1
- For the API extra: `djangorestframework>=3.14`

## Installation

```bash
pip install wagtail-events          # core
pip install wagtail-events[api]     # + Django REST framework
```

Add `"wagtail_events"` to `INSTALLED_APPS`.

## Admin

An "Events" menu with Events, Reports (showing how many are open) and
Categories. Staff create an event for a named host, edit a live or cancelled
one, remove one and dismiss a report. Nothing in the admin deletes an event or a
report; that happens only with its host's account (see "Deleting a member").
Each page asks for a Django model permission, which you give to a group:
`add_event` to create, `change_event` to edit or remove, `view_eventreport` to
read reports, `change_eventreport` to dismiss them, and the add, change and
delete ones for categories. The API asks staff for `change_event` too. Saving an
edit form is refused if the event changed after the form was opened. A host's
`CREATE_DAILY_LIMIT` applies; `CAN_CREATE` does not.

Covers are ordinary images in the Images library, in the `IMAGE_COLLECTION_NAME`
collection. Deleting one there takes it off its event, and the library does not
list events among an image's users, so look before you delete. Replacing or
removing a cover through the API, or removing the event, deletes the image only
if it is in that collection and nothing else uses it, unpublished drafts and
scheduled revisions included; otherwise it is only taken off the event. An event
held for a report is the exception: see below.

## Deleting a member

Before you delete an account, call
`wagtail_events.erasure.erase_user_events(user, hold_until=...)`; deleting the
user alone leaves their events up without a host. It cancels what is still to
come, which sends `event_changed`, then deletes their events and covers, and
their replies elsewhere. With a `hold_until` time, an event with an open report
is taken down and kept for staff until the report is decided or that time comes;
run `release_held_events(now)` daily to erase those, each with its cover unless
something else uses it, whatever collection staff moved it to. `None` holds
nothing.

## API

Include `wagtail_events.api.urls` under your API prefix. The views have no
throttles; add them where you mount them. Bodies are JSON only. "Staff" below is
a user with `is_staff` and the `wagtail_events.change_event` permission.

| Route | Methods | Who |
|-------|---------|-----|
| `events/` | GET; POST | anyone; `CAN_CREATE` |
| `events/options/` | GET | anyone |
| `events/<slug>/` | GET; PATCH | anyone; host or staff |
| `events/<slug>/cancel/` | POST | host or staff |
| `events/<slug>/restore/` | POST | host or staff |
| `events/<slug>/dates/<uuid>/` | PATCH | host or staff |
| `events/<slug>/dates/<uuid>/cancel/` | POST | host or staff |
| `events/<slug>/dates/<uuid>/restore/` | POST | host or staff |
| `events/<slug>/dates/<uuid>/attendance/` | PUT, DELETE | signed-in members |
| `events/<slug>/dates/<uuid>/attendees/` | GET | signed-in members |
| `events/<slug>/report/` | POST | signed-in members |

The event page lists the first 60 dates that have not ended and gives their full
number as `upcoming_dates_count`, and the last 10 that have. With `?date=<uuid>`
it also lists that date of the event when it lies past those limits; any other
value is ignored. `GET events/?event=<slug>` pages through all of
them, cancelled ones included, and with `when=past` through those that have
ended. Like the page, it is open whoever the viewer has hidden; the slug of a
removed event, or of none, gives an empty list.

An event with a date that has not ended can be cancelled; after its last one it
cannot (409 `event_over`). An event may be published with a start in the past if
it repeats: the dates already over are not stored.

A cancelled event takes new details, a new cover and notes on its dates, but no
new dates or times (409 `event_cancelled`). Putting it back on restores the dates
cancelled with it that have not ended; a date cancelled on its own is put back on
by itself, once the event is on, unless its day has left the schedule (409
`not_in_schedule`). `can_restore`, on the event page, on each of its dates and on
those of `GET events/?event=<slug>`, says whether the viewer may do so now.
`cancel_scope` tells whoever may cancel how many dates and members that would
reach.

A retried `POST events/` with the same `Idempotency-Key` (a UUID) answers 200
with the first event.

When the event rules refuse a write, the body is `{error, message, code, field,
status_code}`, with `errors` when there is a field: 409 when the event is no
longer in the state the write needs, 429 for `daily_limit`, else 400. A body of
the wrong shape is DRF's own validation error, in your exception handler's form.
A `repeat` object is always a whole rule: one without `interval` or `weekdays`
is such an error, nested as `errors.repeat.<name>`, on create and edit alike. A
rule with values the event rules refuse names a dotted `field`, for example
`repeat.until`.

A date of an all-day event takes a note but no times (409 `all_day_event`), and
making an event all-day drops the times set on single dates. One time sent alone
for a date may not push it over midnight (400 `end_before_start`).

## Settings

Each is read as `WAGTAILEVENTS_<NAME>`. A callable is given as a dotted path.

| Name | Default | Meaning |
|------|---------|---------|
| `CAN_CREATE` | `None` | `(user) -> bool`; `None` = any signed-in member |
| `HIDDEN_USER_IDS` | `None` | `(viewer) -> set[int]` of users to hide from that viewer; asked for signed-in viewers only. Hides their events from the list and their names among attendees, except on the viewer's own event |
| `HIDDEN_BY_USER_IDS` | `None` | `(viewer) -> set[int]` of users who blocked that viewer; asked for signed-in viewers only. Hides their names among attendees, always, and nothing else; counts do not change |
| `MEMBER_CARD` | `None` | `(user, request) -> dict`; `user` is `None` for a deleted account. `None` = `{"username", "display_name", "avatar_url": None}` |
| `MEMBER_SELECT_RELATED` | `[]` | Relation paths from the user that `MEMBER_CARD` reads (`select_related`), so cards cost no query per member |
| `DISCUSSION` | `None` | `(event, request) -> dict \| None`: where the event is talked about, as this viewer may know it, for `discussion` on the event page. `{"state", "url", "place", "replies"}`; only `state` is needed, and its values are yours. `None` = nowhere |
| `CREATE_DAILY_LIMIT` | `10` | Daily limit on creating events |
| `EVENT_URL_TEMPLATE` | `""` | An event's public URL, with `{slug}`; the calendar file adds `date`, a date's uuid, to its query |
| `IMAGE_COLLECTION_NAME` | `"Event covers"` | Wagtail collection for cover images |
| `IMAGE_ALLOWED_EXTENSIONS` | jpg, jpeg, png, gif, webp | Accepted upload extensions |
| `IMAGE_ALLOWED_MIME_TYPES` | the matching `image/*` types | Accepted upload MIME types |
| `IMAGE_MAX_SIZE_BYTES` | 10 MB | Largest upload |
| `IMAGE_MAX_PIXELS` | 25,000,000 | Most pixels, checked before decoding |
| `IMAGE_MAX_WIDTH` / `IMAGE_MAX_HEIGHT` | 10000 | Largest dimensions |
