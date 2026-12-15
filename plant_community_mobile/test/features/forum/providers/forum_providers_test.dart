import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/services/api_service.dart';

import '../support/forum_test_support.dart';

/// Who reads the member's feeds: they are keyed on the viewer (audit F89).
const _viewer = 'me';

void main() {
  group('TopicPosts.toggleReaction', () {
    test('success writes the fresh reaction counts back to the post', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(
          items: [post(id: 5, reactionCounts: const {}, reacted: const [])],
        )
        ..reactionResult = const ReactionToggleResult(
          reactionCounts: {'like': 3},
          reacted: true,
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      await container
          .read(topicPostsProvider(10, null).notifier)
          .toggleReaction(5, 'like');

      final posts = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(posts.single.reactionCounts['like'], 3);
      expect(posts.single.reacted, contains('like'));
    });

    test('a failed toggle does not throw and leaves state unchanged', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(
          items: [
            post(
              id: 5,
              reactionCounts: const {'like': 1},
              reacted: const ['like'],
            ),
          ],
        )
        ..failReactionToggle = true;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      // Must complete without throwing.
      await container
          .read(topicPostsProvider(10, null).notifier)
          .toggleReaction(5, 'love');

      final posts = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(posts.single.reactionCounts['like'], 1);
      expect(posts.single.reacted, ['like']);
    });

    test('a second tap on the same reaction while the first is in flight is '
        'dropped (todo 465)', () async {
      final gate = Completer<void>();
      final api = FakeForumApi()
        ..posts = CursorPage(
          items: [post(id: 5, reactionCounts: const {}, reacted: const [])],
        )
        ..reactionResult = const ReactionToggleResult(
          reactionCounts: {'like': 1},
          reacted: true,
        )
        ..reactionGate = gate;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      // Keep the autoDispose provider alive while the gate holds the
      // toggle in flight (a screen would be watching it).
      container.listen(topicPostsProvider(10, null), (_, _) {});
      await container.read(topicPostsProvider(10, null).future);
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      // Two taps before the first resolves: a create then a delete would
      // silently undo the reaction, so the second must send nothing.
      final first = notifier.toggleReaction(5, 'like');
      final second = notifier.toggleReaction(5, 'like');
      // A different type on the same post is not blocked.
      final other = notifier.toggleReaction(5, 'love');
      await Future<void>.delayed(Duration.zero);
      expect(api.reactionCalls, ['5:like', '5:love']);

      gate.complete();
      await Future.wait([first, second, other]);
      final posts = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(posts.single.reacted, contains('like'));

      // Once settled, the guard releases: the next tap toggles again.
      await notifier.toggleReaction(5, 'like');
      expect(api.reactionCalls, ['5:like', '5:love', '5:like']);
    });

    // This pins release on the SWALLOWED-error path only: the fake's
    // ApiException is caught inside `_toggleReactionOnce`, which returns
    // normally, so a release placed after the await (outside `finally`)
    // would pass too. A thrown failure escaping `toggleReaction` is not
    // exercised; the fake is deliberately left as is (todo 503).
    test('the guard releases after a swallowed (caught) toggle failure '
        '(todo 465)', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(
          items: [post(id: 5, reactionCounts: const {}, reacted: const [])],
        )
        ..failReactionToggle = true;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(topicPostsProvider(10, null).future);
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      await notifier.toggleReaction(5, 'like');
      api.failReactionToggle = false;
      await notifier.toggleReaction(5, 'like');

      expect(api.reactionCalls, ['5:like', '5:like']);
    });
  });

  group('TopicPosts.refreshAfterReply', () {
    test(
      'walks every page so a reply on the last page becomes visible',
      () async {
        // Todo 291: a new reply is oldest-first-ordered onto the LAST cursor
        // page. A single-page fixture would pass even with the old
        // page-1-only `invalidate` behaviour, proving nothing — this fixture
        // has the new reply ONLY on page 2.
        final page1 = CursorPage(
          items: [post(id: 1)],
          next: 'https://api/forum/topics/10/posts/?cursor=p2',
        );
        final page2 = CursorPage(items: [post(id: 2)]); // the new reply
        final api = FakeForumApi()..postPages = [page1, page2];
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(
          topicPostsProvider(10, null).future,
        ); // build(): page1 only
        await container
            .read(topicPostsProvider(10, null).notifier)
            .refreshAfterReply();

        final result = container
            .read(topicPostsProvider(10, null))
            .asData!
            .value;
        expect(result.items.map((p) => p.id), [1, 2]);
        expect(result.hasMore, isFalse);
        expect(result.isLoadingMore, isFalse);
      },
    );

    test('a single-page thread still returns just that page', () async {
      final api = FakeForumApi()..posts = CursorPage(items: [post(id: 1)]);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      await container
          .read(topicPostsProvider(10, null).notifier)
          .refreshAfterReply();

      final result = container.read(topicPostsProvider(10, null)).asData!.value;
      expect(result.items.map((p) => p.id), [1]);
      expect(result.hasMore, isFalse);
    });

    test('a mid-walk failure restores the prior list and rethrows', () async {
      final page1 = CursorPage(
        items: [post(id: 1)],
        next: 'https://api/forum/topics/10/posts/?cursor=p2',
      );
      final api = FakeForumApi()..postPages = [page1];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(
        topicPostsProvider(10, null).future,
      ); // 1 call so far
      // Fail the 3rd fetchPosts call: build() is #1, refreshAfterReply's
      // page-1 restart is #2, its page-2 continuation is #3.
      api.throwOnFetchPostsCallNumber = 3;

      await expectLater(
        container
            .read(topicPostsProvider(10, null).notifier)
            .refreshAfterReply(),
        throwsA(isA<ApiException>()),
      );

      final result = container.read(topicPostsProvider(10, null)).asData!.value;
      expect(result.items.map((p) => p.id), [1]); // prior list, not lost
      expect(result.isLoadingMore, isFalse); // spinner flag cleared
    });
  });

  group('BoardTopics stale cursor', () {
    test('a loadMore cursor the server 404s reloads page 1', () async {
      final api = _StaleCursorTopicsApi()
        ..topics = CursorPage(
          items: [topic(id: 1)],
          next: 'https://api/forum/boards/b/topics/?cursor=old',
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      container.listen(boardTopicsProvider('b', null), (_, _) {});
      await container.read(boardTopicsProvider('b', null).future);

      api.topics = CursorPage(items: [topic(id: 9)]);
      // Completes without throwing: the dead cursor is not the user's error.
      await container.read(boardTopicsProvider('b', null).notifier).loadMore();
      final result = await container.read(
        boardTopicsProvider('b', null).future,
      );

      expect(result.items.map((t) => t.id), [9]);
      expect(result.hasMore, isFalse);
      expect(api.cursorUrls, [
        null,
        'https://api/forum/boards/b/topics/?cursor=old',
        null,
      ]);
    });

    test('a loadMore that fails another way still rethrows', () async {
      final api = _StaleCursorTopicsApi(cursorStatus: 500)
        ..topics = CursorPage(
          items: [topic(id: 1)],
          next: 'https://api/forum/boards/b/topics/?cursor=p2',
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      container.listen(boardTopicsProvider('b', null), (_, _) {});
      await container.read(boardTopicsProvider('b', null).future);

      await expectLater(
        container.read(boardTopicsProvider('b', null).notifier).loadMore(),
        throwsA(isA<ApiException>()),
      );
      final result = container
          .read(boardTopicsProvider('b', null))
          .asData!
          .value;
      expect(result.items.map((t) => t.id), [1]);
      expect(result.hasMore, isTrue);
      expect(result.isLoadingMore, isFalse);
    });
  });

  // Forum audit F19: the supersede/mounted guard BoardTopics.loadMore got in
  // todo 460.
  group('TopicPosts superseded pages', () {
    final page1 = CursorPage(
      items: [post(id: 1)],
      next: 'https://api/forum/topics/10/posts/?cursor=p2',
    );
    final page2 = CursorPage(items: [post(id: 2)]);

    test('a loadMore page that lands after refreshAfterReply is dropped, '
        'not appended a second time', () async {
      final api = _GatedPostsApi()..postPages = [page1, page2];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      container.listen(topicPostsProvider(10, null), (_, _) {});
      await container.read(topicPostsProvider(10, null).future); // call 1
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      final gate = api.gates[2] = Completer<void>();
      final more = notifier.loadMore(); // call 2, held
      await pumpEventQueue();
      await notifier.refreshAfterReply(); // calls 3 and 4
      gate.complete();
      await more;

      final result = container.read(topicPostsProvider(10, null)).asData!.value;
      expect(result.items.map((p) => p.id), [1, 2]);
      expect(result.isLoadingMore, isFalse);
    });

    test('a loadMore page that lands after a rebuild is dropped', () async {
      final api = _GatedPostsApi()..postPages = [page1, page2];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      container.listen(topicPostsProvider(10, null), (_, _) {});
      await container.read(topicPostsProvider(10, null).future);
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      final gate = api.gates[2] = Completer<void>();
      final more = notifier.loadMore();
      await pumpEventQueue();
      api.postPages = [
        CursorPage(items: [post(id: 7)]),
      ];
      container.invalidate(topicPostsProvider(10, null));
      await container.read(topicPostsProvider(10, null).future);
      gate.complete();
      await more;

      final result = container.read(topicPostsProvider(10, null)).asData!.value;
      expect(result.items.map((p) => p.id), [7]);
    });

    test('a loadMore that outlives its provider completes quietly', () async {
      final api = _GatedPostsApi()..postPages = [page1, page2];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      final sub = container.listen(topicPostsProvider(10, null), (_, _) {});
      await container.read(topicPostsProvider(10, null).future);
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      final gate = api.gates[2] = Completer<void>();
      final more = notifier.loadMore();
      await pumpEventQueue();
      sub.close();
      container.dispose();
      gate.complete();

      await expectLater(more, completes);
    });

    test('a refreshAfterReply that outlives its provider completes quietly '
        'and stops walking', () async {
      final api = _GatedPostsApi()..postPages = [page1, page2];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      final sub = container.listen(topicPostsProvider(10, null), (_, _) {});
      await container.read(topicPostsProvider(10, null).future);
      final notifier = container.read(topicPostsProvider(10, null).notifier);

      final gate = api.gates[2] = Completer<void>();
      final refresh = notifier.refreshAfterReply(); // call 2 (page 1), held
      await pumpEventQueue();
      sub.close();
      container.dispose();
      gate.complete();

      await expectLater(refresh, completes);
      expect(api.fetchPostsCalls, hasLength(2), reason: 'no page 2 request');
    });
  });

  group('TopicPosts live splices (forum live, slice 4)', () {
    test(
      'applyLivePost appends a new id and splices an existing one',
      () async {
        final api = FakeForumApi()
          ..posts = CursorPage(
            items: [
              post(id: 1),
              post(id: 2, body: const [ParagraphBlock('a')]),
            ],
          );
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);
        await container.read(topicPostsProvider(10, null).future);
        final notifier = container.read(topicPostsProvider(10, null).notifier);

        notifier.applyLivePost(post(id: 3));
        notifier.applyLivePost(post(id: 2, body: const [ParagraphBlock('b')]));

        final items = container
            .read(topicPostsProvider(10, null))
            .asData!
            .value
            .items;
        expect(items.map((p) => p.id), [1, 2, 3]);
        expect(items[1].body, [const ParagraphBlock('b')]);
        expect(api.fetchPostsCalls, hasLength(1));
      },
    );

    test('removeLocal removes without calling the API', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(items: [post(id: 1), post(id: 2)]);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(topicPostsProvider(10, null).future);

      container.read(topicPostsProvider(10, null).notifier).removeLocal(2);

      final items = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(items.map((p) => p.id), [1]);
      expect(api.deletePostCalls, isEmpty);
    });

    test('TopicDetail.applyPeek replaces the topic', () async {
      final api = FakeForumApi()..topicDetail = topicDetail();
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await container.read(topicDetailProvider(10, null).future);

      container
          .read(topicDetailProvider(10, null).notifier)
          .applyPeek(topicDetail(locked: true));

      expect(
        container.read(topicDetailProvider(10, null)).asData!.value.locked,
        isTrue,
      );
    });
  });

  group('TopicPosts.applyEditedPost (todo 292)', () {
    test('splices the updated post into place without a refetch', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(
          items: [
            post(id: 1, body: const [ParagraphBlock('original')]),
          ],
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      final edited = post(id: 1, body: const [ParagraphBlock('edited')]);
      container
          .read(topicPostsProvider(10, null).notifier)
          .applyEditedPost(edited);

      final items = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(items.single.body, [const ParagraphBlock('edited')]);
      // No extra fetchPosts call — proves this is a local splice, not an
      // invalidate-and-refetch (which would have called fetchPosts again).
      expect(api.fetchPostsCalls, hasLength(1));
    });

    test('a post id not currently in state is a no-op', () async {
      final api = FakeForumApi()..posts = CursorPage(items: [post(id: 1)]);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      container
          .read(topicPostsProvider(10, null).notifier)
          .applyEditedPost(post(id: 999));

      final items = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(items.map((p) => p.id), [1]);
    });
  });

  group('TopicPosts.deletePost (todo 292)', () {
    test('removes the post from state on success', () async {
      final api = FakeForumApi()
        ..posts = CursorPage(items: [post(id: 1), post(id: 2)]);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicPostsProvider(10, null).future);
      await container.read(topicPostsProvider(10, null).notifier).deletePost(2);

      final items = container
          .read(topicPostsProvider(10, null))
          .asData!
          .value
          .items;
      expect(items.map((p) => p.id), [1]);
      expect(api.deletePostCalls, [2]);
    });

    test(
      'rethrows on failure and leaves the post in state (todo 292 AC3)',
      () async {
        final api = FakeForumApi()
          ..posts = CursorPage(items: [post(id: 1)])
          ..failDeletePostWith = ApiException(
            'Topic is closed or locked.',
            statusCode: 409,
          );
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(topicPostsProvider(10, null).future);
        await expectLater(
          container.read(topicPostsProvider(10, null).notifier).deletePost(1),
          throwsA(
            isA<ApiException>().having(
              (e) => e.message,
              'message',
              'Topic is closed or locked.',
            ),
          ),
        );

        final items = container
            .read(topicPostsProvider(10, null))
            .asData!
            .value
            .items;
        expect(items.map((p) => p.id), [1]); // unchanged — delete never applied
      },
    );
  });

  group('TopicDetail.toggleSubscription', () {
    test('subscribes when currently unsubscribed', () async {
      final api = FakeForumApi()..topicDetail = topicDetail(id: 10);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicDetailProvider(10, null).future);
      await container
          .read(topicDetailProvider(10, null).notifier)
          .toggleSubscription();

      expect(api.subscribeCalls, [10]);
      expect(api.unsubscribeCalls, isEmpty);
      expect(
        container
            .read(topicDetailProvider(10, null))
            .asData!
            .value
            .isSubscribed,
        isTrue,
      );
    });

    test('unsubscribes when currently subscribed', () async {
      final subscribed = topicDetail(id: 10).withSubscribed(true);
      final api = FakeForumApi()..topicDetail = subscribed;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicDetailProvider(10, null).future);
      await container
          .read(topicDetailProvider(10, null).notifier)
          .toggleSubscription();

      expect(api.unsubscribeCalls, [10]);
      expect(api.subscribeCalls, isEmpty);
      expect(
        container
            .read(topicDetailProvider(10, null))
            .asData!
            .value
            .isSubscribed,
        isFalse,
      );
    });

    test('a failed toggle rethrows and leaves state unchanged', () async {
      final api = FakeForumApi()
        ..topicDetail = topicDetail(id: 10)
        ..failSubscriptionWith = ApiException('boom', statusCode: 500);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(topicDetailProvider(10, null).future);
      await expectLater(
        container
            .read(topicDetailProvider(10, null).notifier)
            .toggleSubscription(),
        throwsA(isA<ApiException>()),
      );

      expect(
        container
            .read(topicDetailProvider(10, null))
            .asData!
            .value
            .isSubscribed,
        isFalse,
      );
    });
  });

  group('ForumUserProfile (todo 317)', () {
    test('fetches the profile for the given username', () async {
      final fixture = profile(username: 'alice', bio: 'I grow monsteras.');
      final api = FakeForumApi()..profile = fixture;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      final result = await container.read(
        forumUserProfileProvider('alice').future,
      );

      // Asserts against the fake's recorded call, not just the fixture's own
      // content — the fixture is returned unconditionally regardless of the
      // `username` argument, so asserting only `result.author.username` would
      // pass even if a different username reached the API layer (final
      // whole-branch review, todo 317).
      expect(api.fetchProfileCalls, ['alice']);
      expect(result.bio, 'I grow monsteras.');
    });

    // The "no fixture" 404 path is covered at the screen level
    // (forum_user_profile_screen_test.dart) via testWidgets/pumpAndSettle,
    // not here: Riverpod's build()-failure handling schedules real-clock
    // retry bookkeeping that a bare test()/ProviderContainer (no Flutter
    // test binding, no fake clock) cannot settle deterministically —
    // pumpAndSettle's fake clock does.
  });

  group('NotificationsFeed', () {
    test(
      'loadMore fetches the second page via the verbatim cursor URL',
      () async {
        final page1 = CursorPage(
          items: [notification(id: 1)],
          next: 'https://api/forum/notifications/?cursor=p2',
        );
        final page2 = CursorPage(items: [notification(id: 2)]);
        final api = FakeForumApi()..notificationPages = [page1, page2];
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(notificationsFeedProvider(_viewer).future);
        await container
            .read(notificationsFeedProvider(_viewer).notifier)
            .loadMore();

        final result = container
            .read(notificationsFeedProvider(_viewer))
            .asData!
            .value;
        expect(result.items.map((n) => n.id), [1, 2]);
        // DRF cursor `next`/`previous` are absolute URLs — must be fetched
        // verbatim, never re-prefixed with the API base (docs/rules/api.md).
        expect(api.fetchNotificationsCalls, [null, page1.next]);
      },
    );

    test(
      'markRead(ids: ...) splices those rows read and refreshes the badge',
      () async {
        final api = FakeForumApi()
          ..notifications = [
            notification(id: 1, readAt: null),
            notification(id: 2, readAt: null),
          ]
          ..unreadCount = 2;
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(notificationsFeedProvider(_viewer).future);
        await container.read(unreadNotificationCountProvider(_viewer).future);
        await container
            .read(notificationsFeedProvider(_viewer).notifier)
            .markRead(ids: [1]);

        final items = container
            .read(notificationsFeedProvider(_viewer))
            .asData!
            .value
            .items;
        expect(items.firstWhere((n) => n.id == 1).isRead, isTrue);
        expect(items.firstWhere((n) => n.id == 2).isRead, isFalse);
        expect(api.markReadCalls, [
          [1],
        ]);
        final unread = await container.read(
          unreadNotificationCountProvider(_viewer).future,
        );
        expect(unread, 1);
      },
    );

    test('markRead() with no ids marks every unread row read', () async {
      final api = FakeForumApi()
        ..notifications = [
          notification(id: 1, readAt: null),
          notification(id: 2, readAt: null),
        ]
        ..unreadCount = 2;
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(notificationsFeedProvider(_viewer).future);
      await container
          .read(notificationsFeedProvider(_viewer).notifier)
          .markRead();

      final items = container
          .read(notificationsFeedProvider(_viewer))
          .asData!
          .value
          .items;
      expect(items.every((n) => n.isRead), isTrue);
      expect(api.markReadCalls, [null]);
      final unread = await container.read(
        unreadNotificationCountProvider(_viewer).future,
      );
      expect(unread, 0);
    });
  });

  group('ForumSearch', () {
    test('starts idle', () {
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(FakeForumApi())],
      );
      addTearDown(container.dispose);

      expect(
        container.read(forumSearchProvider).status,
        ForumSearchStatus.idle,
      );
    });

    test(
      'an empty/whitespace query resets to idle without calling the API',
      () async {
        final api = FakeForumApi();
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(forumSearchProvider.notifier).search(query: '   ');

        expect(
          container.read(forumSearchProvider).status,
          ForumSearchStatus.idle,
        );
        expect(api.searchCalls, isEmpty);
      },
    );

    test('search() populates topics/posts and pagination flags', () async {
      final api = FakeForumApi()
        ..searchResult = const ForumSearchPage(
          topics: [
            ForumSearchTopicHit(
              id: 1,
              slug: 'monstera',
              title: 'Monstera care',
              replyCount: 3,
              viewCount: 12,
              isPinned: false,
              isSolved: false,
              boardId: 1,
              boardSlug: 'general',
            ),
          ],
          posts: [],
          topicsHasMore: true,
          postsHasMore: false,
          page: 1,
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container
          .read(forumSearchProvider.notifier)
          .search(query: 'monstera');

      final state = container.read(forumSearchProvider);
      expect(state.status, ForumSearchStatus.data);
      expect(state.topics, hasLength(1));
      expect(state.topics.single.title, 'Monstera care');
      expect(state.hasMore, isTrue);
      expect(api.searchCalls.single['q'], 'monstera');
      expect(api.searchCalls.single['semantic'], isTrue);
    });

    test('a search failure surfaces an error state', () async {
      final api = FakeForumApi()
        ..failSearchWith = ApiException('temporary failure', statusCode: 500);
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(forumSearchProvider.notifier).search(query: 'q');

      expect(
        container.read(forumSearchProvider).status,
        ForumSearchStatus.error,
      );
    });

    test(
      'loadMore() appends to both sections and advances the shared page cursor',
      () async {
        final api = FakeForumApi()
          ..searchPages = {
            1: const ForumSearchPage(
              topics: [
                ForumSearchTopicHit(
                  id: 1,
                  slug: 't1',
                  title: 'Topic 1',
                  replyCount: 0,
                  viewCount: 0,
                  isPinned: false,
                  isSolved: false,
                  boardId: 1,
                  boardSlug: 'general',
                ),
              ],
              posts: [],
              topicsHasMore: true,
              postsHasMore: false,
              page: 1,
            ),
            2: const ForumSearchPage(
              topics: [
                ForumSearchTopicHit(
                  id: 2,
                  slug: 't2',
                  title: 'Topic 2',
                  replyCount: 0,
                  viewCount: 0,
                  isPinned: false,
                  isSolved: false,
                  boardId: 1,
                  boardSlug: 'general',
                ),
              ],
              posts: [],
              topicsHasMore: false,
              postsHasMore: false,
              page: 2,
            ),
          };
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container
            .read(forumSearchProvider.notifier)
            .search(query: 'topic');
        await container.read(forumSearchProvider.notifier).loadMore();

        final state = container.read(forumSearchProvider);
        expect(state.topics.map((t) => t.title), ['Topic 1', 'Topic 2']);
        expect(state.hasMore, isFalse);
        expect(state.page, 2);
        expect(api.searchCalls.map((c) => c['page']), [1, 2]);
      },
    );

    test('loadMore() is a no-op when there is nothing more to load', () async {
      final api = FakeForumApi()
        ..searchResult = const ForumSearchPage(
          topics: [],
          posts: [],
          topicsHasMore: false,
          postsHasMore: false,
          page: 1,
        );
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      await container.read(forumSearchProvider.notifier).search(query: 'q');
      await container.read(forumSearchProvider.notifier).loadMore();

      expect(api.searchCalls, hasLength(1)); // only the initial search
    });

    test('a stale response from an earlier search does not overwrite a '
        'newer search\'s result (code review: the double-tap race)', () async {
      final firstGate = Completer<ForumSearchPage>();
      final secondGate = Completer<ForumSearchPage>();
      final api = FakeForumApi()..searchGates = [firstGate, secondGate];
      final container = ProviderContainer(
        overrides: [forumApiProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      // Two overlapping searches — neither has resolved yet.
      final firstSearch = container
          .read(forumSearchProvider.notifier)
          .search(query: 'first');
      final secondSearch = container
          .read(forumSearchProvider.notifier)
          .search(query: 'second');

      // The FIRST (now-stale) request resolves LAST, after the second.
      secondGate.complete(
        const ForumSearchPage(
          topics: [
            ForumSearchTopicHit(
              id: 2,
              slug: 'second',
              title: 'Second result',
              replyCount: 0,
              viewCount: 0,
              isPinned: false,
              isSolved: false,
              boardId: 1,
              boardSlug: 'general',
            ),
          ],
          posts: [],
          topicsHasMore: false,
          postsHasMore: false,
          page: 1,
        ),
      );
      await secondSearch;
      firstGate.complete(
        const ForumSearchPage(
          topics: [
            ForumSearchTopicHit(
              id: 1,
              slug: 'first',
              title: 'First result (stale)',
              replyCount: 0,
              viewCount: 0,
              isPinned: false,
              isSolved: false,
              boardId: 1,
              boardSlug: 'general',
            ),
          ],
          posts: [],
          topicsHasMore: false,
          postsHasMore: false,
          page: 1,
        ),
      );
      await firstSearch;

      final state = container.read(forumSearchProvider);
      expect(state.query, 'second');
      expect(state.topics.single.title, 'Second result');
    });

    test(
      'semantic_status "unavailable" is surfaced as a state, not an error',
      () async {
        final api = FakeForumApi()
          ..searchResult = const ForumSearchPage(
            topics: [],
            posts: [],
            topicsHasMore: false,
            postsHasMore: false,
            page: 1,
            semanticStatus: ForumSemanticStatus.unavailable,
          );
        final container = ProviderContainer(
          overrides: [forumApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);

        await container.read(forumSearchProvider.notifier).search(query: 'q');

        final state = container.read(forumSearchProvider);
        expect(state.status, ForumSearchStatus.data);
        expect(state.semanticStatus, ForumSemanticStatus.unavailable);
      },
    );
  });
}

/// [FakeForumApi] whose [fetchTopics] answers a first page from `topics` and
/// fails every cursor request with [cursorStatus], recording each cursor.
class _StaleCursorTopicsApi extends FakeForumApi {
  _StaleCursorTopicsApi({this.cursorStatus = 404});

  final int cursorStatus;
  final List<String?> cursorUrls = [];

  @override
  Future<CursorPage<ForumTopicListItem>> fetchTopics({
    required String boardSlug,
    String? sort,
    String? tag,
    String? cursorUrl,
  }) async {
    cursorUrls.add(cursorUrl);
    if (cursorUrl != null) {
      throw ApiException('Invalid cursor', statusCode: cursorStatus);
    }
    return topics;
  }
}

/// [FakeForumApi] whose Nth [fetchPosts] call (1-indexed) waits for
/// `gates[N]` before answering.
class _GatedPostsApi extends FakeForumApi {
  final Map<int, Completer<void>> gates = {};

  @override
  Future<CursorPage<ForumPost>> fetchPosts({
    required int topicId,
    String? cursorUrl,
  }) async {
    final gate = gates[fetchPostsCalls.length + 1];
    if (gate != null) {
      // Record the call before holding it, as the parent does.
      final page = super.fetchPosts(topicId: topicId, cursorUrl: cursorUrl);
      await gate.future;
      return page;
    }
    return super.fetchPosts(topicId: topicId, cursorUrl: cursorUrl);
  }
}
