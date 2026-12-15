/**
 * Forum API Service — translation layer for the wagtail_forum REST API.
 *
 * READ and WRITE functions (create topic/reply, edit, delete, react) target the
 * wagtail_forum contract, including the image functions: `uploadPostImage` is
 * live in the forum composer (components/forum/TipTapEditor) and on
 * pages/IdentifyPage. (This block used to claim the image functions were "not
 * wired into any compose UI" — untrue since PR-3 shipped, and that stale
 * sentence is what caused todo 357 to be filed as if the feature were missing.)
 *
 * Cookie-based JWT auth with CSRF on mutating requests.
 */
import { csrfFetch } from '../utils/csrfFetch';
import { readRetryAfter } from '../utils/retryAfter';
import {
  isCapabilityUnavailable,
  markCapabilityUnavailable,
  resetCapabilityAvailability,
} from './capabilityLatch';
import {
  mapBoardToForum,
  mapCategory,
  mapTopicListItemToThread,
  mapTopicDetailToThread,
  mapPostToPost,
  mapSearchTopicToThread,
  mapSearchPostToPost,
  type BackendBoard,
  type BackendCategory,
  type BackendTopicListItem,
  type BackendTopicDetail,
  type BackendPost,
  type BackendSearchTopic,
  type BackendSearchPost,
} from './forumMappers';
import type {
  ForumWatchLevel,
  Category,
  Forum,
  ForumAuthor,
  ForumIndexPayload,
  Thread,
  Post,
  PaginatedResponse,
  CreateTopicInput,
  CreateTopicResult,
  CreateReplyInput,
  CreateReplyResult,
  UpdatePostInput,
  EditPostResult,
  SearchForumOptions,
  SearchForumResponse,
  ReactionToggleResult,
  ForumUserProfile,
  ForumMyStats,
  RecentTopic,
  ForumExpert,
  EventHero,
  BlockedUser,
  MutedUser,
  ForumMyProfile,
  ForumMyProfilePatch,
  ThreadPoll,
  PlantCareAnswer,
  LinkPreview,
  TopicSummary,
} from '../types/forum';
import { slugifyTitle } from '../utils/forumUrls';
import { safeExternalUrl } from '../utils/externalUrl';
import { API_ORIGIN } from '@/config/api';

const FORUM_BASE = `${API_ORIGIN}/api/v1/forum`;

interface DrfPage<T> {
  results?: T[];
  count?: number;
  next?: string | null;
  previous?: string | null;
}

/**
 * A failed forum request, carrying the HTTP status.
 *
 * Extends Error with the same `message`, so every existing caller and
 * `instanceof Error` check is unaffected — but a caller for whom the KIND of
 * failure is product behaviour can branch on `status` instead of sniffing the
 * message text. Sniffing does not work: the backend serialises DRF's
 * `PermissionDenied` as its default detail ("You do not have permission to
 * perform this action."), which contains neither the code nor the word
 * "forbidden" (`apps/core/exceptions.py` builds `message` as `str(exc)` for a
 * single-detail error; field-level validation errors are flattened instead).
 */
export class ForumApiError extends Error {
  readonly status: number;
  /**
   * Seconds from a 429's `Retry-After` header, when the throwing service
   * captured it (messageService does, for the group-create bucket, todo 350);
   * null when the header was absent, not an integer, or not read.
   */
  readonly retryAfter: number | null;

  constructor(message: string, status: number, retryAfter: number | null = null) {
    super(message);
    this.name = 'ForumApiError';
    this.status = status;
    this.retryAfter = retryAfter;
  }
}

/**
 * The `Idempotency-Key` header for a write, or nothing (audit F144). The key
 * belongs to the compose action (hooks/useIdempotencyKey): reused across a
 * retry of the same payload so the backend replays instead of posting twice.
 */
export function idempotencyHeader(key?: string): Record<string, string> | undefined {
  return key ? { 'Idempotency-Key': key } : undefined;
}

async function authenticatedFetch<T>(url: string, options: RequestInit = {}): Promise<T> {
  // CSRF token + one retry on a stale token (audit F143).
  const response = await csrfFetch(url, {
    ...options,
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
      ...options.headers,
    },
  });
  if (!response.ok) {
    const error = await response.json().catch(() => ({ message: 'Request failed' }));
    throw new ForumApiError(
      error.message || error.detail || `HTTP ${response.status}`,
      response.status
    );
  }
  if (response.status === 204) return undefined as T;
  return response.json();
}

// ---------------------------------------------------------------------------
// Categories (boards)
// ---------------------------------------------------------------------------

/**
 * Fetch the forum home payload: boards + the CMS welcome copy.
 *
 * BoardListView returns `{results, intro}` — flat, no cursor. `intro` rides
 * this envelope rather than taking its own endpoint because it renders on the
 * same screen (todo 278 L2; the package README's `## List envelopes` table is
 * the contract).
 */
export async function fetchForumIndex(): Promise<ForumIndexPayload> {
  const data = await authenticatedFetch<{ results: BackendBoard[]; intro?: string }>(
    `${FORUM_BASE}/boards/`
  );
  return {
    forums: (data.results || []).map(mapBoardToForum),
    intro: data.intro || '',
  };
}

export async function fetchForums(): Promise<Forum[]> {
  return (await fetchForumIndex()).forums;
}

/**
 * Fetch the forum's categories, each with its visible forums nested
 * (`GET categories/`, todo 665). Flat `{results}`, in the categories'
 * `position` order; a category with no forum the viewer may see is omitted.
 */
export async function fetchCategories(): Promise<Category[]> {
  const data = await authenticatedFetch<{ results: BackendCategory[] }>(
    `${FORUM_BASE}/categories/`
  );
  return (data.results || []).map(mapCategory);
}

