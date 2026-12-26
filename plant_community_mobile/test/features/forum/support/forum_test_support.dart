import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:plant_community_mobile/features/events/models/thread_event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/forum/live/forum_live_channel.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/providers/collapsed_categories.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart'
    show forumViewerProvider;
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_image_picker.dart';
import 'package:plant_community_mobile/features/forum/services/forum_unlock_store.dart';
import 'package:plant_community_mobile/models/user_profile.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';

import '../../events/support/fake_events_api.dart';

/// A test [UserProfileService] that resolves to a fixed account profile
/// (the signed-in user's own `username`) without hitting `/auth/user/`.
/// Use via `userProfileServiceProvider.overrideWith(() =>
/// FakeUserProfileService(username: 'me'))` wherever a screen needs to know
/// who the current user is (the profile "Message" action, todo 339).
class FakeUserProfileService extends UserProfileService {
  FakeUserProfileService({
    required this.username,
    this.gate,
    this.refreshGate,
    this.failRefresh = false,
  });

  /// The signed-in user's username, or null for "no profile" — the state
  /// [clear] leaves on sign-out, and what a screen sees as an unknown
  /// viewer. Use null to pin a screen's unknown-viewer fallback without the
  /// real `/auth/user/` request (and Riverpod's retry timers) a failed
  /// fetch brings.
  final String? username;

  /// When set, [build] awaits it before resolving — holds the account
  /// profile in its loading state so a test can prove nothing that depends
  /// on "who am I" renders early.
  final Future<void>? gate;

  /// When set, [fetchProfile] awaits it — so [refresh] (which sets an
  /// explicit `AsyncLoading` before re-fetching, unlike an invalidate) holds
  /// the profile in that reloading state until the test completes it.
  final Future<void>? refreshGate;

  /// When true, [fetchProfile] throws (after [refreshGate]) — so [refresh]
  /// lands an `AsyncError` that still carries the previous profile, the
  /// failed-refresh state a screen must not treat as "viewer unknown".
  final bool failRefresh;

  /// Replaces the resolved profile, as a successful `updateProfile` does —
  /// for a test that changes a field other than the username.
  void emit(UserProfile profile) => state = AsyncData(profile);

  @override
  Future<UserProfile?> build() async {
    final pending = gate;
    if (pending != null) await pending;
    return _profile();
  }

  /// Never the network: [refresh] calls this, and the real one sends
  /// `GET /auth/user/`.
  @override
  Future<UserProfile> fetchProfile() async {
    final pending = refreshGate;
    if (pending != null) await pending;
    if (failRefresh) {
      throw UserProfileException('FakeUserProfileService refresh failed');
    }
    final profile = _profile();
    if (profile == null) {
      throw UserProfileException('FakeUserProfileService has no username');
    }
    return profile;
  }

  UserProfile? _profile() {
    final name = username;
    if (name == null) return null;
    return UserProfile(
      id: 1,
      username: name,
      email: '$name@example.com',
      dateJoined: DateTime(2026, 1, 1),
    );
  }
}

/// A Firebase [User] with only a uid, for an [AuthState] that names its
/// member (the forum unlocks key on it).
class FakeFirebaseUser implements User {
  FakeFirebaseUser(this.uid);

  @override
  final String uid;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Signed in as [uid].
AuthState signedInAs(String uid) =>
    AuthState(jwtToken: 'jwt-$uid', firebaseUser: FakeFirebaseUser(uid));

/// Signed in as [uid] without Firebase, for a screen that reads the member's
/// own forum feeds: they are keyed on the viewer (audit F89), which reads
/// the auth state.
Override signedInViewer([String uid = 'me']) =>
    authServiceProvider.overrideWith(
      () => FakeAuthService(loggedIn: false, initial: signedInAs(uid)),
    );

/// In-memory [ForumUnlockStore]. [loadGate] holds [load] in flight.
class FakeForumUnlockStore implements ForumUnlockStore {
  FakeForumUnlockStore([this.stored]);

  ForumUnlocks? stored;
  Completer<void>? loadGate;

  /// Thrown by [load], when set.
  Object? loadError;

  /// When set, [clear] waits for it before it clears: holds a sign-out
  /// between "forget the unlocks" and the auth state flip.
  Completer<void>? clearGate;
  int loadCalls = 0;
  int saveCalls = 0;
  int clearCalls = 0;

  @override
  Future<ForumUnlocks?> load() async {
    loadCalls++;
    await loadGate?.future;
    if (loadError case final error?) throw error;
    return stored;
  }

  @override
  Future<void> save(ForumUnlocks unlocks) async {
    saveCalls++;
    stored = ForumUnlocks(uid: unlocks.uid, tokens: Map.of(unlocks.tokens));
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    await clearGate?.future;
    stored = null;
  }
}

/// In-memory [CollapsedCategoriesStore], keyed like the real one: one guest
/// copy and one member copy tagged with its uid. [loadGate] holds [load]
/// in flight.
class FakeCollapsedCategoriesStore implements CollapsedCategoriesStore {
  Set<int>? guest;
  ({String uid, Set<int> ids})? member;
  Completer<void>? loadGate;
  int saveCalls = 0;

  @override
  Future<Set<int>?> load(String? viewer) async {
    await loadGate?.future;
    if (viewer == null) return guest == null ? null : Set.of(guest!);
    final m = member;
    return m != null && m.uid == viewer ? Set.of(m.ids) : null;
  }

  @override
  Future<void> save(String? viewer, Set<int> ids) async {
    saveCalls++;
    if (viewer == null) {
      guest = Set.of(ids);
    } else {
      member = (uid: viewer, ids: Set.of(ids));
    }
  }
}

/// One category holding [boards]: the shape most tests need for the feed.
ForumCategory categoryOf(
  List<ForumBoard> boards, {
  int id = 1,
  String title = 'General',
}) => ForumCategory(
  id: id,
  title: title,
  slug: title.toLowerCase(),
  description: '',
  icon: '',
  colour: '',
  hasUnread: false,
  forums: boards,
  links: const [],
);

/// Configurable fake [ForumApi] for forum tests. Read fixtures are set as
/// fields; writes record the `Idempotency-Key` they received and can be made
/// to fail a fixed number of times to exercise retry/idempotency.
class FakeForumApi implements ForumApi {
  ForumTopicDetail? topicDetail;
  CursorPage<ForumTopicListItem> topics = const CursorPage(items: []);
  CursorPage<ForumPost> posts = const CursorPage(items: []);

  /// A multi-page thread fixture for [fetchPosts]: page N+1 is returned when
  /// the caller's `cursorUrl` equals page N's `next`, and `cursorUrl: null`
  /// (the initial fetch, and every `refreshAfterReply` restart) always
  /// returns [postPages].first. Falls back to [posts] when empty, so every
  /// existing single-page fixture keeps working unchanged.
  List<CursorPage<ForumPost>> postPages = const [];
  final List<String?> fetchPostsCalls = [];

  /// If set, the [fetchPostsCalls]-th call to [fetchPosts] (1-indexed) throws
  /// instead of returning a page — for testing a mid-page-walk failure.
  int? throwOnFetchPostsCallNumber;

  /// Pages returned by successive [sync] calls (the last is repeated).
  List<ForumSyncPage> syncPages = const [];
  int _syncCursor = 0;
  final List<Map<String, Object?>> syncCalls = [];

  final List<String> createTopicKeys = [];
  final List<String> createReplyKeys = [];
  final List<List<Map<String, dynamic>>> createTopicBodies = [];
  final List<Map<String, dynamic>?> createTopicPolls = [];
  final List<List<Map<String, dynamic>>> createReplyBodies = [];
  final List<String> reactionKeys = [];

  ForumModerationStatus topicStatus = ForumModerationStatus.published;
  ForumModerationStatus replyStatus = ForumModerationStatus.published;

  /// When set, [createTopic] / [createReply] await it before answering:
  /// holds a composer submit in flight (audit F31, F116).
  Completer<void>? createTopicGate;
  Completer<void>? createReplyGate;

  /// Fail the first N create-reply attempts with a 500 before succeeding.
  int failCreateReplyTimes = 0;

  /// When set, every [createReply] throws this — for a specific status and
  /// sentence (e.g. the server's 400 for an unavailable quoted post, todo
  /// 342).
  ApiException? failCreateReplyWith;

  ReactionToggleResult reactionResult = const ReactionToggleResult(
    reactionCounts: {'like': 1},
    reacted: true,
  );

  /// When true, [toggleReaction] throws instead of returning a result.
  bool failReactionToggle = false;

