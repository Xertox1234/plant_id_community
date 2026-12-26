import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart'
    show KeepAliveLink, ProviderListenable;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

import '../../../services/api_service.dart';
import '../../../services/auth_service.dart';
import '../../events/models/thread_event.dart';
import '../../events/providers/events_providers.dart';
import '../models/models.dart';
import '../services/forum_api.dart';
import '../services/forum_sync_service.dart';
import '../services/forum_unlock_store.dart';

part 'forum_providers.g.dart';

/// A cursor-paginated, incrementally-loaded list. [nextUrl] is the absolute
/// `next` cursor URL (null when exhausted).
class PagedList<T> {
  const PagedList({
    required this.items,
    this.nextUrl,
    this.isLoadingMore = false,
  });

  final List<T> items;
  final String? nextUrl;
  final bool isLoadingMore;

  bool get hasMore => nextUrl != null;
}

/// Riverpod 3 retries a failed provider up to 10 times with backoff (about
/// 40 s). A 4xx will not change on retry, so it fails at once; network and
/// server errors keep the default backoff. The forum copy of `blogRetry`
/// (blog_providers.dart), as `gardenRetry` is the garden's.
Duration? forumRetry(int retryCount, Object error) {
  if (error is ApiException) {
    final status = error.statusCode ?? 0;
    if (status >= 400 && status < 500) return null;
  }
  return ProviderContainer.defaultRetry(retryCount, error);
}

/// Who the forum's per-member data is for: null for a guest, else the
/// signed-in member's Firebase uid (a Firebase user still waiting on its JWT
/// is not signed in). A token refresh keeps the same viewer.
///
/// The per-member feeds are families keyed on it, so a new viewer always
/// reads a fresh element: Riverpod carries a provider's last value through a
/// rebuild and into a failed one, which would leave the previous member's
/// forums on screen when the new viewer's fetch fails.
@riverpod
String? forumViewer(Ref ref) => ref.watch(
  authServiceProvider.select(
    // '' only for a JWT with no Firebase user, which no sign-in path makes.
    (s) => s.isAuthenticated ? (s.firebaseUser?.uid ?? '') : null,
  ),
);

/// The forum index for [viewer]: categories, each with its forums and links,
/// in the server's order (`GET /forum/categories/`). Read it through
/// [viewerCategoriesProvider]; invalidate `categoriesProvider` (the whole
/// family) to refetch.
///
/// Signed in, it first waits for the member's unlock tokens to load, so the
/// first request after a cold start already carries them. A forum a sent
/// token did not open (still `is_locked`) drops that token: the dead-token
/// rule (spec §7.4).
@Riverpod(retry: forumRetry)
class Categories extends _$Categories {
  /// Bumped by every fetch, so only the latest one applies the dead-token
  /// rule.
  int _fetches = 0;

  @override
  Future<List<ForumCategory>> build(String? viewer) =>
      _fetch(ref.watch(forumApiProvider));

  Future<void> refresh() async {
    state = const AsyncLoading();
    final fresh = await AsyncValue.guard(
      () => _fetch(ref.read(forumApiProvider)),
    );
    // Whoever asked can have closed meanwhile.
    if (ref.mounted) state = fresh;
  }

  Future<List<ForumCategory>> _fetch(ForumApi api) async {
    final fetch = ++_fetches;
    var sent = const <MapEntry<int, String>>[];
    if (viewer != null) {
      try {
        await ref.read(forumUnlocksProvider.future);
        if (ref.mounted) sent = _sentTokens();
      } catch (_) {
        // The unlocks never fail the feed: it is fetched without them.
      }
    }
    final categories = await api.fetchCategories();
    if (sent.isNotEmpty && ref.mounted && fetch == _fetches) {
      _dropDeadTokens(categories, sent);
    }
    return categories;
  }

  /// The unlocks this request carries: those whose token is in the header
  /// right now, and only on a request with a bearer (the interceptor sends
  /// none without one). The header, not the provider's state, is what the
  /// server will see.
  List<MapEntry<int, String>> _sentTokens() {
    final apiService = ref.read(apiServiceProvider);
    if (!apiService.hasAuthToken) return const [];
    final installed = apiService.forumUnlockTokens.toSet();
    if (installed.isEmpty) return const [];
    final held = ref.read(forumUnlocksProvider).value ?? const {};
    return [
      for (final e in held.entries)
        if (installed.contains(e.value)) e,
    ];
  }

  /// Drops a sent token whose forum came back locked anyway, but only while
  /// the stored token is still the one sent: an unlock made while the
  /// request was out is never dropped by its answer.
  void _dropDeadTokens(
    List<ForumCategory> categories,
    List<MapEntry<int, String>> sent,
  ) {
    final locked = {
      for (final c in categories)
        for (final f in c.forums)
          if (f.isLocked) f.id,
    };
    final unlocks = ref.read(forumUnlocksProvider.notifier);
    for (final entry in sent) {
      if (locked.contains(entry.key)) {
        unawaited(unlocks.drop(entry.key, ifToken: entry.value));
      }
    }
  }
}

/// The forum index for the current viewer. Synchronous on purpose: it hands
/// over the viewer's own element's state as is, so a new viewer starts from
/// loading, never from the previous viewer's list (see [forumViewerProvider]).
@riverpod
AsyncValue<List<ForumCategory>> viewerCategories(Ref ref) =>
    ref.watch(categoriesProvider(ref.watch(forumViewerProvider)));

/// Every forum a member can post in, in feed order: the flat list the topic
/// screen's header and the search filter read. Derived from
/// [viewerCategoriesProvider] (no request of its own); forums still locked
/// for the viewer are left out.
///
/// Not `whenData`: that turns a failure Riverpod is still retrying into a
/// bare loading state, and the error must stay visible.
@riverpod
AsyncValue<List<ForumBoard>> boards(Ref ref) {
  final feed = ref.watch(viewerCategoriesProvider);
  if (feed.hasValue) {
    return AsyncData([
      for (final c in feed.requireValue)
        for (final f in c.forums)
          if (!f.isLocked) f,
    ]);
  }
  if (feed.hasError) return AsyncError(feed.error!, feed.stackTrace!);
  return const AsyncLoading();
}

/// Signed in ([viewer] not null), waits for the member's stored unlock
/// tokens, so a read opened first on a cold start (a push, a deep link)
/// already carries them, as [Categories] does. A guest never waits. The
/// unlocks never fail the read: it is sent without them.
Future<void> _awaitUnlocks(Ref ref, String? viewer) async {
  if (viewer == null) return;
  try {
    await ref.read(forumUnlocksProvider.future);
  } catch (_) {}
}

/// A forum's top contributors: the members with the most posts in it
/// (`GET /forum/boards/{slug}/contributors/`). Keyed on [viewer] because the
/// server leaves out members the viewer has blocked. A 4xx (a locked forum,
/// or a server that predates the endpoint) fails at once; the section that
/// reads it is then simply absent.
@Riverpod(retry: forumRetry)
Future<List<ForumContributor>> boardContributors(
  Ref ref,
  String boardSlug,
  String? viewer,
) async {
  final api = ref.watch(forumApiProvider);
  await _awaitUnlocks(ref, viewer);
  return api.fetchBoardContributors(boardSlug);
}

/// How one board's topic list is sorted and filtered. Both `null` is the
/// server's own order with no filter.
class BoardTopicsFilter {
  const BoardTopicsFilter({this.sort, this.tag});

  /// A `?sort=` value, or `null` for the forum's default order.
  final String? sort;

  /// A tag name (`?tag=`), or `null` for every topic.
  final String? tag;

  @override
  bool operator ==(Object other) =>
      other is BoardTopicsFilter && other.sort == sort && other.tag == tag;

  @override
  int get hashCode => Object.hash(sort, tag);
}

/// The sort and tag filter chosen on a board's topic list. Lives as long as
/// that list is on screen, so leaving the forum clears it.
@riverpod
class BoardTopicsFilterState extends _$BoardTopicsFilterState {
  @override
  BoardTopicsFilter build(String boardSlug) => const BoardTopicsFilter();

  void setSort(String? sort) =>
      state = BoardTopicsFilter(sort: sort, tag: state.tag);

  /// Choosing the active tag again clears it.
  void toggleTag(String tag) => state = BoardTopicsFilter(
    sort: state.sort,
    tag: state.tag == tag ? null : tag,
  );
}

/// Topics in a board, cursor-paginated with [loadMore], in the order and
/// under the tag filter of [boardTopicsFilterStateProvider]. A locked forum
/// answers 403 `forum_locked`, which [forumRetry] does not re-request.
@Riverpod(retry: forumRetry)
class BoardTopics extends _$BoardTopics {
  /// Bumped by every [build]: see [loadMore].
  int _builds = 0;

  /// [viewer] (see [forumViewerProvider]) keys the list on who reads it: a
  /// password forum's topics are per member, and a new viewer must never
  /// see the previous one's list, even when its own fetch fails.
  @override
  Future<PagedList<ForumTopicListItem>> build(
    String boardSlug,
    String? viewer,
  ) async {
    _builds++;
    final api = ref.watch(forumApiProvider);
    await _awaitUnlocks(ref, viewer);
    final filter = ref.watch(boardTopicsFilterStateProvider(boardSlug));
    final page = await api.fetchTopics(
      boardSlug: boardSlug,
      sort: filter.sort,
      tag: filter.tag,
    );
    return PagedList(items: page.items, nextUrl: page.next);
  }

