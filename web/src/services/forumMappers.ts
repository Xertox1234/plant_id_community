import type { StreamFieldBlock } from '../types/blog';
import type {
  Category,
  Forum,
  ForumColour,
  ForumLink,
  ForumTheme,
  ForumWatchLevel,
  Thread,
  Post,
  ForumAuthor,
  ThreadIdentification,
  ThreadPoll,
} from '../types/forum';
import type { ThreadEvent } from '../types/events';
import { DELETED_AUTHOR_USERNAME } from '../utils/forumAuthor';

// ---------------------------------------------------------------------------
// Backend shapes — wagtail_forum API contract
// ---------------------------------------------------------------------------

export interface BackendBoard {
  id: number;
  title: string;
  slug: string;
  description?: string;
  topic_count?: number;
  post_count?: number;
  /** Newest live topic's activity; null for a board nobody has posted in. */
  last_post_at?: string | null;
  /** Only on `GET categories/` rows (todo 671). */
  has_unread?: boolean;
  /** Only on `GET categories/` rows (todos 674, 680, 678). */
  moderators?: string[];
  is_locked?: boolean;
  topic_template?: string;
  /** Only on `GET categories/` rows (todos 669, 672, 677, 681). */
  is_closed?: boolean;
  rules?: string;
  rules_url?: string;
  icon?: string;
  colour?: ForumColour | '';
  image_url?: string | null;
  topics_per_page?: number;
  default_sort?: string;
  theme?: ForumTheme | '';
  can_post?: boolean;
  can_reply?: boolean;
  can_poll?: boolean;
  can_attach?: boolean;
  watch_level?: ForumWatchLevel | null;
  unread_count?: number | null;
}

/** A link row of `GET categories/` (todo 670). */
export interface BackendLink {
  id: number;
  title: string;
  slug: string;
  description?: string;
  link_url: string;
  track_clicks: boolean;
  click_count: number | null;
}

/** One row of `GET categories/` (todo 665): a category with its forums. */
export interface BackendCategory {
  id: number;
  title: string;
  slug: string;
  description?: string;
  position: number;
  topic_count: number;
  post_count: number;
  last_post_at: string | null;
  forums: BackendBoard[];
  links?: BackendLink[];
  has_unread?: boolean;
  icon?: string;
  colour?: ForumColour | '';
}

export interface BackendTopicListItem {
  id: number;
  title: string;
  slug: string;
  // Unified author object (todo 257 H26) — a deleted author is the `[deleted]`
  // sentinel object, never null. last_post_author is object-or-null.
  author: BackendAuthor;
  is_pinned: boolean;
  is_closed: boolean;
  locked: boolean;
  reply_count: number;
  view_count: number;
  last_post_at: string | null;
  last_post_author: BackendAuthor | null;
  is_unread: boolean;
  tags?: string[];
  /** Accepted-answer state (audit H6). Absent on a pre-H6 backend. */
  is_solved?: boolean;
  solved_post_id?: number | null;
}

export interface BackendTopicDetail {
  id: number;
  title: string;
  slug: string;
  board: { id: number; slug: string; title: string };
  author: BackendAuthor;
  is_pinned: boolean;
  is_closed: boolean;
  locked: boolean;
  reply_count: number;
  view_count: number;
  created_at: string;
  last_post_at: string | null;
  last_post_author: BackendAuthor | null;
  opening_post_id: number | null;
  is_subscribed: boolean;
  is_bookmarked: boolean;
  tags?: string[];
  /** Accepted-answer state + the viewer's affordance (audit H6). */
  is_solved?: boolean;
  solved_post_id?: number | null;
  solved_at?: string | null;
  can_mark_solution?: boolean;
  can_block?: boolean;
  /**
   * The plant-ID snapshot (audit M6). Detail-only — deliberately absent from
   * BackendTopicListItem and BackendSearchTopic. Absent (undefined) on a
   * pre-M6 backend; explicitly null when the topic carries no snapshot.
   */
  identification?: ThreadIdentification | null;
  /**
   * The topic's poll (audit M8). Detail-only, like `identification`. Absent
   * (undefined) on a pre-M8 backend; explicitly null when the topic has none.
   */
  poll?: ThreadPoll | null;
  /** The event the thread was started for. Detail-only; absent on an older backend. */
  event?: ThreadEvent | null;
}

// StreamFieldBlock re-exported for consumers that import backend shapes from this module.
export type { StreamFieldBlock } from '../types/blog';

// The unified author object every topic/post payload carries (backend
// serialize_forum_author, todo 257 H26/M41). A deleted author is the
// `[deleted]` sentinel object, never null.
export interface BackendAuthor {
  username: string;
  display_name: string;
  avatar: string | null;
  trust_level: number | null;
}

