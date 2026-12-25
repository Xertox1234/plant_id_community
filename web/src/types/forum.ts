/**
 * Forum Entity Types
 */

import type { StreamFieldBlock as BlogStreamFieldBlock } from './blog';
import type { ThreadEvent } from './events';

/** A forum body block as SENT to the API (an image references the wagtail id). */
export type ForumBodyWriteBlock =
  | { type: 'paragraph'; value: string }
  | { type: 'quote'; value: string }
  /** A quote of a specific post (todo 342): the quoted post id + plain text.
   * The server validates the id (visible, not block-paired), caps distinct
   * quoted posts per body and the text length (QUOTE_MAX_CHARS, 1000) — none
   * of that is re-checked by the client; a 400 surfaces as the reply error. */
  | { type: 'post_quote'; value: { post: number; text: string } }
  /** An inline image (todo 357). Wagtail's `ImageBlock`: the wagtail image id
   * plus the PER-USAGE accessibility pair. A blank `alt_text` must ship with
   * `decorative: true` — the server normalises it anyway, but sending the pair
   * `ImageBlock.clean()` refuses would make the post un-editable in the CMS. */
  | {
      type: 'image';
      value: { image: number; alt_text: string; decorative: boolean };
    }
  | { type: 'embed'; value: string };

/**
 * A forum (the backend's `forum_type="forum"` row): holds topics. The
 * `/forum/boards/` endpoint calls these "boards". Named `Forum` since todo 665;
 * `Category` is now the real category a forum sits under.
 */
export interface Forum {
  id: string;
  name: string;
  slug: string;
  description?: string;
  icon?: string;
  thread_count?: number;
  post_count?: number;
  created_at: string;
  /** ISO timestamp of the newest live topic's activity; null when nobody has posted. */
  last_post_at?: string | null;
  children?: Forum[];
  /** Any topic the signed-in viewer has not read (todo 671). Only on rows of
   * `GET categories/`; false for anonymous viewers. */
  has_unread?: boolean;
  /** Names on the row's "Moderators:" line, users then groups (todo 674).
   * Only on rows of `GET categories/`. */
  moderators?: string[];
  /** A password forum this session has not unlocked (todo 680). */
  is_locked?: boolean;
  /** Plain text prefilled into an empty new-topic composer, one paragraph
   * per line (todo 678). Only on rows of `GET categories/`. */
  topic_template?: string;
  // The rest are only on rows of `GET categories/` too.
  /** Closed to new topics and replies (todo 669); staff and its moderators
   * may still post, which `capabilities` already reflects. */
  is_closed?: boolean;
  /** Plain-text rules, one paragraph per line, and an optional link (todo 669). */
  rules?: string;
  rules_url?: string;
  /** A Canopy accent name (todo 669); '' = none. */
  colour?: ForumColour | '';
  /** The forum's image (todo 669), an absolute URL, or null. */
  image_url?: string | null;
  /** The order the topic list opens in (todo 669); '' = latest activity. */
  default_sort?: string;
  /** One of the fixed themes (todo 681); '' = the site's own tokens. */
  theme?: ForumTheme | '';
  /** What the viewer may do here (todo 677). */
  capabilities?: ForumCapabilities;
  /** The viewer's watch level (todo 672); null = none set. */
  watch_level?: ForumWatchLevel | null;
  /** Unread topics, only when the viewer tracks or watches the forum (todo 672). */
  unread_count?: number | null;
}

/** The Canopy accents a forum or category may use (todo 669). */
export type ForumColour = 'sage' | 'pollen' | 'bloom' | 'orchid';

/** The per-forum themes (todo 681). */
export type ForumTheme = 'botanical' | 'moss' | 'terracotta' | 'slate';

/** Per-forum watch levels (todo 672; Discourse's four). */
export type ForumWatchLevel = 'watching' | 'watching_first_post' | 'tracking' | 'muted';

/** The viewer's write capabilities on one forum (todo 677). */
export interface ForumCapabilities {
  can_post: boolean;
  can_reply: boolean;
  can_poll: boolean;
  can_attach: boolean;
}

