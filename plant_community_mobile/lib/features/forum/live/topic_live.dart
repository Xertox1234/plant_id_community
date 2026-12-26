import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../services/api_service.dart';
import '../../../services/auth_service.dart';
import '../models/models.dart';
import '../providers/forum_providers.dart';
import '../services/forum_api.dart';
import '../services/forum_unlock_store.dart';
import 'forum_live_channel.dart';
import 'forum_live_client.dart';
import 'forum_live_event.dart';
import 'live_updates_settings.dart';

part 'topic_live.g.dart';

/// What the thread screen renders for live replies.
@immutable
class TopicLiveState {
  const TopicLiveState({
    this.status = LiveStatus.off,
    this.pendingCount = 0,
    this.flashIds = const {},
    this.slideIds = const {},
    this.introSeq = 0,
  });

  final LiveStatus status;

  /// New replies waiting behind the "N new replies" pill.
  final int pendingCount;

  /// Posts to highlight: inserted live, or revealed by the pill.
  final Set<int> flashIds;

  /// The posts in [flashIds] that were inserted live, which also slide
  /// open. A post the pill revealed doesn't: a card growing from zero height
  /// would move after the scroll to it.
  final Set<int> slideIds;

  /// Goes up by one when the first-time "Replies now appear live." toast is
  /// due.
  final int introSeq;

  bool get gone => status == LiveStatus.gone;

  TopicLiveState copyWith({
    LiveStatus? status,
    int? pendingCount,
    Set<int>? flashIds,
    Set<int>? slideIds,
    int? introSeq,
  }) => TopicLiveState(
    status: status ?? this.status,
    pendingCount: pendingCount ?? this.pendingCount,
    flashIds: flashIds ?? this.flashIds,
    slideIds: slideIds ?? this.slideIds,
    introSeq: introSeq ?? this.introSeq,
  );
}

/// The debounce on topic refetches (`topic.updated`, a removed answer).
const _topicRefetchDelay = Duration(milliseconds: 500);

/// Live replies for one open topic. Owns the socket client and makes every
/// decision about an event: insert, pill, splice, remove, refetch the
/// topic, or "gone". The screen reports only whether the reader is at the
/// bottom, and its lifecycle (hidden or shown).
///
/// A socket opens only for a signed-in reader with "Live updates" on while
/// the app is shown. Every client callback is checked against the current
/// client, so a closed, replaced or stopped connection changes nothing.
///
/// Never for a topic in a forum the reader holds an unlock token for: the
/// server keeps live replies off for password forums and closes such a
/// socket with 4404, which reads as "removed" (spec §7.4). It is live-off
/// instead. Staff read a password forum without a token, and their socket
/// works, so only a held token decides, not the forum having a password.
@riverpod
class TopicLive extends _$TopicLive {
  ForumLiveClient? _client;

  /// Not connected for now: the app is hidden ([suspend]), or another screen
  /// covers the thread ([setCovered]) and no reply of the reader's is being
  /// written.
  bool _suspended = false;
  bool _appHidden = false;
  bool _covered = false;
  bool _atBottom = true;

  /// Own replies in flight; `post.created` events are held meanwhile.
  int _ownReplies = 0;
  final List<int> _held = [];
  final Set<int> _creating = {};
  final Set<int> _updating = {};

  /// The live replies counted in [TopicLiveState.pendingCount] by id, so one
  /// removed while it waits leaves the count (audit F41). A catch-up counts
  /// replies it has no ids for.
  final Set<int> _pendingIds = {};

  /// A catch-up skipped because a reply of the reader's was being written:
  /// [endOwnReply] runs it again (audit F43).
  bool _catchUpSkipped = false;

  /// A socket opened before: a later open may have missed deletes and
  /// edits, so its catch-up walks the thread (audit F39). The first one
  /// follows the thread's own first load.
  bool _openedBefore = false;
  bool _introAsked = false;
  Timer? _topicTimer;

  /// Who reads the topic (see [forumViewerProvider]): the topic and its
  /// posts are keyed on it.
  String? _viewer;