/**
 * The forum's topic template (todo 678), or '' when it has none or the forum
 * is not listed. Read from `GET categories/`: the flat board list keeps the
 * Flutter app's keys. Never throws: a prefill is a convenience.
 */
export async function fetchForumTopicTemplate(forumId: number | string): Promise<string> {
  try {
    const categories = await fetchCategories();
    for (const category of categories) {
      const forum = category.forums.find((f) => f.id === String(forumId));
      if (forum) return forum.topic_template ?? '';
    }
  } catch {
    // fall through
  }
  return '';
}

/**
 * A forum's row of `GET categories/` (todos 669, 672, 677, 681): its display
 * settings, theme, the viewer's capabilities and watch level. null when the
 * forum is not listed or the fetch fails. Never throws: callers fall back to
 * offering everything and let the server refuse.
 */
export async function fetchForumRow(forumId: number | string): Promise<Forum | null> {
  try {
    const categories = await fetchCategories();
    for (const category of categories) {
      const forum = category.forums.find((f) => f.id === String(forumId));
      if (forum) return forum;
    }
  } catch {
    // fall through
  }
  return null;
}

/**
 * Unlock a password forum for the rest of this session (todo 680). Throws a
 * ForumApiError: 400 for a wrong password, 429 after too many.
 */
export async function unlockForum(slug: string, password: string): Promise<void> {
  await authenticatedFetch<{ unlocked: boolean }>(
    `${FORUM_BASE}/boards/${encodeURIComponent(slug)}/unlock/`,
    { method: 'POST', body: JSON.stringify({ password }) }
  );
}

/**
 * Set the signed-in member's watch level on one forum (todo 672), or clear
 * it with null. Returns the stored level.
 */
export async function setForumWatchLevel(
  slug: string,
  level: ForumWatchLevel | null
): Promise<ForumWatchLevel | null> {
  const url = `${FORUM_BASE}/boards/${encodeURIComponent(slug)}/subscription/`;
  const data =
    level === null
      ? await authenticatedFetch<{ level: null }>(url, { method: 'DELETE' })
      : await authenticatedFetch<{ level: ForumWatchLevel }>(url, {
          method: 'PUT',
          body: JSON.stringify({ level }),
        });
  return data?.level ?? null;
}

/** Mark every topic in one forum read for the signed-in member (todo 671). */
export async function markForumRead(slug: string): Promise<void> {
  await authenticatedFetch<{ marked_at: string }>(
    `${FORUM_BASE}/boards/${encodeURIComponent(slug)}/read/`,
    { method: 'POST' }
  );
}

/** Mark every forum read for the signed-in member (todo 671). */
export async function markAllForumsRead(): Promise<void> {
  await authenticatedFetch<{ marked_at: string }>(`${FORUM_BASE}/read-all/`, {
    method: 'POST',
  });
}

/**
 * The category a forum sits under, for the Category › Forum breadcrumb, or
 * null when it cannot be told (fetch failed, forum not listed). Never throws:
 * the crumb is decoration, so a failure must not fail the page.
 */
export async function fetchForumCategory(forumId: number | string): Promise<Category | null> {
  try {
    const categories = await fetchCategories();
    return categories.find((c) => c.forums.some((f) => f.id === String(forumId))) ?? null;
  } catch {
    return null;
  }
}

/**
 * Resolve a single category by its integer id.
 * Fetches the boards list and scans for the matching id string.
 * (Slug-based lookup is Task 6 — callers still pass a numeric id from parseLeadingId.)
 */
export async function fetchForum(forumId: number): Promise<Forum> {
  const categories = await fetchForums();
  const match = categories.find((c) => c.id === String(forumId));
  if (match) return match;
  // A password forum this session has not unlocked is left out of the board
  // list (todo 680) but listed, locked, on the category index.
  let index: Category[] = [];
  try {
    index = await fetchCategories();
  } catch {
    // The forum is not on the board list either way: not found.
  }
  for (const category of index) {
    const locked = category.forums.find((f) => f.id === String(forumId) && f.is_locked);
    if (locked) return locked;
  }
  throw new Error('Forum not found');
}

// ---------------------------------------------------------------------------
// Threads (topics)
// ---------------------------------------------------------------------------

/**
 * Fetch topics for a board.
 *
 * New signature: { board: string; cursor?: string }
 * Legacy fields (category, page, search, ordering) are accepted for backward
 * compat with existing callers (ThreadListPage) so global type-check passes;
 * they are ignored until Task 6 updates the callers.
 *
 * CURSOR NOTE: DRF cursor `next`/`previous` are absolute URLs.
 * `authenticatedFetch` passes its `url` argument straight to `fetch()` with no
 * base prepended, so absolute cursor URLs are safe to pass through unchanged.
 */
export async function fetchThreads(
  options: {
    board?: string;
    cursor?: string;
    /** Board-list sort — one of the TopicCursorPagination SORT_ORDERINGS keys. */
    sort?: string;
    /** Secondary-taxonomy filter (audit M5) — a single normalized tag name. */
    tag?: string;
    // Legacy caller fields — accepted but ignored.
    category?: number;
    page?: number;
    search?: string;
    ordering?: string;
  } = {}
): Promise<PaginatedResponse<Thread>> {
  const { board, cursor, sort, tag } = options;
  if (!board) throw new Error('A board slug is required');
  // A cursor URL is absolute and already encodes the active sort ordering AND
  // tag filter, so query params are only appended on a first-page request.
  let url = cursor || `${FORUM_BASE}/boards/${board}/topics/`;
  if (!cursor) {
    const params = new URLSearchParams();
    if (sort) params.set('sort', sort);
    if (tag) params.set('tag', tag);
    const qs = params.toString();
    if (qs) url += `?${qs}`;
  }
  const data = await authenticatedFetch<DrfPage<BackendTopicListItem>>(url);
  return {
    items: (data.results || []).map(mapTopicListItemToThread),
    // Cursor pagination omits a total, so `count` is undefined here; pages that
    // want a real total seed it from board.topic_count / thread.post_count (M30).
    meta: { count: data.count ?? 0, next: data.next, previous: data.previous },
  };
}