  /// Every [toggleReaction] call as `'postId:type'`, in order (todo 465).
  final List<String> reactionCalls = [];

  /// When set, [toggleReaction] holds the request in flight until it
  /// completes (todo 465).
  Completer<void>? reactionGate;

  final List<String> editPostKeys = [];
  ForumModerationStatus editStatus = ForumModerationStatus.published;

  /// When set, [editPost] throws this instead of returning a result — set an
  /// [ApiException] to test a specific status/message (e.g. a 409 frozen-
  /// topic rejection, todo 292 AC3).
  ApiException? failEditPostWith;

  final List<int> deletePostCalls = [];

  /// When set, [deletePost] throws this instead of succeeding.
  ApiException? failDeletePostWith;

  final List<String> uploadImageKeys = [];
  final List<String?> uploadImageFilePaths = [];
  ForumImageBlock uploadImageResult = const ForumImageBlock(
    id: 1,
    url: 'https://example.com/forum/images/1.jpg',
    alt: '',
    width: 800,
    height: 600,
  );

  /// When set, [uploadImage] throws this instead of returning a result.
  ApiException? failUploadImageWith;

  /// When set, [uploadImage] awaits this instead of resolving immediately —
  /// lets a test hold an upload "in flight" to assert UI state mid-upload
  /// (code review, todo 294: the Post button race).
  Completer<ForumImageBlock>? uploadImageGate;

  /// [fetchMyImages] fixtures (todo 374). [myImagePages] mirrors
  /// [postPages]: page N+1 is returned when `cursorUrl` equals page N's
  /// `next`, and `null` always returns the first page. Falls back to
  /// [myImages] when empty — which [deleteMyImage] also removes from, so a
  /// refetch after a delete sees the server's state.
  List<ForumImageBlock> myImages = [];
  List<CursorPage<ForumImageBlock>> myImagePages = const [];
  final List<String?> fetchMyImagesCalls = [];

  /// When set, [fetchMyImages] throws this instead of returning a page.
  ApiException? failFetchMyImagesWith;

  final List<int> deleteMyImageCalls = [];

  /// When set, [deleteMyImage] throws this instead of succeeding.
  ApiException? failDeleteMyImageWith;

  /// [subscribeToTopic]/[unsubscribeFromTopic] call log and failure hook.
  final List<int> subscribeCalls = [];
  final List<int> unsubscribeCalls = [];
  ApiException? failSubscriptionWith;

  /// Notification fixtures. [notificationPages] mirrors [postPages]: page
  /// N+1 is returned when [cursorUrl] equals page N's `next`; `null` always
  /// returns the first page. Falls back to [notifications] when empty.
  List<ForumNotification> notifications = const [];
  List<CursorPage<ForumNotification>> notificationPages = const [];
  final List<String?> fetchNotificationsCalls = [];

  /// When set, [fetchNotifications] throws it (a viewer's failed fetch).
  ApiException? failNotificationsWith;
  int unreadCount = 0;
  final List<List<int>?> markReadCalls = [];
  ApiException? failMarkReadWith;

  /// Public-profile fixture for [fetchProfile]. A single fixture that
  /// ignores the `username` argument — mirrors [topicDetail]'s convention.
  ForumProfile? profile;
  final List<String> fetchProfileCalls = [];

  /// [search] fixtures. [searchPages] maps a 1-based `page` number to the
  /// page returned for it; falls back to [searchResult] when empty.
  ForumSearchPage searchResult = const ForumSearchPage(
    topics: [],
    posts: [],
    topicsHasMore: false,
    postsHasMore: false,
    page: 1,
  );
  Map<int, ForumSearchPage> searchPages = const {};
  final List<Map<String, Object?>> searchCalls = [];
  ApiException? failSearchWith;

  /// When set, the Nth call to [search] (1-indexed, matching [searchCalls]'
  /// length after that call is recorded) awaits `searchGates[N-1]` instead
  /// of resolving immediately — lets a test hold two overlapping requests
  /// "in flight" and resolve them out of order (code review, todo 295: the
  /// stale-response race).
  List<Completer<ForumSearchPage>>? searchGates;

  /// DM fixtures (todo 339). [conversationPages] mirrors [postPages]: page
  /// N+1 is returned when `cursorUrl` equals page N's `next`; `null` always
  /// returns the first page. Falls back to [conversations] when empty.
  List<ForumConversation> conversations = const [];
  List<CursorPage<ForumConversation>> conversationPages = const [];
  final List<String?> fetchConversationsCalls = [];

  /// When set, [fetchConversations] and [fetchMessages] throw it.
  ApiException? failConversationsWith;
  int unreadConversationCount = 0;

  /// Fixture for [fetchConversationWith] — `null` (the default) means "no
  /// conversation yet", which the real client maps from the backend's 404.
  /// Ignores the `username` argument, like [profile].
  ForumConversation? conversationWith;
  final List<String> fetchConversationWithCalls = [];

  /// Fixture for [fetchConversation] (the by-id detail GET a group resolves
  /// through, todo 350). Returns [conversationDetail] when set, else the
  /// matching row from [conversations], else `null` — which the real client
  /// maps from the backend's 404 ("not a participant / removed / gone").
  /// [failFetchConversationWith] throws instead, for the non-404 branch.
  ForumConversation? conversationDetail;
  final List<int> fetchConversationCalls = [];
  ApiException? failFetchConversationWith;

  /// [fetchMessages] fixtures, NEWEST FIRST like the real endpoint.
  /// [messagePages] mirrors [postPages]; falls back to [messages].
  List<ForumDirectMessage> messages = const [];
  List<CursorPage<ForumDirectMessage>> messagePages = const [];
  final List<String?> fetchMessagesCalls = [];

  /// [sendMessage] log and hooks. The returned message is authored by
  /// [senderUsername] with an id from [nextSentMessageId].
  final List<Map<String, Object?>> sendMessageCalls = [];
  final List<String> sendMessageKeys = [];
  String senderUsername = 'me';
  int nextSentMessageId = 100;
  ApiException? failSendMessageWith;

  /// When set, [sendMessage] awaits this instead of resolving immediately.
  Completer<ForumDirectMessage>? sendMessageGate;

  final List<Map<String, Object?>> reportMessageCalls = [];
  final List<String> reportMessageKeys = [];
  ApiException? failReportMessageWith;

  /// Group DM fixtures (todo 350). [createGroupConversation] records the
  /// exact `{title, usernames, body}` payload and returns [createdGroup]
  /// (or a fixture built from the payload when unset).
  final List<Map<String, Object?>> createGroupConversationCalls = [];
  final List<String> createGroupConversationKeys = [];
  ForumConversation? createdGroup;
  ApiException? failCreateGroupWith;

  /// When set, [createGroupConversation] awaits this instead of resolving —
  /// holds the create "in flight" to prove the submit guard.
  Completer<ForumConversation>? createGroupGate;

  /// [sendConversationMessage] log — the by-id send a group uses. Returns a
  /// message authored by [senderUsername] in that conversation.
  final List<Map<String, Object?>> sendConversationMessageCalls = [];
  final List<String> sendConversationMessageKeys = [];
  ApiException? failSendConversationMessageWith;

  /// [addParticipant] returns [addParticipantResult] when set, else the
  /// matching [conversations] row with the new member appended.
  final List<Map<String, Object?>> addParticipantCalls = [];
  ForumConversation? addParticipantResult;
  ApiException? failAddParticipantWith;

  final List<Map<String, Object?>> removeParticipantCalls = [];
  ApiException? failRemoveParticipantWith;

  /// Safety fixtures (todo 341 wave 1).
  final List<Map<String, Object?>> reportPostCalls = [];
  final List<String> reportPostKeys = [];
  ApiException? failReportPostWith;
  final List<String> blockCalls = [];
  final List<String> unblockCalls = [];
  final List<String> muteCalls = [];
  final List<String> unmuteCalls = [];

  /// When set, [muteUser] and [unmuteUser] throw this.
  Object? failMuteWith;

  /// When set, [muteUser] waits for it.
  Completer<void>? muteGate;
  ApiException? failBlockWith;

  /// Thread-experience fixtures (todo 341 wave 2). [solutionResult] is
  /// returned by [markSolution]; [clearSolution] always returns unsolved.
  final List<Map<String, Object?>> markSolutionCalls = [];
  final List<String> markSolutionKeys = [];
  final List<int> clearSolutionCalls = [];
  ApiException? failSolutionWith;
  ForumSolutionResult? solutionResult;

