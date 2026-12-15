import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import * as forumService from './forumService';
import { resetAllCapabilityLatches } from './capabilityLatch';
import {
  fetchCategories,
  fetchForumCategory,
  fetchForums,
  fetchForum,
  fetchForumTopicTemplate,
  unlockForum,
  fetchThreads,
  fetchThread,
  createThread,
  fetchPosts,
  fetchPost,
  createPost,
  updatePost,
  deletePost,
  toggleReaction,
  subscribeToTopic,
  markSolution,
  clearSolution,
  unsubscribeFromTopic,
  blockUser,
  unblockUser,
  fetchBlockedUsers,
  fetchMyForumProfile,
  updateMyForumProfile,
  uploadPostImage,
  listMyForumImages,
  deleteForumImage,
  ForumApiError,
  searchForum,
  searchForumUsers,
  improveDraft,
  fetchLinkPreview,
  askPlantCare,
  reportPlantCareAnswer,
  reportPost,
  RagError,
  ComposeAssistError,
  fetchTopicSummary,
  TopicSummaryError,
  markForumRead,
  markAllForumsRead,
  saveCollapsedCategories,
  setForumWatchLevel,
  fetchForumRow,
} from './forumService';
import { clearCsrfToken } from '../utils/csrf';
import type {
  BackendAuthor,
  BackendPost,
  BackendTopicDetail,
  BackendTopicListItem,
} from './forumMappers';
import type { ForumMyProfile } from '../types/forum';

// Lets one test make the shared URL rule reject everything, to prove
// fetchLinkPreview defers to it (todo 438). A plain wrapper, not vi.fn: the
// config's mockReset would wipe a vi.fn implementation between tests.
const urlGate = vi.hoisted(() => ({ rejectAll: false }));
vi.mock('../utils/externalUrl', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../utils/externalUrl')>();
  return {
    ...actual,
    safeExternalUrl: (...args: Parameters<typeof actual.safeExternalUrl>) =>
      urlGate.rejectAll ? null : actual.safeExternalUrl(...args),
  };
});

// ---------------------------------------------------------------------------
// Backend fixture shapes (wagtail_forum contract)
// ---------------------------------------------------------------------------

const backendBoard = {
  id: 3,
  title: 'Plant Care',
  slug: 'plant-care',
  description: 'Tips',
  topic_count: 2,
  post_count: 9,
};

// The unified author object (serialize_forum_author, todo 257 H26): never a
// bare username string, and trust_level is a number.
const backendAuthor: BackendAuthor = {
  username: 'jdoe',
  display_name: 'Jane Doe',
  avatar: null,
  trust_level: 1,
};

// What mapAuthor should produce from backendAuthor.
const mappedAuthor = {
  username: 'jdoe',
  display_name: 'Jane Doe',
  avatar: null,
  trust_level: 1,
};

const backendTopicListItem: BackendTopicListItem = {
  id: 12,
  title: 'Succulent help',
  slug: 'succulent-help',
  author: backendAuthor,
  is_pinned: false,
  is_closed: false,
  locked: false,
  reply_count: 4,
  view_count: 99,
  last_post_at: '2026-01-02T00:00:00Z',
  last_post_author: backendAuthor,
  is_unread: false,
};

const backendTopicDetail: BackendTopicDetail = {
  id: 12,
  title: 'Succulent help',
  slug: 'succulent-help',
  board: { id: 3, slug: 'plant-care', title: 'Plant Care' },
  author: backendAuthor,
  is_pinned: false,
  is_closed: false,
  locked: false,
  reply_count: 4,
  view_count: 99,
  created_at: '2026-01-01T00:00:00Z',
  last_post_at: '2026-01-02T00:00:00Z',
  last_post_author: backendAuthor,
  opening_post_id: 50,
  is_subscribed: true,
  is_bookmarked: false,
};

const backendPost: BackendPost = {
  id: 50,
  topic_id: 12,
  author: backendAuthor,
  body: [{ type: 'paragraph', value: 'hello', id: 'blk-1' }],
  created_at: '2026-01-01T00:00:00Z',
  updated_at: '2026-01-01T00:00:00Z',
  edited_at: null,
  is_opening_post: false,
  status: 'live',
  reaction_counts: {},
  can_edit: false,
  can_delete: false,
  can_report: true,
};

// GET/PATCH me/profile/ (MeProfileSerializer). `avatar_id`/`fcm_token` are
// write-only and never appear in a response.
const backendMyProfile: ForumMyProfile = {
  display_name: 'Jane Doe',
  bio: '',
  signature: '',
  title: '',
  trust_level: 1,
  post_count: 3,
  capabilities: { can_react: true, can_reply: true, can_create_topic: true },
  avatar: null,
  digest_frequency: 'off',
  // Resolved on read (todo 343): ONLY the cells with a delivery path
  // (wagtail_forum preferences.NOTIFICATION_MATRIX). Email exists for reply,
  // mention, quote and solution since todo 624 (off by default except reply);
  // new_topic is push only (todo 672).
  notification_preferences: {
    reply: { push: true, email: true },
    mention: { push: true, email: false },
    quote: { push: true, email: false },
    solution: { push: true, email: false },
    new_topic: { push: true },
  },
};

// ---------------------------------------------------------------------------
// Test harness
// ---------------------------------------------------------------------------

let fetchMock: ReturnType<typeof vi.fn>;
let cookie: string;

beforeEach(() => {
  fetchMock = vi.fn();
  global.fetch = fetchMock as unknown as typeof fetch;
  cookie = 'csrftoken=test-csrf-token';
  Object.defineProperty(document, 'cookie', {
    get: () => cookie,
    set: (v: string) => {
      cookie = v;
    },
    configurable: true,
  });
  clearCsrfToken();
  document.head.querySelector('meta[name="csrf-token"]')?.remove();
  const meta = document.createElement('meta');
  meta.setAttribute('name', 'csrf-token');
  meta.setAttribute('content', 'test-csrf-token');
  document.head.appendChild(meta);
  vi.clearAllMocks();
});

afterEach(() => {
  clearCsrfToken();
  document.head.querySelector('meta[name="csrf-token"]')?.remove();
  vi.restoreAllMocks();
});

