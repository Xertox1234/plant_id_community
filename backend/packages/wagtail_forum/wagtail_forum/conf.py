import copy
from collections.abc import Callable
from typing import Any

from django.conf import settings

DEFAULTS: dict[str, Any] = {
    "SPAM_BACKEND": "wagtail_forum.spam.heuristic.HeuristicSpamBackend",
    "TRUST_AUTOPUBLISH_LEVEL": 2,  # TrustLevel.MEMBER
    # Authors who publish without moderation whatever their trust level
    # (todo 423): superusers, plus any author holding this permission — the
    # forum moderator's own publish right, which a host grants through its
    # moderator group (forum_host/bootstrap.py "Forum Moderators"). Checked
    # on the AUTHOR at request time, never stored as trust_level, so granting
    # or revoking the group takes effect on the next post. None = superusers
    # only. Plain ``is_staff`` alone does not bypass (owner decision).
    "MODERATION_BYPASS_PERMISSION": "wagtail_forum.publish_post",
    # Matches MAX_LINK_PREVIEWS_PER_BODY, so a post can carry all five link
    # cards without the heuristic holding it (todo 655, owner decision
    # 2026-10-17). A host's admin override (forum_host ``spam_max_links``)
    # still wins.
    "SPAM_MAX_LINKS": 5,
    "SPAM_BANNED_WORDS": [],
    "TRUST_THRESHOLDS": {1: 1, 2: 5, 3: 50, 4: 200},  # trust_level -> min post_count
    # Inline-image upload (Spec 2 PR-3). 4-layer validation limits + the
    # forum-scoped Wagtail collection uploads land in; a post body may only
    # reference images in this collection (membership-checked on write — closes
    # the audit-L5 IDOR-by-reference).
    "IMAGE_ALLOWED_EXTENSIONS": ["jpg", "jpeg", "png", "gif", "webp"],
    "IMAGE_ALLOWED_MIME_TYPES": [
        "image/jpeg",
        "image/png",
        "image/gif",
        "image/webp",
    ],
    "IMAGE_MAX_SIZE_BYTES": 10 * 1024 * 1024,  # 10MB — DoS guard
    "IMAGE_MAX_PIXELS": 100_000_000,  # PIL decompression-bomb threshold
    "IMAGE_MAX_WIDTH": 5000,
    "IMAGE_MAX_HEIGHT": 5000,
    "IMAGE_COLLECTION_NAME": "Forum Images",
    # view_count deduplication window (seconds). A topic detail GET from the same
    # user (or anonymous IP) within this window counts as one view, not many.
    "VIEW_COUNT_DEDUP_SECONDS": 15 * 60,  # 15 minutes
    # Shared-cache TTL (seconds) for ANONYMOUS hot public reads — board list,
    # topic list, and search ONLY (audit 2026-07-11 M42). Only applied to
    # anonymous success responses (which sit at the constant anon baseline for
    # every per-user field), so a CDN like Cloudflare can offload read-heavy
    # public traffic. Authenticated responses are always `private, no-store`.
    # Topic detail and post list are deliberately NOT cached (they use
    # PrivateForumReadCacheMixin): topic detail increments view_count per hit,
    # and a moderated-away (unpublished/report-hidden) post must stop serving
    # immediately — there is no CDN purge wired. Accepted tradeoff for the
    # cached list/search endpoints: a just-removed topic can linger in the
    # anon-cached LIST (title + counts, never body) for up to this TTL; the
    # origin is correct on the next cache miss. Short by design.
    "PUBLIC_READ_CACHE_SECONDS": 60,
    # Password forums (todo 680): wrong passwords one member may try on one
    # forum per window before the unlock endpoint answers 429. Only a wrong
    # password counts; a right one clears the count.
    "FORUM_UNLOCK_MAX_FAILURES": 5,
    "FORUM_UNLOCK_WINDOW_SECONDS": 15 * 60,
    # How long an unlock token (the `X-Forum-Unlock` header a cookie-less
    # client sends back, spec 2026-11-17 §7.4) stays valid after the unlock.
    "FORUM_UNLOCK_TOKEN_MAX_AGE_SECONDS": 30 * 24 * 60 * 60,
    # How long tombstone rows (TopicDeletedLog) are retained before pruning.
    # A mobile client that hasn't synced in longer than this window will miss
    # some deletions and should fall back to a full resync.
    "SYNC_TOMBSTONE_RETENTION_DAYS": 30,
    # How long in-app notifications (Notification rows) are kept, read or
    # unread (audit F108, owner decision). prune_forum_notifications deletes
    # older rows. Anything but a positive int (None, 0, a negative number) keeps
    # them forever and the command does nothing.
    "NOTIFICATION_RETENTION_DAYS": 90,
    # Distinct open reports on a single post before it is auto-unpublished
    # pending moderator review (audit 2026-07-11 C1, todo 254).
    "REPORT_AUTO_HIDE_THRESHOLD": 3,
    # Max distinct @mentions resolved per post (todo 253 slice 4, H4) — bounds
    # both parse cost and notification fan-out on a mass-mention post.
    "MENTION_MAX_PER_POST": 10,
    # Fixed launch-day cutover for "unread" (todo 253 slice 5, H10) — the
    # last-resort fallback baseline when a user has no TopicRead row AND no
    # ForumProfile row at all (never opened a topic, never hit /me/profile/,
    # never received a push). Bounds the flood to "unread only for topics
    # active since launch" rather than the entire back-catalog. A real
    # ForumProfile row (created lazily on first qualifying action) always
    # takes priority once one exists — see the read_watermark_at field on
    # wagtail_forum/models/profiles.py's ForumProfile. ISO 8601, parsed once
    # per query via django.utils.dateparse.parse_datetime.
    "UNREAD_LAUNCH_AT": "2026-07-16T00:00:00Z",
    # Read-marker dedup window (seconds) for TopicDetailView.retrieve's
    # TopicRead.mark_read on_commit hook (todo 253 slice 5, H10). Deliberately
    # its OWN setting, not a reuse of VIEW_COUNT_DEDUP_SECONDS above — the two
    # gate unrelated concerns (view-count throttling vs. read-marking dedup)
    # that only happen to share a default; a host tuning one must not
    # silently retune the other.
    "TOPIC_READ_DEDUP_SECONDS": 15 * 60,  # 15 minutes
    # Topic tags (audit M5) — the species/genus/symptom discovery axis beside
    # the primary board taxonomy. Bounded on write so a single create can't
    # spray the shared Tag table: taggit creates a Tag row per unseen name, so
    # an unbounded list is a cheap write-amplification vector.
    "TOPIC_MAX_TAGS": 5,
    "TOPIC_TAG_MAX_LENGTH": 50,  # <= taggit's Tag.name max_length (100)
    # Identification attachment (audit M6) — the plant-ID snapshot a topic may
    # carry. Every field is caller-supplied (see models/identifications.py), so
    # these are the write bounds, not display preferences: they cap how much
    # unverified text one create request can park on a topic.
    "TOPIC_IDENTIFICATION_MAX_CANDIDATES": 3,
    # Matches PlantSpecies.scientific_name's max_length in the host app, which
    # is the longest name a real provider sends.
    "TOPIC_IDENTIFICATION_NAME_MAX_LENGTH": 200,
    # <= the provider column's max_length (models/identifications.py).
    "TOPIC_IDENTIFICATION_PROVIDER_MAX_LENGTH": 50,
    # topics/recent/ ("Active now" rail): default and cap for ?limit=. Capped
    # because each row may resolve a thumbnail rendition.
    "RECENT_TOPICS_DEFAULT_LIMIT": 5,
    "RECENT_TOPICS_MAX_LIMIT": 20,
    # Per row: how many of the opening post's pictures (uploaded images and
    # link-card images) `thumbnail_urls` carries
    # and how many reply authors `repliers` carries (the collapsed home card
    # stacks both).
    "RECENT_TOPICS_THUMBNAILS": 3,
    "RECENT_TOPICS_REPLIERS": 3,
    # `repliers` is drawn from each topic's newest this-many live replies,
    # not its whole history (audit 2026-11-24 F104): a reply older than the
    # window no longer puts its author on the card.
    "RECENT_TOPICS_REPLIER_WINDOW": 50,
    # topics/<id>/latest-replies/ (the expanded home activity card): items
    # shown (the accepted answer counts toward it), excerpt length, and how
    # many participant avatars the card carries.
    "LATEST_REPLIES_LIMIT": 3,
    "LATEST_REPLIES_EXCERPT_CHARS": 160,
    "LATEST_REPLIES_PARTICIPANTS": 5,
    # users/experts/ ("Community experts" rail): row cap and minimum trust.
    "EXPERTS_LIMIT": 4,
    # boards/<slug>/contributors/ (the topic list's "Top contributors"): how
    # many members it returns, and how long each forum's ranking is cached
    # (one shared value per forum; the viewer's blocks and mutes are applied
    # after the cache). 0 = no cache: rank on every request.
    "BOARD_CONTRIBUTORS_LIMIT": 5,
    "BOARD_CONTRIBUTORS_CACHE_SECONDS": 300,
    "EXPERTS_MIN_TRUST_LEVEL": 3,  # TrustLevel.REGULAR
    # community/stats/ ("Who's online" panel): how long the site-wide counts
    # are cached as one shared value, and how many online members it shows.
    "COMMUNITY_STATS_CACHE_SECONDS": 60,
    "COMMUNITY_ONLINE_SAMPLE": 5,
    # Presence (todo 301) — two distinct tunables, deliberately not shared
    # (same reasoning as VIEW_COUNT_DEDUP_SECONDS vs TOPIC_READ_DEDUP_SECONDS
    # above: they gate unrelated concerns that only happen to default close
    # together). PRESENCE_TOUCH_THROTTLE_SECONDS bounds how often a
    # ForumProfile.last_seen UPDATE can fire per user (write-amplification
    # guard, api/presence.py). PRESENCE_ONLINE_WINDOW_SECONDS is the
    # freshness a `last_seen` must be within for ExpertsView to report
    # `online: true`. Read via `effective_online_window_seconds()`
    # (api/presence.py), NOT this raw value directly — it is clamped up to
    # at least the throttle interval there, so setting this narrower than
    # PRESENCE_TOUCH_THROTTLE_SECONDS degrades safely instead of making a
    # continuously-active user blink offline between touches.
    "PRESENCE_TOUCH_THROTTLE_SECONDS": 5 * 60,  # 5 minutes
    "PRESENCE_ONLINE_WINDOW_SECONDS": 15 * 60,  # 15 minutes
    # SearchView bounds (todo 290) — an anonymous many-term query recurses
    # Wagtail's search-query AND-tree construction (one nesting level per
    # term) into a RecursionError/500 before SEARCH_MAX_QUERY_CHARS alone
    # would ever bite; both caps apply, term count first. Truncate rather
    # than 400 — matches the semantic path's existing behaviour
    # (SIMILAR_QUERY_MAX_CHARS) and keeps a pasted-paragraph query usable.
    "SEARCH_MAX_TERMS": 50,
    "SEARCH_MAX_QUERY_CHARS": 500,
    # "Your season" badge (todo 300) — a single badge for now (AC only
    # requires one with visible progress); a multi-badge system is
    # speculative until a second one is actually needed. Threshold is on
    # `identifications_shared` (MeStatsView), an already-populated count —
    # deliberately NOT on raw PlantIdentificationResult, which todo 273
    # established has zero writers.
    "BADGE_BOTANIST_NAME": "Botanist",
    "BADGE_BOTANIST_THRESHOLD": 20,
    # Bounds ForumActivityDate.streak_for_user's ORDER BY ... LIMIT scan.
    # One row per active day, so this is already tiny for any real user
    # (~13 months of daily activity) — pure defense against a pathological
    # case, not a realistic limit.
    "STREAK_LOOKBACK_ROWS": 400,
    # Poll (audit M8) — write bounds on the poll a topic may carry. A poll is
    # created once, at compose time, and never edited, so these bound the whole
    # feature's write surface.
    "POLL_MAX_OPTIONS": 10,
    # A poll needs a real choice; one option is a statement, not a question.
    "POLL_MIN_OPTIONS": 2,
    # <= the matching column max_lengths in models/polls.py.
    "POLL_QUESTION_MAX_LENGTH": 300,
    "POLL_OPTION_MAX_LENGTH": 200,
    # Video/oEmbed blocks (todo 344). Off by default: a reusable package
    # cannot assume a host wants external provider lookups and third-party
    # iframes; the block exists in the schema regardless (blocks.py) but the
    # API refuses it and reads carry no player URL until this is True. The
    # provider allowlist is Wagtail's own WAGTAILEMBEDS_FINDERS.
    "ALLOW_EMBED_BLOCKS": False,
    # Hard bound on the ONE network call embeds make — at write time, while
    # the author waits (wagtail_forum/embeds.py::warm_embed). Wagtail's
    # oEmbed finder has no timeout of its own; a slow provider degrades the
    # post to a link card rather than hanging the create.
    "EMBED_FETCH_TIMEOUT_SECONDS": 5,
    # Distinct embed URLs one body may carry. They are fetched concurrently
    # inside ONE timeout window at write time, so this bounds worker-pool
    # pressure per write (and reader-side iframes per post), not wall time.
    "MAX_EMBED_URLS_PER_BODY": 5,
    # Link preview cards (todo 428). Dotted path to a host callable
    # ``fetcher(url, *, deadline) -> {title, description, site_name, domain,
    # image} | None`` that fetches a page's metadata at write time;
    # ``deadline`` is the ``time.monotonic()`` at which the package stops
    # waiting (the window below, counted from submit). None (the default) = no
    # cards: a link-only paragraph stays an auto-linked paragraph. The
    # package never fetches anything itself; SSRF hardening is the host's.
    "LINK_PREVIEW_FETCHER": None,
    # One window for ALL of a body's page fetches (they run concurrently);
    # a fetch still running when it closes leaves that link a link.
    "LINK_PREVIEW_FETCH_TIMEOUT_SECONDS": 5,
    # Distinct links per body that become cards. Counted separately from
    # MAX_EMBED_URLS_PER_BODY (owner decision, todo 428); links past it are
    # never fetched and stay tappable links.
    "MAX_LINK_PREVIEWS_PER_BODY": 5,
    # Storage prefix of the host's cached preview images. A card serves an
    # image only when its stored name is under this prefix with a sha256
    # stem, so it can never point at a third-party host or another file.
    "LINK_PREVIEW_IMAGE_PREFIX": "forum/link-previews/",
    # Structured post quotes (todo 342): distinct quoted posts per body, and
    # the quoted text's length — the API rejects, never truncates.
    "QUOTES_MAX_PER_POST": 3,
    "QUOTE_MAX_CHARS": 1000,
    # Digest email (todo 340) — an opt-in package feature; the host only
    # schedules `manage.py send_forum_digest` and may override the templates.
    "DIGEST_DEFAULT_FREQUENCY": "off",  # applied to NEW profiles only
    "DIGEST_WINDOW_DAYS": 7,  # activity window per weekly digest
    "DIGEST_MAX_WATCHED_TOPICS": 10,  # "new replies on topics you follow" rows
    "DIGEST_MAX_TRENDING_TOPICS": 10,  # "active topics you have not seen" rows
    "DIGEST_SETTINGS_PATH": "/settings",  # where the email's manage link points
    # TTL (seconds) of `send_forum_digest`'s cache run lock (todo 548). Size
    # it to the host task's hard time limit plus a few minutes: a hard-killed
    # run never releases the lock, so this is how long it blocks the next
    # one. The default is the host's 30-minute DIGEST_TIME_LIMIT + 5 minutes.
    "DIGEST_RUN_LOCK_SECONDS": 35 * 60,
    # Dotted path to a host callable(user) -> {"url": <absolute signed
    # unsubscribe page>, "headers": {<List-Unsubscribe headers>}} or None.
    # Set, the digest shows the link and sends the headers; unset, only the
    # manage link. The host owns token minting and header policy (todo 416).
    "DIGEST_UNSUBSCRIBE": None,
    # Dotted path to a host callable() -> Q over the user model, or None.
    # Set, a member is mailed a digest only while their account matches it,
    # both when the run selects recipients and when it claims each one. The
    # host owns its account-wide email policy, e.g. a master email switch
    # (todo 620); the package never names host user fields.
    "DIGEST_RECIPIENT_FILTER": None,
    # Dotted path to a host callable(user) -> the URL of the account's own
    # photo (absolute or site-relative), or None. Asked only for an author
    # whose forum profile has no avatar, so a member who set a photo on their
    # account is not shown as an initial in the forum. It runs once per
    # author per row: it must read fields already loaded on the user and
    # never query. The package never names host user fields.
    "AUTHOR_AVATAR_FALLBACK": None,
    # Dotted path to a host callable(request) -> str naming an ANONYMOUS
    # reader for the topic view-count dedup (todo 730, audit 2026-11-21
    # L15). None keys on REMOTE_ADDR, which is right with no proxy in front;
    # behind a reverse proxy REMOTE_ADDR is the proxy's address, every
    # anonymous reader shares one key and views undercount, so the host
    # names its own trusted client-address resolver. The package never
    # reads forwarding headers itself: which of them can be trusted is the
    # host's deployment knowledge.
    "VIEW_COUNT_CLIENT_RESOLVER": None,
    "EMAIL_SITE_URL": None,  # absolute origin for email links; None = settings.SITE_URL
    # Per-channel notification preferences (todo 343): the matrix a member
    # gets when they have not chosen otherwise. In-app is always on and is
    # NOT a preference. Only cells with a real delivery path exist (see
    # preferences.NOTIFICATION_MATRIX): email is wired for every event (todo
    # 624; off by default except replies), and
    # the moderation push is a tray-silent client sync with no in-app row,
    # so it is not a preference at all. These defaults ARE the pre-343
    # behaviour, so an existing member with no overrides notices no change.
    # A host may change them without a migration; a member's stored
    # overrides always win.
    # Group DMs (todo 350): members per conversation INCLUDING the creator.
    "DM_GROUP_MAX_PARTICIPANTS": 8,
    # Whether the host tells an author about a moderator's decision on their
    # held post (the ``post_approved``/``post_rejected`` verbs). The package
    # only signals the decision (``moderation_decided`` with ``moderator=``);
    # a host that writes those rows and pushes turns this on, and only then
    # are the two rows offered in the preference matrix, so no other host
    # shows a toggle nothing obeys.
    "MODERATION_DECISION_NOTICES": False,
    "NOTIFICATION_DEFAULTS": {
        "reply": {"push": True, "email": True},
        # Important-event email (todo 624): off until the member turns it
        # on, so nobody is silently subscribed to new mail.
        "mention": {"push": True, "email": False},
        "quote": {"push": True, "email": False},
        "solution": {"push": True, "email": False},
        # Todo 672: push on; no email arm (owner decision 2026-11-01).
        "new_topic": {"push": True},
        # A moderator's decision on the member's held post (2026-12-15).
        "post_approved": {"push": True},
        "post_rejected": {"push": True},
    },
}