export interface BackendPost {
  id: number;
  topic_id: number;
  author: BackendAuthor;
  body: StreamFieldBlock[];
  created_at: string;
  updated_at?: string;
  edited_at?: string | null;
  is_opening_post: boolean;
  status: 'live' | 'pending';
  reaction_counts: Record<string, number>;
  reacted?: string[];
  can_edit: boolean;
  can_delete: boolean;
  can_report: boolean;
  is_blocked?: boolean;
  can_block?: boolean;
  is_muted?: boolean;
  can_mute?: boolean;
}

/**
 * The search sections are DELIBERATELY lighter than the topic/post list items,
 * not an oversight — see `## List envelopes` in
 * `backend/packages/wagtail_forum/README.md` for the contract and the reasons
 * (audit M40). Anything absent here is absent on purpose; the two SEARCH mappers
 * substitute honest sentinels rather than aliasing a different field. (That rule
 * is specific to them — `mapTopicListItemToThread` does alias `last_post_at`
 * onto `created_at` as a documented best proxy.)
 */
export interface BackendSearchTopic {
  id: number;
  slug: string;
  title: string;
  reply_count: number;
  view_count: number;
  last_post_at: string | null;
  is_pinned: boolean;
  /** Accepted-answer state (audit H6) — search hits render the same ThreadCard. */
  is_solved?: boolean;
  board_id: number;
  board_slug: string;
}