  /// Fetch and append the next page. Rethrows on failure with the loading flag
  /// reset so the caller can surface an error and the user can retry.
  ///
  /// A refresh or a dispose while the page is in flight leaves it belonging
  /// to a feed that no longer exists: it is dropped rather than appended to
  /// the new one or written to a disposed ref (todo 460).
  Future<void> loadMore() async {
    final build = _builds;
    bool superseded() => !ref.mounted || build != _builds;
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: true,
      ),
    );
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchTopics(boardSlug: boardSlug, cursorUrl: current.nextUrl);
      if (superseded()) return;
      // Re-read after the await so a concurrent state change isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: [...latest.items, ...page.items], nextUrl: page.next),
      );
    } on ApiException catch (e) {
      if (superseded()) return;
      // A 404 means the server no longer accepts this cursor: it was minted
      // before a paging change (#1485), or the forum's default sort changed
      // since. Retrying it can never work, so start the list again from page
      // 1 instead of leaving "Load more" failing until the screen is reopened.
      if (e.statusCode == 404) {
        ref.invalidateSelf();
        return;
      }
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    } catch (_) {
      if (superseded()) return;
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    }
  }
}

/// When, and for whom, a topic is read: make one before the read is sent. A
/// topic is read for many reasons and at any time, so an answer can be older
/// than a reply given meanwhile, than a newer answer, or than the member now
/// signed in. Ported from web/src/hooks/useThreadEvent.ts.
class TopicRead {
  /// [read] is `ref.read`.
  TopicRead(T Function<T>(ProviderListenable<T>) read)
    : _viewer = read(forumViewerProvider),
      _mark = read(eventChangesProvider.notifier).mark(),
      _block = read(authorBlockChangesProvider),
      _order = ++_sent;

  static int _sent = 0;

  final String? _viewer;
  final int _mark;

  /// The viewer's last block or unblock by then.
  final AuthorBlockChange? _block;
  final int _order;
}

/// A single topic's detail, plus subscribe/unsubscribe (todo 293), the
/// bookmark toggle and the accepted-answer mark/clear (todo 341).
@riverpod
class TopicDetail extends _$TopicDetail {
  /// One `Idempotency-Key` per (topic, post) mark, reused across retries of
  /// the SAME post and rotated when a different post is marked — the backend
  /// replays a same-key/same-payload retry and 422s a same-key/different-
  /// payload one (docs/rules/flutter.md → Idempotent mobile writes).
  String? _solutionKey;
  String? _solutionFingerprint;

  /// [viewer] keys the topic on who reads it, as [BoardTopics] does.
  @override
  Future<ForumTopicDetail> build(int topicId, String? viewer) async {
    final api = ref.watch(forumApiProvider);
    ref.listen(eventChangesProvider, (previous, _) {
      if (previous != null) _hear(_changes.since(previous));
    });
    // It can be the host's: the server tells a member nothing of the event of
    // a host they blocked. A paused listener is told only of the last one, so
    // it is not asked whose it is.
    ref.listen(authorBlockChangesProvider, (_, _) {
      final topic = state.asData?.value;
      if (topic != null && (topic.event != null || _mayHideEvent)) {
        unawaited(rereadEvent());
      }
    });
    await _awaitUnlocks(ref, viewer);
    var read = TopicRead(ref.read);
    var topic = await api.fetchTopicDetail(topicId);
    bool isOutdated() =>
        _changes
            .since(read._mark)
            .any((change) => outdatesThread(topic.event, change)) ||
        read._block != ref.read(authorBlockChangesProvider) &&
            (topic.event != null || topic.isBlocked);
    while (ref.mounted && isOutdated()) {
      final again = TopicRead(ref.read);
      try {
        topic = await api.fetchTopicDetail(topicId, peek: true);
        read = again;
      } catch (_) {
        // The thread can be read, whatever is next for its event.
        break;
      }
    }
    return ref.mounted ? _withEvent(topic, topic, read) : topic;
  }

  /// The newest read whose event is shown.
  int _shownRead = 0;

  /// Whether that read may have left out an event because the viewer has
  /// blocked its host, who is the topic's author.
  bool _mayHideEvent = false;
  Future<void>? _rereading;
  (int, AuthorBlockChange?)? _rereadingSince;

  EventChanges get _changes => ref.read(eventChangesProvider.notifier);

  /// [topic] with the event of [fresh], which [read] brought, as it is by now.
  /// An event from a newer read stays.
  ForumTopicDetail _withEvent(
    ForumTopicDetail topic,
    ForumTopicDetail fresh,
    TopicRead read,
  ) {
    final ThreadEvent? now;
    if (read._order < _shownRead) {
      now = state.value?.event;
    } else {
      _shownRead = read._order;
      _mayHideEvent = fresh.event == null && fresh.isBlocked;
      now = threadEventWithChanges(fresh.event, _changes.since(read._mark));
    }
    return topic.copyWith(event: now, clearEvent: now == null);
  }

  /// Makes [changes] to the event on screen. A first read in flight takes in
  /// what came since its own mark.
  void _hear(Iterable<EventChange> changes) {
    final topic = state.asData?.value;
    if (topic == null) return;
    final event = threadEventWithChanges(topic.event, changes);
    if (!identical(event, topic.event)) {
      state = AsyncData(topic.copyWith(event: event));
    }
    if (changes.any((change) => outdatesThread(topic.event, change))) {
      unawaited(rereadEvent());
    }
  }

  /// Reads the topic again for its event alone, without counting a view. If
  /// that fails the event stays. Never throws.
  Future<void> rereadEvent() {
    final since = (_changes.mark(), ref.read(authorBlockChangesProvider));
    // One on its way that has missed nothing will do.
    if (_rereading case final reread? when _rereadingSince == since) {
      return reread;
    }
    _rereadingSince = since;
    late final Future<void> reread;
    reread = _rereadEvent().whenComplete(() {
      if (identical(_rereading, reread)) _rereading = null;
    });
    return _rereading = reread;
  }

  Future<void> _rereadEvent() async {
    final read = TopicRead(ref.read);
    final ForumTopicDetail fresh;
    try {
      fresh = await ref
          .read(forumApiProvider)
          .fetchTopicDetail(topicId, peek: true);
    } catch (_) {
      return;
    }
    if (!ref.mounted || read._viewer != viewer) return;
    final topic = state.asData?.value;
    if (topic != null) state = AsyncData(_withEvent(topic, fresh, read));
  }

  /// Replace the topic with a fresh peek read (live replies: the catch-up on
  /// open and the refetch after `topic.updated`). A local write, so the
  /// thread doesn't reload and no view is counted. Dropped if [read] was for
  /// another viewer.
  void applyPeek(ForumTopicDetail fresh, TopicRead read) {
    if (read._viewer != viewer) return;
    state = AsyncData(_withEvent(fresh, fresh, read));
  }

  /// Bookmark if not bookmarked, else remove the bookmark. OPTIMISTIC
  /// (unlike [toggleSubscription]): a bookmark is the viewer's own private
  /// flag with no server-side refusal path beyond auth, so the icon flips at
  /// once and reverts on failure — mirrors the web's handleToggleBookmark.
  /// Rethrows so the caller can surface the error. Splices the bookmarks
  /// feed in place when it is mounted (never invalidates a paged feed).
  Future<void> toggleBookmark() async {
    final current = state.asData?.value;
    if (current == null) return;
    // Re-entrancy guard (review): a double-tap would fire two opposite,
    // key-less writes whose LAST response wins regardless of tap order —
    // the second tap is dropped until the first settles.
    if (_bookmarkInFlight) return;
    _bookmarkInFlight = true;
    try {
      await _toggleBookmarkOnce(current);
    } finally {
      _bookmarkInFlight = false;
    }
  }

  bool _bookmarkInFlight = false;