export async function fetchThread(
  topicId: number,
  options: {
    // A poll for new replies: the backend skips the view-count increment and
    // the topic-read record, so an open tab neither inflates views nor marks
    // replies the reader has not loaded as seen (todo 346).
    peek?: boolean;
  } = {}
): Promise<Thread> {
  const query = options.peek ? '?peek=1' : '';
  const data = await authenticatedFetch<BackendTopicDetail>(
    `${FORUM_BASE}/topics/${topicId}/${query}`
  );
  return mapTopicDetailToThread(data);
}

export async function createThread(
  data: CreateTopicInput,
  idempotencyKey?: string
): Promise<CreateTopicResult> {
  const { boardSlug, title, body, tags, identification, poll } = data;
  const res = await authenticatedFetch<{
    id: number;
    slug: string;
    status: 'published' | 'pending';
  }>(`${FORUM_BASE}/boards/${boardSlug}/topics/`, {
    method: 'POST',
    headers: idempotencyHeader(idempotencyKey),
    body: JSON.stringify({
      title,
      slug: slugifyTitle(title),
      // Built from the composer's TipTap document by the caller
      // (docToBodyBlocks, todo 526) — no HTML parsing on this path, and no
      // TipTap in this module's import graph.
      body,
      // Omit the key entirely when there are none — the server treats an absent
      // `tags` as "no tags", and sending [] would be an equivalent but noisier
      // payload on the common untagged path.
      ...(tags?.length ? { tags } : {}),
      // Same omit-when-absent rule as tags: the common compose has no
      // attachment, and the server treats an absent key as "none".
      ...(identification ? { identification } : {}),
      // Same omit-when-absent rule again: most threads carry no poll.
      ...(poll ? { poll } : {}),
    }),
  });
  return { id: String(res.id), slug: res.slug, status: res.status };
}

/** Follow a topic — the user is notified of future replies. Idempotent. */
export async function subscribeToTopic(topicId: number): Promise<void> {
  await authenticatedFetch<{ subscribed: boolean }>(
    `${FORUM_BASE}/topics/${topicId}/subscription/`,
    {
      method: 'POST',
    }
  );
}

/** Unfollow a topic. Idempotent. */
export async function unsubscribeFromTopic(topicId: number): Promise<void> {
  await authenticatedFetch<{ subscribed: boolean }>(
    `${FORUM_BASE}/topics/${topicId}/subscription/`,
    {
      method: 'DELETE',
    }
  );
}

/** Save a topic for later — distinct from subscribeToTopic's notify-me intent
 * (todo 283 / M2). Idempotent. */
export async function bookmarkTopic(topicId: number): Promise<void> {
  await authenticatedFetch<{ bookmarked: boolean }>(`${FORUM_BASE}/topics/${topicId}/bookmark/`, {
    method: 'POST',
  });
}

/** Remove a saved topic. Idempotent. */
export async function unbookmarkTopic(topicId: number): Promise<void> {
  await authenticatedFetch<{ bookmarked: boolean }>(`${FORUM_BASE}/topics/${topicId}/bookmark/`, {
    method: 'DELETE',
  });
}

/**
 * Cast this user's ballot in a thread's poll (audit M8; N-of-K since todo 349).
 *
 * `optionIds` is 1..`max_choices` option ids. Returns the poll with freshly
 * aggregated results — the server is the only thing that counts votes, so the
 * caller replaces its poll state with this rather than incrementing anything
 * locally.
 *
 * One submission per user per poll. A second submission is REJECTED with 409,
 * not replaced; callers should branch on `err.status === 409` rather than on
 * the message text (the backend's wording is not a contract).
 */
export async function votePoll(topicId: number, optionIds: number[]): Promise<ThreadPoll> {
  return authenticatedFetch<ThreadPoll>(`${FORUM_BASE}/topics/${topicId}/poll/vote/`, {
    method: 'POST',
    body: JSON.stringify({ option_ids: optionIds }),
  });
}

/** The accepted-answer state a mark/clear returns (audit H6). */
export interface SolutionResult {
  is_solved: boolean;
  solved_post_id: number | null;
  solved_at: string | null;
}

/**
 * Accept a post as the topic's answer. Only the topic's author or a moderator
 * may call this; anyone else gets a 403 from the backend.
 */
export async function markSolution(topicId: number, postId: number): Promise<SolutionResult> {
  return authenticatedFetch<SolutionResult>(`${FORUM_BASE}/topics/${topicId}/solution/`, {
    method: 'POST',
    body: JSON.stringify({ post_id: postId }),
  });
}

/** Clear the topic's accepted answer. Idempotent — clearing an unsolved topic is a no-op. */
export async function clearSolution(topicId: number): Promise<SolutionResult> {
  return authenticatedFetch<SolutionResult>(`${FORUM_BASE}/topics/${topicId}/solution/`, {
    method: 'DELETE',
  });
}

export interface ForumUserSearchResult {
  username: string;
  display_name: string;
}

/** Search usernames by prefix, for the @mention composer autocomplete (todo 253 slice 4). */
export async function searchForumUsers(
  query: string,
  signal?: AbortSignal
): Promise<ForumUserSearchResult[]> {
  return authenticatedFetch<ForumUserSearchResult[]>(
    `${FORUM_BASE}/users/search/?q=${encodeURIComponent(query)}`,
    { signal }
  );
}

