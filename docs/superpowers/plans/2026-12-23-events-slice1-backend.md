# Events Slice 1 (Package, API, Admin, Notices, Erasure) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the whole events backend: a reusable `wagtail_events` package, this app's connector, notices, account erasure and the privacy text.

**Architecture:** `backend/packages/wagtail_events/` holds the models, date rules, services, API and admin, and never imports `apps.*` or `wagtail_forum`. `backend/apps/events_host/` supplies the premium gate, member names, blocks, throttles and notices through dotted-path settings and one signal. Every write goes through `wagtail_events.services`, so the API and the admin follow the same rules.

**Tech Stack:** Python 3.13, Django, Wagtail >= 8.1.1, DRF, drf-spectacular, Celery, PostgreSQL, `zoneinfo`.

**Spec:** `docs/superpowers/specs/2026-12-23-events-design.md`

**Delivery:** two PRs. PR 1 is Tasks 1–9, PR 2 is Tasks 10–13. Slices 2–5 get their own plans, each written once the slice before it has merged.

## Global Constraints

- `backend/packages/` code must not import from `apps/`; `wagtail_events` must not import `wagtail_forum` either.
- User `related_name`s must not be `organized_events` or `event_attendances`.
- Single event: at most 60 days. Repeating: weekly or every two weeks, one or more weekdays, required end at most 12 months after the first date, each occurrence at most 24 hours.
- Occurrences come from local wall time in the event's IANA zone and are stored in UTC. No recurrence dependency.
- Attendance counts are computed from rows, never stored.
- Hosts cancel; they never delete. Creation is limited to 10 events a day per member.
- Responses to signed-in viewers are `Cache-Control: private, no-store`.
- "Not attending" is visible only to the member who chose it.
- One edit sends each person one notice, however many dates it affects.
- `LEGAL_POLICY_VERSION` does not change.
- Never `user.delete()` directly in app code. No f-strings for table or column names in raw SQL. Every endpoint has `@extend_schema`.
- `docs/` is public: no personal details, no Luma screenshots.
- Commits end with the attribution trailer the session supplies.

**Running things.** All commands run from this worktree's `backend/`, using the main checkout's venv:

```bash
export PYTHONPATH="$PWD/packages/wagtail_events:$PWD/packages/wagtail_forum"
export PATH="$PWD/../../../../backend/venv/bin:$PATH"
```

## Review Focus

1. **Double tap or a retry on a bad connection when creating:** one event, not two. (Task 6)
2. **Ten failed attempts at a valid form:** a rejected form must not use up the daily limit of 10. (Task 4)
3. **A host switches Saturday to Sunday, then back:** the Saturdays come back with their attendees, not stuck as cancelled. (Task 4)
4. **A cover photo straight from a phone:** the public file must not carry GPS data. (Task 7)
5. **A start time inside the spring clock gap (2:30–3:00 AM):** the date is stored with its end after its start. (Task 3)

## Decisions this plan makes (the spec left them open)

- **The list returns dates, not events**, because the screen is a timeline by day. A weekly market appears once per date.
- Cancelled dates are left out of the public Upcoming list, but stay in Attending, Hosting and on the event page.
- Countries offered: Canada, United States, Mexico, with their provinces, territories and states.
- Slugs always end in six random characters, so an event called "New" can't collide with `/events/new`.
- A repeating event's first date must fall on one of its chosen weekdays.
- "Change one date" changes its times on the same day. Moving to another day means cancelling it.
- Cancelling is final. Only dates removed by a repeat-rule edit can come back, and people attending are told.
- Push means the phone app and the browser. A time or place change sends push only, as the spec says, so a member with push off hears about cancellations by email but not about changes.
- The API sends each date's local time as well as UTC, and production switches to the project's pinned time zone data. The second one affects every time the server handles, not only events. Both are there because Alberta stopped changing its clocks, and older servers, browsers and phones don't know it.
- A time or place change also ignores quiet hours when the date starts before those hours end; otherwise the notice would arrive too late.

## File Structure

```
backend/packages/wagtail_events/
  pyproject.toml, README.md
  wagtail_events/
    apps.py            app config
    conf.py            DEFAULTS, get_setting(name), resolve_callable(name)
    places.py          COUNTRIES, REGIONS, city_key()
    recurrence.py      pure date maths, no Django models
    models.py          EventCategory, Event, EventDate, Attendance, EventReport
    signals.py         event_changed and its payload dataclasses
    services.py        every write
    erasure.py         erase_user_events(), release_held_events()   (PR 2)
    images.py          cover validation, clean re-encode, collection
    calendar_file.py   .ics text
    wagtail_hooks.py, admin_views.py, admin_forms.py, templates/
    api/  permissions.py serializers.py queries.py pagination.py views.py urls.py
    migrations/, tests/
backend/apps/events_host/
  apps.py, hooks.py, api.py, api_urls.py, constants.py, migrations/0001_seed_categories.py
  notices.py, tasks.py                                              (PR 2)
  tests/
```

---

## PR 1: package, API and admin

### Task 1: Package skeleton and wiring

**Files:**

- Create: `packages/wagtail_events/{pyproject.toml,README.md}`, `wagtail_events/{__init__,apps,conf}.py`, `wagtail_events/tests/{__init__,test_reusability,test_conf}.py`
- Modify: `requirements.in`, `requirements.txt`, `requirements-dev.txt`, `Dockerfile`, `plant_community_backend/settings.py:282`, `pytest.ini`, `pyproject.toml` (mypy `files` and the tests override), `bin/test-mypy-gate.sh`, `bin/check_wagtail_forum_floor.py`, `../.github/workflows/backend-ci.yml:43,131-161,212`, `../.github/workflows/security-scan.yml:399`, `../scripts/{mypy_staged.py,test-staged.sh,test_staged_hooks_venv.py}`, `../scripts/todos/slot_env.py`, `../docs/rules/routing.json`, `../.claude/hooks/test-inject-patterns.sh`