/**
 * A link row (todo 670; phpBB's link forum): a row under a category that
 * sends the reader to `link_url`. A tracked link is followed through the
 * backend's counting redirect, and `click_count` is its count (null when
 * untracked).
 */
export interface ForumLink {
  id: string;
  name: string;
  slug: string;
  description?: string;
  link_url: string;
  track_clicks: boolean;
  click_count: number | null;
}

/**
 * A forum category (todo 665): a header row on the forum index that holds
 * forums, never topics. Counts and `last_post_at` are summed by the backend
 * from the forums the viewer may see (`GET categories/`).
 */
export interface Category {
  id: string;
  name: string;
  slug: string;
  description?: string;
  thread_count: number;
  post_count: number;
  last_post_at: string | null;
  forums: Forum[];
  /** Link rows (todo 670). Optional: a backend before 670 sends none. */
  links?: ForumLink[];
  /** Any of its forums has an unread topic (todo 671). */
  has_unread?: boolean;
  /** The header's emoji and Canopy accent (todo 669); '' = none. */
  icon?: string;
  colour?: ForumColour | '';
}

/**
 * The forum home payload — boards plus the `ForumIndex` welcome copy the CMS
 * owns. One backend response (`GET boards/`), because both render on the same
 * screen and always change together (todo 278 L2).
 */
export interface ForumIndexPayload {
  forums: Forum[];
  /** Sanitized HTML from the CMS; `''` when no intro is set. */
  intro: string;
}

/**
 * Forum author — the unified object every topic/post/notification-actor payload
 * shares (backend serialize_forum_author, todo 257 H26/M41). A deleted author is
 * the `[deleted]` sentinel object, never null. `trust_level` is the backend
 * ForumProfile integer enum (0=New … 4=Leader) or null when the author has no
 * profile; `avatar` is an absolute image URL or null.
 */
export interface ForumAuthor {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
}

/**
 * One suggested species inside an attached identification snapshot (audit M6).
 * `confidence` is 0–1, not a percentage.
 */
export interface IdentificationCandidate {
  name: string;
  scientific_name?: string;
  confidence: number;
}

/**
 * The plant-ID snapshot a topic carries (audit M6) — detail payload ONLY.
 *
 * Author-supplied, not a verified determination: the backend records what the
 * app suggested to the person who posted, so the card must be labelled as such
 * and never presented as an authoritative ID. `image` is null when the photo
 * was never attached or has since been deleted (the FK is SET_NULL) — the card
 * falls back to text-only rather than disappearing.
 */
export interface ThreadIdentification {
  image: {
    id: number;
    url: string;
    alt: string;
    width: number;
    height: number;
  } | null;
  provider: string;
  candidates: IdentificationCandidate[];
  created_at: string;
}

/** One choice in a thread's poll, with its server-aggregated count. */
export interface ThreadPollOption {
  id: number;
  text: string;
  order: number;
  /**
   * Aggregated server-side from vote rows on every read. There is no stored
   * counter and no writable path to this number — render it, never derive or
   * submit it.
   */
  vote_count: number;
}

/**
 * A thread's poll (audit M8; multi-choice since todo 349).
 *
 * One submission per user per poll. A second submission is REJECTED (409),
 * not replaced or topped up — so `my_vote_option_ids`, once non-empty, is
 * final for this viewer and the vote controls should read as decided.
 */
export interface ThreadPoll {
  id: number;
  question: string;
  /** ISO datetime, or null when the poll never closes. */
  closes_at: string | null;
  is_closed: boolean;
  /** 1 = single-choice; N = a voter may pick up to N options in one ballot. */
  max_choices: number;
  options: ThreadPollOption[];
  /**
   * People who answered (distinct voters), not vote rows — in a multi-choice
   * poll the per-option counts can sum past this.
   */
  total_votes: number;
  /**
   * THIS viewer's own choice(s); empty when they have not voted (and always
   * empty for anonymous). Never anyone else's — only the aggregate is public.
   */
  my_vote_option_ids: number[];
}