  final List<int> bookmarkCalls = [];
  final List<int> unbookmarkCalls = [];
  ApiException? failBookmarkWith;

  /// [fetchBookmarks] fixtures. [bookmarkPages] mirrors [postPages]; falls
  /// back to [bookmarks].
  List<ForumTopicListItem> bookmarks = const [];
  List<CursorPage<ForumTopicListItem>> bookmarkPages = const [];
  final List<String?> fetchBookmarksCalls = [];

  /// When set, [fetchBookmarks] throws it.
  ApiException? failBookmarksWith;

  /// When set, [fetchBookmarks] awaits it before answering (holds a
  /// pull-to-refresh in flight).
  Completer<void>? fetchBookmarksGate;

  /// [fetchPostRevisions]/[fetchPostRevision] fixtures — a single list and
  /// a map by revision id, both ignoring the `postId` argument (like
  /// [profile]). Unset detail ids throw a 404.
  List<ForumPostRevision> revisions = const [];
  Map<int, ForumPostRevisionDetail> revisionDetails = const {};
  final List<int> fetchRevisionsCalls = [];
  final List<int> fetchRevisionCalls = [];
  ApiException? failRevisionsWith;

  /// Engagement fixtures (todo 341 wave 3). [votePoll] returns [voteResult]
  /// when set; otherwise it recomputes [topicDetail]'s poll the way the
  /// server would (the chosen ids become `my_vote_option_ids`, each chosen
  /// option's count and the voter total grow by one). [voteGate] holds the
  /// request in flight.
  final List<List<int>> votePollCalls = [];
  ApiException? failVoteWith;
  ForumPoll? voteResult;
  Completer<ForumPoll>? voteGate;

  /// Social fixtures (todo 341 wave 4). [mentionGates] mirrors
  /// [searchGates]: the Nth [searchMentionUsers] call awaits `gates[N-1]`.
  final List<String> mentionSearchCalls = [];
  List<ForumMentionUser> mentionUsers = const [];
  ApiException? failMentionSearchWith;
  List<Completer<List<ForumMentionUser>>>? mentionGates;

  ForumMyStats stats = myStats();
  int fetchMyStatsCalls = 0;
  ApiException? failMyStatsWith;

  List<ForumExpert> experts = const [];
  int fetchExpertsCalls = 0;

  List<ForumRecentTopic> recentTopics = const [];
  final List<int> recentTopicsLimits = [];
  Object? recentTopicsError;

  /// Per-topic latest-replies fixtures; a topic with none gets an empty peek.
  Map<int, ForumLatestReplies> latestRepliesByTopic = {};
  final Map<int, int> _latestRepliesCalls = {};
  Object? latestRepliesError;
  int latestRepliesCalls(int topicId) => _latestRepliesCalls[topicId] ?? 0;

  ForumCommunityStats communityStats = const ForumCommunityStats();
  Object? communityStatsError;
  int communityStatsCalls = 0;
  ApiException? failExpertsWith;

  /// The server's stored notification settings (todo 620): a successful
  /// update merges into it, so a later fetch (a "reload") sees the write.
  ForumNotificationSettings notificationSettings =
      const ForumNotificationSettings(
        digestFrequency: 'off',
        preferences: {
          'reply': {'push': true, 'email': true},
          'mention': {'push': true},
          'quote': {'push': true},
          'solution': {'push': true},
        },
      );
  int fetchNotificationSettingsCalls = 0;
  ApiException? failNotificationSettingsWith;
  final List<Map<String, Object?>> notificationSettingsUpdates = [];
  ApiException? failNotificationSettingsUpdateWith;

  List<ForumCategory> categories = [];
  Object? categoriesError;
  int fetchCategoriesCalls = 0;

  /// What [resolveLink] answers (null = "can't be opened"), and the ids it
  /// was asked about.
  Uri? resolvedLink;
  final List<int> resolveLinkCalls = [];

  /// When set, [resolveLink] waits for it: holds a link open in flight.
  Completer<void>? resolveLinkGate;

  @override
  Future<Uri?> resolveLink(ForumLink link) async {
    resolveLinkCalls.add(link.id);
    await resolveLinkGate?.future;
    return resolvedLink;
  }

  /// What [unlockBoard] answers, and the slugs it was asked about (never
  /// the password).
  String? unlockToken = 'unlock-token';
  Object? unlockError;
  final List<String> unlockBoardCalls = [];

  /// When set, [unlockBoard] waits for it: the answer still on its way.
  Completer<void>? unlockGate;

  @override
  Future<String?> unlockBoard(String slug, String password) async {
    unlockBoardCalls.add(slug);
    await unlockGate?.future;
    final err = unlockError;
    if (err != null) throw err;
    return unlockToken;
  }

  /// The member's stored collapsed list ([fetchCollapsedCategories]); a
  /// successful [saveCollapsedCategories] replaces it, as the server does.
  List<int> collapsedCategories = [];
  Object? collapsedFetchError;
  int fetchCollapsedCalls = 0;

  /// When set, [fetchCollapsedCategories] waits for it.
  Completer<void>? collapsedFetchGate;

  /// Every [saveCollapsedCategories] body, in order.
  final List<List<int>> collapsedSaves = [];
  Object? collapsedSaveError;

  /// When non-empty, each save waits for the next gate (first in, first
  /// out): holds that save in flight.
  final List<Completer<void>> collapsedSaveGates = [];
  int _collapsedSavesInFlight = 0;

  /// The most saves ever in flight at once.
  int maxCollapsedSavesInFlight = 0;

  @override
  Future<List<int>> fetchCollapsedCategories() async {
    fetchCollapsedCalls++;
    await collapsedFetchGate?.future;
    final err = collapsedFetchError;
    if (err != null) throw err;
    return List.of(collapsedCategories);
  }

  @override
  Future<void> saveCollapsedCategories(List<int> ids) async {
    collapsedSaves.add(List.of(ids));
    _collapsedSavesInFlight++;
    if (_collapsedSavesInFlight > maxCollapsedSavesInFlight) {
      maxCollapsedSavesInFlight = _collapsedSavesInFlight;
    }
    try {
      if (collapsedSaveGates.isNotEmpty) {
        await collapsedSaveGates.removeAt(0).future;
      }
      final err = collapsedSaveError;
      if (err != null) throw err;
      collapsedCategories = List.of(ids);
    } finally {
      _collapsedSavesInFlight--;
    }
  }

  /// When set, [fetchCategories] waits for it: holds the feed in flight.
  Completer<void>? fetchCategoriesGate;

  @override
  Future<List<ForumCategory>> fetchCategories() async {
    fetchCategoriesCalls++;
    await fetchCategoriesGate?.future;
    final err = categoriesError;
    if (err != null) throw err;
    return categories;
  }

  int fetchTopicDetailCalls = 0;

  /// How many [fetchTopicDetail] calls were peek reads (live replies).
  int peekCalls = 0;

  /// Successive fixtures for peek reads: each read takes the next one and
  /// the last one repeats. Empty falls back to [topicDetail].
  List<ForumTopicDetail> peekDetails = [];

  /// When set, every peek read waits for it: a catch-up still in flight.
  Completer<void>? peekGate;

  @override
  Future<ForumTopicDetail> fetchTopicDetail(
    int topicId, {
    bool peek = false,
  }) async {
    fetchTopicDetailCalls++;
    if (peek) {
      final index = peekCalls++;
      final gate = peekGate;
      if (gate != null) await gate.future;
      if (peekDetails.isNotEmpty) {
        return peekDetails[index < peekDetails.length
            ? index
            : peekDetails.length - 1];
      }
    }
    final detail = topicDetail;
    if (detail == null) {
      throw ApiException('no fixture', statusCode: 404);
    }
    return detail;
  }

  /// Fixtures for [fetchPost], by id; a missing id answers null (a 404).
  Map<int, ForumPost> postsById = {};
  final List<int> fetchPostCalls = [];

  @override
  Future<ForumPost?> fetchPost(int postId) async {
    fetchPostCalls.add(postId);
    return postsById[postId];
  }

  /// When set, [fetchTopics] throws it.
  Object? topicsError;
  int fetchTopicsCalls = 0;

  /// The `(sort, tag)` of each [fetchTopics] call, in order.
  final List<(String?, String?)> fetchTopicsFilters = [];

  @override
  Future<CursorPage<ForumTopicListItem>> fetchTopics({
    required String boardSlug,
    String? sort,
    String? tag,
    String? cursorUrl,
  }) async {
    fetchTopicsCalls++;
    fetchTopicsFilters.add((sort, tag));
    final err = topicsError;
    if (err != null) throw err;
    return topics;
  }