function okJson(body: unknown) {
  return { ok: true, status: 200, json: async () => body };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

describe('forumService (wagtail_forum API contract)', () => {
  // --- Read marks (todo 671) ------------------------------------------------

  it('markForumRead POSTs to the forum’s read/ endpoint', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ marked_at: '2026-10-30T00:00:00Z' }));
    await markForumRead('plant-care');
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/\/api\/v1\/forum\/boards\/plant-care\/read\/$/),
      expect.objectContaining({ method: 'POST', credentials: 'include' })
    );
  });

  it('saveCollapsedCategories PUTs the whole list to me/collapsed-categories/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ collapsed_categories: [3, 1] }));
    await expect(saveCollapsedCategories([3, 1])).resolves.toEqual([3, 1]);
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/\/api\/v1\/forum\/me\/collapsed-categories\/$/),
      expect.objectContaining({
        method: 'PUT',
        body: JSON.stringify({ collapsed_categories: [3, 1] }),
      })
    );
  });

  // --- Watch levels, forum rows, upload forum id (todos 669, 672, 677, 681) --

  it('setForumWatchLevel PUTs the level and DELETE clears it', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ level: 'tracking' }));
    await expect(setForumWatchLevel('ferns', 'tracking')).resolves.toBe('tracking');
    expect(fetchMock).toHaveBeenLastCalledWith(
      expect.stringMatching(/\/api\/v1\/forum\/boards\/ferns\/subscription\/$/),
      expect.objectContaining({ method: 'PUT', body: JSON.stringify({ level: 'tracking' }) })
    );
    fetchMock.mockResolvedValueOnce(okJson({ level: null }));
    await expect(setForumWatchLevel('ferns', null)).resolves.toBeNull();
    expect(fetchMock).toHaveBeenLastCalledWith(
      expect.stringMatching(/\/boards\/ferns\/subscription\/$/),
      expect.objectContaining({ method: 'DELETE' })
    );
  });

  it('fetchForumRow maps the row’s display settings, capabilities and watch level', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        results: [
          {
            id: 1,
            title: 'Plants',
            slug: 'plants',
            position: 0,
            topic_count: 0,
            post_count: 0,
            last_post_at: null,
            icon: '🪴',
            colour: 'bloom',
            forums: [
              {
                id: 7,
                title: 'Ferns',
                slug: 'ferns',
                is_closed: true,
                rules: 'Be kind.',
                rules_url: 'https://example.com/rules',
                icon: '🌿',
                colour: 'sage',
                image_url: null,
                topics_per_page: 10,
                default_sort: '-created_at',
                theme: 'moss',
                can_post: false,
                can_reply: true,
                can_poll: false,
                can_attach: true,
                watch_level: 'tracking',
                unread_count: 3,
              },
            ],
          },
        ],
      })
    );
    const row = await fetchForumRow(7);
    expect(row).toMatchObject({
      id: '7',
      is_closed: true,
      rules: 'Be kind.',
      rules_url: 'https://example.com/rules',
      icon: '🌿',
      colour: 'sage',
      default_sort: '-created_at',
      theme: 'moss',
      capabilities: { can_post: false, can_reply: true, can_poll: false, can_attach: true },
      watch_level: 'tracking',
      unread_count: 3,
    });
  });

  it('fetchForumRow is null when the fetch fails', async () => {
    fetchMock.mockRejectedValueOnce(new Error('down'));
    await expect(fetchForumRow(7)).resolves.toBeNull();
  });

  it('uploadPostImage sends forum_id only when given', async () => {
    const file = new File(['x'], 'a.jpg', { type: 'image/jpeg' });
    fetchMock.mockResolvedValue(okJson({ id: 1, url: 'u' }));
    await uploadPostImage(file, '', undefined, 7);
    expect((fetchMock.mock.calls.at(-1)![1].body as FormData).get('forum_id')).toBe('7');
    await uploadPostImage(file);
    expect((fetchMock.mock.calls.at(-1)![1].body as FormData).has('forum_id')).toBe(false);
  });

  it('markAllForumsRead POSTs to read-all/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ marked_at: '2026-10-30T00:00:00Z' }));
    await markAllForumsRead();
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/\/api\/v1\/forum\/read-all\/$/),
      expect.objectContaining({ method: 'POST', credentials: 'include' })
    );
  });

  it('fetchCategories maps link rows and unread flags', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        results: [
          {
            id: 1,
            title: 'Plants',
            slug: 'plants',
            position: 0,
            topic_count: 0,
            post_count: 0,
            last_post_at: null,
            has_unread: true,
            forums: [{ ...backendBoard, has_unread: true }],
            links: [
              {
                id: 9,
                title: 'Shop',
                slug: 'shop',
                description: '',
                link_url: 'https://shop.example.com/',
                track_clicks: false,
                click_count: null,
              },
            ],
          },
        ],
      })
    );
    const [category] = await fetchCategories();
    expect(category.has_unread).toBe(true);
    expect(category.forums[0].has_unread).toBe(true);
    expect(category.links).toEqual([
      {
        id: '9',
        name: 'Shop',
        slug: 'shop',
        description: '',
        link_url: 'https://shop.example.com/',
        track_clicks: false,
        click_count: null,
      },
    ]);
  });

  // --- Categories (boards) --------------------------------------------------

  it('fetchForums hits /boards/ and maps board→category', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [backendBoard] }));
    const result = await fetchForums();
    expect(result[0]).toMatchObject({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      thread_count: 2,
      post_count: 9,
    });
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/api/v1/forum/boards/'),
      expect.objectContaining({ credentials: 'include' })
    );
  });

  it('fetchForum resolves by integer id from /boards/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [backendBoard] }));
    const c = await fetchForum(3);
    expect(c.id).toBe('3');
    expect(c.slug).toBe('plant-care');
  });

  it('fetchForum throws when id not found', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [backendBoard] }));
    await expect(fetchForum(999)).rejects.toThrow('Forum not found');
  });

  it('fetchCategories hits /categories/ and maps each category with its forums (todo 665)', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        results: [
          {
            id: 1,
            title: 'Indoor plants',
            slug: 'indoor',
            description: '',
            position: 0,
            topic_count: 2,
            post_count: 9,
            last_post_at: null,
            forums: [backendBoard],
          },
        ],
      })
    );
    const [category] = await fetchCategories();
    expect(category).toMatchObject({
      id: '1',
      name: 'Indoor plants',
      slug: 'indoor',
      thread_count: 2,
      post_count: 9,
      last_post_at: null,
    });
    expect(category.forums.map((f) => f.id)).toEqual(['3']);
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/api/v1/forum/categories/'),
      expect.objectContaining({ credentials: 'include' })
    );
  });

  it('fetchForumCategory finds the category holding a forum, null when none or on failure', async () => {
    const page = {
      results: [
        {
          id: 1,
          title: 'Indoor plants',
          slug: 'indoor',
          position: 0,
          topic_count: 2,
          post_count: 9,
          last_post_at: null,
          forums: [backendBoard],
        },
      ],
    };
    fetchMock.mockResolvedValueOnce(okJson(page));
    expect((await fetchForumCategory(3))?.name).toBe('Indoor plants');
    fetchMock.mockResolvedValueOnce(okJson(page));
    expect(await fetchForumCategory(999)).toBeNull();
    fetchMock.mockResolvedValueOnce({ ok: false, status: 500, json: async () => ({}) });
    expect(await fetchForumCategory(3)).toBeNull();
  });

  // --- Threads (topics) -----------------------------------------------------

  it('fetchThreads hits /boards/{board}/topics/ and maps list items', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendTopicListItem], next: null, previous: null })
    );
    const result = await fetchThreads({ board: 'plant-care' });
    expect(result.items[0]).toMatchObject({
      id: '12',
      title: 'Succulent help',
      post_count: 4,
      view_count: 99,
    });
    expect(result.items[0].author).toEqual(mappedAuthor);
    expect(result.meta.next).toBeNull();
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/boards/plant-care/topics/'),
      expect.any(Object)
    );
  });

  it('fetchThreads throws when board is omitted', async () => {
    await expect(fetchThreads()).rejects.toThrow('A board slug is required');
  });

  it('fetchThreads uses cursor URL directly (absolute URL, no double-prefix)', async () => {
    // DRF cursor `next` is an absolute URL. authenticatedFetch passes the url
    // arg straight to fetch() with no base prepended — so the absolute URL
    // must reach fetch() unchanged.
    const absoluteCursor = 'http://localhost:8000/api/v1/forum/topics/12/posts/?cursor=abc123';
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendTopicListItem], next: null, previous: null })
    );
    await fetchThreads({ board: 'plant-care', cursor: absoluteCursor });
    expect(fetchMock).toHaveBeenCalledWith(absoluteCursor, expect.any(Object));
  });

  it('fetchThreads appends ?sort= when a sort is provided (filter alters the request)', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendTopicListItem], next: null, previous: null })
    );
    await fetchThreads({ board: 'plant-care', sort: '-view_count' });
    const [url] = fetchMock.mock.calls[0];
    expect(url).toContain('/boards/plant-care/topics/?sort=-view_count');
  });

  it('fetchThreads omits ?sort= when no sort is provided', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendTopicListItem], next: null, previous: null })
    );
    await fetchThreads({ board: 'plant-care' });
    const [url] = fetchMock.mock.calls[0];
    expect(url).not.toContain('sort=');
  });

  it('fetchThreads does not append ?sort= onto an absolute cursor URL', async () => {
    // The cursor already encodes the active ordering server-side, so a cursor
    // request must pass through unchanged (no double sort param).
    const absoluteCursor =
      'http://localhost:8000/api/v1/forum/boards/plant-care/topics/?cursor=abc';
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendTopicListItem], next: null, previous: null })
    );
    await fetchThreads({ board: 'plant-care', cursor: absoluteCursor, sort: '-view_count' });
    expect(fetchMock).toHaveBeenCalledWith(absoluteCursor, expect.any(Object));
  });

  // --- Thread detail --------------------------------------------------------

  it('fetchThread hits /topics/{id}/ and maps detail shape', async () => {
    fetchMock.mockResolvedValueOnce(okJson(backendTopicDetail));
    const t = await fetchThread(12);
    expect(t).toMatchObject({
      id: '12',
      title: 'Succulent help',
      post_count: 4,
      is_subscribed: true,
    });
    expect(t.category).toMatchObject({ id: '3', slug: 'plant-care' });
    expect(t.author).toEqual(mappedAuthor);
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/topics/12/'),
      expect.any(Object)
    );
  });

  it('fetchThread peek reads append ?peek=1 (no view count / read marker, todo 346)', async () => {
    fetchMock.mockResolvedValueOnce(okJson(backendTopicDetail));
    await fetchThread(12, { peek: true });
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringMatching(/\/topics\/12\/\?peek=1$/),
      expect.any(Object)
    );
    fetchMock.mockResolvedValueOnce(okJson(backendTopicDetail));
    await fetchThread(12);
    expect(fetchMock).toHaveBeenLastCalledWith(
      expect.stringMatching(/\/topics\/12\/$/),
      expect.any(Object)
    );
  });

  // --- Posts ----------------------------------------------------------------

  it('fetchPosts hits /topics/{id}/posts/ and maps posts', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [backendPost], next: null, previous: null }));
    const result = await fetchPosts({ thread: 12 });
    expect(result.items[0]).toMatchObject({ id: '50', thread: '12' });
    expect(result.items[0].author).toEqual(mappedAuthor);
    expect(result.items[0].body).toHaveLength(1);
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/topics/12/posts/'),
      expect.any(Object)
    );
  });

  it('fetchPosts uses absolute cursor URL directly (no double-prefix)', async () => {
    const absoluteCursor = 'http://localhost:8000/api/v1/forum/topics/12/posts/?cursor=xyz789';
    fetchMock.mockResolvedValueOnce(okJson({ results: [backendPost], next: null, previous: null }));
    await fetchPosts({ thread: 12, cursor: absoluteCursor });
    expect(fetchMock).toHaveBeenCalledWith(absoluteCursor, expect.any(Object));
  });

  it('fetchPosts asks for pageSize on the first page only (audit F202)', async () => {
    fetchMock.mockResolvedValue(okJson({ results: [backendPost], next: null, previous: null }));
    await fetchPosts({ thread: 12, pageSize: 100 });
    expect(fetchMock).toHaveBeenLastCalledWith(
      expect.stringMatching(/\/topics\/12\/posts\/\?page_size=100$/),
      expect.any(Object)
    );
    const cursor = 'http://localhost:8000/api/v1/forum/topics/12/posts/?cursor=c&page_size=100';
    await fetchPosts({ thread: 12, cursor, pageSize: 100 });
    expect(fetchMock).toHaveBeenLastCalledWith(cursor, expect.any(Object));
  });

  it('fetchPosts throws when thread is missing', async () => {
    // @ts-expect-error — intentionally passing bad args to test runtime guard
    await expect(fetchPosts({})).rejects.toThrow('Thread id is required');
  });

  it('fetchPosts carries cursor links in meta', async () => {
    const nextUrl = 'http://localhost:8000/api/v1/forum/topics/12/posts/?cursor=next';
    fetchMock.mockResolvedValueOnce(
      okJson({ results: [backendPost], next: nextUrl, previous: null })
    );
    const result = await fetchPosts({ thread: 12 });
    expect(result.meta.next).toBe(nextUrl);
    expect(result.meta.previous).toBeNull();
  });

  it('fetchLinkPreview requests authenticated metadata for the pasted URL', async () => {
    const preview = {
      url: 'https://www.facebook.com/example/posts/1',
      title: 'A post',
      description: 'A description',
      image_url: 'https://cdn.example.com/preview.jpg',
      site_name: 'Facebook',
      domain: 'www.facebook.com',
      available: true,
    };
    fetchMock.mockResolvedValueOnce(okJson(preview));
    const controller = new AbortController();

    const result = await fetchLinkPreview(preview.url, controller.signal);

    expect(result).toEqual(preview);
    const [url, options] = fetchMock.mock.calls[0];
    expect(url).toContain(
      '/link-preview/?url=https%3A%2F%2Fwww.facebook.com%2Fexample%2Fposts%2F1'
    );
    expect(options.signal).toBe(controller.signal);
  });

  it('fetchLinkPreview rejects non-http URLs before making a request', async () => {
    await expect(fetchLinkPreview('javascript:alert(1)')).rejects.toThrow(
      'Link preview URL is invalid'
    );
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('fetchLinkPreview uses the shared safeExternalUrl rule, not a copy (todo 438)', async () => {
    urlGate.rejectAll = true;
    try {
      await expect(fetchLinkPreview('https://example.com/a')).rejects.toThrow(
        'Link preview URL is invalid'
      );
    } finally {
      urlGate.rejectAll = false;
    }
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('fetchLinkPreview rejects credentials and sends the trimmed, unnormalised URL', async () => {
    await expect(fetchLinkPreview('https://u:p@example.com/')).rejects.toThrow(
      'Link preview URL is invalid'
    );
    await expect(fetchLinkPreview('ftp://example.com/x')).rejects.toThrow(
      'Link preview URL is invalid'
    );
    expect(fetchMock).not.toHaveBeenCalled();

    fetchMock.mockResolvedValueOnce(okJson({ url: 'https://EXAMPLE.com', available: false }));
    await fetchLinkPreview('  https://EXAMPLE.com  ');
    // Not "https://example.com/": the server gets what the author wrote.
    expect(fetchMock.mock.calls[0][0]).toContain('?url=https%3A%2F%2FEXAMPLE.com');
    expect(fetchMock.mock.calls[0][0]).not.toContain('EXAMPLE.com%2F');
  });

  // --- Search ---------------------------------------------------------------

  it('searchForum hits /search/?q= and maps topics→threads, posts→posts', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        topics: [
          {
            id: 12,
            slug: 'succulent-help',
            title: 'Succulent help',
            reply_count: 4,
            view_count: 99,
            last_post_at: '2026-01-02T00:00:00Z',
            board_id: 3,
            board_slug: 'plant-care',
          },
        ],
        posts: [
          {
            id: 50,
            topic_id: 12,
            topic_title: 'Succulent help',
            topic_slug: 'succulent-help',
            board_id: 3,
            board_slug: 'plant-care',
            excerpt: 'hello',
          },
        ],
      })
    );
    const r = await searchForum({ q: 'succ' });
    expect(r.threads[0].id).toBe('12');
    expect(r.posts[0].id).toBe('50');
    expect(r.posts[0].thread).toBe('12');
    expect(r.posts[0].content_raw).toBe('hello');
    expect(r.total_threads).toBe(1);
    expect(r.total_posts).toBe(1);
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('/search/?q=succ'),
      expect.any(Object)
    );
  });

  it('searchForum rejects empty queries', async () => {
    await expect(searchForum({ q: '   ' })).rejects.toThrow('Search query is required');
  });

  it('searchForum sends the category as ?board= and total_threads matches array length', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        topics: [
          {
            id: 31,
            slug: 'tomato-blight',
            title: 'Blight-resistant tomatoes',
            reply_count: 3,
            view_count: 12,
            last_post_at: '2026-07-01T10:00:00Z',
            board_id: 54,
            board_slug: 'general-discussion',
          },
        ],
        posts: [],
      })
    );
    const r = await searchForum({ q: 'tomato', category: 'general-discussion' });
    expect(fetchMock).toHaveBeenCalledWith(
      expect.stringContaining('board=general-discussion'),
      expect.any(Object)
    );
    expect(r.total_threads).toBe(r.threads.length);
    expect(r.total_threads).toBe(1);
  });

  it('searchForum sends ?page= only when page > 1', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ topics: [], posts: [] }));
    await searchForum({ q: 'succ', page: 2 });
    expect(fetchMock.mock.calls[0][0]).toContain('page=2');

    fetchMock.mockResolvedValueOnce(okJson({ topics: [], posts: [] }));
    await searchForum({ q: 'succ', page: 1 });
    expect(fetchMock.mock.calls[1][0]).not.toContain('page=');
  });

  it('searchForum parses topics_has_more/posts_has_more into has_more flags', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ topics: [], posts: [], topics_has_more: true, posts_has_more: false })
    );
    const r = await searchForum({ q: 'succ' });
    expect(r.has_more_threads).toBe(true);
    expect(r.has_more_posts).toBe(false);
  });

  it('searchForum defaults has_more flags to false when the backend omits them', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ topics: [], posts: [] }));
    const r = await searchForum({ q: 'succ' });
    expect(r.has_more_threads).toBe(false);
    expect(r.has_more_posts).toBe(false);
  });

  // --- Write functions (structurally intact, Phase 2) -----------------------

  it('createThread posts to /boards/{slug}/topics/ with {title, slug, body[]}', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ id: 12, slug: 'succulent-help', status: 'published' })
    );
    const r = await createThread({
      boardSlug: 'plant-care',
      title: 'Succulent help!',
      body: [{ type: 'paragraph', value: '<p>hi</p>' }],
    });
    expect(r).toEqual({ id: '12', slug: 'succulent-help', status: 'published' });
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/boards/plant-care/topics/');
    expect(opts.method).toBe('POST');
    expect(JSON.parse(opts.body)).toEqual({
      title: 'Succulent help!',
      slug: 'succulent-help',
      body: [{ type: 'paragraph', value: '<p>hi</p>' }],
    });
  });

  it("createPost and updatePost carry the server's refusal of a quote (audit F3)", async () => {
    const message = 'A quote must match the post it quotes.';
    const refusal = () =>
      ({
        ok: false,
        status: 400,
        json: async () => ({ error: true, message, errors: { body: [message] } }),
      }) as Response;
    const body = [{ type: 'post_quote' as const, value: { post: 7, text: 'invented' } }];
    fetchMock.mockResolvedValueOnce(refusal()).mockResolvedValueOnce(refusal());
    await expect(createPost({ thread: 12, body })).rejects.toThrow(message);
    await expect(updatePost('55', { body })).rejects.toThrow(message);
  });

  it('createThread nests an identification snapshot when one is attached (M6)', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ id: 12, slug: 'what-is-this', status: 'published' }));
    const identification = {
      image_id: 42,
      provider: 'plant_id',
      candidates: [
        { name: 'Swiss cheese plant', scientific_name: 'Monstera deliciosa', confidence: 0.82 },
      ],
    };
    await createThread({
      boardSlug: 'plant-care',
      title: 'What is this?',
      body: [{ type: 'paragraph', value: '<p>hi</p>' }],
      identification,
    });
    expect(JSON.parse(fetchMock.mock.calls[0][1].body)).toEqual({
      title: 'What is this?',
      slug: 'what-is-this',
      body: [{ type: 'paragraph', value: '<p>hi</p>' }],
      identification,
    });
  });

  it('createThread omits the identification key entirely when there is none', async () => {
    // The common compose must not gain a `"identification": null` on the wire.
    fetchMock.mockResolvedValueOnce(okJson({ id: 12, slug: 'plain', status: 'published' }));
    await createThread({
      boardSlug: 'plant-care',
      title: 'Plain',
      body: [{ type: 'paragraph', value: '<p>hi</p>' }],
      identification: null,
    });
    expect(JSON.parse(fetchMock.mock.calls[0][1].body)).not.toHaveProperty('identification');
  });

  it('createPost posts to /topics/{id}/posts/ with {body[]}', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ id: 51, status: 'pending' }));
    const r = await createPost({ thread: 12, body: [{ type: 'paragraph', value: '<p>hi</p>' }] });
    expect(r).toEqual({ id: '51', status: 'pending' });
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/topics/12/posts/');
    expect(opts.method).toBe('POST');
    expect(JSON.parse(opts.body)).toEqual({ body: [{ type: 'paragraph', value: '<p>hi</p>' }] });
  });

  it('updatePost PATCHes /posts/{id}/ with {body[]} and returns {post, status}', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ ...backendPost, id: 50, topic_id: 77, moderation_status: 'published' })
    );
    const r = await updatePost('50', { body: [{ type: 'paragraph', value: '<p>edited</p>' }] });
    expect(r.status).toBe('published');
    expect(r.post.id).toBe('50');
    expect(r.post.thread).toBe('77');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/posts/50/');
    expect(opts.method).toBe('PATCH');
    expect(JSON.parse(opts.body)).toEqual({
      body: [{ type: 'paragraph', value: '<p>edited</p>' }],
    });
  });

  it('fetchPost GETs /posts/{id}/ with credentials and maps it to its topic', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ ...backendPost, id: 7, topic_id: 77 }));
    const post = await fetchPost('7');
    expect(post?.id).toBe('7');
    expect(post?.thread).toBe('77');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toMatch(/\/api\/v1\/forum\/posts\/7\/$/);
    expect(opts.credentials).toBe('include');
    expect(opts.method).toBeUndefined();
  });

  it('fetchPost resolves to null on 404 (the viewer cannot see it)', async () => {
    fetchMock.mockResolvedValueOnce({ ok: false, status: 404, json: async () => ({}) });
    await expect(fetchPost('7')).resolves.toBeNull();
  });

  it('fetchPost rejects on a 500', async () => {
    fetchMock.mockResolvedValueOnce({ ok: false, status: 500, json: async () => ({}) });
    await expect(fetchPost('7')).rejects.toBeInstanceOf(ForumApiError);
  });

  it('deletePost DELETEs /posts/{id}/ (no /delete/ suffix)', async () => {
    fetchMock.mockResolvedValueOnce({ ok: true, status: 204, json: async () => undefined });
    await deletePost('50');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toMatch(/\/posts\/50\/$/);
    expect(opts.method).toBe('DELETE');
  });

  it('toggleReaction posts {type} and returns {reaction_counts, reacted}', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ reaction_counts: { like: 3 }, reacted: true }));
    const r = await toggleReaction('50', 'like');
    expect(r).toEqual({ reaction_counts: { like: 3 }, reacted: true });
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/posts/50/reactions/');
    expect(opts.method).toBe('POST');
    expect(JSON.parse(opts.body)).toEqual({ type: 'like' });
  });

  it('subscribeToTopic POSTs to /topics/{id}/subscription/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ subscribed: true }));
    await subscribeToTopic(12);
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/topics/12/subscription/');
    expect(opts.method).toBe('POST');
  });

  it('unsubscribeFromTopic DELETEs /topics/{id}/subscription/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ subscribed: false }));
    await unsubscribeFromTopic(12);
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/topics/12/subscription/');
    expect(opts.method).toBe('DELETE');
  });

  it('blockUser POSTs to /users/{username}/block/ (todo 284/M9)', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ blocked: true }));
    await blockUser('noisy-neighbor');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/users/noisy-neighbor/block/');
    expect(opts.method).toBe('POST');
  });

  it('unblockUser DELETEs /users/{username}/block/', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ blocked: false }));
    await unblockUser('noisy-neighbor');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/users/noisy-neighbor/block/');
    expect(opts.method).toBe('DELETE');
  });

  it('fetchBlockedUsers GETs /me/blocks/', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson([
        {
          username: 'noisy-neighbor',
          display_name: 'Noisy Neighbor',
          avatar: null,
          trust_level: 1,
          title: '',
          blocked_at: '2026-08-01T00:00:00Z',
        },
      ])
    );
    const result = await fetchBlockedUsers();
    const [url] = fetchMock.mock.calls[0];
    expect(url).toContain('/me/blocks/');
    expect(result).toHaveLength(1);
    expect(result[0].username).toBe('noisy-neighbor');
  });

  it('fetchMyForumProfile GETs /me/profile/ (todo 340)', async () => {
    fetchMock.mockResolvedValueOnce(okJson(backendMyProfile));
    const result = await fetchMyForumProfile();
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/me/profile/');
    expect(init.method).toBeUndefined(); // GET
    expect(result.digest_frequency).toBe('off');
    expect(result.display_name).toBe('Jane Doe');
    expect(result.notification_preferences).toStrictEqual({
      reply: { push: true, email: true },
      mention: { push: true, email: false },
      quote: { push: true, email: false },
      solution: { push: true, email: false },
      new_topic: { push: true },
    });
  });

  it('updateMyForumProfile sends a PARTIAL notification matrix as-is — only the toggled cell (todo 343)', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({
        ...backendMyProfile,
        notification_preferences: {
          ...backendMyProfile.notification_preferences,
          mention: { push: false, email: false },
        },
      })
    );
    const result = await updateMyForumProfile({
      notification_preferences: { mention: { push: false } },
    });
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/me/profile/');
    expect(init.method).toBe('PATCH');
    expect(JSON.parse(init.body)).toStrictEqual({
      notification_preferences: { mention: { push: false } },
    });
    // The response carries the full resolved matrix, not the partial we sent.
    expect(result.notification_preferences?.mention).toStrictEqual({ push: false, email: false });
    expect(result.notification_preferences?.reply).toStrictEqual({ push: true, email: true });
  });

  it('updateMyForumProfile PATCHes /me/profile/ with a JSON body and returns the updated profile', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ ...backendMyProfile, digest_frequency: 'weekly' }));
    const result = await updateMyForumProfile({ digest_frequency: 'weekly' });
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/me/profile/');
    expect(init.method).toBe('PATCH');
    expect(JSON.parse(init.body)).toEqual({ digest_frequency: 'weekly' });
    expect(init.credentials).toBe('include');
    expect(init.headers['X-CSRFToken']).toBe('test-csrf-token');
    expect(result.digest_frequency).toBe('weekly');
  });

  it('markSolution POSTs the post id to /topics/{id}/solution/', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ is_solved: true, solved_post_id: 77, solved_at: '2026-07-31T10:00:00Z' })
    );
    const result = await markSolution(12, 77);
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/topics/12/solution/');
    expect(opts.method).toBe('POST');
    expect(JSON.parse(opts.body)).toEqual({ post_id: 77 });
    expect(result.solved_post_id).toBe(77);
  });

  it('clearSolution DELETEs /topics/{id}/solution/', async () => {
    fetchMock.mockResolvedValueOnce(
      okJson({ is_solved: false, solved_post_id: null, solved_at: null })
    );
    const result = await clearSolution(12);
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/topics/12/solution/');
    expect(opts.method).toBe('DELETE');
    expect(result.is_solved).toBe(false);
  });

  it('searchForumUsers GETs /users/search/?q=<query>', async () => {
    fetchMock.mockResolvedValueOnce(okJson([{ username: 'alice', display_name: 'Alice' }]));
    const results = await searchForumUsers('ali');
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/users/search/?q=ali');
    expect(opts.method ?? 'GET').toBe('GET');
    expect(results).toEqual([{ username: 'alice', display_name: 'Alice' }]);
  });

  it('searchForumUsers URL-encodes the query', async () => {
    fetchMock.mockResolvedValueOnce(okJson([]));
    await searchForumUsers('a b');
    const [url] = fetchMock.mock.calls[0];
    expect(url).toContain('q=a%20b');
  });

  it('uploadPostImage POSTs FormData (field "image") to the topic-independent /images/ route', async () => {
    const file = new File(['x'], 'a.jpg', { type: 'image/jpeg' });
    fetchMock.mockResolvedValueOnce(
      okJson({ id: 7, url: 'http://x/a.jpg', alt: 'a.jpg', width: 800, height: 600 })
    );
    const img = await uploadPostImage(file);
    expect(img).toEqual({ id: 7, url: 'http://x/a.jpg', alt: 'a.jpg', width: 800, height: 600 });
    const [url, opts] = fetchMock.mock.calls[0];
    expect(url).toContain('/api/v1/forum/images/');
    expect(opts.body).toBeInstanceOf(FormData);
    expect((opts.body as FormData).has('image')).toBe(true);
    // No alt argument → no alt part, so the request is byte-identical to the
    // pre-M7 shape.
    expect((opts.body as FormData).has('alt')).toBe(false);
  });

  it('uploadPostImage sends author-supplied alt text as an "alt" part (M7)', async () => {
    const file = new File(['x'], 'IMG_2481.jpg', { type: 'image/jpeg' });
    fetchMock.mockResolvedValueOnce(
      okJson({ id: 7, url: 'http://x/a.jpg', alt: 'A fern frond', width: 800, height: 600 })
    );
    await uploadPostImage(file, '  A fern frond  ');
    const [, opts] = fetchMock.mock.calls[0];
    // Trimmed on the way out — the backend strips too, but sending clean data
    // keeps the stored value and the echoed value identical.
    expect((opts.body as FormData).get('alt')).toBe('A fern frond');
  });

  it('uploadPostImage omits the alt part when the author skipped it (M7)', async () => {
    const file = new File(['x'], 'a.jpg', { type: 'image/jpeg' });
    fetchMock.mockResolvedValueOnce(
      okJson({ id: 7, url: 'http://x/a.jpg', alt: '', width: 800, height: 600 })
    );
    await uploadPostImage(file, '   ');
    const [, opts] = fetchMock.mock.calls[0];
    // Whitespace-only is "no description", not a description made of spaces.
    expect((opts.body as FormData).has('alt')).toBe(false);
  });

  it('uploadPostImage sends Idempotency-Key only when given one (M36)', async () => {
    const file = new File(['x'], 'a.jpg', { type: 'image/jpeg' });
    fetchMock.mockResolvedValueOnce(
      okJson({ id: 7, url: 'http://x/a.jpg', alt: '', decorative: true, width: 8, height: 6 })
    );
    await uploadPostImage(file, '', 'key-abc-123');
    const [, withKey] = fetchMock.mock.calls[0];
    // The header is what activates the backend's replay path: a repeat of the
    // same key + bytes replays the original 201 instead of storing a second
    // image row and orphaning a file.
    expect(withKey.headers['Idempotency-Key']).toBe('key-abc-123');

    fetchMock.mockResolvedValueOnce(
      okJson({ id: 8, url: 'http://x/b.jpg', alt: '', decorative: true, width: 8, height: 6 })
    );
    await uploadPostImage(file);
    const [, withoutKey] = fetchMock.mock.calls[1];
    // Omitted (IdentifyPage's call shape) the request stays byte-identical to
    // the pre-M36 one — no empty header that the server would have to ignore.
    expect('Idempotency-Key' in withoutKey.headers).toBe(false);
  });

  // --- Error propagation ----------------------------------------------------

  it('propagates backend errors with detail', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: false,
      status: 429,
      json: async () => ({ detail: 'Rate limit exceeded' }),
    });
    await expect(
      createPost({ thread: 12, body: [{ type: 'paragraph', value: 'x' }] })
    ).rejects.toThrow('Rate limit exceeded');
  });

  it('propagates backend errors with canonical message field', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: false,
      status: 403,
      json: async () => ({ message: 'Permission denied' }),
    });
    await expect(
      createPost({ thread: 12, body: [{ type: 'paragraph', value: 'x' }] })
    ).rejects.toThrow('Permission denied');
  });

  // --- AI composer assist (todo 275 / M14) ----------------------------------

  it('improveDraft posts the draft and returns the trimmed rewrite', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: true,
      status: 200,
      json: async () => ({ text: '  Improved copy.  ' }),
    });
    await expect(improveDraft('<p>draft</p>')).resolves.toBe('Improved copy.');
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/api/v1/forum/compose/assist/');
    expect(init.method).toBe('POST');
    expect(JSON.parse(init.body)).toEqual({ text: '<p>draft</p>' });
    // Mutating request → CSRF header + cookie auth (web/CLAUDE.md convention).
    expect(init.headers['X-CSRFToken']).toBe('test-csrf-token');
    expect(init.credentials).toBe('include');
  });

  it('improveDraft marks only 403 and code:disabled as permanent', async () => {
    // A bare 503 must NOT be permanent: the endpoint returns it for a provider
    // error, a timeout and an empty completion as well as for the feature flag
    // being off, so latching on the status disabled the button on the first blip
    // (todo 275 code review). The `code` is the discriminator.
    for (const [status, code, permanent] of [
      [403, undefined, true], // not a premium account
      [503, 'disabled', true], // deployment has the feature off
      [503, 'unavailable', false], // provider error / timeout / empty completion
      [503, undefined, false], // unlabelled 503 → assume transient, don't give up
      [429, undefined, false], // at capacity, retry later
      [400, undefined, false], // bad draft
    ] as const) {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status,
        json: async () => ({ detail: `failed ${status}`, ...(code && { code }) }),
      });
      await expect(improveDraft('<p>draft</p>')).rejects.toMatchObject({
        name: 'ComposeAssistError',
        status,
        code,
        permanent,
        message: `failed ${status}`,
      });
    }
  });

  it('improveDraft rejects an empty rewrite rather than blanking the draft', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: true,
      status: 200,
      json: async () => ({ text: '   ' }),
    });
    await expect(improveDraft('<p>draft</p>')).rejects.toBeInstanceOf(ComposeAssistError);
  });

  // --- RAG plant-care answers (todo 289 / M13) --------------------------------

  it('askPlantCare posts the question with CSRF + cookie auth and returns the envelope', async () => {
    const envelope = {
      status: 'no_information',
      answer_id: null,
      sources: [],
    };
    fetchMock.mockResolvedValueOnce(okJson(envelope));
    await expect(askPlantCare('how often should I water a pothos')).resolves.toEqual(envelope);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/api/v1/forum/care/ask/');
    expect(init.method).toBe('POST');
    expect(JSON.parse(init.body)).toEqual({ question: 'how often should I water a pothos' });
    expect(init.headers['X-CSRFToken']).toBe('test-csrf-token');
    expect(init.credentials).toBe('include');
  });

  it('askPlantCare marks 401, 403 and code:disabled as permanent — never a bare 503', async () => {
    // Same contract as compose assist, plus 401: the search page is PUBLIC, so
    // an anonymous visitor sees the affordance and the server's 401 teaches.
    for (const [status, code, permanent] of [
      [401, undefined, true], // not signed in
      [403, undefined, true], // not a premium account
      [503, 'disabled', true], // deployment has the feature off
      [503, 'unavailable', false], // provider / retrieval blip — transient
      [503, undefined, false], // unlabelled 503 → assume transient
      [429, undefined, false], // throttle or budget, retry later
      [400, undefined, false], // bad question
    ] as const) {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status,
        json: async () => ({ detail: `failed ${status}`, ...(code && { code }) }),
      });
      await expect(askPlantCare('q')).rejects.toMatchObject({
        name: 'RagError',
        status,
        code,
        permanent,
        message: `failed ${status}`,
      });
    }
  });

  it('askPlantCare rejects an envelope without a known status', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ status: 'surprise' }));
    await expect(askPlantCare('q')).rejects.toBeInstanceOf(RagError);
  });

  it('reportPost omits an empty detail, which the server refuses (audit F142)', async () => {
    fetchMock.mockResolvedValue(okJson({ reported: true }));
    await reportPost('5', 'spam');
    expect(JSON.parse(fetchMock.mock.calls[0][1].body)).toEqual({ reason: 'spam' });
    await reportPost('5', 'spam', 'rude');
    expect(JSON.parse(fetchMock.mock.calls[1][1].body)).toEqual({ reason: 'spam', detail: 'rude' });
  });

  it('reportPlantCareAnswer posts the detail to the answer route', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ reported: true }));
    await expect(
      reportPlantCareAnswer(42, 'Pothos should not be watered daily')
    ).resolves.toBeUndefined();
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toContain('/api/v1/forum/care/answers/42/report/');
    expect(init.method).toBe('POST');
    expect(JSON.parse(init.body)).toEqual({ detail: 'Pothos should not be watered daily' });
    expect(init.headers['X-CSRFToken']).toBe('test-csrf-token');
  });

  // --- Thread summary (todo 414) --------------------------------------------

  it('fetchTopicSummary GETs /topics/{id}/summary/ with cookie auth and returns the envelope', async () => {
    const ready = {
      status: 'ready',
      summary: 'The thread settles on bottom-watering.',
      post_count: 4,
      generated_at: '2026-09-24T10:00:00+00:00',
    };
    fetchMock.mockResolvedValueOnce(okJson(ready));
    await expect(fetchTopicSummary(12)).resolves.toEqual(ready);
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toMatch(/\/api\/v1\/forum\/topics\/12\/summary\/$/);
    expect(init.method ?? 'GET').toBe('GET');
    expect(init.credentials).toBe('include');
  });

  it('fetchTopicSummary returns 202 pending and 200 too_short as results, not errors', async () => {
    fetchMock.mockResolvedValueOnce({
      ok: true,
      status: 202,
      json: async () => ({ status: 'pending' }),
    });
    await expect(fetchTopicSummary(12)).resolves.toEqual({ status: 'pending' });
    fetchMock.mockResolvedValueOnce(okJson({ status: 'too_short', post_count: 2 }));
    await expect(fetchTopicSummary(12)).resolves.toEqual({ status: 'too_short', post_count: 2 });
  });

  it('fetchTopicSummary marks only 403 permanent and reads Retry-After on 429', async () => {
    for (const [status, permanent, retryAfter] of [
      [401, false, null], // expired access cookie — never latched (PR #816 review)
      [403, true, null], // not a premium account
      [429, false, 3600], // 30/h bucket (polls count) — retry later
      [404, false, null], // restricted / missing topic
      [500, false, null],
    ] as const) {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status,
        headers: new Headers(status === 429 ? { 'Retry-After': '3600' } : {}),
        json: async () => ({ message: `failed ${status}`, code: 'x' }),
      });
      await expect(fetchTopicSummary(12)).rejects.toMatchObject({
        name: 'TopicSummaryError',
        status,
        permanent,
        retryAfter,
        message: `failed ${status}`,
      });
    }
  });

  it('fetchTopicSummary rejects an unknown status or a ready envelope with no summary', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ status: 'surprise' }));
    await expect(fetchTopicSummary(12)).rejects.toBeInstanceOf(TopicSummaryError);
    fetchMock.mockResolvedValueOnce(okJson({ status: 'ready', summary: '  ' }));
    await expect(fetchTopicSummary(12)).rejects.toBeInstanceOf(TopicSummaryError);
  });

  // --- My forum images (todo 374) -------------------------------------------

  describe('listMyForumImages / deleteForumImage (todo 374)', () => {
    const img = (id: number) => ({
      id,
      url: `http://x/${id}.jpg`,
      alt: `photo ${id}`,
      decorative: false,
      width: 800,
      height: 600,
    });

    it("lists the caller's own forum images from /images/mine/", async () => {
      fetchMock.mockResolvedValueOnce(
        okJson({ results: [img(1), img(2)], next: null, previous: null })
      );
      const page = await listMyForumImages();
      expect(page.items).toHaveLength(2);
      expect(page.items[0]).toEqual(img(1));
      const [url] = fetchMock.mock.calls[0];
      expect(url).toContain('/api/v1/forum/images/mine/');
    });

    it('passes a cursor URL through UNCHANGED rather than rebuilding it', async () => {
      // DRF cursor next/previous are absolute; authenticatedFetch hands its url
      // straight to fetch() with no base prepended (see fetchThreads). Rebuilding
      // would drop the opaque cursor and silently restart at page one.
      const cursor = 'http://api.test/api/v1/forum/images/mine/?cursor=cD0y';
      fetchMock.mockResolvedValueOnce(okJson({ results: [img(3)], next: null, previous: null }));
      await listMyForumImages({ cursor });
      expect(fetchMock.mock.calls[0][0]).toBe(cursor);
    });

    it('surfaces the next cursor so the caller knows more exist', async () => {
      const next = 'http://api.test/api/v1/forum/images/mine/?cursor=cD0z';
      fetchMock.mockResolvedValueOnce(okJson({ results: [img(1)], next, previous: null }));
      const page = await listMyForumImages();
      expect(page.meta.next).toBe(next);
    });

    it('tolerates a response with no results array', async () => {
      fetchMock.mockResolvedValueOnce(okJson({ next: null, previous: null }));
      const page = await listMyForumImages();
      expect(page.items).toEqual([]);
    });

    it('throws ForumApiError carrying status 403 so callers can tell "not a member" from "empty"', async () => {
      // The whole point: a 403 must be distinguishable from an empty library.
      // Branching on the MESSAGE would not work — DRF's PermissionDenied text
      // contains neither "403" nor "forbidden".
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 403,
        json: async () => ({ detail: 'You do not have permission to perform this action.' }),
      });
      await expect(listMyForumImages()).rejects.toMatchObject({
        name: 'ForumApiError',
        status: 403,
      });
    });

    it('deleteForumImage DELETEs the id and resolves on 204', async () => {
      fetchMock.mockResolvedValueOnce({ ok: true, status: 204, json: async () => undefined });
      await expect(deleteForumImage(7)).resolves.toBeUndefined();
      const [url, init] = fetchMock.mock.calls[0];
      expect(url).toContain('/api/v1/forum/images/7/');
      expect(init.method).toBe('DELETE');
      expect(init.headers['X-CSRFToken']).toBe('test-csrf-token');
    });

    it('deleteForumImage surfaces a 403 as ForumApiError (not the owner)', async () => {
      fetchMock.mockResolvedValueOnce({
        ok: false,
        status: 403,
        json: async () => ({ detail: 'You do not have permission to delete this image.' }),
      });
      await expect(deleteForumImage(7)).rejects.toBeInstanceOf(ForumApiError);
    });
  });
});