/**
 * Forum thread
 */
export interface Thread {
  id: string;
  title: string;
  slug: string;
  excerpt?: string;
  category: Forum;
  author: ForumAuthor;
  created_at: string;
  updated_at?: string;
  last_activity_at: string;
  post_count?: number;
  view_count?: number;
  is_pinned?: boolean;
  is_locked?: boolean;
  is_active?: boolean;
  is_subscribed?: boolean;
  /** Save-for-later, distinct from is_subscribed's notify-me intent (todo 283 / M2). */
  is_bookmarked?: boolean;
  /**
   * The topic's poll with server-computed results (audit M8), or null when it
   * has none. Populated on thread DETAIL only. Every count here is aggregated
   * server-side from vote rows — the client renders them, never computes or
   * submits them.
   */
  poll?: ThreadPoll | null;
  is_unread?: boolean;
  /** Secondary discovery taxonomy beside the board (audit M5). Normalized lowercase. */
  tags?: string[];
  /**
   * Accepted-answer state (audit H6). `is_solved` drives the Solved badge on
   * both the list and the thread; `solved_post_id` is the id of the accepted
   * post so the thread can highlight it. The backend clears both when the
   * accepted post stops being visible, so a true `is_solved` always points at
   * a readable post.
   */
  is_solved?: boolean;
  solved_post_id?: number | null;
  /** Detail-only: whether the CURRENT viewer may accept/clear an answer here. */
  can_mark_solution?: boolean;
  /**
   * Detail-only: the plant-ID snapshot attached at compose time (audit M6).
   * Absent on list/search payloads by design — the card renders above the
   * opening post and nowhere else.
   */
  identification?: ThreadIdentification | null;
  /** The event the thread was started for. Detail only: null everywhere else. */
  event: ThreadEvent | null;
  /**
   * Detail only: whether the answer was surely made for a signed-in member. False
   * for a guest, and for a member too once the author's account is deleted.
   */
  for_member?: boolean;
}

/**
 * Forum post
 */
export interface Post {
  id: string;
  thread: string;
  // Same unified ForumAuthor object as Thread.author (todo 257 H26): username,
  // display_name, avatar, and the ForumProfile integer trust_level.
  author: ForumAuthor;
  content_raw: string;
  content_html?: string;
  content_format?: string;
  /** StreamField body blocks from wagtail_forum; rendered by StreamFieldRenderer. */
  body?: BlogStreamFieldBlock[];
  /**
   * Set only on search-result posts (from mapSearchPostToPost).
   * The topic title is carried so SearchPage can render a link without a PostCard.
   */
  topic_title?: string;
  /** Search-result-only link identity (mapSearchPostToPost). */
  topic_slug?: string;
  board_id?: number;
  board_slug?: string;
  created_at: string;
  updated_at?: string;
  edited_at?: string;
  edited_by?: {
    username: string;
    display_name?: string;
  };
  is_edited?: boolean;
  is_first_post?: boolean;
  is_active?: boolean;
  reaction_counts?: Record<string, number>;
  /** Reaction types the current user has active on this post (M23); [] when
   * logged out. Drives the reaction buttons' aria-pressed / pressed styling. */
  reacted?: string[];
  /** Permission flags from the backend (wagtail_forum PostSerializer). */
  can_edit?: boolean;
  can_delete?: boolean;
  can_report?: boolean;
  /** Whether the viewer has blocked this post's author (todo 284/M9). The
   * row is delivered in full (server doesn't redact) — PostCard collapses
   * it client-side with a local reveal toggle. */
  is_blocked?: boolean;
  /** Whether the viewer may block this post's author — false for their own
   * posts and for anonymous viewers. */
  can_block?: boolean;
  /** Whether the viewer has MUTED this author (todo 347) — one-directional,
   * content-only. Same COLLAPSE contract as is_blocked, its own flag. */
  is_muted?: boolean;
  /** Whether the viewer may mute this user — false for themselves/anonymous. */
  can_mute?: boolean;
}

export interface LinkPreview {
  url: string;
  title: string;
  description: string;
  image_url: string | null;
  site_name: string;
  domain: string;
  available: boolean;
}

