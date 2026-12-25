import { useState, useEffect, useCallback, useRef, FormEvent } from 'react';
import { useParams, Link, useLocation, useNavigate } from 'react-router-dom';
import {
  Bell,
  BellOff,
  Bookmark,
  BookmarkCheck,
  Eye,
  Lock,
  MessagesSquare,
  Pin,
  Reply,
  Users,
} from 'lucide-react';
import {
  fetchThread,
  fetchThreads,
  fetchPosts,
  fetchPost,
  createPost,
  updatePost,
  deletePost,
  toggleReaction,
  reportPost,
  blockUser,
  unblockUser,
  muteUser,
  unmuteUser,
  subscribeToTopic,
  unsubscribeFromTopic,
  bookmarkTopic,
  unbookmarkTopic,
  markSolution,
  clearSolution,
  votePoll,
  ForumApiError,
} from '../../services/forumService';
import { parseLeadingId, userProfilePath, threadPath } from '../../utils/forumUrls';
import { DELETED_AUTHOR_USERNAME } from '../../utils/forumAuthor';
import {
  emptyDoc,
  isBlankDoc,
  isEmptyDoc,
  postQuoteNode,
  postQuoteText,
} from '../../utils/forumDoc';
import { draftKey, loadDraft, saveDraft, clearDraft } from '../../utils/forumDrafts';
import { useIdentitySwap } from '../../hooks/useIdentitySwap';
import { useIdempotencyKey } from '../../hooks/useIdempotencyKey';
import { specimenAvatar } from '../../utils/forumAvatars';
import PostCard from '../../components/forum/PostCard';
import ThreadEventCard from '../../components/forum/ThreadEventCard';
import IdentificationCard from '../../components/forum/IdentificationCard';
import PollCard from '../../components/forum/PollCard';
import ThreadSummaryPanel from '../../components/forum/ThreadSummaryPanel';
import ForumErrorState from '../../components/forum/ForumErrorState';
import NotFoundPage from '../NotFoundPage';
import TipTapEditor, { EditorPlaceholder } from '../../components/forum/LazyTipTapEditor';
import InlineError from '../../components/forum/InlineError';
import LiveToast from '../../components/forum/LiveToast';
import { ThreadDetailSkeleton } from '../../components/forum/ForumSkeleton';
import Button from '../../components/ui/Button';
import ConfirmDialog from '../../components/ui/ConfirmDialog';
import Avatar from '../../components/ui/Avatar';
import Timestamp from '../../components/ui/Timestamp';
import RailSlot, { RAIL_MEDIA_QUERY } from '../../components/layout/RailSlot';
import RailModule from '../../components/ui/RailModule';
import FromTheBlogModule from '../../components/forum/rail/FromTheBlogModule';
import { useAuth } from '../../contexts/AuthContext';
import { useAnnounce } from '../../contexts/AnnouncerContext';
import { useScrollToTop } from '../../hooks/useScrollToTop';
import { useMediaQuery } from '../../hooks/useMediaQuery';
import { useThreadEvent } from '../../hooks/useThreadEvent';
import { useTopicLive } from '../../hooks/useTopicLive';
import { useForumCategory } from '../../hooks/useForumCategory';
import { forumThemeAttr } from '../../utils/forumDisplay';
import {
  markMissingOutShown,
  mayShowMissingOut,
  takeLiveIntro,
  useLiveUpdatesEnabled,
} from '../../utils/liveUpdatesStore';
import { logger } from '../../utils/logger';
import PageMeta from '../../components/PageMeta';
import type { Thread, Post } from '@/types';
import type { LiveEvent, LiveToastSpec } from '@/types/forumLive';
import type { JSONContent } from '@tiptap/react';
import type { PaginatedResponse } from '@/types/forum';
import { sortsAfter } from '../../utils/postOrder';

const EDITOR_LOAD_ERROR = 'The editor could not be loaded. Check your connection and try again.';

/** The schema-based body converters, downloaded with the editor (audit F110). */
const loadForumBody = () =>
  import('../../utils/forumBody').catch((cause: unknown) => {
    throw new Error(EDITOR_LOAD_ERROR, { cause });
  });

/**
 * Whether the post with `postId` is the topic's accepted answer. The single
 * source for this coercion — the leaf node, the tape/banner styling, and the
 * mark/clear toggle must never disagree on it.
 */
function isSolvedPost(thread: Thread | null, postId: string): boolean {
  return String(thread?.solved_post_id ?? '') === postId;
}

// Posts are ordered oldest-first, so a brand-new reply is the NEWEST post and lands
// on the last cursor page. Reload every page through to the end after posting so the
// author actually sees their reply (refetching only page 1 would show the oldest 20).
const MAX_REFRESH_PAGES = 50; // safety bound for pathologically long threads
// The full walk reads the server's largest page, a fifth of the serial round
// trips at the default 20 (audit F202); 10 pages keeps the old 1000-post bound.
const WALK_PAGE_SIZE = 100;
const MAX_WALK_PAGES = 10;
async function collectAllPosts(threadId: number): Promise<{ items: Post[]; next: string | null }> {
  const items: Post[] = [];
  let cursor: string | undefined;
  let next: string | null = null;
  for (let i = 0; i < MAX_WALK_PAGES; i++) {
    const page = await fetchPosts(
      cursor ? { thread: threadId, cursor } : { thread: threadId, pageSize: WALK_PAGE_SIZE }
    );
    items.push(...page.items);
    next = page.meta.next ?? null;
    if (!next) break;
    cursor = next;
  }
  return { items, next };
}

// The current server copy of the posts already on screen, by id: walks the pages
// only until every one of them has been seen.
async function refetchLoadedPosts(threadId: number, ids: string[]): Promise<Map<string, Post>> {
  const missing = new Set(ids);
  const fresh = new Map<string, Post>();
  let cursor: string | undefined;
  for (let i = 0; i < MAX_REFRESH_PAGES && missing.size > 0; i++) {
    const page = await fetchPosts(cursor ? { thread: threadId, cursor } : { thread: threadId });
    page.items.forEach((p) => {
      if (missing.delete(p.id)) fresh.set(p.id, p);
    });
    if (!page.meta.next) break;
    cursor = page.meta.next;
  }
  return fresh;
}

// Deep-link / just-posted highlight duration — must outlast the CSS
// canopy-flash-fade animation (2.4s).
const CANOPY_FLASH_MS = 2500;

// The board rail shows at most this many other topics (sibling precedent:
// FromTheBlogModule's RAIL_POST_LIMIT).
const RAIL_BOARD_TOPICS_LIMIT = 5;

// New-replies poll (todo 346 — Option A of the real-time spike): re-read the
// topic's post_count while the tab is visible and OFFER what has landed since
// the page loaded — never auto-insert, so a reader mid-reply is not reflowed.
// Same cadence as the unread bell (UNREAD_POLL_INTERVAL_MS).
export const NEW_REPLIES_POLL_INTERVAL_MS = 30_000;

// Live updates (forum live replies, slice 3). A live reply is inserted only
// when the reader is within this many px of the bottom with every page
// loaded; otherwise it is offered through the pill, so nothing reflows under
// someone who is reading (spec anti-goal "page jumping").
export const LIVE_AT_BOTTOM_PX = 120;
// A burst of topic.updated events collapses into one peek read.
export const LIVE_TOPIC_DEBOUNCE_MS = 500;
const TOPIC_GONE_MESSAGE = 'This topic is no longer available.';

function isAtBottom(): boolean {
  return (
    window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - LIVE_AT_BOTTOM_PX
  );
}

/**
 * ThreadDetailPage Component
 *
 * Displays a thread with its posts and the write UI (reply, edit, delete, react).
 * Route: /forum/:categorySlug/:threadSlug
 */