/** Fetch a user's public forum profile + recent activity (todo 257 H7). */
export async function fetchUserProfile(username: string): Promise<ForumUserProfile> {
  return authenticatedFetch<ForumUserProfile>(
    `${FORUM_BASE}/users/${encodeURIComponent(username)}/`
  );
}

/** Block a member — hides their forum content and stops their reply/mention
 * notifications reaching you (todo 284/M9). Idempotent. */
export async function blockUser(username: string): Promise<void> {
  await authenticatedFetch<{ blocked: boolean }>(
    `${FORUM_BASE}/users/${encodeURIComponent(username)}/block/`,
    { method: 'POST' }
  );
}

/** Unblock a member. Idempotent. */
export async function unblockUser(username: string): Promise<void> {
  await authenticatedFetch<{ blocked: boolean }>(
    `${FORUM_BASE}/users/${encodeURIComponent(username)}/block/`,
    { method: 'DELETE' }
  );
}

/** Fetch the caller's blocked members, most recently blocked first. Flat,
 * unpaginated — matches the backend's low-cardinality contract (todo 284/M9). */
export async function fetchBlockedUsers(): Promise<BlockedUser[]> {
  return authenticatedFetch<BlockedUser[]>(`${FORUM_BASE}/me/blocks/`);
}

/** Mute a member (todo 347) — hides their forum content and stops their
 * reply/mention notifications reaching YOU; nothing changes for them and
 * their messages still arrive (the lighter tool beside block). Idempotent. */
export async function muteUser(username: string): Promise<void> {
  await authenticatedFetch<{ muted: boolean }>(
    `${FORUM_BASE}/users/${encodeURIComponent(username)}/mute/`,
    { method: 'POST' }
  );
}

/** Unmute a member. Idempotent. */
export async function unmuteUser(username: string): Promise<void> {
  await authenticatedFetch<{ muted: boolean }>(
    `${FORUM_BASE}/users/${encodeURIComponent(username)}/mute/`,
    { method: 'DELETE' }
  );
}

/** Fetch the caller's muted members, most recently muted first. Flat,
 * unpaginated — same low-cardinality contract as the blocklist (todo 347). */
export async function fetchMutedUsers(): Promise<MutedUser[]> {
  return authenticatedFetch<MutedUser[]>(`${FORUM_BASE}/me/mutes/`);
}

// ---------------------------------------------------------------------------
// Own profile (me/profile/)
// ---------------------------------------------------------------------------

/** Fetch the caller's own forum profile, including the weekly digest email
 * preference (todo 340) and the fully resolved per-channel notification
 * matrix (todo 343). Auth required — anonymous callers get a 401. */
export async function fetchMyForumProfile(): Promise<ForumMyProfile> {
  return authenticatedFetch<ForumMyProfile>(`${FORUM_BASE}/me/profile/`);
}

/** Replace the caller's collapsed forum-index categories (todo 673). Its own
 * endpoint, not a profile PATCH: a header toggle must not spend the shared
 * profile-edit throttle. Read back as `collapsed_categories` on the profile. */
export async function saveCollapsedCategories(ids: number[]): Promise<number[]> {
  const data = await authenticatedFetch<{ collapsed_categories: number[] }>(
    `${FORUM_BASE}/me/collapsed-categories/`,
    { method: 'PUT', body: JSON.stringify({ collapsed_categories: ids }) }
  );
  return data.collapsed_categories;
}

/** Partially update the caller's own forum profile — the digest cadence
 * (todo 340) and/or a PARTIAL notification matrix (todo 343; only the cells
 * sent are merged). Resolves with the full, updated profile — the same shape
 * `fetchMyForumProfile` returns. */
export async function updateMyForumProfile(patch: ForumMyProfilePatch): Promise<ForumMyProfile> {
  return authenticatedFetch<ForumMyProfile>(`${FORUM_BASE}/me/profile/`, {
    method: 'PATCH',
    body: JSON.stringify(patch),
  });
}

// ---------------------------------------------------------------------------
// Posts
// ---------------------------------------------------------------------------

/**
 * Fetch posts for a topic (cursor-paginated).
 *
 * New signature: { thread: number; cursor?: string }
 * `page` is accepted for backward compat (ThreadDetailPage); ignored until Task 6.
 *
 * CURSOR NOTE: absolute cursor URLs are passed through unchanged — see fetchThreads.
 */
export async function fetchPosts(options: {
  thread: number;
  cursor?: string;
  // Legacy caller field — accepted but ignored until Task 6.
  page?: number;
  // First page only (server max 100): a cursor is a full URL that already
  // carries the size it was read at.
  pageSize?: number;
}): Promise<PaginatedResponse<Post>> {
  const { thread, cursor, pageSize } = options;
  if (thread == null) throw new Error('Thread id is required');
  const url =
    cursor || `${FORUM_BASE}/topics/${thread}/posts/${pageSize ? `?page_size=${pageSize}` : ''}`;
  const data = await authenticatedFetch<DrfPage<BackendPost>>(url);
  return {
    items: (data.results || []).map((p) => mapPostToPost(p, String(thread))),
    // Cursor pagination omits a total, so `count` is undefined here; pages that
    // want a real total seed it from board.topic_count / thread.post_count (M30).
    meta: { count: data.count ?? 0, next: data.next, previous: data.previous },
  };
}

/**
 * Fetch one post exactly as the topic's post list serves it (forum live
 * replies: a live client hears "post N changed" and refetches it as the
 * viewer). Null on 404 — the viewer can't see it, which is not an error.
 */