  @override
  Future<ForumProfile> fetchProfile(String username) async {
    fetchProfileCalls.add(username);
    final fixture = profile;
    if (fixture == null) {
      throw ApiException('no fixture', statusCode: 404);
    }
    return fixture;
  }

  @override
  Future<CursorPage<ForumPost>> fetchPosts({
    required int topicId,
    String? cursorUrl,
  }) async {
    fetchPostsCalls.add(cursorUrl);
    if (fetchPostsCalls.length == throwOnFetchPostsCallNumber) {
      throw ApiException('temporary failure', statusCode: 500);
    }
    if (postPages.isEmpty) return posts;
    if (cursorUrl == null) return postPages.first;
    for (var i = 1; i < postPages.length; i++) {
      if (postPages[i - 1].next == cursorUrl) return postPages[i];
    }
    // Unrecognized cursor (shouldn't happen — the last page's `next` is
    // null, so a well-behaved caller never reaches here). Repeat the last
    // page defensively rather than throw.
    return postPages.last;
  }

  @override
  Future<ForumSyncPage> sync({
    DateTime? since,
    int? sinceId,
    String? boardSlug,
  }) async {
    syncCalls.add({'since': since, 'sinceId': sinceId, 'board': boardSlug});
    if (syncPages.isEmpty) {
      return const ForumSyncPage(topics: [], deleted: [], hasMore: false);
    }
    final index = _syncCursor < syncPages.length
        ? _syncCursor
        : syncPages.length - 1;
    _syncCursor++;
    return syncPages[index];
  }

  @override
  Future<CreateTopicResult> createTopic({
    required String boardSlug,
    required String title,
    required String slug,
    required List<Map<String, dynamic>> body,
    required String idempotencyKey,
    Map<String, dynamic>? poll,
  }) async {
    createTopicKeys.add(idempotencyKey);
    createTopicBodies.add(body);
    createTopicPolls.add(poll);
    await createTopicGate?.future;
    return CreateTopicResult(id: 1, slug: slug, status: topicStatus);
  }

  @override
  Future<CreateReplyResult> createReply({
    required int topicId,
    required List<Map<String, dynamic>> body,
    required String idempotencyKey,
  }) async {
    createReplyKeys.add(idempotencyKey);
    createReplyBodies.add(body);
    await createReplyGate?.future;
    final fail = failCreateReplyWith;
    if (fail != null) throw fail;
    if (createReplyKeys.length <= failCreateReplyTimes) {
      throw ApiException('temporary failure', statusCode: 500);
    }
    return CreateReplyResult(id: 2, status: replyStatus);
  }

  @override
  Future<ReactionToggleResult> toggleReaction({
    required int postId,
    required String type,
    required String idempotencyKey,
  }) async {
    reactionKeys.add(idempotencyKey);
    reactionCalls.add('$postId:$type');
    final gate = reactionGate;
    if (gate != null) await gate.future;
    if (failReactionToggle) {
      throw ApiException('rate limited', statusCode: 429);
    }
    return reactionResult;
  }

  @override
  Future<EditPostResult> editPost({
    required int postId,
    required List<Map<String, dynamic>> body,
    required String idempotencyKey,
  }) async {
    editPostKeys.add(idempotencyKey);
    final fail = failEditPostWith;
    if (fail != null) throw fail;
    return EditPostResult(
      post: post(
        id: postId,
        body: parseForumBody(body),
        canEdit: true,
        canDelete: true,
      ),
      status: editStatus,
    );
  }

  @override
  Future<void> deletePost({required int postId}) async {
    deletePostCalls.add(postId);
    final fail = failDeletePostWith;
    if (fail != null) throw fail;
  }

  @override
  Future<ForumImageBlock> uploadImage({
    required String filePath,
    String? alt,
    required String idempotencyKey,
  }) async {
    uploadImageKeys.add(idempotencyKey);
    uploadImageFilePaths.add(filePath);
    final gate = uploadImageGate;
    if (gate != null) return gate.future;
    final fail = failUploadImageWith;
    if (fail != null) throw fail;
    return uploadImageResult;
  }

  @override
  Future<CursorPage<ForumImageBlock>> fetchMyImages({String? cursorUrl}) async {
    fetchMyImagesCalls.add(cursorUrl);
    final fail = failFetchMyImagesWith;
    if (fail != null) throw fail;
    if (myImagePages.isEmpty) {
      return CursorPage(items: List.of(myImages));
    }
    if (cursorUrl == null) return myImagePages.first;
    for (var i = 1; i < myImagePages.length; i++) {
      if (myImagePages[i - 1].next == cursorUrl) {
        return myImagePages[i];
      }
    }
    return myImagePages.last;
  }

  @override
  Future<void> deleteMyImage(int imageId) async {
    deleteMyImageCalls.add(imageId);
    final fail = failDeleteMyImageWith;
    if (fail != null) throw fail;
    myImages.removeWhere((image) => image.id == imageId);
  }

  @override
  Future<ForumSearchPage> search({
    required String q,
    String? board,
    int page = 1,
    bool semantic = false,
  }) async {
    searchCalls.add({
      'q': q,
      'board': board,
      'page': page,
      'semantic': semantic,
    });
    final gates = searchGates;
    if (gates != null && searchCalls.length <= gates.length) {
      return gates[searchCalls.length - 1].future;
    }
    final fail = failSearchWith;
    if (fail != null) throw fail;
    return searchPages[page] ?? searchResult;
  }

  @override
  Future<bool> subscribeToTopic(int topicId) async {
    subscribeCalls.add(topicId);
    if (failSubscriptionWith != null) throw failSubscriptionWith!;
    return true;
  }

  @override
  Future<bool> unsubscribeFromTopic(int topicId) async {
    unsubscribeCalls.add(topicId);
    if (failSubscriptionWith != null) throw failSubscriptionWith!;
    return false;
  }

  @override
  Future<CursorPage<ForumNotification>> fetchNotifications({
    String? cursorUrl,
  }) async {
    fetchNotificationsCalls.add(cursorUrl);
    if (failNotificationsWith != null) throw failNotificationsWith!;
    if (notificationPages.isEmpty) {
      return CursorPage(items: notifications);
    }
    if (cursorUrl == null) return notificationPages.first;
    for (var i = 1; i < notificationPages.length; i++) {
      if (notificationPages[i - 1].next == cursorUrl) {
        return notificationPages[i];
      }
    }
    return notificationPages.last;
  }

  @override
  Future<int> fetchUnreadNotificationCount() async => unreadCount;

  @override
  Future<int> markNotificationsRead({List<int>? ids}) async {
    markReadCalls.add(ids);
    if (failMarkReadWith != null) throw failMarkReadWith!;
    final updated = ids?.length ?? unreadCount;
    unreadCount = (unreadCount - updated).clamp(0, unreadCount);
    return updated;
  }

  @override
  Future<CursorPage<ForumConversation>> fetchConversations({
    String? cursorUrl,
  }) async {
    fetchConversationsCalls.add(cursorUrl);
    if (failConversationsWith != null) throw failConversationsWith!;
    if (conversationPages.isEmpty) {
      return CursorPage(items: conversations);
    }
    if (cursorUrl == null) return conversationPages.first;
    for (var i = 1; i < conversationPages.length; i++) {
      if (conversationPages[i - 1].next == cursorUrl) {
        return conversationPages[i];
      }
    }
    return conversationPages.last;
  }

  @override
  Future<int> fetchUnreadConversationCount() async => unreadConversationCount;

  @override
  Future<ForumConversation?> fetchConversationWith(String username) async {
    fetchConversationWithCalls.add(username);
    return conversationWith;
  }

  @override
  Future<ForumConversation?> fetchConversation(int id) async {
    fetchConversationCalls.add(id);
    final fail = failFetchConversationWith;
    if (fail != null) throw fail;
    final preset = conversationDetail;
    if (preset != null) return preset;
    for (final row in conversations) {
      if (row.id == id) return row;
    }
    return null;
  }

  @override
  Future<CursorPage<ForumDirectMessage>> fetchMessages({
    required int conversationId,
    String? cursorUrl,
  }) async {
    fetchMessagesCalls.add(cursorUrl);
    if (failConversationsWith != null) throw failConversationsWith!;
    if (messagePages.isEmpty) {
      return CursorPage(items: messages);
    }
    if (cursorUrl == null) return messagePages.first;
    for (var i = 1; i < messagePages.length; i++) {
      if (messagePages[i - 1].next == cursorUrl) {
        return messagePages[i];
      }
    }
    return messagePages.last;
  }