/**
 * Paginated list response
 */
export interface PaginatedResponse<T> {
  items: T[];
  meta: {
    count: number;
    next?: string | null;
    previous?: string | null;
  };
}

/**
 * Update post input. `body` is the WRITE block list, built from the composer's
 * TipTap document by `docToBodyBlocks` (todo 526); the service sends it as is.
 */
export interface UpdatePostInput {
  body: ForumBodyWriteBlock[];
}

/**
 * The write shape of an identification snapshot (audit M6). Distinct from the
 * read shape `ThreadIdentification`: the request carries a bare `image_id` the
 * caller already uploaded via `uploadPostImage`, while the response carries the
 * resolved rendition object.
 */
export interface CreateIdentificationInput {
  image_id?: number | null;
  provider?: string;
  candidates: IdentificationCandidate[];
}

/**
 * The write shape of a poll (audit M8). Creation only — polls are attached at
 * compose time and never edited, since changing a question or an option after
 * votes exist silently rewrites what those votes meant.
 *
 * Note the absence of any count field, which is the point: results are
 * aggregated server-side from vote rows, so there is nothing here a caller
 * could use to seed them.
 */
export interface CreatePollInput {
  question: string;
  /** 2–10 after blanks are dropped; must be unique case-insensitively. */
  options: string[];
  /** ISO datetime in the future, or omitted for a poll that never closes. */
  closes_at?: string | null;
  /**
   * How many options one voter may pick (todo 349). Omitted = 1, the
   * single-choice poll; must not exceed the number of non-blank options.
   */
  max_choices?: number;
}

/** Create-topic input (POST /boards/{slug}/topics/). `body`: see UpdatePostInput. */
export interface CreateTopicInput {
  boardSlug: string;
  title: string;
  body: ForumBodyWriteBlock[];
  /** Optional secondary taxonomy (audit M5). Server normalizes + bounds them. */
  tags?: string[];
  /**
   * Optional plant-ID snapshot to attach (audit M6) — the "Ask the community"
   * flow. The server bounds candidate count/length and requires `image_id` to
   * be an image THIS user uploaded to the forum collection.
   */
  identification?: CreateIdentificationInput | null;
  /** Optional poll to attach (audit M8). Server bounds and normalizes it. */
  poll?: CreatePollInput | null;
}

/** Create-reply input (POST /topics/{id}/posts/). `body`: see UpdatePostInput. */
export interface CreateReplyInput {
  thread: number;
  body: ForumBodyWriteBlock[];
}

/** Thin create-topic response — the topic may be pending moderation. */
export interface CreateTopicResult {
  id: string;
  slug: string;
  status: 'published' | 'pending';
}

/** Thin create-reply response — the reply may be pending moderation. */
export interface CreateReplyResult {
  id: string;
  status: 'published' | 'pending';
}

/** Edit response — the (currently-live) post plus its moderation outcome. */
export interface EditPostResult {
  post: Post;
  status: 'published' | 'pending';
}

/**
 * Search forum options
 */
export interface SearchForumOptions {
  q: string;
  /** Board slug — sent to the backend as ?board= */
  category?: string;
  /** 1-based page; only sent to the backend when > 1. */
  page?: number;
  /** Cancels the in-flight request when aborted (e.g. a superseding query). */
  signal?: AbortSignal;
}

export interface SearchForumResponse {
  query: string;
  threads: Thread[];
  posts: Post[];
  /** Length of THIS response's threads/posts (per page), not a grand total. */
  total_threads: number;
  total_posts: number;
  /** Whether a further page of thread/post results exists. */
  has_more_threads: boolean;
  has_more_posts: boolean;
}

// ---------------------------------------------------------------------------
// RAG plant-care answers (todo 289 / M13) — POST /forum/care/ask/
// ---------------------------------------------------------------------------

export type PlantCareReferralReason = 'ingestion' | 'chemical_dosing';