export interface BackendSearchPost {
  id: number;
  topic_id: number;
  topic_title: string;
  topic_slug: string;
  board_id: number;
  board_slug: string;
  excerpt: string;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/**
 * Map the backend author object to the unified ForumAuthor used by both
 * Thread.author and Post.author (todo 257 H26). The backend already sends the
 * `[deleted]` sentinel object for a deleted author, so this mostly passes
 * through; the null branch covers `last_post_author` and the search payloads,
 * which carry no author. No casts — the shapes line up exactly.
 */
function mapAuthor(a: BackendAuthor | null): ForumAuthor {
  if (!a) {
    return {
      username: DELETED_AUTHOR_USERNAME,
      display_name: DELETED_AUTHOR_USERNAME,
      avatar: null,
      trust_level: null,
    };
  }
  return {
    username: a.username,
    display_name: a.display_name || a.username,
    avatar: a.avatar,
    trust_level: a.trust_level,
  };
}

// ---------------------------------------------------------------------------
// Mappers
// ---------------------------------------------------------------------------

export function mapBoardToForum(b: BackendBoard): Forum {
  return {
    id: String(b.id),
    name: b.title,
    slug: b.slug,
    description: b.description,
    thread_count: b.topic_count ?? 0,
    post_count: b.post_count ?? 0,
    created_at: '',
    last_post_at: b.last_post_at ?? null,
    has_unread: b.has_unread ?? false,
    moderators: b.moderators ?? [],
    is_locked: b.is_locked ?? false,
    topic_template: b.topic_template ?? '',
    ...forumRowExtras(b),
  };
}

/**
 * The `GET categories/` row keys of todos 669, 672, 677 and 681, only when
 * the backend sent them: the flat `boards/` list (the Flutter contract)
 * carries none, and a forum mapped from it must not claim, say, that the
 * viewer cannot post.
 */
function forumRowExtras(b: BackendBoard): Partial<Forum> {
  const extras: Partial<Forum> = {};
  if (b.is_closed !== undefined) extras.is_closed = b.is_closed;
  if (b.rules !== undefined) extras.rules = b.rules;
  if (b.rules_url !== undefined) extras.rules_url = b.rules_url;
  if (b.icon) extras.icon = b.icon;
  if (b.colour !== undefined) extras.colour = b.colour;
  if (b.image_url !== undefined) extras.image_url = b.image_url;
  if (b.default_sort !== undefined) extras.default_sort = b.default_sort;
  if (b.theme !== undefined) extras.theme = b.theme;
  if (b.watch_level !== undefined) extras.watch_level = b.watch_level;
  if (b.unread_count !== undefined) extras.unread_count = b.unread_count;
  if (b.can_post !== undefined) {
    extras.capabilities = {
      can_post: b.can_post,
      can_reply: b.can_reply ?? false,
      can_poll: b.can_poll ?? false,
      can_attach: b.can_attach ?? false,
    };
  }
  return extras;
}

export function mapLink(l: BackendLink): ForumLink {
  return {
    id: String(l.id),
    name: l.title,
    slug: l.slug,
    description: l.description,
    link_url: l.link_url,
    track_clicks: l.track_clicks,
    click_count: l.track_clicks ? (l.click_count ?? 0) : null,
  };
}

export function mapCategory(c: BackendCategory): Category {
  return {
    id: String(c.id),
    name: c.title,
    slug: c.slug,
    description: c.description,
    thread_count: c.topic_count,
    post_count: c.post_count,
    last_post_at: c.last_post_at,
    forums: (c.forums || []).map(mapBoardToForum),
    links: (c.links || []).map(mapLink),
    has_unread: c.has_unread ?? false,
    ...(c.icon ? { icon: c.icon } : {}),
    ...(c.colour ? { colour: c.colour } : {}),
  };
}

export function mapTopicListItemToThread(t: BackendTopicListItem): Thread {
  return {
    id: String(t.id),
    title: t.title,
    slug: t.slug,
    // No category info on the list item — caller must supply or leave empty
    category: { id: '', name: '', slug: '', created_at: '' },
    author: mapAuthor(t.author),
    // list item has no created_at; use last_post_at as best proxy
    created_at: t.last_post_at || '',
    last_activity_at: t.last_post_at || '',
    post_count: t.reply_count,
    view_count: t.view_count,
    is_pinned: t.is_pinned,
    // Same rule as the detail mapper: the write guard is is_closed OR locked.
    is_locked: t.is_closed || t.locked,
    is_active: true,
    is_unread: t.is_unread,
    // `?? []` — the field is absent on a response from a backend older than the
    // tags migration, and every consumer maps over it (audit M5).
    tags: t.tags ?? [],
    // `?? false` for the same reason: a pre-H6 backend omits it, and the badge
    // renders on truthiness.
    is_solved: t.is_solved ?? false,
    solved_post_id: t.solved_post_id ?? null,
    event: null,
  };
}

export function mapTopicDetailToThread(t: BackendTopicDetail): Thread {
  const category: Forum = {
    id: String(t.board.id),
    name: t.board.title,
    slug: t.board.slug,
    created_at: '',
  };
  return {
    id: String(t.id),
    title: t.title,
    slug: t.slug,
    category,
    author: mapAuthor(t.author),
    created_at: t.created_at,
    last_activity_at: t.last_post_at || t.created_at,
    post_count: t.reply_count,
    view_count: t.view_count,
    is_pinned: t.is_pinned,
    is_locked: t.is_closed || t.locked,
    is_active: true,
    is_subscribed: t.is_subscribed,
    is_bookmarked: t.is_bookmarked,
    tags: t.tags ?? [],
    is_solved: t.is_solved ?? false,
    solved_post_id: t.solved_post_id ?? null,
    can_mark_solution: t.can_mark_solution ?? false,
    // `?? null` collapses "pre-M6 backend, field absent" and "no snapshot on
    // this topic" into the one state the card cares about: nothing to render.
    identification: t.identification ?? null,
    // Same collapse as identification above: "pre-M8 backend" and "this topic
    // has no poll" are one state to the renderer — nothing to draw.
    poll: t.poll ?? null,
    event: t.event ?? null,
    // Any member may block the author, who may not, but can mark a solution.
    for_member: t.can_block || t.can_mark_solution,
  };
}

export function mapPostToPost(p: BackendPost, threadId: string): Post {
  return {
    id: String(p.id),
    thread: threadId,
    author: mapAuthor(p.author),
    content_raw: '', // StreamField body — no plain-text equivalent; Task 6 renders body blocks
    content_html: undefined,
    content_format: 'draftail',
    body: p.body,
    created_at: p.created_at,
    updated_at: p.updated_at,
    edited_at: p.edited_at ?? undefined,
    is_first_post: p.is_opening_post,
    is_active: p.status === 'live',
    reaction_counts: p.reaction_counts ?? {},
    reacted: p.reacted ?? [],
    can_edit: p.can_edit,
    can_delete: p.can_delete,
    can_report: p.can_report,
    is_blocked: p.is_blocked ?? false,
    can_block: p.can_block ?? false,
    is_muted: p.is_muted ?? false,
    can_mute: p.can_mute ?? false,
  };
}

export function mapSearchTopicToThread(t: BackendSearchTopic): Thread {
  return {
    id: String(t.id),
    title: t.title,
    slug: t.slug,
    category: { id: String(t.board_id), name: '', slug: t.board_slug, created_at: '' },
    // Search payload carries no author (BackendSearchTopic) → sentinel author.
    author: mapAuthor(null),
    // Search payload carries no creation time; only last activity. Don't alias
    // last_post_at as created_at (that misrepresents it downstream).
    created_at: '',
    last_activity_at: t.last_post_at || '',
    post_count: t.reply_count,
    view_count: t.view_count,
    is_pinned: t.is_pinned,
    is_solved: t.is_solved ?? false,
    is_active: true,
    event: null,
  };
}

export function mapSearchPostToPost(p: BackendSearchPost): Post {
  return {
    id: String(p.id),
    thread: String(p.topic_id),
    // Search payload carries no author (BackendSearchPost) → sentinel author.
    author: mapAuthor(null),
    content_raw: p.excerpt,
    content_format: 'plain',
    body: [],
    created_at: '',
    is_active: true,
    reaction_counts: {},
    can_edit: false,
    can_delete: false,
    can_report: false,
    is_blocked: false,
    can_block: false,
    is_muted: false,
    can_mute: false,
    topic_title: p.topic_title,
    topic_slug: p.topic_slug,
    board_id: p.board_id,
    board_slug: p.board_slug,
  };
}
