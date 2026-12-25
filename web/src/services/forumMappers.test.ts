import { describe, it, expect } from 'vitest';
import {
  mapBoardToForum,
  mapTopicListItemToThread,
  mapTopicDetailToThread,
  mapPostToPost,
  mapSearchTopicToThread,
  mapSearchPostToPost,
  type BackendSearchTopic,
  type BackendTopicDetail,
  type BackendTopicListItem,
} from './forumMappers';
import type { ThreadEvent } from '../types/events';

describe('forumMappers (wagtail_forum contract)', () => {
  // -------------------------------------------------------------------------
  // Boards → Forum
  // -------------------------------------------------------------------------

  it('mapBoardToForum maps id, title→name, slug, counts', () => {
    const c = mapBoardToForum({
      id: 3,
      title: 'Plant Care',
      slug: 'plant-care',
      description: 'Tips',
      topic_count: 10,
      post_count: 42,
    });
    expect(c).toMatchObject({
      id: '3',
      name: 'Plant Care',
      slug: 'plant-care',
      description: 'Tips',
      thread_count: 10,
      post_count: 42,
    });
  });

  it('mapBoardToForum defaults counts to 0 when absent', () => {
    const c = mapBoardToForum({ id: 1, title: 'X', slug: 'x' });
    expect(c.thread_count).toBe(0);
    expect(c.post_count).toBe(0);
  });

  // -------------------------------------------------------------------------
  // TopicListItem → Thread
  // -------------------------------------------------------------------------

  it('mapTopicListItemToThread maps core fields', () => {
    const t = mapTopicListItemToThread({
      id: 12,
      title: 'Succulent help',
      slug: 'succulent-help',
      author: {
        username: 'jdoe',
        display_name: 'Jane Doe',
        avatar: 'http://x/media/a.jpg',
        trust_level: 2,
      },
      is_pinned: false,
      is_closed: false,
      locked: false,
      reply_count: 4,
      view_count: 99,
      last_post_at: '2026-01-02T00:00:00Z',
      last_post_author: null,
      is_unread: false,
    });
    expect(t).toMatchObject({
      id: '12',
      title: 'Succulent help',
      slug: 'succulent-help',
      post_count: 4,
      view_count: 99,
      last_activity_at: '2026-01-02T00:00:00Z',
      is_pinned: false,
      is_locked: false,
    });
    // Unified author object (todo 257 H26): username, display_name, avatar.
    expect(t.author.username).toBe('jdoe');
    expect(t.author.display_name).toBe('Jane Doe');
    expect(t.author.avatar).toBe('http://x/media/a.jpg');
    expect(t.author.trust_level).toBe(2);
  });

  it('mapTopicListItemToThread maps the [deleted] sentinel author', () => {
    const t = mapTopicListItemToThread({
      id: 1,
      title: 'T',
      slug: 't',
      // Backend sends the [deleted] sentinel OBJECT for a deleted author (M41).
      author: { username: '[deleted]', display_name: '[deleted]', avatar: null, trust_level: null },
      is_pinned: false,
      is_closed: false,
      locked: false,
      reply_count: 0,
      view_count: 0,
      last_post_at: null,
      last_post_author: null,
      is_unread: false,
    });
    expect(t.author.username).toBe('[deleted]');
    expect(t.author.avatar).toBeNull();
  });

  it('mapTopicListItemToThread passes through is_unread', () => {
    const base = {
      id: 1,
      title: 'T',
      slug: 't',
      author: { username: 'u', display_name: 'U', avatar: null, trust_level: null },
      is_pinned: false,
      is_closed: false,
      locked: false,
      reply_count: 0,
      view_count: 0,
      last_post_at: null,
      last_post_author: null,
    };
    expect(mapTopicListItemToThread({ ...base, is_unread: true }).is_unread).toBe(true);
    expect(mapTopicListItemToThread({ ...base, is_unread: false }).is_unread).toBe(false);
  });

  it('mapTopicListItemToThread maps is_closed OR locked → is_locked', () => {
    const base = {
      id: 1,
      title: 'T',
      slug: 't',
      author: { username: 'u', display_name: 'U', avatar: null, trust_level: null },
      is_pinned: false,
      is_closed: true,
      locked: false,
      reply_count: 0,
      view_count: 0,
      last_post_at: null,
      last_post_author: null,
      is_unread: false,
    };
    expect(mapTopicListItemToThread(base).is_locked).toBe(true);
    // Wagtail-locked but open: previously invisible in lists (audit 2026-07-11 L3)
    expect(mapTopicListItemToThread({ ...base, is_closed: false, locked: true }).is_locked).toBe(
      true
    );
    expect(mapTopicListItemToThread({ ...base, is_closed: false, locked: false }).is_locked).toBe(
      false
    );
    expect(mapTopicListItemToThread({ ...base, is_pinned: true }).is_pinned).toBe(true);
  });

  // -------------------------------------------------------------------------
  // TopicDetail → Thread
  // -------------------------------------------------------------------------

  it('mapTopicDetailToThread maps board→category and all fields', () => {
    const t = mapTopicDetailToThread({
      id: 12,
      title: 'Succulent help',
      slug: 'succulent-help',
      board: { id: 3, slug: 'plant-care', title: 'Plant Care' },
      author: { username: 'jdoe', display_name: 'Jane Doe', avatar: null, trust_level: 2 },
      is_pinned: true,
      is_closed: false,
      locked: false,
      reply_count: 5,
      view_count: 99,
      created_at: '2026-01-01T00:00:00Z',
      last_post_at: '2026-01-02T00:00:00Z',
      last_post_author: null,
      opening_post_id: 50,
      is_subscribed: true,
      is_bookmarked: true,
    });
    expect(t).toMatchObject({
      id: '12',
      title: 'Succulent help',
      slug: 'succulent-help',
      created_at: '2026-01-01T00:00:00Z',
      last_activity_at: '2026-01-02T00:00:00Z',
      post_count: 5,
      view_count: 99,
      is_pinned: true,
      is_locked: false,
      is_subscribed: true,
      is_bookmarked: true,
    });
    expect(t.category).toMatchObject({ id: '3', slug: 'plant-care', name: 'Plant Care' });
  });

  it('mapTopicDetailToThread treats locked=true as is_locked', () => {
    const t = mapTopicDetailToThread({
      id: 1,
      title: 'T',
      slug: 't',
      board: { id: 1, slug: 'b', title: 'B' },
      author: { username: '[deleted]', display_name: '[deleted]', avatar: null, trust_level: null },
      is_pinned: false,
      is_closed: false,
      locked: true,
      reply_count: 0,
      view_count: 0,
      created_at: '2026-01-01T00:00:00Z',
      last_post_at: null,
      last_post_author: null,
      opening_post_id: null,
      is_subscribed: false,
      is_bookmarked: false,
    });
    expect(t.is_locked).toBe(true);
  });

  it('mapTopicDetailToThread carries the identification snapshot through (M6)', () => {
    const identification = {
      image: { id: 7, url: 'http://x/p.jpg', alt: 'p.jpg', width: 800, height: 600 },
      provider: 'plant_id',
      candidates: [
        { name: 'Swiss cheese plant', scientific_name: 'Monstera deliciosa', confidence: 0.82 },
      ],
      created_at: '2026-07-31T10:00:00Z',
    };
    const t = mapTopicDetailToThread({
      id: 1,
      title: 'T',
      slug: 't',
      board: { id: 1, slug: 'b', title: 'B' },
      author: { username: 'jdoe', display_name: 'Jane Doe', avatar: null, trust_level: 2 },
      is_pinned: false,
      is_closed: false,
      locked: false,
      reply_count: 0,
      view_count: 0,
      created_at: '2026-01-01T00:00:00Z',
      last_post_at: null,
      last_post_author: null,
      opening_post_id: null,
      is_subscribed: false,
      is_bookmarked: false,
      identification,
    });
    expect(t.identification).toEqual(identification);
  });

  it('mapTopicDetailToThread nulls the identification when the backend omits it', () => {
    // Collapses "pre-M6 backend" and "no snapshot on this topic" into the one
    // state the card cares about: nothing to render.
    const t = mapTopicDetailToThread({
      id: 1,
      title: 'T',
      slug: 't',
      board: { id: 1, slug: 'b', title: 'B' },
      author: { username: 'jdoe', display_name: 'Jane Doe', avatar: null, trust_level: 2 },
      is_pinned: false,
      is_closed: false,
      locked: false,
      reply_count: 0,
      view_count: 0,
      created_at: '2026-01-01T00:00:00Z',
      last_post_at: null,
      last_post_author: null,
      opening_post_id: null,
      is_subscribed: false,
      is_bookmarked: false,
    });
    expect(t.identification).toBeNull();
  });

  // -------------------------------------------------------------------------
  // BackendPost → Post
  // -------------------------------------------------------------------------

  it('mapPostToPost maps id, thread, author object, body, reaction_counts', () => {
    const p = mapPostToPost(
      {
        id: 50,
        topic_id: 12,
        author: {
          username: 'jdoe',
          display_name: 'Jane Doe',
          avatar: 'http://x/media/jane.jpg',
          trust_level: 2,
        },
        body: [{ type: 'paragraph', value: 'hello', id: 'blk-1' }],
        created_at: '2026-01-01T00:00:00Z',
        updated_at: '2026-01-01T00:00:00Z',
        edited_at: null,
        is_opening_post: true,
        status: 'live',
        reaction_counts: { like: 3 },
        reacted: ['like'],
        can_edit: true,
        can_delete: false,
        can_report: true,
      },
      '12'
    );
    expect(p).toMatchObject({
      id: '50',
      thread: '12',
      is_first_post: true,
      is_active: true,
      reaction_counts: { like: 3 },
      reacted: ['like'],
      can_edit: true,
      can_delete: false,
      can_report: true,
    });
    expect(p.author.username).toBe('jdoe');
    expect(p.author.display_name).toBe('Jane Doe');
    expect(p.author.trust_level).toBe(2);
    expect(p.author.avatar).toBe('http://x/media/jane.jpg');
    expect(p.body).toHaveLength(1);
    expect(p.body?.[0].type).toBe('paragraph');
  });

  it('mapPostToPost maps [deleted] author object', () => {
    const p = mapPostToPost(
      {
        id: 51,
        topic_id: 12,
        author: {
          username: '[deleted]',
          display_name: '[deleted]',
          avatar: null,
          trust_level: null,
        },
        body: [],
        created_at: '2026-01-01T00:00:00Z',
        is_opening_post: false,
        status: 'live',
        reaction_counts: {},
        can_edit: false,
        can_delete: false,
        can_report: false,
      },
      '12'
    );
    expect(p.author?.username).toBe('[deleted]');
    expect(p.author?.display_name).toBe('[deleted]');
  });

  it('mapPostToPost sets is_active=false for pending posts', () => {
    const p = mapPostToPost(
      {
        id: 52,
        topic_id: 12,
        author: { username: 'u', display_name: 'U', avatar: null, trust_level: null },
        body: [],
        created_at: '2026-01-01T00:00:00Z',
        is_opening_post: false,
        status: 'pending',
        reaction_counts: {},
        can_edit: false,
        can_delete: false,
        can_report: false,
      },
      '12'
    );
    expect(p.is_active).toBe(false);
    expect(p.reacted).toEqual([]); // absent in payload → defaults to []
  });

  it('mapPostToPost carries is_blocked/can_block (todo 284/M9)', () => {
    const p = mapPostToPost(
      {
        id: 53,
        topic_id: 12,
        author: { username: 'u', display_name: 'U', avatar: null, trust_level: null },
        body: [],
        created_at: '2026-01-01T00:00:00Z',
        is_opening_post: false,
        status: 'live',
        reaction_counts: {},
        can_edit: false,
        can_delete: false,
        can_report: false,
        is_blocked: true,
        can_block: true,
      },
      '12'
    );
    expect(p.is_blocked).toBe(true);
    expect(p.can_block).toBe(true);
  });

  it('mapPostToPost defaults is_blocked/can_block to false when absent', () => {
    const p = mapPostToPost(
      {
        id: 54,
        topic_id: 12,
        author: { username: 'u', display_name: 'U', avatar: null, trust_level: null },
        body: [],
        created_at: '2026-01-01T00:00:00Z',
        is_opening_post: false,
        status: 'live',
        reaction_counts: {},
        can_edit: false,
        can_delete: false,
        can_report: false,
      },
      '12'
    );
    expect(p.is_blocked).toBe(false);
    expect(p.can_block).toBe(false);
  });

  // -------------------------------------------------------------------------
  // Search mappers
  // -------------------------------------------------------------------------

  it('mapSearchTopicToThread maps id, title, slug', () => {
    const t = mapSearchTopicToThread({
      id: 7,
      slug: 'my-topic',
      title: 'My Topic',
      reply_count: 0,
      view_count: 0,
      last_post_at: null,
      is_pinned: false,
      board_id: 1,
      board_slug: 'general',
    });
    expect(t).toMatchObject({ id: '7', title: 'My Topic', slug: 'my-topic' });
  });

  it('mapSearchPostToPost maps id, topic_id→thread, excerpt→content_raw', () => {
    const p = mapSearchPostToPost({
      id: 99,
      topic_id: 7,
      topic_title: 'My Topic',
      topic_slug: 'my-topic',
      board_id: 1,
      board_slug: 'general',
      excerpt: 'Some excerpt',
    });
    expect(p).toMatchObject({ id: '99', thread: '7', content_raw: 'Some excerpt' });
    // Search results never carry these (todo 284/M9) — honest false sentinel,
    // not an omission (matches this file's can_edit/can_delete/can_report rule).
    expect(p.is_blocked).toBe(false);
    expect(p.can_block).toBe(false);
  });

  const backendSearchTopic = {
    id: 31,
    slug: 'tomato-blight',
    title: 'Blight-resistant tomatoes',
    reply_count: 3,
    view_count: 12,
    last_post_at: '2026-07-01T10:00:00Z',
    is_pinned: true,
    board_id: 54,
    board_slug: 'general-discussion',
  };

  it('mapSearchTopicToThread carries real metadata and board identity', () => {
    const thread = mapSearchTopicToThread(backendSearchTopic);
    expect(thread.post_count).toBe(3);
    expect(thread.view_count).toBe(12);
    expect(thread.last_activity_at).toBe('2026-07-01T10:00:00Z');
    expect(thread.category.id).toBe('54');
    expect(thread.category.slug).toBe('general-discussion');
    // M40 (todo 277): search hits carry the topic's own pinned state, so the
    // shared ThreadCard renders its badge the same way it does on a board list.
    // Both cases asserted — a `true`-only assertion also passes against a
    // hardcoded `is_pinned: true` in the mapper.
    expect(thread.is_pinned).toBe(true);
    expect(mapSearchTopicToThread({ ...backendSearchTopic, is_pinned: false }).is_pinned).toBe(
      false
    );
  });

  it('mapSearchTopicToThread carries the solved flag, defaulting to false when absent', () => {
    // Audit H6, same shape of assertion as is_pinned above: both cases, so a
    // hardcoded literal in the mapper could not pass. The absent case matters
    // because a pre-H6 backend omits the key entirely and the badge must then
    // read unsolved rather than undefined.
    expect(mapSearchTopicToThread({ ...backendSearchTopic, is_solved: true }).is_solved).toBe(true);
    expect(mapSearchTopicToThread({ ...backendSearchTopic, is_solved: false }).is_solved).toBe(
      false
    );
    expect(mapSearchTopicToThread(backendSearchTopic).is_solved).toBe(false);
  });

  it('mapSearchPostToPost carries topic and board identity for links', () => {
    const post = mapSearchPostToPost({
      id: 9,
      topic_id: 31,
      topic_title: 'Blight-resistant tomatoes',
      topic_slug: 'tomato-blight',
      board_id: 54,
      board_slug: 'general-discussion',
      excerpt: 'Mountain Magic is the real answer',
    });
    expect(post.topic_slug).toBe('tomato-blight');
    expect(post.board_id).toBe(54);
    expect(post.board_slug).toBe('general-discussion');
  });
});