  /// Pin the topic in its forum, or unpin it. NOT optimistic: a pin reorders
  /// the forum for everyone, so the icon changes only once the server has
  /// agreed. Refetches every board's topic list (the pinned row moves) and
  /// rethrows so the caller can surface the error.
  ///
  /// Returns the topic's pinned state after the call, or `null` when nothing
  /// was sent (no topic loaded yet, or a toggle already in flight). The
  /// caller words its confirmation from this, never from a provider read
  /// after the await: the screen may be gone by then.
  Future<bool?> togglePin() async {
    final current = state.asData?.value;
    if (current == null || _pinInFlight) return null;
    _pinInFlight = true;
    try {
      final pinned = await ref
          .read(forumApiProvider)
          .setTopicPinned(current.id, pinned: !current.isPinned);
      if (!ref.mounted) return pinned;
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isPinned: pinned));
      ref.invalidate(boardTopicsProvider);
      return pinned;
    } finally {
      _pinInFlight = false;
    }
  }

  bool _pinInFlight = false;

  Future<void> _toggleBookmarkOnce(ForumTopicDetail current) async {
    final wasBookmarked = current.isBookmarked;
    state = AsyncData(current.copyWith(isBookmarked: !wasBookmarked));
    final api = ref.read(forumApiProvider);
    final bool bookmarked;
    try {
      bookmarked = wasBookmarked
          ? await api.unbookmarkTopic(topicId)
          : await api.bookmarkTopic(topicId);
    } catch (_) {
      // Re-read after the await so a concurrent subscription toggle isn't
      // lost; only the bookmark flag is rolled back.
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isBookmarked: wasBookmarked));
      rethrow;
    }
    final latest = state.asData?.value ?? current;
    final updated = latest.copyWith(isBookmarked: bookmarked);
    state = AsyncData(updated);
    if (ref.read(bookmarksFeedProvider(viewer).exists)) {
      ref
          .read(bookmarksFeedProvider(viewer).notifier)
          .applyBookmark(updated, bookmarked: bookmarked);
    }
  }

  /// Accept [postId] as this topic's answer. NOT optimistic, deliberately:
  /// `solved_post_id` is SHARED topic state other readers see, and the
  /// backend can legitimately refuse (403 if the viewer's rights changed,
  /// 422 for a non-live post or the opening post) — the badge moves only
  /// once the server confirms where it landed (web: handleToggleSolution).
  /// Rethrows on failure, keeping the idempotency key for a same-post retry.
  Future<void> markSolution(int postId) async {
    // Re-entrancy guard (review): a double-tap re-sends the same
    // Idempotency-Key while the first request holds it → 409 twin. Drop the
    // second tap instead of surfacing a conflict for a succeeding action.
    if (_solutionInFlight) return;
    _solutionInFlight = true;
    try {
      await _markSolutionOnce(postId);
    } finally {
      _solutionInFlight = false;
    }
  }

  bool _solutionInFlight = false;

  Future<void> _markSolutionOnce(int postId) async {
    final current = state.asData?.value;
    if (current == null) return;
    final fingerprint = '$topicId|$postId';
    if (_solutionKey == null || _solutionFingerprint != fingerprint) {
      _solutionKey = const Uuid().v4();
      _solutionFingerprint = fingerprint;
    }
    final key = _solutionKey;
    if (key == null) return;
    final result = await ref
        .read(forumApiProvider)
        .markSolution(topicId: topicId, postId: postId, idempotencyKey: key);
    _solutionKey = null;
    _solutionFingerprint = null;
    _applySolution(result, fallback: current);
  }

  /// Clear this topic's accepted answer (a server-side no-op when unsolved).
  /// Rethrows on failure — same non-optimistic contract as [markSolution].
  Future<void> clearSolution() async {
    final current = state.asData?.value;
    if (current == null) return;
    final result = await ref.read(forumApiProvider).clearSolution(topicId);
    _applySolution(result, fallback: current);
  }

  void _applySolution(
    ForumSolutionResult result, {
    required ForumTopicDetail fallback,
  }) {
    // Re-read after the await so a concurrent bookmark/subscription toggle
    // isn't lost.
    final latest = state.asData?.value ?? fallback;
    state = AsyncData(
      latest.copyWith(
        solvedPostId: result.solvedPostId,
        clearSolvedPostId: !result.isSolved,
      ),
    );
  }

  /// Cast the viewer's ballot in this topic's poll (todo 341 wave 3). The
  /// ballot is marked pending at once — `poll.pendingOptionIds` — so the
  /// card disables its controls without waiting; the COUNTS are never
  /// touched locally: they are shared state every reader sees and the
  /// server can legitimately refuse (409 already voted / closed, 400 over
  /// the cap), so the poll is replaced wholesale by the server's recomputed
  /// one on success and the pending marker is cleared (revert) on failure.
  /// Rethrows so the caller can map the status to copy.
  Future<void> votePoll(List<int> optionIds) async {
    // Re-entrancy guard: a double-tap would send two ballots; the second
    // would only ever 409 against the first, so drop it.
    if (_voteInFlight) return;
    _voteInFlight = true;
    try {
      await _votePollOnce(optionIds);
    } finally {
      _voteInFlight = false;
    }
  }

  bool _voteInFlight = false;

  Future<void> _votePollOnce(List<int> optionIds) async {
    final current = state.asData?.value;
    final poll = current?.poll;
    if (current == null || poll == null || optionIds.isEmpty) return;
    state = AsyncData(
      current.copyWith(poll: poll.copyWith(pendingOptionIds: optionIds)),
    );
    final ForumPoll updated;
    try {
      updated = await ref
          .read(forumApiProvider)
          .votePoll(topicId: topicId, optionIds: optionIds);
    } catch (_) {
      // Re-read after the await so a concurrent bookmark/subscription
      // toggle isn't lost; only the pending marker is rolled back.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        latest.copyWith(
          poll: (latest.poll ?? poll).copyWith(pendingOptionIds: const []),
        ),
      );
      rethrow;
    }
    final latest = state.asData?.value ?? current;
    state = AsyncData(latest.copyWith(poll: updated));
  }

  /// Subscribe if currently unsubscribed, else unsubscribe. Writes back the
  /// server's returned `subscribed` state (like [TopicPosts.toggleReaction],
  /// never just flips the local flag) so a partial failure can't leave the
  /// toggle showing a state the backend disagrees with. Rethrows on failure
  /// — unlike the fire-and-forget reaction toggle, an explicit
  /// subscribe/unsubscribe tap should surface an error to the caller.
  Future<void> toggleSubscription() async {
    final current = state.asData?.value;
    if (current == null) return;
    final api = ref.read(forumApiProvider);
    final subscribed = current.isSubscribed
        ? await api.unsubscribeFromTopic(topicId)
        : await api.subscribeToTopic(topicId);
    // Re-read after the await so a concurrent refresh isn't lost.
    final latest = state.asData?.value ?? current;
    state = AsyncData(latest.withSubscribed(subscribed));
  }
}

/// A public forum profile, keyed by username (`GET /forum/users/{username}/`),
/// plus the viewer's block/unblock of that member (todo 341) and mute/unmute.
@riverpod
class ForumUserProfile extends _$ForumUserProfile {
  @override
  Future<ForumProfile> build(String username) {
    ref.listen(authorMuteChangesProvider, (_, change) {
      if (change != null && change.username == username) {
        _applyMuted(change.muted);
      }
    });
    return ref.watch(forumApiProvider).fetchProfile(username);
  }

  /// Mute if not muted, else unmute. Rethrows; the state changes through
  /// [AuthorMuteChanges], as it does for a mute made from a post.
  Future<void> toggleMute() async {
    final current = state.asData?.value;
    if (current == null) return;
    await ref
        .read(authorMuteChangesProvider.notifier)
        .set(username, muted: !current.isMuted);
  }

  /// A mute clears the activity lists; an unmute refetches them, because the
  /// server sent none while the mute stood.
  void _applyMuted(bool muted) {
    final current = state.asData?.value;
    if (current == null || current.isMuted == muted) return;
    state = AsyncData(current.withMuted(muted));
    if (!muted) ref.invalidateSelf();
  }

  /// Block if not blocked, else unblock. Optimistic with revert (a block is
  /// the viewer's own list, like a bookmark); writes back the server's
  /// returned `blocked` state and rethrows on failure so the screen can map
  /// 400 (self-block) / 429 to copy. Broadcasts the change so a thread
  /// mounted underneath collapses/reveals that author's posts in place
  /// (see [AuthorBlockChanges]).
  Future<void> toggleBlock() async {
    final current = state.asData?.value;
    if (current == null) return;
    // Same re-entrancy guard as toggleBookmark: never two opposite writes.
    if (_blockInFlight) return;
    _blockInFlight = true;
    try {
      await _toggleBlockOnce(current);
    } finally {
      _blockInFlight = false;
    }
  }

  bool _blockInFlight = false;

  Future<void> _toggleBlockOnce(ForumProfile current) async {
    final wasBlocked = current.isBlocked;
    state = AsyncData(current.withBlocked(!wasBlocked));
    final api = ref.read(forumApiProvider);
    final bool blocked;
    try {
      blocked = wasBlocked
          ? await api.unblockUser(username)
          : await api.blockUser(username);
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.withBlocked(wasBlocked));
      rethrow;
    }
    final latest = state.asData?.value ?? current;
    state = AsyncData(latest.withBlocked(blocked));
    ref
        .read(authorBlockChangesProvider.notifier)
        .emit(username: username, blocked: blocked);
  }
}

/// One mute/unmute the viewer just performed, for [AuthorMuteChanges].
class AuthorMuteChange {
  const AuthorMuteChange({required this.username, required this.muted});
  final String username;
  final bool muted;
}

/// The most recent mute/unmute the viewer performed, from a thread or a
/// profile. Every mounted thread and profile splices it locally, for the
/// reasons [AuthorBlockChanges] gives. Its own provider, so a block and a
/// mute made on one profile both reach a paused thread underneath.
@Riverpod(keepAlive: true)
class AuthorMuteChanges extends _$AuthorMuteChanges {
  @override
  AuthorMuteChange? build() => null;