  @override
  TopicLiveState build(int topicId) {
    // Null when signed out. A change (sign-out, another member) rebuilds.
    final viewer = ref.watch(forumViewerProvider);
    _viewer = viewer;
    final enabled = ref.watch(liveUpdatesSettingProvider);
    ref.onDispose(_shutdown);
    if (viewer == null || !enabled || _suspended) {
      return const TopicLiveState();
    }
    final client = _newClient();
    _client = client;
    // Started after build returns (the client reports its first status
    // synchronously, and build may not write state), and only once the
    // stored setting is known: a change rebuilds and replaces this client.
    final loaded = ref.read(liveUpdatesSettingProvider.notifier).loaded;
    unawaited(
      loaded.then((_) {
        if (identical(client, _client)) unawaited(_startIfAllowed(client));
      }),
    );
    return const TopicLiveState(status: LiveStatus.connecting);
  }

  /// Starts [client] unless the reader holds an unlock token for the
  /// topic's forum, which it may first have to wait for: the stored tokens
  /// (a cold start) and the topic (its forum id). Held off, it is live-off.
  Future<void> _startIfAllowed(ForumLiveClient client) async {
    var allowed = _allowedNow();
    if (allowed == null) {
      try {
        final held = await ref.read(forumUnlocksProvider.future);
        if (!ref.mounted || !identical(client, _client)) return;
        if (held.isEmpty) {
          allowed = true;
        } else {
          final topic = await ref.read(
            topicDetailProvider(topicId, _viewer).future,
          );
          if (!ref.mounted || !identical(client, _client)) return;
          allowed = !ref
              .read(forumUnlocksProvider)
              .requireValue
              .containsKey(topic.board.id);
        }
      } catch (_) {
        // No topic, so no forum id: nothing to show live either.
        allowed = false;
      }
    }
    if (!ref.mounted || !identical(client, _client)) return;
    if (allowed) {
      client.start();
    } else {
      _closeClient();
      state = state.copyWith(status: LiveStatus.off);
    }
  }

  /// Whether the socket may open, when that is already known; null while
  /// the stored unlocks or the topic are still loading.
  bool? _allowedNow() {
    final held = ref.read(forumUnlocksProvider).value;
    if (held == null) return null;
    if (held.isEmpty) return true;
    final forumId = ref
        .read(topicDetailProvider(topicId, _viewer))
        .value
        ?.board
        .id;
    if (forumId == null) return null;
    return !held.containsKey(forumId);
  }

  /// The scroll position, from the screen: a live reply slides in only when
  /// the reader is at the bottom.
  void setReaderAtBottom(bool atBottom) => _atBottom = atBottom;

  /// The app was hidden: close the socket, and fetch nothing until [resume].
  void suspend() {
    _appHidden = true;
    _sync();
  }

  /// The app is shown again: one new connection, which catches up on open.
  /// This makes one new attempt even after 4503 or 4429.
  void resume() {
    _appHidden = false;
    _sync();
  }

  /// Another screen covers the thread, or the reader switched tabs: the
  /// socket is open only while the topic is on screen. The reply composer
  /// covering it is the exception (D11, D20): with a reply in progress the
  /// socket stays.
  void setCovered(bool covered) {
    _covered = covered;
    _sync();
  }

  void _sync() {
    final run = !_appHidden && !(_covered && _ownReplies == 0);
    if (!run && !_suspended) _pause();
    if (run && _suspended) _restart();
  }

  void _pause() {
    _suspended = true;
    _topicTimer?.cancel();
    _closeClient();
    if (!state.gone) state = state.copyWith(status: LiveStatus.off);
  }

  void _restart() {
    _suspended = false;
    if (state.gone) return;
    final signedIn = ref.read(authServiceProvider).isAuthenticated;
    if (!signedIn || !ref.read(liveUpdatesSettingProvider)) return;
    final client = _newClient();
    _client = client;
    // Synchronous when the answer is known, as before.
    unawaited(_startIfAllowed(client));
  }

  /// The reader's own reply is being written: hold `post.created` events
  /// until [endOwnReply], so it never shows twice or counts in the pill.
  void beginOwnReply() => _ownReplies++;

  /// After the reply's refresh walk settles, whether it worked or not. A held
  /// event whose post is now loaded is dropped; any other is applied.
  void endOwnReply() {
    if (_ownReplies == 0) return;
    _ownReplies--;
    // The thread may have closed while the composer was open.
    if (_ownReplies > 0 || !ref.mounted) return;
    _sync();
    final held = [..._held];
    _held.clear();
    final client = _client;
    if (_catchUpSkipped && client != null) {
      _catchUpSkipped = false;
      // The server's count already includes the held replies: release them
      // only when the catch-up counted nothing, or they count twice.
      unawaited(
        _catchUp(client).then((counted) {
          if (!ref.mounted) return;
          for (final id in held) {
            if (_inList(id)) continue;
            if (counted) {
              _pendingIds.add(id);
            } else {
              unawaited(_created(id));
            }
          }
        }),
      );
      return;
    }
    for (final id in held) {
      if (!_inList(id)) unawaited(_created(id));
    }
  }