describe("a thread's event", () => {
  const detail: BackendTopicDetail = {
    id: 3,
    title: 'Spring plant market',
    slug: 'spring-plant-market',
    board: { id: 2, slug: 'local-meetups', title: 'Local meetups' },
    author: { username: 'host', display_name: 'host', avatar: null, trust_level: 1 },
    is_pinned: false,
    is_closed: false,
    locked: false,
    reply_count: 0,
    view_count: 0,
    created_at: '2026-12-25T10:00:00Z',
    last_post_at: null,
    last_post_author: null,
    opening_post_id: 9,
    is_subscribed: false,
    is_bookmarked: false,
  };
  const card: ThreadEvent = {
    slug: 'spring-plant-market-dm3eha',
    title: 'Spring plant market',
    cover_url: null,
    category: { slug: 'market', name: 'Market' },
    venue_name: 'Community hall',
    city: 'Calgary',
    region: 'AB',
    country: 'CA',
    is_online: false,
    timezone: 'America/Edmonton',
    all_day: false,
    status: 'live',
    repeat_text: 'Every Saturday until May 22, 2027',
    host: { username: 'host', display_name: 'host', avatar_url: null },
    ended: false,
    next_date: {
      uuid: '4501dcc4-53d1-4633-b487-93cf9e1f48e0',
      starts_at: '2027-05-08T15:00:00Z',
      ends_at: '2027-05-08T19:00:00Z',
      local_start: '2027-05-08T09:00',
      local_end: '2027-05-08T13:00',
      local_date: '2027-05-08',
      cancelled: false,
      note: '',
      attending_count: 1,
      my_reply: 'attending',
    },
    last_date: null,
  };

  it.each<[string, ThreadEvent]>([
    ['the event card', card],
    ['that its event was removed', { status: 'removed' }],
  ])('carries %s', (_name, event) => {
    expect(mapTopicDetailToThread({ ...detail, event }).event).toEqual(event);
  });

  it.each([
    ['a member', { can_block: true, can_mark_solution: false }, true],
    ['its author', { can_block: false, can_mark_solution: true }, true],
    ['a guest', { can_block: false, can_mark_solution: false }, false],
  ])('tells whether the answer was for %s', (_who, can, expected) => {
    expect(mapTopicDetailToThread({ ...detail, ...can }).for_member).toBe(expected);
  });

  it('is null when the field is null or missing', () => {
    expect(mapTopicDetailToThread({ ...detail, event: null }).event).toBeNull();
    expect(mapTopicDetailToThread(detail).event).toBeNull();
  });

  it('is null on a list or search row, which carry none', () => {
    const { id, title, slug, author } = detail;
    const counts = { reply_count: 0, view_count: 0, last_post_at: null, is_pinned: false };
    const row: BackendTopicListItem = {
      ...{ id, title, slug, author, ...counts },
      is_closed: false,
      locked: false,
      last_post_author: null,
      is_unread: false,
    };
    const hit: BackendSearchTopic = {
      ...{ id, title, slug, ...counts },
      board_id: 2,
      board_slug: 'local-meetups',
    };
    expect(mapTopicListItemToThread(row).event).toBeNull();
    expect(mapSearchTopicToThread(hit).event).toBeNull();
  });
});