  /// Send the mute or unmute, then broadcast the state the server returned.
  /// Not optimistic: nothing changes unless the server agrees.
  Future<void> set(String username, {required bool muted}) async {
    if (!_inFlight.add(username)) return; // Never two opposite writes.
    try {
      final viewer = ref.read(forumViewerProvider);
      final api = ref.read(forumApiProvider);
      final result = muted
          ? await api.muteUser(username)
          : await api.unmuteUser(username);
      // Signed out or another account meanwhile: not that viewer's mute.
      if (ref.mounted && ref.read(forumViewerProvider) == viewer) {
        emit(username: username, muted: result);
      }
    } finally {
      _inFlight.remove(username);
    }
  }

  final _inFlight = <String>{};

  void emit({required String username, required bool muted}) {
    state = AuthorMuteChange(username: username, muted: muted);
  }
}

/// One block/unblock the viewer just performed, for [AuthorBlockChanges].
class AuthorBlockChange {
  const AuthorBlockChange({required this.username, required this.blocked});
  final String username;
  final bool blocked;
}

/// The most recent block/unblock the viewer performed (todo 341). A block
/// happens on the PROFILE screen but changes what every loaded post by that
/// author should render in a thread mounted underneath — and the profile
/// has no topic id to splice. Invalidating the paged thread would collapse
/// its loaded pages to page 1, so instead each [TopicPosts] listens here
/// and splices `isBlocked` locally. `keepAlive` so an emit is never lost
/// between the profile's call and a thread's listener; listeners are not
/// fired on subscribe, so a newly-built thread never replays a stale event.
@Riverpod(keepAlive: true)
class AuthorBlockChanges extends _$AuthorBlockChanges {
  @override
  AuthorBlockChange? build() => null;

  void emit({required String username, required bool blocked}) {
    state = AuthorBlockChange(username: username, blocked: blocked);
  }
}

/// Safety bound on the page walk in [TopicPosts.refreshAfterReply] — mirrors
/// the web client's MAX_REFRESH_PAGES (ThreadDetailPage.tsx) for a
/// pathologically long thread.
const _maxRefreshPages = 50;

/// Posts in a topic (oldest-first), cursor-paginated with [loadMore], plus a
/// reaction toggle that updates the affected post in place.
@riverpod
class TopicPosts extends _$TopicPosts {
  /// One `Idempotency-Key` per (post, reason, detail) report, reused across
  /// retries of the SAME report and rotated when any of them changes —
  /// mirrors `ConversationThread.send` (docs/rules/flutter.md).
  String? _reportKey;
  String? _reportFingerprint;

  /// Bumped by every [build] and every [refreshAfterReply]: a page fetched
  /// before either belongs to a list that no longer exists (see [loadMore]).
  int _epoch = 0;

  /// [viewer] keys the thread on who reads it, as [BoardTopics] does.
  @override
  Future<PagedList<ForumPost>> build(int topicId, String? viewer) async {
    _epoch++;
    // Before the first await: a block/unblock performed on a profile pushed
    // over this thread splices every loaded post by that author in place
    // (todo 341) — see [AuthorBlockChanges] for why this is not an
    // invalidation.
    ref.listen(authorBlockChangesProvider, (_, change) {
      if (change != null) {
        applyAuthorBlocked(change.username, blocked: change.blocked);
      }
    });
    ref.listen(authorMuteChangesProvider, (_, change) {
      if (change != null) {
        _spliceAuthor(change.username, (p) => p.withMuted(change.muted));
      }
    });
    final api = ref.watch(forumApiProvider);
    await _awaitUnlocks(ref, viewer);
    final page = await api.fetchPosts(topicId: topicId);
    return PagedList(items: page.items, nextUrl: page.next);
  }

  /// Rewrite `isBlocked` on every loaded post by [username] — a local
  /// splice, same discipline as [applyEditedPost].
  void applyAuthorBlocked(String username, {required bool blocked}) =>
      _spliceAuthor(username, (p) => p.withBlocked(blocked));

  /// Mute or unmute a post's author; every loaded post by them follows.
  /// Rethrows so the caller can surface the error.
  Future<void> setAuthorMuted(String username, {required bool muted}) =>
      ref.read(authorMuteChangesProvider.notifier).set(username, muted: muted);