  /// The pill was tapped: walk every page, highlight the new replies, and
  /// return the first one's id in list order (null when there is none) for
  /// the screen to scroll to.
  ///
  /// Highlights by id: the replies that waited in the pill, wherever the
  /// walk put them (a restored reply sits mid-thread, audit F44), and any
  /// that arrived during the walk and were loaded by it. Only a count-only
  /// remainder (a catch-up counted replies it has no ids for) falls back to
  /// the newest other new replies, never the reader's own.
  Future<int?> takePending() async {
    final taken = state.pendingCount;
    final waiting = {..._pendingIds};
    // Only replies the walk brings in are new: never highlight one that was
    // already on screen (audit F41).
    final before = {...?_posts?.items.map((p) => p.id)};
    try {
      await ref
          .read(topicPostsProvider(topicId, _viewer).notifier)
          .refreshAfterReply();
    } catch (_) {
      return null;
    }
    if (!ref.mounted) return null;
    final posts = _posts;
    final replies = (posts?.items ?? const <ForumPost>[])
        .where((p) => !p.isOpeningPost && !before.contains(p.id))
        .toList();
    final highlight = {
      for (final p in replies)
        if (waiting.contains(p.id) || _pendingIds.contains(p.id)) p.id,
    };
    var unknown = taken - waiting.length;
    for (final p in replies.reversed) {
      if (unknown <= 0) break;
      // The server sets can_report false for a signed-in viewer's own post
      // only: the walk may load the reader's reply (D11).
      if (highlight.contains(p.id) || !p.canReport) continue;
      highlight.add(p.id);
      unknown--;
    }
    final int pendingCount;
    if (posts != null && !posts.hasMore) {
      // The walk read every page: a waiting id it did not return is gone or
      // not visible (audit F40), and nothing else is missing. Only ids that
      // arrived during the walk and are still not loaded wait on.
      _pendingIds
        ..removeAll(waiting)
        ..removeWhere(_inList);
      pendingCount = _pendingIds.length;
    } else {
      _pendingIds.removeWhere(_inList);
      pendingCount = math.max(
        _pendingIds.length,
        math.max(0, state.pendingCount - taken),
      );
    }
    final fresh = [
      for (final p in replies)
        if (highlight.contains(p.id)) p.id,
    ];
    state = state.copyWith(
      pendingCount: pendingCount,
      flashIds: {...state.flashIds, ...fresh},
    );
    return fresh.firstOrNull;
  }

  /// The highlight on [postId] has finished.
  void clearFlash(int postId) {
    if (!state.flashIds.contains(postId)) return;
    state = state.copyWith(
      flashIds: {...state.flashIds}..remove(postId),
      slideIds: {...state.slideIds}..remove(postId),
    );
  }

  ForumLiveClient _newClient() {
    final api = ref.read(apiServiceProvider);
    late final ForumLiveClient client;
    client = ForumLiveClient(
      connect: ref.read(forumLiveConnectorProvider),
      uri: topicLiveUri(api.baseUrl, topicId),
      token: () => api.authToken,
      refreshAuth: _refreshAuth,
      onEvent: (event) {
        if (identical(client, _client)) _onEvent(event);
      },
      onOpen: () {
        if (!identical(client, _client)) return;
        unawaited(_catchUp(client, byId: _openedBefore));
        _openedBefore = true;
      },
      onStatus: (status) {
        if (!identical(client, _client)) return;
        if (status == LiveStatus.gone) {
          _goGone();
        } else {
          state = state.copyWith(status: status);
        }
      },
    );
    return client;
  }

  void _closeClient() {
    final client = _client;
    // Cleared first, so the client's own `off` report is dropped.
    _client = null;
    if (client != null) unawaited(client.close());
  }

  void _shutdown() {
    _topicTimer?.cancel();
    _closeClient();
  }