interface PlantCareSourceBase {
  /** 1-based; matches the `[n]` markers inside `answer`. */
  n: number;
  title: string;
  /** ISO date (blog: YYYY-MM-DD) or datetime (topic). */
  date: string;
  snippet: string;
}

export interface PlantCareBlogSource extends PlantCareSourceBase {
  kind: 'blog';
  slug: string;
  /** `block-N` on the article, or null once the index drifted after an edit. */
  anchor: string | null;
}

export interface PlantCareTopicSource extends PlantCareSourceBase {
  kind: 'topic';
  topic_id: number;
  topic_slug: string;
  board_id: number;
  board_slug: string;
}

export type PlantCareSource = PlantCareBlogSource | PlantCareTopicSource;

/**
 * Status-discriminated 200 envelope. "No information" and a blocked question
 * are RESULTS, not errors; only `answered` carries an `answer_id` (and is the
 * only status that can be reported).
 */
export type PlantCareAnswer =
  | {
      status: 'answered';
      answer_id: number;
      answer: string;
      citations: number[];
      sources: PlantCareSource[];
      disclaimer: string;
    }
  | {
      status: 'passages_only';
      answer_id: null;
      sources: PlantCareSource[];
      disclaimer: string;
    }
  | { status: 'no_information'; answer_id: null; sources: [] }
  | {
      status: 'referral';
      answer_id: null;
      referral: { reason: PlantCareReferralReason; message: string };
    };

/**
 * GET /forum/topics/{id}/summary/ (todo 414; backend apps/forum_host/summary.py).
 * Status-discriminated: `pending` (HTTP 202) means a background task is
 * generating it — poll; `too_short` is a result (fewer than 3 live posts).
 */
export type TopicSummary =
  | { status: 'ready'; summary: string; post_count: number; generated_at: string }
  | { status: 'pending' }
  | { status: 'too_short'; post_count: number };

/** Result of toggling a reaction on a post (backend toggle endpoint). */
export interface ReactionToggleResult {
  /** Map of reaction_type -> count, e.g. { like: 5, love: 2 } */
  reaction_counts: Record<string, number>;
  /** Whether the current user now has this reaction active on the post. */
  reacted: boolean;
}

/** A public forum profile (GET /forum/users/{username}/, todo 257 H7). */
export interface ForumUserProfile {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
  bio: string;
  signature: string;
  /** Lifetime denormalized post count — not the length of recent_posts. */
  post_count: number;
  joined_at: string | null;
  recent_topics: {
    id: number;
    slug: string;
    title: string;
    board_id: number;
    board_slug: string;
    reply_count: number;
    created_at: string;
  }[];
  recent_posts: {
    id: number;
    topic_id: number;
    topic_slug: string;
    topic_title: string;
    board_id: number;
    board_slug: string;
    created_at: string;
  }[];
  /** Whether the viewer has blocked this profile's user (todo 284/M9).
   * recent_topics/recent_posts are still returned in full when true — the
   * page renders its own blocked notice, not a server-side redaction. */
  is_blocked?: boolean;
  /** Whether the viewer may block this user — false for their own profile
   * and for anonymous viewers. */
  can_block?: boolean;
  /** Earned badges in display order (todo 348) — public identity, shown
   * even to a viewer who blocked or muted this member. */
  badges?: ForumBadge[];
  /** Whether the viewer has MUTED this author (todo 347) — one-directional,
   * content-only. Same COLLAPSE contract as is_blocked, its own flag. */
  is_muted?: boolean;
  /** Whether the viewer may mute this user — false for themselves/anonymous. */
  can_mute?: boolean;
}

/** GET me/blocks/ row (todo 284/M9) — a member the viewer has blocked. */
export interface BlockedUser {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
  title: string;
  blocked_at: string;
}

/** GET me/mutes/ row (todo 347) — a member the viewer has muted. */
export interface MutedUser {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
  title: string;
  muted_at: string;
}

/** An earned badge from the CMS-curated engine (todo 348). */
export interface ForumBadge {
  slug: string;
  name: string;
  description: string;
  awarded_at: string;
}

