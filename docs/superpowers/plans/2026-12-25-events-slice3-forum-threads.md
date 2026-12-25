# Events slice 3: forum threads, implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A host can give an event one forum thread, which shows the event with Attending / Not attending, and the web forum's hero shows the next real event.

**Architecture:** `apps/events_host` owns the link between an event and a topic and is the only code that knows both packages. The forum package gains a `create_topic` service taken out of its view. The events package gains one neutral `DISCUSSION` hook, so every response that carries an event page also carries its thread. The hero reads the existing events list.

**Tech Stack:** Django 6.1, DRF, Wagtail 8.1, PostgreSQL; React 19, TypeScript, Tailwind 4, Vitest.

**Spec:** `docs/superpowers/specs/2026-12-23-events-design.md` ("Forum threads").

## Global Constraints

- `backend/packages/` never imports `apps/`; `wagtail_events` never imports `wagtail_forum`, nor the reverse.
- One thread per event, for all its dates. Only the event's host can start it, as its author.
- `TopicListView` keeps its behaviour, responses and query count. A topic without an event costs no extra query.
- "Create forum thread" is off by default. If the thread fails, the event stays.
- The topic title is the event title. Dates and address are never in the post. Later event edits do not rewrite it.
- The usual trust and spam checks apply. Never publish a topic directly.
- Thread creation spends the forum's own `topic_create` budget (10/h).
- Card buttons reply for the **next** upcoming date through the events API.
- Other people see usernames, never first or last names. `LEGAL_POLICY_VERSION` does not change.
- Import from `react-router-dom`. Canopy tokens and existing components only; no raw colours.
- Python config goes in `constants.py`; service functions have type hints.
- Tests first. `docs/` is public: no personal details. Commits end with the session's attribution trailer.
- Web tasks that draw a screen (6-8) follow the approved mockups in `.impeccable/mocks/events-thread/`, use `crafting-ui`, and get one `verify-ui` look.

**Running backend tests**, from `backend/`, with a `DATABASE_URL` and `REDIS_URL` that no other run uses:

```bash
export PYTHONPATH="$PWD/packages/wagtail_events:$PWD/packages/wagtail_forum"
export PATH="$PWD/../../../../backend/venv/bin:$PATH"
python -m pytest <path> --create-db -p no:cacheprovider
```

**Web checks**, from `web/`, started together: `npm run type-check`, `npm run lint`, `npm run check:classes`, `npx vitest run`.

## Review Focus

1. **The answer to Publish is lost and the host presses again, perhaps with another forum picked:** one event and one thread. (Tasks 3, 6)
2. **A description with `<b>`, `&` or 200 blank-line paragraphs:** the post shows the characters as typed and is accepted. (Task 2)
3. **An event with no description:** the thread still opens, with a neutral first post. (Task 2)
4. **The event is cancelled while someone reads the thread, who then presses Attending:** the card turns to "cancelled" and says so. (Task 7)
5. **The host edits, cancels or restores an event that has a thread:** the thread link is still on the page afterwards. (Task 3)

## Decisions this plan makes

- **One new neutral hook in the events package.** `EventDetailSerializer.discussion` asks `WAGTAILEVENTS_DISCUSSION`. A host-only serializer would leave the field out of the answers to edit, cancel and restore, and the page would lose its link.
- **`forum` is an optional field of the create request.** The permission check has to come before the event exists, so the server does both steps. The same function serves `POST events/<slug>/thread/` for "later" and "try again".
- **A repeated create key returns the first event, and starts its thread if it has none.**
- **A blank description** gives the opening post "Ask questions and make plans for this event here."
- **Pending means never published; hidden means a moderator took it down.** The host sees which; everyone else sees nothing. Neither allows a second thread. A moderator's Reject deletes the topic, so the host may start again, and the new one is checked like any other.
- **Starting a thread needs a live event with a date still to end.** Staff who are not the host cannot start one, since it would be posted under their name.
- **The card is left out for a viewer who blocked the host,** like the host's posts beside it.
- **The hero needs no server change.** It takes the first upcoming row of `GET /api/v1/events/`, which already leaves out cancelled dates and blocked hosts. It is the soonest event anywhere, not the nearest one.
- **A topic that staff feature in the CMS still wins over the next event,** so that setting keeps working. With neither, the hero stays "Ask the canopy".
- **The failed-thread notice lives in navigation state.** After a reload the host sees the ordinary "Create a forum thread".

## File Structure