/**
 * Capability latch wrappers (todo 554). Each feature's named wrappers must map
 * to its OWN registry key: pointing the plant-care wrappers at
 * 'composeAssist' left every consumer test green (each reads its own wrappers
 * self-consistently) while a plant-care 403 would hide the compose-assist
 * button.
 */
describe('capability latch wrappers', () => {
  const capabilities = [
    {
      name: 'compose assist',
      is: forumService.isComposeAssistUnavailable,
      mark: forumService.markComposeAssistUnavailable,
      reset: forumService.resetComposeAssistAvailability,
    },
    {
      name: 'plant-care ask',
      is: forumService.isPlantCareAskUnavailable,
      mark: forumService.markPlantCareAskUnavailable,
      reset: forumService.resetPlantCareAskAvailability,
    },
    {
      name: 'topic summary',
      is: forumService.isTopicSummaryUnavailable,
      mark: forumService.markTopicSummaryUnavailable,
      reset: forumService.resetTopicSummaryAvailability,
    },
  ];

  beforeEach(() => {
    resetAllCapabilityLatches();
  });

  it.each(capabilities)('$name latches only its own capability', ({ is, mark }) => {
    mark();

    for (const other of capabilities) {
      expect(other.is()).toBe(other.is === is);
    }
  });

  it.each(capabilities)('$name reset clears only its own capability', ({ reset }) => {
    for (const capability of capabilities) capability.mark();

    reset();

    for (const other of capabilities) {
      expect(other.is()).toBe(other.reset !== reset);
    }
  });
});