  void _spliceAuthor(String username, ForumPost Function(ForumPost) splice) {
    final current = state.asData?.value;
    if (current == null) return;
    if (!current.items.any((p) => p.author.username == username)) return;
    state = AsyncData(
      PagedList(
        items: [
          for (final p in current.items)
            if (p.author.username == username) splice(p) else p,
        ],
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// Report [postId] for moderator review (todo 341). Rethrows so the
  /// caller can map 400 (own post / already reported) / 429 to copy; the
  /// idempotency key survives a failure for a same-report retry and is
  /// dropped once the server has accepted it.
  Future<void> reportPost({
    required int postId,
    required String reason,
    String? detail,
  }) async {
    // Re-entrancy guard (review): a double-tap re-sends the same
    // Idempotency-Key while the first holds it (409 twin); drop it.
    if (_reportInFlight) return;
    _reportInFlight = true;
    try {
      final fingerprint = '$postId|$reason|${detail ?? ''}';
      if (_reportKey == null || _reportFingerprint != fingerprint) {
        _reportKey = const Uuid().v4();
        _reportFingerprint = fingerprint;
      }
      final key = _reportKey;
      if (key == null) return;
      await ref
          .read(forumApiProvider)
          .reportPost(
            postId: postId,
            reason: reason,
            detail: detail,
            idempotencyKey: key,
          );
      _reportKey = null;
      _reportFingerprint = null;
    } finally {
      _reportInFlight = false;
    }
  }

  bool _reportInFlight = false;

  /// Refetch every page of the thread from the start (todo 291). Posts are
  /// oldest-first, so a just-posted reply is always on the LAST cursor page —
  /// refetching page 1 alone (a plain `invalidate`) never shows it. The reply
  /// endpoint returns no cursor/position for the new post (only its id and
  /// moderation status), so there is no cheaper way to land it in view than
  /// walking every page. Mirrors the web client's `collectAllPosts`
  /// (ThreadDetailPage.tsx). Bounded by [_maxRefreshPages]; on failure,
  /// restores the prior list rather than leaving a stuck spinner or a
  /// half-collected page walk, same discipline as [loadMore].
  ///
  /// On SUCCESS this replaces `state` wholesale with the walk's own local
  /// `items`, unlike [loadMore]/[toggleReaction]'s re-read-and-merge — that's
  /// deliberate: a concurrent [toggleReaction] while the walk is in flight
  /// gets superseded by this method's freshly-fetched server data (the fetch is
  /// strictly newer), rather than the walk trying to preserve a
  /// possibly-stale optimistic local write.
  ///
  /// A rebuild, a later walk or a dispose while this one is in flight
  /// supersedes it: it stops and writes nothing, as [loadMore] does. Stopped
  /// by a later walk, it completes with that walk, so a caller waiting for
  /// the list to hold the reader's own reply (D11) never resumes before it.
  Future<void> refreshAfterReply() {
    final walk = _walkAllPages(++_epoch);
    _walk = walk;
    _walkEpoch = _epoch;
    return walk;
  }

  /// Every post of the thread from the server, walked as [refreshAfterReply]
  /// walks it but writing nothing; null when [_maxRefreshPages] did not
  /// reach the end. For a live catch-up to diff by id (audit F39).
  Future<List<ForumPost>?> fetchAllPosts() async {
    final api = ref.read(forumApiProvider);
    final items = <ForumPost>[];
    String? cursorUrl;
    for (var i = 0; i < _maxRefreshPages; i++) {
      final page = await api.fetchPosts(topicId: topicId, cursorUrl: cursorUrl);
      items.addAll(page.items);
      cursorUrl = page.next;
      if (cursorUrl == null) return items;
    }
    return null;
  }

  /// The latest [refreshAfterReply] walk, and the epoch it started at.
  Future<void>? _walk;
  int _walkEpoch = 0;

  Future<void> _walkAllPages(int epoch) async {
    bool superseded() => !ref.mounted || epoch != _epoch;
    // A later walk (not a rebuild) took over: finish with it.
    Future<void>? successor() =>
        ref.mounted && _walkEpoch == _epoch && _walkEpoch != epoch
        ? _walk
        : null;
    final current = state.asData?.value;
    if (current != null) {
      state = AsyncData(
        PagedList(
          items: current.items,
          nextUrl: current.nextUrl,
          isLoadingMore: true,
        ),
      );
    }
    try {
      final items = <ForumPost>[];
      String? cursorUrl;
      String? next;
      for (var i = 0; i < _maxRefreshPages; i++) {
        final page = await ref
            .read(forumApiProvider)
            .fetchPosts(topicId: topicId, cursorUrl: cursorUrl);
        if (superseded()) {
          await successor();
          return;
        }
        items.addAll(page.items);
        next = page.next;
        if (next == null) break;
        cursorUrl = next;
      }
      state = AsyncData(PagedList(items: items, nextUrl: next));
    } catch (_) {
      if (superseded()) {
        await successor();
        return;
      }
      final latest = state.asData?.value ?? current;
      if (latest != null) {
        state = AsyncData(
          PagedList(items: latest.items, nextUrl: latest.nextUrl),
        );
      }
      rethrow;
    }
  }

  /// Fetch and append the next page. Rethrows on failure with the loading flag
  /// reset. A rebuild, a [refreshAfterReply] or a dispose while the page is
  /// in flight drops it, as [BoardTopics.loadMore] does (todo 460): the
  /// walk already holds that page, so appending it would show it twice.
  Future<void> loadMore() async {
    final epoch = _epoch;
    bool superseded() => !ref.mounted || epoch != _epoch;
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: true,
      ),
    );
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchPosts(topicId: topicId, cursorUrl: current.nextUrl);
      if (superseded()) return;
      // Re-read after the await so a concurrent reaction toggle isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: [...latest.items, ...page.items], nextUrl: page.next),
      );
    } catch (_) {
      if (superseded()) return;
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    }
  }

  /// Toggle a reaction on [postId]. Each tap uses a fresh idempotency key; the
  /// response's `reaction_counts` are written back wholesale so the pill state
  /// never lies on failure.
  ///
  /// Re-entrancy guard per (post, type), like [_bookmarkInFlight] (todo
  /// 465): a second tap while the first toggle is in flight would send a
  /// second toggle — a create then a delete — and the reaction would
  /// silently undo itself, so it is dropped. A different type, or another
  /// post, is not blocked.
  Future<void> toggleReaction(int postId, String type) async {
    if (state.asData?.value == null) return;
    final inFlightKey = '$postId:$type';
    if (!_reactionsInFlight.add(inFlightKey)) return;
    try {
      await _toggleReactionOnce(postId, type);
    } finally {
      _reactionsInFlight.remove(inFlightKey);
    }
  }

  final Set<String> _reactionsInFlight = {};

  Future<void> _toggleReactionOnce(int postId, String type) async {
    final ReactionToggleResult result;
    try {
      result = await ref
          .read(forumApiProvider)
          .toggleReaction(
            postId: postId,
            type: type,
            idempotencyKey: const Uuid().v4(),
          );
    } catch (_) {
      // Fire-and-forget from the UI: a failed toggle leaves the pills as they
      // are rather than throwing an unhandled async error or lying about state.
      return;
    }
    // Re-read state after the await — the list may have changed (e.g. a
    // concurrent loadMore).
    final latest = state.asData?.value;
    if (latest == null) return;
    final index = latest.items.indexWhere((p) => p.id == postId);
    if (index < 0) return;
    final reacted = List<String>.from(latest.items[index].reacted);
    if (result.reacted) {
      if (!reacted.contains(type)) reacted.add(type);
    } else {
      reacted.remove(type);
    }
    final updated = [...latest.items];
    updated[index] = latest.items[index].withReactions(
      reactionCounts: result.reactionCounts,
      reacted: reacted,
    );
    state = AsyncData(
      PagedList(
        items: updated,
        nextUrl: latest.nextUrl,
        isLoadingMore: latest.isLoadingMore,
      ),
    );
  }

  /// Splice a successfully-edited post into place (todo 292). Deliberately
  /// not a full [ref.invalidate]-and-refetch: `TopicPosts.build` always
  /// fetches page 1 only, so invalidating would silently drop any pages the
  /// user had already loaded via [loadMore] on a long thread. The edited
  /// post is already on a currently-loaded page, so a local splice (same
  /// idiom as [toggleReaction]) is both cheaper and preserves scroll depth.
  void applyEditedPost(ForumPost updated) {
    final current = state.asData?.value;
    if (current == null) return;
    final index = current.items.indexWhere((p) => p.id == updated.id);
    if (index < 0) return;
    final items = [...current.items];
    items[index] = updated;
    state = AsyncData(
      PagedList(
        items: items,
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// Insert a post that arrived live, or splice it when its id is already
  /// loaded. Appends: a live insert happens only with every page loaded, and
  /// only for a post that sorts after the last one loaded (TopicLive sends
  /// an older one, such as a restored reply, to the pill instead).
  void applyLivePost(ForumPost post) {
    final current = state.asData?.value;
    if (current == null) return;
    final index = current.items.indexWhere((p) => p.id == post.id);
    final items = [...current.items];
    if (index < 0) {
      items.add(post);
    } else {
      items[index] = post;
    }
    state = AsyncData(
      PagedList(
        items: items,
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// The local half of [deletePost], with no API call: a post someone else
  /// removed (live replies).
  void removeLocal(int postId) {
    final current = state.asData?.value;
    if (current == null || !current.items.any((p) => p.id == postId)) return;
    state = AsyncData(
      PagedList(
        items: current.items.where((p) => p.id != postId).toList(),
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// Delete [postId] (todo 292). Rethrows on failure — unlike
  /// [toggleReaction]'s fire-and-forget swallow, a delete is a deliberate,
  /// confirmed user action and its failure (e.g. a 409 frozen-topic
  /// rejection) must reach the caller to show, not disappear silently.
  Future<void> deletePost(int postId) async {
    await ref.read(forumApiProvider).deletePost(postId: postId);
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      PagedList(
        items: current.items.where((p) => p.id != postId).toList(),
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }
}

/// Recent topics from the offline delta-sync mirror. On open it runs a delta
/// sync (consuming `/sync/` upserts + tombstones); if the network is
/// unavailable it falls back to the cached mirror so the list works offline.
///
/// Keyed on [viewer] (see [forumViewerProvider]): every end of a session
/// clears the mirror on disk (audit F24), and a new viewer must not keep the
/// last one's titles in memory either.
@riverpod
class RecentTopics extends _$RecentTopics {
  @override
  Future<List<ForumTopicStub>> build(String? viewer) async {
    final service = ref.watch(forumSyncServiceProvider);
    try {
      return await service.sync();
    } catch (_) {
      return service.cachedTopics();
    }
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    final next = await AsyncValue.guard(
      () => ref.read(forumSyncServiceProvider).sync(),
    );
    if (ref.mounted) state = next;
  }
}

/// How many topics the forum home's Recent activity shows (owner decision
/// 2026-11-16: the three latest, each collapsed).
const int kHomeRecentTopicsLimit = 3;

/// The home activity feed — the [kHomeRecentTopicsLimit] most recent topics
/// with solved/unread state, pictures and recent repliers. Distinct from
/// [RecentTopics], the offline mirror.
///
/// Keyed on [viewer] (see [forumViewerProvider]): the feed honours the
/// member's forum unlocks, so a new viewer must start from loading, never
/// from the previous one's titles.
@Riverpod(retry: forumRetry)
Future<List<ForumRecentTopic>> homeRecentTopics(Ref ref, String? viewer) async {
  final api = ref.watch(forumApiProvider);
  await _awaitUnlocks(ref, viewer);
  return api.fetchRecentTopics(limit: kHomeRecentTopicsLimit);
}

/// A topic's latest-replies peek. Kept alive while the forum home is mounted
/// ([forumHomeScopeProvider]), so a re-expanded card does not refetch; the
/// home invalidates it on pull-to-refresh and when the viewer changes.
@Riverpod(retry: forumRetry)
Future<ForumLatestReplies> latestReplies(Ref ref, int topicId) {
  // `read`, not `watch`: the peek must not keep the scope itself alive.
  ref.read(forumHomeScopeProvider).hold(ref.keepAlive());
  return ref.watch(forumApiProvider).fetchLatestReplies(topicId);
}

/// The forum home's lifetime, for the data that should outlive a widget on
/// the home but not the home itself (spec §6.4: a peek lives "while the
/// screen is alive"). `ForumScreen` watches it; when the screen goes, it is
/// disposed and releases every peek it held. Read with no home mounted, it
/// is disposed at once and a peek is an ordinary autoDispose read.
@riverpod
ForumHomeScope forumHomeScope(Ref ref) {
  final scope = ForumHomeScope();
  ref.onDispose(scope.close);
  return scope;
}

/// Holds [KeepAliveLink]s until [close].
class ForumHomeScope {
  final List<KeepAliveLink> _links = [];

  void hold(KeepAliveLink link) => _links.add(link);

  void close() {
    for (final link in _links) {
      link.close();
    }
    _links.clear();
  }
}

/// Community counters for the home "Who's online" card.
@Riverpod(retry: forumRetry)
Future<ForumCommunityStats> communityStats(Ref ref) {
  return ref.watch(forumApiProvider).fetchCommunityStats();
}

/// The activity card currently expanded on the forum home (one at a time).
@riverpod
class ExpandedActivityTopic extends _$ExpandedActivityTopic {
  @override
  int? build() => null;

  /// Opens [topicId], or closes it when it is already the open one.
  void toggle(int topicId) => state = state == topicId ? null : topicId;

  void collapse() => state = null;
}

/// A member's own feed read for nobody: a sign-out leaves a still-mounted
/// screen reading the null viewer's element (audit F89). It fails at once,
/// without a request: an anonymous request would only 401, and that 401
/// starts a token refresh and a second session-expired sign-out. An [Error],
/// so Riverpod's default retry never re-runs it.
Never _signedOut() => throw StateError('Signed out: no member feed to load.');

/// The user's notifications (cursor-paginated, newest first).
///
/// The member's own feeds ([NotificationsFeed], [ConversationsFeed],
/// [BookmarksFeed], the DM threads and the two unread counts) are keyed on
/// [viewer] (see [forumViewerProvider]), so a screen the forum branch keeps
/// offstage through a session expiry into another account reads a fresh
/// element, never the last member's rows (audit F89).
@riverpod
class NotificationsFeed extends _$NotificationsFeed {
  @override
  Future<PagedList<ForumNotification>> build(String? viewer) async {
    if (viewer == null) _signedOut();
    final page = await ref.watch(forumApiProvider).fetchNotifications();
    return PagedList(items: page.items, nextUrl: page.next);
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: true,
      ),
    );
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchNotifications(cursorUrl: current.nextUrl);
      // Re-read after the await so a concurrent mark-read isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: [...latest.items, ...page.items], nextUrl: page.next),
      );
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    }
  }

  /// Mark the notifications in [ids] read (splice locally + call the API),
  /// or every unread notification when [ids] is omitted. Refreshes the
  /// unread badge via invalidation rather than a local decrement, so the
  /// badge stays accurate even if another client already read some of them.
  Future<void> markRead({List<int>? ids}) async {
    await ref.read(forumApiProvider).markNotificationsRead(ids: ids);
    final latest = state.asData?.value;
    if (latest != null) {
      final now = DateTime.now();
      final updated = latest.items.map((n) {
        if (ids != null && !ids.contains(n.id)) return n;
        return n.readAt == null ? n.asRead(now) : n;
      }).toList();
      state = AsyncData(
        PagedList(
          items: updated,
          nextUrl: latest.nextUrl,
          isLoadingMore: latest.isLoadingMore,
        ),
      );
    }
    ref.invalidate(unreadNotificationCountProvider(viewer));
  }
}

/// Unread notification count, for the bell badge.
@riverpod
Future<int> unreadNotificationCount(Ref ref, String? viewer) {
  // Nobody signed in has nothing unread: no request (see [_signedOut]).
  if (viewer == null) return Future.value(0);
  return ref.watch(forumApiProvider).fetchUnreadNotificationCount();
}

/// The user's DM inbox (cursor-paginated, most recent activity first).
/// Keyed on [viewer], like [NotificationsFeed].
@riverpod
class ConversationsFeed extends _$ConversationsFeed {
  @override
  Future<PagedList<ForumConversation>> build(String? viewer) async {
    if (viewer == null) _signedOut();
    final page = await ref.watch(forumApiProvider).fetchConversations();
    return PagedList(items: page.items, nextUrl: page.next);
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: true,
      ),
    );
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchConversations(cursorUrl: current.nextUrl);
      // Re-read after the await so a concurrent state change isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: [...latest.items, ...page.items], nextUrl: page.next),
      );
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    }
  }

  /// The thread was opened (the server marked it read): zero that row's
  /// unread count in place. A whole-provider invalidation would refetch
  /// page 1 only and drop every page `loadMore` had appended — the same
  /// discipline as `TopicPosts.applyEditedPost`.
  void markRead(int conversationId) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      PagedList(
        items: [
          for (final row in current.items)
            if (row.id == conversationId) row.copyWith(unreadCount: 0) else row,
        ],
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// A message was sent in [conversation]: the row moves to the top with
  /// the new preview (own message → "You: …", never unread). A conversation
  /// the loaded pages don't hold yet (first message) is inserted at the top.
  void applyActivity(ForumConversation conversation) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      PagedList(
        items: [
          conversation,
          for (final row in current.items)
            if (row.id != conversation.id) row,
        ],
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// A group's roster changed (member added/removed, todo 350): rewrite
  /// that row in place. Membership is not activity, so the row keeps its
  /// position; a row the loaded pages don't hold is left alone.
  void replaceRow(ForumConversation conversation) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      PagedList(
        items: [
          for (final row in current.items)
            if (row.id == conversation.id) conversation else row,
        ],
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }

  /// I left group [conversationId] (todo 350): drop its row — a removed
  /// member no longer sees the conversation server-side (inbox 404).
  void remove(int conversationId) {
    final current = state.asData?.value;
    if (current == null) return;
    state = AsyncData(
      PagedList(
        items: [
          for (final row in current.items)
            if (row.id != conversationId) row,
        ],
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }
}

/// Conversations with unread messages, for the inbox badge.
@riverpod
Future<int> unreadConversationCount(Ref ref, String? viewer) {
  // Nobody signed in has nothing unread: no request (see [_signedOut]).
  if (viewer == null) return Future.value(0);
  return ref.watch(forumApiProvider).fetchUnreadConversationCount();
}

/// The viewer's bookmarked topics (cursor-paginated, most recently
/// bookmarked first — todo 341). Keyed on [viewer], like
/// [NotificationsFeed].
@riverpod
class BookmarksFeed extends _$BookmarksFeed {
  @override
  Future<PagedList<ForumTopicListItem>> build(String? viewer) async {
    if (viewer == null) _signedOut();
    final page = await ref.watch(forumApiProvider).fetchBookmarks();
    return PagedList(items: page.items, nextUrl: page.next);
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: true,
      ),
    );
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchBookmarks(cursorUrl: current.nextUrl);
      // Re-read after the await so a concurrent splice isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: [...latest.items, ...page.items], nextUrl: page.next),
      );
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        PagedList(items: latest.items, nextUrl: latest.nextUrl),
      );
      rethrow;
    }
  }

  /// The thread screen toggled [topic]'s bookmark: drop the row on
  /// unbookmark, or insert it at the top (most recent first) on bookmark. A
  /// whole-provider invalidation would refetch page 1 only and drop every
  /// page `loadMore` had appended — the same discipline as
  /// `ConversationsFeed.markRead`.
  void applyBookmark(ForumTopicDetail topic, {required bool bookmarked}) {
    final current = state.asData?.value;
    if (current == null) return;
    final without = [
      for (final row in current.items)
        if (row.id != topic.id) row,
    ];
    state = AsyncData(
      PagedList(
        items: bookmarked
            ? [ForumTopicListItem.fromDetail(topic), ...without]
            : without,
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
  }
}

/// State for [ConversationThread]. [messages] are held oldest → newest (the
/// display order); [olderCursorUrl] is the API's `next` cursor, which on a
/// newest-first endpoint walks toward OLDER messages.
class ConversationThreadState {
  const ConversationThreadState({
    required this.conversation,
    required this.messages,
    this.olderCursorUrl,
    this.isLoadingOlder = false,
    this.isSending = false,
    this.isUnavailable = false,
  });

  /// `null` until the first message is sent — no conversation row exists
  /// yet for a pair who have never messaged.
  final ForumConversation? conversation;
  final List<ForumDirectMessage> messages;
  final String? olderCursorUrl;
  final bool isLoadingOlder;
  final bool isSending;

  /// The conversation resolved to a 404 — I am not (or am no longer) a
  /// participant, so there is nothing to read. A group thread renders its
  /// own copy for this instead of the generic error; a direct thread never
  /// sets it (an absent 1:1 row is "not started yet", not "gone").
  final bool isUnavailable;

  bool get hasOlder => olderCursorUrl != null;

  ConversationThreadState copyWith({
    ForumConversation? conversation,
    List<ForumDirectMessage>? messages,
    String? olderCursorUrl,
    bool clearOlderCursor = false,
    bool? isLoadingOlder,
    bool? isSending,
    bool? isUnavailable,
  }) {
    return ConversationThreadState(
      conversation: conversation ?? this.conversation,
      messages: messages ?? this.messages,
      olderCursorUrl: clearOlderCursor
          ? null
          : (olderCursorUrl ?? this.olderCursorUrl),
      isLoadingOlder: isLoadingOlder ?? this.isLoadingOlder,
      isSending: isSending ?? this.isSending,
      isUnavailable: isUnavailable ?? this.isUnavailable,
    );
  }
}

/// A 1:1 DM thread with [username] (todo 339): resolves the conversation
/// (absent until first send), pages older messages, and sends.
///
/// Every page from the API is newest-first; it is reversed on the way in so
/// [ConversationThreadState.messages] reads oldest → newest like a chat.
@riverpod
class ConversationThread extends _$ConversationThread {
  /// One `Idempotency-Key` per composed message, reused across retries of
  /// the SAME body and rotated when the body changes — the backend replays
  /// a same-key/same-payload retry and 422s a same-key/different-payload
  /// one (docs/rules/flutter.md → Idempotent mobile writes).
  String? _sendKey;
  String? _sendFingerprint;

  /// Keyed on [viewer], like [NotificationsFeed]; it splices only that
  /// viewer's inbox, so a send that lands after an account switch never
  /// touches the next member's.
  @override
  Future<ConversationThreadState> build(String username, String? viewer) async {
    if (viewer == null) _signedOut();
    final api = ref.watch(forumApiProvider);
    final conversation = await api.fetchConversationWith(username);
    if (conversation == null) {
      return const ConversationThreadState(conversation: null, messages: []);
    }
    final page = await api.fetchMessages(conversationId: conversation.id);
    // Reading marks the conversation read server-side. The badge is cheap to
    // refetch (invalidate); the inbox row is spliced in place IF the inbox
    // is alive — invalidating it would collapse its loaded pages to page 1.
    ref.invalidate(unreadConversationCountProvider(viewer));
    if (ref.read(conversationsFeedProvider(viewer).exists)) {
      ref
          .read(conversationsFeedProvider(viewer).notifier)
          .markRead(conversation.id);
    }
    return ConversationThreadState(
      conversation: conversation,
      messages: page.items.reversed.toList(growable: false),
      olderCursorUrl: page.next,
    );
  }

  /// Fetch the next (older) page and prepend it. Rethrows on failure with
  /// the loading flag reset so the caller can surface an error and retry.
  Future<void> loadOlder() async {
    final current = state.asData?.value;
    final conversation = current?.conversation;
    if (current == null || conversation == null) return;
    if (!current.hasOlder || current.isLoadingOlder) return;
    state = AsyncData(current.copyWith(isLoadingOlder: true));
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchMessages(
            conversationId: conversation.id,
            cursorUrl: current.olderCursorUrl,
          );
      // Re-read after the await so a concurrent send isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        latest.copyWith(
          messages: [...page.items.reversed, ...latest.messages],
          olderCursorUrl: page.next,
          clearOlderCursor: page.next == null,
          isLoadingOlder: false,
        ),
      );
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isLoadingOlder: false));
      rethrow;
    }
  }

  /// Send [body]; appends the server's echo of the message and, on the
  /// first send, resolves the newly-created conversation. Rethrows so the
  /// UI can map 403 (blocked) / 400 (empty or spam-screened) to copy.
  Future<void> send(String body) async {
    final current = state.asData?.value;
    if (current == null || current.isSending) return;
    final trimmed = body.trim();
    if (trimmed.isEmpty) return;
    final fingerprint = '$username|$trimmed';
    if (_sendKey == null || _sendFingerprint != fingerprint) {
      _sendKey = const Uuid().v4();
      _sendFingerprint = fingerprint;
    }
    final key = _sendKey;
    if (key == null) return;
    state = AsyncData(current.copyWith(isSending: true));
    final api = ref.read(forumApiProvider);
    try {
      final message = await api.sendMessage(
        username: username,
        body: trimmed,
        idempotencyKey: key,
      );
      _sendKey = null;
      _sendFingerprint = null;
      var latest = state.asData?.value ?? current;
      if (latest.conversation == null) {
        // First message between this pair: the row now exists server-side.
        // A failed lookup here must not turn a successful send into an
        // error — the message is already on the list below.
        try {
          final conversation = await api.fetchConversationWith(username);
          latest = state.asData?.value ?? latest;
          if (conversation != null) {
            latest = latest.copyWith(conversation: conversation);
          }
        } catch (_) {
          // Resolved on the next open instead.
        }
      }
      state = AsyncData(
        latest.copyWith(
          messages: [...latest.messages, message],
          isSending: false,
        ),
      );
      final row = latest.conversation;
      if (row != null && ref.read(conversationsFeedProvider(viewer).exists)) {
        ref
            .read(conversationsFeedProvider(viewer).notifier)
            .applyActivity(
              row.copyWith(
                unreadCount: 0,
                lastMessageAt: message.createdAt,
                lastMessage: ForumLastMessage(
                  body: message.body,
                  isMine: true,
                  sender: message.sender,
                  createdAt: message.createdAt,
                ),
              ),
            );
      }
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isSending: false));
      rethrow;
    }
    ref.invalidate(unreadConversationCountProvider(viewer));
  }
}