export async function fetchPost(postId: string): Promise<Post | null> {
  try {
    const p = await authenticatedFetch<BackendPost & { topic_id: number }>(
      `${FORUM_BASE}/posts/${postId}/`
    );
    return mapPostToPost(p, String(p.topic_id));
  } catch (err) {
    if (err instanceof ForumApiError && err.status === 404) return null;
    throw err;
  }
}

export async function fetchLinkPreview(url: string, signal?: AbortSignal): Promise<LinkPreview> {
  const trimmed = url.trim();
  // The shared http(s)/host/no-credentials rule (todo 438). The request still
  // sends the author's trimmed string, not safeExternalUrl's normalised form.
  if (!safeExternalUrl(trimmed)) throw new Error('Link preview URL is invalid');
  const params = new URLSearchParams({ url: trimmed });
  return authenticatedFetch<LinkPreview>(`${FORUM_BASE}/link-preview/?${params}`, { signal });
}

export async function createPost(
  data: CreateReplyInput,
  idempotencyKey?: string
): Promise<CreateReplyResult> {
  const { thread, body } = data;
  const res = await authenticatedFetch<{ id: number; status: 'published' | 'pending' }>(
    `${FORUM_BASE}/topics/${thread}/posts/`,
    { method: 'POST', headers: idempotencyHeader(idempotencyKey), body: JSON.stringify({ body }) }
  );
  return { id: String(res.id), status: res.status };
}

/**
 * An edit cannot duplicate a row, but the backend still replays a keyed PATCH
 * (M35): a retried edit must not write a second revision, re-run moderation
 * and fire a second push. So the editor passes its own key too.
 */
export async function updatePost(
  postId: string,
  data: UpdatePostInput,
  idempotencyKey?: string
): Promise<EditPostResult> {
  const res = await authenticatedFetch<
    BackendPost & { moderation_status: 'published' | 'pending' }
  >(`${FORUM_BASE}/posts/${postId}/`, {
    method: 'PATCH',
    headers: idempotencyHeader(idempotencyKey),
    body: JSON.stringify({ body: data.body }),
  });
  return { post: mapPostToPost(res, String(res.topic_id)), status: res.moderation_status };
}

// ---------------------------------------------------------------------------
// Edit history (todo 282 / audit M4)
// ---------------------------------------------------------------------------

export interface PostRevisionSummary {
  id: number;
  created_at: string;
  // Never null: `serialize_forum_author` maps a NULL revision user to the
  // `[deleted]` sentinel OBJECT, the same as every other author field (M41).
  user: ForumAuthor;
}

export interface PostRevisionDetail extends PostRevisionSummary {
  body: Post['body'];
}

/**
 * List a post's edit history, newest first.
 *
 * 403 is an expected outcome, not an error to swallow: the backend serves this
 * to the post's author and to moderators, and it becomes moderator-only once
 * anyone else has edited the post (earlier revisions still hold whatever that
 * edit removed). Callers should surface the refusal rather than showing an
 * empty history, which would read as "no edits".
 */
export async function fetchPostRevisions(postId: string): Promise<PostRevisionSummary[]> {
  return authenticatedFetch<PostRevisionSummary[]>(`${FORUM_BASE}/posts/${postId}/revisions/`);
}

/** One revision's body, in the same shape as the live post body. */
export async function fetchPostRevision(
  postId: string,
  revisionId: number
): Promise<PostRevisionDetail> {
  return authenticatedFetch<PostRevisionDetail>(
    `${FORUM_BASE}/posts/${postId}/revisions/${revisionId}/`
  );
}

export async function deletePost(postId: string): Promise<void> {
  await authenticatedFetch<void>(`${FORUM_BASE}/posts/${postId}/`, { method: 'DELETE' });
}

// ---------------------------------------------------------------------------
// Reactions (toggle model)
// ---------------------------------------------------------------------------

/** Toggle a reaction on a post; returns updated counts + this user's resulting state. */
export async function toggleReaction(
  postId: string,
  reactionType: string
): Promise<ReactionToggleResult> {
  return authenticatedFetch<ReactionToggleResult>(`${FORUM_BASE}/posts/${postId}/reactions/`, {
    method: 'POST',
    body: JSON.stringify({ type: reactionType }),
  });
}

// ---------------------------------------------------------------------------
// Reports
// ---------------------------------------------------------------------------

/**
 * Report a post for moderator review. Idempotent per (post, reporter); the
 * backend never echoes a report/flag count, so there is nothing to return
 * beyond success.
 */
export async function reportPost(postId: string, reason: string, detail?: string): Promise<void> {
  await authenticatedFetch<{ reported: boolean }>(`${FORUM_BASE}/posts/${postId}/reports/`, {
    method: 'POST',
    // The server refuses a blank detail: omit it (audit F142).
    body: JSON.stringify({ reason, ...(detail && { detail }) }),
  });
}

// ---------------------------------------------------------------------------
// Images (inline post images — Spec 2 PR-3)
// ---------------------------------------------------------------------------

export interface UploadedImage {
  id: number;
  url: string;
  alt: string;
  /** Server-normalised: an upload with no alt comes back decorative (todo 357). */
  decorative: boolean;
  width: number;
  height: number;
}

/**
 * Upload an inline image into the forum image collection. Topic-independent:
 * the returned id is referenced from an `image` body block (see utils/forumBody).
 * Multipart, so let the browser set Content-Type; CSRF + cookie auth as usual.
 *
 * `alt` (M7) is sent only when non-empty — an omitted part and an empty one mean
 * the same thing to the backend (a decorative image, served as `alt: ""`).
 *
 * `idempotencyKey` activates the backend's replay path (M36): the server
 * fingerprints a sha256 of the FILE CONTENT, replays the original 201 for a
 * repeat of the same key+bytes, 409s a concurrent twin, and 422s the same key
 * with different bytes. Pass one key per file selection and reuse it across
 * retries of that selection — a fresh key per attempt uploads a duplicate row
 * and orphans a file. Omitted (as IdentifyPage does) the endpoint behaves
 * exactly as before.
 */