  @override
  Future<ForumDirectMessage> sendMessage({
    required String username,
    required String body,
    required String idempotencyKey,
  }) async {
    sendMessageCalls.add({'username': username, 'body': body});
    sendMessageKeys.add(idempotencyKey);
    final gate = sendMessageGate;
    if (gate != null) return gate.future;
    final fail = failSendMessageWith;
    if (fail != null) throw fail;
    return directMessage(
      id: nextSentMessageId++,
      conversationId: conversationWith?.id ?? 1,
      senderUsername: senderUsername,
      body: body,
    );
  }

  @override
  Future<void> reportMessage({
    required int messageId,
    required String reason,
    String? detail,
    required String idempotencyKey,
  }) async {
    reportMessageCalls.add({
      'messageId': messageId,
      'reason': reason,
      'detail': detail,
    });
    reportMessageKeys.add(idempotencyKey);
    final fail = failReportMessageWith;
    if (fail != null) throw fail;
  }

  @override
  Future<ForumConversation> createGroupConversation({
    required String title,
    required List<String> usernames,
    required String body,
    required String idempotencyKey,
  }) async {
    createGroupConversationCalls.add({
      'title': title,
      'usernames': usernames,
      'body': body,
    });
    createGroupConversationKeys.add(idempotencyKey);
    final gate = createGroupGate;
    if (gate != null) return gate.future;
    final fail = failCreateGroupWith;
    if (fail != null) throw fail;
    return createdGroup ??
        groupConversation(
          id: 500,
          title: title,
          memberUsernames: usernames,
          lastMessageBody: body,
          lastMessageIsMine: true,
          canManage: true,
        );
  }

  @override
  Future<ForumDirectMessage> sendConversationMessage({
    required int conversationId,
    required String body,
    required String idempotencyKey,
  }) async {
    sendConversationMessageCalls.add({
      'conversationId': conversationId,
      'body': body,
    });
    sendConversationMessageKeys.add(idempotencyKey);
    final fail = failSendConversationMessageWith;
    if (fail != null) throw fail;
    return directMessage(
      id: nextSentMessageId++,
      conversationId: conversationId,
      senderUsername: senderUsername,
      body: body,
    );
  }

  @override
  Future<ForumConversation> addParticipant({
    required int conversationId,
    required String username,
  }) async {
    addParticipantCalls.add({
      'conversationId': conversationId,
      'username': username,
    });
    final fail = failAddParticipantWith;
    if (fail != null) throw fail;
    final preset = addParticipantResult;
    if (preset != null) return preset;
    final row = conversations.firstWhere((c) => c.id == conversationId);
    return row.copyWith(
      participants: [
        ...row.participants,
        author(username: username),
      ],
    );
  }

  @override
  Future<void> removeParticipant({
    required int conversationId,
    required String username,
  }) async {
    removeParticipantCalls.add({
      'conversationId': conversationId,
      'username': username,
    });
    final fail = failRemoveParticipantWith;
    if (fail != null) throw fail;
  }

  @override
  Future<void> reportPost({
    required int postId,
    required String reason,
    String? detail,
    required String idempotencyKey,
  }) async {
    reportPostCalls.add({'postId': postId, 'reason': reason, 'detail': detail});
    reportPostKeys.add(idempotencyKey);
    final fail = failReportPostWith;
    if (fail != null) throw fail;
  }

  @override
  Future<bool> blockUser(String username) async {
    blockCalls.add(username);
    final fail = failBlockWith;
    if (fail != null) throw fail;
    return true;
  }

  @override
  Future<bool> unblockUser(String username) async {
    unblockCalls.add(username);
    final fail = failBlockWith;
    if (fail != null) throw fail;
    return false;
  }

  @override
  Future<bool> muteUser(String username) async {
    muteCalls.add(username);
    await muteGate?.future;
    final fail = failMuteWith;
    if (fail != null) throw fail;
    return true;
  }

  @override
  Future<bool> unmuteUser(String username) async {
    unmuteCalls.add(username);
    final fail = failMuteWith;
    if (fail != null) throw fail;
    return false;
  }

  @override
  Future<ForumSolutionResult> markSolution({
    required int topicId,
    required int postId,
    required String idempotencyKey,
  }) async {
    markSolutionCalls.add({'topicId': topicId, 'postId': postId});
    markSolutionKeys.add(idempotencyKey);
    final fail = failSolutionWith;
    if (fail != null) throw fail;
    return solutionResult ??
        ForumSolutionResult(isSolved: true, solvedPostId: postId);
  }

  @override
  Future<ForumSolutionResult> clearSolution(int topicId) async {
    clearSolutionCalls.add(topicId);
    final fail = failSolutionWith;
    if (fail != null) throw fail;
    return const ForumSolutionResult(isSolved: false);
  }

  @override
  Future<bool> bookmarkTopic(int topicId) async {
    bookmarkCalls.add(topicId);
    final fail = failBookmarkWith;
    if (fail != null) throw fail;
    return true;
  }

  @override
  Future<bool> unbookmarkTopic(int topicId) async {
    unbookmarkCalls.add(topicId);
    final fail = failBookmarkWith;
    if (fail != null) throw fail;
    return false;
  }

  /// The `(topicId, pinned)` of each [setTopicPinned] call, in order.
  final List<(int, bool)> pinCalls = [];
  ApiException? failPinWith;

  @override
  Future<bool> setTopicPinned(int topicId, {required bool pinned}) async {
    pinCalls.add((topicId, pinned));
    final fail = failPinWith;
    if (fail != null) throw fail;
    return pinned;
  }

  /// [fetchBoardContributors] fixture; [contributorsError] makes it throw.
  List<ForumContributor> contributors = const [];
  Object? contributorsError;

  @override
  Future<List<ForumContributor>> fetchBoardContributors(
    String boardSlug,
  ) async {
    final err = contributorsError;
    if (err != null) throw err;
    return contributors;
  }

  @override
  Future<CursorPage<ForumTopicListItem>> fetchBookmarks({
    String? cursorUrl,
  }) async {
    fetchBookmarksCalls.add(cursorUrl);
    await fetchBookmarksGate?.future;
    if (failBookmarksWith != null) throw failBookmarksWith!;
    if (bookmarkPages.isEmpty) {
      return CursorPage(items: bookmarks);
    }
    if (cursorUrl == null) return bookmarkPages.first;
    for (var i = 1; i < bookmarkPages.length; i++) {
      if (bookmarkPages[i - 1].next == cursorUrl) {
        return bookmarkPages[i];
      }
    }
    return bookmarkPages.last;
  }

  @override
  Future<List<ForumPostRevision>> fetchPostRevisions(int postId) async {
    fetchRevisionsCalls.add(postId);
    final fail = failRevisionsWith;
    if (fail != null) throw fail;
    return revisions;
  }

  @override
  Future<ForumPostRevisionDetail> fetchPostRevision({
    required int postId,
    required int revisionId,
  }) async {
    fetchRevisionCalls.add(revisionId);
    final fail = failRevisionsWith;
    if (fail != null) throw fail;
    final detail = revisionDetails[revisionId];
    if (detail == null) {
      throw ApiException('no fixture', statusCode: 404);
    }
    return detail;
  }

  @override
  Future<ForumPoll> votePoll({
    required int topicId,
    required List<int> optionIds,
  }) async {
    votePollCalls.add(List.of(optionIds));
    final gate = voteGate;
    if (gate != null) return gate.future;
    final fail = failVoteWith;
    if (fail != null) throw fail;
    final fixed = voteResult;
    if (fixed != null) return fixed;
    final current = topicDetail?.poll;
    if (current == null) {
      throw ApiException('This topic has no poll.', statusCode: 404);
    }
    return ForumPoll(
      id: current.id,
      question: current.question,
      closesAt: current.closesAt,
      isClosed: current.isClosed,
      maxChoices: current.maxChoices,
      options: [
        for (final option in current.options)
          ForumPollOption(
            id: option.id,
            text: option.text,
            order: option.order,
            voteCount: optionIds.contains(option.id)
                ? option.voteCount + 1
                : option.voteCount,
          ),
      ],
      totalVotes: current.totalVotes + 1,
      myVoteOptionIds: [...optionIds]..sort(),
    );
  }

  /// [fetchLinkPreview] answers from here by URL (todo 654): a missing URL
  /// is `available: false`, i.e. `null`.
  Map<String, LinkPreviewBlock> linkPreviews = const {};