/// A group DM thread by conversation id (todo 350). Same state shape and
/// paging as [ConversationThread]; sends through the by-id endpoint and
/// manages the roster. The contract has no conversation-detail endpoint, so
/// the inbox row is taken from the mounted inbox when it holds it (row tap,
/// or a just-created group spliced in) and otherwise from inbox page 1; a
/// row not found there leaves [ConversationThreadState.conversation] null —
/// messages and sending still work by id, only the title/roster degrade.
@riverpod
class GroupConversationThread extends _$GroupConversationThread {
  /// One `Idempotency-Key` per composed message, reused across retries of
  /// the SAME body and rotated when the body changes (docs/rules/flutter.md
  /// → Idempotent mobile writes).
  String? _sendKey;
  String? _sendFingerprint;

  /// Keyed on [viewer], like [ConversationThread].
  @override
  Future<ConversationThreadState> build(
    int conversationId,
    String? viewer,
  ) async {
    if (viewer == null) _signedOut();
    final api = ref.watch(forumApiProvider);
    final conversation = await _resolveConversation(api);
    if (conversation == null) {
      // The detail GET 404'd: not a participant, removed, or the group is
      // gone. Reading its messages would only 404 too — surface the
      // unavailable copy instead of an error the user can't act on.
      return const ConversationThreadState(
        conversation: null,
        messages: [],
        isUnavailable: true,
      );
    }
    final page = await api.fetchMessages(conversationId: conversationId);
    // Reading marks my participant row read server-side — same badge /
    // inbox-splice discipline as the direct thread.
    ref.invalidate(unreadConversationCountProvider(viewer));
    if (ref.read(conversationsFeedProvider(viewer).exists)) {
      ref
          .read(conversationsFeedProvider(viewer).notifier)
          .markRead(conversationId);
    }
    return ConversationThreadState(
      conversation: conversation,
      messages: page.items.reversed.toList(growable: false),
      olderCursorUrl: page.next,
    );
  }