```
backend/packages/wagtail_forum/wagtail_forum/services/topics.py   create_topic, submit_topic
backend/packages/wagtail_events/wagtail_events/
  conf.py, api/serializers.py          the DISCUSSION hook and field
backend/apps/events_host/
  models.py, migrations/0002_*.py      EventThread
  threads.py                           start_thread, discussion, who may start
  topics.py                            the topic detail view with `event`
  api.py, api_urls.py                  `forum` on create, the thread route
backend/apps/users/deletion.py         erase_topic drops the link

web/src/components/events/ReplyButtons.tsx       shared by ReplyCard and the thread card
web/src/components/events/ForumField.tsx         the forum picker
web/src/components/events/EventDiscussion.tsx    the event page's thread row, in each state
web/src/components/events/StartThreadDialog.tsx
web/src/components/forum/ThreadEventCard.tsx
web/src/hooks/usePostableForums.ts, web/src/hooks/useNextEvent.ts
```

---

## PR A: backend

### Task 1: `create_topic` in the forum package

**Files:**

- Create: `packages/wagtail_forum/wagtail_forum/services/topics.py`
- Modify: `packages/wagtail_forum/wagtail_forum/api/views.py` (`TopicListView.post`, `_create_topic`)
- Test: `packages/wagtail_forum/wagtail_forum/tests/test_topic_service.py`

**Interfaces, produces:**

- `create_topic(*, author, board: Forum, title: str, slug: str, body: list[dict], tags: Sequence[str] = (), identification: dict | None = None, poll: dict | None = None) -> tuple[Topic, Post]`: today's `_create_topic`, unchanged in substance. `body` is already validated. Raises `SlugUnavailable` after `MAX_SLUG_ATTEMPTS`.
- `submit_topic(opening: Post, user) -> str`: `"published"` or `"pending"`; an exception is logged and gives `"pending"`.

The view keeps idempotency, permissions and validation, and turns `SlugUnavailable` into the same `Conflict`. Services import nothing from `api/`.

- [ ] **Step 1: Write the failing tests:** `test_creates_a_draft_topic_with_its_opening_post` (`live is False` on both); `test_a_taken_slug_gets_a_suffix` (`"swap"` then `"swap-2"`); `test_runs_inside_a_callers_transaction` (a slug clash inside an outer `transaction.atomic()` leaves the outer one usable); `test_a_crashing_spam_backend_leaves_it_pending`.
- [ ] **Step 2: Run them.** Expected: ImportError.
- [ ] **Step 3: Move the code** and call it from the view.
- [ ] **Step 4: Run** all of `packages/wagtail_forum`. Expected: pass with no existing test edited.
- [ ] **Step 5: Commit** `refactor(forum): create_topic service`

### Task 2: `EventThread` and `start_thread`

**Files:**

- Create: `apps/events_host/models.py`, `apps/events_host/migrations/0002_eventthread.py`, `apps/events_host/threads.py`
- Modify: `apps/events_host/constants.py`, `apps/users/deletion.py` (`erase_topic`)
- Test: `apps/events_host/tests/test_threads.py`; extend the topic erasure tests in `apps/users/tests/`

**Interfaces, produces:**

- `EventThread(event=OneToOne(Event, CASCADE, related_name="thread_link"), topic=OneToOne(Topic, CASCADE, related_name="event_thread"), created_at)`
- `forum_to_post_in(request, slug: object) -> Forum`: raises `ValidationError({"forum": [...]})` with the same text, "You can't post in that forum. Pick another.", for a value that is not text and for an unknown, hidden, locked, closed or refused forum, so a hidden one is not revealed.
- `start_thread(event: Event, board: Forum, request) -> EventThread`: returns the existing thread if there is one.
- `opening_body(description: str) -> list[dict]`
- `ThreadRefused(code)` with codes `not_live`, `event_over`

Rules:

- Validate the body with `validate_forum_body` **before** any lock, since it can fetch link previews. Then, in one transaction: lock the event row, return the existing thread, check status and dates, `create_topic`, create the `EventThread`. Call `submit_topic` after the commit.
- `opening_body` escapes the text and makes **one** paragraph block with `<p>` and `<br>`. The forum allows 100 blocks, and one per paragraph could pass that.
- The slug is the event's own. One made from the title would run out: a forum's slugs are unique, `create_topic` tries five, and every title that slugifies to nothing would share one.
- `erase_topic` keeps the topic row, so it deletes the `EventThread` itself.

- [ ] **Step 1: Write the failing tests:**