export async function uploadPostImage(
  imageFile: File,
  alt?: string,
  idempotencyKey?: string,
  /** The forum the image is for (todo 677): the server checks `attach` there.
   * Omitted (IdentifyPage), the upload is accepted as before. */
  forumId?: string | number
): Promise<UploadedImage> {
  const formData = new FormData();
  formData.append('image', imageFile);
  const trimmedAlt = alt?.trim();
  if (trimmedAlt) formData.append('alt', trimmedAlt);
  if (forumId != null && forumId !== '') formData.append('forum_id', String(forumId));
  const response = await csrfFetch(`${FORUM_BASE}/images/`, {
    method: 'POST',
    headers: {
      Accept: 'application/json',
      ...idempotencyHeader(idempotencyKey),
    },
    body: formData,
  });
  if (!response.ok) {
    const error = await response.json().catch(() => ({ message: 'Upload failed' }));
    throw new Error(error.detail || error.message || `HTTP ${response.status}`);
  }
  return response.json() as Promise<UploadedImage>;
}

/**
 * The caller's OWN previously-uploaded forum images, newest first (todo 374).
 *
 * Powers "choose from your photos" in the composer instead of forcing a fresh
 * upload every time. The backend (`MyForumImagesView`) already scopes this to
 * `uploaded_by_user=request.user` — Wagtail's `choose` permission is
 * collection-wide, but a PERSONAL library rather than a shared browse of
 * everyone's photos is this forum's product decision. The client must not
 * re-filter: doing so would silently hide images on any future change to that
 * scoping, and the server is the only place that can enforce it anyway.
 *
 * 403 means "not a Forum Member" — a real state the endpoint enforces, not an
 * error to swallow. It is distinguishable here because `authenticatedFetch`
 * throws `ForumApiError` carrying `.status`; callers branch on it so the UI can
 * say so rather than showing an empty grid that reads as "you have no photos".
 *
 * CURSOR NOTE: DRF cursor `next`/`previous` are absolute URLs and are passed
 * through unchanged — see fetchThreads. Cursor pagination returns no `count`,
 * so `meta.count` is 0 here; `next` is the only "is there more" signal.
 */
export async function listMyForumImages(
  options: { cursor?: string } = {}
): Promise<PaginatedResponse<UploadedImage>> {
  const { cursor } = options;
  const url = cursor || `${FORUM_BASE}/images/mine/`;
  const data = await authenticatedFetch<{
    results: UploadedImage[];
    next?: string | null;
    previous?: string | null;
  }>(url);
  return {
    items: data.results ?? [],
    meta: { count: 0, next: data.next, previous: data.previous },
  };
}

/**
 * Delete one of the caller's own forum images (todo 374). 204 on success.
 *
 * Deleting a row that a live post still references is SAFE and deliberately not
 * blocked: an `image` body block resolves a missing id to null at read time and
 * `ForumIdentificationAttachment.image` is SET_NULL, so both already render a
 * no-photo fallback. No cascade, no post rewrite. The UI must still say this
 * out loud before confirming — "removed from your photos" and "removed from
 * posts you already published" are the same action here, and a user who does
 * not know that will be surprised by it.
 *
 * Throws `ForumApiError` with `.status` 403 (not the owner and not a moderator)
 * or 404 (no such image, or not in the forum collection).
 */
export async function deleteForumImage(imageId: number): Promise<void> {
  await authenticatedFetch<void>(`${FORUM_BASE}/images/${imageId}/`, {
    method: 'DELETE',
  });
}

// ---------------------------------------------------------------------------
// Search
// ---------------------------------------------------------------------------

export async function searchForum(options: SearchForumOptions): Promise<SearchForumResponse> {
  const { q, category, page, signal } = options;
  if (!q || q.trim() === '') throw new Error('Search query is required');
  const params = new URLSearchParams({ q: q.trim() });
  if (category) params.set('board', category);
  if (page && page > 1) params.set('page', String(page));
  const data = await authenticatedFetch<{
    topics: BackendSearchTopic[];
    posts: BackendSearchPost[];
    topics_has_more?: boolean;
    posts_has_more?: boolean;
  }>(`${FORUM_BASE}/search/?${params}`, { signal });
  const threads = (data.topics || []).map(mapSearchTopicToThread);
  const posts = (data.posts || []).map(mapSearchPostToPost);
  // Each section is paginated (PAGE_SIZE per page); *_has_more says whether a
  // further page exists. total_* are this page's lengths — SearchPage sums the
  // accumulated results across Load More.
  return {
    query: q.trim(),
    threads,
    posts,
    total_threads: threads.length,
    total_posts: posts.length,
    has_more_threads: data.topics_has_more ?? false,
    has_more_posts: data.posts_has_more ?? false,
  };
}

// ---------------------------------------------------------------------------
// Landing page — event hero + "Your season" (Task 9)
// ---------------------------------------------------------------------------

/** Fetch the current user's all-time forum stats ("Your season" cards). Auth required. */
export async function fetchMyStats(): Promise<ForumMyStats> {
  return authenticatedFetch<ForumMyStats>(`${FORUM_BASE}/me/stats/`);
}

/** Fetch the most recently active topics for the landing rail / event hero. Public. */
export async function fetchRecentTopics(limit = 5): Promise<RecentTopic[]> {
  const data = await authenticatedFetch<{ results: RecentTopic[] }>(
    `${FORUM_BASE}/topics/recent/?limit=${limit}`
  );
  return data.results || [];
}