  /// The group's inbox row. A mounted inbox is only a CACHE — the by-id
  /// detail GET is the source of truth, so a deep link or a restored route
  /// with no inbox behind it still resolves the title, roster and
  /// `can_manage`. Never scan inbox page 1: a group past page 1 would land
  /// on a permanently disabled screen.
  ///
  /// `null` means the GET 404'd (see [ForumApi.fetchConversation]); any
  /// other failure propagates as the provider's error state.
  Future<ForumConversation?> _resolveConversation(ForumApi api) async {
    if (ref.read(conversationsFeedProvider(viewer).exists)) {
      final rows = ref
          .read(conversationsFeedProvider(viewer))
          .asData
          ?.value
          .items;
      if (rows != null) {
        for (final row in rows) {
          if (row.id == conversationId) return row;
        }
      }
    }
    return api.fetchConversation(conversationId);
  }

  /// Fetch the next (older) page and prepend it. Rethrows on failure with
  /// the loading flag reset so the caller can surface an error and retry.
  Future<void> loadOlder() async {
    final current = state.asData?.value;
    if (current == null || !current.hasOlder || current.isLoadingOlder) {
      return;
    }
    state = AsyncData(current.copyWith(isLoadingOlder: true));
    try {
      final page = await ref
          .read(forumApiProvider)
          .fetchMessages(
            conversationId: conversationId,
            cursorUrl: current.olderCursorUrl,
          );
      // Re-read after the await so a concurrent send isn't lost.
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        latest.copyWith(
          messages: [...page.items.reversed, ...latest.messages],
          olderCursorUrl: page.next,
          clearOlderCursor: page.next == null,
          isLoadingOlder: false,
        ),
      );
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isLoadingOlder: false));
      rethrow;
    }
  }

  /// Send [body] through `POST /forum/conversations/<id>/messages/` and
  /// append the server's echo. Rethrows so the UI can map 403 (not a
  /// member / block-paired) and 400 (empty or spam-screened) to copy.
  Future<void> send(String body) async {
    final current = state.asData?.value;
    if (current == null || current.isSending) return;
    final trimmed = body.trim();
    if (trimmed.isEmpty) return;
    final fingerprint = '$conversationId|$trimmed';
    if (_sendKey == null || _sendFingerprint != fingerprint) {
      _sendKey = const Uuid().v4();
      _sendFingerprint = fingerprint;
    }
    final key = _sendKey;
    if (key == null) return;
    state = AsyncData(current.copyWith(isSending: true));
    try {
      final message = await ref
          .read(forumApiProvider)
          .sendConversationMessage(
            conversationId: conversationId,
            body: trimmed,
            idempotencyKey: key,
          );
      _sendKey = null;
      _sendFingerprint = null;
      final latest = state.asData?.value ?? current;
      state = AsyncData(
        latest.copyWith(
          messages: [...latest.messages, message],
          isSending: false,
        ),
      );
      final row = latest.conversation;
      if (row != null && ref.read(conversationsFeedProvider(viewer).exists)) {
        ref
            .read(conversationsFeedProvider(viewer).notifier)
            .applyActivity(
              row.copyWith(
                unreadCount: 0,
                lastMessageAt: message.createdAt,
                lastMessage: ForumLastMessage(
                  body: message.body,
                  isMine: true,
                  sender: message.sender,
                  createdAt: message.createdAt,
                ),
              ),
            );
      }
    } catch (_) {
      final latest = state.asData?.value ?? current;
      state = AsyncData(latest.copyWith(isSending: false));
      rethrow;
    }
    ref.invalidate(unreadConversationCountProvider(viewer));
  }

  /// Add [username] (creator only). The server's returned row replaces the
  /// local one — it is the authority on the roster and the count.
  Future<void> addMember(String username) async {
    final row = await ref
        .read(forumApiProvider)
        .addParticipant(conversationId: conversationId, username: username);
    _replaceConversation(row);
  }

  /// Remove [username] (creator only; 204 returns nothing, so the roster
  /// is trimmed locally).
  Future<void> removeMember(String username) async {
    await ref
        .read(forumApiProvider)
        .removeParticipant(conversationId: conversationId, username: username);
    final row = state.asData?.value.conversation;
    if (row == null) return;
    _replaceConversation(
      row.copyWith(
        participants: [
          for (final member in row.participants)
            if (member.username != username) member,
        ],
      ),
    );
  }

  /// Leave the group as [myUsername]: the inbox row is dropped — a removed
  /// member no longer sees the conversation. The caller pops the screen.
  Future<void> leave(String myUsername) async {
    await ref
        .read(forumApiProvider)
        .removeParticipant(
          conversationId: conversationId,
          username: myUsername,
        );
    if (ref.read(conversationsFeedProvider(viewer).exists)) {
      ref
          .read(conversationsFeedProvider(viewer).notifier)
          .remove(conversationId);
    }
  }

  void _replaceConversation(ForumConversation row) {
    final current = state.asData?.value;
    if (current != null) {
      state = AsyncData(current.copyWith(conversation: row));
    }
    if (ref.read(conversationsFeedProvider(viewer).exists)) {
      ref.read(conversationsFeedProvider(viewer).notifier).replaceRow(row);
    }
  }
}