| Test | Asserts |
|---|---|
| `test_trusted_host_gets_a_live_thread` | topic live, author is the host, title is the event's |
| `test_new_host_gets_a_pending_thread` | flagged content: topic not live, link exists |
| `test_second_call_returns_the_same_thread` | one topic, same pk |
| `test_two_calls_at_once_make_one_thread` | `transaction=True`, two threads: one topic |
| `test_description_is_text` | `<b>hi</b> & co` shows as typed; 200 paragraphs are accepted |
| `test_blank_description` | body text is "Ask questions and make plans for this event here." |
| `test_post_has_no_date_or_address` | neither the venue address nor the start date is in the body |
| `test_refusals` (parametrized) | cancelled and removed `not_live`; all dates over `event_over`; no topic made |
| `test_forum_to_post_in_refusals` (parametrized) | unknown, hidden, closed, no post flag, `7`, `null`: one identical message |
| `test_event_deleted_keeps_topic`, `test_topic_deleted_keeps_event` | the link goes, the other side stays |
| `test_erased_topic_loses_its_event` | after `erase_topic`: topic row exists, no `EventThread` |

- [ ] **Step 2: Run.** Expected: ImportError.
- [ ] **Step 3: Implement.** The migration depends on the latest migrations of both packages.
- [ ] **Step 4: Run** `apps/events_host apps/users` and `python manage.py makemigrations --check --dry-run`. Expected: pass, no changes.
- [ ] **Step 5: Commit** `feat(events): link an event to a forum thread`

### Task 3: The thread in the events API

**Files:**

- Modify: `wagtail_events/conf.py`, `wagtail_events/api/serializers.py`; `apps/events_host/{api,api_urls,threads}.py`; `apps/forum_host/api.py` (`_throttled` takes `group`); `plant_community_backend/settings.py`; the package README's hook list
- Test: `wagtail_events/tests/api/` (hook), `apps/events_host/tests/{test_thread_api,test_api_mounted,test_throttles}.py`

**Interfaces:**

- Consumes: Task 2's `forum_to_post_in`, `start_thread`, `ThreadRefused`.
- Produces: `WAGTAILEVENTS_DISCUSSION`, a dotted path to `(event, request) -> dict | None`; default `None`. `EventDetailSerializer.discussion`: null, or

```json
{"state": "open", "url": "/forum/3-local-meetups/88-riverside-farmers-market", "place": "Local meetups", "replies": 2}
```

`state` is `open`, or for the host only `available`, `pending` or `hidden`; those three carry just `state`. `open` needs the topic in `visible_topics(request=request)`. `available` needs a host, a live event and a date to come. `pending` is a topic never published (`first_published_at is None`), `hidden` one no longer live. A host who cannot see the live topic gets null.

- `POST events/` takes optional `forum` (a forum slug). Order: `forum_to_post_in`, create the event, then the thread. The answer is the event page with a fresh `discussion` plus `thread_error`: null or `{"code", "message"}`. Codes: `rate_limited`, `not_live`, `event_over`, `too_long` (the description, for a forum post), `failed` (anything else, logged with `[EVENTS]`). The status stays 201, or 200 for a repeated key.
- `POST events/<slug>/thread/` with `{"forum": slug}`: host only (403), 201 with the event page, 200 if the thread existed, 400 on `forum`, 409 for `ThreadRefused`, 429 when limited.
- Both spend one budget: `ratelimit(group="forum:topic_create", key="user", method="POST")` with the rate from `FORUM_RATELIMITS`. The forum's `TopicListView` wrapper gets the same explicit group. Create without `forum`, or for an event that already has its thread, spends nothing.
- `test_every_package_route_is_mounted` allows exactly one named extra: `event-thread`.

- [ ] **Step 1: Write the failing tests:**

| Test | Asserts |
|---|---|
| `test_without_a_hook_discussion_is_null` | package alone, no host |
| `test_refused_forum_creates_no_event` | 400, `errors.forum`, zero events |
| `test_create_with_a_thread` | 201, `discussion.state == "open"`, `thread_error is None` |
| `test_thread_failure_keeps_the_event` | `start_thread` patched to raise: 201, event live, code `failed`, state `available` |
| `test_repeated_key_makes_one_event_and_one_thread` | also when the first call's thread failed: the second call starts it |
| `test_budget_is_shared_with_the_forum` | limit 1/h: a forum topic, then `thread/` gives 429; the other way round too |
| `test_limited_create_still_publishes` | 201, code `rate_limited` |
| `test_states_by_viewer` (parametrized) | open, pending, hidden and available for the host, another member, signed out |
| `test_thread_in_a_forum_the_viewer_cannot_see` | null |
| `test_edit_cancel_and_restore_keep_the_link` | `discussion.url` unchanged in each answer |
| `test_only_the_host_starts_a_thread` | staff and other members 403; signed out 401 |