  /// Every [fetchLinkPreview] call's URL, in order.
  final List<String> linkPreviewCalls = [];

  /// When set, the call for that URL waits on its completer: a preview in
  /// flight, to test that a stale reply never shows.
  Map<String, Completer<void>> linkPreviewGates = {};

  /// When set, every [fetchLinkPreview] throws this.
  Object? failLinkPreviewWith;

  @override
  Future<LinkPreviewBlock?> fetchLinkPreview(String url) async {
    linkPreviewCalls.add(url);
    final gate = linkPreviewGates[url];
    if (gate != null) await gate.future;
    final fail = failLinkPreviewWith;
    if (fail != null) throw fail;
    return linkPreviews[url];
  }

  @override
  Future<List<ForumMentionUser>> searchMentionUsers(String query) async {
    mentionSearchCalls.add(query);
    final gates = mentionGates;
    if (gates != null && mentionSearchCalls.length <= gates.length) {
      return gates[mentionSearchCalls.length - 1].future;
    }
    final fail = failMentionSearchWith;
    if (fail != null) throw fail;
    final lower = query.toLowerCase();
    return mentionUsers
        .where((u) => u.username.toLowerCase().startsWith(lower))
        .toList(growable: false);
  }

  @override
  Future<ForumMyStats> fetchMyStats() async {
    fetchMyStatsCalls++;
    final fail = failMyStatsWith;
    if (fail != null) throw fail;
    return stats;
  }

  @override
  Future<ForumNotificationSettings> fetchNotificationSettings() async {
    fetchNotificationSettingsCalls++;
    final fail = failNotificationSettingsWith;
    if (fail != null) throw fail;
    return notificationSettings;
  }

  @override
  Future<ForumNotificationSettings> updateNotificationSettings({
    String? digestFrequency,
    Map<String, Map<String, bool>>? preferences,
    bool? quietHoursEnabled,
    String? quietHoursStart,
    String? quietHoursEnd,
    String? timeZone,
  }) async {
    notificationSettingsUpdates.add({
      'digest_frequency': ?digestFrequency,
      'notification_preferences': ?preferences,
      'quiet_hours_enabled': ?quietHoursEnabled,
      'quiet_hours_start': ?quietHoursStart,
      'quiet_hours_end': ?quietHoursEnd,
      'time_zone': ?timeZone,
    });
    final fail = failNotificationSettingsUpdateWith;
    if (fail != null) throw fail;
    var next = notificationSettings;
    if (digestFrequency != null) next = next.withDigest(digestFrequency);
    final quiet = next.quietHours;
    if (quiet != null) {
      next = next.withQuietHours(
        quiet.copyWith(
          enabled: quietHoursEnabled,
          start: quietHoursStart,
          end: quietHoursEnd,
          timeZone: timeZone,
        ),
      );
    }
    for (final row in (preferences ?? const {}).entries) {
      for (final cell in row.value.entries) {
        next = next.withCell(row.key, cell.key, cell.value);
      }
    }
    return notificationSettings = next;
  }

  @override
  Future<List<ForumExpert>> fetchExperts() async {
    fetchExpertsCalls++;
    final fail = failExpertsWith;
    if (fail != null) throw fail;
    return experts;
  }

  @override
  Future<List<ForumRecentTopic>> fetchRecentTopics({int limit = 10}) async {
    recentTopicsLimits.add(limit);
    final err = recentTopicsError;
    if (err != null) throw err;
    return recentTopics;
  }

  @override
  Future<ForumLatestReplies> fetchLatestReplies(int topicId) async {
    _latestRepliesCalls[topicId] = latestRepliesCalls(topicId) + 1;
    final err = latestRepliesError;
    if (err != null) throw err;
    return latestRepliesByTopic[topicId] ?? const ForumLatestReplies();
  }

  @override
  Future<ForumCommunityStats> fetchCommunityStats() async {
    communityStatsCalls++;
    final err = communityStatsError;
    if (err != null) throw err;
    return communityStats;
  }
}

/// Build a [ForumPollOption] fixture.
ForumPollOption pollOption({required int id, String? text, int voteCount = 0}) {
  return ForumPollOption(
    id: id,
    text: text ?? 'Option $id',
    order: id,
    voteCount: voteCount,
  );
}

/// Build a [ForumPoll] fixture — three options (Weekly / Fortnightly / When
/// dry) unless [options] is given.
ForumPoll poll({
  int id = 1,
  String question = 'How often do you water?',
  int maxChoices = 1,
  List<ForumPollOption>? options,
  int totalVotes = 0,
  List<int> myVoteOptionIds = const [],
  bool isClosed = false,
  DateTime? closesAt,
}) {
  return ForumPoll(
    id: id,
    question: question,
    closesAt: closesAt,
    isClosed: isClosed,
    maxChoices: maxChoices,
    options:
        options ??
        [
          pollOption(id: 1, text: 'Weekly'),
          pollOption(id: 2, text: 'Fortnightly'),
          pollOption(id: 3, text: 'When dry'),
        ],
    totalVotes: totalVotes,
    myVoteOptionIds: myVoteOptionIds,
  );
}

/// Build a [ForumIdentification] fixture. `image` is `null` by default —
/// never set a non-empty URL in a `pumpAndSettle` test (CachedNetworkImage
/// never settles in the blocked-network harness).
ForumIdentification identification({
  List<ForumIdentificationCandidate>? candidates,
  String provider = 'plant.id',
  ForumImageBlock? image,
}) {
  return ForumIdentification(
    image: image,
    provider: provider,
    candidates:
        candidates ??
        const [
          ForumIdentificationCandidate(
            name: 'Swiss cheese plant',
            scientificName: 'Monstera deliciosa',
            confidence: 0.92,
          ),
          ForumIdentificationCandidate(
            name: 'Monkey mask',
            scientificName: 'Monstera adansonii',
            confidence: 0.05,
          ),
        ],
  );
}

/// Build a [ForumBadge] fixture.
ForumBadge badge({
  String slug = 'botanist',
  String name = 'Botanist',
  String description = 'Shared 10 identifications',
}) {
  return ForumBadge(
    slug: slug,
    name: name,
    description: description,
    awardedAt: DateTime(2026, 1, 5),
  );
}

/// Raw map for one `badges[]` entry (`BADGE_SCHEMA`) — for [profile]'s
/// `badges` param, which routes through the real parse path.
Map<String, dynamic> badgeJson({
  String slug = 'botanist',
  String name = 'Botanist',
  String description = 'Shared 10 identifications',
}) {
  return {
    'slug': slug,
    'name': name,
    'description': description,
    'awarded_at': DateTime.utc(2026, 1, 5).toIso8601String(),
  };
}

/// Build a [ForumMyStats] fixture (`GET me/stats/`).
ForumMyStats myStats({
  int posts = 0,
  int solutionsAccepted = 0,
  int identificationsShared = 0,
  int streakDays = 0,
  String badgeName = 'Botanist',
  int badgeProgress = 0,
  int badgeTarget = 10,
  List<ForumBadge> badges = const [],
}) {
  return ForumMyStats(
    posts: posts,
    solutionsAccepted: solutionsAccepted,
    identificationsShared: identificationsShared,
    streakDays: streakDays,
    badgeName: badgeName,
    badgeProgress: badgeProgress,
    badgeTarget: badgeTarget,
    badges: badges,
  );
}

/// Build a [ForumExpert] fixture (`GET users/experts/` row).
ForumExpert expert({
  String username = 'sage',
  int trustLevel = 4,
  bool online = false,
}) {
  return ForumExpert(
    author: author(username: username, trustLevel: trustLevel),
    online: online,
  );
}

/// Build a [ForumMentionUser] fixture (`GET users/search/` row).
ForumMentionUser mentionUser(String username, {String? displayName}) {
  return ForumMentionUser(
    username: username,
    displayName: displayName ?? username,
  );
}

/// Build a [ForumPostRevision] fixture (an edit-history row).
ForumPostRevision revision({
  int id = 1,
  String username = 'alice',
  DateTime? createdAt,
}) {
  return ForumPostRevision(
    id: id,
    createdAt: createdAt ?? DateTime(2026, 1, 3),
    user: author(username: username),
  );
}

/// Build a [ForumPostRevisionDetail] fixture (one revision's body).
ForumPostRevisionDetail revisionDetail({
  int id = 1,
  String username = 'alice',
  List<ForumBodyBlock> body = const [ParagraphBlock('Older wording')],
  DateTime? createdAt,
}) {
  return ForumPostRevisionDetail(
    id: id,
    createdAt: createdAt ?? DateTime(2026, 1, 3),
    user: author(username: username),
    body: body,
  );
}

/// Build a [ForumConversation] fixture with [otherUsername] on the far side.
ForumConversation conversation({
  int id = 1,
  String otherUsername = 'bob',
  String? otherDisplayName,
  int unreadCount = 0,
  String? lastMessageBody,
  bool lastMessageIsMine = false,
  DateTime? lastMessageAt,
}) {
  return ForumConversation(
    id: id,
    otherParticipant: author(
      username: otherUsername,
      displayName: otherDisplayName,
    ),
    createdAt: DateTime(2026, 1, 1),
    lastMessageAt: lastMessageAt ?? DateTime(2026, 1, 2),
    unreadCount: unreadCount,
    lastMessage: lastMessageBody == null
        ? null
        : ForumLastMessage(
            body: lastMessageBody,
            isMine: lastMessageIsMine,
            createdAt: lastMessageAt ?? DateTime(2026, 1, 2),
          ),
  );
}

/// Build a GROUP [ForumConversation] fixture (todo 350). The roster is
/// [creatorUsername] first, then [memberUsernames], in joined order — the
/// requesting user is whichever of them the test's [FakeUserProfileService]
/// names. [lastMessageSender] defaults to the first other member.
ForumConversation groupConversation({
  int id = 12,
  String title = 'Seed swap committee',
  String creatorUsername = 'me',
  List<String> memberUsernames = const ['ada', 'bob'],
  bool canManage = false,
  int unreadCount = 0,
  String? lastMessageBody,
  bool lastMessageIsMine = false,
  String? lastMessageSender,
  DateTime? lastMessageAt,
}) {
  final creator = author(username: creatorUsername);
  final participants = [
    creator,
    for (final username in memberUsernames) author(username: username),
  ];
  final senderUsername =
      lastMessageSender ??
      (lastMessageIsMine
          ? creatorUsername
          : (memberUsernames.isEmpty
                ? creatorUsername
                : memberUsernames.first));
  return ForumConversation(
    id: id,
    kind: ForumConversationKind.group,
    title: title,
    otherParticipant: null,
    participants: participants,
    createdBy: creator,
    canManage: canManage,
    createdAt: DateTime(2026, 1, 1),
    lastMessageAt: lastMessageAt ?? DateTime(2026, 1, 2),
    unreadCount: unreadCount,
    lastMessage: lastMessageBody == null
        ? null
        : ForumLastMessage(
            body: lastMessageBody,
            isMine: lastMessageIsMine,
            sender: author(username: senderUsername),
            createdAt: lastMessageAt ?? DateTime(2026, 1, 2),
          ),
  );
}

/// Build a [ForumDirectMessage] fixture.
ForumDirectMessage directMessage({
  int id = 1,
  int conversationId = 1,
  String senderUsername = 'bob',
  String body = 'Hello',
  DateTime? createdAt,
}) {
  return ForumDirectMessage(
    id: id,
    conversationId: conversationId,
    sender: author(username: senderUsername),
    body: body,
    createdAt: createdAt ?? DateTime(2026, 1, 1),
  );
}

/// For a test that shows the tabs or the forum: events come from memory.
/// Pass [api] to set the answers or read what was asked.
Override eventsTestOverride([FakeEventsApi? api]) =>
    eventsApiProvider.overrideWithValue(api ?? FakeEventsApi());

/// A test [AuthService] that returns a fixed [AuthState] without touching
/// Firebase. Use via `authServiceProvider.overrideWith(...)`.
class FakeAuthService extends AuthService {
  FakeAuthService({required this.loggedIn, this.initial});
  final bool loggedIn;