export default function ThreadDetailPage() {
  const { categorySlug, threadSlug } = useParams<{ categorySlug: string; threadSlug: string }>();
  const { isAuthenticated, user, revalidateIdentity } = useAuth();
  const location = useLocation();
  const navigate = useNavigate();
  const announce = useAnnounce();
  useScrollToTop();

  // The route param is a hybrid "id-slug"; lookups use the leading topic id.
  const topicId = parseLeadingId(threadSlug);

  const [thread, setThread] = useState<Thread | null>(null);
  // The thread's event is shown from here, never from `thread.event`: every read
  // that replaces `thread` hands its event over.
  const { event, eventKey, startEventRead, rereadEvent, changeDate } = useThreadEvent(topicId);
  const [posts, setPosts] = useState<Post[]>([]);
  const [loading, setLoading] = useState<boolean>(true);
  const [error, setError] = useState<string | null>(null);
  // The topic itself 404'd on load: a not-found page, not the server's raw
  // text under a Retry that cannot help (audit F305).
  const [notFound, setNotFound] = useState(false);
  // Bumped by the error-state Retry to re-run the load effect (each run gets a
  // fresh `ignore` guard, so a late response from a superseded run is dropped).
  const [reloadKey, setReloadKey] = useState(0);

  // Cursor pagination state
  const [nextCursor, setNextCursor] = useState<string | null>(null);
  // Replies that landed since this page loaded them (poll, todo 346); 0 hides the pill.
  const [newReplyCount, setNewReplyCount] = useState(0);
  const [loadingNewReplies, setLoadingNewReplies] = useState(false);
  // Read inside the poll tick without re-arming the interval on every reply
  // or page load.
  const totalPostsRef = useRef(0);
  const nextCursorRef = useRef<string | null>(null);
  // totalPosts is seeded from thread.post_count (meta.count is hardcoded 0 by the service)
  const [totalPosts, setTotalPosts] = useState<number>(0);
  const [loadingMore, setLoadingMore] = useState<boolean>(false);

  // Write-path state
  // The composer's TipTap document (todo 526), never an HTML string.
  const [replyBody, setReplyBody] = useState<JSONContent>(emptyDoc);
  const [replySubmitting, setReplySubmitting] = useState<boolean>(false);
  // TipTap's `content` is init-only, so resetting replyBody won't clear the editor;
  // bumping this key remounts a fresh (empty) composer after a successful reply.
  const [composerKey, setComposerKey] = useState<number>(0);
  // A stored draft needs the composer's schema to be read (audit F110): until
  // it is, the composer is held back so nothing typed can be overwritten. The
  // promise resolves to the draft, for a Quote pressed meanwhile.
  const [draftState, setDraftState] = useState<'ready' | 'loading' | 'failed'>('ready');
  const draftRestoreRef = useRef<Promise<JSONContent> | null>(null);
  // Bumped when the draft stops being this reader's or this thread's: a Quote
  // still waiting for it must not write it back.
  const draftGenerationRef = useRef(0);
  const quoteWaitingRef = useRef(false);
  const restoreDraft = useCallback((raw: string) => {
    const restore = loadForumBody().then((forumBody) => forumBody.draftToDoc(raw));
    draftRestoreRef.current = restore;
    setDraftState('loading');
    restore.then(
      (doc) => {
        if (draftRestoreRef.current !== restore) return;
        draftRestoreRef.current = null;
        setReplyBody(doc);
        setComposerKey((k) => k + 1);
        setDraftState('ready');
      },
      (err: unknown) => {
        if (draftRestoreRef.current !== restore) return;
        draftRestoreRef.current = null;
        logger.error('Error loading the reply draft', {
          component: 'ThreadDetailPage',
          error: err,
        });
        setDraftState('failed');
      }
    );
  }, []);
  // A passive account swap (focus revalidation, expired session + a different
  // login) clears the stored drafts in AuthContext, but this page's own reply
  // state would re-persist the previous account's text on the next keystroke
  // (code review, PR #629) — drop it and remount the editor.
  // The Idempotency-Keys of the reply and of an edit (audit F144): reused
  // when the same payload is sent again after a failure, rotated when it
  // changes and after a success. Here, not in the composer: the reply editor
  // is remounted after every post.
  const replyKey = useIdempotencyKey();
  const editKey = useIdempotencyKey();
  useIdentitySwap(user?.id, () => {
    replyKey.reset();
    editKey.reset();
    draftRestoreRef.current = null;
    draftGenerationRef.current += 1;
    setDraftState('ready');
    setReplyBody(emptyDoc());
    setComposerKey((k) => k + 1);
    // AuthContext drops every draft key on the swap; this page's own persist
    // only runs from the editor's onChange, so clear this topic's key here
    // too rather than depend on the ordering of two effects.
    if (topicId != null) clearDraft(draftKey('reply', String(topicId)));
  });
  const [editingPostId, setEditingPostId] = useState<string | null>(null);
  const [editBody, setEditBody] = useState<JSONContent>(emptyDoc);
  const [editSubmitting, setEditSubmitting] = useState<boolean>(false);
  const [subscribing, setSubscribing] = useState<boolean>(false);
  const [bookmarking, setBookmarking] = useState<boolean>(false);
  // A transient banner for moderation outcomes and header-action errors.
  const [notice, setNotice] = useState<string | null>(null);
  // Every other failure is shown at the control acted on (audit F57); a
  // post's own actions report on its PostCard.
  const [replyError, setReplyError] = useState<string | null>(null);
  const [editError, setEditError] = useState<string | null>(null);
  const [loadMoreError, setLoadMoreError] = useState<string | null>(null);
  const [newRepliesError, setNewRepliesError] = useState<string | null>(null);
  const [deleteError, setDeleteError] = useState<{ postId: string; message: string } | null>(null);
  // Focus the reply composer after a successful post (M25); reset on navigation
  // so arriving on a thread never steals focus into the reply box.
  const [autoFocusComposer, setAutoFocusComposer] = useState<boolean>(false);
  // A post awaiting delete confirmation (styled dialog, replaces window.confirm).
  const [pendingDelete, setPendingDelete] = useState<Post | null>(null);
  // A post the user asked to edit while another edit has unsaved changes (M27).
  const [pendingEditSwitch, setPendingEditSwitch] = useState<Post | null>(null);
  // The reply just posted by THIS user, marked for the one-shot canopy-flash
  // highlight. Purely visual state; cleared by a 2.5s timer.
  const [justPostedId, setJustPostedId] = useState<string | null>(null);
  // Live updates (slice 3): replies flashed after a live insert or a pill
  // load, cleared CANOPY_FLASH_MS after the last change.
  const [flashIds, setFlashIds] = useState<string[]>([]);
  const [liveEnabled, setLiveEnabled] = useLiveUpdatesEnabled();
  // The page's one toast: first-time live notice, its Undo, and the
  // signed-out "missing out" notice (O10–O12).
  const [toast, setToast] = useState<LiveToastSpec | null>(null);
  // Read by the socket's event handler, which must not re-subscribe on every
  // render: the ids offered through the pill, this reader's own replies, and
  // the current posts / thread / edit target.
  const liveNewIdsRef = useRef<Set<string>>(new Set());
  const ownReplyIdsRef = useRef<Set<string>>(new Set());
  const postsRef = useRef<Post[]>([]);
  const threadRef = useRef<Thread | null>(null);
  const editingPostIdRef = useRef<string | null>(null);
  const newReplyCountRef = useRef(0);
  // Read by handleQuote / handleEdit so their identity does not change on
  // every composer keystroke, which re-rendered every memoized PostCard (F201).
  const replyBodyRef = useRef<JSONContent>(emptyDoc());
  const editBodyRef = useRef<JSONContent>(emptyDoc());
  const editFocusReturnRef = useRef<string | null>(null);
  // While this reader's own reply is posting, its post.created can beat the
  // HTTP response: hold every post.created until createPost says which id was
  // ours (final review #1).
  const replyInFlightRef = useRef(false);
  const heldCreatedIdsRef = useRef<Set<string>>(new Set());
  // When each post was last replaced by a newer copy (own edit saved, or a
  // post.updated applied), on one counter: a catch-up walk that began before
  // must not put its older copy back (F39).
  const postTouchSeqRef = useRef(0);
  const postTouchedAtRef = useRef<Map<string, number>>(new Map());
  const markPostTouched = (postId: string) => {
    postTouchSeqRef.current += 1;
    postTouchedAtRef.current.set(postId, postTouchSeqRef.current);
  };
  // Bumped on every socket status change: a catch-up whose socket closed (a
  // refusal closes right after the open) since its open walks nothing.
  const liveStatusSeqRef = useRef(0);
  const topicRefetchTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  // Where to scroll once the next posts render lands: the bottom (a live
  // insert while pinned there) or the first newly loaded reply.
  const pendingScrollRef = useRef<{ bottom: true } | { postId: string } | null>(null);

  // Tracks the topic currently on screen. handleToggleSubscription reads this
  // after its await to detect that the user navigated to a different thread
  // while its request was in flight, so a late success/failure for thread A
  // can't clobber thread B's displayed state.
  const currentTopicIdRef = useRef<number | null>(null);
  // Remembers the cursor the deep-link auto-chase last requested. A failed
  // load-more leaves nextCursor unchanged, so gating on "cursor actually
  // changed" stops the chase after one attempt instead of retrying the same
  // failing request forever; the manual "Load More" button remains the retry.
  const chaseCursorRef = useRef<string | null>(null);
  // The hash we've already scrolled to. The arrival effect re-runs on every
  // `posts` change (the chase needs that), so without this it would re-scroll
  // to the anchor on each reply/Load-More while the hash lingers in the URL.
  const scrolledHashRef = useRef<string | null>(null);
  // End of the current deep-link flash window (epoch ms) — lets an effect
  // re-run inside the window re-arm the highlight for the remaining time.
  const flashUntilRef = useRef(0);
  // The reply form — the Quote action scrolls it into view (todo 342). The
  // form outlives the editor's key-remounts, so the ref stays valid.
  const composerRef = useRef<HTMLFormElement>(null);

  // The latest press of Edit: opening one loads the composer's schema first.
  const editRequestRef = useRef(0);

  // Load thread and initial posts
  useEffect(() => {
    // Refs must not be written during render (react-hooks/refs) — this
    // effect already re-runs on every topicId change, so it doubles as the
    // sync point.
    currentTopicIdRef.current = topicId;
    // A new thread starts a fresh deep-link chase and a fresh scroll target.
    chaseCursorRef.current = null;
    scrolledHashRef.current = null;
    flashUntilRef.current = 0;
    // Restore this topic's reply draft (per-topic key); remount the composer
    // so TipTap's init-only content picks it up.
    // draftToDoc also reads a draft saved before todo 526 (the editor's HTML).
    const storedDraft = topicId != null ? loadDraft(draftKey('reply', String(topicId))) : null;
    draftRestoreRef.current = null;
    draftGenerationRef.current += 1;
    setDraftState('ready');
    setReplyBody(emptyDoc());
    setComposerKey((k) => k + 1);
    if (storedDraft) restoreDraft(storedDraft);
    // An Edit still loading for the previous thread must not open here.
    editRequestRef.current += 1;
    // A subscribe/unsubscribe request still in flight for the PREVIOUS
    // thread must not leave this thread's Follow button stuck loading —
    // reset unconditionally on every navigation (handleToggleSubscription's
    // own finally guards against that stale request re-enabling it late).
    setSubscribing(false);
    // Same for an in-flight bookmark/unbookmark request (todo 283 / M2) —
    // handleToggleBookmark's own finally has the identical stale-request
    // guard, so it never re-enables this on a late resolve either.
    setBookmarking(false);
    // Same for an in-flight load-more (the deep-link chase can start one) —
    // its finally is thread-guarded, so clear the flag here for the new thread.
    setLoadingMore(false);
    // Arriving on a thread must not autofocus the reply box (steals focus/scroll);
    // only a successful reply re-enables it.
    setAutoFocusComposer(false);
    // The press animation belongs to the thread it happened on.
    setJustPostedId(null);
    // So do its errors.
    setReplyError(null);
    setLoadMoreError(null);
    setNewRepliesError(null);
    setDeleteError(null);
    // A stale "N new replies" offer belongs to the previous thread.
    setNewReplyCount(0);
    // So do its live-update marks.
    setFlashIds([]);
    liveNewIdsRef.current = new Set();
    ownReplyIdsRef.current = new Set();
    heldCreatedIdsRef.current = new Set();
    pendingScrollRef.current = null;
    if (topicRefetchTimerRef.current) clearTimeout(topicRefetchTimerRef.current);
    topicRefetchTimerRef.current = null;

    // react.dev race guard: a stale initial load (fast nav to another thread,
    // unmount, or a Retry superseding an in-flight request) is dropped so
    // thread A's content can't render under thread B's URL (audit M22).
    let ignore = false;
    const loadData = async () => {
      if (topicId == null) {
        setError('Invalid thread URL');
        setLoading(false);
        return;
      }

      try {
        setLoading(true);
        setError(null);
        setNotFound(false);

        const showEvent = startEventRead();
        const [threadData, postsData] = (await Promise.all([
          fetchThread(topicId),
          fetchPosts({ thread: topicId }),
        ])) as [Thread, PaginatedResponse<Post>];

        if (ignore) return;
        setThread(threadData);
        showEvent(threadData.event, threadData.for_member);
        setPosts(postsData.items);
        // meta.count is 0 for cursor pages (no total); seed from thread.post_count.
        setTotalPosts(threadData.post_count ?? 0);
        setNextCursor(postsData.meta.next ?? null);
      } catch (err) {
        if (ignore) return;
        logger.error('Error loading thread data', {
          component: 'ThreadDetailPage',
          error: err,
          context: { categorySlug, threadSlug },
        });
        if (err instanceof ForumApiError && err.status === 404) setNotFound(true);
        setError(err instanceof Error ? err.message : 'Failed to load thread');
      } finally {
        if (!ignore) setLoading(false);
      }
    };

    loadData();
    return () => {
      ignore = true;
    };
  }, [topicId, threadSlug, categorySlug, reloadKey, restoreDraft, startEventRead]);

  // Load more posts (cursor pagination)
  const handleLoadMore = useCallback(async () => {
    if (topicId == null || !nextCursor) return;
    // The deep-link chase fires this automatically, so a response can arrive
    // after the user has navigated to another thread. Guard state writes on the
    // thread this request was for, or a late page for thread A would append to
    // thread B's list (mirrors handleToggleSubscription).
    const requestTopicId = topicId;

    try {
      setLoadingMore(true);
      setLoadMoreError(null);
      const postsData = (await fetchPosts({
        thread: requestTopicId,
        cursor: nextCursor,
      })) as PaginatedResponse<Post>;

      if (currentTopicIdRef.current !== requestTopicId) return;
      setPosts((prev) => [...prev, ...postsData.items]);
      setNextCursor(postsData.meta.next ?? null);
    } catch (err) {
      logger.error('Error loading more posts', {
        component: 'ThreadDetailPage',
        error: err,
        context: { threadId: thread?.id },
      });
      if (currentTopicIdRef.current === requestTopicId) {
        setLoadMoreError(
          `Failed to load more posts: ${err instanceof Error ? err.message : 'Unknown error'}`
        );
      }
    } finally {
      if (currentTopicIdRef.current === requestTopicId) {
        setLoadingMore(false);
      }
    }
  }, [nextCursor, topicId, thread?.id]);

  useEffect(() => {
    totalPostsRef.current = totalPosts;
  }, [totalPosts]);
  useEffect(() => {
    nextCursorRef.current = nextCursor;
  }, [nextCursor]);

  // Poll for new replies while the thread is visible (todo 346). A hidden tab
  // does no work; coming back to it re-checks at once. The timer lives in the
  // effect closure (cleared on cleanup), not in state (Critical Gotcha #5).
  // `peek` reads carry none of a visit's side effects: no view count, and the
  // topic is not marked read until the reader actually loads the replies.
  // Armed only after a SUCCESSFUL load: the error screen must not poll, and
  // a poll from a superseded run (Retry, navigation) is dropped via `active`
  // — the ref guard alone would let a late response seed a bogus count.
  // One peek read of the topic: grows the pill (or the Load More count) by
  // what landed since the page loaded. The poll's tick, and the socket's
  // catch-up on every open (spec O9). Returns the fresh topic, or null when
  // it failed or the page moved on (`isActive` says the caller still cares).
  const checkForNewReplies = useCallback(
    async (requestTopicId: number, isActive: () => boolean): Promise<Thread | null> => {
      try {
        const fresh = await fetchThread(requestTopicId, { peek: true });
        if (!isActive() || currentTopicIdRef.current !== requestTopicId) return null;
        const count = fresh.post_count ?? 0;
        if (nextCursorRef.current) {
          // Older pages are still unread: new replies are just more of them.
          // Grow the "Load More (N remaining)" count; no pill until the reader
          // has reached the end of what was there.
          setTotalPosts(count);
        } else {
          // The server's count is the truth here; live events add to it
          // one by one until the next check (final review #2).
          setNewReplyCount(Math.max(0, count - totalPostsRef.current));
        }
        return fresh;
      } catch (err) {
        if (
          err instanceof ForumApiError &&
          (err.status === 404 || err.status === 403) &&
          isActive() &&
          currentTopicIdRef.current === requestTopicId
        ) {
          // Definitive: removed, or no longer this reader's to see.
          setError(TOPIC_GONE_MESSAGE);
          return null;
        }
        // Any other failure is silent — the next tick retries; the page is unaffected.
        logger.warn('New-replies poll failed', {
          component: 'ThreadDetailPage',
          error: err,
          context: { threadId: requestTopicId },
        });
        return null;
      }
    },
    []
  );

  // topic.updated (and removing the accepted answer): refetch the topic with
  // a peek read, collapsing a burst into one request.
  const scheduleTopicRefetch = useCallback(
    (requestTopicId: number) => {
      if (topicRefetchTimerRef.current) clearTimeout(topicRefetchTimerRef.current);
      topicRefetchTimerRef.current = setTimeout(() => {
        topicRefetchTimerRef.current = null;
        const showEvent = startEventRead();
        fetchThread(requestTopicId, { peek: true })
          .then((fresh) => {
            if (currentTopicIdRef.current !== requestTopicId) return;
            setThread(fresh);
            showEvent(fresh.event, fresh.for_member);
          })
          .catch((err) => {
            logger.warn('Live topic refetch failed', {
              component: 'ThreadDetailPage',
              error: err,
              context: { threadId: requestTopicId },
            });
          });
      }, LIVE_TOPIC_DEBOUNCE_MS);
    },
    [startEventRead]
  );
  useEffect(
    () => () => {
      if (topicRefetchTimerRef.current) clearTimeout(topicRefetchTimerRef.current);
    },
    []
  );

  useEffect(() => {
    postsRef.current = posts;
  }, [posts]);
  useEffect(() => {
    threadRef.current = thread;
  }, [thread]);
  useEffect(() => {
    editingPostIdRef.current = editingPostId;
  }, [editingPostId]);
  useEffect(() => {
    replyBodyRef.current = replyBody;
  }, [replyBody]);
  useEffect(() => {
    editBodyRef.current = editBody;
  }, [editBody]);
  useEffect(() => {
    newReplyCountRef.current = newReplyCount;
  }, [newReplyCount]);

  // O12: the first time a live reply lands or the pill appears from a live
  // event, once per browser, say so and offer the way out.
  const showLiveIntro = useCallback(() => {
    if (!takeLiveIntro()) return;
    setToast({
      id: 'live-intro',
      message: 'Replies now appear live.',
      actions: [
        {
          label: 'Turn off',
          onClick: () => {
            setLiveEnabled(false);
            setToast({
              id: `live-off-${Date.now()}`,
              message: 'Live updates off',
              actions: [{ label: 'Undo', onClick: () => setLiveEnabled(true) }],
            });
          },
        },
      ],
    });
  }, [setLiveEnabled]);

  // Take a post the server no longer has off the page: a post.removed frame,
  // or one the catch-up walk no longer returns (audit F39).
  const dropRemovedPost = useCallback(
    (postId: string, requestTopicId: number) => {
      if (liveNewIdsRef.current.delete(postId)) {
        setNewReplyCount((n) => Math.max(0, n - 1));
      }
      const loaded = postsRef.current.find((p) => p.id === postId);
      if (loaded) {
        // Synchronously, so a DELETE response landing before the next render
        // does not count it again (audit F38).
        postsRef.current = postsRef.current.filter((p) => p.id !== postId);
        setPosts((prev) => prev.filter((p) => p.id !== postId));
        if (!loaded.is_first_post) setTotalPosts((n) => Math.max(0, n - 1));
      }
      if (isSolvedPost(threadRef.current, postId)) scheduleTopicRefetch(requestTopicId);
      if (editingPostIdRef.current === postId) {
        setEditingPostId(null);
        setEditBody(emptyDoc());
        setNotice('This post was removed.');
      }
    },
    [scheduleTopicRefetch]
  );

  // A live event (ids only): apply it through the same state the page already
  // keeps. Everything shown is refetched through REST as this viewer.
  const handleLiveEvent = useCallback(
    (event: LiveEvent) => {
      const requestTopicId = currentTopicIdRef.current;
      if (requestTopicId == null || event.topicId !== requestTopicId) return;
      if (event.type === 'topic.removed') {
        setError(TOPIC_GONE_MESSAGE);
        return;
      }
      if (event.type === 'topic.updated') {
        scheduleTopicRefetch(requestTopicId);
        return;
      }
      if (!('postId' in event)) return;
      const { postId } = event;
      const loaded = postsRef.current.find((p) => p.id === postId);
      if (event.type === 'post.created') {
        if (loaded || ownReplyIdsRef.current.has(postId) || liveNewIdsRef.current.has(postId)) {
          return;
        }
        if (replyInFlightRef.current) {
          heldCreatedIdsRef.current.add(postId);
          return;
        }
        const offer = () => {
          if (liveNewIdsRef.current.has(postId)) return;
          liveNewIdsRef.current.add(postId);
          setNewReplyCount((n) => n + 1);
          showLiveIntro();
        };
        // Insert only for a reader at the bottom with every page loaded and
        // nothing already waiting in the pill: inserting past offered replies
        // would show the thread out of order (final review #3).
        if (nextCursorRef.current == null && newReplyCountRef.current === 0 && isAtBottom()) {
          void fetchPost(postId)
            .then((fresh) => {
              if (!fresh || currentTopicIdRef.current !== requestTopicId) return;
              if (postsRef.current.some((p) => p.id === postId)) {
                markPostTouched(postId);
                setPosts((prev) => prev.map((p) => (p.id === postId ? fresh : p)));
                return;
              }
              // The reader scrolled up while it loaded: offer, never pull
              // them down (final review #9).
              // Or it belongs above the end (a restored reply, audit F44):
              // the pill's walk loads it in place and highlights it there.
              const last = postsRef.current[postsRef.current.length - 1];
              if (!isAtBottom() || (last && !sortsAfter(fresh, last))) {
                offer();
                return;
              }
              setPosts((prev) => [...prev, fresh]);
              setTotalPosts((n) => n + 1);
              setFlashIds((prev) => [...prev, postId]);
              pendingScrollRef.current = { bottom: true };
              showLiveIntro();
            })
            .catch((err) => {
              logger.warn('Live reply fetch failed', {
                component: 'ThreadDetailPage',
                error: err,
                context: { postId },
              });
              // Not a 404 (that resolves null): the reply exists, so offer it
              // through the pill rather than drop it (audit F40).
              if (
                currentTopicIdRef.current === requestTopicId &&
                !postsRef.current.some((p) => p.id === postId)
              ) {
                offer();
              }
            });
          return;
        }
        offer();
        return;
      }
      if (event.type === 'post.updated') {
        if (!loaded) return;
        void fetchPost(postId)
          .then((fresh) => {
            if (!fresh || currentTopicIdRef.current !== requestTopicId) return;
            markPostTouched(postId);
            setPosts((prev) => prev.map((p) => (p.id === postId ? fresh : p)));
          })
          .catch((err) => {
            logger.warn('Live edit fetch failed', {
              component: 'ThreadDetailPage',
              error: err,
              context: { postId },
            });
          });
        return;
      }
      // post.removed
      dropRemovedPost(postId, requestTopicId);
    },
    [scheduleTopicRefetch, showLiveIntro, dropRemovedPost]
  );

  // The catch-up on every open (spec O9): one peek read, and only when it
  // shows something changed (count or last activity) a walk of every page,
  // reconciled by post id, not by count: a missed delete plus a missed reply
  // would cancel out (audit F39). Only when every page is loaded, so the walk
  // is what the reader already had plus what is new, only from a walk that
  // reached the end, and never for a socket that closed since it opened (a
  // 4503/4429/4404/4401 refusal opens, then closes). An edit alone moves
  // neither count nor activity, so it is not caught here.
  const handleLiveOpen = useCallback(() => {
    const requestTopicId = currentTopicIdRef.current;
    if (requestTopicId == null) return;
    const openStatusSeq = liveStatusSeqRef.current;
    const shownBefore = threadRef.current;
    // Replies waiting in the pill are on the server but not in totalPosts:
    // counted here, or every reconnect while the pill shows walks every page.
    const totalBefore = totalPostsRef.current + newReplyCountRef.current;
    const showEvent = startEventRead();
    void checkForNewReplies(requestTopicId, () => true).then((fresh) => {
      if (!fresh) return;
      setThread(fresh);
      showEvent(fresh.event, fresh.for_member);
      const changed =
        (fresh.post_count ?? 0) !== totalBefore ||
        fresh.last_activity_at !== shownBefore?.last_activity_at;
      const walkable = () =>
        currentTopicIdRef.current === requestTopicId &&
        liveStatusSeqRef.current === openStatusSeq &&
        nextCursorRef.current == null &&
        !replyInFlightRef.current;
      if (!changed || !walkable()) return;
      const before = new Set(postsRef.current.map((p) => p.id));
      const offeredBefore = new Set(liveNewIdsRef.current);
      const touchSeqBefore = postTouchSeqRef.current;
      void collectAllPosts(requestTopicId)
        .catch((err) => {
          logger.warn('Live catch-up posts read failed', {
            component: 'ThreadDetailPage',
            error: err,
            context: { threadId: requestTopicId },
          });
          return null;
        })
        .then((refreshed: Awaited<ReturnType<typeof collectAllPosts>> | null) => {
          if (!refreshed || refreshed.next != null || !walkable()) return;
          const byId = new Map(refreshed.items.map((p) => [p.id, p]));
          // Missed deletes: only posts that were on screen when the walk began.
          before.forEach((id) => {
            if (!byId.has(id)) dropRemovedPost(id, requestTopicId);
          });
          // Offered ids as they stand now; one a frame offers after this is
          // counted by its own frame.
          const offeredAtEnd = new Set(liveNewIdsRef.current);
          let offered = 0;
          // Missed edits, by id, so a live insert since the walk survives, and
          // never over a copy replaced since the walk began. The pill is worked
          // out from the same state the update applies to: postsRef lags a
          // live insert committed in this flush (ghost pill).
          setPosts((prev) => {
            const next = prev.map((p) =>
              (postTouchedAtRef.current.get(p.id) ?? 0) > touchSeqBefore ? p : (byId.get(p.id) ?? p)
            );
            const loadedNow = new Set(next.map((p) => p.id));
            // Own replies included: one not on screen (its refresh failed) is
            // offered through the pill like anyone's.
            const unseen = refreshed.items
              .filter((p) => !p.is_first_post && !loadedNow.has(p.id))
              .map((p) => p.id);
            // A reply offered by a frame after the walk read its page stays offered.
            offeredAtEnd.forEach((id) => {
              if (!offeredBefore.has(id) && !byId.has(id) && !loadedNow.has(id)) unseen.push(id);
            });
            const reconciled = new Set(unseen);
            offered = reconciled.size;
            liveNewIdsRef.current.forEach((id) => {
              if (!offeredAtEnd.has(id) && !loadedNow.has(id)) reconciled.add(id);
            });
            liveNewIdsRef.current = reconciled;
            return next;
          });
          // Queued after the posts update, and `posts` is declared before
          // `newReplyCount`, so its updater has run when this one does.
          setNewReplyCount(() => offered);
        });
    });
  }, [checkForNewReplies, dropRemovedPost, startEventRead]);

  const bumpLiveStatusSeq = useCallback(() => {
    liveStatusSeqRef.current += 1;
  }, []);
  // Signed-in readers only (O10); off with the per-browser setting (O7/O8).
  const { status: liveStatus, connected: liveConnected } = useTopicLive({
    topicId,
    enabled: isAuthenticated && liveEnabled && thread != null && !error && !loading,
    onEvent: handleLiveEvent,
    onOpen: handleLiveOpen,
    onStatus: bumpLiveStatusSeq,
  });

  // A 4404 close does not mean the topic is gone: the server keeps the socket
  // shut for a password forum this reader may still read over REST (todos 676,
  // 680). Ask REST; only its 404/403 replaces the thread. Anything else leaves
  // live updates off and the poll below running (audit F37).
  useEffect(() => {
    if (liveStatus !== 'gone' || topicId == null) return;
    let active = true;
    fetchThread(topicId, { peek: true }).catch((err) => {
      if (!active) return;
      if (err instanceof ForumApiError && (err.status === 404 || err.status === 403)) {
        setError(TOPIC_GONE_MESSAGE);
        return;
      }
      logger.warn('Could not confirm a live 4404', {
        component: 'ThreadDetailPage',
        error: err,
        context: { threadId: topicId },
      });
    });
    return () => {
      active = false;
    };
  }, [liveStatus, topicId]);

  // The poll runs only while the socket is not connected (spec §5).
  useEffect(() => {
    if (topicId == null || loading || error || !thread || liveConnected) return;
    const requestTopicId = topicId;
    let active = true;
    let inFlight = false;
    const check = async () => {
      if (inFlight || document.visibilityState === 'hidden') return;
      inFlight = true;
      try {
        const fresh = await checkForNewReplies(requestTopicId, () => active);
        // Signed out (O10/O11): no pill, no socket; new replies earn at most
        // one "missing out" toast per tab session and per 24 h.
        const now = Date.now();
        if (
          fresh &&
          !isAuthenticated &&
          (fresh.post_count ?? 0) > totalPostsRef.current &&
          mayShowMissingOut(now)
        ) {
          markMissingOutShown(now);
          setToast({
            id: `missing-out-${now}`,
            message: 'New replies are coming in. Sign in or sign up to follow along live.',
            actions: [
              {
                label: 'Sign in',
                onClick: () =>
                  navigate('/login', { state: { from: { pathname: location.pathname } } }),
              },
              { label: 'Sign up', onClick: () => navigate('/signup') },
            ],
          });
        }
      } finally {
        inFlight = false;
      }
    };
    const timer = setInterval(() => void check(), NEW_REPLIES_POLL_INTERVAL_MS);
    const onVisibilityChange = () => {
      if (document.visibilityState === 'visible') void check();
    };
    document.addEventListener('visibilitychange', onVisibilityChange);
    return () => {
      active = false;
      clearInterval(timer);
      document.removeEventListener('visibilitychange', onVisibilityChange);
    };
  }, [
    topicId,
    loading,
    error,
    thread,
    liveConnected,
    checkForNewReplies,
    isAuthenticated,
    navigate,
    location.pathname,
  ]);

  const handleLoadNewReplies = useCallback(async () => {
    if (topicId == null) return;
    const requestTopicId = topicId;
    const offered = newReplyCount;
    try {
      setLoadingNewReplies(true);
      setNewRepliesError(null);
      // A real read this time (no peek): loading the replies IS reading them,
      // so the topic-read record advances. Posts are oldest-first, so the
      // reader's loaded items keep their keys and the new ones append.
      const [fresh, refreshed] = await Promise.all([
        fetchThread(requestTopicId),
        collectAllPosts(requestTopicId),
      ]);
      if (currentTopicIdRef.current !== requestTopicId) return;
      // O4: jump to the first reply the reader had not loaded and highlight
      // every new one.
      const before = new Set(postsRef.current.map((p) => p.id));
      const newIds = refreshed.items.filter((p) => !before.has(p.id)).map((p) => p.id);
      setPosts(refreshed.items);
      setNextCursor(refreshed.next);
      setTotalPosts(fresh.post_count ?? 0);
      setNewReplyCount(0);
      // A "posted, but not refreshed" message is answered by this load.
      setReplyError(null);
      liveNewIdsRef.current = new Set();
      if (newIds.length > 0) {
        setFlashIds(newIds);
        pendingScrollRef.current = { postId: newIds[0] };
      }
      announce(`${offered} new ${offered === 1 ? 'reply' : 'replies'} loaded.`, 'polite');
    } catch (err) {
      logger.error('Error loading new replies', {
        component: 'ThreadDetailPage',
        error: err,
        context: { threadId: requestTopicId },
      });
      if (currentTopicIdRef.current === requestTopicId) {
        setNewRepliesError(
          `Failed to load new replies: ${err instanceof Error ? err.message : 'Unknown error'}`
        );
      }
    } finally {
      if (currentTopicIdRef.current === requestTopicId) {
        setLoadingNewReplies(false);
      }
    }
  }, [topicId, newReplyCount, announce]);

  // Deep-link arrival: scroll to and briefly highlight #post-N once posts render.
  // If the target sits on a later cursor page, pull pages until it appears (this
  // effect re-runs as `posts` grows), then stop when there is nothing left to load.
  useEffect(() => {
    if (loading) return;
    const match = /^#post-(\d+)$/.exec(location.hash);
    if (!match) return;
    const el = document.getElementById(`post-${match[1]}`);
    if (!el) {
      // Advance at most once per cursor: a failed load-more leaves nextCursor
      // unchanged, so this stops the chase instead of retrying it forever.
      if (nextCursor && !loadingMore && chaseCursorRef.current !== nextCursor) {
        chaseCursorRef.current = nextCursor;
        handleLoadMore();
      }
      return;
    }
    // Scroll to a given anchor only once — not again on later posts changes
    // (a reply, a Load More) while the same hash sits in the URL.
    if (scrolledHashRef.current !== location.hash) {
      scrolledHashRef.current = location.hash;
      flashUntilRef.current = Date.now() + CANOPY_FLASH_MS;
      el.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }
    // (Re-)arm the highlight for whatever remains of the flash window. The
    // cleanup strips the class on every re-run (posts growing, a Load More
    // click), so without this re-add a mid-window commit would kill the ring
    // permanently and the user never sees which post they were sent to.
    const remaining = flashUntilRef.current - Date.now();
    if (remaining <= 0) return;
    el.classList.add('canopy-flash');
    const timer = setTimeout(() => el.classList.remove('canopy-flash'), remaining);
    return () => {
      clearTimeout(timer);
      // The cleanup must also remove the class: a re-run inside the window
      // cancels the timer, and under reduced motion the static ring would
      // otherwise persist forever if nothing re-armed it.
      el.classList.remove('canopy-flash');
    };
  }, [loading, posts, location.hash, nextCursor, loadingMore, handleLoadMore]);

  // The just-posted highlight is one-shot: clear its marker on a timer (the
  // reduced-motion rendering is a static ring, so animationend never fires).
  useEffect(() => {
    if (justPostedId == null) return;
    const timer = setTimeout(() => setJustPostedId(null), CANOPY_FLASH_MS);
    return () => clearTimeout(timer);
  }, [justPostedId]);
  // The same one-shot timer for live-inserted and pill-loaded replies.
  useEffect(() => {
    if (flashIds.length === 0) return;
    const timer = setTimeout(() => setFlashIds([]), CANOPY_FLASH_MS);
    return () => clearTimeout(timer);
  }, [flashIds]);

  // Scroll once the posts that asked for it have rendered: pinned to the
  // bottom after a live insert (the reader was already there), or to the
  // first reply a pill load brought in.
  useEffect(() => {
    const target = pendingScrollRef.current;
    if (!target) return;
    pendingScrollRef.current = null;
    if ('bottom' in target) {
      window.scrollTo({ top: document.documentElement.scrollHeight });
    } else {
      document
        .getElementById(`post-${target.postId}`)
        ?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    }
  }, [posts]);

  // Rail: other recent topics on this board. Best-effort — a failure just
  // leaves the module unrendered; never blocks the thread itself. One board =
  // one fetch: the raw page is cached per board slug and filtered at render,
  // so same-board thread navs reuse it (its counts may lag until the board
  // changes). Below the xl breakpoint the rail is display:none, so the fetch
  // is skipped outright rather than paid for content nobody can see.
  const [boardThreads, setBoardThreads] = useState<Thread[]>([]);
  const railVisible = useMediaQuery(RAIL_MEDIA_QUERY);
  const boardSlug = thread?.category?.slug;
  // The board's own category, for the Category › Forum breadcrumb (todo 665).
  const parentCategory = useForumCategory(thread?.category?.id);
  // This forum's row of `GET categories/`: its theme (todo 681) and the
  // viewer's capabilities there (todo 677).
  const forumRow =
    parentCategory?.forums.find((f) => f.id === String(thread?.category?.id)) ?? null;
  useEffect(() => {
    // Reset before fetching: navigating to a thread on another board (or a
    // fetch failure) must not leave the previous board's list in the rail.
    setBoardThreads([]);
    if (!railVisible || !boardSlug) return;
    let ignore = false;
    fetchThreads({ board: boardSlug })
      .then((data) => {
        if (!ignore) setBoardThreads(data.items);
      })
      .catch(() => {
        /* rail is optional — the thread page must not surface this */
      });
    return () => {
      ignore = true;
    };
  }, [boardSlug, railVisible]);

  // Submit a reply. A published reply is refetched into the list; a pending reply
  // (untrusted author) is unlisted, so we only confirm it was submitted.
  const handleReply = useCallback(
    async (e: FormEvent<HTMLFormElement>) => {
      e.preventDefault();
      if (topicId == null || isBlankDoc(replyBody)) return;
      // Stale-thread guard (audit 2026-09-04 M2), same as every other write
      // handler here: route param changes reuse this component instance, so
      // a reply submitted on thread A that resolves after navigating to
      // thread B must not clear B's composer or replace B's post list — and
      // this chain (createPost → revalidateIdentity → collectAllPosts) is
      // the longest await on the page.
      const requestTopicId = topicId;
      let refreshedAll = false;
      try {
        setReplySubmitting(true);
        setNotice(null);
        setReplyError(null);
        replyInFlightRef.current = true;
        const { docToBodyBlocks } = await loadForumBody();
        const body = docToBodyBlocks(replyBody);
        const res = await createPost(
          { thread: requestTopicId, body },
          replyKey.keyFor(JSON.stringify([requestTopicId, body]))
        );
        clearDraft(draftKey('reply', String(requestTopicId)));
        // The live event for this reply is ours: never offer or insert it.
        if (currentTopicIdRef.current === requestTopicId) ownReplyIdsRef.current.add(res.id);
        // Defense-in-depth (todo 297): the reply already posted under
        // whatever identity the cookie carried — this can only detect a
        // switch, not prevent one (a TOCTOU race, same as NewThreadPage).
        // A silent "Reply posted." here is exactly how the live prod
        // incident went unnoticed, so a drifted identity gets a distinct,
        // visible notice instead — checked regardless of published/pending,
        // since a misattributed pending reply silently lands in the wrong
        // user's moderation queue just the same. It runs BEFORE the
        // stale-thread guard: it only touches AuthContext, and it is the one
        // write-time identity refresh (AuthContext otherwise revalidates on
        // focus alone), so navigating threads mid-post must not skip it
        // (code review, PR #629).
        const actingUserId = user?.id ?? null;
        const current = await revalidateIdentity();
        // Posted: the same words again are a new reply, not a replay. Only
        // now: a rejected revalidation above lands in the catch with the text
        // still in the composer, and its resubmit must replay, not repost.
        replyKey.reset();
        const drifted = (current?.id ?? null) !== actingUserId;
        const driftNotice = current?.username
          ? `Your session changed while replying — this was posted as ${current.username}, not the account you started with.`
          : 'Your session changed while replying — you were signed out.';
        if (currentTopicIdRef.current !== requestTopicId) {
          // The page moved on, but a drift still has to be heard somewhere;
          // the announcer is app-global.
          if (drifted) announce(driftNotice, 'assertive');
          return;
        }
        setReplyBody(emptyDoc());
        // Remount the editor so it visibly clears, and focus the fresh composer
        // (M25) — remount-via-key alone left focus dropped after posting.
        setComposerKey((k) => k + 1);
        setAutoFocusComposer(true);

        if (res.status === 'published') {
          // Re-read the count alongside the refresh: the walk loads EVERY
          // reply that landed (anyone's), so `n + 1` would leave the poll's
          // baseline short and a ghost "new replies" pill would follow.
          let refresh: [Awaited<ReturnType<typeof collectAllPosts>>, Thread];
          try {
            refresh = await Promise.all([
              collectAllPosts(requestTopicId),
              fetchThread(requestTopicId),
            ]);
          } catch (err) {
            // The reply IS posted: never let this read as a failed post, or
            // the member posts it twice (audit F154). Its live event is
            // skipped as our own and a connected socket means no poll, so
            // offer it through the pill (or the Load More count).
            logger.error('Error refreshing after a posted reply', {
              component: 'ThreadDetailPage',
              error: err,
              context: { threadId: requestTopicId },
            });
            if (currentTopicIdRef.current !== requestTopicId) {
              if (drifted) announce(driftNotice, 'assertive');
              return;
            }
            if (nextCursorRef.current) {
              setTotalPosts((n) => n + 1);
            } else if (!liveNewIdsRef.current.has(res.id)) {
              liveNewIdsRef.current.add(res.id);
              setNewReplyCount((n) => n + 1);
            }
            setReplyError(
              'Your reply was posted, but this page could not be refreshed to show it. Do not post it again.'
            );
            if (drifted) setNotice(driftNotice);
            return;
          }
          const [refreshed, fresh] = refresh;
          if (currentTopicIdRef.current !== requestTopicId) return;
          setPosts(refreshed.items);
          setNextCursor(refreshed.next);
          setTotalPosts(fresh.post_count ?? 0);
          refreshedAll = true;
          // The refresh above loaded everything, including anyone else's.
          setNewReplyCount(0);
          liveNewIdsRef.current = new Set();
          // Posts are oldest-first, so the just-posted reply is the last item —
          // mark it for the one-shot press-in landing animation.
          setJustPostedId(refreshed.items[refreshed.items.length - 1]?.id ?? null);
          if (drifted) {
            setNotice(driftNotice);
          } else {
            // Success has no visible banner (the reply just appears), so
            // announce it for screen readers (M25).
            announce('Reply posted.', 'polite');
          }
        } else {
          setNotice(
            drifted
              ? `${driftNotice} It is awaiting moderation.`
              : 'Your reply was submitted and is awaiting moderation.'
          );
        }
      } catch (err) {
        logger.error('Error posting reply', {
          component: 'ThreadDetailPage',
          error: err,
          context: { threadId: requestTopicId },
        });
        if (currentTopicIdRef.current === requestTopicId) {
          setReplyError(err instanceof Error ? err.message : 'Failed to post reply');
        }
      } finally {
        setReplySubmitting(false);
        replyInFlightRef.current = false;
        // Replies that landed while ours was posting: none to offer when the
        // refresh above loaded everything; otherwise apply them now (our own
        // id, if any, is in ownReplyIdsRef and is skipped).
        const held = [...heldCreatedIdsRef.current];
        heldCreatedIdsRef.current = new Set();
        if (!refreshedAll && currentTopicIdRef.current === requestTopicId) {
          held.forEach((postId) =>
            handleLiveEvent({ type: 'post.created', topicId: requestTopicId, postId })
          );
        }
      }
    },
    [topicId, replyBody, announce, user, revalidateIdentity, handleLiveEvent, replyKey]
  );

  // Quote a post into the reply composer (todo 342). The `post_quote`
  // blockquote goes at the TOP of the draft with anything already written
  // kept below it; an empty draft gets an empty paragraph after the quote so
  // the caret (autofocus 'end') lands outside the blockquote rather than
  // extending it. "Empty" is isEmptyDoc, not the submit gate's isBlankDoc: an
  // image-only reply counts as blank for Post Reply, but it is the user's
  // content and quoting must keep it (todo 538). TipTap's `content` is
  // init-only, so the composer is remounted through composerKey — the same
  // mechanism as the post-reply reset — and the draft store is written
  // directly, since a remount fires no onChange.
  const handleQuote = useCallback(
    async (post: Post) => {
      if (topicId == null) return;
      // Never write over a stored draft that has not been read yet.
      if (draftState === 'failed') throw new Error(EDITOR_LOAD_ERROR);
      let draft = replyBodyRef.current;
      if (draftRestoreRef.current) {
        // Two waiting quotes would build on the same draft and lose the first.
        if (quoteWaitingRef.current) {
          throw new Error('Your draft is still loading. Try again in a moment.');
        }
        const generation = draftGenerationRef.current;
        quoteWaitingRef.current = true;
        try {
          draft = await draftRestoreRef.current;
        } finally {
          quoteWaitingRef.current = false;
        }
        // Another account, or another visit to this thread, owns the composer now.
        if (draftGenerationRef.current !== generation) return;
      }
      if (currentTopicIdRef.current !== topicId) return;
      const postId = Number(post.id);
      const text = postQuoteText(post.body);
      const quote = Number.isSafeInteger(postId) && postId > 0 ? postQuoteNode(postId, text) : null;
      if (!quote) {
        // An image-only post has nothing to quote, and the server rejects an
        // empty quote — say so instead of inserting a block that will 400.
        throw new Error('This post has no text to quote.');
      }
      const next: JSONContent = {
        type: 'doc',
        content: isEmptyDoc(draft)
          ? [quote, { type: 'paragraph' }]
          : [quote, ...(draft.content ?? [])],
      };
      setReplyBody(next);
      saveDraft(draftKey('reply', String(topicId)), JSON.stringify(next));
      setComposerKey((k) => k + 1);
      setAutoFocusComposer(true);
      composerRef.current?.scrollIntoView({ behavior: 'smooth', block: 'center' });
      // Name the quoted author (or post) so consecutive quotes announce
      // DIFFERENT strings: the announcer swaps a live region's text, and a
      // repeat of the identical message is not re-read.
      const authorName = post.author?.display_name || post.author?.username;
      announce(
        authorName
          ? `Quote of ${authorName}'s post added to your reply.`
          : `Quote of post #${postId} added to your reply.`,
        'polite'
      );
    },
    [topicId, draftState, announce]
  );

  // (post, reaction type) pairs whose toggle is in flight (todo 465). A
  // second tap before the first resolves would send a second toggle — a
  // create then a delete — so the user's reaction silently undid itself.
  // A ref, not state: the guard must see the first tap's mark synchronously,
  // and it must not re-render.
  const reactInFlightRef = useRef<Set<string>>(new Set());

  const handleReact = useCallback(async (postId: string, reactionType: string) => {
    const inFlightKey = `${postId}:${reactionType}`;
    if (reactInFlightRef.current.has(inFlightKey)) return;
    reactInFlightRef.current.add(inFlightKey);
    try {
      const result = await toggleReaction(postId, reactionType);
      // Carry the toggle's `reacted` into the post's reacted set (M23) so the
      // button's pressed state flips immediately — previously dropped.
      setPosts((prev) =>
        prev.map((p) => {
          if (p.id !== postId) return p;
          const prevReacted = p.reacted ?? [];
          const reacted = result.reacted
            ? [...new Set([...prevReacted, reactionType])]
            : prevReacted.filter((t) => t !== reactionType);
          return { ...p, reaction_counts: result.reaction_counts, reacted };
        })
      );
    } catch (err) {
      logger.error('Error toggling reaction', {
        component: 'ThreadDetailPage',
        error: err,
        context: { postId, reactionType },
      });
      // Rethrow: the PostCard shows it.
      throw err instanceof Error ? err : new Error('Failed to react');
    } finally {
      reactInFlightRef.current.delete(inFlightKey);
    }
  }, []);

  const handleToggleSubscription = useCallback(async () => {
    if (!thread || topicId == null) return;
    const requestTopicId = topicId;
    const wasSubscribed = thread.is_subscribed ?? false;
    setSubscribing(true);
    // Optimistic — reads instantly as the new state; rolled back on failure below.
    setThread((prev) => (prev ? { ...prev, is_subscribed: !wasSubscribed } : prev));
    try {
      if (wasSubscribed) {
        await unsubscribeFromTopic(requestTopicId);
      } else {
        await subscribeToTopic(requestTopicId);
      }
    } catch (err) {
      logger.error('Error toggling topic subscription', {
        component: 'ThreadDetailPage',
        error: err,
        context: { threadId: thread.id },
      });
      // Only touch state if still viewing the thread this request was for —
      // the user may have navigated to a different thread while it was in
      // flight, and a late failure here must not roll back or flag THAT
      // thread's subscription state (todo 253 slice 3 review finding).
      if (currentTopicIdRef.current === requestTopicId) {
        setThread((prev) => (prev ? { ...prev, is_subscribed: wasSubscribed } : prev));
        setNotice(err instanceof Error ? err.message : 'Failed to update subscription');
      }
    } finally {
      if (currentTopicIdRef.current === requestTopicId) {
        setSubscribing(false);
      }
    }
  }, [thread, topicId]);

  const handleToggleBookmark = useCallback(async () => {
    if (!thread || topicId == null) return;
    const requestTopicId = topicId;
    const wasBookmarked = thread.is_bookmarked ?? false;
    setBookmarking(true);
    // Optimistic — same shape as handleToggleSubscription above.
    setThread((prev) => (prev ? { ...prev, is_bookmarked: !wasBookmarked } : prev));
    try {
      if (wasBookmarked) {
        await unbookmarkTopic(requestTopicId);
      } else {
        await bookmarkTopic(requestTopicId);
      }
    } catch (err) {
      logger.error('Error toggling topic bookmark', {
        component: 'ThreadDetailPage',
        error: err,
        context: { threadId: thread.id },
      });
      // Same navigated-away guard as handleToggleSubscription (todo 253
      // slice 3 review finding) — a late failure must not touch a thread
      // the user has since moved away from.
      if (currentTopicIdRef.current === requestTopicId) {
        setThread((prev) => (prev ? { ...prev, is_bookmarked: wasBookmarked } : prev));
        setNotice(err instanceof Error ? err.message : 'Failed to update bookmark');
      }
    } finally {
      if (currentTopicIdRef.current === requestTopicId) {
        setBookmarking(false);
      }
    }
  }, [thread, topicId]);

  // Accept / clear this topic's answer (audit H6). Not optimistic, unlike the
  // subscription toggle above: `solved_post_id` is SHARED topic state that
  // other readers see, and the backend can legitimately refuse (422 on a
  // non-live post, 403 if the viewer's rights changed since page load), so the
  // badge moves only once the server confirms where it landed.
  const handleToggleSolution = useCallback(
    async (post: Post) => {
      if (!thread || topicId == null) return;
      const requestTopicId = topicId;
      const isCurrent = isSolvedPost(thread, post.id);
      try {
        const result = isCurrent
          ? await clearSolution(requestTopicId)
          : await markSolution(requestTopicId, Number(post.id));
        // Same in-flight guard as handleToggleSubscription: a late response
        // must not write onto whatever thread the user has since opened.
        if (currentTopicIdRef.current !== requestTopicId) return;
        setThread((prev) =>
          prev
            ? { ...prev, is_solved: result.is_solved, solved_post_id: result.solved_post_id }
            : prev
        );
      } catch (err) {
        logger.error('Error updating accepted answer', {
          component: 'ThreadDetailPage',
          error: err,
          context: { topicId: requestTopicId, postId: post.id },
        });
        if (currentTopicIdRef.current === requestTopicId) {
          throw err instanceof Error ? err : new Error('Failed to update the accepted answer');
        }
      }
    },
    [thread, topicId]
  );

  const handleReport = useCallback(async (postId: string, reason: string) => {
    try {
      await reportPost(postId, reason);
    } catch (err) {
      logger.error('Error reporting post', {
        component: 'ThreadDetailPage',
        error: err,
        context: { postId, reason },
      });
      // Rethrow so PostCard's picker stays open for a retry, with the reason,
      // instead of showing a false "Reported" confirmation.
      throw err instanceof Error ? err : new Error('Failed to report post');
    }
  }, []);

  // Block/unblock, mute/unmute an author (todos 284/M9, 347). Each can affect
  // several posts on this page, and quotes of that author's posts, so the
  // server's flags are refetched. In the background and in place (audit F58):
  // the page, its scroll position, the open composer and the loaded later
  // pages all stay. Newest refetch wins; failures reach the pressed card.
  const relationRefreshRef = useRef(0);
  const changeRelation = useCallback(
    async (
      username: string,
      verb: 'block' | 'unblock' | 'mute' | 'unmute',
      request: (username: string) => Promise<void>
    ) => {
      const requestTopicId = currentTopicIdRef.current;
      try {
        await request(username);
      } catch (err) {
        logger.error(`Error: ${verb} user failed`, {
          component: 'ThreadDetailPage',
          error: err,
          context: { username },
        });
        throw err instanceof Error ? err : new Error(`Failed to ${verb} user`);
      }
      if (requestTopicId == null || currentTopicIdRef.current !== requestTopicId) return;
      relationRefreshRef.current += 1;
      const refresh = relationRefreshRef.current;
      // An event whose host the reader blocks is not shown to them. The host is
      // the one who started its thread.
      if (verb.endsWith('block') && username === threadRef.current?.author.username) {
        void rereadEvent();
      }
      try {
        const fresh = await refetchLoadedPosts(
          requestTopicId,
          postsRef.current.map((p) => p.id)
        );
        if (
          currentTopicIdRef.current !== requestTopicId ||
          relationRefreshRef.current !== refresh
        ) {
          return;
        }
        setPosts((prev) => prev.map((p) => fresh.get(p.id) ?? p));
      } catch (err) {
        logger.error('Error refreshing posts after a block or mute', {
          component: 'ThreadDetailPage',
          error: err,
          context: { username },
        });
        const done = verb.endsWith('mute') ? `${verb}d` : `${verb}ed`;
        throw new Error(
          `This member is now ${done}, but this page could not be refreshed. Reload it to see the change.`,
          { cause: err }
        );
      }
    },
    [rereadEvent]
  );
  const handleBlockAuthor = useCallback(
    (username: string) => changeRelation(username, 'block', blockUser),
    [changeRelation]
  );
  const handleUnblockAuthor = useCallback(
    (username: string) => changeRelation(username, 'unblock', unblockUser),
    [changeRelation]
  );
  const handleMuteAuthor = useCallback(
    (username: string) => changeRelation(username, 'mute', muteUser),
    [changeRelation]
  );
  const handleUnmuteAuthor = useCallback(
    (username: string) => changeRelation(username, 'unmute', unmuteUser),
    [changeRelation]
  );

  // Open the styled delete confirmation (M24 — replaces window.confirm).
  const handleDelete = useCallback((post: Post) => {
    setPendingDelete(post);
  }, []);

  const confirmDelete = useCallback(async () => {
    const post = pendingDelete;
    if (!post) return;
    setPendingDelete(null);
    setDeleteError(null);
    const requestTopicId = currentTopicIdRef.current;
    try {
      await deletePost(post.id);
      if (currentTopicIdRef.current !== requestTopicId) return;
      // Count it once: a post.removed frame that beat this response already
      // removed and counted it (audit F38). The ref moves now, not on the
      // next render, so that frame arriving after this sees it gone too.
      if (postsRef.current.some((p) => p.id === post.id)) {
        postsRef.current = postsRef.current.filter((p) => p.id !== post.id);
        setPosts((prev) => prev.filter((p) => p.id !== post.id));
        setTotalPosts((n) => Math.max(0, n - 1));
      }
      // Removing the accepted answer unsolves the topic; without a socket
      // nothing else would say so (audit F13).
      if (isSolvedPost(threadRef.current, post.id)) {
        setThread((prev) => (prev ? { ...prev, is_solved: false, solved_post_id: null } : prev));
      }
    } catch (err) {
      logger.error('Error deleting post', {
        component: 'ThreadDetailPage',
        error: err,
        context: { postId: post.id },
      });
      setDeleteError({
        postId: post.id,
        message: err instanceof Error ? err.message : 'Failed to delete post',
      });
    }
  }, [pendingDelete]);

  // Start editing `post`. If another post is mid-edit with unsaved changes,
  // confirm the discard first instead of silently dropping them (M27).
  const startEditing = useCallback(async (post: Post) => {
    const request = ++editRequestRef.current;
    const { bodyBlocksToDoc } = await loadForumBody();
    if (editRequestRef.current !== request) return;
    setEditingPostId(post.id);
    setEditError(null);
    setEditBody(bodyBlocksToDoc(post.body));
  }, []);

  const handleEdit = useCallback(
    async (post: Post) => {
      const editingId = editingPostIdRef.current;
      if (editingId != null && editingId !== post.id) {
        const current = postsRef.current.find((p) => p.id === editingId);
        // Compared as the body blocks a save would send, not by document
        // identity: an untouched edit is not "unsaved changes" (todo 526).
        const { isUnchangedBody } = await loadForumBody();
        const isDirty = !!current && !isUnchangedBody(editBodyRef.current, current.body);
        if (isDirty) {
          setPendingEditSwitch(post);
          return;
        }
      }
      await startEditing(post);
    },
    [startEditing]
  );

  const handleEditSubmit = useCallback(
    async (e: FormEvent<HTMLFormElement>) => {
      e.preventDefault();
      if (editingPostId == null || isBlankDoc(editBody)) return;
      // An untouched edit sends no PATCH (todo 526): it would only mint a
      // revision identical to the stored body (and, for an untrusted author,
      // re-queue the post for moderation). Saving just closes the editor.
      const current = posts.find((p) => p.id === editingPostId);
      try {
        setEditSubmitting(true);
        const { docToBodyBlocks, isUnchangedBody } = await loadForumBody();
        if (current && isUnchangedBody(editBody, current.body)) {
          editFocusReturnRef.current = editingPostId;
          setEditingPostId(null);
          setEditBody(emptyDoc());
          return;
        }
        setNotice(null);
        setEditError(null);
        const body = docToBodyBlocks(editBody);
        const res = await updatePost(
          editingPostId,
          { body },
          editKey.keyFor(JSON.stringify([editingPostId, body]))
        );
        editKey.reset();
        markPostTouched(editingPostId);
        setPosts((prev) => prev.map((p) => (p.id === editingPostId ? res.post : p)));
        if (res.status === 'pending') {
          setNotice('Your edit was submitted and is awaiting moderation.');
        }
        editFocusReturnRef.current = editingPostId;
        setEditingPostId(null);
        setEditBody(emptyDoc());
      } catch (err) {
        logger.error('Error editing post', {
          component: 'ThreadDetailPage',
          error: err,
          context: { postId: editingPostId },
        });
        setEditError(err instanceof Error ? err.message : 'Failed to save edit');
      } finally {
        setEditSubmitting(false);
      }
    },
    [editingPostId, editBody, posts, editKey]
  );

  const cancelEdit = useCallback(() => {
    editFocusReturnRef.current = editingPostIdRef.current;
    setEditingPostId(null);
    setEditBody(emptyDoc());
  }, []);

  // Save and Cancel unmount themselves with the editor: hand focus back to
  // the post's Edit button instead of <body> (audit F56).
  useEffect(() => {
    const postId = editFocusReturnRef.current;
    if (editingPostId != null || postId == null) return;
    editFocusReturnRef.current = null;
    if (document.activeElement && document.activeElement !== document.body) return;
    document
      .getElementById(`post-${postId}`)
      ?.querySelector<HTMLElement>('button[title="Edit post"]')
      ?.focus({ preventScroll: true });
  }, [editingPostId]);

  // Confirmed the unsaved-edit discard (M27): switch to the post the user asked
  // to edit, dropping the previous edit's changes.
  const confirmEditSwitch = useCallback(() => {
    if (pendingEditSwitch) {
      startEditing(pendingEditSwitch).catch((err: unknown) => {
        setEditError(err instanceof Error ? err.message : EDITOR_LOAD_ERROR);
      });
    }
    setPendingEditSwitch(null);
  }, [pendingEditSwitch, startEditing]);

  if (loading) {
    return (
      <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
        <ThreadDetailSkeleton />
      </div>
    );
  }

  if (notFound) return <NotFoundPage />;

  if (error || !thread) {
    return (
      <div className="max-w-5xl mx-auto px-4 sm:px-6 lg:px-8 py-8">
        <ForumErrorState
          message={error || 'Thread not found'}
          onRetry={() => setReloadKey((k) => k + 1)}
        />
      </div>
    );
  }

  // Rail: participants derive from already-loaded posts (no new fetch).
  const participants = posts.reduce<
    { username: string; display: string; avatar?: string | null }[]
  >((acc, p) => {
    if (
      p.author.username !== DELETED_AUTHOR_USERNAME &&
      !acc.some((a) => a.username === p.author.username)
    ) {
      acc.push({
        username: p.author.username,
        display: p.author.display_name || p.author.username,
        avatar: p.author.avatar,
      });
    }
    return acc;
  }, []);

  const lockedWithDraft = thread.is_locked && isAuthenticated && !isEmptyDoc(replyBody);

  // Rail: the cached board page, minus this thread and pinned topics — pinned
  // announcements sort first server-side (-is_pinned) and would otherwise
  // permanently occupy every slot. List items carry an empty category, so
  // links below build paths from this thread's own (same-board) category.
  const railThreads = boardThreads
    .filter((t) => t.id !== thread.id && !t.is_pinned)
    .slice(0, RAIL_BOARD_TOPICS_LIMIT);

  const forumTheme = forumThemeAttr(forumRow?.theme);
  const forumCaps = forumRow?.capabilities;
  // A member who may not reply here (todo 677), or a closed forum (669).
  const replyRefused = isAuthenticated && forumCaps != null && !forumCaps.can_reply;
  const canAttach = forumCaps?.can_attach ?? true;

  return (
    <div
      className={`max-w-5xl mx-auto px-4 sm:px-6 lg:px-8 py-8${forumTheme ? ' forum-theme' : ''}`}
      data-forum-theme={forumTheme}
      data-testid="thread-page"
    >
      <PageMeta
        title={`${thread.title} · Houseplant MD`}
        description={`${thread.title} — a discussion in ${thread.category.name} on the Houseplant MD community forum.`}
        og={{
          title: thread.title,
          description: `A discussion in ${thread.category.name} on Houseplant MD.`,
          // Canonical topic URL — drop any ?query/#hash; the SPA is client-only.
          url: `${window.location.origin}${window.location.pathname}`,
          type: 'article',
        }}
      />
      {/* Breadcrumb — collection path, in the mono data voice. The
          thread-title crumb stays normal case: user content is never shouted. */}
      <nav className="gt-label mb-6" aria-label="Breadcrumb">
        <ol className="flex items-center gap-2 min-w-0">
          <li>
            <Link to="/forum" viewTransition className="hover:text-primary">
              Forum
            </Link>
          </li>
          <li aria-hidden="true">/</li>
          {parentCategory && (
            <>
              <li>{parentCategory.name}</li>
              <li aria-hidden="true">/</li>
            </>
          )}
          <li>
            <Link to={`/forum/${categorySlug}`} viewTransition className="hover:text-primary">
              {thread.category.name}
            </Link>
          </li>
          <li aria-hidden="true">/</li>
          <li aria-current="page" className="normal-case tracking-normal text-ink-2 truncate">
            {thread.title}
          </li>
        </ol>
      </nav>

      {/* Thread Header — the label block, closed by a single rule */}
      <header className="mb-8 border-b border-line-2 pb-6">
        <div className="gt-label flex flex-wrap items-center gap-x-2 gap-y-1 mb-2">
          <span>
            {thread.category.icon && (
              <span className="mr-1" aria-hidden="true">
                {thread.category.icon}
              </span>
            )}
            {thread.category.name}
          </span>
          {thread.is_pinned && (
            <>
              <span aria-hidden="true">·</span>
              <span className="inline-flex items-center gap-1 text-clay">
                <Pin className="h-3.5 w-3.5" aria-hidden="true" /> Pinned
              </span>
            </>
          )}
          {thread.is_locked && (
            <>
              <span aria-hidden="true">·</span>
              <span className="inline-flex items-center gap-1">
                <Lock className="h-3.5 w-3.5" aria-hidden="true" /> Locked
              </span>
            </>
          )}
          <span aria-hidden="true">·</span>
          <span className="inline-flex items-center gap-1">
            <Reply className="h-3.5 w-3.5" aria-hidden="true" /> {totalPosts} replies
          </span>
          <span aria-hidden="true">·</span>
          <span className="inline-flex items-center gap-1">
            <Eye className="h-3.5 w-3.5" aria-hidden="true" /> {thread.view_count} views
          </span>
        </div>

        <div className="flex items-start justify-between flex-wrap gap-4">
          <div className="min-w-0 grow basis-80">
            <h1
              className="gt-display break-words text-ink mb-3"
              style={{ viewTransitionName: `thread-${thread.id}` }}
            >
              {thread.title}
            </h1>

            <p className="text-sm text-ink-3">
              started by{' '}
              {thread.author.username === DELETED_AUTHOR_USERNAME ? (
                <strong className="text-ink-2">
                  {thread.author.display_name || thread.author.username}
                </strong>
              ) : (
                <Link
                  to={userProfilePath(thread.author.username)}
                  className="font-semibold text-ink-2 hover:text-primary hover:underline"
                >
                  {thread.author.display_name || thread.author.username}
                </Link>
              )}
            </p>
          </div>

          {/* The title block's real flex-basis (basis-80, not flex-1's zero)
              makes this pair wrap to its own row wherever both do not fit, so
              a phone gives the title the full width (audit F301). */}
          {isAuthenticated && (
            <div className="flex flex-wrap items-center gap-2">
              <Button
                onClick={handleToggleBookmark}
                variant={thread.is_bookmarked ? 'outline' : 'primary'}
                loading={bookmarking}
                disabled={bookmarking}
                className="min-h-11 gap-2"
              >
                {thread.is_bookmarked ? (
                  <>
                    <BookmarkCheck className="h-3.5 w-3.5" aria-hidden="true" /> Bookmarked
                  </>
                ) : (
                  <>
                    <Bookmark className="h-3.5 w-3.5" aria-hidden="true" /> Bookmark
                  </>
                )}
              </Button>
              <Button
                onClick={handleToggleSubscription}
                variant={thread.is_subscribed ? 'outline' : 'primary'}
                loading={subscribing}
                disabled={subscribing}
                className="min-h-11 gap-2"
              >
                {thread.is_subscribed ? (
                  <>
                    <BellOff className="h-3.5 w-3.5" aria-hidden="true" /> Following
                  </>
                ) : (
                  <>
                    <Bell className="h-3.5 w-3.5" aria-hidden="true" /> Follow
                  </>
                )}
              </Button>
            </div>
          )}
        </div>
      </header>

      {/* Write-path notice (moderation outcomes, Bookmark/Follow errors). Persistent live
          region: the container is always mounted so swapping its text is read
          out by a screen reader — a conditionally-mounted `role` node generally
          is NOT announced (audit M26/AC1). Visually collapsed when empty. */}
      <div
        aria-live="polite"
        aria-atomic="true"
        className={
          notice
            ? 'mb-6 rounded-md border border-line bg-surface-2 px-4 py-3 text-ink-2'
            : 'sr-only'
        }
      >
        {notice}
      </div>

      {/* Premium AI thread summary (todo 414). Signed-in only — the server
          decides premium (403 latches the panel off for the session). Keyed on
          the topic so navigating threads resets its state and stops any
          in-flight poll for the thread no longer shown. `postCount` is the live
          post count INCLUDING the opener — what the server's too_short counts —
          while `totalPosts` is the API's reply_count, which excludes it, hence
          the +1 (todo 433). At the end of a thread the new-replies poll only
          moves `newReplyCount` until the pill is clicked, so add it, or the
          button stays hidden on a thread that has grown past MIN_POSTS (todo
          554). */}
      {isAuthenticated && topicId != null && (
        <ThreadSummaryPanel
          key={topicId}
          topicId={topicId}
          postCount={totalPosts + newReplyCount + 1}
        />
      )}

      {/* The event the thread was started for: about the topic, like the cards below. */}
      {event && (
        <ThreadEventCard
          key={eventKey}
          event={event}
          signedIn={isAuthenticated}
          onDateChange={changeDate}
          onReload={rereadEvent}
        />
      )}

      {/* The plant-ID snapshot, above the opening post (audit M6). Outside the
          posts list on purpose: it belongs to the TOPIC, so it must survive the
          opening post being edited, redacted, or paginated away. */}
      {thread?.identification && (
        <IdentificationCard
          identification={thread.identification}
          solvedPostId={thread.solved_post_id}
        />
      )}

      {/* The topic's poll (audit M8). Above the posts for the same reason the
          ID card is: it belongs to the TOPIC, not to a post, so it must not
          paginate away. Keyed on the poll id so navigating between two poll
          threads remounts it rather than carrying the previous poll's local
          vote state across. */}
      {thread?.poll && topicId != null && (
        <PollCard
          key={thread.poll.id}
          poll={thread.poll}
          canVote={isAuthenticated}
          // topicId (parsed from the URL), NOT Number(thread.id): `id` is the
          // display-shaped string every mapper produces, and every other call
          // on this page — fetchThread, the subscribe/bookmark toggles —
          // already uses topicId as the canonical numeric id.
          onVote={(optionIds) => votePoll(topicId, optionIds)}
        />
      )}

      {/* Posts List — one Canopy card per post. The solution ring lives on
          PostCard's `isSolution` prop; the just-posted highlight is the same
          `.canopy-flash` ring the deep-link arrival effect uses. */}
      <div className="mb-8 flex flex-col gap-4">
        {posts.map((post) => {
          const isSolution = isSolvedPost(thread, post.id);
          return editingPostId === post.id ? (
            <div key={post.id}>
              <form
                onSubmit={handleEditSubmit}
                className="canopy-card space-y-3 rounded-md p-5 sm:p-6"
              >
                <span className="gt-label block">Edit post</span>
                <TipTapEditor
                  key={post.id}
                  autoFocus
                  content={editBody}
                  onChange={setEditBody}
                  allowImages={canAttach}
                  forumId={thread.category.id || undefined}
                />
                <InlineError message={editError} />
                <div className="flex gap-2">
                  <Button
                    type="submit"
                    variant="primary"
                    disabled={isBlankDoc(editBody) || editSubmitting}
                    loading={editSubmitting}
                  >
                    Save
                  </Button>
                  <Button type="button" variant="outline" onClick={cancelEdit}>
                    Cancel
                  </Button>
                </div>
              </form>
            </div>
          ) : (
            <div
              key={post.id}
              id={`post-${post.id}`}
              className={
                justPostedId === post.id || flashIds.includes(post.id) ? 'canopy-flash' : undefined
              }
            >
              <PostCard
                post={post}
                onEdit={handleEdit}
                onDelete={handleDelete}
                onReact={isAuthenticated ? handleReact : undefined}
                onReport={isAuthenticated ? handleReport : undefined}
                onBlock={isAuthenticated ? handleBlockAuthor : undefined}
                onUnblock={isAuthenticated ? handleUnblockAuthor : undefined}
                onMute={isAuthenticated ? handleMuteAuthor : undefined}
                onUnmute={isAuthenticated ? handleUnmuteAuthor : undefined}
                // Only where there is a composer to quote INTO: a locked
                // thread renders none (todo 342).
                onQuote={isAuthenticated && !thread.is_locked ? handleQuote : undefined}
                deleteError={deleteError?.postId === post.id ? deleteError.message : null}
                isSolution={isSolution}
                // Offered only to a viewer the backend says may mark, and never
                // on the opening post — a question is not its own answer, and
                // the endpoint 422s it.
                onToggleSolution={
                  thread?.can_mark_solution && !post.is_first_post
                    ? handleToggleSolution
                    : undefined
                }
              />
            </div>
          );
        })}
      </div>

      {/* New replies since load — offer, never auto-insert (todo 346). The
          live region stays mounted (sr-only while empty) so the arrival of
          the offer is announced; a conditionally rendered aria-live node is
          created already containing its content and says nothing. */}
      <div
        className={
          isAuthenticated && newReplyCount > 0
            ? 'sticky bottom-4 z-10 mb-4 flex flex-col items-center gap-2'
            : 'sr-only'
        }
        aria-live="polite"
        aria-atomic="true"
      >
        {isAuthenticated && newReplyCount > 0 && (
          <Button
            onClick={handleLoadNewReplies}
            variant="outline"
            loading={loadingNewReplies}
            disabled={loadingNewReplies}
            className="min-h-11 shadow-2"
          >
            {loadingNewReplies
              ? 'Loading...'
              : `Load ${newReplyCount} new ${newReplyCount === 1 ? 'reply' : 'replies'}`}
          </Button>
        )}
        {isAuthenticated && newReplyCount > 0 && newRepliesError && (
          <p className="rounded-md bg-surface px-3 py-1 text-sm text-error">{newRepliesError}</p>
        )}
      </div>

      {/* Load More Button (cursor pagination) */}
      {nextCursor && (
        <div className="mb-8 text-center">
          <Button
            onClick={handleLoadMore}
            variant="outline"
            loading={loadingMore}
            disabled={loadingMore}
            className="min-h-11"
          >
            {loadingMore
              ? 'Loading...'
              : // totalPosts is reply_count (excludes the opening post), so compare it
                // against loaded REPLIES, not all loaded posts, or it under-counts by 1.
                `Load More Posts (${Math.max(
                  0,
                  totalPosts - posts.filter((p) => !p.is_first_post).length
                )} remaining)`}
          </Button>
          <InlineError message={loadMoreError} className="mt-2" />
        </div>
      )}

      {/* Reply composer — hidden when the thread is locked/closed, unless the
          lock landed live while this reader was typing: then the text stays
          and only sending is disabled (spec: never discard typed text). */}
      {thread.is_locked && !lockedWithDraft ? (
        <div className="canopy-card rounded-md mt-8 p-6 text-center">
          <p className="inline-flex items-center gap-2 text-ink-2">
            <Lock className="h-3.5 w-3.5" aria-hidden="true" /> This thread is locked — new replies
            are disabled.
          </p>
        </div>
      ) : replyRefused ? (
        <div className="canopy-card rounded-md mt-8 p-6 text-center" data-testid="reply-refused">
          <p className="inline-flex items-center gap-2 text-ink-2">
            <Lock className="h-3.5 w-3.5" aria-hidden="true" />
            {forumRow?.is_closed
              ? 'This forum is closed — new replies are disabled.'
              : 'You cannot reply in this forum.'}
          </p>
        </div>
      ) : !isAuthenticated ? (
        <div className="canopy-card rounded-md mt-8 p-6 text-center">
          <p className="text-ink-2">
            <Link to="/login" state={{ from: location }} className="text-primary hover:underline">
              Log in
            </Link>{' '}
            to post a reply.
          </p>
        </div>
      ) : (
        <form
          ref={composerRef}
          onSubmit={lockedWithDraft ? (e) => e.preventDefault() : handleReply}
          className="canopy-card rounded-md mt-8 p-5 sm:p-6 space-y-3"
        >
          {lockedWithDraft && (
            <p className="inline-flex items-center gap-2 text-ink-2">
              <Lock className="h-3.5 w-3.5" aria-hidden="true" /> This thread is locked — new
              replies are disabled.
            </p>
          )}
          <p className="gt-label">Join the discussion</p>
          <h2 className="gt-h3 text-ink">Post a Reply</h2>
          {draftState !== 'ready' ? (
            <EditorPlaceholder
              failed={draftState === 'failed'}
              onRetry={() => {
                const raw = topicId != null && loadDraft(draftKey('reply', String(topicId)));
                if (raw) restoreDraft(raw);
                else setDraftState('ready');
              }}
            />
          ) : (
            <TipTapEditor
              key={composerKey}
              content={replyBody}
              autoFocus={autoFocusComposer}
              allowImages={canAttach}
              forumId={thread.category.id || undefined}
              onChange={(doc) => {
                setReplyBody(doc);
                if (topicId != null) {
                  // isEmptyDoc, not isBlankDoc: an image-only reply is not
                  // postable yet, but it is a draft worth keeping (todo 538).
                  saveDraft(
                    draftKey('reply', String(topicId)),
                    isEmptyDoc(doc) ? '' : JSON.stringify(doc)
                  );
                }
              }}
              placeholder="Write a reply..."
            />
          )}
          <InlineError message={replyError} />
          <Button
            type="submit"
            variant="primary"
            disabled={lockedWithDraft || isBlankDoc(replyBody) || replySubmitting}
            loading={replySubmitting}
            loadingText="Posting…"
          >
            Post Reply
          </Button>
        </form>
      )}

      <LiveToast toast={toast} onDismiss={() => setToast(null)} />

      {/* Styled confirmations — replace native window.confirm (M24) and guard
          unsaved edits when switching edit targets (M27). */}
      <ConfirmDialog
        open={pendingDelete !== null}
        title="Delete this post?"
        message="This cannot be undone."
        confirmLabel="Delete"
        onConfirm={confirmDelete}
        onCancel={() => setPendingDelete(null)}
      />
      <ConfirmDialog
        open={pendingEditSwitch !== null}
        title="Discard unsaved changes?"
        message="You have unsaved edits on another post. Editing this one will discard them."
        confirmLabel="Discard & edit"
        onConfirm={confirmEditSwitch}
        onCancel={() => setPendingEditSwitch(null)}
      />

      <RailSlot>
        {participants.length > 0 && (
          <RailModule icon={<Users aria-hidden="true" />} title="In this thread">
            <ul className="flex flex-col gap-2.5">
              {participants.slice(0, 6).map((person) => (
                <li key={person.username} className="flex items-center gap-2.5">
                  <Avatar src={person.avatar || specimenAvatar(person.username)} alt="" size="sm" />
                  <Link
                    to={userProfilePath(person.username)}
                    className="min-w-0 truncate text-body-sm font-medium text-ink transition-colors hover:text-primary"
                  >
                    {person.display}
                  </Link>
                </li>
              ))}
            </ul>
          </RailModule>
        )}
        {railThreads.length > 0 && (
          <RailModule
            icon={<MessagesSquare aria-hidden="true" />}
            title={`More in ${thread.category.name}`}
          >
            <ul className="flex flex-col gap-3">
              {railThreads.map((t) => (
                <li key={t.id}>
                  <Link to={threadPath(thread.category, t)} className="group block">
                    <span className="line-clamp-2 text-body-sm font-medium text-ink transition-colors group-hover:text-primary">
                      {t.title}
                    </span>
                    <span className="gt-label mt-0.5 block normal-case tracking-normal">
                      <Timestamp iso={t.last_activity_at} />
                    </span>
                  </Link>
                </li>
              ))}
            </ul>
          </RailModule>
        )}
        <FromTheBlogModule />
      </RailSlot>
    </div>
  );
}
