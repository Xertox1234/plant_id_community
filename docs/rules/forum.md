# Forum — binding rules

Compact checklist auto-injected before edits to the forum code. Long-form:
`backend/packages/wagtail_forum/README.md`.

- **Forum code lives in three places** (django-machina and `apps/forum_integration/`
  were fully retired, PR #362): the reusable package `backend/packages/wagtail_forum/`
  (boards are `Forum` model rows, not Pages, since todo 665; topics/posts are
  snippets; optional DRF API), the host integration app `backend/apps/forum_host/`,
  and management commands in `backend/apps/forum_host/management/` and the
  package's `wagtail_forum/management/`. The package core must import nothing
  host-specific — use `settings.AUTH_USER_MODEL`, never a concrete user model.
- **Host-agnostic also covers instance attributes, not just the FK type.**
  `settings.AUTH_USER_MODEL` avoids a hardcoded FK, but package code (e.g.
  `wagtail_forum/api/`) can still break the contract by reading a property
  that only exists on THIS host's custom User model (e.g. `.display_name`).
  Use `user.get_username()` (Django's base contract) instead, through
  `wagtail_forum.api.serializers.forum_display_name(user)`: the forum display
  name, else the username. **Never `get_full_name()`** (owner decision
  2026-11-21, audit H1): sign in with Apple, Google or Firebase copies the
  provider's name into `first_name`, and forum payloads reach anonymous
  readers. The host's push tray line and reply email use the same helper. Mirrors `PostAuthorSerializer.get_display_name`; see the fix
  in `wagtail_forum/api/user_search.py` (todo 253 slice 4 review, "most
  significant single finding"). Note: a package-OWNED model can legitimately
  have its own `display_name` field (e.g. `models/profiles.py`'s `Profile`) —
  the rule is about reading a *host User model's* attributes, not about the
  string "display_name" itself.
- **The forum is always-on — there is no `ENABLE_FORUM` flag.** It was a dead
  no-op after the machina retirement (defined but used nowhere) and was removed
  2026-06-10. Do not re-introduce a gate without wiring it to `INSTALLED_APPS`
  AND URL mounting AND CI, and remember `INSTALLED_APPS` gating is evaluated at
  import time (`@override_settings` cannot re-register apps — use a subprocess).
- **Never use `or` as a numeric default where 0 is valid** — `(max_order or -1) + 1` fails
  when `max_order` is 0 because `0 or -1 == -1`. Use `(max_order if max_order is not None else -1) + 1`.
  Also, auto-assign logic in `save()` must be insert-only (`self.pk is None`), or it re-fires on UPDATE.
- **Catch DB errors inside `atomic()` only with a savepoint** — catching an `IntegrityError` inside
  an outer `transaction.atomic()` without a nested `with transaction.atomic():` poisons the connection
  (`TransactionManagementError` on the next query). Wrap each risky insert in its own savepoint so
  partial-success semantics don't break the outer transaction.
- **`Ratelimited` does not carry the rate string** — `django-ratelimit 4.x` raises a bare
  `class Ratelimited(PermissionDenied): pass` with no `.rate` attribute. Use the
  `apps/core/ratelimit.py` wrapper that catches `Ratelimited` and re-raises `RatelimitedWithRate(rate)`
  so the exception handler can derive the real `Retry-After` window instead of hardcoding a constant.
- **The frozen-topic guard is deliberately symmetric**: PATCH and DELETE are both
  blocked (409) on a closed/locked topic **including for moderators** — a product
  decision for mirror-PATCH predictability, not a bug; a moderator reopens the
  topic to remove content. Don't add a moderator bypass without a new product
  decision. (The earlier "reply_count desync" justification was wrong —
  `unpublish()`'s recount is state-independent.) Policy is single-sourced in
  `Post.edit_block`/`delete_block` (`wagtail_forum/models/posts.py`).
- **Register a `transaction.on_commit(...)` side-effect only INSIDE the `try`
  that guards its preceding write**, right after the write succeeds — never
  after the whole `try/except` (unconditionally). A caught write failure must
  not still deliver the side-effect (e.g. a push notification for a
  `Notification` row that was never persisted). Caught by kimi-review, not the
  domain reviewers, in `forum_host/notifications.py`'s `reply_added` branch
  (todo 253 slice 1) — see `backend/docs/patterns/architecture/services.md`.
- **HOST-side forum views/tasks reading topic or post content MUST enforce board
  visibility** — `_get_visible_topic(topic_id)` (404s hidden/restricted, no
  existence leak) or `Topic.objects.filter(..., board__in=_visible_boards())`
  (both from `wagtail_forum.api.views`). `PageViewRestriction` is NOT
  auto-enforced. This applies to NEW endpoint types too: the H14 AI
  thread-summary endpoint (`apps/forum_host/summary.py`) shipped without it and
  a CI security review flagged a HIGH authz bypass — a premium user could
  summarize a restricted board's thread (todo 255 slice 3). The package-only
  visibility trigger did not cover `apps/forum_host/`; a broadened trigger now
  does. Filter the SOURCE too (e.g. a vector-index queryset), not just the
  response — never embed/cache restricted content.
- **Public crawl surfaces enforce board visibility too.** The forum
  `sitemap.xml` + RSS feed (`apps/forum_host/{sitemaps,feeds}.py`, todo 256 H9)
  are the widest-blast-radius surface — anonymous, cacheable, search-indexed —
  so both filter topics through `board__in=_visible_boards()`. Since todo 665
  boards are `Forum` rows, not pages: `_visible_boards()` keeps
  `forum_type="forum"` rows the reader's grants let them read, under a
  category they may list, minus password forums the session has not
  unlocked (todos 675-676, 680; `is_hidden` became *No access* grants), and
  closes the whole forum when ForumIndex pages exist but none is live and
  unrestricted (index or ancestor). With no request it is the guest view: a
  member-facing surface passes `request=` or it drops their unlocks. A
  coverage test must exercise a hidden category and a restricted or
  unpublished `ForumIndex`, not just a hidden forum. Draft
  (`live=False`) topics need their own exclusion test per surface — the sitemap's
  and the feed's `live=True` guards are independent.
- **A settable image/file reference on a user resource (e.g. profile `avatar_id`)
  must be validated against the caller's OWN uploads within the allowed collection
  before assignment** — `uploaded_by_user=<caller>` AND
  `collection=get_forum_image_collection()`, the same two-part check that gates
  inline images (audit L21). Never trust a bare image id; a `None` clear needs no
  ownership check. See `docs/patterns/domain/forum.md` (unified author contract).
- **Serialize every forum author through the single `serialize_forum_author` helper**
  (topic `author`/`last_post_author`, post `author`, notification `actor`) so the
  shape and the `[deleted]` sentinel OBJECT stay identical; `select_related` the
  full `author__wagtail_forum_profile__avatar` chain to keep list pins flat.
- **A new route in `wagtail_forum/api/urls.py` MUST also be mounted in
  `apps/forum_host/api_urls.py`** (throttled wrapper for a write view, or straight
  from the package for a GET-only view) — `test_host_api_routes_match_package`
  enforces route parity. Verifying with the package tests alone MISSES it; run
  `pytest apps/forum_host packages/wagtail_forum` before pushing a new forum route.
- **New BEHAVIOR on a package read view (cache headers, `finalize_response`,
  etc.) must be tested through the `forum_host` mount, not just the package test
  urlconf.** Several read views are host-SUBCLASSED for throttling
  (`class TopicListView(forum_views.TopicListView)` in `apps/forum_host/api.py`),
  so the package's own tests exercise the unwrapped class. Inheritance preserves
  the behavior, but only a test hitting the real `/api/v1/forum/...` path proves
  it ships in prod — add one to `apps/forum_host/tests/test_api_mounted.py`.
- **User-facing API strings are NOT confined to `api/` — sweep the models too.**
  `Post.edit_block()`/`delete_block()` (`wagtail_forum/models/posts.py`) return
  `(code, message)` tuples whose message reaches clients verbatim via
  `raise Conflict(message)` in `api/views.py`. An i18n (or wording//security)
  sweep scoped to `api/**` silently misses them — three such strings were caught
  only in review of todo 262. Trace the sink, not the directory.
- **Do NOT wrap persisted strings in `gettext_lazy`.** `DEFAULT_WORKFLOW_NAME` /
  `"Spam check"` (`wagtail_forum/workflow.py`) are `get_or_create` **lookup
  keys** — a translated name creates a duplicate workflow row per locale; and
  `SpamResult.reason` is stored as a Wagtail workflow rejection comment, so
  rendering it in whichever locale was active at write time corrupts the
  moderation audit trail. Translate what is *displayed*, never what is *stored*
  or *keyed on*.
- **Resolve a host User by pk with `get_user_model()._base_manager`, never
  `_default_manager`.** A host whose User model filters its default manager
  (soft-delete, active-only) returns `None` for exactly those rows, and package
  code that falls back on `None` then silently degrades for the affected
  accounts rather than failing. `_base_manager` is unfiltered by contract — it
  is what Django itself uses to resolve related objects. Same host-agnosticism
  rule as `settings.AUTH_USER_MODEL` and `get_full_name()`: the package cannot
  assume this host's manager semantics. Caught in review on todo 285's
  `ForumProfile.initial_read_watermark_for_user_id`, where the fallback would
  have reinstated the very bug the todo closed.
- **Before flipping `WAGTAILFORUM_SPAM_BACKEND` (or any setting that swaps a
  backend), audit EVERY call site of the abstraction it swaps.** A flag changes
  the cost and failure profile of code written while the flag was off. Both
  `get_spam_backend()` call sites must state a trust gate and a fail-closed
  consequence: `models/moderation.py` screens only untrusted authors, and
  `api/direct_messages.py` must too (`_screen_dm_body`, todo 280) — it screened
  every sender at every trust level until then, which was free with the offline
  heuristic and a billable per-message LLM call the moment the setting moved.
- **Fail-closed is NOT equivalent across forum surfaces — say which one you are
  on.** A flagged Topic/Post becomes a pending draft a moderator can still
  publish; a `Message` has no revision/workflow state to hold, so the identical
  verdict rejects the send with a 400 and the text is gone. Never reuse a
  post-path screening decision on the DM path without re-deciding it.
- **`ForumSettings` is read through `forum_settings.provide`'s process memo** —
  change the row with `.save()`/`.delete()` (they rotate the cross-worker token
  on commit), never `.update()`, which fires no signal and leaves every worker
  stale until the next admin save. A test that writes the row must leave the
  memo "known empty" (`_memo = (None, {})`) at teardown: the row rolls back with
  the test transaction, the process memo does not, and the next pinned
  query-count test inherits either the stale values or a first-load query.
- **Topic redirects: nothing may redirect FROM the topic's new path.** Before
  writing `old → new`, delete every row whose `old_path` equals `new` (auto or
  manual — warn on manual); otherwise a rename-back or a hand-made reverse row
  loops through the origin's 404, or the chain-collapse update rewrites it into
  B→B. Write "update all all-sites rows for the old path, else create", never
  `update_or_create` (NULL-site uniqueness, `docs/rules/database.md`). A board-slug
  rename does the same over every once-public topic in bulk statements
  (`redirect_board_topics`, `apps/forum_host/redirects.py`; todo 334).
- **A viewer-preference filter (block, mute, …) lives in the two shared
  helpers — `_annotate_author_blocked` (COLLAPSE surfaces) and
  `_exclude_blocked_authors` (HIDE surfaces) in `api/views.py` — and EVERY
  read view that lists content by author must call one of them.** Mute (todo
  347) landed in one place because of this; the review still found
  `RecentTopicsView` (home "Active now" feed) had never called either, so
  blocks were missing there too. Before claiming "all surfaces", grep the
  call sites of both helpers and diff that list against every `Topic.objects`
  / `Post.objects` listing in `api/views.py` — a Work Log decision table
  written from memory recorded a false "reuses the topic list filter".
- **A mute is one-directional and content-only; a block is reciprocal.**
  Mute never touches DMs, the @mention typeahead, or anything the MUTED member
  sees; moderators' own mutes are inert like their blocks. Fan-out
  suppression (`forum_host/notifications.py::_drop_blocked_pairs`) keys off
  the recipient having muted the ACTOR only. Any future actor-scoped
  moderation verb must carry a NULL actor or an explicit exemption, or muting
  a moderator silences their official notices (todo 347 review, INFO).
- **Host code that counts or lists a user's forum content applies the
  forum's OWN visibility**: posts `live=True, topic__live=True`, topics and
  posts on visible boards — call the package's `_visible_boards()` /
  `_get_visible_post`, never a second copy of the rule (boards are `Forum`
  rows since todo 665, read by grants since todo 676). A reply stays `live=True` when a
  moderator takes its TOPIC down, so filtering on the row's own `live` alone
  counts it and links it to a 404 (PR #821).
- **A server-derived body block is re-derived on every write, never trusted
  from the request.** A client can resend any block it read, so a card or
  snapshot is reduced to its key (a `link_preview` to its URL). Its other
  fields come from the stored body (the edit path passes them, as
  `existing_quotes` does) or from the server's own fetch. Otherwise any
  member can post a card whose title and image say one thing while the link
  goes elsewhere (todo 428).
- **Changing stored markup changes every raw-markup counter over it.** The
  heuristic spam check counts `https?://` in flattened HTML, so auto-linking
  made `<a href="X">X</a>` count twice. Fix it in the text walker by
  collapsing a link whose text equals its href; never loosen the counter.
  Screen and mention-scan only what the author wrote: a link card flattens to
  its URL, never the fetched title (todo 428).
- **A kill switch stops NEW production, never reuse of stored results.** A
  write path that reuses stored derived data (a stored link card, a cached
  embed) must not gate the reuse on the producer being configured: gating it
  on the link-preview fetcher stripped every stored card on its post's next
  edit once the switch was off (todo 428 slice C).
- **A read envelope that serves a `default_storage.url()` makes it absolute
  against the request**, as `serialize_image_for_api` does. Local storage
  answers a relative `/media/...`; the web masks it with `mediaUrl`, but
  Flutter's `CachedNetworkImage` cannot resolve it (`link_preview_envelope`).
- **A public forum name is `forum_display_name(user)`, everywhere: never
  `get_full_name()` and never the host's `User.display_name`** (which prefers
  the full name). Covers author blocks, @-mention search, push `actor_name`
  (dispatch and folded pushes) and email author lines (audit 2026-11-21 H1/M6).
- **Send-time host code never filters with the guest view.** `_visible_boards()`
  with no user hides every members-only forum, so a fold count built on it
  told members "1 reply" of 4. Use the recheck's rule per recipient: live post
  on a live topic (`eligibility._live_post` / `readable_posts`), then
  `_unreadable_ids(users, forum_id)` (audit 2026-11-21 M5).