  /// When set, the starting state in place of [loggedIn]'s.
  final AuthState? initial;

  /// Taps on "Continue with Google", recorded rather than performed.
  ///
  /// MUST stay overridden: the inherited implementation calls
  /// `GoogleSignIn.instance`, which needs a platform channel no widget test
  /// has. Without this a test of the button would fail inside the plugin
  /// instead of asserting the wiring.
  int googleSignInCalls = 0;

  /// Set to make the next [signInWithGoogle] fail, for error-path tests.
  AuthException? googleSignInError;

  @override
  Future<void> signInWithGoogle({bool acceptedTerms = false}) async {
    googleSignInCalls++;
    final error = googleSignInError;
    if (error != null) throw error;
    state = const AuthState(jwtToken: 'test-jwt');
  }

  /// Taps on "Continue with Apple", recorded rather than performed: the
  /// inherited implementation reaches firebase_auth's platform channel. Each
  /// call's `acceptedTerms` is kept in [appleSignInAcceptedTerms].
  int appleSignInCalls = 0;
  final List<bool> appleSignInAcceptedTerms = [];

  /// Set to make the next [signInWithApple] fail, for error-path tests.
  AuthException? appleSignInError;

  @override
  Future<bool> signInWithApple({bool acceptedTerms = false}) async {
    appleSignInCalls++;
    appleSignInAcceptedTerms.add(acceptedTerms);
    final error = appleSignInError;
    if (error != null) throw error;
    state = const AuthState(jwtToken: 'test-jwt');
    return true;
  }

  /// Consent-sheet answers, recorded rather than performed: the inherited
  /// ones reach Firebase and secure storage.
  int acceptTermsCalls = 0;
  int declineTermsCalls = 0;

  @override
  Future<void> acceptTermsAndRetry() async {
    acceptTermsCalls++;
    state = const AuthState();
  }

  @override
  Future<void> declineTerms() async {
    declineTermsCalls++;
    state = const AuthState();
  }

  @override
  AuthState build() =>
      initial ??
      (loggedIn ? const AuthState(jwtToken: 'test-jwt') : const AuthState());