- [ ] **Step 2: Run.** Expected: failures.
- [ ] **Step 3: Implement.** Raise `DETAIL_QUERIES` only by what the hook needs, and name the added query beside it.
- [ ] **Step 4: Run** `packages/wagtail_events apps/events_host apps/forum_host` and `python manage.py spectacular --validate --fail-on-warn --file /dev/null`. Expected: pass.
- [ ] **Step 5: Commit** `feat(events): start a forum thread with an event or later`

### Task 4: The event on the topic

**Files:**

- Create: `apps/events_host/topics.py`
- Modify: `apps/forum_host/api_urls.py`, `apps/events_host/management/commands/seed_events_demo.py` (one event with a thread), `docs/legal/data-inventory.md` (the link)
- Test: `apps/events_host/tests/test_topic_event.py`

**Interfaces, produces:** `TopicDetailView(apps.forum_host.api.TopicDetailView)` with a `TopicDetailSerializer` subclass that adds `event`:

- null: no event, or the viewer blocked its host;
- `{"status": "removed"}` and nothing else for a removed event;
- otherwise every `EventSummarySerializer` field plus `ended` (no date is still to end, cancelled ones included) and `next_date` and `last_date`, each an `EventDateSerializer` row or null. `next_date` is the first date not cancelled and not over; `last_date` is the last one over.

The queryset adds the reverse one-to-one, the event, its category, cover and host card to `select_related`. The dates come from `date_cards(viewer)`.

- [ ] **Step 1: Write the failing tests:** `test_topic_without_an_event_costs_no_extra_query` (same count through the package view and this one); `test_card_fields`; `test_next_date_skips_a_cancelled_one`; `test_event_edited_shows_on_the_next_read`; `test_cancelled_then_put_back_on` (`next_date` returns); `test_all_over` (`ended`, `next_date` null, `last_date` set); `test_every_remaining_date_cancelled` (`next_date` null, not `ended`); `test_removed_event_says_only_that`; `test_viewer_who_blocked_the_host`; `test_my_reply_is_the_viewers`; `test_response_is_private` (`private, no-store`); `test_still_throttled`.
- [ ] **Step 2: Run.** Expected: failures.
- [ ] **Step 3: Implement.** The view declares its own response schema.
- [ ] **Step 4: Run the full backend suite** in four parallel parts, each with its own database and Redis number, plus `mypy` and the schema check. Expected: pass.
- [ ] **Step 5: Commit** `feat(events): show the event on its forum thread`

Then the whole-branch review, PR A, `/code-review medium`, and the owner's word to merge.

---

## PR B: web

### Task 5: Types, requests and the forum picker

**Files:**

- Create: `web/src/hooks/usePostableForums.ts`, `web/src/components/events/ForumField.tsx`
- Modify: `web/src/types/{events,forum}.ts`, `web/src/services/eventsService.ts`, `web/src/utils/forumMappers.ts`
- Test: beside each

**Interfaces, produces:**

- `Discussion = { state: 'open'; url: string; place: string; replies: number } | { state: 'available' | 'pending' | 'hidden' }`; `EventDetail.discussion: Discussion | null`; `ThreadError = { code: string; message: string }`
- `ThreadEvent = { status: 'removed' } | (EventSummary & { ended: boolean; next_date: EventDateRow | null; last_date: EventDateRow | null })`; `Thread.event: ThreadEvent | null` (null when the field is missing)
- `eventsService.create(body, key, forum?: string): Promise<EventDetail & { thread_error: ThreadError | null }>`; `eventsService.startThread(slug, forum): Promise<EventDetail>`
- `usePostableForums(enabled: boolean): { forums: Forum[] | null; failed: boolean; retry(): void }`: the forums `NewThreadPage` would offer whose `can_post` is true and which are neither closed nor locked. It fetches only once enabled.
- `ForumField({ value, onChange, error, id })`: label "Forum", first option "Pick a forum", a retry when loading failed, and "There’s no forum you can post in." when the list is empty.

- [ ] Write failing tests for each line above, run, implement, run the web checks, commit `feat(web): requests for event threads`.

### Task 6: "Create forum thread" when creating an event

**Files:** Modify `EventForm.tsx`, `CreateEventPage.tsx`, `utils/eventForm.ts`, `utils/eventDraft.ts`, `types/events.ts` (`JustPublished`), and their tests.