**Interfaces:**

- Produces: `conf.get_setting(name: str) -> Any` reading `WAGTAILEVENTS_<NAME>` then `DEFAULTS` (deep-copied; an unknown name raises `KeyError`), and `conf.resolve_callable(name: str) -> Callable | None` for a dotted-path setting.
- `DEFAULTS`: `CAN_CREATE=None` (`(user) -> bool`; None means any signed-in member), `HIDDEN_USER_IDS=None` (`(viewer) -> set[int]`), `MEMBER_CARD=None` (`(user, request) -> dict`; None means `{"username", "display_name", "avatar_url": None}`), `CREATE_DAILY_LIMIT=10`, `EVENT_URL_TEMPLATE=""` (contains `{slug}`), `IMAGE_COLLECTION_NAME="Event covers"`, and the same `IMAGE_*` limits as `wagtail_forum.conf`.

- [ ] **Step 1: Write the failing tests.**
  - `test_package_never_imports_host_or_forum`: scan the package's non-test, non-migration `.py` files with `wagtail_forum`'s `HOST_IMPORT` pattern extended to `wagtail_forum`; offenders `== []`.
  - `test_get_setting_reads_django_setting_then_default`, `test_get_setting_unknown_name_raises_keyerror`, `test_default_is_copied_not_shared`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events -v`. Expected: FAIL, no module `wagtail_events`.
- [ ] **Step 3: Create the package.** Copy `packages/wagtail_forum/pyproject.toml`'s shape: name `wagtail-events`, `Django>=4.2`, `Wagtail>=8.1.1`, extra `api = ["djangorestframework>=3.14"]`, package data for `templates/**/*`. Add `"wagtail_events"` to `INSTALLED_APPS` right after `"wagtail_forum"`.
- [ ] **Step 4: Wire it everywhere `wagtail_forum` is named.** Add `-e ./packages/wagtail_events` to `requirements.in`, then run `bash bin/compile-requirements.sh`. The four `scripts/` files put both package paths on `PYTHONPATH`. `bin/check_wagtail_forum_floor.py` checks both packages and exits non-zero if their declared Wagtail floors differ. `routing.json` gets a rule for `backend/apps/events_host/*` and `backend/packages/wagtail_events/*` with domains `wagtail`, `api`, `security`.
- [ ] **Step 5: Use the pinned time zone data in production.** Add `PYTHONTZPATH=""` to the `ENV` block in `Dockerfile`. Python otherwise prefers the base image's copy over the pinned `tzdata` package, and an old copy puts every Alberta event an hour out from November to March. Set the same variable in the `env` of both `backend-ci.yml` jobs, so the tests read the same data. Add `tzdata` to `requirements.in` as a direct dependency, because with an empty path a dropped package would mean no time zones at all.
- [ ] **Step 6: Verify.**
  - `pytest packages/wagtail_events -v` passes.
  - `PYTHONTZPATH="" python -c "import zoneinfo; print(zoneinfo.TZPATH, zoneinfo.ZoneInfo('America/Edmonton'))"` prints `() America/Edmonton`.
  - `python manage.py check` reports no issues.
  - `git diff requirements.txt` shows only the new `-e` line and `# via` comments (`tzdata` keeps its version).
  - `python -m mypy` exits 0 and `bash bin/test-mypy-gate.sh` exits 0.
  - `python ../scripts/test_staged_hooks_venv.py` and `bash ../.claude/hooks/test-inject-patterns.sh` pass.
- [ ] **Step 7: Commit** `feat(events): wagtail_events package skeleton and wiring`.

### Task 2: Models and places

**Files:**

- Create: `wagtail_events/{places,models}.py`, `migrations/0001_initial.py`, `tests/{factories,test_models,test_places}.py`

**Interfaces:**

- Produces, in `places.py`: `COUNTRIES: dict[str, str]` (`CA`, `US`, `MX`), `REGIONS: dict[str, dict[str, str]]` keyed by ISO 3166-2 suffix (`AB`), and `city_key(country: str, region: str, city: str) -> str`. The key is `"CA|AB|calgary"`: accents stripped by NFKD, casefolded, whitespace collapsed.
- Produces, in `models.py`:

| Model | Fields beyond the obvious |
|---|---|
| `EventCategory` | `name` (60, unique), `slug` (unique), `order` |
| `Event` | `uuid`; `slug` (unique, 120); `host` FK null `SET_NULL`, related_name `hosted_events`; `title` (120); `description` (10,000); `category` FK `PROTECT`; `cover` FK to the image model, null, `SET_NULL`, related_name `+`; `venue_name` (120), `address` (200), `city` (80), `region`, `country`, `city_key` (indexed, set in `save()`); `online_url`, `external_url` (http/https only); `timezone` (64); `all_day`; `repeat_interval` (0 none, 1, 2), `repeat_weekdays` (JSON list, Monday 0), `repeat_until` (date, null); `first_start`, `first_end` (naive local values stored as ISO strings); `status`; `client_key` (UUID, null); `erase_after` (null); `created_at`, `updated_at` |
| `EventDate` | `uuid`, `event` FK related_name `dates`, `local_date`, `starts_at`, `ends_at`, `cancelled_at`, `cancelled_by_rule` (bool), `note` (140), `time_overridden` (bool) |
| `Attendance` | `event_date` FK related_name `attendances`, `user` FK `CASCADE` related_name `event_replies`, `status` (`attending`, `not_attending`), `updated_at` |
| `EventReport` | `event` FK `CASCADE` related_name `reports`; `reporter` FK null `SET_NULL` related_name `filed_event_reports`; `reason` (`spam`, `wrong_info`, `unsafe`, `other`); `detail` (1,000); `status` (`open`, `dismissed`, `removed`); `resolved_by` null `SET_NULL` related_name `+`; `resolved_at`; `created_at` |

- Constraints: Event needs `venue_name` or `online_url`; unique `(host, client_key)` when the key is set; EventDate unique `(event, local_date)` and `ends_at > starts_at`; Attendance unique `(event_date, user)`; one `open` report per `(event, reporter)`.
- Indexes: EventDate `(starts_at, id)` and `(ends_at)`; Event `(status, city_key)`.
- `factories.py`: `make_event(host=None, *, start="2027-05-01T09:00", hours=4, tz="America/Edmonton", **fields) -> Event` with its dates, and `make_attendance(event_date, user, status="attending")`.

- [ ] **Step 1: Write the failing tests.**

```python
def test_city_key_ignores_case_accents_and_spacing():
    assert city_key("CA", "AB", "  CALGARY ") == "CA|AB|calgary"
    assert city_key("CA", "QC", "Montréal") == city_key("CA", "QC", "montreal")
```

  Also: `test_event_needs_venue_or_online_url` (`IntegrityError`), `test_one_date_per_local_day`, `test_one_reply_per_member_per_date`, `test_one_open_report_per_member`, `test_deleting_host_keeps_event_with_null_host`, `test_slug_never_equals_plain_title` (title `"New"` gives a slug matching `^new-[a-z0-9]{6}$`; an emoji-only title gives `^event-[a-z0-9]{6}$`), `test_related_names_do_not_clash_with_garden_calendar`.

- [ ] **Step 2: Run** `pytest packages/wagtail_events -v`. Expected: FAIL on imports.
- [ ] **Step 3: Implement** the models and places, then run `python manage.py makemigrations wagtail_events`.
- [ ] **Step 4: Run** the tests, and `python manage.py makemigrations --check --dry-run`. Expected: PASS and "No changes detected".
- [ ] **Step 5: Commit** `feat(events): event, date, attendance and report models`.

### Task 3: Date rules

**Files:**

- Create: `wagtail_events/recurrence.py`, `tests/test_recurrence.py`

**Interfaces:**

- Produces (standard library only):

```python
@dataclass(frozen=True)
class RepeatRule:
    interval: int               # 1 or 2 weeks
    weekdays: tuple[int, ...]   # Monday = 0
    until: date                 # inclusive

@dataclass(frozen=True)
class Occurrence:
    local_date: date
    starts_at: datetime         # aware UTC
    ends_at: datetime

class ScheduleError(ValueError):
    code: str                   # field-friendly machine code

def occurrence(start: datetime, end: datetime, zone: str) -> Occurrence
def expand(start: datetime, end: datetime, zone: str, rule: RepeatRule | None) -> list[Occurrence]
```

  `start` and `end` are naive local wall times. Two-week repeats count from the Monday of the first date's week. `ScheduleError` codes: `end_before_start`, `too_long`, `repeat_too_long`, `repeat_end_missing`, `first_date_not_in_rule`, `unknown_timezone`.

- [ ] **Step 1: Write the failing tests.**

```python
def test_nine_am_stays_nine_am_across_both_clock_changes():
    rule = RepeatRule(1, (5,), date(2027, 11, 20))
    rows = expand(datetime(2027, 3, 6, 9), datetime(2027, 3, 6, 13), "America/Toronto", rule)
    zone = ZoneInfo("America/Toronto")
    assert {r.starts_at.astimezone(zone).time() for r in rows} == {time(9)}
    assert {r.starts_at.hour for r in rows} == {13, 14}

def test_start_inside_the_spring_gap_still_ends_after_it_starts():
    row = occurrence(datetime(2027, 3, 14, 2, 30), datetime(2027, 3, 14, 3, 0), "America/Toronto")
    assert row.ends_at - row.starts_at == timedelta(minutes=30)

def test_alberta_no_longer_changes_its_clocks():
    row = occurrence(datetime(2027, 11, 20, 9), datetime(2027, 11, 20, 13), "America/Edmonton")
    assert row.starts_at.hour == 15   # 16 means the time zone data is out of date
```

  Use a zone that still changes its clocks (Toronto) for the clock-change tests. Alberta and most of BC stay on summer time all year in the current data (IANA 2026f), so a test there would pass without proving anything.

  Also: `test_two_weekly_with_two_weekdays_counts_from_first_week` (Wed + Sat from Wed 2027-05-05 gives May 5, 8, 19, 22), `test_until_is_inclusive`, `test_occurrence_may_end_after_midnight`, `test_limits` (parametrized: 60 days passes and 61 fails; a 24-hour repeat passes and 25 fails; `until` one year on passes and a day more fails), `test_each_error_code`.

- [ ] **Step 2: Run** `pytest packages/wagtail_events/wagtail_events/tests/test_recurrence.py -v`. Expected: FAIL on import.
- [ ] **Step 3: Implement.** Convert with `ZoneInfo` and `fold=0`. If a conversion leaves `ends_at <= starts_at`, set `ends_at = starts_at + (end - start)`.
- [ ] **Step 4: Run** the file. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): wall-time date rules`.

### Task 4: Services and the change signal

**Files:**

- Create: `wagtail_events/{signals,services}.py`, `tests/{test_services,test_schedule_edits,test_change_signal}.py`

**Interfaces:**

- Consumes: Tasks 2 and 3.
- Produces, in `signals.py`:

```python
class ChangeKind(StrEnum):
    CANCELLED = "cancelled"; CHANGED = "changed"; RESTORED = "restored"; REMOVED = "removed"

@dataclass(frozen=True)
class DateChange:
    date_id: int
    kind: ChangeKind
    old_starts_at: datetime
    starts_at: datetime
    attending_user_ids: tuple[int, ...]   # read before any row is deleted

@dataclass(frozen=True)
class EventChange:
    change_id: UUID                       # new for each edit
    event_id: int; slug: str; title: str; timezone: str
    host_id: int | None; actor_id: int | None
    venue_name: str; city: str
    place_changed: bool; time_changed: bool
    dates: tuple[DateChange, ...]

event_changed = Signal()                  # send(sender=Event, change=EventChange)
```

- Produces, in `services.py` (each runs in one transaction and locks the event row; the signal is sent inside that transaction, at most once per call, and never with empty `dates`):

```python
class EventError(Exception): code: str; field: str | None
class DailyLimitReached(EventError)      # code "daily_limit"

def create_event(host, data: EventData, *, client_key: UUID | None = None) -> tuple[Event, bool]  # bool = created
def update_event(event, data: EventData, *, actor) -> Event
def cancel_event(event, *, actor) -> Event
def remove_event(event, *, actor) -> Event          # staff; also resolves open reports as "removed"
def update_date(event_date, *, start_time, end_time, note, actor) -> EventDate
def cancel_date(event_date, *, actor) -> EventDate
def set_attendance(event_date, user, status: str) -> Attendance
def clear_attendance(event_date, user) -> None
def file_report(event, reporter, *, reason: str, detail: str) -> EventReport
def dismiss_report(report, *, actor) -> None
```

  `EventData` is a dataclass of the editable Event fields plus `start`, `end` (naive local) and `rule: RepeatRule | None`.

**Edit rules**

| Case | Result |
|---|---|
| Single event, before and after the edit | The one row is updated in place, even to another day, and keeps its attendance |
| Single event already started | Only the end may change; a new start is `EventError("already_started")` |
| All dates over, dates edited | `EventError("event_over")`; text fields still save |
| Repeating: local day still in the rule | Row kept. New times apply unless `time_overridden` |
| Repeating: day no longer in the rule, someone attending | `cancelled_at` set, `cancelled_by_rule=True` |
| Repeating: day no longer in the rule, nobody attending | Row deleted |
| Day returns to the rule and `cancelled_by_rule` | Revived with its attendance; kind `RESTORED` |
| Day returns but the host cancelled it | Stays cancelled |
| `starts_at <= now` | Never touched by a rule change |
| Event cancelled or removed | Every write except `remove_event` raises `EventError("not_live")` |

- [ ] **Step 1: Write the failing tests.**

```python
def test_switching_weekday_and_back_restores_dates_and_attendees(weekly_saturday, attendee):
    first = weekly_saturday.dates.order_by("starts_at").first()
    set_attendance(first, attendee, "attending")
    update_event(weekly_saturday, on_sundays(weekly_saturday), actor=weekly_saturday.host)
    first.refresh_from_db(); assert first.cancelled_at and first.cancelled_by_rule
    update_event(weekly_saturday, on_saturdays(weekly_saturday), actor=weekly_saturday.host)
    first.refresh_from_db(); assert first.cancelled_at is None
    assert first.attendances.filter(user=attendee, status="attending").exists()
```

- One test for every other row of the table above, named after the case.
- Limits: `test_eleventh_event_in_24_hours_is_refused`, `test_rejected_form_does_not_use_the_daily_limit`, `test_parallel_creates_cannot_pass_the_limit` (asserts the host row is locked with `select_for_update`), `test_same_client_key_returns_the_same_event`, `test_same_client_key_from_another_host_makes_a_new_event`.
- Attendance: `test_reply_can_change_and_clear`, `test_reply_refused_after_date_ends`, `test_reply_refused_on_cancelled_date`.
- Signal: `test_one_signal_per_edit_with_many_dates`, `test_title_only_edit_sends_no_signal`, `test_venue_edit_marks_every_upcoming_live_date_changed`, `test_note_only_edit_sends_no_signal`, `test_failed_edit_sends_no_signal`, `test_attending_ids_exclude_not_attending`, `test_deleted_date_without_attendees_is_not_in_the_signal`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events -v`. Expected: the new files FAIL on import.
- [ ] **Step 3: Implement.** The daily limit counts `Event` rows created by the host in the last 24 hours after locking the host's user row, so only saved events count.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): event services with one change signal per edit`.

### Task 5: Read API

**Files:**

- Create: `wagtail_events/api/{__init__,queries,pagination,serializers,views,urls}.py`, `tests/urls.py`, `tests/api/{test_list,test_detail,test_options}.py`

**Interfaces:**

- Produces these routes. Package tests mount them with `@override_settings(ROOT_URLCONF="wagtail_events.tests.urls")`; `app_name = "wagtail_events_api"`.
  - `GET events/` returns cursor pages of 20 **date cards**: `{uuid, starts_at, ends_at, local_start, local_end, local_date, cancelled, note, attending_count, my_reply, event: {slug, title, cover_url, category: {slug, name}, venue_name, city, region, country, is_online, timezone, all_day, status, repeat_text, host}}`. Query params: `when=upcoming|past` (default upcoming; upcoming means `ends_at > now`), `category=<slug>`, `city=<city_key>`, `mine=attending|hosting` (401 when signed out).
    `local_start` and `local_end` are the times in the event's zone (`"2027-05-01T09:00"`). Clients show these for in-person events rather than converting UTC themselves, because older browsers and phones have out-of-date Alberta rules.
  - `GET events/options/` returns `{can_create, categories, countries: [{code, name, regions: [{code, name}]}], cities: [{key, label}]}`. Cities come from live upcoming events: the 50 with the most dates, labelled with the most common spelling.
  - `GET events/{slug}/` returns the event, `address`, `description`, `online_url`, `external_url`, `repeat`, `can_edit`, `has_reported`, `next_date`, `upcoming_dates` (first 60) and `past_dates` (last 10). Each date has a count and `my_reply`.
  - `GET events/{slug}/dates/{uuid}/attendees/` is signed-in only: cursor pages of 50 member cards.
- `queries.date_cards(viewer) -> QuerySet[EventDate]` annotates `attending_count` and `my_reply` with subqueries.

- [ ] **Step 1: Write the failing tests.**
  - List: `test_upcoming_is_by_start_and_past_is_newest_first`, `test_multi_day_event_in_progress_is_upcoming`, `test_weekly_event_appears_once_per_date`, `test_cancelled_dates_hidden_from_upcoming_but_shown_in_attending`, `test_removed_event_hidden_everywhere`, `test_city_filter_matches_any_spelling`, `test_mine_requires_sign_in`, `test_hidden_users_events_left_out` (through `HIDDEN_USER_IDS`), `test_cursor_pages_do_not_repeat_dates_with_equal_starts`, `test_bad_filter_values_are_400`, `test_local_times_use_the_event_zone`, `test_list_query_count` (20 dates, signed in: `assertNumQueries` pinned, and the same number for 5 dates).
  - Detail: `test_cancelled_event_keeps_its_page`, `test_removed_event_is_404_for_host_and_public`, `test_not_attending_never_shown_to_others` (search the JSON seen by the host, a member and a signed-out visitor), `test_attendees_need_sign_in_and_omit_hidden_users`, `test_deleted_host_shows_deleted_card`.
  - Caching: `test_signed_in_responses_are_private_no_store`, `test_signed_out_responses_vary_on_cookie_and_authorization`.
  - Options: `test_can_create_follows_the_setting`, `test_can_create_false_when_signed_out`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events/wagtail_events/tests/api -v`. Expected: FAIL.
- [ ] **Step 3: Implement.** Covers are served as renditions only (`fill-800x450`), prefetched for the list. `repeat_text` is built on the server, for example "Every Saturday until Oct 30, 2027".
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): public list, event page and options API`.

### Task 6: Write API

**Files:**

- Create: `wagtail_events/api/permissions.py`, `tests/api/{test_create,test_edit,test_attendance,test_reports}.py`
- Modify: `wagtail_events/api/{serializers,views,urls}.py`

**Interfaces:**

- Consumes: Task 4 services.
- Produces:
  - `POST events/` returns 201 with the detail shape. An `Idempotency-Key` header holding a UUID becomes `client_key`; a repeat returns 200 with the same event. Input: `title, description, category, venue_name, address, city, region, country, online_url, external_url, timezone, all_day, start_date, start_time, end_date, end_time, repeat: {interval, weekdays, until} | null`. With `all_day`, times are ignored and the event runs from 00:00 on the start date to 00:00 after the end date.
  - `PATCH events/{slug}/`, `POST events/{slug}/cancel/`, `PATCH events/{slug}/dates/{uuid}/` (`start_time, end_time, note`), `POST events/{slug}/dates/{uuid}/cancel/`.
  - `PUT` (`{status}`) and `DELETE events/{slug}/dates/{uuid}/attendance/` return `{attending_count, my_reply}`.
  - `POST events/{slug}/report/` (`{reason, detail}`) returns 201; a second open report by the same member returns 200 and changes nothing.
  - `permissions.CanCreateEvent` and `permissions.IsHostOrStaff`.
- `EventError` maps to 400 with `{code, field}`; `not_live`, `already_started` and `event_over` map to 409; `daily_limit` maps to 429.

- [ ] **Step 1: Write the failing tests.**
  - Create: `test_member_without_permission_403`, `test_signed_out_401`, `test_retry_with_same_key_creates_one_event`, `test_non_uuid_key_400`, `test_region_must_belong_to_country_400`, `test_venue_needs_city_region_country`, `test_javascript_url_400`, `test_schedule_error_names_its_field`, `test_all_day_event_covers_the_last_day`.
  - Edit: `test_lapsed_premium_host_can_edit_and_cancel_but_not_create`, `test_other_member_403`, `test_staff_can_edit`, `test_partial_edit_keeps_unsent_fields_and_the_repeat`, `test_edit_cancelled_event_409`, `test_date_from_another_event_404`.
  - Attendance: `test_reply_then_change_then_clear`, `test_reply_signed_out_401`, `test_reply_to_cancelled_date_409`, `test_reply_twice_is_one_row`.
  - Reports: `test_report_once`, `test_report_does_not_hide_the_event`, `test_report_bad_reason_400`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events/wagtail_events/tests/api -v`. Expected: the new files FAIL.
- [ ] **Step 3: Implement.** Any `get_permissions()` calls `super()`. Views only validate and call services.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): create, edit, attend and report API`.

### Task 7: Cover photo and calendar file

**Files:**

- Create: `wagtail_events/{images,calendar_file}.py`, `tests/{test_images,test_calendar_file}.py`, `tests/api/test_cover.py`
- Modify: `wagtail_events/api/{views,urls}.py`

**Interfaces:**

- Produces:
  - `images.clean_cover(upload) -> SimpleUploadedFile`: extension, MIME, size and Pillow checks as in `wagtail_forum/api/upload_validation.py`. **Every** cover is then rebuilt from its pixels as an upright sRGB JPEG with no metadata.
  - `images.get_cover_collection() -> Collection`, copying the locking in `wagtail_forum/collections.py`.
  - `images.replace_cover(event, upload | None, user) -> None`, which deletes the replaced image after commit.
  - `calendar_file.build(event, dates, *, event_url: str, now) -> bytes`.
  - `PUT` (multipart `image`) and `DELETE events/{slug}/cover/`; `GET events/{slug}/calendar.ics?date=<uuid>`, where no `date` means every upcoming date.

- [ ] **Step 1: Write the failing tests.**

```python
def test_cover_from_a_phone_loses_its_gps_data(jpeg_with_gps):
    cleaned = clean_cover(jpeg_with_gps)
    with Image.open(cleaned) as img:
        assert not img.getexif() and "exif" not in img.info

def test_text_cannot_add_calendar_lines(event):
    event.title = "Sale\r\nATTENDEE:mailto:x@example.com; big, one"
    body = build(event, event.dates.all(), event_url="", now=NOW).decode()
    assert "\r\nATTENDEE" not in body
    assert "SUMMARY:Sale\\nATTENDEE:mailto:x@example.com\\; big\\, one" in body.replace("\r\n ", "")
```

- Cover: `test_wrong_type_renamed_to_jpg_400`, `test_too_large_400`, `test_sideways_photo_is_upright`, `test_replacing_deletes_the_old_file`, `test_only_host_or_staff`, `test_cover_goes_in_its_own_collection`.
- Calendar: `test_lines_end_crlf_and_fold_at_75_bytes` (with an accented title), `test_times_are_utc`, `test_all_day_uses_date_values`, `test_cancelled_date_has_status_cancelled`, `test_uid_is_stable_per_date`, `test_removed_event_404`.
- [ ] **Step 2: Run** the three files. Expected: FAIL.
- [ ] **Step 3: Implement.** The `.ics` view sends `text/calendar; charset=utf-8` and a filename made from the slug.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): cover photo and calendar download`.

### Task 8: This app's connector

**Files:**

- Create: `apps/events_host/{__init__,apps,constants,hooks,api,api_urls}.py`, `migrations/{__init__,0001_seed_categories}.py`, `tests/{__init__,test_hooks,test_api_mounted,test_throttles,test_seed}.py`
- Modify: `plant_community_backend/settings.py`, `plant_community_backend/urls.py:166`, `pyproject.toml` (mypy `files` gains `apps/events_host`), `apps/users/admin.py:71-112`
- Test: `apps/users/tests/test_admin_premium_field.py`

**Interfaces:**

- Consumes: the package's views and settings names.
- Produces, in `hooks.py`: `can_create(user) -> bool` (`user.has_premium_access()`), `hidden_user_ids(viewer) -> set[int]` (users the viewer blocked, from `wagtail_forum.models.UserBlock`), `member_card(user, request) -> dict` (from `serialize_forum_author`).
- Settings: `WAGTAILEVENTS_CAN_CREATE`, `WAGTAILEVENTS_HIDDEN_USER_IDS`, `WAGTAILEVENTS_MEMBER_CARD` point at those; `WAGTAILEVENTS_EVENT_URL_TEMPLATE = f"{SITE_URL}/events/{{slug}}"`.
- `constants.DEFAULT_EVENT_RATELIMITS`: `create 30/h`, `edit 60/h`, `cover 20/h`, `attendance 60/m`, `report 10/h`, keyed by user; `calendar 60/m`, keyed by client IP. Overridable through `settings.EVENT_RATELIMITS`.
- Mounted at `/api/v1/events/`. Seeds Farmers market, Market, Store promo and Other, in that order.

- [ ] **Step 1: Write the failing tests.** `test_premium_member_and_staff_can_create`, `test_free_member_cannot_create`, `test_members_i_blocked_are_hidden`, `test_every_package_route_is_mounted` (compare URL names in the package and host urlconfs), `test_every_write_method_is_throttled` (walk the host views; each POST, PATCH, PUT and DELETE has a rate), `test_throttled_request_is_429_with_retry_after`, `test_four_categories_seeded_in_order`, `test_seed_keeps_an_existing_category`, `test_user_admin_form_can_set_is_premium`.
- [ ] **Step 2: Run** `pytest apps/events_host apps/users/tests/test_admin_premium_field.py -v`. Expected: FAIL.
- [ ] **Step 3: Implement.** Reuse the `_throttled` pattern from `apps/forum_host/api.py:41-62`, so the schema documents each 429 (`plant_community_backend/api_schema.py:94` reads the marker on any view, and `test_openapi_rate_limit_429.py` fails if one is missing). Add `is_premium` to the user admin's fieldset beside the notification switches.
- [ ] **Step 4: Verify.** The tests pass, and `python manage.py spectacular --file /dev/null --validate --fail-on-warn` exits 0.
- [ ] **Step 5: Commit** `feat(events): premium gate, throttles, categories and admin switch`.

### Task 9: Wagtail admin, then PR 1

**Files:**

- Create: `wagtail_events/{wagtail_hooks,admin_views,admin_forms}.py`, `templates/wagtail_events/admin/{report_list,confirm_remove}.html`, `tests/test_admin.py`

**Interfaces:**

- Consumes: Task 4 services.
- Produces: an "Events" menu with Events, Reports (showing the open count) and Categories. `EventAdminForm.save()` calls `create_event` or `update_event`, never `Model.save()`. Remove and Dismiss are POST actions.

- [ ] **Step 1: Write the failing tests.** `test_staff_edit_moves_dates_and_sends_the_signal`, `test_staff_create_for_a_chosen_host`, `test_remove_resolves_open_reports_and_hides_the_event`, `test_dismiss_keeps_the_event`, `test_remove_by_get_changes_nothing`, `test_admin_user_without_event_permission_is_refused`, `test_there_is_no_delete_button`, `test_reports_newest_first_with_open_before_closed`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events/wagtail_events/tests/test_admin.py -v`. Expected: FAIL.
- [ ] **Step 3: Implement** with Wagtail's `ModelViewSet` for categories and events, and a plain list view for reports. Check the current `ModelViewSet` API through Context7 first.
- [ ] **Step 4: Run** the file. Expected: PASS.
- [ ] **Step 5: Look at it.** Start the dev server on a free port, open `/cms/`, create a weekly event, edit it, report it and remove it. Expected: every page renders and no server error is logged.
- [ ] **Step 6: Commit** `feat(events): event and report admin`.
- [ ] **Step 7: Run the full checks.** `pytest --create-db -q` (the whole suite, not one app), `python -m mypy`, `python manage.py makemigrations --check --dry-run`. Expected: all pass.
- [ ] **Step 8: Review and PR.** Run `code-review-orchestrator` on the diff and fix blocking findings. Push, then open a draft PR `feat(events): slice 1a — events package, API and admin` that links the spec. Run `/code-review medium` on the PR.

---

## PR 2: notices, erasure and privacy

Start from `main` once PR 1 has merged.

### Task 10: Notice preference and unsubscribe

**Files:**

- Modify: `apps/users/models.py:213` plus a migration, `apps/users/serializers.py:167`, `apps/users/admin.py:96`, `apps/users/email_unsubscribe.py`, `apps/core/services/email_service.py:191-249,601`
- Test: `apps/users/tests/test_event_notice_preferences.py`

**Interfaces:**

- Produces: `User.event_push_notifications` and `User.event_email_notifications` (both default True, both in the profile API); `EmailType.EVENT_NOTICE = "event_notice"`; `LISTS["event_notice"]` labelled "Email when an event you're attending is cancelled".

- [ ] **Step 1: Write the failing tests.** `test_both_on_by_default`, `test_profile_api_reads_and_updates_both`, `test_event_email_ignores_the_forum_switch`, `test_event_email_off_when_master_email_switch_is_off`, `test_event_email_needs_a_verified_address`, `test_unsubscribe_link_turns_off_event_email_only`, `test_stop_all_covers_event_email`.
- [ ] **Step 2: Run** the file. Expected: FAIL.
- [ ] **Step 3: Implement.** `FORUM_EMAIL_TYPES` enforces the verified-address rule. Rename it `VERIFIED_ADDRESS_EMAIL_TYPES`, update every use, and add `EVENT_NOTICE`. Add events to the `ALL_OPTIONAL` label.
- [ ] **Step 4: Run** `pytest apps/users apps/core -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): event notice preference and unsubscribe`.

### Task 11: Sending notices

**Files:**

- Create: `apps/events_host/{notices,tasks}.py`, `backend/templates/emails/event_notice.{html,txt}`, `apps/events_host/tests/{test_notices,test_notice_delivery}.py`
- Modify: `apps/events_host/apps.py` (connect the receiver), `apps/core/models.py:284` (kinds and constraint) plus a migration, `apps/core/delivery.py:84` (`REDRIVERS`), `apps/forum_host/pacing.py:460-480`, `../docs/operations/notification-baseline.md`

**Interfaces:**

- Consumes: `event_changed` and `EventChange` (Task 4); `delivery.record_batch`, `claim_batch`, `mark_sent`, `mark_suppressed`, `mark_failed`, `mark_retry`, `mark_held`; `device_tokens_for_users`; `send_fcm_message`; `pacing.quiet_releases`.
- Produces:
  - `DeliveryIntent.Kind.EVENT_PUSH = "event_push"`, `EVENT_WEB_PUSH = "event_web_push"` and `EVENT_EMAIL = "event_email"`, with a unique constraint `uniq_core_event_delivery` on `(kind, subject_key, recipient)` for those kinds. `subject_key` is `str(change.change_id)`.
  - `notices.on_event_changed(sender, change, **kwargs)` writes the rows in the caller's transaction and queues the tasks on commit.
  - `notices.compose(change, user_id) -> Notice | None`, a frozen dataclass whose fields are the payload: `{slug, kind, title, body, urgent, starts_at}`. No address, email or token.
  - `record_batch` stores one payload for all its recipients, so group people by equal `Notice` and call it once per group and channel. One change can therefore have several batch ids, all with the same `subject_key`.
  - The payload holds the finished text because the event may be deleted before the worker runs. `DeliveryIntent`'s docstring says a payload never holds a message body; amend it to name this exception. The text is the event's public title, dates and venue, and rows are pruned after `DELIVERY_RETENTION_DAYS` (14).
  - Tasks `send_event_push_batch`, `send_event_web_push_batch` and `send_event_email_batch`, each `(recipient_ids: list[int], batch_id: str)`, reading the payload from the claimed rows; and `redrive_event_deliveries(rows)`, which groups by `(kind, batch_id)`.
  - Push data `{"type": "event_notice", "event_slug": slug, "kind": kind}`, collapse key `event_notice`. Browser push follows `send_forum_web_push_batch` and opens `/events/{slug}`; the push switch covers both.

**Copy** (dates in the event's zone, like "Sat, May 1, 9:00 AM"). When a person has several kinds in one edit, the first in this order wins: removed, cancelled, changed, restored.

| Kind | Title | Body, one date | Body, several dates |
|---|---|---|---|
| removed | Cancelled: {title} | This event was removed and won't take place. | same |
| cancelled | Cancelled: {title} | {date} is cancelled. | {n} dates you planned to attend are cancelled. |
| changed, time | New time: {title} | Now {date}. | {n} dates you planned to attend have new times. |
| changed, place only | New place: {title} | Now at {venue}, {city}. | same |
| restored | Back on: {title} | {date} is back on. | {n} dates are back on. |

- [ ] **Step 1: Write the failing tests.**
  - Who and what: `test_one_notice_per_person_for_many_dates`, `test_each_person_hears_only_about_their_dates`, `test_not_attending_members_hear_nothing`, `test_host_and_the_person_who_edited_hear_nothing`, `test_changes_push_only_cancellations_also_email`, `test_cancelled_wins_over_changed`, `test_copy_for_each_row` (parametrized from the table), `test_online_event_place_change_says_online`.
  - Preferences: `test_forum_mute_does_not_silence_event_notices`, `test_push_off_and_email_off_are_separate`.
  - Quiet hours: `test_cancellation_within_24_hours_ignores_quiet_hours`, `test_later_cancellation_waits_for_quiet_hours_to_end`, `test_change_goes_now_when_the_date_starts_before_quiet_hours_end`.
  - Delivery: `test_rolled_back_edit_leaves_no_rows`, `test_same_change_twice_sends_once`, `test_notice_sends_after_the_event_is_deleted`, `test_dead_device_token_is_forgotten`, `test_one_failing_device_does_not_resend_to_the_other`, `test_reconcile_redrives_a_lost_task`, `test_two_people_with_different_dates_get_their_own_text`, `test_browser_push_reaches_a_member_with_no_phone`, `test_push_disabled_marks_rows_suppressed`, `test_email_for_a_deleted_event_has_no_link`, `test_changing_quiet_hours_moves_held_event_notices`.
- [ ] **Step 2: Run** `pytest apps/events_host -v`. Expected: the new files FAIL.
- [ ] **Step 3: Implement**, following `apps/forum_host/tasks.py`'s claim, recheck, send and mark order, and splitting recipients with its `recipient_chunks`. The email template includes the sender footer and the unsubscribe headers, and links to the event only while its page still exists. Add the event kinds to `pacing.reschedule_quiet_holds`, so changing quiet hours also moves held event notices. Record the kinds, copy rules and quiet-hours exception in `notification-baseline.md`.
- [ ] **Step 4: Run** `pytest apps/events_host apps/core apps/forum_host -q`. Expected: PASS, including `test_email_template_sender_footer.py`.
- [ ] **Step 5: Commit** `feat(events): cancellation and change notices`.

### Task 12: Account deletion

**Files:**

- Create: `wagtail_events/erasure.py`, `packages/wagtail_events/wagtail_events/tests/test_erasure.py`
- Modify: `apps/users/constants.py:165`, `apps/users/deletion.py:304`, `apps/users/retention.py:93`, `apps/users/tests/{test_account_erasure,test_account_deletion_job}.py`

**Interfaces:**

- Produces:
  - `erasure.erase_user_events(user, *, hold_until: datetime | None) -> None`. In one transaction it sends one `event_changed` (kind `CANCELLED`) per live event with upcoming dates, then deletes the user's events and covers, and deletes their attendance elsewhere. With `hold_until` set, an event with an open report instead becomes `removed` with `erase_after=hold_until`, and its cover's `uploaded_by_user` is cleared so the forum's photo clean-up leaves it alone.
  - `erasure.release_held_events(now, *, dry_run=False) -> int` erases held events whose time is up or which have no open report left.
  - `ERASE_STEP_EVENTS = "events"`, run **first** in `erase_django_data`. Under-13 deletions pass `hold_until=None` and blank the detail of reports the child filed. Others hold for `FORUM_HELD_POST_DAYS` (30).
  - `retention.py` gains the entry `("held_events", ...)`.

- [ ] **Step 1: Write the failing tests.**
  - `test_attendees_are_told_then_the_event_is_gone` (host deletion through `erase_django_data`; one row per channel per attendee survives, the event and cover file do not).
  - `test_past_events_are_deleted_without_a_notice`, `test_reported_event_is_hidden_and_held_with_its_cover`, `test_under_13_events_are_never_held`, `test_under_13_report_details_are_blanked`.
  - `test_own_attendance_elsewhere_is_deleted`, `test_filed_reports_survive_without_a_name`.
  - `test_crash_after_the_events_step_does_not_notify_twice`, `test_steps_done_lists_events_first`.
  - `test_held_event_erased_when_report_dismissed`, `test_held_event_erased_when_time_is_up`, `test_dry_run_deletes_nothing`.
- [ ] **Step 2: Run** `pytest packages/wagtail_events apps/users/tests/test_account_erasure.py -v`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Update existing assertions on `steps_done` to include `"events"`, and change nothing else in those tests.
- [ ] **Step 4: Run** `pytest apps/users packages/wagtail_events apps/events_host -q`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(events): erase a host's events on account deletion`.

### Task 13: Privacy text, then PR 2

**Files:**

- Modify: `../docs/legal/data-inventory.md:28`, `../web/src/content/legal/privacy.{en,es,fr}.md`

- [ ] **Step 1: Update the data inventory.** Add "Events" beside the existing "Community events" entry, which stays until slice 5: what a host enters (venue and address are always public), attendance and who sees it, reports, covers stored without metadata, the hold for reported events, and notice text (event title, date, venue) kept for 14 days after sending.
- [ ] **Step 2: Update the privacy policy in all three languages**, under "What we collect and why", "How long it is kept" and "When you delete your account". State that:
  - an event's address is public to everyone, so a host shouldn't use a home address;
  - signed-in members can see who is attending, while "not attending" is private;
  - deleting an account cancels and deletes the member's events and tells people attending;
  - a reported event can be held for up to 30 days, but never for a child under 13.
- [ ] **Step 3: Verify.** In `../web`, `npx vitest run src/content/legal` passes. `git diff main -- apps/users/constants.py` shows no change to `LEGAL_POLICY_VERSION`.
- [ ] **Step 4: Commit** `docs(privacy): events, attendance and event notices`.
- [ ] **Step 5: Run the full checks** from Task 9 Step 7, plus `spectacular` from Task 8. Expected: all pass.
- [ ] **Step 6: Review and PR.** `code-review-orchestrator` on the diff, then a draft PR `feat(events): slice 1b — notices, erasure and privacy`, then `/code-review medium`.

## Not in this slice

Every screen on web and phone, including the settings switches (slices 2 and 4). Forum threads and the forum hero (slice 3). Removing `CommunityEvent` (slice 5).

After PR 1 merges, each local checkout needs `pip install -r requirements-dev.txt` once, so that `manage.py` finds the new package.