  /// D2: on mobile the REST bearer is the socket bearer, so a peek read
  /// with an expired token 401s and ApiService refreshes it (or signs the
  /// user out, which closes the socket through the auth watch).
  Future<void> _refreshAuth() async {
    try {
      await ref.read(forumApiProvider).fetchTopicDetail(topicId, peek: true);
    } catch (_) {}
  }

  PagedList<ForumPost>? get _posts =>
      ref.read(topicPostsProvider(topicId, _viewer)).asData?.value;

  bool _inList(int postId) => _posts?.items.any((p) => p.id == postId) ?? false;

  /// D9: on every open, the server's reply count is the truth. A result
  /// that arrives after this connection stopped (4503, 4429) or was
  /// replaced is dropped, so it can't show a pill while nothing is live.
  /// True when it put replies in the pill. With [byId] it also walks the
  /// thread and applies missed deletes, edits and replies by id.
  Future<bool> _catchUp(ForumLiveClient client, {bool byId = true}) async {
    final ForumTopicDetail fresh;
    final read = TopicRead(ref.read);
    try {
      fresh = await ref
          .read(forumApiProvider)
          .fetchTopicDetail(topicId, peek: true);
    } catch (_) {
      return false;
    }
    if (!ref.mounted ||
        !identical(client, _client) ||
        state.status != LiveStatus.live) {
      return false;
    }
    ref
        .read(topicDetailProvider(topicId, _viewer).notifier)
        .applyPeek(fresh, read);
    final posts = _posts;
    if (posts == null || posts.hasMore) return false;
    if (_ownReplies > 0) {
      _catchUpSkipped = true;
      return false;
    }
    _catchUpSkipped = false;
    // By id, not only by count (audit F39): a missed delete plus a missed
    // reply leaves the count unchanged. Bounded as the count is: only with
    // every page loaded, and by the walk's page cap.
    final before = {for (final p in posts.items) p.id: p};
    final waiting = {..._pendingIds};
    List<ForumPost>? server;
    try {
      if (byId) {
        server = await ref
            .read(topicPostsProvider(topicId, _viewer).notifier)
            .fetchAllPosts();
      }
    } catch (_) {
      server = null;
    }
    if (!ref.mounted ||
        !identical(client, _client) ||
        state.status != LiveStatus.live) {
      return false;
    }
    if (_ownReplies > 0) {
      _catchUpSkipped = true;
      return false;
    }
    if (server != null) _reconcile(before, waiting, server);
    final now = _posts;
    if (now == null || now.hasMore) return false;
    final loaded = now.items.where((p) => !p.isOpeningPost).length;
    final count = math.max(
      _pendingIds.length,
      math.max(0, fresh.replyCount - loaded),
    );
    if (count == 0) _pendingIds.clear();
    state = state.copyWith(pendingCount: count);
    return count > 0;
  }

  /// Applies what a catch-up walk ([server]) shows against the list as it
  /// was when the walk began ([before]): posts gone from the server are
  /// removed, edited ones spliced, and replies not loaded wait in the pill
  /// by id. A post that changed locally during the walk (a live event) is
  /// left as it is.
  void _reconcile(
    Map<int, ForumPost> before,
    Set<int> waiting,
    List<ForumPost> server,
  ) {
    final byId = {for (final p in server) p.id: p};
    final notifier = ref.read(topicPostsProvider(topicId, _viewer).notifier);
    for (final MapEntry(key: id, value: old) in before.entries) {
      final current = _posts?.items.where((p) => p.id == id).firstOrNull;
      if (!identical(current, old)) continue;
      final latest = byId[id];
      if (latest == null) {
        _removed(id);
      } else if (latest.editedAt != old.editedAt ||
          latest.updatedAt != old.updatedAt) {
        notifier.applyEditedPost(latest);
      }
    }
    _pendingIds.removeWhere(
      (id) => waiting.contains(id) && !byId.containsKey(id),
    );
    for (final p in server) {
      if (!p.isOpeningPost && !before.containsKey(p.id) && !_inList(p.id)) {
        _pendingIds.add(p.id);
      }
    }
  }

  void _onEvent(LiveEvent event) {
    if (event.topicId != topicId) return;
    switch (event.type) {
      case LiveEventType.postCreated:
        final id = event.postId!;
        if (_ownReplies > 0) {
          _held.add(id);
        } else {
          unawaited(_created(id));
        }
      case LiveEventType.postUpdated:
        unawaited(_updated(event.postId!));
      case LiveEventType.postRemoved:
        _removed(event.postId!);
      case LiveEventType.topicUpdated:
        _scheduleTopicRefetch();
      case LiveEventType.topicRemoved:
        _goGone();
    }
  }