/// The viewer's all-time stats + earned badges for the forum home (todo 341
/// wave 4). Auth-only — mount it only for a signed-in member.
@riverpod
Future<ForumMyStats> meStats(Ref ref) {
  return ref.watch(forumApiProvider).fetchMyStats();
}

/// Highest-trust members with their online flag, for the forum home's
/// experts strip (todo 341 wave 4).
@riverpod
Future<List<ForumExpert>> experts(Ref ref) {
  return ref.watch(forumApiProvider).fetchExperts();
}

/// Debounce window for the @mention lookup — the web's SEARCH_DEBOUNCE_MS
/// (forumMentionNode.ts), sized for the endpoint's 30/min per-user tier.
const forumMentionDebounce = Duration(milliseconds: 300);

/// Cap on rendered suggestions, matching the web's MAX_SUGGESTIONS.
const forumMentionMaxSuggestions = 8;

/// State for [MentionSearch]: the prefix these [results] answer (or are
/// being fetched for), empty when no `@word` is under the caret.
class MentionSearchState {
  const MentionSearchState({
    this.query = '',
    this.results = const [],
    this.isLoading = false,
  });

  final String query;
  final List<ForumMentionUser> results;
  final bool isLoading;

  bool get isActive => query.isNotEmpty;
}

/// The composer's @mention autocomplete (todo 341 wave 4): a debounced,
/// cancel-on-supersede username lookup. Every [lookup] cancels the pending
/// timer AND bumps a generation so a response already in flight for an
/// older prefix discards itself instead of overwriting a newer one — the
/// web's `searchToken` discipline. A failed lookup shows nothing; it never
/// blocks typing. autoDispose: the timer dies with the composer.
@riverpod
class MentionSearch extends _$MentionSearch {
  Timer? _debounce;
  int _generation = 0;

  @override
  MentionSearchState build() {
    ref.onDispose(() => _debounce?.cancel());
    return const MentionSearchState();
  }

  /// Fetch suggestions for [prefix] once typing pauses for
  /// [forumMentionDebounce]. An empty prefix clears the suggestions.
  void lookup(String prefix) {
    _debounce?.cancel();
    final generation = ++_generation;
    if (prefix.isEmpty) {
      state = const MentionSearchState();
      return;
    }
    // Keep the previous list visible while the narrower lookup is pending
    // (typing "al" → "ali" shouldn't blank the strip for 300 ms).
    state = MentionSearchState(
      query: prefix,
      results: state.results,
      isLoading: true,
    );
    _debounce = Timer(forumMentionDebounce, () async {
      List<ForumMentionUser> results;
      try {
        results = await ref.read(forumApiProvider).searchMentionUsers(prefix);
      } catch (_) {
        results = const [];
      }
      if (!ref.mounted || generation != _generation) return; // superseded
      state = MentionSearchState(
        query: prefix,
        results: results.take(forumMentionMaxSuggestions).toList(),
      );
    });
  }

  /// Drop everything, including a lookup still in flight (its response is
  /// discarded when it lands).
  void clear() {
    _debounce?.cancel();
    _generation++;
    state = const MentionSearchState();
  }
}

enum ForumSearchStatus { idle, loading, loadingMore, data, error }

/// State for [ForumSearch]. Not [AsyncValue]-wrapped on purpose: search has
/// its own idle/loading/loadingMore/data/error states (an idle "no query
/// yet" screen, and a loadingMore that keeps existing results visible),
/// which don't map cleanly onto AsyncValue's own loading/data/error triad.
class ForumSearchResult {
  const ForumSearchResult({
    required this.status,
    this.query = '',
    this.board,
    this.page = 1,
    this.topics = const [],
    this.posts = const [],
    this.topicsHasMore = false,
    this.postsHasMore = false,
    this.semantic,
    this.semanticStatus,
    this.errorMessage,
  });

  final ForumSearchStatus status;
  final String query;
  final String? board;
  final int page;
  final List<ForumSearchTopicHit> topics;
  final List<ForumSearchPostHit> posts;
  final bool topicsHasMore;
  final bool postsHasMore;
  final List<ForumSearchTopicHit>? semantic;
  final ForumSemanticStatus? semanticStatus;
  final String? errorMessage;

  bool get hasMore => topicsHasMore || postsHasMore;
}

/// Full-text forum search. Offset-paginated (see [ForumSearchPage]) — a
/// "load more" fetches the next `page` and appends to both sections, since
/// the two `*_has_more` flags share one page cursor.
@riverpod
class ForumSearch extends _$ForumSearch {
  // Bumped at the start of every search()/loadMore() call (code review): a
  // request only commits its result if it's still the most recent one when
  // its await resolves. Without this, a double-tap Search (or a loadMore
  // racing a fresh search) lets whichever request happens to resolve LAST
  // win, regardless of which was issued last — a stale query's results
  // could silently overwrite a newer query's state.
  int _generation = 0;

  @override
  ForumSearchResult build() =>
      const ForumSearchResult(status: ForumSearchStatus.idle);

  Future<void> search({required String query, String? board}) async {
    final trimmed = query.trim();
    final generation = ++_generation;
    if (trimmed.isEmpty) {
      state = const ForumSearchResult(status: ForumSearchStatus.idle);
      return;
    }
    state = ForumSearchResult(
      status: ForumSearchStatus.loading,
      query: trimmed,
      board: board,
    );
    try {
      final result = await ref
          .read(forumApiProvider)
          .search(q: trimmed, board: board, page: 1, semantic: true);
      if (generation != _generation) return; // superseded — discard
      state = ForumSearchResult(
        status: ForumSearchStatus.data,
        query: trimmed,
        board: board,
        page: result.page,
        topics: result.topics,
        posts: result.posts,
        topicsHasMore: result.topicsHasMore,
        postsHasMore: result.postsHasMore,
        semantic: result.semantic,
        semanticStatus: result.semanticStatus,
      );
    } catch (e) {
      if (generation != _generation) return; // superseded — discard
      state = ForumSearchResult(
        status: ForumSearchStatus.error,
        query: trimmed,
        board: board,
        errorMessage: e.toString(),
      );
    }
  }

  Future<void> loadMore() async {
    final current = state;
    if (current.status != ForumSearchStatus.data || !current.hasMore) return;
    final generation = ++_generation;
    state = ForumSearchResult(
      status: ForumSearchStatus.loadingMore,
      query: current.query,
      board: current.board,
      page: current.page,
      topics: current.topics,
      posts: current.posts,
      topicsHasMore: current.topicsHasMore,
      postsHasMore: current.postsHasMore,
      semantic: current.semantic,
      semanticStatus: current.semanticStatus,
    );
    try {
      final result = await ref
          .read(forumApiProvider)
          .search(
            q: current.query,
            board: current.board,
            page: current.page + 1,
          );
      if (generation != _generation) return; // superseded — discard
      final latest = state;
      state = ForumSearchResult(
        status: ForumSearchStatus.data,
        query: latest.query,
        board: latest.board,
        page: result.page,
        topics: [...latest.topics, ...result.topics],
        posts: [...latest.posts, ...result.posts],
        topicsHasMore: result.topicsHasMore,
        postsHasMore: result.postsHasMore,
        semantic: latest.semantic,
        semanticStatus: latest.semanticStatus,
      );
    } catch (_) {
      if (generation != _generation) return; // superseded — discard
      final latest = state;
      state = ForumSearchResult(
        status: ForumSearchStatus.data,
        query: latest.query,
        board: latest.board,
        page: latest.page,
        topics: latest.topics,
        posts: latest.posts,
        topicsHasMore: latest.topicsHasMore,
        postsHasMore: latest.postsHasMore,
        semantic: latest.semantic,
        semanticStatus: latest.semanticStatus,
      );
      rethrow;
    }
  }
}