/** Fetch the community's expert roster. Public. */
export async function fetchExperts(): Promise<ForumExpert[]> {
  const data = await authenticatedFetch<{ results: ForumExpert[] }>(`${FORUM_BASE}/users/experts/`);
  return data.results || [];
}

/** Fetch the currently-featured landing-page event hero, or `{topic: null}`. Public. */
export async function fetchEventHero(): Promise<EventHero> {
  return authenticatedFetch<EventHero>(`${FORUM_BASE}/event/`);
}

// ---------------------------------------------------------------------------
// AI composer assist (todo 275 / M14)
// ---------------------------------------------------------------------------

/**
 * Error from the compose-assist endpoint, carrying the HTTP status and the
 * backend's machine-readable `code`.
 *
 * `authenticatedFetch` collapses every failure to a bare `Error`, which is fine
 * for endpoints whose only failure mode is "it broke". Here the failure kind IS
 * the product behaviour, and the composer permanently stops offering its button
 * for a permanent failure but not a transient one.
 *
 * **`permanent` deliberately does NOT include a bare 503.** The endpoint returns
 * 503 for three different reasons and only one is permanent: the feature flag
 * being off (`code: "disabled"`), versus a provider error, timeout, or empty
 * completion (`code: "unavailable"`). Latching on the status meant a single
 * provider blip disabled the button for the whole tab, with a tooltip blaming
 * the user's account — and the session-scoped latch below made that stick
 * (todo 275 code review).
 */
export class ComposeAssistError extends Error {
  readonly status: number;
  /** Backend discriminator: 'disabled' | 'unavailable' | undefined (non-503). */
  readonly code?: string;
  /** True only when retrying can never succeed for this user/deployment. */
  readonly permanent: boolean;

  constructor(status: number, message: string, code?: string) {
    super(message);
    this.name = 'ComposeAssistError';
    this.status = status;
    this.code = code;
    // 403 = not a premium account (permanent until the identity changes:
    // AuthContext clears every latch through resetAllCapabilityLatches in
    // ./capabilityLatch).
    // 503 = permanent ONLY when the deployment has the feature off.
    this.permanent = status === 403 || code === 'disabled';
  }
}

/**
 * Session-scoped latch: once the server has said this account/deployment can
 * never use compose assist (403/503), remember it rather than in component
 * state. The reply composer is remounted (`key={composerKey}`) after every post,
 * which resets component state — so a per-instance flag would re-offer, and
 * re-fail, the button on every reply. Session-lifetime API capability, so it
 * lives with the API client rather than in a component.
 *
 * Written by the caller (which already branches on `ComposeAssistError.permanent`)
 * rather than inside `improveDraft`, so there is exactly one place that decides
 * "permanent" and the flag is still set when a test stubs the request out.
 *
 * The flag itself lives in the keyed registry (`./capabilityLatch`, todo 433),
 * where `AuthContext` clears every capability with one call. These named
 * wrappers stay: the components and the tests read "compose assist is
 * unavailable" better than a string key, and churning their call sites would
 * buy nothing.
 */
export function isComposeAssistUnavailable(): boolean {
  return isCapabilityUnavailable('composeAssist');
}

export function markComposeAssistUnavailable(): void {
  markCapabilityUnavailable('composeAssist');
}

/**
 * Clear the latch — tests, between cases in a file (module state otherwise
 * leaks). Production goes through `resetAllCapabilityLatches` in `AuthContext`
 * on every auth-state change: the 403 latch means "this ACCOUNT is not
 * premium", so it must not outlive the account. Without that, a non-premium
 * user who clicks the button, then upgrades or logs out and back in as someone
 * else in the same SPA session (no page reload), keeps a permanently disabled
 * button the server would now allow (todo 275 code review).
 */
export function resetComposeAssistAvailability(): void {
  resetCapabilityAvailability('composeAssist');
}

/**
 * Ask the backend to improve the current draft. Returns PLAIN TEXT — the caller
 * must insert it as a text node, never as HTML (see the endpoint's contract in
 * apps/forum_host/compose_assist.py).
 *
 * Ships inert: the endpoint 503s until FORUM_COMPOSE_ASSIST_ENABLED is set, and
 * 403s for non-premium accounts. Both are surfaced to the user verbatim rather
 * than swallowed, so nobody is left clicking a silently dead button.
 */
export async function improveDraft(draftHtml: string): Promise<string> {
  const response = await csrfFetch(`${FORUM_BASE}/compose/assist/`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify({ text: draftHtml }),
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new ComposeAssistError(
      response.status,
      body.detail || body.message || `HTTP ${response.status}`,
      body.code
    );
  }
  const data = (await response.json()) as { text?: string };
  const text = (data.text || '').trim();
  if (!text) throw new ComposeAssistError(response.status, 'AI assist returned nothing.');
  return text;
}

// ---------------------------------------------------------------------------
// RAG plant-care answers (todo 289 / M13)
// ---------------------------------------------------------------------------

/**
 * Error from the plant-care ask endpoint — same contract as `ComposeAssistError`
 * (status + backend `code`, `permanent` only when retrying can never work),
 * plus 401: `/forum/search` is PUBLIC, so an anonymous visitor sees the
 * affordance and the server's 401 teaches. For a SIGNED-IN user the same 401
 * is an expired access cookie, so `PlantCareAskPanel` checks the auth state
 * before honouring `permanent` on a 401 (todo 433). A bare 503 is transient
 * (`code: "unavailable"` covers a provider blip AND an exhausted retrieval
 * budget); only `code: "disabled"` means the deployment has the feature off.
 */