/** GET me/stats/ — all-time counts ("Your season" cards, todo 300). */
export interface ForumMyStats {
  posts: number;
  solutions_accepted: number;
  identifications_shared: number;
  streak_days: number;
  badge_name: string;
  badge_progress: number;
  badge_target: number;
  /** Earned badges in display order (todo 348). */
  badges: ForumBadge[];
}

/** Digest email cadence (todo 340) — mirrors the backend `DigestFrequency`
 * choices on `ForumProfile`. Opt-in: `'off'` is the default. */
export type DigestFrequency = 'off' | 'weekly';

/** Notification events a member can tune per channel (todo 343) — mirrors
 * the backend verb set. In-app notifications are always on and are NOT a
 * preference; only the two opt-in channels below are. */
export type NotificationVerb =
  'reply' | 'mention' | 'quote' | 'solution' | 'new_topic' | 'post_approved' | 'post_rejected';

/** The opt-in delivery channels (todo 343). */
export type NotificationChannel = 'push' | 'email';

/** `notification_preferences` on GET me/profile/ — resolved, and holding ONLY
 * the cells that have a delivery path: `push` for every verb, `email` for
 * `reply` alone today. The KEYS of the object tell the client which cells
 * exist; a cell that is present is always a boolean (the client never
 * supplies defaults), a cell that is absent has no channel to switch. */
export type NotificationPreferences = Partial<
  Record<NotificationVerb, Partial<Record<NotificationChannel, boolean>>>
>;

/** `notification_preferences` on PATCH me/profile/ — a PARTIAL matrix. Only
 * the cells present are merged into the stored overrides; the response
 * carries the resolved matrix again. Unknown verbs/channels, non-boolean
 * values, or a cell the resolved matrix does not contain ("Email is not
 * available for mention.") are a 400. */
export type NotificationPreferencesPatch = Partial<
  Record<NotificationVerb, Partial<Record<NotificationChannel, boolean>>>
>;

/**
 * GET/PATCH me/profile/ — the caller's OWN forum profile (auth-only).
 *
 * `avatar` is the ready-to-render absolute URL (or null). The write side
 * takes `avatar_id` and `fcm_token` instead, both write-only on the
 * serializer, so neither ever appears in a response. `title`, `trust_level`
 * and `post_count` are read-only.
 */
export interface ForumMyProfile {
  display_name: string;
  bio: string;
  signature: string;
  title: string;
  trust_level: number;
  post_count: number;
  /** v1: static `{can_react, can_reply, can_create_topic}`, all true. */
  capabilities: Record<string, boolean>;
  avatar: string | null;
  /** Weekly digest email preference (todo 340). */
  digest_frequency: DigestFrequency;
  /** Per-channel notification preferences (todo 343). Optional because web
   * and backend deploy on separate pipelines: a web build can run against a
   * backend that does not send the field yet, and the settings page must
   * degrade to "not available" rather than crash on it. */
  notification_preferences?: NotificationPreferences;
  /** Quiet hours (todo 624): opt-in; pushes and emails inside the window
   * wait until it ends. Optional for the same deploy-skew reason. */
  quiet_hours_enabled?: boolean;
  /** "HH:MM" wall-clock times in `time_zone`. */
  quiet_hours_start?: string;
  quiet_hours_end?: string;
  /** IANA zone the client reported; "" means UTC. */
  time_zone?: string;
  /** Category ids collapsed on the forum index (todo 673); read-only here,
   * saved with `saveCollapsedCategories`. Optional for the same deploy-skew
   * reason. */
  collapsed_categories?: number[];
}

/** PATCH me/profile/ body. Editable from the web: the digest cadence
 * (todo 340) and the per-channel notification matrix (todo 343) — widen
 * deliberately, field by field. Every field is optional so a caller sends
 * only what changed. */
export interface ForumMyProfilePatch {
  digest_frequency?: DigestFrequency;
  notification_preferences?: NotificationPreferencesPatch;
  quiet_hours_enabled?: boolean;
  quiet_hours_start?: string;
  quiet_hours_end?: string;
  time_zone?: string;
}