describe('password forums and topic templates (todos 678, 680)', () => {
  const lockedCategory = {
    id: 1,
    title: 'Clubs',
    slug: 'clubs',
    description: '',
    position: 0,
    topic_count: 0,
    post_count: 0,
    last_post_at: null,
    forums: [
      {
        id: 9,
        title: 'Club',
        slug: 'club',
        is_locked: true,
        topic_template: 'Line one\nLine two',
        moderators: ['ann'],
      },
    ],
  };

  it('fetchForum finds a locked forum on the category index', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [] }));
    fetchMock.mockResolvedValueOnce(okJson({ results: [lockedCategory] }));

    const forum = await fetchForum(9);

    expect(forum.is_locked).toBe(true);
    expect(forum.moderators).toEqual(['ann']);
  });

  it('fetchForumTopicTemplate reads the forum row of the category index', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ results: [lockedCategory] }));

    expect(await fetchForumTopicTemplate('9')).toBe('Line one\nLine two');
  });

  it('unlockForum posts the password to the unlock endpoint', async () => {
    fetchMock.mockResolvedValueOnce(okJson({ unlocked: true }));

    await unlockForum('club', 'fake-pass');

    const [url, init] = fetchMock.mock.calls.at(-1) as [string, RequestInit];
    expect(url).toMatch(/\/boards\/club\/unlock\/$/);
    expect(init.method).toBe('POST');
    // An obviously fake test value.
    expect(JSON.parse(init.body as string)).toEqual({ password: 'fake-pass' }); // pragma: allowlist secret
  });
});
