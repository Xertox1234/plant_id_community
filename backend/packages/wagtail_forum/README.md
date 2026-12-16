# wagtail-forum

A reusable, Wagtail-native community forum. Boards are `Forum` model rows (one
`ForumIndex` Page serves them); topics and posts are feature-rich snippets (moderation workflow, revisions, locking, search).
A headless DRF API is optional (`pip install wagtail-forum[api]`).

The core imports nothing host-specific and uses `settings.AUTH_USER_MODEL`.

## Contents

- [Requirements](#requirements)
- [Installation](#installation)
- [Bootstrap: workflow and moderator group](#bootstrap-workflow-and-moderator-group)
- [Creating the forum structure](#creating-the-forum-structure)
- [Previews](#previews)
- [Mounting the API](#mounting-the-api)
- [Settings](#settings)
- [Signals](#signals)
- [Spam backends](#spam-backends)
- [List envelopes](#list-envelopes)
- [Error envelope](#error-envelope)
- [Idempotency](#idempotency)
- [Rate limiting](#rate-limiting)
- [Search backend](#search-backend)
- [Management commands](#management-commands)
- [Logging](#logging)
- [Internationalization](#internationalization)

## Requirements

- Python >= 3.11
- Django >= 4.2
- Wagtail >= 7.0
- For the API extra: `djangorestframework>=3.14`, `nh3>=0.2`

## Installation

```bash
pip install wagtail-forum          # core (Wagtail pages + snippets + admin)
pip install wagtail-forum[api]     # + the headless DRF API
```

Add the app to `INSTALLED_APPS`. It relies on Wagtail's snippets, images, and
search apps plus `django-taggit` (topic tags), so all four must be present:

```python
INSTALLED_APPS = [
    # ...
    "wagtail.snippets",
    "wagtail.images",
    "wagtail.search",
    "taggit",
    # ...
    "wagtail_forum",
]
```

(`modelcluster` is deliberately absent from this list: it is a Wagtail-core
prerequisite every Wagtail host already installs, and no forum model uses it —
`Topic.tags` is a plain `TaggableManager`, not `ClusterTaggableManager`.)

Then migrate:

```bash
python manage.py migrate wagtail_forum
```

`WagtailForumAppConfig.ready()` imports `wagtail_forum.signals`, which registers
the counter/trust receivers. Nothing else is auto-wired — the bootstrap below is
deliberately host-owned.

## Bootstrap: workflow and moderator group

Two things are **not** created by migrations and must be bootstrapped by the host:

1. **The moderation workflow.** Untrusted content fails *closed* — if no workflow
   is assigned to Topic/Post, an untrusted post stays a draft rather than
   publishing unscreened. A forum without this bootstrap accepts posts that never
   become visible.
2. **A moderator group.** Moderators need Wagtail admin access plus change/publish
   permissions on the forum snippets.

The package ships the workflow half as `wagtail_forum.workflow.ensure_default_workflow()`
— idempotent, and it will not override a workflow a host has already assigned to
Topic/Post. The group half is a host pattern, because group naming and permission
scope are site policy.

Wire both from a `post_migrate` receiver in your own app (this is exactly what the
reference host does in `apps/forum_host/bootstrap.py`):

```python
# myhost/bootstrap.py
from django.db.models.signals import post_migrate


def ensure_forum_bootstrap(sender, **kwargs):
    # Guard on your own app label: by the time YOUR post_migrate fires,
    # wagtail_forum is fully migrated and its Permission rows exist.
    if getattr(sender, "label", None) != "myhost":
        return

    from django.contrib.auth.models import Group, Permission
    from wagtail_forum.workflow import ensure_default_workflow

    ensure_default_workflow()

    group, _ = Group.objects.get_or_create(name="Forum Moderators")
    perms = Permission.objects.filter(
        content_type__app_label="wagtail_forum",
        content_type__model__in=["topic", "post"],
        codename__in=[
            "view_topic", "change_topic", "delete_topic", "publish_topic",
            "view_post", "change_post", "delete_post", "publish_post",
        ],
    ) | Permission.objects.filter(
        # Without access_admin a moderator-only user cannot log into the CMS.
        content_type__app_label="wagtailadmin",
        codename="access_admin",
    )
    # add(), not set(): this runs on EVERY post_migrate, and set() would strip
    # permissions an admin granted the group by hand.
    group.permissions.add(*perms)


def connect():
    post_migrate.connect(
        ensure_forum_bootstrap, dispatch_uid="myhost.ensure_forum_bootstrap"
    )
```

Call `connect()` from your app config's `ready()`, and list your app **after**
`wagtail_forum` in `INSTALLED_APPS` so the permission rows exist when it runs.

## Creating the forum structure

One page places the forum on the site; the structure itself is plain data:

- `ForumIndex` — a Wagtail page, the forum's place in the page tree (welcome
  copy, the landing-page event hero). No child pages.
- `Forum` — a plain model (not a page) with a `forum_type` of `category`,
  `forum` or `link` (todo 665). A category holds forums and links and never
  topics; a forum holds topics; every forum and link has a category `parent`.
  Depth is exactly two. `position` orders siblings. Forum and link slugs are
  unique forum-wide (a partial constraint); category slugs only among
  categories. `Topic.board` points at a `forum` row with `on_delete=PROTECT`.

Create a `ForumIndex` under your site root in the Wagtail admin, and the
categories and forums as `Forum` rows (`manage.py seed_default_forum` in the
reference host makes one of each). The index renders a minimal server-side
fallback template so "View live", sitemaps, and crawlers do not 500; the DRF
API is the intended UI. It extends a shared `wagtail_forum/base.html` skeleton
that also renders `{% wagtailuserbar %}`, so an editor landing on "View live"
has a route back to the admin. Hosts may override either template under
`templates/wagtail_forum/`.

In the Wagtail admin, *Forum → Categories & forums* opens on the **structure
tree** (todo 668): categories in order, each with its forums, and row actions
(edit, add forum, delete). Staff with the `change` permission on `Forum` drag
rows by their handle to reorder categories, reorder forums within a category,
or move a forum to another category; up/down and "move to category" buttons
do the same from the keyboard, and work without JavaScript. Every move is one
`POST {forum_id, parent_id, position}` to the viewset's `move/` URL
(`services.forum_structure.move_forum` checks the type and parent rules and
renumbers both levels 0..n-1 in one transaction); an illegal drop is a 400 and
the row snaps back. The drag and drop uses a pinned SortableJS shipped in
`static/wagtail_forum/js/vendor/` (see the README there), not Wagtail's
bundled copy. Moving a forum changes no topic URL, since they carry ids only.

Boards were Wagtail pages until migrations 0041–0044 copied each into a
`Forum` row with the same id, so topic URLs survive.

## Forum permissions, moderators, passwords and pruning

**Permissions** (todos 675–676; `services/forum_permissions.py`). A
`ForumGrant` gives one principal one role on a category, forum or link. The
principals are Django groups plus two pseudo-groups, *Guests* (anonymous) and
*All members* (signed in). Roles are phpBB's: *Full* and *Standard + polls*
have all six flags (`list`, `read`, `post`, `reply`, `poll`, `attach`),
*Standard* all but `poll`, *Limited* `list/read/post/reply`, *Read only*
`list/read`, *No access* none. A member's flags are the union over All members
and each of their groups. The fallback is **per principal**: a pseudo-group
with no row on a forum gets its default (members Standard + polls, guests Read only),
and a group with no row adds nothing, so a forum nobody set up stays open and
one group row never closes it to everyone else. A new forum copies its
category's grants; the admin's *Permissions* screen (edit page → actions) is a
principal × role grid with "Copy permissions from" (overwrites exactly, after a
confirmation), behind the Forum `change` permission.

Read enforcement: a forum or link needs `read` on itself and `list` on its
category. `visible_forums(user)` is one lazy queryset (grants folded in as
`Exists` subqueries), so every `board__in=` caller costs no extra query. Every
read path uses the reader's own view: topic, post, lists, search, quotes,
mentions, notifications, the digest, bookmarks, the live socket and the member
dashboard. A hidden row is 404, never 403. Sitemaps, feeds, the vector index,
RAG retrieval and thread summaries use the guest view. Staff, superusers,
global moderators (`change_post`) and a forum's own moderators see it whatever
its grants. Migration 0048 turned `is_hidden` into *No access* for guests and
members; 0049 removed the flag from the model but kept the column, with a
database default, so the previous release kept serving while the new one
migrated, and 0053 dropped the column (todo 684).

Write enforcement (todo 677): topic create needs `post` (and `poll` with a
poll, `attach` with an image block), a reply needs `reply` (and `attach` with
an image block), an edit that adds an image needs `attach`, and an image
upload that sends the optional `forum_id` needs `attach` there (no
`forum_id`: accepted, the body check still holds). A forum the caller cannot
see is still 404; a visible one answers 403 `forum_post_denied`,
`forum_reply_denied`, `forum_poll_denied` or `forum_attach_denied`. Staff
bypass every flag, and a forum's moderators (and global moderators) have every
write flag where they moderate, whatever its grants (owner decision
2026-11-01). The members' no-grant default is *Standard + polls*, not
*Standard*, so a forum with no members grant keeps taking polls (owner
decision 2026-11-01); granting members *Standard* is what takes `poll` away.
The forum rows of `/forum/categories/` carry the viewer's `can_post`,
`can_reply`, `can_poll` and `can_attach` (false for guests), folded into the
same SELECT.

**Moderators** (todo 674; `permissions.py`). A `ForumModerator` is a user or a
group, set on the forum's *Moderators* tab. They moderate through the existing
admin, scoped to their forums: the pending and reports queues show only their
forums' rows; the Topic, Post and Report snippets list only those rows and
refuse any other object URL (403); they may view, change, publish, unpublish,
lock and unlock there, never add or delete, and Reject on the pending page
deletes only in their forums. A topic move offers only forums they moderate,
so both ends are theirs. A model permission widens only the views it
satisfies on its own: a moderator who also holds `view_post` everywhere may
list and inspect every post but still edits only their forums', and a
`delete_post` holder keeps the delete view and the full listing. They need admin access (`wagtailadmin.access_admin`)
like any admin user. `GET /forum/categories/` lists each forum's
`moderators` (usernames, then group names) for the "Moderators:" line.

**Passwords** (todo 680). A forum's General tab takes a write-only password
(stored as a Django hash). A signed-in member unlocks it for their session with
`POST /forum/boards/{slug}/unlock/` `{"password": ...}`; the unlock is stored in
the session with their id, so a new session or another account starts locked.
Wrong passwords are counted per member per forum
(`WAGTAILFORUM_FORUM_UNLOCK_MAX_FAILURES` in `WAGTAILFORUM_FORUM_UNLOCK_WINDOW_SECONDS`)
and answer 429 past the limit. While locked, the forum's row on
`/forum/categories/` carries `is_locked: true`, no `last_post_at` and no unread
mark; its topic list is 403 `forum_locked` and its topics are 404; search,
notifications and the digest leave it out. The flat `/forum/boards/` list
leaves a forum out while it is locked for the request (a session or token
unlock includes it).
The mobile app reads `/forum/categories/` and no longer calls `/forum/boards/`;
installed app builds from before the category index still do, so its shape
must not change.
Staff and moderators bypass the password.

A client with no session (the mobile app) keeps a forum unlocked with a token:
the unlock answers `{"unlocked": true, "unlock_token": "..."}` (`unlock_token`
is null when there was nothing to unlock), and the client sends the token back
in an `X-Forum-Unlock` header, comma-separated for several forums (only the
first 20 are read). A token opens its forum only for the member it was made for,
only while the forum keeps the password it was made against, and only for
`WAGTAILFORUM_FORUM_UNLOCK_TOKEN_MAX_AGE_SECONDS`. The server keeps no list of
tokens: changing the password ends every one of them. A bad, expired or foreign
token is ignored, and anonymous requests ignore the header, so their responses
stay publicly cacheable.

**Display settings** (todo 669; the *Display* and *Rules* tabs). `is_closed`
(phpBB "locked"; named so because `is_locked` above already means an
un-unlocked password forum) refuses new topics and replies with 403
`forum_closed`, staff and the forum's moderators exempt; `rules` (plain text)
and `rules_url` (http/https); `icon` (one emoji); `colour` (one of the Canopy
accents `sage`, `pollen`, `bloom`, `orchid`); `image` (a Wagtail image,
`SET_NULL`, served as `image_url`); `topics_per_page` (0 = the default, at
most 100; an explicit `?page_size=` wins); `default_sort` (one of the topic
list's `?sort=` values, applied when the request sends none). All are on the
forum rows of `/forum/categories/`; categories carry `icon` and `colour`.
`theme` (todo 681) is one of `botanical`, `moss`, `terracotta`, `slate` or
blank; the web applies it as a token scope on the forum and thread pages.

**Watch / Track / Mute** (todo 672). `GET|PUT|DELETE
/forum/boards/{slug}/subscription/` `{"level": ...}` stores a member's level on
one forum: `watching` (each new topic notifies, and the member is subscribed to
it so its replies notify too), `watching_first_post` (new topics only),
`tracking` (the row's `unread_count`), `muted` (left out of
`/forum/topics/recent/` and the digest). Forum rows carry `watch_level` and,
for the three counted levels, `unread_count`. The new-topic notification is
the `new_topic` verb, with its own push preference row (push on, no email);
the host fans it out to watchers who may read the forum, minus the author and
blocked pairs, in a fixed number of queries.

**Topic template** (todo 678). The *Posting* tab's plain-text template is on
the forum rows of `/forum/categories/` as `topic_template`; the web composer
prefills an empty body with it, one paragraph per line.

**Pruning** (todo 679). The *Pruning* tab: `prune_enabled`,
`prune_days_since_last_post`, `prune_pinned`, `prune_polls`.
`manage.py prune_forums [--dry-run]` unpublishes (never deletes) each enabled
forum's live topics with no post for that many days, sparing pinned and poll
topics unless the forum says otherwise, with one `[PRUNE]` log line per forum.
The host runs it nightly from `forum-prune-cron`.

## Previews

`Post` previews through Wagtail's built-in `PreviewableMixin` with a
server-rendered template (`admin/post_preview.html`) — deliberately **not**
through a headless-preview library, even in a host (like this repo) whose blog
previews through the SPA via `wagtail_headless_preview`. Three reasons: the
preview pane renders draft StreamField content for moderators with zero
SPA work; the package stays free of an extra dependency; and headless preview
targets Pages, while `Post` is a snippet, so its support there would need
verifying first. Revisit only if moderators need previews in the real SPA
rendering (todo 299 records the costed alternative).

## Mounting the API

```python
# urls.py
urlpatterns = [
    path("api/forum/", include("wagtail_forum.api.urls")),
]
```

Routes: boards, topics (list/detail/create), posts (list/create/edit/delete),
reactions, reports, image upload, profiles (`me` + public), search, delta `sync`,
user mention search, notifications (list/unread-count/mark-read), recent topics,
community experts, block/unblock + blocked-user list, private messaging
(inbox, unread-count, with-user lookup, messages, send, report), and the
landing-page event hero.

### Digest email (opt-in, host-scheduled)

`manage.py send_forum_digest --frequency weekly [--dry-run] [--window-days N]`
emails every member whose `ForumProfile.digest_frequency` is `weekly` (off
by default; `me/` exposes the field) a digest of **new replies on topics
they follow** (their unread `reply` notifications, grouped per topic) and
the **most active public topics they have not read** since the window
began — both filtered like the API (live, unrestricted boards; blocked
authors excluded). A member with nothing new gets no email. The package
sends with Django's mail API from `DEFAULT_FROM_EMAIL`; the templates
`wagtail_forum/email/digest.txt` and `digest.html` are overridable through
normal template resolution. Scheduling is the host's (cron or Celery beat —
the package never imports Celery); `last_digest_sent_at` makes a re-run
inside the window a no-op (it is claimed and committed in one transaction
with each member's send, so a killed run leaves the member due; delivery is
at-least-once), and `--dry-run` reports recipient/due/empty
counts without sending or writing. Links use `EMAIL_SITE_URL` (or the
host's `SITE_URL`) and the manage link points at `DIGEST_SETTINGS_PATH`.

The digest respects quiet hours: a due member whose quiet window covers the
run is skipped and stays due (the summary line counts them as `held=N`).
The host must run the command again after the main run so they get it once
their window ends: `--quiet-hours-only` limits a run to members with quiet
hours on, and running it hourly for the 24 hours after the main run covers
every window. `last_digest_sent_at` keeps those runs from sending twice.

### Direct messages: the inbox contract

`GET conversations/` is an inbox: most recent activity first
(`Conversation.last_message_at`, bumped on every send), each row carrying
`unread_count` (messages from the other side newer than the caller's read
marker — own messages never count) and a `last_message` preview
(`{body, is_mine, created_at}`, body truncated to `MESSAGE_PREVIEW_CHARS`).
`GET conversations/unread-count/` returns `{count}` — the number of
conversations with unread messages, for a badge; a host should throttle it
like `notifications/unread-count/`. `GET conversations/with/<username>/`
resolves the caller's conversation with one user (404 when none exists yet,
the user is unknown, or either side has blocked the other) so a profile's
"Message" action can open the existing thread. `GET conversations/<id>/messages/`
is **newest first** (page older with the cursor; render a page reversed)
and reading any page marks the conversation read for the caller.

The package ships **no authentication and no throttling** by design — see
[Rate limiting](#rate-limiting).

### Wagtail API v2

The page types are deliberately **not** registered with Wagtail API v2 and
declare no `api_fields`. The DRF API above is the sole content contract:
`ForumIndex.intro` is delivered — expanded and nh3-sanitized — inside the
board-list envelope, and `Forum.description` inside each board object.
Declaring `api_fields` would open a second delivery path that serves rich text
in raw DB form (v2 does not run `expand_db_html`) and bypasses the sanitizer.
A host's generic `pages` endpoint still lists the forum pages with base `Page`
fields only; that is the intended exposure.

## Settings

Every setting is read via `wagtail_forum.conf.get_setting(name)`, which looks up
`WAGTAILFORUM_<NAME>` in Django settings and falls back to the package default.
Values are deep-copied on read, so mutating a returned list/dict cannot poison
later reads.

### Host override providers (admin-editable settings)

A host can put some tunables in front of Django settings — for example as a
`wagtail.contrib.settings` model editors change in the admin — without the
package importing the host. Register a callable at `AppConfig.ready()`:

```python
from wagtail_forum.conf import MISSING, register_override_provider

def provide(name):            # name is e.g. "SPAM_MAX_LINKS"
    value = my_store.get(name)
    return MISSING if value is None else value

register_override_provider(provide)
```

`get_setting` consults providers in registration order **before** the
`WAGTAILFORUM_<NAME>` setting; a provider answers `MISSING` (compare by
identity) to decline. Providers run on hot paths and inside requests, so they
must be cheap and must never raise — handle your own outages and answer
`MISSING`. Unknown names still raise `KeyError` before any provider is asked.
The reference implementation is the host's `apps/forum_host/forum_settings.py`
(a memoised, cache-token-invalidated read of a Wagtail generic setting).

### Moderation and trust

| Setting | Default | Purpose |
|---|---|---|
| `WAGTAILFORUM_SPAM_BACKEND` | `"wagtail_forum.spam.heuristic.HeuristicSpamBackend"` | Dotted path to the spam backend (see [Spam backends](#spam-backends)). |
| `WAGTAILFORUM_TRUST_AUTOPUBLISH_LEVEL` | `2` (`TrustLevel.MEMBER`) | Minimum author trust level that publishes without moderation. |
| `WAGTAILFORUM_MODERATION_BYPASS_PERMISSION` | `"wagtail_forum.publish_post"` | Authors who publish without moderation at any trust level: active superusers, plus any author holding this permission (grant it to your forum moderator group). Checked on the **author** at request time, never stored as `trust_level`, and applied to create, edit and DM screening alike. `None` = superusers only. Plain `is_staff` is not enough (todo 423). |
| `WAGTAILFORUM_TRUST_THRESHOLDS` | `{1: 1, 2: 5, 3: 50, 4: 200}` | `trust_level -> minimum visible post_count`. Trust is re-derived in **both** directions, so trust funded by posts later removed as spam is revoked. Keys may be strings (JSON/env-friendly). A level staff set on the profile in the admin (`trust_level_override`) stays in force until it is cleared. |
| `WAGTAILFORUM_SPAM_MAX_LINKS` | `5` | Heuristic backend: max `http(s)://` occurrences before rejection. |
| `WAGTAILFORUM_SPAM_BANNED_WORDS` | `[]` | Heuristic backend: case-insensitive substring blocklist. |
| `WAGTAILFORUM_REPORT_AUTO_HIDE_THRESHOLD` | `3` | Distinct open reports on one post before it is auto-unpublished pending review. |

Trust levels are `TrustLevel` in `wagtail_forum.models.profiles`:
`NEW=0`, `BASIC=1`, `MEMBER=2`, `REGULAR=3`, `LEADER=4`.

#### Mute (one-way) vs block (two-way)

Two member-to-member tools, deliberately different in scope (todo 347):

| | Mute (`UserMute`) | Block (`UserBlock`) |
|---|---|---|
| Direction | one-way — only the muter's view changes | reciprocal — both members stop seeing each other |
| Topics / search / experts rail / notifications | hidden for the muter | hidden for both |
| Posts in a thread, topic detail | `is_muted` flag, client collapses | `is_blocked` flag, client collapses |
| Public profile | `is_muted`, activity emptied for the muter | `is_blocked`, activity emptied |
| Direct messages | **unaffected** (a muted member's messages still arrive) | refused with 403, conversation hidden |
| @mention typeahead | unaffected | excluded both ways |
| Notification fan-out | the muter receives nothing from the muted member | neither side receives anything |
| Moderators | their own mutes are inert (like blocks) | their own blocks are inert |

`POST`/`DELETE /forum/users/{username}/mute/` → `{"muted": bool}` (idempotent;
400 on self, 404 for a missing/inactive user) and `GET /forum/me/mutes/`
(flat list, newest first) mirror the block endpoints; the host mounts them
with the same `60/m` throttles (`mute_create`/`mute_delete`).

#### Pending content (admin page)

The package registers **Pending forum content** under the Wagtail admin
*Reports* menu (`wagtail_forum.admin_views.PendingContentView`, mounted at
`<admin>/forum/pending/`, URL name `wagtail_forum_pending:index`; todo 423).
It lists every post waiting for a moderator (a new topic's opening post, a
held reply, or a held edit to a live post) with its body excerpt, kind,
topic, author and author trust, oldest first. A spam backend that raises
holds the content like a flagged verdict, with the error as the task's
comment (todo 561), so a crashed check is listed the same way. A live post
whose unpublished changes no workflow holds (a moderator's "Save draft", a
cancelled workflow) is not listed: nothing was submitted for a decision. A
live topic's own held edit (an admin retitle the spam check
held) is not listed, because a row shows a post and Approve would publish
topic text the moderator never saw; it stays a draft on the topic's edit
page. **Approve** (a POST to `wagtail_forum_pending:approve`) publishes the
revision the row stands for and, for a new topic, the topic with it, as one
action: the revision the active workflow's task state holds, never a later
draft saved over it, else the latest revision. It never publishes a topic
that was published before. A second
Approve of a decided row returns to the page with an "already decided"
message. **Reject** (`wagtail_forum_pending:reject`, a confirmation page and
a POST) re-checks the row under a lock and deletes a new topic's whole thread
or a held reply, then returns here; a held edit has no Reject, because
deleting would take the live post down. Under a topic that was taken down, a
held reply gets Reject only, and neither an edit to a published post nor a
never-published opening post is listed until the topic is restored (todo
499). The page, Approve and the menu item need `publish` on both
`wagtail_forum.post` and `wagtail_forum.topic` (superusers and the host's
moderator group); Reject also needs `delete` on what it deletes. The
dashboard's "N forum posts awaiting moderation" item counts exactly these
rows (`admin_views.pending_posts`), links here, and shows only to users who
can open this page. Moderators are not pushed or emailed when something is
waiting; the count and this page are the signal.

An edit to a never-published opening post is screened and never published
(todo 579): the author's `PATCH /forum/posts/<id>/` reaches their own pending
opening post, and a "Save draft" of it in the snippet editor is screened the
same way. The spam check runs on the edited body and records its verdict
(held, or approved with nothing published), and the moderator's approval of
the topic stays the gate that publishes the thread, whatever the author's
trust. The first screen of a new topic still publishes clean content.

#### Reported content (admin report)

The package registers **Reported forum content** (formerly "Forum moderation
queue", renamed in todo 423 so it cannot be mistaken for the pending page)
under the Wagtail admin *Reports* menu (`wagtail_forum.admin_views.ModerationQueueView`, mounted via
the `register_admin_urls` hook at `<admin>/forum/reports/moderation-queue/`,
URL name `wagtail_forum_reports:moderation_queue`). It lists reports in the
`open` and `auto_hidden` statuses, oldest first, with the reason, reporter and
their trust level, the reported content's excerpt, and how many open reports
the same target has; it filters by reason/status and exports CSV/XLSX like
any Wagtail report. The menu item and the view are gated on the `Report`
model's own permissions (any of view/change/add/delete on
`wagtail_forum.report` — the same gate as the Report snippet's index and
inspect views), so a moderator group below superuser sees it as long as it
holds those; grant `view_report` + `change_report` to your moderator group,
as `forum_host/bootstrap.py`'s "Forum Moderators" group does. The queue is a
listing only: every row links to the `Report` snippet inspect view, where
actioning/dismissing already lives. Note the read scope: message (DM)
reports show the sender and a body excerpt to anyone who can open the
queue, exactly as the Report snippet listing already does. The inspect view
shows the whole reported message, that one only, to a holder of `view_report`
or `change_report`, and logs each read; a holder of `change_report` can also
remove it there (a confirm page, logged). A removed message keeps its row: the
API answers `[removed by a moderator]` as its `body` to every member, and the
open reports on it become `actioned`. A report's message cannot be changed in
the admin.

### Inline image uploads

Uploads land in a dedicated Wagtail collection, and a post body may only reference
images from that collection **that the author uploaded** — collection membership
alone is not sufficient.

| Setting | Default | Purpose |
|---|---|---|
| `WAGTAILFORUM_IMAGE_ALLOWED_EXTENSIONS` | `["jpg", "jpeg", "png", "gif", "webp"]` | Layer 1: extension allowlist. |
| `WAGTAILFORUM_IMAGE_ALLOWED_MIME_TYPES` | `["image/jpeg", "image/png", "image/gif", "image/webp"]` | Layer 2: declared content-type allowlist. |
| `WAGTAILFORUM_IMAGE_MAX_SIZE_BYTES` | `10485760` (10 MB) | Layer 3: size cap (DoS guard). |
| `WAGTAILFORUM_IMAGE_MAX_PIXELS` | `100000000` | Layer 4: PIL decompression-bomb threshold. |
| `WAGTAILFORUM_IMAGE_MAX_WIDTH` | `5000` | Layer 4: max pixel width. |
| `WAGTAILFORUM_IMAGE_MAX_HEIGHT` | `5000` | Layer 4: max pixel height. |
| `WAGTAILFORUM_IMAGE_COLLECTION_NAME` | `"Forum Images"` | Collection name, created lazily and idempotently under root. |

#### Alt text (M7, per-usage since todo 357)

`POST /forum/images/` accepts an optional **`alt`** multipart part alongside
`image`. It is normalised like a body image's alt (below), and stored on
Wagtail's own `Image.description` field — the upload-time default.

The body block is a Wagtail **`ImageBlock`** (6.3+), not an `ImageChooserBlock`,
so alt belongs to the **usage**:

```json
{"type": "image", "value": {"image": 42, "alt_text": "A monstera leaf", "decorative": false}}
```

The read envelope stays flat and gains `decorative`:
`{id, url, alt, decorative, width, height}`. `alt` is the block's `alt_text`,
falling back to `Image.description` when the usage has none (which is how every
pre-migration body still reads correctly).

Things worth knowing before changing this:

- **Alt is normalised on write** (todos 443 and 554): CRLF and CR become LF,
  NUL (U+0000) and U+FEFF are deleted, the value is stripped, capped at 255
  characters and stripped again, so a stored alt is its own normalisation and
  the composer's `.trim()` round-trips it unchanged. No HTML escape keeps a NUL
  (`&#0;` parses as U+FFFD), and Postgres refuses one in `jsonb` and text
  columns. Every other text value in a post body has NUL deleted too.
- **`alt` never falls back to `title`.** `title` is the upload filename, and
  filename-as-alt is an accessibility anti-pattern — a screen reader announcing
  `IMG_2481.jpg` is worse than announcing nothing. This matches Wagtail's own
  guidance for `default_alt_text`.
- **A blank alt is stored as `decorative: true`, never `alt_text: ""`.**
  `ImageBlock.clean()` rejects "no alt text and not decorative". That `clean()`
  runs only through the admin form's `BlockField` — model `full_clean()` (and
  therefore `save_revision()`) never reaches block validation — so the API
  *could* store the refused pair and mint posts a moderator cannot open in
  `/cms/`. `api/sanitize.py` normalises instead. Blank alt genuinely is a
  decorative declaration.
- **Both value shapes are readable, forever.** Migration `0038` rewrites every
  live body and every Post revision, and `image_block_pk()` still accepts a bare
  `int` — revisions predate the change and a web build deployed before the
  frontend switch still POSTs the old shape. This matters more than it looks:
  `ImageBlock.bulk_to_python` only takes its legacy branch when *every* value in
  a batch is an int, so a lone survivor beside a migrated dict raises inside
  Wagtail's own batching (admin listings, search indexing, ReferenceIndex) while
  the forum's `raw_data`-walking read path stays green.
- **Alt is now searchable.** `Post.search_fields` declares `SearchField("body")`;
  `ImageChooserBlock.get_searchable_content` returned nothing, `ImageBlock`'s
  returns the alt text.
- **There is still no alt PATCH endpoint** on the upload API — but alt is now
  editable by rewriting the post body, since it lives in the block. `alt` remains
  deliberately excluded from the idempotency fingerprint, so a same-key retry
  carrying corrected alt replays the original response rather than 422-ing.

### Reads, caching, and sync

| Setting | Default | Purpose |
|---|---|---|
| `WAGTAILFORUM_VIEW_COUNT_DEDUP_SECONDS` | `900` (15 min) | Window in which repeat topic-detail GETs from the same user/IP count as one view. A `?peek=1` read (a client polling `post_count` for new replies) never counts a view and never writes the read marker below — a poll is not a visit. |
| `WAGTAILFORUM_TOPIC_READ_DEDUP_SECONDS` | `900` (15 min) | Read-marker dedup window. Deliberately **separate** from the view-count window — they gate unrelated concerns and only happen to share a default. |
| `WAGTAILFORUM_FORUM_UNLOCK_MAX_FAILURES` | `5` | Wrong passwords one member may try on one password forum per window before `POST boards/{slug}/unlock/` answers 429 (todo 680). Only a wrong password counts; the right one clears the count. |
| `WAGTAILFORUM_FORUM_UNLOCK_WINDOW_SECONDS` | `900` (15 min) | The window of the count above, from the first wrong password; also the 429's `Retry-After`. |
| `WAGTAILFORUM_FORUM_UNLOCK_TOKEN_MAX_AGE_SECONDS` | `2592000` (30 days) | How long an `unlock_token` from `POST boards/{slug}/unlock/` opens its forum when sent back in `X-Forum-Unlock`. A new password ends every token sooner. |
| `WAGTAILFORUM_PUBLIC_READ_CACHE_SECONDS` | `60` | Shared-cache TTL for **anonymous** board list, topic list, search, recent topics, experts rails, and the event hero only, so a CDN can offload public reads. Authenticated responses are always `private, no-store`. Topic detail and post list are never shared-cached (view counting; moderated-away content must stop serving immediately). Tradeoff: a just-removed topic can linger in the anon-cached *list* for up to this TTL. |
| `WAGTAILFORUM_RECENT_TOPICS_DEFAULT_LIMIT` | `5` | Default row count for `GET topics/recent/` (the landing "Active now" rail) when `?limit=` is omitted. |
| `WAGTAILFORUM_RECENT_TOPICS_MAX_LIMIT` | `20` | Cap on `?limit=` for `GET topics/recent/`. Bounded because each row may resolve a thumbnail rendition. |
| `WAGTAILFORUM_RECENT_TOPICS_THUMBNAILS` | `3` | Max `thumbnail_urls` per row in `GET topics/recent/`: the opening post's pictures in body order, a fill-160x160 crop for an uploaded image and the cached preview image for a link card. |
| `WAGTAILFORUM_RECENT_TOPICS_REPLIERS` | `3` | Max `repliers` per row in `GET topics/recent/`: authors of live replies, most recent first. Members the viewer blocked or muted, and deleted accounts, are left out. |
| `WAGTAILFORUM_RECENT_TOPICS_REPLIER_WINDOW` | `50` | `repliers` is drawn from each topic's newest this-many live replies, not its whole history: an author whose replies are all older than the window is left off the card. |
| `WAGTAILFORUM_LATEST_REPLIES_LIMIT` | `3` | Items in `GET topics/<id>/latest-replies/` (the expanded home activity card). The accepted answer, when shown, counts toward it. |
| `WAGTAILFORUM_LATEST_REPLIES_EXCERPT_CHARS` | `160` | Length of each plain-text reply excerpt in `GET topics/<id>/latest-replies/`. |
| `WAGTAILFORUM_LATEST_REPLIES_PARTICIPANTS` | `5` | Max `participants` (most recent poster first) in `GET topics/<id>/latest-replies/`. |
| `WAGTAILFORUM_EXPERTS_LIMIT` | `4` | Max row count for `GET users/experts/` (the "Community experts" / "Experts online" landing rail). |
| `WAGTAILFORUM_BOARD_CONTRIBUTORS_LIMIT` | `5` | Max row count for `GET boards/<slug>/contributors/` (a forum's "Top contributors": members ranked by live posts in that forum). |
| `WAGTAILFORUM_BOARD_CONTRIBUTORS_CACHE_SECONDS` | `300` | Server-side TTL of each forum's contributor ranking in `GET boards/<slug>/contributors/`, cached through Django's cache as one shared value per forum (its post counts can lag by up to this long). The forum's visibility and password checks still run on every request, and the viewer's blocks and mutes and each member's active state are applied after the cache. `0` turns the cache off. Keys are not scoped to the database: hosts sharing one cache backend need distinct `KEY_PREFIX` values. |
| `WAGTAILFORUM_EXPERTS_MIN_TRUST_LEVEL` | `3` | Minimum trust level to appear in `GET users/experts/`. (3 = TrustLevel.REGULAR) |
| `WAGTAILFORUM_COMMUNITY_STATS_CACHE_SECONDS` | `60` | Server-side TTL of the site-wide counts in `GET community/stats/` (the "Who's online" panel), cached as one shared value for every viewer. The online sample and newest member are built per request and never cached; the response itself is always `private, no-store`. |
| `WAGTAILFORUM_COMMUNITY_ONLINE_SAMPLE` | `5` | Max `online_sample` rows (most recently seen first) in `GET community/stats/`. |
| `WAGTAILFORUM_PRESENCE_TOUCH_THROTTLE_SECONDS` | `300` (5 min) | Max frequency of the `ForumProfile.last_seen` write on an authenticated forum request — cache-gated (`cache.add`), so a burst of requests from one user costs one write, not one per request. |
| `WAGTAILFORUM_PRESENCE_ONLINE_WINDOW_SECONDS` | `900` (15 min) | Freshness `last_seen` must be within for `GET users/experts/`'s `online` field to report `true`. Deliberately separate from the throttle above — same "unrelated concerns, same default coincidentally" reasoning as the dedup pair above. Clamped up to at least the throttle interval (`effective_online_window_seconds`), so setting this narrower degrades safely rather than making an active user blink offline between touches. |
| `WAGTAILFORUM_SEARCH_MAX_TERMS` | `50` | Max whitespace-separated terms `SearchView` passes to the search backend. A many-term query recurses Wagtail's search-query AND-tree construction (one nesting level per term) into a `RecursionError`/500; excess terms are truncated, not rejected with 400. |
| `WAGTAILFORUM_SEARCH_MAX_QUERY_CHARS` | `500` | Max characters of `?q=` `SearchView` will process, applied before the term-count cap. Mirrors `SIMILAR_QUERY_MAX_CHARS` on the semantic-search path. |
| `WAGTAILFORUM_SYNC_TOMBSTONE_RETENTION_DAYS` | `30` | How long `TopicDeletedLog` tombstones are kept. A client that has not synced within this window must do a full resync. See [Management commands](#management-commands). |
| `WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS` | `90` | How long in-app `Notification` rows (the bell) are kept, read or unread; `prune_forum_notifications` deletes older ones. Any value that is not a positive whole number (`None`, `0`, a negative number) keeps them forever. See [Management commands](#management-commands). |
| `WAGTAILFORUM_UNREAD_LAUNCH_AT` | `"2026-07-16T00:00:00Z"` | Last-resort "unread" baseline for a user with no `TopicRead` **and** no `ForumProfile` row. Bounds the initial unread flood to topics active since launch. A real `ForumProfile.read_watermark_at` always wins once one exists. Must be an ISO-8601 datetime **with** a timezone offset; a malformed value raises loudly rather than silently degrading. |
| `WAGTAILFORUM_MENTION_MAX_PER_POST` | `10` | Max distinct `@mentions` resolved per post — bounds parse cost and notification fan-out on a mass-mention post. |
| `WAGTAILFORUM_TOPIC_MAX_TAGS` | `5` | Max tags accepted per topic on create. `taggit` creates a `Tag` row per unseen name, so an unbounded list is a cheap write-amplification vector against the shared tag table. |
| `WAGTAILFORUM_TOPIC_TAG_MAX_LENGTH` | `50` | Max characters per tag (must stay `<=` taggit's `Tag.name` max_length of 100). Tags are normalized on write — trimmed, inner whitespace collapsed, lowercased, de-duplicated — so `?tag=` matches one canonical spelling. |
| `WAGTAILFORUM_TOPIC_IDENTIFICATION_MAX_CANDIDATES` | `3` | Max suggested species in a topic's identification snapshot. See [Identification attachment](#identification-attachment) — the snapshot is caller-supplied, so this bounds how much unverified text one create can park on a topic. |
| `WAGTAILFORUM_TOPIC_IDENTIFICATION_NAME_MAX_LENGTH` | `200` | Max characters per candidate `name` / `scientific_name`. Inner whitespace is collapsed on write, so a "name" of 200 newlines can't pass the length check. |
| `WAGTAILFORUM_TOPIC_IDENTIFICATION_PROVIDER_MAX_LENGTH` | `50` | Max characters for the snapshot's `provider` label. Must stay `<=` the model column's `max_length` (50). |
| `WAGTAILFORUM_BADGE_BOTANIST_NAME` | `"Botanist"` | Display name for `GET me/stats/`'s single badge (the "Your season" landing card's progress bar). |
| `WAGTAILFORUM_BADGE_BOTANIST_THRESHOLD` | `20` | Target count of `identifications_shared` (see [Reads, caching, and sync](#reads-caching-and-sync) `me/stats/`) to complete the Botanist badge. |
| `WAGTAILFORUM_STREAK_LOOKBACK_ROWS` | `400` | Row cap on `ForumActivityDate.streak_for_user`'s scan (~13 months of daily activity) — defense against a pathological case, not a realistic per-user limit. |
| `WAGTAILFORUM_POLL_MIN_OPTIONS` | `2` | Fewest options a poll may have. Blank options are dropped before this check, so a composer sending empty inputs for untouched rows is a normal submission — but one that fills in nothing is rejected. |
| `WAGTAILFORUM_POLL_MAX_OPTIONS` | `10` | Most options a poll may have. A separate, non-configurable ceiling (`MAX_POLL_OPTION_LIST_ITEMS = 100`) rejects an oversized raw list *before* per-item validation, so raising this setting cannot be used to amplify parse cost. |
| `WAGTAILFORUM_POLL_QUESTION_MAX_LENGTH` | `300` | Max characters for a poll question. Inner whitespace is collapsed on write. Must stay `<=` the model column's `max_length` (300). |
| `WAGTAILFORUM_POLL_OPTION_MAX_LENGTH` | `200` | Max characters per poll option. Must stay `<=` the model column's `max_length` (200). |
| `WAGTAILFORUM_ALLOW_EMBED_BLOCKS` | `False` | Enables the `embed` body block (video/oEmbed, see [Embeds](#embeds)). Off: the API refuses the block and reads carry no player URL. The provider allowlist is Wagtail's `WAGTAILEMBEDS_FINDERS`. |
| `WAGTAILFORUM_EMBED_FETCH_TIMEOUT_SECONDS` | `5` | Bound on the author's wait for the one network call embeds make — resolving each provider's oEmbed data at write time. A body's distinct URLs are fetched concurrently inside ONE such window, and it is also the socket timeout `TimeoutOEmbedFinder` puts on the request itself. A slow provider degrades its post to a link card instead of hanging the create. |
| `WAGTAILFORUM_DIGEST_DEFAULT_FREQUENCY` | `"off"` | Digest frequency given to NEW profiles (`off` / `weekly`). Opt-in by default; a member's own choice (`digest_frequency` on `me/`) is never overwritten by this. |
| `WAGTAILFORUM_DIGEST_WINDOW_DAYS` | `7` | Activity window of one digest; a member is due again once their last digest is older than the window minus a day of scheduler jitter. |
| `WAGTAILFORUM_DIGEST_MAX_WATCHED_TOPICS` | `10` | Max "new replies on topics you follow" rows per digest. |
| `WAGTAILFORUM_DIGEST_MAX_TRENDING_TOPICS` | `10` | Max "active topics you have not seen" rows per digest. |
| `WAGTAILFORUM_DIGEST_RUN_LOCK_SECONDS` | `2100` (35 min) | TTL of `send_forum_digest`'s cache run lock. Set it to the hard time limit of whatever runs the command plus a few minutes: a hard-killed run never releases the lock, so this is how long it blocks the next run. A cache outage (`cache.add` answering `None`) sends without the lock, with a warning; the per-member claim still stops a second send. |
| `WAGTAILFORUM_DIGEST_SETTINGS_PATH` | `"/settings"` | Path (under the site origin) the digest's "change or turn it off" link points to. |
| `WAGTAILFORUM_DIGEST_UNSUBSCRIBE` | `None` | Dotted path to a host callable `(user) -> {"url": str, "headers": dict} \| None`. `url` is an absolute, signed unsubscribe page shown in the digest; `headers` (e.g. `List-Unsubscribe`, `List-Unsubscribe-Post`) are added to the message. The package never mints tokens itself. |
| `WAGTAILFORUM_DIGEST_RECIPIENT_FILTER` | `None` | Dotted path to a host callable `() -> Q` over the user model. Set, a member gets a digest only while their account matches it, checked when the run selects recipients and again when it claims each member, so an account switched off mid-run is not mailed. Use it for an account-wide email policy the package cannot know, such as a master "no optional email" switch. |
| `WAGTAILFORUM_AUTHOR_AVATAR_FALLBACK` | `None` | Dotted path to a host callable `(user) -> str \| None`: the URL (absolute or site-relative) of the account's own photo. Asked only for an author whose forum profile has no avatar, so every author object (topics, posts, messages, experts) shows that photo instead of `null`. It runs once per author per row, so it must read fields already loaded on the user and never query. A hook that raises is logged and treated as no photo. |
| `WAGTAILFORUM_VIEW_COUNT_CLIENT_RESOLVER` | `None` | Dotted path to a host callable `(request) -> str` naming an anonymous reader for the topic view-count dedup. `None` keys on `REMOTE_ADDR`, which behind a reverse proxy is the proxy's address, so anonymous views undercount; a host behind one names its trusted client-address resolver here. A hook that raises falls back to `REMOTE_ADDR`. |
| `WAGTAILFORUM_DM_GROUP_MAX_PARTICIPANTS` | `8` | Members per group conversation INCLUDING the creator (todo 350). Creation and `participants/` adds reject beyond it. |
| `WAGTAILFORUM_NOTIFICATION_DEFAULTS` | reply push+email on; mention/quote/solution push on, email off; new_topic, post_approved, post_rejected push on | Per-event `{push, email?}` matrix a member gets until they change a cell (todo 343). Only cells with a delivery path exist (every verb but `new_topic` has an email cell, todo 624; `new_topic` is push-only, todo 672; `post_approved` and `post_rejected`, a moderator's decision on the member's held post, are push-only too and offered only while `WAGTAILFORUM_MODERATION_DECISION_NOTICES` is on; the tray-silent `moderation_decided` push is not a preference). In-app is always on. Stored overrides on `me/profile/` (`notification_preferences`, partial PATCH) win; a cell the host omits falls back to the package default. |
| `WAGTAILFORUM_MODERATION_DECISION_NOTICES` | `False` | Whether the host tells an author about a moderator's decision on their held post. The package sends `moderation_decided` with `moderator=` and `topic_title=` from its pending page either way; a host whose receiver writes `post_approved`/`post_rejected` rows and pushes turns this on, and only then are those two rows offered, resolved and accepted in the preference matrix. |
| `WAGTAILFORUM_EMAIL_SITE_URL` | `None` | Absolute origin for links in package emails; `None` falls back to the host's `SITE_URL`. |
| `WAGTAILFORUM_QUOTES_MAX_PER_POST` | `3` | Distinct posts one body may quote with the structured `post_quote` block (todo 342). |
| `WAGTAILFORUM_QUOTE_MAX_CHARS` | `1000` | Max characters of a `post_quote` block's text; longer is a 400, never silently truncated. The text must also be one piece of the quoted post's own text (`quotes.quote_matches`), else 400. |
| `WAGTAILFORUM_MAX_EMBED_URLS_PER_BODY` | `5` | Distinct embed URLs one body may carry (they resolve concurrently, so this bounds pool pressure per write and iframes per post, not wall time). |
| `WAGTAILFORUM_LINK_PREVIEW_FETCHER` | `None` | Dotted path to the host callable that fetches a linked page's metadata for a `link_preview` card (see [Link previews](#link-previews)). `None` = no cards; links stay links. |
| `WAGTAILFORUM_LINK_PREVIEW_FETCH_TIMEOUT_SECONDS` | `5` | One window for ALL of a body's page fetches at write time (they run concurrently). A fetch still running when it closes leaves that link a link. |
| `WAGTAILFORUM_MAX_LINK_PREVIEWS_PER_BODY` | `5` | Distinct links per body that become cards, counted separately from `MAX_EMBED_URLS_PER_BODY`. Links past it are never fetched and stay links. |
| `WAGTAILFORUM_LINK_PREVIEW_IMAGE_PREFIX` | `"forum/link-previews/"` | Storage prefix of the host's cached preview images. A card serves `image_url` only for a stored name under it with a sha256 stem and a `.jpg`/`.webp` suffix. |

**Thumbnail renditions are made on demand.** `GET topics/recent/` crops each
row's uploaded pictures through Wagtail's `get_rendition()`: the opening image
as `fill-80x80`, `fill-720x400` and `fill-160x160`, and any further pictures in
the stack as `fill-160x160`. The first response to show a new image creates
those renditions inline, so that one response is slower. Wagtail stores each
rendition, and later reads load them all in one batched query
(`prefetch_renditions`). The package does not create them when the post is
published or from a background task, by design: it is a one-time cost per
image, and a task runner would be a new requirement on every host of the
package. Link-card images are the host's cached files and are not renditions.

## Embeds

Forum bodies may carry an `embed` block — a video URL (todo 344). It is
**inert by default**: the block is part of the body schema on every host, but
until `WAGTAILFORUM_ALLOW_EMBED_BLOCKS` is `True` the API refuses it on write
and the read envelope carries no player URL. Which providers are allowed is
Wagtail's own `WAGTAILEMBEDS_FINDERS`; keep that list short — each provider is
an external oEmbed endpoint the write path calls and an iframe host clients
must trust — and register the package's finder class so the provider request
carries a real socket timeout (Wagtail's stock finder has none, and the admin
embed chooser calls it directly, outside the API's own bound):

```python
WAGTAILEMBEDS_FINDERS = [
    {"class": "wagtail_forum.embeds.TimeoutOEmbedFinder", "providers": [youtube, vimeo]},
]
```

```jsonc
// write:  {"type": "embed", "value": "https://youtu.be/dQw4w9WgXcQ"}
// read:   {"type": "embed", "value": {
//   "url": "https://youtu.be/dQw4w9WgXcQ",
//   "provider_name": "YouTube", "title": "…", "thumbnail_url": "https://…",
//   "embed_url": "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ"   // or null
// }}
```

The posture (`wagtail_forum/embeds.py`): the provider is contacted **once, at
write time, under `WAGTAILFORUM_EMBED_FETCH_TIMEOUT_SECONDS`** to fill
Wagtail's `Embed` cache table; **reads never fetch** (they read that table);
and **provider HTML is never delivered** — `embed_url` is derived from the
original URL for providers the package knows how to iframe (YouTube via
`youtube-nocookie.com`, Vimeo), so a web client renders its own sandboxed
iframe and every client can fall back to `thumbnail_url` + `title` + the link.
An unreachable provider, a timeout, or an unknown-but-allowed provider all
degrade to that link card; nothing 500s and nothing is stored beyond the URL.
Unsupported or non-http(s) URLs are 400 on write.

A client does not have to build the block itself. On create, reply and edit,
a `paragraph` whose only text is one URL that the finders accept is stored as
an `embed` block. This happens with or without a `<p>` wrapper, and an
autolinked `<a>` counts too. A link inside other text stays a paragraph. A
URL on its own line between other lines is split out into a paragraph of its
own first (see "A link on its own line is split out first" under
[Link previews](#link-previews), todo 655), so it embeds too. Once
`WAGTAILFORUM_MAX_EMBED_URLS_PER_BODY` distinct URLs have been counted
(explicit embed blocks first), any further link stays a paragraph rather than
failing the post. With `WAGTAILFORUM_ALLOW_EMBED_BLOCKS` off, nothing
converts (todo 421).

## Link previews

A link posted on its own becomes a `link_preview` card (todo 428): a
**snapshot** of the linked page's title, description and site name, taken
once at write time, that replaces the URL for every reader.

```jsonc
// write:  {"type": "paragraph", "value": "https://example.com/some/page"}
//         (or a link_preview block — only its "url" is read)
// stored: {"type": "link_preview", "value": {
//   "url": "https://example.com/some/page", "title": "…", "description": "…",
//   "site_name": "…", "domain": "example.com", "image": ""   // a storage name
// }}
// read:   {"type": "link_preview", "value": {
//   "url": "…", "title": "…", "description": "…", "site_name": "…",
//   "domain": "…", "image_url": "https://<your media>/…" // or null
// }}      // value is null when the stored link is not http(s)
```

The package never fetches anything itself. The host names a callable in
`WAGTAILFORUM_LINK_PREVIEW_FETCHER`, `fetcher(url, *, deadline) -> dict | None`,
answering `{title, description, site_name, domain, image}` or `None` for "no
card". `deadline` is the `time.monotonic()` value at which the package stops
waiting, counted from when it submitted the fetch, not from when a pool thread
picked it up, so a fetcher that budgets its own work finishes inside the
window. Securing the fetch (public addresses only, redirects, size and time
caps) is the host's job. Unset, no new card is made; a card the stored body
already shows is still kept when its post is edited (reuse needs no fetch). The rules (`wagtail_forum/link_previews.py`):

- **Which links.** On create, reply and edit, a `paragraph` whose only text is
  one `http(s)` URL that Django's `URLValidator` (the block's own check)
  accepts and that is not written as `<code>` — after the video conversion above, so a URL the embed
  finders accept is never a card while embeds are on — and any submitted
  `link_preview` block. The first `WAGTAILFORUM_MAX_LINK_PREVIEWS_PER_BODY`
  distinct URLs are fetched concurrently inside one
  `WAGTAILFORUM_LINK_PREVIEW_FETCH_TIMEOUT_SECONDS` window. A link past the
  cap, a fetch that fails, raises, answers `None` or runs past the window, and
  a host with no fetcher all leave the link as a paragraph. A fetch still
  queued when the window closes (the pool was busy) is cancelled, never run.
- **A link on its own line is split out first.** Before the video and card
  conversions, each `paragraph` is read line by line: its top-level `<p>`
  elements, and the lines inside them or at its top level separated by
  `<br>`. A line whose whole text is one card-able `http(s)` URL becomes a
  `paragraph` block of its own, so it can become an embed or a card like a
  link that is the whole post. The runs of other lines between such lines
  stay together as paragraphs, with their markup as written (their first
  block keeps the original block `id`), and a run that is only an empty line
  is dropped. A URL inside a sentence, a list item, `<code>`/`<pre>` or a
  blockquote is never split out, and a paragraph with no such line, or that
  is a single link, is stored exactly as before. So
  `<p>Intro</p><p>https://example.com/a</p><p>Outro</p>` and the mobile
  shape `Intro<br>https://example.com/a<br>Outro` are both stored as
  paragraph, `link_preview`, paragraph. Only a link line that can still
  become a card or an embed is split out: the first
  `MAX_LINK_PREVIEWS_PER_BODY` distinct card URLs and the first
  `MAX_EMBED_URLS_PER_BODY` distinct video URLs, counting the body's own
  cards and embeds first. A repeat or a link past its cap stays a line of
  its paragraph, so a wall of links adds only a handful of blocks and a
  body that saved before the split still saves. The split adds only as many
  blocks as `MAX_BODY_BLOCKS` leaves: a paragraph whose split would go past
  the cap stays whole, its links ordinary lines with no card (todo 657).
  Already-stored posts are not rewritten; one is split the next time it is
  edited and saved. A client resending a split post, whether merged back
  into one paragraph (the web editor) or as `<br>`-joined lines (the mobile
  composer), gets the same body back, its cards reused with no fetch.
  `WAGTAILFORUM_SPAM_MAX_LINKS` defaults to `5` to match the card cap, since
  every card counts as one link.
- **Nothing in a card is the client's word.** A submitted `link_preview`
  block is reduced to its URL. On edit, a URL the stored body already shows as
  a card keeps that stored card (no refetch); every other field comes from the
  fetcher. `image` is kept only if it is a default-storage name of the form
  `<WAGTAILFORUM_LINK_PREVIEW_IMAGE_PREFIX><64 hex chars>.webp` (or `.jpg`),
  so a card can only show an image the host downloaded and re-encoded — never
  a third-party address. A host that caches images writes exactly that shape;
  this project's host names the file by the sha256 of the image's URL, so a
  second post showing the same image reuses the stored file.
- **Reads never fetch.** The card is served from the stored snapshot; a
  stored `url` that is not `http(s)` (a CMS edit or an import) serves as
  `null`. `image_url` is made absolute against the request, like an image
  block's URL.
- **Spam and mentions read the URL, not the card.** The linked page wrote the
  title and description; they are never screened or scanned for `@mentions`.

Bare `http(s)` URLs inside any paragraph are also **auto-linked** on write
(text already inside `<a>` or `<code>` is left alone; trailing sentence
punctuation stays outside the link), so a link in prose is tappable on every
client whether or not the host has a fetcher. The heuristic spam backend
counts such a link — `<a href="X">X</a>` — once.

## Polls

A topic may carry **one** `Poll`, attached at compose time via the topic-create
payload and never edited afterwards — editing a question or an option once
votes exist silently rewrites what those votes meant.

```jsonc
// POST /forum/boards/{slug}/topics/
{
  "title": "…", "slug": "…", "body": [ … ],
  "poll": {
    "question": "Best soil for aroids?",
    "options": ["Peat", "Coir", "Bark"],   // 2–10, blanks dropped, unique
    "closes_at": "2026-08-07T00:00:00Z",   // optional; null = never closes
    "max_choices": 1                       // optional; 1 = single-choice, N = pick up to N
  }
}
```

`max_choices` (todo 349) must be between 1 and the number of non-blank
options; omitted means the classic single-choice poll.

**Vote counts are never stored.** `PollOption` has no counter column; results
are aggregated from `PollVote` rows on every read (`Poll.results()`), which is
one query for the whole poll. There is no writable count anywhere in the API —
a client sending `vote_count` or `total_votes` has those keys ignored.

`POST /forum/topics/{id}/poll/vote/` with `{"option_ids": [N, …]}` (1 to
`max_choices` option ids; `{"option_id": N}` is accepted as the single form)
casts a vote and returns the poll with fresh results. **One submission per
user per poll**: the view takes a per-poll row lock and rejects a second
submission with **409** (the message names the existing choice(s)), *not*
silently replaced or topped up — for single- and multi-choice polls alike.
That is a product decision — see todo 283's Work Log for the reasoning and
todo 349's for why it carried over to multi-choice (results are hidden until
you vote, so a change-vote would let a voter peek and re-decide). The DB
constraint is one row per `(poll, user, option)`. Voting on a closed poll is
also 409; more ids than `max_choices`, a repeated id, or an option belonging
to a different poll is 400 (the whole ballot is refused — nothing partial);
a hidden or restricted topic is 404, like every other forum read.

`my_vote_option_ids` on the poll payload is the **requesting** viewer's own
choice(s), empty when they have not voted — individual votes are never
exposed, only the aggregate. `total_votes` is the number of **voters**, so in
a multi-choice poll the option counts can sum past it.

## Badges

A small engine, not a catalog (todo 348). `Badge` is a Wagtail snippet a host
curates in the CMS (name, slug, description, order, active) with inline
`BadgeRule` rows — `metric >= threshold`, where `metric` is one of the closed
`BadgeMetric` set (`posts`, `solutions_accepted`, `identifications_shared`,
`streak_days`: the four counters `GET me/stats/` shows). A badge with several
rules is earned when **any** one is met; `UserBadge` is unique per
`(user, badge)` so evaluation is idempotent and never revokes.

Evaluation runs at the moment a member qualifies — a post's or topic's first
publish, an accepted answer (`wagtail_forum.badges.award_after_commit`, inside
`transaction.on_commit`) — and lazily on `GET me/stats/` so a member who
qualified before a badge existed is caught up the first time they look.

**The package ships no badge rows.** Seed the default set (first post, first
solution, the Botanist badge migrated onto the engine with the same
`BADGE_BOTANIST_*` settings, 7- and 30-day streaks) with
`manage.py seed_default_badges` — idempotent on `slug` and never edits an
existing badge, so it is safe in a deploy's pre-deploy step; then
`manage.py award_badges --all` once (or `--username <name>`) to backfill
members who already qualify. `GET me/stats/` and `GET users/{username}/`
carry `badges: [{slug, name, description, awarded_at}]` in display order;
the single-badge `badge_name/badge_progress/badge_target` fields on
`me/stats/` are unchanged in shape. **Once the Botanist badge has been seeded,
its `BadgeRule` is the single source of truth**: the progress bar reads that
rule's threshold and the badge row's name, and `WAGTAILFORUM_BADGE_BOTANIST_*`
(and the admin-editable `ForumSettings` override) only seed the row and serve
as the fallback for a host that has not seeded — retune the badge in
Snippets → Badges, not the setting.

## Identification attachment

A topic may carry **one** `ForumIdentificationAttachment` — a snapshot of a
plant-ID result the author attached when composing (audit M6). It is what makes
a help-identify topic answerable without a round trip: the photo and the app's
own suggestions arrive with the question.

**It is a snapshot, not a reference.** No FK into the host's identification
domain, and not a StreamField body block:

- Purging private identification history (GDPR) must never blank out or break
  public forum content.
- A plain model migrates normally; a body block would need a StreamField data
  migration across every stored body.
- It hangs off the *topic*, so it survives the opening post being edited,
  redacted, or replaced.

**Every field is caller-supplied.** This package does not import the host's
identification app, and there is no server-side record to resolve — the composer
sends the snapshot it received and the row records *what the author says the app
told them*. The write bounds above are the defence; a host's UI should label the
card as the author's attached app result, not a verified determination.

Write it by nesting an `identification` object in the topic-create payload:

```json
{
  "title": "Is this a monstera or a philodendron?",
  "slug": "is-this-a-monstera-or-a-philodendron",
  "body": [{"type": "paragraph", "value": "<p>App wasn't sure.</p>"}],
  "identification": {
    "image_id": 42,
    "provider": "plant_id",
    "candidates": [
      {"name": "Swiss cheese plant", "scientific_name": "Monstera deliciosa", "confidence": 0.82}
    ]
  }
}
```

`image_id` is optional and must be an image the caller uploaded into the forum
image collection (`POST /forum/images/`) — the same IDOR rule as avatars and
inline post images. The FK is `SET_NULL`, so a deleted photo leaves the
candidates readable and the card falls back to text-only.

**Read side: topic detail only.** `GET /forum/topics/{id}/` returns
`identification` as `{image, provider, candidates, created_at}` or `null`. The
topic list and both search hit-builders deliberately do **not** carry it — the
card renders above the opening post and nowhere else. The model's
`identification_result_id` is never serialized out: it is an internal
correlation handle pointing into private history.

## Signals

Seven signals are public API for hosts (push notifications, analytics, email,
live updates).
They live in `wagtail_forum.signals`.

| Signal | Fired when | kwargs |
|---|---|---|
| `topic_created` | A topic is published for the **first** time | `sender=Topic`, `topic=<Topic>`, `post=<opening Post or None>` |
| `reply_added` | A non-opening post is published for the **first** time | `sender=Post`, `topic=<Topic>`, `post=<Post>` |
| `moderation_decided` | A create or edit finishes routing (the API workflow), or a moderator decides a row of the admin's pending-content page. Not sent from Wagtail's own workflow UI (approve/reject in the workflow dashboard), nor from a publish or delete in the snippet editor | `sender=type(obj)`, `obj=<Topic or Post>`, `status="published"`, `"pending"` or `"rejected"`. The pending page sends one per Approve (`"published"`) or Reject (`"rejected"`), never for a request that decided nothing, and after the decision commits, unless the host runs with `ATOMIC_REQUESTS=True` (then the request's transaction is still open: defer delivery with `transaction.on_commit`). A `"rejected"` `obj` is the author's Post, already deleted (for a new topic, with its topic): read only what the instance carries (`pk`, `topic_id`, `author`), never refetch it. A receiver should treat a status it does not know as a no-op. The pending page also passes `moderator=<User who decided>` and `topic_title=<str>` (captured before a Reject's delete); the API workflow passes neither, so `moderator` is how a receiver tells a moderator's decision on held content from a routine publish |
| `solution_marked` | A post is accepted as a topic's answer | `sender=Topic`, `topic=<Topic>`, `post=<accepted Post>`, `actor=<User who accepted>` |
| `solution_unmarked` | A topic's accepted answer is cleared: the API unmark, or the answer is unpublished or deleted | `sender=Topic`, `topic_id=<int>` |
| `badge_awarded` | The badge engine grants a badge (todo 348) | `sender=Badge`, `user_id=<int>`, `badge=<Badge>` — already inside `transaction.on_commit`, so a receiver may deliver directly |
| `topics_moved` | The admin's forum delete or change type moves a forum's topics to another forum in one bulk UPDATE (todo 667), so no Topic save signal fires | `sender=Forum`, `source=<Forum>`, `target=<Forum>`, `moves=[(topic_id, old_slug, new_slug), ...]` — inside the move's transaction; a receiver that raises rolls the move back |

```python
from django.dispatch import receiver
from wagtail_forum.signals import reply_added


@receiver(reply_added)
def push_on_reply(sender, topic, post, **kwargs):
    ...
```

Contract notes:

- **First publish only.** A moderator edit-republish does not re-fire
  `topic_created`/`reply_added`.
- **`post` may be `None`** on `topic_created` for an admin-created topic that has
  no opening post yet.
- **`solution_marked` fires on accept only, never on clear**, and not on a
  re-accept of the post that is already the answer — so a receiver may treat it
  as "this answer was newly accepted" without deduplicating. It is fired from
  the API view (inside `transaction.on_commit`) rather than from a model
  signal, because only the request knows the `actor`. `post.author` may be
  `None` if that account was since deleted.
- **`solution_unmarked` fires only when an answer actually cleared**: never
  for an unmark of an unsolved topic, and once per topic. The API unmark sends
  it after commit; the clearing rule (the answer unpublished or deleted) sends
  it inside that write, like the publish signals. It carries an id, not the
  topic: it is for state listeners (the host's live updates), not push.
- **Hosts can also use** `is_first_publish(instance)` (inside a `published`
  receiver: a new object vs an edit), `is_topic_deleting(topic_id)` (inside a
  Post `post_delete` receiver: the whole topic is going) and
  `wagtail_forum.api.views.visible_topics()` (the API's topic-visibility rule
  as a queryset).
- **Fired synchronously inside the publish transaction.** A receiver that hands
  off to async work (Celery, FCM) should wrap it in `transaction.on_commit()`
  itself — and register that hook only after the write it depends on succeeded.
- **Receiver exceptions are swallowed.** Signals are dispatched with
  `send_robust()` and failures are logged to the `wagtail_forum` logger, so
  third-party receiver code cannot abort a publish or corrupt the denormalized
  counters.

## Spam backends

Screening is pluggable. Point `WAGTAILFORUM_SPAM_BACKEND` at any dotted path
resolving to a class with a no-argument constructor and a `check()` method:

```python
from wagtail_forum.spam.base import SpamBackend, SpamResult


class MySpamBackend(SpamBackend):
    def check(self, obj) -> SpamResult:
        # obj is a Topic or a Post.
        text = self.extract_text(obj)   # title + opening-post topic title + body
        if is_bad(text):
            return SpamResult(False, "why it was rejected")
        return SpamResult(True)
```

- `SpamResult(is_clean: bool, reason: str = "")`.
- `extract_text(obj)` flattens title + StreamField body into one string. For an
  opening post it also folds in the topic title — the topic's own workflow is
  never started, so title spam would otherwise publish unscreened.
- A backend that **raises** leaves the content as a draft (fail closed) and still
  fires `moderation_decided` with `status="pending"`.

The shipped default, `HeuristicSpamBackend`, rejects on link count
(`SPAM_MAX_LINKS`) and a case-insensitive word blocklist (`SPAM_BANNED_WORDS`).
Its `check_text()` is split out so a composite backend (e.g. one that also calls
an LLM) can flatten a large body once and screen the same string twice.

## List envelopes

The forum API ships **five** list-collection shapes (`categories/` reuses the
flat shape without `intro`). They are not converging:
each one carries information the cursor envelope cannot express, and the audit
that raised this (M40) asked for one documented contract *or* a documented
divergence. This is the divergence, stated deliberately.

| Endpoint(s) | Envelope | Why not cursor |
|---|---|---|
| topic list, post list, notification list | `{results, next, previous}` (DRF `CursorPagination`) | — this is the default; use it for any new collection. |
| `GET categories/` | `{results}` — flat, no cursor | Categories in `position` order, each with its visible forums nested under `forums` (the `boards/` row shape). A category's `topic_count`, `post_count` and `last_post_at` are summed from those forums at read time; a category with no visible forum is omitted. Same reason as `boards/`: a handful of rows, never paged. |
| `GET boards/` | `{results, intro}` — flat, no cursor | Boards (`forum_type="forum"` rows only — never categories or links) are a handful of rows rendered as one nav tree. `pagination_class = None`; a `next` that is always `null` would imply paging that does not exist. `intro` is the `ForumIndex` welcome copy (expanded + sanitized HTML, `""` when unset) — it belongs to the same screen as the boards and is always fetched with them, so it rides the envelope instead of costing a second round-trip. Media embeds and images are stripped *before* expansion, never after: expanding one would fire Wagtail's untimed oEmbed `requests.get` (or generate a rendition) on this public, CDN-fronted endpoint, and sanitizing only the output would discard the result while still paying for it. |
| `GET search/` | `{topics, posts, topics_has_more, posts_has_more, page}` | **Two** independently-paged result sets in one response. A cursor envelope has one `results`; splitting search into two round-trips would double the query cost of every keystroke. Offset-paged (not keyset) because the ordering is relevance, which a concurrent write reshuffles — so `page` is echoed back and clients dedup by id when appending. |
| `GET sync/` | `{topics, deleted, has_more, next_since, next_since_id}` | A delta poll, not a page. `deleted` carries tombstones (ids to evict) that no `results` list can represent, and the cursor is a compound `(updated_at, id)` the client persists across sessions — DRF's opaque cursor is per-response and not resumable days later. |
| `GET topics/recent/`, `GET users/experts/` | `{results}` — bare, no cursor, no `intro` | Fixed-size landing-rail snapshots (`?limit=`/`RECENT_TOPICS_MAX_LIMIT`, `EXPERTS_LIMIT`), not incrementally paged — there is no `next` page to request, and neither carries a sibling field like `intro` to justify the flat envelope's extra key. |

A host may add sections to these: the plant_id reference host appends a premium
`semantic` array to the search payload (`apps/forum_host/semantic_search.py`).
Additive only — a host must not change a shipped key's meaning.

### Section items are lighter than list items, on purpose

Search items are **not** `TopicListSerializer` / `PostSerializer` payloads, and
enriching them is a non-goal:

- The **post** item is `{id, topic_id, topic_title, topic_slug, board_id,
  board_slug, excerpt}`. `excerpt` is a plain-text slice built from the
  StreamField's `raw_data` (`plain_text_excerpt`), precisely so search does not
  resolve every hit's body. Serializing the full body per hit re-introduces the
  per-post image bulk-fetch that helper exists to avoid — the cost lands on the
  forum's most-hit anonymous, CDN-cached endpoint.
- Neither search item carries an `author`. Search ranks text, and adding one
  would mean joining the whole `author__wagtail_forum_profile__avatar` chain for
  two result sets per query. Clients render the `[deleted]`-style sentinel
  (`web/src/services/forumMappers.ts`).
- Topic items **do** carry `reply_count`, `view_count`, `last_post_at` and
  `is_pinned` — the board-list metadata a result row displays. `is_pinned` is
  there because a pinned topic is pinned wherever it surfaces, not because
  search is pinned-first: search order is relevance, always.

A client that needs the full object follows the id to `topics/<id>/` or
`topics/<id>/posts/`.

### Versioning

These shapes are **not** negotiated per request — every forum view opts out of
DRF request versioning (`api/versioning.py`, one shared mixin). A breaking
response change is therefore a package version bump plus a coordinated client
update, never a new `/v2/` path.

## Error envelope

Every API error path raises a DRF `APIException` (never a hand-built
`Response({"detail": ...})`), so all errors flow through one exception handler
and share a single envelope:

```json
{
  "error": true,
  "message": "Idempotency-Key was already used with a different payload.",
  "code": "unprocessable",
  "status_code": 422,
  "errors": {"body": ["This field is required."]}
}
```

`errors` carries field-level validation errors, or `{"detail": "<message>"}` for
a non-field error; it is absent when the exception has no detail.

`message` is the exception's own text for a single-detail error, and a flattened
`field: text; other.field: text` sentence for field-level validation errors
(nested serializers give dotted paths — `poll.options: Poll options must be
unique.` — and `many=True` children give `field[i].child`). It is always safe to
render verbatim; read `errors` when you need the structure.

**This envelope is host-owned.** Without registering a handler you get bare DRF
responses (`{"detail": ...}`) — a silently different contract. Register the
shipped reference handler:

```python
REST_FRAMEWORK = {
    "EXCEPTION_HANDLER": (
        "wagtail_forum.api.exception_handler.forum_exception_handler"
    ),
}
```

A host may substitute its own compatible handler — the plant_id reference host
uses `apps.core.exceptions.custom_exception_handler`, which emits the identical
core envelope plus an optional `request_id` and a 429 branch for its rate limiter.

## Idempotency

These writes honour an `Idempotency-Key` request header, each under its own
scope: `topic` create, `reply` create, `post` edit, `image` upload, `reaction`
toggle, post `report`, solution mark, group conversation create, conversation
send, direct message send, and message `report`. Other writes (bookmark,
subscription, mute, block, pin, solution unmark) ignore the header; they are
idempotent by effect, so a plain retry repeats nothing. A poll vote ignores it
too: a retried ballot gets 409 (already voted), never a second ballot, but not
the original response. For the keyed writes, a
retry with the same key replays the original response (original status code)
instead of repeating the side effect; reuse with a different body returns
`422`; a same-key twin still in-flight returns `409`. Keys are scoped per
(endpoint, user) and
cached for 24h. See `api/idempotency.py`.

## Rate limiting

The package ships no throttling by design — auth and rate limits are the host's
responsibility. Wrap the API views (see `apps/forum_host/api.py` in the
reference host: `method_decorator(ratelimit(...))` subclasses mounted in place
of `wagtail_forum.api.urls`, with a route-parity test against this package).

Note that host subclassing means package-only tests exercise the *unwrapped*
view class; test new read-view behaviour through your own mount too.

## Search backend

`/search/` delegates to `wagtail.search.backends.get_search_backend()`, so the
quality of forum search is entirely the host's backend choice.

- **PostgreSQL** — with `django.contrib.postgres` in `INSTALLED_APPS`, Wagtail's
  default backend resolves to `PostgresSearchBackend`: real full-text search with
  `ts_rank` ranking and GIN indexes applied by Wagtail's own migrations. No extra
  configuration needed.
- **Elasticsearch / OpenSearch** — configure `WAGTAILSEARCH_BACKENDS` as usual.
- **SQLite or an unknown vendor** — the database fallback degrades to an
  unindexed `icontains` scan over topic titles. Fine for development, not for
  production traffic.

Paging is backend-independent and is described under
[List envelopes](#list-envelopes): each section returns up to `SearchView.PAGE_SIZE`
(20) results per page with an honest `*_has_more` flag, and `?page=` is bounded at
`MAX_PAGE` (50) to cap the SQL OFFSET — so roughly the first 1,000 hits per
section are reachable. (An earlier revision of this section claimed results were
"capped at 50 with no pagination and no `has_more` flag"; that predates the
paging work and was wrong.)

## Management commands

```bash
python manage.py prune_forum_tombstones [--days N]
```

Deletes `TopicDeletedLog` rows older than the retention window
(`WAGTAILFORUM_SYNC_TOMBSTONE_RETENTION_DAYS`, default 30; `--days` overrides).

**This must be scheduled** (cron, Celery beat, or a platform cron service) or the
tombstone table grows unboundedly. Tombstones let delta-sync clients evict
deleted topics without a full resync, so the retention window is also the maximum
time a client may be offline before it needs one.

```bash
python manage.py prune_forum_notifications [--dry-run] [--batch-size N]
```

Deletes in-app `Notification` rows older than
`WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS` (default 90), **read or unread**, in
primary-key batches (`--batch-size`, default 1000) with no outer transaction.
One `[PRUNE]` log line per run. With the setting anything but a positive whole
number (`None`, `0`, negative) it logs that retention is off, deletes nothing
and exits 0. Schedule it nightly like the tombstone prune, or the table grows
with every reply, mention and badge.

## Logging

Everything goes to the `wagtail_forum` logger. Each message opens with a
bracketed token naming the package's own subsystem, so a host's logs can be
grepped by it: `[EMBED]`, `[LINK_PREVIEW]`, `[EMAIL]`, `[SECURITY]`, `[IMAGE]`,
`[MODERATION]`, and `[ERROR]` for a failure with no narrower home. The tokens
are the package's own: a generic one such as `[ERROR]` or `[SECURITY]` may
match a token in a host's vocabulary, but only by coincidence, never because
the package borrowed it. The logger name already says which package wrote the
line, so a host routes or silences the package by that name.

## Internationalization

User- and admin-facing strings are wrapped in `gettext_lazy`: Wagtail admin menu
labels and the search area, model choice labels (trust levels, report reasons and
statuses, reaction types, notification verbs), and every DRF error message raised
by the API.

The package ships an extracted source catalog at
`wagtail_forum/locale/en/LC_MESSAGES/django.po`. To add a language:

```bash
cd <site-packages>/wagtail_forum        # or the package source tree
django-admin makemessages -l de
# translate django.po, then:
django-admin compilemessages -l de
```

The committed `en` catalog is an extraction **snapshot**, not a translation
(every `msgstr` is empty, so English resolves to the msgid either way). Re-run
`makemessages` after adding a translatable string to keep it current.

Compiled `.mo` files are not committed — Django reads the compiled catalog, not
the `.po` — so `compilemessages` must run as part of your build or deploy step.
A build that skips it ships the catalogs **inert**: every locale silently falls
back to the msgid, with no error to notice.

The reference host wires this into its image build (`backend/Dockerfile`), and a
reusing host needs the same two pieces:

1. **`gettext` in the image** — it provides `msgfmt`. `gettext-base` is *not*
   enough; it omits `msgfmt` and `compilemessages` fails with "Can't find
   msgfmt".
2. **`python manage.py compilemessages`** as a build step. It walks the tree
   from the working directory collecting `locale/` dirs, so running it from the
   project root picks up this package's catalog automatically — no
   `LOCALE_PATHS` entry needed. Run it *before* `collectstatic` so the walk does
   not traverse the collected static tree.

Today this compiles only the `en` snapshot, which is a no-op at runtime — the
point is that the pipeline is live, so adding `locale/de/` is the only step
required to get real translations.

Two deliberate omissions:

- **Developer-facing strings are not translated** — logger calls,
  `ImproperlyConfigured` messages, and management-command help text, following
  Django's own convention.
- **Persisted strings are not translated either**, deliberately: the workflow
  and task names (`"Forum moderation"`, `"Spam check"`) are `get_or_create`
  lookup keys, so translating them would create a duplicate workflow row per
  locale; and a `SpamResult.reason` is stored as a Wagtail workflow rejection
  comment, where rendering it in whichever locale happened to be active at
  write time would corrupt the moderation audit trail.
- **`TranslatableMixin` is not applied to Topic/Post.** Forum content is
  user-generated, so it needs *interface* translation, not *content* translation;
  adopting the mixin would add `locale`/`translation_key` fields and a
  `unique_together(translation_key, locale)` constraint interacting with the
  existing slug and opening-post constraints, plus migrations on live tables —
  cost with no current consumer. Note that `ForumIndex` is a Wagtail `Page`
  subclass and therefore *already* carries `locale`/`translation_key`; `Forum`
  rows (boards, since todo 665) do not. Revisit if a host adopts
  wagtail-localize and genuinely needs per-locale topic content.

## Development

```bash
# From the host project (the package is tested inside a host that provides settings)
pytest packages/wagtail_forum apps/forum_host --create-db
```

Use `--create-db`: the suite creates Wagtail pages, and a reused test database
whose page tree was truncated by an earlier `TransactionTestCase` fails with
`Page.DoesNotExist`.

`tests/test_reusability.py` asserts the package never imports the host's `apps.*`
namespace. `tests/test_docs.py` asserts this README documents every setting in
`conf.DEFAULTS` and every public signal — add both when you add either.