/** The minimal board identity carried on a topic-shaped API row. */
export interface BoardSummary {
  id: number;
  name: string;
  slug: string;
}

/** GET topics/recent/ row — the landing rail's "Active now" shape. */
export interface RecentTopic {
  id: number;
  slug: string;
  title: string;
  board: BoardSummary;
  reply_count: number;
  last_post_at: string | null;
  is_pinned: boolean;
  thumbnail_url: string | null;
  // Returned for the mobile forum home (spec 2026-11-02 §6.2); the web rail ignores them.
  is_solved?: boolean;
  is_unread?: boolean;
  image_url?: string | null;
}

/** GET users/experts/ row — serialize_forum_author + title + online (todo 301). */
export interface ForumExpert {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
  title: string;
  // Optional, not `boolean` — a server predating todo 301, or any other
  // client/server version skew, omits the field entirely rather than
  // sending `false`. The module must treat "absent" as "no claim", not as
  // offline (todo 301 AC3), so it can never be silently widened to
  // `boolean` with an implicit `?? false` at the read site.
  online?: boolean;
}

/** GET event/ `topic` — the CMS-featured landing-page hero (todo 304). */
export interface EventHeroTopic {
  id: number;
  slug: string;
  title: string;
  board: BoardSummary;
  eyebrow: string;
  description: string;
}

/** GET event/ — `{topic: null}` when no event is currently featured. */
export interface EventHero {
  topic: EventHeroTopic | null;
}

// ---------------------------------------------------------------------------
// Direct messages (todo 339) — GET /forum/conversations/ and friends.
//
// Typed verbatim off the backend serializers (snake_case, no mapping layer),
// the same way notifications and the block/mute lists are — there is no
// string-id or slug convention to translate here.
// ---------------------------------------------------------------------------

/** `direct` is the two-party thread of todo 339; `group` is a titled thread of up to 8 members (todo 350). */
export type ConversationKind = 'direct' | 'group';

/** The inbox preview of a conversation's most recent message (body ≤140 chars). */
export interface ConversationLastMessage {
  body: string;
  /** True when the VIEWER sent it — the inbox prefixes the preview "You: ". */
  is_mine: boolean;
  /**
   * Who sent it — a group preview is prefixed with this member's name (todo
   * 350). Null once that member has left the group: the serializer resolves
   * the sender among the CURRENT members only, so a departed member's last
   * message keeps its body and `is_mine` but loses its author.
   */
  sender: ForumAuthor | null;
  created_at: string;
}

/**
 * GET conversations/ row, most recent activity first. One interface with a
 * `kind` discriminator rather than two: the group keys are present on direct
 * rows too (`participants: [me, other]`, `created_by: null`), so a direct row
 * is not a different shape, just one with fixed values — and page fixtures
 * spread `Partial<Conversation>` overrides, which a union would not accept.
 */
export interface Conversation {
  id: number;
  kind: ConversationKind;
  /** Group title (≤80 chars); the empty string for a direct thread. */
  title: string;
  /** Direct: the member on the other side (the viewer is never listed). Group: null. */
  other_participant: ForumAuthor | null;
  /** Every member INCLUDING the viewer, in joined order (≤ 8 for a group). */
  participants: ForumAuthor[];
  participant_count: number;
  /** The group's creator; null for a direct thread. */
  created_by: ForumAuthor | null;
  /** True when the viewer is the creator — may add and remove members. */
  can_manage: boolean;
  created_at: string;
  last_message_at: string;
  /** Messages from others the viewer has not opened yet. */
  unread_count: number;
  /** Null only for a conversation with no messages (not reachable via the API today). */
  last_message: ConversationLastMessage | null;
}

/** GET conversations/{id}/messages/ row. `body` is plain text — render it as text. */
export interface DirectMessage {
  id: number;
  conversation_id: number;
  sender: ForumAuthor;
  body: string;
  created_at: string;
}

/** DRF cursor page (no count) shared by the inbox and the message thread. */
export interface DirectMessageCursorPage<T> {
  results: T[];
  next: string | null;
  previous: string | null;
}