  /// Puts the auth state in [next] — a sign-in, sign-out or account switch
  /// without touching Firebase (the inherited flows need its plugin).
  void setAuth(AuthState next) => state = next;
}

/// Build a [ForumAuthor] fixture.
ForumAuthor author({
  String username = 'alice',
  String? displayName,
  int? trustLevel = 2,
  String title = '',
}) {
  return ForumAuthor(
    username: username,
    displayName: displayName ?? username,
    trustLevel: trustLevel,
    title: title,
  );
}

/// Build a [ForumPost] fixture. [authorOverride] (NOT `author` — that name
/// would shadow the top-level [author] builder referenced in its own default
/// expression) lets a test swap in e.g. a deleted-author fixture:
/// `post(authorOverride: author(username: ForumAuthor.deletedUsername, trustLevel: null))`.
ForumPost post({
  int id = 1,
  int topicId = 10,
  ForumAuthor? authorOverride,
  List<ForumBodyBlock> body = const [ParagraphBlock('Hello')],
  bool isPending = false,
  Map<String, int> reactionCounts = const {},
  List<String> reacted = const [],
  bool canEdit = false,
  bool canDelete = false,
  bool canReport = false,
  bool isBlocked = false,
  bool canBlock = false,
  bool isMuted = false,
  bool canMute = false,
  DateTime? editedAt,
  DateTime? createdAt,
}) {
  return ForumPost(
    id: id,
    topicId: topicId,
    author: authorOverride ?? author(),
    body: body,
    createdAt: createdAt ?? DateTime(2026, 1, 1),
    editedAt: editedAt,
    isOpeningPost: id == 1,
    isPending: isPending,
    reactionCounts: reactionCounts,
    reacted: reacted,
    canEdit: canEdit,
    canDelete: canDelete,
    canReport: canReport,
    isBlocked: isBlocked,
    canBlock: canBlock,
    isMuted: isMuted,
    canMute: canMute,
  );
}

/// Build a [ForumTopicListItem] fixture. See [post] for why the param is
/// [authorOverride], not `author`.
ForumTopicListItem topic({
  int id = 10,
  String title = 'Sample topic',
  ForumAuthor? authorOverride,
  List<String> tags = const [],
  bool isPinned = false,
}) {
  return ForumTopicListItem(
    id: id,
    title: title,
    slug: 'sample-topic',
    author: authorOverride ?? author(),
    isPinned: isPinned,
    isClosed: false,
    locked: false,
    replyCount: 3,
    viewCount: 12,
    lastPostAt: DateTime(2026, 1, 2),
    lastPostAuthor: author(),
    isUnread: false,
    tags: tags,
  );
}

/// Build a [ForumTopicDetail] fixture.
ForumTopicDetail topicDetail({
  int id = 10,
  String title = 'Sample topic',
  bool isBookmarked = false,
  int? solvedPostId,
  bool canMarkSolution = false,
  bool canPin = false,
  bool isPinned = false,
  bool locked = false,
  bool isClosed = false,
  int replyCount = 3,
  bool isBlocked = false,
  ForumPoll? poll,
  ForumIdentification? identification,
  ThreadEvent? event,
}) {
  return ForumTopicDetail(
    id: id,
    title: title,
    slug: 'sample-topic',
    board: const ForumTopicBoardRef(id: 1, slug: 'general', title: 'General'),
    author: author(),
    isPinned: isPinned,
    isClosed: isClosed,
    locked: locked,
    replyCount: replyCount,
    viewCount: 12,
    createdAt: DateTime(2026, 1, 1),
    lastPostAt: DateTime(2026, 1, 2),
    lastPostAuthor: author(),
    openingPostId: 1,
    isSubscribed: false,
    isBookmarked: isBookmarked,
    solvedPostId: solvedPostId,
    canMarkSolution: canMarkSolution,
    canPin: canPin,
    isBlocked: isBlocked,
    poll: poll,
    identification: identification,
    event: event,
  );
}

/// Build a [ForumNotification] fixture.
ForumNotification notification({
  int id = 1,
  String verb = 'reply',
  int? topicId = 10,
  String topicTitle = 'Sample topic',
  int? postId,
  int? quotedPostId,
  DateTime? readAt,
  String subjectTitle = '',
  ForumAuthor? actor,
}) {
  return ForumNotification(
    id: id,
    verb: verb,
    actor: actor ?? author(),
    topic: topicId == null
        ? null
        : ForumNotificationTopicRef(
            id: topicId,
            slug: 'sample-topic',
            title: topicTitle,
            boardId: 1,
            boardSlug: 'general',
          ),
    postId: postId,
    quotedPostId: quotedPostId,
    subjectTitle: subjectTitle,
    createdAt: DateTime(2026, 1, 1),
    readAt: readAt,
  );
}

/// Build a [ForumTopicStub] fixture.
ForumTopicStub stub({int id = 1, String title = 'Stub', DateTime? updatedAt}) {
  return ForumTopicStub(
    id: id,
    slug: 'stub-$id',
    title: title,
    updatedAt: updatedAt ?? DateTime.utc(2026, 1, 1),
  );
}

/// Raw map for one `recent_topics[]` entry, shaped like
/// `PublicProfileView`'s response — for [profile]'s `recentTopics` param.
Map<String, dynamic> profileTopicRefJson({
  int id = 1,
  String slug = 'sample-topic',
  String title = 'Sample topic',
  int boardId = 1,
  String boardSlug = 'general',
  int replyCount = 0,
  DateTime? createdAt,
}) {
  return {
    'id': id,
    'slug': slug,
    'title': title,
    'board_id': boardId,
    'board_slug': boardSlug,
    'reply_count': replyCount,
    'created_at': (createdAt ?? DateTime.utc(2026, 1, 1)).toIso8601String(),
  };
}

/// Raw map for one `recent_posts[]` entry, shaped like
/// `PublicProfileView`'s response — for [profile]'s `recentPosts` param.
Map<String, dynamic> profilePostRefJson({
  int id = 1,
  int topicId = 1,
  String topicSlug = 'sample-topic',
  String topicTitle = 'Sample topic',
  int boardId = 1,
  String boardSlug = 'general',
  DateTime? createdAt,
}) {
  return {
    'id': id,
    'topic_id': topicId,
    'topic_slug': topicSlug,
    'topic_title': topicTitle,
    'board_id': boardId,
    'board_slug': boardSlug,
    'created_at': (createdAt ?? DateTime.utc(2026, 1, 1)).toIso8601String(),
  };
}

/// Build a [ForumProfile] fixture. Builds a raw `Map<String, dynamic>`
/// shaped like `PUBLIC_PROFILE_SCHEMA` and routes it through
/// [ForumProfile.fromJson] — NOT a hand-built typed object — so tests
/// exercise the real parse path. `avatar` is always `null`; never set a
/// non-empty avatar URL in a fixture (CachedNetworkImage hangs
/// `pumpAndSettle` in widget tests).
ForumProfile profile({
  String username = 'alice',
  String? displayName,
  int? trustLevel = 2,
  String title = '',
  String bio = '',
  String signature = '',
  int postCount = 0,
  DateTime? joinedAt,
  List<Map<String, dynamic>> recentTopics = const [],
  List<Map<String, dynamic>> recentPosts = const [],
  bool isBlocked = false,
  bool canBlock = false,
  bool isMuted = false,
  bool canMute = false,
  List<Map<String, dynamic>> badges = const [],
}) {
  return ForumProfile.fromJson({
    'username': username,
    'display_name': displayName ?? username,
    'avatar': null,
    'trust_level': trustLevel,
    'title': title,
    'bio': bio,
    'signature': signature,
    'post_count': postCount,
    'joined_at': joinedAt?.toIso8601String(),
    'recent_topics': recentTopics,
    'recent_posts': recentPosts,
    'is_blocked': isBlocked,
    'can_block': canBlock,
    'is_muted': isMuted,
    'can_mute': canMute,
    'badges': badges,
  });
}

/// A test [ForumImagePicker] that returns a fixed path (or `null` for a
/// cancelled pick) without touching platform channels.
class FakeForumImagePicker implements ForumImagePicker {
  FakeForumImagePicker({this.nextPath, this.throwOnPick});
  String? nextPath;

  /// When set, [pickImagePath] throws this instead of returning
  /// [nextPath] — simulates a platform-level failure (e.g. a denied
  /// photo-library permission), which is a real, reachable case distinct
  /// from an upload rejection (code review, todo 294).
  Object? throwOnPick;

  final List<int> pickCalls = [];

  @override
  Future<String?> pickImagePath() async {
    pickCalls.add(pickCalls.length);
    final err = throwOnPick;
    if (err != null) throw err;
    return nextPath;
  }
}

/// A fake topic socket. [serverFrame] and [serverEvent] push frames;
/// [serverClose] ends the stream with a close code, as the server's
/// accept-then-close does.
class FakeLiveChannel implements ForumLiveChannel {
  final StreamController<Object?> _frames = StreamController<Object?>();
  final List<String> sent = [];
  bool closedByClient = false;
  int? _closeCode;

  @override
  Stream<Object?> get frames => _frames.stream;

  /// Makes [send] and [close] throw, as a `dart:io` socket the server just
  /// closed does.
  bool broken = false;

  @override
  void send(String text) {
    if (broken) throw StateError('StreamSink is closed');
    sent.add(text);
  }

  @override
  Future<void> close() async {
    if (broken) throw StateError('StreamSink is closed');
    // Only records the close: the client cancels its subscription first,
    // so no frame can reach it afterwards.
    closedByClient = true;
  }

  @override
  int? get closeCode => _closeCode;

  void serverFrame(Object? data) {
    if (!_frames.isClosed) _frames.add(data);
  }

  /// A `{"v":1,…}` event frame.
  void serverEvent(String type, {int topicId = 10, int? postId}) => serverFrame(
    jsonEncode({'v': 1, 'type': type, 'topic_id': topicId, 'post_id': ?postId}),
  );

  void serverClose(int? code) {
    _closeCode = code;
    if (!_frames.isClosed) unawaited(_frames.close());
  }
}

/// Records every connect and hands out a [FakeLiveChannel] per connect.
class FakeLiveConnector {
  final List<({Uri uri, Map<String, String> headers})> connects = [];
  final List<FakeLiveChannel> channels = [];

  /// Thrown by the next connects instead of opening, like a refused handshake.
  Object? throwOnConnect;

  /// When set, a connect waits for it: a connect still in flight.
  Completer<void>? gate;

  FakeLiveChannel get last => channels.last;

  ForumLiveConnector get fn => (uri, headers) async {
    connects.add((uri: uri, headers: headers));
    final pending = gate;
    if (pending != null) await pending.future;
    final error = throwOnConnect;
    if (error != null) throw error;
    final channel = FakeLiveChannel();
    channels.add(channel);
    return channel;
  };
}

/// For a container without a widget: [api], read by nobody signed in. A topic
/// read has to know its viewer.
List<Override> signedOutForum(FakeForumApi api) => [
  forumApiProvider.overrideWithValue(api),
  forumViewerProvider.overrideWithValue(null),
];

/// Overrides the socket connector so no test opens a real `dart:io` socket.
List<Override> liveTestOverrides(FakeLiveConnector connector) => [
  forumLiveConnectorProvider.overrideWithValue(connector.fn),
];