# Sentinel an override provider returns for "no opinion on this name" — distinct
# from None, which is a legitimate value for some settings (and the DB-blank
# marker on the host side). Compare by identity.
MISSING = object()

# Host-registered override providers, consulted in registration order BEFORE
# the ``WAGTAILFORUM_<NAME>`` Django setting (Wagtail quick wins, item 1). This
# is how a host exposes tunables as admin-editable Wagtail settings without the
# package importing the host: the package owns the lookup order, the host owns
# the storage. A provider is ``provider(name) -> value | MISSING``; it must be
# cheap and must not raise (a DB-backed one handles its own outages and
# answers MISSING). Registration lives here rather than in Django settings so
# the hook is explicit and testable (``test_conf``), and so an unregistered
# host is byte-for-byte the pre-hook behaviour.
_override_providers: list[Callable[[str], Any]] = []


def register_override_provider(provider):
    """Consult ``provider(name)`` before the Django setting. Idempotent."""
    if provider not in _override_providers:
        _override_providers.append(provider)


def unregister_override_provider(provider):
    """Stop consulting ``provider``; unknown providers are ignored."""
    try:
        _override_providers.remove(provider)
    except ValueError:
        pass


def get_setting(name):
    """Resolve a tunable: host override provider, then the
    ``WAGTAILFORUM_<name>`` Django setting, then the package default.

    Unknown names raise ``KeyError`` before any provider is consulted, so a
    typo can never be masked by a provider that answers anything."""
    default = DEFAULTS[name]
    for provider in _override_providers:
        value = provider(name)
        if value is not MISSING:
            return copy.deepcopy(value)
    # deepcopy so a caller that mutates a returned list/dict (e.g. the empty
    # SPAM_BANNED_WORDS default) can't poison the shared DEFAULTS for later reads.
    value = getattr(settings, f"WAGTAILFORUM_{name}", default)
    return copy.deepcopy(value)