export class RagError extends Error {
  readonly status: number;
  /** Backend discriminator: 'disabled' | 'unavailable' | undefined (non-503). */
  readonly code?: string;
  /** True only when retrying can never succeed for this visitor/deployment. */
  readonly permanent: boolean;

  constructor(status: number, message: string, code?: string) {
    super(message);
    this.name = 'RagError';
    this.status = status;
    this.code = code;
    this.permanent = status === 401 || status === 403 || code === 'disabled';
  }
}

/**
 * Session-scoped latch, the compose-assist pattern: once the server has said
 * this visitor/deployment can never ask (401/403/disabled), remember it here
 * so a remounted panel does not re-offer and re-fail. Cleared by `AuthContext`
 * on every auth-state change — a 401/403 latch is about the ACCOUNT and must
 * not outlive it — and by tests.
 */
export function isPlantCareAskUnavailable(): boolean {
  return isCapabilityUnavailable('plantCareAsk');
}

export function markPlantCareAskUnavailable(): void {
  markCapabilityUnavailable('plantCareAsk');
}

export function resetPlantCareAskAvailability(): void {
  resetCapabilityAvailability('plantCareAsk');
}

const PLANT_CARE_STATUSES: ReadonlySet<string> = new Set([
  'answered',
  'passages_only',
  'no_information',
  'referral',
]);

/**
 * Ask a plant-care question answered ONLY from this site's blog + forum. The
 * envelope is status-discriminated (see `PlantCareAnswer`); "no information"
 * and a blocked question are results, not errors. Ships inert: the endpoint
 * 503s `code: "disabled"` until FORUM_RAG_ENABLED is set.
 */
export async function askPlantCare(question: string): Promise<PlantCareAnswer> {
  const response = await csrfFetch(`${FORUM_BASE}/care/ask/`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Accept: 'application/json',
    },
    body: JSON.stringify({ question }),
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new RagError(
      response.status,
      body.detail || body.message || `HTTP ${response.status}`,
      body.code
    );
  }
  const data = (await response.json()) as Partial<PlantCareAnswer>;
  if (!data || typeof data.status !== 'string' || !PLANT_CARE_STATUSES.has(data.status)) {
    throw new RagError(response.status, 'Plant-care answer came back in an unknown shape.');
  }
  return data as PlantCareAnswer;
}

// ---------------------------------------------------------------------------
// AI thread summary (todo 414; backend todo 255 slice 3 / H14)
// ---------------------------------------------------------------------------

/**
 * Error from the thread-summary endpoint — the compose-assist contract (status
 * + backend `code`, `permanent` only when retrying can never work) plus
 * `retryAfter`: the endpoint's 30/h bucket counts every POLL, so a 429 is a
 * real outcome of normal use and the caller says when to come back. There is
 * no feature flag on this endpoint, so no 503 `disabled` case.
 */
export class TopicSummaryError extends Error {
  readonly status: number;
  readonly code?: string;
  /** Seconds from a 429's `Retry-After` header; null otherwise. */
  readonly retryAfter: number | null;
  /**
   * 403 only (not a premium account). NOT 401: the panel renders for signed-in
   * users only, so a 401 is an expired access cookie (the refresh timer is
   * throttled in background tabs and stops during sleep) — latching it would
   * hide a paid feature from a premium user until reload (PR #816 review).
   */
  readonly permanent: boolean;

  constructor(status: number, message: string, code?: string, retryAfter: number | null = null) {
    super(message);
    this.name = 'TopicSummaryError';
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
    this.permanent = status === 403;
  }
}

/**
 * Session-scoped latch, the compose-assist pattern: the web has no client-side
 * premium flag (the auth user payload carries none), so the server's 403 is
 * what tells us — remembered here so a remounted panel (a new thread) does not
 * re-offer the button. Cleared by `AuthContext` on every identity change.
 */
export function isTopicSummaryUnavailable(): boolean {
  return isCapabilityUnavailable('topicSummary');
}

export function markTopicSummaryUnavailable(): void {
  markCapabilityUnavailable('topicSummary');
}

export function resetTopicSummaryAvailability(): void {
  resetCapabilityAvailability('topicSummary');
}

/**
 * One GET of a topic's AI summary. Returns `pending` on a 202 — the caller
 * polls (sparingly: polls spend the same 30/h bucket as clicks).
 */
export async function fetchTopicSummary(
  topicId: number,
  signal?: AbortSignal
): Promise<TopicSummary> {
  const response = await fetch(`${FORUM_BASE}/topics/${topicId}/summary/`, {
    method: 'GET',
    credentials: 'include',
    headers: { Accept: 'application/json' },
    signal,
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    throw new TopicSummaryError(
      response.status,
      body.message || body.detail || `HTTP ${response.status}`,
      body.code,
      response.status === 429 ? readRetryAfter(response) : null
    );
  }
  const data: unknown = await response.json();
  if (!isTopicSummary(data)) {
    throw new TopicSummaryError(response.status, 'Thread summary came back in an unknown shape.');
  }
  return data;
}

function isTopicSummary(value: unknown): value is TopicSummary {
  if (typeof value !== 'object' || value === null) return false;
  const { status, summary } = value as { status?: unknown; summary?: unknown };
  if (status === 'pending' || status === 'too_short') return true;
  // A blank "ready" would render an empty card as if it were the summary.
  return status === 'ready' && typeof summary === 'string' && summary.trim() !== '';
}

/** Report an answered plant-care answer as wrong (moderator review loop). */
export async function reportPlantCareAnswer(answerId: number, detail: string): Promise<void> {
  await authenticatedFetch<{ reported: boolean }>(
    `${FORUM_BASE}/care/answers/${answerId}/report/`,
    { method: 'POST', body: JSON.stringify({ detail }) }
  );
}