  Future<void> _created(int postId) async {
    if (_inList(postId) || !_creating.add(postId)) return;
    final client = _client;
    ForumPost? post;
    // Not a 404 (that answers null): the reply exists but could not be read
    // just now. It is counted in the pill, whose walk fetches it, rather
    // than dropped (audit F40).
    var failed = false;
    try {
      post = await ref.read(forumApiProvider).fetchPost(postId);
    } catch (_) {
      failed = true;
    } finally {
      _creating.remove(postId);
    }
    if (!ref.mounted ||
        !identical(client, _client) ||
        (post == null && !failed) ||
        _inList(postId)) {
      return;
    }
    if (_ownReplies > 0) {
      _held.add(postId);
      return;
    }
    final posts = _posts;
    if (posts == null) return;
    // Inserted only when it belongs at the end: a restored reply is an old
    // post (audit F44), which the pill's walk loads in server order.
    if (post != null &&
        _atBottom &&
        !posts.hasMore &&
        state.pendingCount == 0 &&
        _sortsLast(post, posts.items)) {
      ref
          .read(topicPostsProvider(topicId, _viewer).notifier)
          .applyLivePost(post);
      state = state.copyWith(
        flashIds: {...state.flashIds, postId},
        slideIds: {...state.slideIds, postId},
      );
    } else if (_pendingIds.add(postId)) {
      state = state.copyWith(pendingCount: state.pendingCount + 1);
    }
    unawaited(_maybeIntro());
  }

  /// Whether [post] sorts after every loaded post in the server's order,
  /// oldest-first by (created_at, id). With either date missing, by id.
  bool _sortsLast(ForumPost post, List<ForumPost> items) {
    final last = items.lastOrNull;
    if (last == null) return true;
    final (a, b) = (post.createdAt, last.createdAt);
    if (a != null && b != null && a != b) return a.isAfter(b);
    return post.id > last.id;
  }

  Future<void> _updated(int postId) async {
    if (!_inList(postId) || !_updating.add(postId)) return;
    ForumPost? post;
    try {
      post = await ref.read(forumApiProvider).fetchPost(postId);
    } catch (_) {
      post = null;
    } finally {
      _updating.remove(postId);
    }
    if (!ref.mounted || post == null) return;
    ref
        .read(topicPostsProvider(topicId, _viewer).notifier)
        .applyEditedPost(post);
  }

  void _removed(int postId) {
    ref.read(topicPostsProvider(topicId, _viewer).notifier).removeLocal(postId);
    clearFlash(postId);
    _held.remove(postId);
    if (_pendingIds.remove(postId)) {
      state = state.copyWith(pendingCount: math.max(0, state.pendingCount - 1));
    }
    final solved = ref
        .read(topicDetailProvider(topicId, _viewer))
        .asData
        ?.value
        .solvedPostId;
    if (solved == postId) _scheduleTopicRefetch();
  }

  void _scheduleTopicRefetch() {
    _topicTimer?.cancel();
    _topicTimer = Timer(_topicRefetchDelay, () => unawaited(_refetchTopic()));
  }

  Future<void> _refetchTopic() async {
    final ForumTopicDetail fresh;
    final read = TopicRead(ref.read);
    try {
      fresh = await ref
          .read(forumApiProvider)
          .fetchTopicDetail(topicId, peek: true);
    } catch (_) {
      return;
    }
    if (!ref.mounted || state.gone) return;
    ref
        .read(topicDetailProvider(topicId, _viewer).notifier)
        .applyPeek(fresh, read);
  }

  void _goGone() {
    _topicTimer?.cancel();
    _closeClient();
    state = state.copyWith(status: LiveStatus.gone);
  }

  /// D18: the intro is due on the first event-driven insert or pill of the
  /// session, never on a catch-up pill, and once per device.
  Future<void> _maybeIntro() async {
    if (_introAsked) return;
    _introAsked = true;
    final due = await ref.read(liveToastFlagsProvider).takeIntro();
    if (due && ref.mounted) {
      state = state.copyWith(introSeq: state.introSeq + 1);
    }
  }
}