- `EventFormState` gains `thread: boolean` (false) and `forum: string` (''). The "Forum" section follows Details and is absent when editing.
- Copy: "Create forum thread" / "A place to talk about the event. It shows the event with its reply buttons." / "The thread opens with your event’s name and description."
- Thread on with no forum: "Pick a forum for the thread." under the picker, counted with the other mistakes. The server's `forum` error shows there too.
- **The request's fingerprint leaves the forum out.** Otherwise picking another forum after a lost answer would use a new key and publish a second event.
- `loadEventDraft` fills missing fields from `emptyForm`, so a draft saved before this change still opens.
- On success, `JustPublished` carries `thread_error` and the forum picked.

- [ ] **Step 1: Failing tests:** off by default and `forum` not sent; on without a forum blocks publishing; on sends the slug; another forum after a lost answer keeps the key; an old draft loads with the thread off; the edit form has no Forum section; a server refusal lands on the picker.
- [ ] **Step 2: Run, implement, run the web checks,** `verify-ui` on `/events/new`, commit `feat(web): create a forum thread with an event`.

### Task 7: The event card in a thread

**Files:**

- Create: `web/src/components/events/ReplyButtons.tsx`, `web/src/components/forum/ThreadEventCard.tsx`
- Modify: `ReplyCard.tsx` (uses `ReplyButtons`, looks the same), `hooks/useEventReplies.ts` (accepts the fields it reads, not a whole `EventDetail`), `ThreadDetailPage.tsx`
- Test: `ThreadEventCard.test.tsx`; extend `ThreadDetailPage.test.tsx`

- The card sits between the thread summary and the identification card. Its heading is an `h2`; "View event" goes to `/events/<slug>`.
- States: `next_date` → date, place, repeat text, buttons, "18 attending"; signed out → buttons go to `/login` and return here, "18 attending. Log in to reply."; cancelled → "This event is cancelled"; `ended` → "This event is over" with "The last date was …" for a repeating event and "It was on …" for a single one; neither `next_date` nor `ended` → "No dates are on right now"; removed → "The event this thread was about was removed."
- A reply shows at once and goes back with its message if refused. On `date_cancelled`, `date_over`, `not_live` or 404 the page re-reads the topic with `?peek=1` and replaces **only** `thread.event`, so nothing being typed or read moves.

- [ ] **Step 1: Failing tests:** one per state; a reply sends the next date's uuid; pressing it again withdraws it; `not_live` turns the card to cancelled and is announced; the re-read keeps the loaded posts and the reply draft; no `event` renders nothing.
- [ ] **Step 2: Run, implement, run the web checks,** `verify-ui` on a seeded thread, commit `feat(web): the event in its forum thread`.

### Task 8: The event page's thread row, and the hero

**Files:**

- Create: `EventDiscussion.tsx`, `StartThreadDialog.tsx`, `web/src/hooks/useNextEvent.ts`
- Modify: `EventBody.tsx` (after the reply card, in the page and the side panel), `CategoryListPage.tsx`
- Test: beside each

| State | Shown |
|---|---|
| `open` | link: "Talk about it in the forum" / "Local meetups, 2 replies" |
| `available` | button: "Create a forum thread" / "Give people a place to ask questions" |
| `pending` | "Thread awaiting approval" / "A moderator checks it first. Only you see this. Your event is live." |
| `hidden` | "Thread hidden by a moderator" / "Only you see this. Your event is still live." |
| failed on create | "The forum thread wasn’t created" and Try again, which opens the dialog with the same forum picked |

Failure text by code: `rate_limited` "Your event is live. You’ve started several threads in the last hour, so try this one later."; `too_long` "Your event is live. Its description is too long for a forum post, so shorten it first."; anything else "Your event is live. Something went wrong with the thread, so try it again."

Hero order: the CMS-featured topic as today; else the next event with its cover, date and place, "View event" and "Browse boards"; else "Ask the canopy". `useNextEvent` failing or returning nothing falls back silently.

- [ ] **Step 1: Failing tests:** each state; a 429 in the dialog stays in it; success replaces the button with the link and moves focus to it; "1 reply"; a featured topic beats an event; an event beats the fallback; a failed list keeps the fallback.
- [ ] **Step 2: Run, implement, run the web checks,** `verify-ui` on `/events/<slug>` and `/forum`.
- [ ] **Step 3: Walk it through against the real API** (seeded database): create with a thread, reply from the thread, cancel, put back on, hide the topic, delete the topic. Record what was seen.
- [ ] **Step 4: Commit** `feat(web): event threads on the event page and forum hero`

Then the whole-branch review, PR B, `/code-review medium`, and the owner's word to merge.

## Not in this slice

The phone app (slice 4) ignores the new `event` field until its card is built. The old `CommunityEvent` API goes in slice 5.
